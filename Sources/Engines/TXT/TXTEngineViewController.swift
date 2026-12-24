import UIKit

enum TXTEngineError: LocalizedError {
    case missingFile

    var errorDescription: String? { "找不到这本书的文件，可能已被删除。" }
}

/// TXT 引擎：两张页面视图轮换，仿真、覆盖或滑动翻页，长按选字。
final class TXTEngineViewController: UIViewController, ReaderEngine {
    private struct Position: Hashable {
        var chapter: Int
        var page: Int
    }

    private typealias Direction = PageTurnDirection

    weak var engineDelegate: ReaderEngineDelegate?

    private let repository: BookRepository
    private let fontRegistry: FontRegistry
    private let parser: any TXTParserProtocol
    private let cache = ChapterLayoutCache()

    private var book: Book?
    private var document: TXTDocument?
    private var theme: ReaderTheme
    private var typography: TypographyConfig
    private var metrics: PageMetrics?
    private var highlights: [Highlight] = []

    private var position = Position(chapter: 0, page: 0)
    /// 阅读锚点：章内 UTF-16 偏移。换字号、转屏时以它为准，翻页后才更新，避免来回调整时位置漂移。
    private var anchorOffset = 0

    private var currentView = CoreTextPageView()
    private var incomingView = CoreTextPageView()
    private let spinner = UIActivityIndicatorView(style: .medium)
    /// 仿真翻页时盖在最上面的那张纸；设备不支持 Metal 时为空，退回“覆盖”。
    private let curl = PageCurlView()
    /// 覆盖翻页时压在下层那一页上的阴影。
    private let dimView = UIView()

    // 翻页动画状态
    /// 这一次翻页用的方式，翻到一半改设置也不受影响。
    private var turnStyle: PageTurnStyle = .curl
    private var animator: UIViewPropertyAnimator?
    private var turnDirection: Direction?
    private var turnTarget: Position?
    private var isDragging = false
    private var animatorCommits = false
    private var draggedHandle: CoreTextPageView.HandleKind?
    private var selectionAnchor: NSRange?
    private let impact = UIImpactFeedbackGenerator(style: .light)
    private let selectionFeedback = UISelectionFeedbackGenerator()

    init(
        repository: BookRepository, fontRegistry: FontRegistry, theme: ReaderTheme, typography: TypographyConfig,
        parser: any TXTParserProtocol = TXTParser()
    ) {
        self.repository = repository
        self.fontRegistry = fontRegistry
        self.theme = theme
        self.typography = typography
        self.parser = parser
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.clipsToBounds = true
        view.backgroundColor = theme.background
        for page in [incomingView, currentView] {
            page.frame = view.bounds
            page.show(nil, theme: theme, marks: [])
            view.addSubview(page)
        }
        incomingView.isHidden = true
        currentView.accessibilityIdentifier = "txt.page"
        dimView.backgroundColor = .black
        dimView.isUserInteractionEnabled = false
        dimView.isHidden = true
        view.addSubview(dimView)
        if let curl {
            curl.frame = view.bounds
            curl.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            view.addSubview(curl)
        }

        spinner.color = theme.secondary
        spinner.hidesWhenStopped = true
        spinner.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(spinner)
        NSLayoutConstraint.activate([
            spinner.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: view.centerYAnchor),
        ])

        let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan))
        pan.maximumNumberOfTouches = 1
        pan.delegate = self
        view.addGestureRecognizer(pan)
        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap))
        tap.delegate = self
        view.addGestureRecognizer(tap)
        let press = UILongPressGestureRecognizer(target: self, action: #selector(handleLongPress))
        press.minimumPressDuration = 0.38
        press.delegate = self
        view.addGestureRecognizer(press)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        relayoutIfNeeded()
    }

    override func viewSafeAreaInsetsDidChange() {
        super.viewSafeAreaInsetsDidChange()
        relayoutIfNeeded()
    }

    // MARK: 打开

    func loadBook(_ book: Book, initialLocatorJSON: String?) async throws {
        self.book = book
        let url = book.fileURL
        guard FileManager.default.fileExists(atPath: url.path) else { throw TXTEngineError.missingFile }
        let repository = repository
        let parser = parser

        let showSpinner = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 180_000_000)
            if !Task.isCancelled { self?.spinner.startAnimating() }
        }
        defer {
            showSpinner.cancel()
            spinner.stopAnimating()
        }

        let loaded = try await Task.detached(priority: .userInitiated) { () -> (TXTDocument, [Highlight]) in
            let length = (try FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.intValue ?? 0
            var chapters = try repository.chapters(bookId: book.id)
            if !TXTDocument.isValid(chapters, fileLength: length) {
                let result = try parser.parse(fileAt: url, bookId: book.id)
                try repository.replaceChapters(result.chapters, bookId: book.id, wordCount: result.wordCount)
                chapters = result.chapters
            }
            return (try TXTDocument(url: url, chapters: chapters), try repository.highlights(bookId: book.id))
        }.value

        document = loaded.0
        highlights = loaded.1
        let locator = TXTLocator(json: initialLocatorJSON)
        let chapter = min(max(0, locator?.chapterIndex ?? 0), loaded.0.chapters.count - 1)
        position = Position(chapter: chapter, page: 0)
        anchorOffset = locator?.utf16Offset ?? 0
        metrics = nil
        view.layoutIfNeeded()
        relayoutIfNeeded()
    }

    func apply(theme: ReaderTheme, typography: TypographyConfig) {
        let typography = typography.clamped()
        let needsLayout = typography.fontID != self.typography.fontID
            || typography.fontSize != self.typography.fontSize
            || typography.lineHeightMultiple != self.typography.lineHeightMultiple
            || typography.horizontalMargin != self.typography.horizontalMargin
        self.theme = theme
        self.typography = typography
        guard isViewLoaded else { return }
        view.backgroundColor = theme.background
        spinner.color = theme.secondary
        finishTurnImmediately()
        if needsLayout {
            metrics = nil
            relayoutIfNeeded()
        } else {
            currentView.update(theme: theme, marks: marks(forChapter: position.chapter))
        }
    }

    // MARK: 排版

    private func relayoutIfNeeded() {
        guard document != nil, view.bounds.width > 0, view.bounds.height > 0 else {
            for page in [currentView, incomingView] where page.frame.size != view.bounds.size { page.frame = view.bounds }
            return
        }
        let new = PageMetrics(pageSize: view.bounds.size, safeArea: view.windowSafeArea, horizontalMargin: typography.horizontalMargin)
        guard new != metrics else { return }
        finishTurnImmediately()
        metrics = new
        guard let layout = layout(forChapter: position.chapter) else { return }
        position.page = layout.pageIndex(containing: min(anchorOffset, max(0, layout.text.length - 1)))
        showCurrentPage()
        engineDelegate?.engineDidClearSelection(self)
    }

    private func layoutKey(_ chapter: Int) -> ChapterLayoutCache.Key? {
        metrics.map { .init(chapterIndex: chapter, contentSize: $0.contentRect.size, typography: typography) }
    }

    private func layout(forChapter index: Int) -> ChapterLayout? {
        guard let document, document.chapters.indices.contains(index), let key = layoutKey(index) else { return nil }
        if let cached = cache[key] { return cached }
        let layout = CoreTextPaginator.layout(
            chapter: document.text(ofChapter: index),
            font: fontRegistry.uiFont(id: typography.fontID, size: typography.fontSize),
            typography: typography, contentSize: key.contentSize
        )
        cache[key] = layout
        return layout
    }

    /// 后台把前后各一章排好，翻到章末时不卡。
    private func preloadNeighbors() {
        guard let document else { return }
        let font = fontRegistry.uiFont(id: typography.fontID, size: typography.fontSize)
        let typography = typography
        let cache = cache
        for index in [position.chapter + 1, position.chapter - 1] {
            guard document.chapters.indices.contains(index), let key = layoutKey(index), cache[key] == nil else { continue }
            Task.detached(priority: .utility) {
                guard cache[key] == nil else { return }
                cache[key] = CoreTextPaginator.layout(
                    chapter: document.text(ofChapter: index), font: font, typography: typography, contentSize: key.contentSize
                )
            }
        }
    }

    private func content(at position: Position) -> TXTPageContent? {
        guard let document, let metrics, let layout = layout(forChapter: position.chapter), !layout.pages.isEmpty else { return nil }
        let index = min(max(0, position.page), layout.pages.count - 1)
        return TXTPageContent(
            layout: layout, chapterIndex: position.chapter, pageIndex: index,
            progression: progression(document: document, layout: layout, chapter: position.chapter, page: index),
            metrics: metrics
        )
    }

    private func progression(document: TXTDocument, layout: ChapterLayout, chapter: Int, page: Int) -> Double {
        // 全书最后一页显示 100%。
        if chapter == document.chapters.count - 1, page == layout.pages.count - 1 { return 1 }
        let fraction = layout.text.length > 0 ? Double(layout.pages[page].location) / Double(layout.text.length) : 0
        return document.progression(chapter: chapter, fraction: fraction)
    }

    private func marks(forChapter chapter: Int) -> [CoreTextPageView.Mark] {
        highlights.compactMap { highlight in
            guard let locator = TXTLocator(json: highlight.locatorJSON), locator.chapterIndex == chapter, let length = locator.utf16Length else { return nil }
            return .init(
                id: highlight.id, range: NSRange(location: locator.utf16Offset, length: length),
                color: UIColor(hex: highlight.colorHex), hasNote: !(highlight.note ?? "").isEmpty
            )
        }
    }

    private func showCurrentPage(notify: Bool = true) {
        currentView.transform = .identity
        currentView.frame = view.bounds
        currentView.showsEdge = false
        incomingView.transform = .identity
        incomingView.frame = view.bounds
        incomingView.isHidden = true
        currentView.show(content(at: position), theme: theme, marks: marks(forChapter: position.chapter))
        if notify { notifyProgress() }
        preloadNeighbors()
    }

    private func notifyProgress() {
        guard let content = currentView.content, let json = currentLocatorJSON else { return }
        engineDelegate?.engine(self, didUpdateProgress: content.progression, chapterTitle: content.layout.title, locatorJSON: json)
        engineDelegate?.engineDidFinishPageTurn(self)
    }

    // MARK: 位置

    var currentLocatorJSON: String? {
        guard document != nil else { return nil }
        return TXTLocator(chapterIndex: position.chapter, utf16Offset: anchorOffset).json
    }

    private func neighbor(_ direction: Direction) -> Position? {
        guard let document, let layout = layout(forChapter: position.chapter) else { return nil }
        switch direction {
        case .forward:
            if position.page + 1 < layout.pages.count { return Position(chapter: position.chapter, page: position.page + 1) }
            return position.chapter + 1 < document.chapters.count ? Position(chapter: position.chapter + 1, page: 0) : nil
        case .backward:
            if position.page > 0 { return Position(chapter: position.chapter, page: position.page - 1) }
            guard position.chapter > 0, let previous = self.layout(forChapter: position.chapter - 1) else { return nil }
            return Position(chapter: position.chapter - 1, page: previous.pages.count - 1)
        }
    }

    private func go(to chapter: Int, offset: Int) {
        guard let document else { return }
        finishTurnImmediately()
        let chapter = min(max(0, chapter), document.chapters.count - 1)
        guard let layout = layout(forChapter: chapter) else { return }
        anchorOffset = min(max(0, offset), max(0, layout.text.length - 1))
        position = Position(chapter: chapter, page: layout.pageIndex(containing: anchorOffset))
        engineDelegate?.engineDidClearSelection(self)
        showCurrentPage()
    }

    func fetchTableOfContents() async -> [TOCItem] {
        guard let document else { return [] }
        let isVolume: (String) -> Bool = { title in
            title.range(of: "^(第[^ 章节節回]{1,8}[卷部集篇]|卷)", options: .regularExpression) != nil
        }
        let hasVolumes = document.chapters.contains { isVolume($0.title) }
        return document.chapters.map { chapter in
            TOCItem(
                id: "\(chapter.chapterIndex)", title: chapter.title,
                level: hasVolumes && !isVolume(chapter.title) ? 1 : 0,
                locatorJSON: TXTLocator(chapterIndex: chapter.chapterIndex, utf16Offset: 0).json,
                progression: document.progression(chapter: chapter.chapterIndex, fraction: 0)
            )
        }
    }

    func navigate(toLocatorJSON locatorJSON: String) async {
        guard let locator = TXTLocator(json: locatorJSON) else { return }
        go(to: locator.chapterIndex, offset: locator.utf16Offset)
    }

    func navigate(toProgression progression: Double) async {
        guard let document else { return }
        let target = document.locate(progression: progression)
        guard let layout = layout(forChapter: target.chapter) else { return }
        go(to: target.chapter, offset: Int(Double(layout.text.length) * target.fraction))
    }

    func chapterTitle(atProgression progression: Double) -> String? {
        guard let document else { return nil }
        return document.chapters[document.locate(progression: progression).chapter].title
    }

    func currentExcerpt() async -> String {
        guard let content = currentView.content else { return "" }
        let page = content.page
        let text = content.layout.text.substring(with: NSRange(location: page.location, length: min(page.length, 60)))
        return text.replacingOccurrences(of: "\n", with: " ")
    }

    // MARK: 划线

    func addHighlight(_ highlight: Highlight) {
        highlights.removeAll { $0.id == highlight.id }
        highlights.append(highlight)
        currentView.update(theme: theme, marks: marks(forChapter: position.chapter))
        engineDelegate?.engineDidFinishPageTurn(self)
    }

    func removeHighlight(id: String) {
        highlights.removeAll { $0.id == id }
        currentView.update(theme: theme, marks: marks(forChapter: position.chapter))
        engineDelegate?.engineDidFinishPageTurn(self)
    }

    func clearSelection() {
        guard currentView.selection != nil else { return }
        currentView.setSelection(nil)
        engineDelegate?.engineDidClearSelection(self)
    }

    // MARK: 翻页

    func goNextPage() { turn(.forward) }
    func goPreviousPage() { turn(.backward) }

    /// 仿真翻页需要 Metal；用户在系统里打开了“减弱动态效果”时也不卷纸。
    private var effectiveStyle: PageTurnStyle {
        let canCurl = curl != nil && !UIAccessibility.isReduceMotionEnabled
        return typography.pageTurnStyle == .curl && !canCurl ? .cover : typography.pageTurnStyle
    }

    private var isTurnAnimating: Bool { animator != nil || curl?.isSettling == true }

    private func turn(_ direction: Direction) {
        clearSelection()
        // 连续快速点按时，立刻完成上一次动画再开始新的，不丢页。
        finishTurnImmediately()
        guard beginTurn(direction) else { return bounceAtBoundary(direction) }
        if UIAccessibility.isReduceMotionEnabled {
            commitTurn()
        } else if turnStyle == .curl, let curl {
            animatorCommits = true
            curl.play { [weak self] in self?.commitTurn() }
        } else {
            animateTurn(commit: true, velocity: 0)
        }
    }

    /// `start` 是手指按下的位置，点按或音量键翻页时为空。
    private func beginTurn(_ direction: Direction, from start: CGPoint? = nil) -> Bool {
        guard let target = neighbor(direction), let content = content(at: target) else { return false }
        turnDirection = direction
        turnTarget = target
        incomingView.transform = .identity
        incomingView.frame = view.bounds
        incomingView.show(content, theme: theme, marks: marks(forChapter: target.chapter))
        incomingView.isHidden = false
        turnStyle = effectiveStyle
        let sheet = direction == .forward ? currentView : incomingView
        let below = direction == .forward ? incomingView : currentView
        if turnStyle == .curl, let curl {
            if curl.begin(direction: direction, from: start, theme: theme, draw: { _ in sheet.draw(sheet.bounds) }) {
                view.bringSubviewToFront(below)
                view.bringSubviewToFront(curl)
            } else {
                turnStyle = .cover
            }
        }
        if turnStyle == .cover {
            dimView.frame = view.bounds
            dimView.isHidden = false
            view.bringSubviewToFront(dimView)
            view.bringSubviewToFront(sheet)
            sheet.showsEdge = true
        }
        setTurnProgress(0)
        return true
    }

    /// `progress` 0 = 还没翻，1 = 翻完。
    private func setTurnProgress(_ progress: CGFloat) {
        guard let direction = turnDirection else { return }
        let width = view.bounds.width
        let sign: CGFloat = direction == .forward ? -1 : 1
        switch turnStyle {
        case .curl:
            break
        case .slide:
            currentView.transform = CGAffineTransform(translationX: sign * width * progress, y: 0)
            incomingView.transform = CGAffineTransform(translationX: sign * width * (progress - 1), y: 0)
        case .cover:
            // 多移出一点，把纸边和投影也带出屏幕。
            let travel = width + SheetEdgeView.width
            dimView.alpha = (theme.isDark ? 0.5 : 0.3) * (direction == .forward ? 1 - progress : progress)
            if direction == .forward {
                currentView.transform = CGAffineTransform(translationX: -travel * progress, y: 0)
                incomingView.transform = .identity
            } else {
                currentView.transform = .identity
                incomingView.transform = CGAffineTransform(translationX: -travel * (1 - progress), y: 0)
            }
        }
    }

    private func animateTurn(commit: Bool, velocity: CGFloat) {
        if turnStyle == .curl, let curl {
            animatorCommits = commit
            curl.settle(commit: commit, velocity: velocity) { [weak self] in
                guard let self else { return }
                commit ? commitTurn() : cancelTurn()
            }
            return
        }
        let timing = UISpringTimingParameters(mass: 1, stiffness: 230, damping: 30, initialVelocity: CGVector(dx: velocity, dy: 0))
        let animator = UIViewPropertyAnimator(duration: 0, timingParameters: timing)
        animator.addAnimations { [weak self] in self?.setTurnProgress(commit ? 1 : 0) }
        animator.addCompletion { [weak self] _ in
            guard let self, self.animator === animator else { return }
            self.animator = nil
            commit ? commitTurn() : cancelTurn()
        }
        animatorCommits = commit
        self.animator = animator
        animator.startAnimation()
    }

    private func commitTurn() {
        guard let target = turnTarget else { return }
        swap(&currentView, &incomingView)
        currentView.accessibilityIdentifier = "txt.page"
        incomingView.accessibilityIdentifier = nil
        position = target
        anchorOffset = currentView.content?.page.location ?? 0
        endTurn()
        notifyProgress()
        preloadNeighbors()
    }

    private func cancelTurn() { endTurn() }

    private func endTurn() {
        turnDirection = nil
        turnTarget = nil
        for page in [currentView, incomingView] {
            page.transform = .identity
            page.frame = view.bounds
            page.showsEdge = false
        }
        incomingView.isHidden = true
        dimView.isHidden = true
        view.bringSubviewToFront(currentView)
        if let curl {
            curl.end()
            view.bringSubviewToFront(curl)
        }
        view.bringSubviewToFront(spinner)
    }

    private func finishTurnImmediately() {
        guard turnDirection != nil else { return }
        let commits = isTurnAnimating && animatorCommits
        if let running = animator {
            animator = nil
            running.stopAnimation(true)
        }
        commits ? commitTurn() : cancelTurn()
    }

    private func bounceAtBoundary(_ direction: Direction) {
        impact.impactOccurred(intensity: 0.6)
        engineDelegate?.engine(self, didReachBoundaryAtEnd: direction == .forward)
        guard !UIAccessibility.isReduceMotionEnabled else { return }
        let offset: CGFloat = direction == .forward ? -14 : 14
        UIView.animate(withDuration: 0.12, animations: {
            self.currentView.transform = CGAffineTransform(translationX: offset, y: 0)
        }, completion: { _ in
            UIView.animate(withDuration: 0.4, delay: 0, usingSpringWithDamping: 0.75, initialSpringVelocity: 0) {
                self.currentView.transform = .identity
            }
        })
    }

    // MARK: 手势

    @objc private func handlePan(_ gesture: UIPanGestureRecognizer) {
        let point = gesture.location(in: view)
        if gesture.state == .began, let handle = currentView.handle(at: startPoint(of: gesture)) {
            draggedHandle = handle
            selectionAnchor = currentView.selection
        }
        if draggedHandle != nil { return dragHandle(gesture, point: point) }

        dragPage(gesture.state, start: startPoint(of: gesture), point: point, velocity: gesture.velocity(in: view).x)
    }

    /// 手指带着纸走。拆成独立的一步，测试也能照着走一遍。
    func dragPage(_ state: UIGestureRecognizer.State, start: CGPoint, point: CGPoint, velocity: CGFloat) {
        let translation = point.x - start.x
        let width = max(1, view.bounds.width)
        switch state {
        case .began:
            clearSelection()
            finishTurnImmediately()
            isDragging = true
        case .changed:
            guard isDragging else { return }
            let direction: Direction = translation < 0 ? .forward : .backward
            if let active = turnDirection, active != direction { cancelTurn() }
            if turnDirection == nil, translation != 0, !beginTurn(direction, from: start) {
                // 首页或末页：给一点橡皮筋阻力。
                currentView.transform = CGAffineTransform(translationX: translation * 0.18, y: 0)
                return
            }
            setTurnProgress(min(1, abs(translation) / width))
            if turnStyle == .curl { curl?.drag(to: point) }
        case .ended, .cancelled, .failed:
            guard isDragging else { return }
            isDragging = false
            guard let direction = turnDirection else {
                if currentView.transform != .identity {
                    if state == .ended, abs(translation) > 50 {
                        engineDelegate?.engine(self, didReachBoundaryAtEnd: translation < 0)
                    }
                    UIView.animate(withDuration: 0.35, delay: 0, usingSpringWithDamping: 0.8, initialSpringVelocity: 0) {
                        self.currentView.transform = .identity
                    }
                }
                return
            }
            let progress = min(1, abs(translation) / width)
            let speed = direction == .forward ? -velocity : velocity
            // 甩得快，或者拖过三分之一，就翻过去；中途往回甩则取消。
            let commit = state == .ended && (speed > 260 || (progress > 0.33 && speed > -120))
            let remaining = commit ? 1 - progress : progress
            let relative = remaining > 0.01 ? (commit ? speed : -speed) / (width * remaining) : 0
            animateTurn(commit: commit, velocity: min(12, max(0, relative)))
        default:
            break
        }
    }

    private func startPoint(of gesture: UIPanGestureRecognizer) -> CGPoint {
        let point = gesture.location(in: view)
        let translation = gesture.translation(in: view)
        return CGPoint(x: point.x - translation.x, y: point.y - translation.y)
    }

    private func dragHandle(_ gesture: UIPanGestureRecognizer, point: CGPoint) {
        switch gesture.state {
        case .began, .changed:
            guard let range = currentView.selection, let kind = draggedHandle else { return }
            // 手指会挡住文字，命中点上移半行。
            let target = CGPoint(x: point.x, y: point.y - (kind == .end ? typography.lineHeight * 0.5 : -typography.lineHeight * 0.2))
            guard let offset = currentView.textOffset(at: target, nearest: true) else { return }
            let end = range.location + range.length
            var updated = range
            switch kind {
            case .start where offset < end: updated = NSRange(location: offset, length: end - offset)
            case .end where offset > range.location: updated = NSRange(location: range.location, length: offset - range.location)
            default: break
            }
            if updated != range {
                currentView.setSelection(updated)
                selectionFeedback.selectionChanged()
            }
        default:
            draggedHandle = nil
            reportSelection()
        }
    }

    @objc private func handleTap(_ gesture: UITapGestureRecognizer) {
        guard gesture.state == .ended, document != nil else { return }
        let point = gesture.location(in: view)
        if currentView.selection != nil { return clearSelection() }
        if !isTurnAnimating, let hit = currentView.mark(at: point) {
            engineDelegate?.engine(self, didTapHighlight: hit.mark.id, rect: view.convert(hit.rect, to: view.superview))
            return
        }
        switch TapZone.zone(for: point.x, width: view.bounds.width) {
        case .previous: turn(.backward)
        case .next: turn(.forward)
        case .menu: engineDelegate?.engineDidToggleHUD(self)
        }
    }

    @objc private func handleLongPress(_ gesture: UILongPressGestureRecognizer) {
        let point = gesture.location(in: view)
        switch gesture.state {
        case .began:
            finishTurnImmediately()
            guard let range = currentView.wordRange(at: point) else { return }
            impact.impactOccurred()
            selectionAnchor = range
            currentView.setSelection(range)
            engineDelegate?.engineDidClearSelection(self)
        case .changed:
            guard let anchor = selectionAnchor, let offset = currentView.textOffset(at: point, nearest: true) else { return }
            let start = min(anchor.location, offset)
            let end = max(anchor.location + anchor.length, offset)
            let updated = NSRange(location: start, length: end - start)
            if updated != currentView.selection {
                currentView.setSelection(updated)
                selectionFeedback.selectionChanged()
            }
        case .ended, .cancelled:
            selectionAnchor = nil
            reportSelection()
        default:
            break
        }
    }

    private func reportSelection() {
        guard let range = currentView.selection, let bounds = currentView.selectionBounds, let content = currentView.content else { return }
        let locator = TXTLocator(chapterIndex: content.chapterIndex, utf16Offset: range.location, utf16Length: range.length)
        engineDelegate?.engine(self, didSelectText: ReaderTextSelection(
            text: content.layout.text.substring(with: range), locatorJSON: locator.json,
            boundingRectInContainer: view.convert(bounds, to: view.superview)
        ))
    }
}

extension TXTEngineViewController: UIGestureRecognizerDelegate {
    func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool {
        guard document != nil else { return false }
        // 选字时手指下的小范围移动不触发翻页；竖直滑动也不触发。
        if let pan = gesture as? UIPanGestureRecognizer {
            if currentView.handle(at: startPoint(of: pan)) != nil { return true }
            let velocity = pan.velocity(in: view)
            return abs(velocity.x) > abs(velocity.y)
        }
        return true
    }

    func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        // 贴着屏幕最底边的触摸多半是系统的上滑手势。
        guard gesture is UITapGestureRecognizer else { return true }
        return touch.location(in: view).y < view.bounds.height - 12
    }
}
