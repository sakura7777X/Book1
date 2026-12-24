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
    /// 每个正文文件在全书中的起点，按阅读顺序排列。
    private var fileStarts: [(href: String, start: Double)] = []
    /// 最近一次上报给阅读页的位置。Readium 要等前后章都加载完才报告新位置，跳章、跨章时由这里先行补上。
    private var reported: Locator?
    private var highlights: [Highlight] = []
    private var hasSelection = false
    private var turnTask: Task<Void, Never>?
    private var openingTask: Task<Void, Never>?
    /// 重开书或跳章时要去的位置。核对好之前，Readium 中途报来的位置都不算数。
    private var restoring: Locator?
    /// 已经核对过、用户还没动过的位置。Readium 之后又把网页弹回章首时，据此再摆正，最多三次。
    private var anchor: Locator?
    private var anchorRepairs = 0
    private var pendingTurns = 0

    /// 网页、页眉和页脚都放在这里，翻页时整块拍下来。
    private let contentView = UIView()
    private let stage = PageTurnStage()
    private var turn: Turn?
    private lazy var pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan))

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
        for item in [contentView, stage] {
            item.frame = view.bounds
            item.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            view.addSubview(item)
        }
        contentView.addSubview(headerLabel)
        contentView.addSubview(footerLabel)
        pan.maximumNumberOfTouches = 1
        pan.delegate = self
        view.addGestureRecognizer(pan)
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
        contentView.backgroundColor = ReadiumStyleInjector.paperColor(for: theme)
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
        let start = initialLocatorJSON.flatMap(Self.locator)
        if (start?.locations.progression ?? 0) > 0 { restoring = start }
        try installNavigator(at: start)
        openingTask = Task { [weak self] in await self?.reportOpening(at: start) }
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
        navigator.view.frame = contentView.bounds
        navigator.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        contentView.insertSubview(navigator.view, at: 0)
        navigator.didMove(toParent: self)
        navigator.view.alpha = restoring == nil ? 1 : 0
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
        stage.hurry()
        let marginChanged = typography.horizontalMargin != self.typography.horizontalMargin
        self.theme = theme
        self.typography = typography
        guard isViewLoaded else { return }
        if marginChanged { view.setNeedsLayout() }
        guard let navigator else { return applyColors() }
        anchor = nil
        let font = fontRegistry.font(id: typography.fontID)
        if !declaredFonts.contains(font) {
            // 打开这本书之后才导入的字体：需要重建翻页器才能用上。
            try? installNavigator(at: restoring ?? navigator.currentLocation)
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
        fileStarts = []
        if case let .success(positions) = await publication.positionsByReadingOrder() {
            for (link, group) in zip(publication.readingOrder, positions) {
                guard let start = group.first?.locations.totalProgression else { continue }
                let href = link.url().removingFragment().string
                starts[href] = start
                fileStarts.append((href, start))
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

    var currentLocatorJSON: String? { (reported ?? restoring ?? navigator?.currentLocation)?.description }

    /// 某个文件内的进度换算成全书进度。
    private func totalProgression(href: String, within: Double) -> Double? {
        guard let index = fileStarts.firstIndex(where: { $0.href == href }) else { return nil }
        let end = index + 1 < fileStarts.count ? fileStarts[index + 1].start : 1
        return fileStarts[index].start + (end - fileStarts[index].start) * min(1, max(0, within))
    }

    private func report(_ locator: Locator) async {
        reported = locator
        await updateCaptions()
        // 等待期间又去了别处，这次就不用报了。
        guard reported == locator else { return }
        engineDelegate?.engine(
            self, didUpdateProgress: progression(of: locator), chapterTitle: title(of: locator), locatorJSON: locator.description
        )
        engineDelegate?.engineDidFinishPageTurn(self)
    }

    /// 刚打开书时，当前这一章一显示出来就上报位置，不等前后章。
    private func reportOpening(at start: Locator?) async {
        guard let first = publication?.readingOrder.first else { return }
        var locator = start ?? Locator(href: first.url().removingFragment(), mediaType: first.mediaType ?? .xhtml, locations: .init(progression: 0))
        let within = locator.locations.progression ?? 0
        if locator.locations.totalProgression == nil {
            locator.locations.totalProgression = totalProgression(href: locator.href.removingFragment().string, within: within)
        }
        if let target = restoring {
            await settle(on: target)
        } else {
            while reported == nil, engineDelegate != nil, await pageState() == nil {
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
        }
        guard reported == nil, engineDelegate != nil else { return }
        await report(locator)
    }

    /// 网页刚显示时还在排版，这时滚过去会落空，停在这一章的第一页或差一页。
    /// 所以等排版稳定下来，再核对是不是停在该去的那一页，不是就重新跳。被新的跳转取代时返回 false。
    @discardableResult
    private func settle(on target: Locator) async -> Bool {
        defer {
            if restoring == target {
                restoring = nil
                anchor = target
                reveal()
            }
        }
        let within = target.locations.progression ?? 0
        let path = "/" + target.href.removingFragment().string
        var total = 0, steady = 0, jumps = 0, shown = 0
        for _ in 0 ..< 600 {
            guard restoring == target, engineDelegate != nil else { return false }
            let page = await pageState()
            if page != nil { shown += 1 }
            // 网页早已显示，却一直对不上（比如字体装不上）：不再等，免得一直不能翻页。
            if shown > 100 { return true }
            if let page, page.path.hasSuffix(path) {
                steady = (page.hasFonts || shown > 40) && page.total == total ? steady + 1 : 0
                total = page.total
                if steady >= 2 {
                    let wanted = min(page.total, Int(within * Double(page.total) + 0.003) + 1)
                    if page.page == wanted || jumps >= 5 { return true }
                    if await navigator?.go(to: target, options: .none) == true { jumps += 1 }
                    steady = 0
                }
            }
            try? await Task.sleep(nanoseconds: 60_000_000)
        }
        return restoring == target
    }

    /// 核对页码期间先不露出网页，免得闪一下别的页。
    private func reveal() {
        guard let page = navigator?.view, page.alpha < 1 else { return }
        UIView.animate(withDuration: 0.12) { page.alpha = 1 }
    }

    /// 跳到指定位置，并立即上报。翻页动画进行中 Readium 会拒绝跳转，稍等再试。
    private func jump(to target: Locator) async {
        guard let navigator else { return }
        restoring = nil
        anchor = nil
        anchorRepairs = 0
        stage.hurry()
        await turnTask?.value
        clearSelection()
        // 笔记和搜索按文字定位，由 Readium 自己找；只有按进度跳的才要核对页码。
        let checks = (target.locations.progression ?? 0) > 0 && target.text.highlight == nil && target.locations.fragments.isEmpty
        let crosses = target.href.removingFragment().string != (reported ?? navigator.currentLocation)?.href.removingFragment().string
        if checks, crosses { navigator.view.alpha = 0 } else { reveal() }
        for _ in 0 ..< 20 {
            restoring = checks ? target : nil
            if await navigator.go(to: target, options: .none) {
                if checks {
                    let task = Task { await settle(on: target) }
                    openingTask = Task { _ = await task.value }
                    guard await task.value else { return }
                }
                var locator = target
                if locator.locations.totalProgression == nil {
                    locator.locations.totalProgression = totalProgression(
                        href: target.href.removingFragment().string, within: target.locations.progression ?? 0
                    )
                }
                return await report(locator)
            }
            restoring = nil
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        reveal()
    }

    /// 按网页的地址和页码算出当前位置，不等 Readium 通知。
    private func visibleLocator() async -> Locator? {
        guard let page = await pageState(),
              let link = publication?.readingOrder.first(where: { page.path.hasSuffix("/" + $0.url().removingFragment().string) })
        else { return nil }
        let href = link.url().removingFragment()
        let within = Double(page.page - 1) / Double(page.total)
        return Locator(
            href: href, mediaType: link.mediaType ?? .xhtml,
            locations: .init(progression: within, totalProgression: totalProgression(href: href.string, within: within))
        )
    }

    /// 翻页跨进了另一章时，先行上报新位置。
    private func reportIfChapterChanged() async {
        guard let old = (reported ?? navigator?.currentLocation)?.href.removingFragment().string,
              let locator = await visibleLocator(), locator.href.removingFragment().string != old else { return }
        await report(locator)
    }

    private struct PageState {
        var page: Int
        var total: Int
        var path: String
        var hasFonts: Bool
    }

    /// 向当前网页问页码；网页还没加载好时返回 nil。
    private func pageState() async -> PageState? {
        let script = """
        document.readyState === 'complete' ? [String(Math.round(Math.abs(scrollX) / innerWidth) + 1), \
        String(Math.max(1, Math.round(document.scrollingElement.scrollWidth / innerWidth))), location.pathname, document.fonts.status] : []
        """
        guard
            case let .success(value) = await navigator?.evaluateJavaScript(script), let parts = value as? [String], parts.count == 4,
            let page = Int(parts[0]), let total = Int(parts[1]), parts[2].count > 1
        else { return nil }
        return PageState(page: min(page, total), total: total, path: parts[2], hasFonts: parts[3] == "loaded")
    }

    func navigate(toLocatorJSON locatorJSON: String) async {
        guard let locator = Self.locator(locatorJSON) else { return }
        await jump(to: locator)
    }

    func navigate(toProgression progression: Double) async {
        guard let locator = await publication?.locate(progression: min(1, max(0, progression))) else { return }
        await jump(to: locator)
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

    private func updateCaptions(at override: Locator? = nil) async {
        guard let location = override ?? reported ?? navigator?.currentLocation else { return }
        let page = await pageState()
        footerLabel.text = PageCaption.footerText(page: page?.page ?? 1, total: page?.total ?? 1, progression: progression(of: location))
        headerLabel.text = title(of: location)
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
        if location == navigator?.currentLocation, let end = navigator?.viewport?.progression.upperBound, end >= 0.9995 { return 1 }
        return location.locations.totalProgression ?? 0
    }

    // MARK: 翻页

    func goNextPage() { enqueueTurn(forward: true) }
    func goPreviousPage() { enqueueTurn(forward: false) }

    /// Readium 翻页期间会忽略新的指令，所以排队逐个执行，连点时改成无动画追赶。
    private func enqueueTurn(forward: Bool) {
        guard let navigator, pendingTurns < 6 else { return }
        anchor = nil
        clearSelection()
        stage.hurry()
        pendingTurns += 1
        let previous = turnTask
        turnTask = Task { [weak self] in
            await previous?.value
            await self?.openingTask?.value
            guard let self else { return }
            anchor = nil
            if pendingTurns == 1, stagedStyle != nil {
                await playTurn(forward ? .forward : .backward)
                pendingTurns -= 1
                return
            }
            await waitForPagination()
            let options = NavigatorGoOptions(animated: pendingTurns == 1 && !UIAccessibility.isReduceMotionEnabled)
            let moved = forward ? await navigator.goForward(options: options) : await navigator.goBackward(options: options)
            pendingTurns -= 1
            if moved {
                await reportIfChapterChanged()
                engineDelegate?.engineDidFinishPageTurn(self)
            } else {
                impact.impactOccurred(intensity: 0.6)
                engineDelegate?.engine(self, didReachBoundaryAtEnd: forward)
            }
        }
    }

    // MARK: 仿真与覆盖翻页

    /// 一次用照片演出的翻页。
    private final class Turn {
        let direction: PageTurnDirection
        let style: PageTurnStyle
        let start: CGPoint?
        /// 下面的网页已经换好，照片也已就位。
        var isReady = false
        var lastPoint: CGPoint?
        /// 手指已经松开：翻过去还是退回，以及速度。
        var release: (commit: Bool, velocity: CGFloat)?
        /// 翻页期间 Readium 报来的位置，翻成了才算数。
        var latest: Locator?
        /// 刚翻好时网页停在哪里。
        var landed: Locator?
        var finished: CheckedContinuation<Void, Never>?

        init(direction: PageTurnDirection, style: PageTurnStyle, start: CGPoint?) {
            self.direction = direction
            self.style = style
            self.start = start
        }
    }

    /// 需要用照片演出的翻页方式；“滑动”直接用网页自己的滚动。
    private var stagedStyle: PageTurnStyle? {
        guard typography.pageTurnStyle != .slide, !UIAccessibility.isReduceMotionEnabled else { return nil }
        return typography.pageTurnStyle
    }

    private func snapshot(afterUpdates: Bool) -> UIImage? {
        guard view.window != nil, contentView.bounds.width > 1 else { return nil }
        let format = UIGraphicsImageRendererFormat.preferred()
        format.opaque = true
        format.preferredRange = .standard
        return UIGraphicsImageRenderer(bounds: contentView.bounds, format: format).image { _ in
            contentView.drawHierarchy(in: contentView.bounds, afterScreenUpdates: afterUpdates)
        }
    }

    private func playTurn(_ direction: PageTurnDirection) async {
        guard let style = stagedStyle else { return }
        let turn = Turn(direction: direction, style: style, start: nil)
        guard await prepare(turn) else { return }
        await withCheckedContinuation { continuation in
            stage.settle(commit: true, velocity: nil) { continuation.resume() }
        }
        await conclude(turn, commit: true)
    }

    /// 拍下当前页，换好下面的网页，再把要动的那张纸摆上去。到头了返回 false。
    private func prepare(_ turn: Turn) async -> Bool {
        self.turn = turn
        guard let current = snapshot(afterUpdates: false) else {
            self.turn = nil
            return false
        }
        stage.cover(with: current)
        // 往前翻、用手拖时，纸要马上跟手，不等网页。
        let immediate = turn.direction == .forward && turn.start != nil
        if immediate { stage.begin(sheet: current, direction: .forward, style: turn.style, from: turn.start, theme: theme) }
        guard await movePage(turn.direction) else {
            impact.impactOccurred(intensity: 0.6)
            if immediate {
                await withCheckedContinuation { continuation in
                    stage.settle(commit: false, velocity: 0) { continuation.resume() }
                }
            }
            stage.clear()
            self.turn = nil
            engineDelegate?.engine(self, didReachBoundaryAtEnd: turn.direction == .forward)
            return false
        }
        if !immediate {
            let sheet = turn.direction == .forward ? current : snapshot(afterUpdates: true) ?? current
            stage.begin(sheet: sheet, direction: turn.direction, style: turn.style, from: turn.start, theme: theme)
        }
        turn.isReady = true
        return true
    }

    /// 不带动画地翻一页，等新的一页真正画出来。
    private func movePage(_ direction: PageTurnDirection) async -> Bool {
        guard let navigator else { return false }
        await waitForPagination()
        let old = await pageState()
        let moved = direction == .forward ? await navigator.goForward(options: .none) : await navigator.goBackward(options: .none)
        guard moved else { return false }
        // 机器忙的时候，说翻好了，网页其实还没动。等它真的换了页再记位置、拍照片，最多等一秒。
        if let old {
            for _ in 0 ..< 40 {
                if let now = await pageState(), now.page != old.page || now.path != old.path { break }
                try? await Task.sleep(nanoseconds: 25_000_000)
            }
        }
        let place = await visibleLocator()
        turn?.landed = place
        await updateCaptions(at: place)
        await waitForPaint()
        return true
    }

    private func waitForPaint() async {
        guard let navigator, let webView = visibleWebView(in: navigator.view) else { return }
        // 网页连续两次准备重绘之后，新的一页就在屏幕上了；万一不来通知，最多等 0.15 秒。
        let script = """
        await new Promise(function (done) {
          var timer = setTimeout(done, 150);
          requestAnimationFrame(function () { requestAnimationFrame(function () { clearTimeout(timer); done(); }); });
        });
        return true;
        """
        _ = try? await webView.callAsyncJavaScript(script, arguments: [:], in: nil, contentWorld: .defaultClient)
    }

    private func conclude(_ turn: Turn, commit: Bool) async {
        if !commit {
            // 退回原处：照片还盖着，下面悄悄翻回去。
            _ = await movePage(turn.direction == .forward ? .backward : .forward)
        }
        // 动画走着的时候网页又被 Readium 弹回去了：趁照片还盖着，先摆正。
        if commit, let landed = turn.landed, let now = await visibleLocator(),
           now.href.string != landed.href.string || now.locations.progression != landed.locations.progression {
            restoring = landed
            await settle(on: landed)
        }
        let locator = commit ? await visibleLocator() ?? turn.latest ?? navigator?.currentLocation : nil
        // 刚跳章就翻页时，Readium 可能还没装载完，稍后会把网页弹回章首，也要能摆正。
        anchor = (locator?.locations.progression ?? 0) > 0 ? locator : nil
        anchorRepairs = 0
        stage.clear()
        self.turn = nil
        if let locator {
            await report(locator)
        } else {
            await updateCaptions()
            engineDelegate?.engineDidFinishPageTurn(self)
        }
    }

    @objc private func handlePan(_ gesture: UIPanGestureRecognizer) {
        let point = gesture.location(in: view)
        let translation = gesture.translation(in: view)
        dragPage(
            gesture.state, start: CGPoint(x: point.x - translation.x, y: point.y - translation.y),
            point: point, velocity: gesture.velocity(in: view).x
        )
    }

    /// 手指带着纸走。拆成独立的一步，测试也能照着走一遍。
    func dragPage(_ state: UIGestureRecognizer.State, start: CGPoint, point: CGPoint, velocity: CGFloat) {
        let translation = point.x - start.x
        switch state {
        case .began, .changed:
            // 上一次翻页还在走完，先让它立刻到位。
            if let turn, turn.start == nil || turn.release != nil { stage.hurry() }
            guard let turn else { return beginDrag(start: start, point: point) }
            guard turn.start != nil, turn.release == nil else { return }
            turn.lastPoint = point
            stage.drag(to: point)
        case .ended, .cancelled, .failed:
            guard let turn, turn.start != nil, turn.release == nil else { return }
            let width = max(1, view.bounds.width)
            let sign: CGFloat = turn.direction == .forward ? -1 : 1
            let progress = min(1, max(0, translation * sign / width))
            let speed = velocity * sign
            let commit = state == .ended && (speed > 260 || (progress > 0.33 && speed > -120))
            let remaining = commit ? 1 - progress : progress
            let relative = remaining > 0.01 ? (commit ? speed : -speed) / (width * remaining) : 0
            turn.release = (commit, min(12, max(0, relative)))
            if turn.isReady { release(turn) }
        default:
            break
        }
    }

    private func beginDrag(start: CGPoint, point: CGPoint) {
        guard navigator != nil, restoring == nil, pendingTurns == 0, abs(point.x - start.x) > 1, let style = stagedStyle else { return }
        clearSelection()
        let turn = Turn(direction: point.x < start.x ? .forward : .backward, style: style, start: start)
        turn.lastPoint = point
        self.turn = turn
        pendingTurns += 1
        turnTask = Task { [weak self] in
            guard let self else { return }
            if await prepare(turn) {
                if let point = turn.lastPoint { stage.drag(to: point) }
                await withCheckedContinuation { continuation in
                    turn.finished = continuation
                    if turn.release != nil { release(turn) }
                }
                await conclude(turn, commit: turn.release?.commit ?? false)
            }
            pendingTurns -= 1
        }
    }

    private func release(_ turn: Turn) {
        guard let release = turn.release, let finished = turn.finished else { return }
        turn.finished = nil
        stage.settle(commit: release.commit, velocity: release.velocity) { finished.resume() }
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
        // 翻到一半时先记着，翻成了再算数。
        if let turn {
            turn.latest = locator
            return
        }
        guard restoring == nil else { return }
        if let anchor, locator.locations.progression == 0, anchorRepairs < 3,
           locator.href.removingFragment().string == anchor.href.removingFragment().string {
            anchorRepairs += 1
            restoring = anchor
            openingTask = Task { [weak self] in
                guard let self, await settle(on: anchor), let place = reported else { return }
                await report(place)
            }
            return
        }
        clearSelection()
        Task {
            await report(locator)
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

extension ReadiumEngineViewController: UIGestureRecognizerDelegate {
    func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool {
        guard gesture === pan, stagedStyle != nil, !hasSelection, navigator != nil else { return false }
        let velocity = pan.velocity(in: view)
        return abs(velocity.x) > abs(velocity.y)
    }

    /// 手指一碰屏幕，之后的位置变化就是用户自己的意思（比如点了书里的链接），不再替他摆正。
    func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        if gesture === pan { anchor = nil }
        return true
    }

    /// 自己接管左右拖动时，让网页自带的滚动让路。
    func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
        gesture === pan && (other.view as? UIScrollView)?.panGestureRecognizer === other
    }
}

/// 网页会强引用消息接收者，所以单独用一个小对象转发，避免循环引用。
private final class SelectionClearedHandler: NSObject, WKScriptMessageHandler {
    private let action: @MainActor () -> Void
    init(action: @escaping @MainActor () -> Void) { self.action = action }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) { action() }
}
