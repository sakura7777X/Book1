import ReadiumNavigator
import ReadiumShared
import UIKit
import WebKit

/// EPUB 引擎：把 Readium 的翻页器包成统一的 `ReaderEngine`。
final class ReadiumEngineViewController: UIViewController, ReaderEngine {
    private struct Section {
        var href: AnyURL
        var title: String
        var level: Int
        var progression: Double
    }

    weak var engineDelegate: ReaderEngineDelegate?

    private let repository: BookRepository
    private let fontRegistry: FontRegistry
    private var theme: ReaderTheme
    private var typography: TypographyConfig

    private var book: Book?
    private var publication: Publication?
    private var navigator: EPUBNavigatorViewController?
    private var offlineRules: WKContentRuleList?
    private var userScript: WKUserScript?
    private var isCJK = true
    private var declaredFonts: Set<ReaderFont> = []

    private var tableOfContents: [TOCItem] = []
    private var sections: [Section] = []
    private var highlights: [Highlight] = []
    private var hasSelection = false
    private var turnTask: Task<Void, Never>?
    private var pendingTurns = 0

    private let headerLabel = UILabel()
    private let footerLabel = UILabel()
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let impact = UIImpactFeedbackGenerator(style: .light)

    private static let highlightGroup = "highlights"

    init(repository: BookRepository, fontRegistry: FontRegistry, theme: ReaderTheme, typography: TypographyConfig) {
        self.repository = repository
        self.fontRegistry = fontRegistry
        self.theme = theme
        self.typography = typography
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.clipsToBounds = true
        view.accessibilityIdentifier = "epub.page"
        headerLabel.font = PageCaption.headerFont
        footerLabel.font = PageCaption.footerFont
        footerLabel.textAlignment = .right
        footerLabel.accessibilityIdentifier = "epub.footer"
        headerLabel.isUserInteractionEnabled = false
        footerLabel.isUserInteractionEnabled = false
        view.addSubview(headerLabel)
        view.addSubview(footerLabel)
        spinner.hidesWhenStopped = true
        view.addSubview(spinner)
        applyColors()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let metrics = metrics
        let content = metrics.contentRect
        let height = PageMetrics.captionHeight + 2
        headerLabel.frame = CGRect(x: content.minX, y: metrics.headerY, width: content.width * 0.8, height: height)
        footerLabel.frame = CGRect(x: content.minX, y: metrics.footerY, width: content.width, height: height)
        spinner.center = CGPoint(x: view.bounds.midX, y: view.bounds.midY)
    }

    private var metrics: PageMetrics {
        PageMetrics(pageSize: view.bounds.size, safeArea: view.windowSafeArea, horizontalMargin: typography.horizontalMargin)
    }

    private func applyColors() {
        view.backgroundColor = ReadiumStyleInjector.paperColor(for: theme)
        navigator?.view.backgroundColor = ReadiumStyleInjector.paperColor(for: theme)
        headerLabel.textColor = theme.secondary
        footerLabel.textColor = theme.secondary
        spinner.color = theme.secondary
    }

    // MARK: 打开

    func loadBook(_ book: Book, initialLocatorJSON: String?) async throws {
        self.book = book
        loadViewIfNeeded()
        spinner.startAnimating()
        defer { spinner.stopAnimating() }

        let publication = try await PublicationLoader.open(book.fileURL)
        self.publication = publication
        isCJK = ReadiumStyleInjector.isCJK(publication, title: book.title)
        if offlineRules == nil { offlineRules = await ReadiumStyleInjector.offlineRules() }
        userScript = ReadiumStyleInjector.userScript(isCJK: isCJK)
        highlights = (try? await repository.perform { try $0.highlights(bookId: book.id) }) ?? []
        await buildTableOfContents(publication)
        try installNavigator(at: initialLocatorJSON.flatMap(Self.locator))
    }

    private func installNavigator(at locator: Locator?) throws {
        guard let publication else { return }
        if let old = navigator {
            old.delegate = nil
            old.willMove(toParent: nil)
            old.view.removeFromSuperview()
            old.removeFromParent()
        }
        let selected = fontRegistry.font(id: typography.fontID)
        let fonts = fontRegistry.allFonts
        declaredFonts = Set(fonts)
        let preferences = ReadiumStyleInjector.preferences(theme: theme, typography: typography, font: selected, isCJK: isCJK)
        let navigator = try EPUBNavigatorViewController(
            publication: publication, initialLocation: locator,
            config: ReadiumStyleInjector.configuration(preferences: preferences, fonts: fonts)
        )
        navigator.delegate = self
        self.navigator = navigator
        addChild(navigator)
        navigator.view.frame = view.bounds
        navigator.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.insertSubview(navigator.view, at: 0)
        navigator.didMove(toParent: self)
        applyColors()
        applyHighlights()
        navigator.observeDecorationInteractions(inGroup: Self.highlightGroup) { [weak self] event in
            guard let self, let rect = event.rect else { return }
            engineDelegate?.engine(self, didTapHighlight: event.decoration.id, rect: view.convert(rect, to: view.superview))
        }
    }

    func apply(theme: ReaderTheme, typography: TypographyConfig) {
        let typography = typography.clamped()
        guard theme != self.theme || typography != self.typography else { return }
        let marginChanged = typography.horizontalMargin != self.typography.horizontalMargin
        self.theme = theme
        self.typography = typography
        guard isViewLoaded else { return }
        if marginChanged { view.setNeedsLayout() }
        guard let navigator else { return applyColors() }
        let font = fontRegistry.font(id: typography.fontID)
        if !declaredFonts.contains(font) {
            // 打开这本书之后才导入的字体：需要重建翻页器才能用上。
            try? installNavigator(at: navigator.currentLocation)
            return
        }
        navigator.submitPreferences(ReadiumStyleInjector.preferences(theme: theme, typography: typography, font: font, isCJK: isCJK))
        applyColors()
        Task {
            // 等网页重新排完版再更新页码与玻璃背景。网页何时重绘完没有通知，隔一会儿补一次，
            // 否则玻璃里可能还留着上一套主题的颜色。
            for delay in [150, 200, 300, 500, 700] as [UInt64] {
                try? await Task.sleep(nanoseconds: delay * 1_000_000)
                await updateCaptions()
                engineDelegate?.engineDidFinishPageTurn(self)
            }
        }
    }

    // MARK: 目录

    private func buildTableOfContents(_ publication: Publication) async {
        var links: [(link: Link, level: Int)] = []
        func flatten(_ items: [Link], _ level: Int) {
            for item in items {
                links.append((item, level))
                flatten(item.children, level + 1)
            }
        }
        if case let .success(items) = await publication.tableOfContents() { flatten(items, 0) }
        if links.isEmpty { links = publication.readingOrder.map { ($0, 0) } }

        var starts: [String: Double] = [:]
        if case let .success(positions) = await publication.positionsByReadingOrder() {
            for (link, group) in zip(publication.readingOrder, positions) {
                starts[link.url().removingFragment().string] = group.first?.locations.totalProgression
            }
        }
        tableOfContents = []
        sections = []
        for (index, entry) in links.enumerated() {
            guard let locator = await publication.locate(entry.link) else { continue }
            let title = entry.link.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let name = title.isEmpty ? "第 \(index + 1) 节" : title
            let progression = starts[locator.href.removingFragment().string]
            tableOfContents.append(TOCItem(
                id: "\(index)", title: name, level: entry.level, locatorJSON: locator.description, progression: progression
            ))
            // 每个文件只取一个标题。“上卷”和“第一章”常指向同一个文件，此时要更具体的那一个。
            let href = locator.href.removingFragment()
            if let last = sections.last, last.href.string == href.string {
                if entry.level > last.level { sections[sections.count - 1] = Section(href: href, title: name, level: entry.level, progression: last.progression) }
            } else if let progression {
                sections.append(Section(href: href, title: name, level: entry.level, progression: progression))
            }
        }
    }

    func fetchTableOfContents() async -> [TOCItem] { tableOfContents }

    func chapterTitle(atProgression progression: Double) -> String? {
        sections.last { $0.progression <= progression + 1e-9 }?.title
    }

    // MARK: 位置

    private static func locator(_ json: String) -> Locator? {
        guard let value = try? JSONValue(jsonString: json) else { return nil }
        return try? Locator(json: value, warnings: nil)
    }

    var currentLocatorJSON: String? { navigator?.currentLocation?.description }

    func navigate(toLocatorJSON locatorJSON: String) async {
        guard let navigator, let locator = Self.locator(locatorJSON) else { return }
        clearSelection()
        _ = await navigator.go(to: locator, options: .none)
        engineDelegate?.engineDidFinishPageTurn(self)
    }

    func navigate(toProgression progression: Double) async {
        guard let navigator, let locator = await publication?.locate(progression: min(1, max(0, progression))) else { return }
        clearSelection()
        _ = await navigator.go(to: locator, options: .none)
        engineDelegate?.engineDidFinishPageTurn(self)
    }

    func currentExcerpt() async -> String {
        let script = """
        (function () {
          for (var y = 20; y < innerHeight; y += 12) {
            var range = document.caretRangeFromPoint(innerWidth / 2, y);
            if (range && range.startContainer.nodeType === 3 && range.startContainer.nodeValue.trim()) {
              var block = range.startContainer.parentElement.closest('p, h1, h2, h3, li, div') || range.startContainer.parentElement;
              return block.textContent.trim().slice(0, 60);
            }
          }
          return '';
        })()
        """
        guard case let .success(value) = await navigator?.evaluateJavaScript(script) else { return "" }
        return (value as? String)?.replacingOccurrences(of: "\n", with: " ") ?? ""
    }

    private func updateCaptions() async {
        guard let location = navigator?.currentLocation else { return }
        var title = title(of: location)
        var progression = progression(of: location)
        let script = """
        [String(Math.round(Math.abs(scrollX) / innerWidth) + 1), \
        String(Math.max(1, Math.round(document.scrollingElement.scrollWidth / innerWidth))), location.pathname]
        """
        var page = 1, total = 1
        if case let .success(value) = await navigator?.evaluateJavaScript(script), let parts = value as? [String], parts.count == 3 {
            total = Int(parts[1]) ?? 1
            page = min(Int(parts[0]) ?? 1, total)
            // 刚跨进新的一章时，Readium 要等前后章都加载完才报告新位置；先按网页自己的地址显示，免得页眉慢半拍。
            let href = location.href.removingFragment().string
            if !parts[2].hasSuffix("/" + href), let index = sections.firstIndex(where: { parts[2].hasSuffix("/" + $0.href.string) }) {
                let end = index + 1 < sections.count ? sections[index + 1].progression : 1
                title = sections[index].title
                progression = sections[index].progression + (end - sections[index].progression) * Double(page - 1) / Double(total)
            }
        }
        footerLabel.text = PageCaption.footerText(page: page, total: total, progression: progression)
        headerLabel.text = title
        footerLabel.accessibilityLabel = footerLabel.text
    }

    private func title(of location: Locator) -> String? {
        let href = location.href.removingFragment().string
        return sections.first { $0.href.string == href }?.title
            ?? location.locations.totalProgression.flatMap { chapterTitle(atProgression: $0) }
            ?? location.title ?? book?.title
    }

    private func progression(of location: Locator) -> Double {
        // 最后一页显示 100%。Readium 给出的是页首位置，所以要看可见范围的末端。
        if let end = navigator?.viewport?.progression.upperBound, end >= 0.9995 { return 1 }
        return location.locations.totalProgression ?? 0
    }

    // MARK: 翻页

    func goNextPage() { enqueueTurn(forward: true) }
    func goPreviousPage() { enqueueTurn(forward: false) }

    /// Readium 翻页期间会忽略新的指令，所以排队逐个执行，连点时改成无动画追赶。
    private func enqueueTurn(forward: Bool) {
        guard let navigator, pendingTurns < 6 else { return }
        clearSelection()
        pendingTurns += 1
        let previous = turnTask
        turnTask = Task { [weak self] in
            await previous?.value
            guard let self else { return }
            await waitForPagination()
            let options = NavigatorGoOptions(animated: pendingTurns == 1 && !UIAccessibility.isReduceMotionEnabled)
            let moved = forward ? await navigator.goForward(options: options) : await navigator.goBackward(options: options)
            pendingTurns -= 1
            if moved {
                await updateCaptions()
                engineDelegate?.engineDidFinishPageTurn(self)
            } else {
                impact.impactOccurred(intensity: 0.6)
                engineDelegate?.engine(self, didReachBoundaryAtEnd: forward)
            }
        }
    }

    /// Readium 按网页视图的内容宽度判断本章还有没有下一页。刚跳章或刚改字号时，这个宽度会比
    /// 网页里的真实排版慢半拍，此时翻页会误以为到了章末、直接跳到下一章，所以先等两边一致。
    private func waitForPagination() async {
        guard let navigator else { return }
        for _ in 0 ..< 20 {
            guard
                case let .success(value) = await navigator.evaluateJavaScript("document.scrollingElement.scrollWidth"),
                let width = (value as? NSNumber)?.doubleValue, let webView = visibleWebView(in: navigator.view)
            else { return }
            if abs(webView.scrollView.contentSize.width - width) < 2 { return }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
    }

    private func visibleWebView(in root: UIView) -> WKWebView? {
        if let webView = root as? WKWebView {
            let frame = webView.convert(webView.bounds, to: view)
            return frame.contains(CGPoint(x: view.bounds.midX, y: view.bounds.midY)) ? webView : nil
        }
        for child in root.subviews {
            if let found = visibleWebView(in: child) { return found }
        }
        return nil
    }

    // MARK: 划线与选区

    private func applyHighlights() {
        let decorations = highlights.compactMap { highlight -> Decoration? in
            guard let locator = Self.locator(highlight.locatorJSON) else { return nil }
            let tint = UIColor(hex: highlight.colorHex)
            return Decoration(
                id: highlight.id, locator: locator,
                style: .highlight(tint: tint, isActive: !(highlight.note ?? "").isEmpty)
            )
        }
        navigator?.apply(decorations: decorations, in: Self.highlightGroup)
    }

    func addHighlight(_ highlight: Highlight) {
        highlights.removeAll { $0.id == highlight.id }
        highlights.append(highlight)
        applyHighlights()
    }

    func removeHighlight(id: String) {
        highlights.removeAll { $0.id == id }
        applyHighlights()
    }

    private func selectionWasDismissed() {
        guard hasSelection else { return }
        hasSelection = false
        engineDelegate?.engineDidClearSelection(self)
    }

    func clearSelection() {
        guard hasSelection else { return }
        hasSelection = false
        navigator?.clearSelection()
        engineDelegate?.engineDidClearSelection(self)
    }
}

extension ReadiumEngineViewController: EPUBNavigatorDelegate {
    func navigator(_ navigator: EPUBNavigatorViewController, setupUserScripts userContentController: WKUserContentController) {
        // Readium 初始化时会把底色改回纯色，这里补上纸纹，免得上下边条与网页区域有色差。
        applyColors()
        if let userScript { userContentController.addUserScript(userScript) }
        if let offlineRules { userContentController.add(offlineRules) }
        userContentController.add(SelectionClearedHandler { [weak self] in self?.selectionWasDismissed() }, name: "luminaSelectionCleared")
    }

    func navigatorContentInset(_ navigator: any VisualNavigator) -> UIEdgeInsets? {
        let metrics = metrics
        return UIEdgeInsets(
            top: metrics.contentRect.minY, left: 0,
            bottom: view.bounds.height - metrics.contentRect.maxY, right: 0
        )
    }

    func navigator(_ navigator: any VisualNavigator, didTapAt point: CGPoint) {
        if hasSelection { return clearSelection() }
        guard point.y < view.bounds.height - 12 else { return }
        switch TapZone.zone(for: point.x, width: view.bounds.width) {
        case .previous: goPreviousPage()
        case .next: goNextPage()
        case .menu: engineDelegate?.engineDidToggleHUD(self)
        }
    }

    func navigator(_ navigator: any Navigator, locationDidChange locator: Locator) {
        clearSelection()
        Task {
            await updateCaptions()
            engineDelegate?.engine(
                self, didUpdateProgress: progression(of: locator), chapterTitle: title(of: locator), locatorJSON: locator.description
            )
            engineDelegate?.engineDidFinishPageTurn(self)
        }
    }

    func navigator(_ navigator: any Navigator, presentError error: NavigatorError) {}

    /// 不用系统菜单，改为弹出自己的玻璃气泡。
    func navigator(_ navigator: any SelectableNavigator, shouldShowMenuForSelection selection: Selection) -> Bool {
        let text = selection.locator.text.highlight?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !text.isEmpty, let frame = selection.frame else { return false }
        hasSelection = true
        engineDelegate?.engine(self, didSelectText: ReaderTextSelection(
            text: text, locatorJSON: selection.locator.description,
            boundingRectInContainer: view.convert(frame, to: view.superview)
        ))
        return false
    }

    /// 脚注直接弹出来看，不跳走。
    func navigator(_ navigator: any Navigator, shouldNavigateToNoteAt link: Link, content: String, referrer: String?) -> Bool {
        let text = content.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
            .replacingOccurrences(of: "&nbsp;", with: " ").replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">").replacingOccurrences(of: "&amp;", with: "&")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return true }
        let alert = UIAlertController(title: "注释", message: text, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "好", style: .default))
        present(alert, animated: true)
        return false
    }
}

/// 网页会强引用消息接收者，所以单独用一个小对象转发，避免循环引用。
private final class SelectionClearedHandler: NSObject, WKScriptMessageHandler {
    private let action: @MainActor () -> Void
    init(action: @escaping @MainActor () -> Void) { self.action = action }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) { action() }
}
