import Combine
import UIKit

/// 阅读页宿主：下面是引擎，上面是玻璃菜单。只通过 `ReaderEngine` 协议与引擎打交道。
final class ReaderContainerViewController: UIViewController {
    let book: Book
    private let container: AppContainer
    private var repository: BookRepository { container.repository }
    private var themeStore: ThemeStore { container.themeStore }

    private let engine: any ReaderEngine
    /// 只放引擎，供玻璃采样；所有浮层都不在它里面。
    private let engineHost = UIView()
    private(set) lazy var sampler = BackdropSampler(source: engineHost)
    private lazy var topHUD = ReaderTopHUD(sampler: sampler)
    private lazy var bottomHUD = ReaderBottomHUD(sampler: sampler)
    private lazy var bubble = SelectionBubbleView(sampler: sampler)
    private let toast = ToastView()
    private weak var openPanel: GlassPanelViewController?

    private(set) var isHUDVisible = false
    private var hudAnimator: UIViewPropertyAnimator?

    private var progression = 0.0
    private var chapterTitle: String?
    private var locatorJSON: String?
    private var highlights: [Highlight] = []
    private var bookmarks: [Bookmark] = []
    private var pageBookmarkID: String?

    private var saveTask: Task<Void, Never>?
    private var clock = ReadingClock()
    private var clockTimer: Timer?
    private var volumePaginator: VolumeButtonPaginator?
    private var warnedLowBattery = false
    private var subscriptions = Set<AnyCancellable>()
    private(set) var isLoaded = false

    /// 退出动作由外层注入（播放封面收回动画）。
    var onExit: (() -> Void)?

    init(book: Book, container: AppContainer) {
        self.book = book
        self.container = container
        switch book.format {
        case .txt:
            engine = TXTEngineViewController(
                repository: container.repository, fontRegistry: container.fontRegistry,
                theme: container.themeStore.theme, typography: container.themeStore.typography
            )
        case .epub:
            engine = ReadiumEngineViewController(
                repository: container.repository, fontRegistry: container.fontRegistry,
                theme: container.themeStore.theme, typography: container.themeStore.typography
            )
        }
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    // MARK: 系统栏

    override var preferredStatusBarStyle: UIStatusBarStyle { themeStore.theme.statusBarStyle }
    override var prefersStatusBarHidden: Bool { true }
    override var prefersHomeIndicatorAutoHidden: Bool { !isHUDVisible }
    /// 从底边上滑先唤出提示条，避免看书时误触退出。
    override var preferredScreenEdgesDeferringSystemGestures: UIRectEdge { isHUDVisible ? [] : .bottom }

    // MARK: 生命周期

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = themeStore.theme.background
        engineHost.frame = view.bounds
        engineHost.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(engineHost)
        engine.engineDelegate = self
        addChild(engine)
        engine.view.frame = engineHost.bounds
        engine.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        engineHost.addSubview(engine.view)
        engine.didMove(toParent: self)

        buildHUD()
        bindSettings()
        observeSystem()
        Task { await load() }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        startClock()
        updateVolumePaginator()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        flush()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        // 字体管理等页面盖上来时也会走到这里，回来后会重新开始。
        volumePaginator?.stop()
        pauseClock()
    }

    override func viewWillTransition(to size: CGSize, with coordinator: any UIViewControllerTransitionCoordinator) {
        super.viewWillTransition(to: size, with: coordinator)
        bubble.hide()
        engine.clearSelection()
        coordinator.animate(alongsideTransition: nil) { [weak self] _ in
            guard let self else { return }
            sampler.markDirty()
            if isGlassVisible { sampler.update(.now) }
        }
    }

    override func didReceiveMemoryWarning() {
        super.didReceiveMemoryWarning()
        if !isGlassVisible { sampler.purge() }
    }

    // MARK: 载入

    private func load() async {
        let id = book.id
        do {
            let saved = try await repository.perform { repository -> (ReadingProgress?, [Highlight], [Bookmark]) in
                try repository.markOpened(id: id)
                return (try repository.progress(bookId: id), try repository.highlights(bookId: id), try repository.bookmarks(bookId: id))
            }
            highlights = saved.1
            bookmarks = saved.2
            try await engine.loadBook(book, initialLocatorJSON: saved.0?.locatorJSON)
            isLoaded = true
        } catch {
            let alert = UIAlertController(title: "打不开《\(book.title)》", message: error.localizedDescription, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "返回书架", style: .default) { [weak self] _ in self?.exit() })
            present(alert, animated: true)
        }
    }

    private func bindSettings() {
        themeStore.$theme.combineLatest(themeStore.$typography)
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] theme, typography in self?.apply(theme: theme, typography: typography) }
            .store(in: &subscriptions)
        themeStore.$volumeKeysEnabled
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.updateVolumePaginator() }
            .store(in: &subscriptions)
        applyToHUD(theme: themeStore.theme)
    }

    private func apply(theme: ReaderTheme, typography: TypographyConfig) {
        view.backgroundColor = theme.background
        bubble.hide()
        engine.apply(theme: theme, typography: typography)
        applyToHUD(theme: theme)
        setNeedsStatusBarAppearanceUpdate()
        sampler.markDirty()
        // 等正文按新主题画完这一帧，再给玻璃重新采样。
        DispatchQueue.main.async { [weak self] in
            guard let self, isGlassVisible else { return }
            CATransaction.flush()
            sampler.update(.now)
        }
    }

    private func applyToHUD(theme: ReaderTheme) {
        overrideUserInterfaceStyle = theme.interfaceStyle
        topHUD.apply(theme: theme)
        bottomHUD.apply(theme: theme)
        toast.apply(theme: theme)
        openPanel?.apply(theme: theme)
    }

    // MARK: 菜单

    private var isGlassVisible: Bool { isHUDVisible || bubble.isShowing || openPanel != nil }

    private func buildHUD() {
        for hud in [topHUD, bottomHUD, toast] as [UIView] {
            hud.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(hud)
        }
        view.addSubview(bubble)
        topHUD.isHidden = true
        bottomHUD.isHidden = true
        let safe = view.safeAreaLayoutGuide
        let bottomWidth = bottomHUD.widthAnchor.constraint(equalTo: safe.widthAnchor, constant: -24)
        bottomWidth.priority = .defaultHigh
        NSLayoutConstraint.activate([
            topHUD.topAnchor.constraint(equalTo: safe.topAnchor, constant: 6),
            topHUD.leadingAnchor.constraint(equalTo: safe.leadingAnchor, constant: 16),
            topHUD.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -16),
            bottomHUD.bottomAnchor.constraint(equalTo: safe.bottomAnchor, constant: -6),
            bottomHUD.centerXAnchor.constraint(equalTo: safe.centerXAnchor),
            bottomHUD.widthAnchor.constraint(lessThanOrEqualToConstant: 520),
            bottomWidth,
            toast.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            toast.bottomAnchor.constraint(equalTo: safe.bottomAnchor, constant: -40),
            toast.widthAnchor.constraint(lessThanOrEqualTo: view.widthAnchor, constant: -48),
        ])

        topHUD.backButton.onTap { [weak self] in self?.exit() }
        topHUD.bookmarkButton.onTap { [weak self] in self?.toggleBookmark() }
        bottomHUD.tocButton.onTap { [weak self] in self?.showTableOfContents() }
        bottomHUD.nightButton.onTap { [weak self] in self?.themeStore.toggleDayNight() }
        bottomHUD.appearanceButton.onTap { [weak self] in self?.showAppearance() }
        bottomHUD.slider.onChange = { [weak self] value in
            guard let self else { return }
            bottomHUD.update(title: engine.chapterTitle(atProgression: Double(value)), progression: Double(value), movesSlider: false)
            sampler.update(.continuous)
        }
        bottomHUD.slider.onCommit = { [weak self] value in
            guard let self else { return }
            Task { await self.engine.navigate(toProgression: Double(value)) }
        }
    }

    func setHUDVisible(_ visible: Bool) {
        guard visible != isHUDVisible else { return }
        isHUDVisible = visible
        let huds: [UIView] = [topHUD, bottomHUD]
        let glasses = topHUD.glassViews + [bottomHUD.glass]
        if visible {
            bubble.hide()
            engine.clearSelection()
            // 菜单出现前的一瞬间先拍好背景。
            sampler.update(.now)
            topHUD.updateStatus()
            bottomHUD.update(title: chapterTitle, progression: progression)
            refreshBookmarkState()
        }
        if hudAnimator == nil, visible {
            for hud in huds {
                hud.isHidden = false
                hud.alpha = 0
            }
            view.layoutIfNeeded()
            topHUD.transform = CGAffineTransform(translationX: 0, y: -26)
            bottomHUD.transform = CGAffineTransform(translationX: 0, y: 40)
        }
        if let running = hudAnimator {
            // 出现到一半又收回：从当前位置接着走，不闪。
            running.stopAnimation(true)
            glasses.forEach { $0.sleep() }
        }
        let timing = UISpringTimingParameters(mass: 1, stiffness: 300, damping: visible ? 25 : 32, initialVelocity: .zero)
        let animator = UIViewPropertyAnimator(duration: 0, timingParameters: timing)
        animator.addAnimations {
            for hud in huds { hud.alpha = visible ? 1 : 0 }
            self.topHUD.transform = visible ? .identity : CGAffineTransform(translationX: 0, y: -26)
            self.bottomHUD.transform = visible ? .identity : CGAffineTransform(translationX: 0, y: 40)
        }
        glasses.forEach { $0.wake() }
        animator.addCompletion { [weak self] _ in
            guard let self, hudAnimator === animator else { return }
            hudAnimator = nil
            glasses.forEach { $0.sleep() }
            if !visible { huds.forEach { $0.isHidden = true } }
        }
        hudAnimator = animator
        animator.startAnimation()
        setNeedsUpdateOfHomeIndicatorAutoHidden()
        setNeedsUpdateOfScreenEdgesDeferringSystemGestures()
        UIAccessibility.post(notification: .screenChanged, argument: visible ? topHUD.backButton : nil)
    }

    /// 所有玻璃都在休眠（供测试检查）。
    var isEveryGlassAsleep: Bool {
        (topHUD.glassViews + [bottomHUD.glass]).allSatisfy(\.isAsleep) && (openPanel?.panel.isAsleep ?? true)
    }

    private func present(panel: GlassPanelViewController) {
        guard openPanel == nil else { return }
        setHUDVisible(false)
        sampler.update(.now)
        openPanel = panel
        addChild(panel)
        panel.view.frame = view.bounds
        panel.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(panel.view)
        panel.didMove(toParent: self)
        panel.onClose = { [weak self] in self?.openPanel = nil }
        panel.open()
    }

    private func showTableOfContents() {
        Task {
            let items = await engine.fetchTableOfContents()
            let drawer = TOCDrawerViewController(
                bookTitle: book.title, items: items, currentTitle: chapterTitle, progression: progression,
                bookmarks: bookmarks, highlights: highlights, sampler: sampler, themeStore: themeStore
            )
            drawer.onSelect = { [weak self] json in
                guard let self else { return }
                Task { await self.engine.navigate(toLocatorJSON: json) }
            }
            drawer.onDeleteBookmark = { [weak self] id in self?.deleteBookmark(id) }
            drawer.onDeleteHighlight = { [weak self] id in self?.deleteHighlight(id) }
            present(panel: drawer)
        }
    }

    private func showAppearance() {
        let sheet = AppearanceSheetViewController(
            sampler: sampler, themeStore: themeStore, fontRegistry: container.fontRegistry, showsPageTurnStyle: book.format == .txt
        )
        sheet.onManageFonts = { [weak self] in self?.showFontManagement() }
        present(panel: sheet)
    }

    private func showFontManagement() {
        let fonts = FontManagementViewController(container: container)
        fonts.navigationItem.leftBarButtonItem = UIBarButtonItem(systemItem: .done, primaryAction: UIAction { [weak fonts] _ in
            fonts?.dismiss(animated: true)
        })
        let navigation = UINavigationController(rootViewController: fonts)
        navigation.overrideUserInterfaceStyle = themeStore.theme.interfaceStyle
        present(navigation, animated: true)
    }

    private func exit() {
        flush()
        onExit?()
    }

    /// 收回动画开始前调用：立刻藏好浮层，画面只剩正文。
    func prepareForExitTransition() {
        hudAnimator?.stopAnimation(true)
        hudAnimator = nil
        isHUDVisible = false
        for view in [topHUD, bottomHUD, bubble, toast] as [UIView] { view.isHidden = true }
    }

    // MARK: 书签

    private func toggleBookmark() {
        if let id = pageBookmarkID { return deleteBookmark(id) }
        guard let json = engine.currentLocatorJSON else { return }
        let progression = progression
        let title = chapterTitle
        Task {
            let excerpt = await engine.currentExcerpt()
            let bookmark = Bookmark(bookId: book.id, locatorJSON: json, chapterTitle: title, excerpt: excerpt, progression: progression)
            try? await repository.perform { try $0.saveBookmark(bookmark) }
            bookmarks.append(bookmark)
            bookmarks.sort { $0.progression < $1.progression }
            refreshBookmarkState()
        }
    }

    private func deleteBookmark(_ id: String) {
        bookmarks.removeAll { $0.id == id }
        refreshBookmarkState()
        Task { try? await repository.perform { try $0.deleteBookmark(id: id) } }
    }

    private func refreshBookmarkState() {
        pageBookmarkID = bookmarks.first { $0.locatorJSON == engine.currentLocatorJSON || abs($0.progression - progression) < 1e-7 }?.id
        topHUD.isBookmarked = pageBookmarkID != nil
    }

    // MARK: 划线与批注

    private func handle(_ action: SelectionBubbleView.Action, selection: ReaderTextSelection) {
        switch action {
        case .highlight:
            addHighlight(from: selection, note: nil)
        case .note:
            let editor = NoteEditorViewController.wrapped(quote: selection.text, note: nil, theme: themeStore.theme) { [weak self] note in
                self?.addHighlight(from: selection, note: note.isEmpty ? nil : note)
            }
            dismissSelection()
            present(editor, animated: true)
        case .copy:
            UIPasteboard.general.string = selection.text
            dismissSelection()
            toast.show("已复制", busy: false)
        case .lookUp:
            dismissSelection()
            lookUp(selection.text)
        case .delete:
            break
        }
    }

    private func dismissSelection() {
        bubble.hide()
        engine.clearSelection()
    }

    private func lookUp(_ text: String) {
        let term = text.trimmingCharacters(in: .whitespacesAndNewlines)
        present(UIReferenceLibraryViewController(term: term), animated: true)
    }

    private func addHighlight(from selection: ReaderTextSelection, note: String?) {
        let highlight = Highlight(bookId: book.id, locatorJSON: selection.locatorJSON, selectedText: selection.text, note: note)
        dismissSelection()
        save(highlight)
    }

    private func save(_ highlight: Highlight) {
        highlights.removeAll { $0.id == highlight.id }
        highlights.append(highlight)
        engine.addHighlight(highlight)
        Task { try? await repository.perform { try $0.saveHighlight(highlight) } }
    }

    private func deleteHighlight(_ id: String) {
        highlights.removeAll { $0.id == id }
        engine.removeHighlight(id: id)
        Task { try? await repository.perform { try $0.deleteHighlight(id: id) } }
    }

    private func handle(_ action: SelectionBubbleView.Action, highlight: Highlight) {
        bubble.hide()
        switch action {
        case .note:
            let editor = NoteEditorViewController.wrapped(quote: highlight.selectedText, note: highlight.note, theme: themeStore.theme) { [weak self] note in
                var updated = highlight
                updated.note = note.isEmpty ? nil : note
                self?.save(updated)
            }
            present(editor, animated: true)
        case .copy:
            UIPasteboard.general.string = highlight.selectedText
            toast.show("已复制", busy: false)
        case .lookUp: lookUp(highlight.selectedText)
        case .delete: deleteHighlight(highlight.id)
        case .highlight: break
        }
    }

    private func showBubble(_ actions: [SelectionBubbleView.Action], over rect: CGRect, handler: @escaping (SelectionBubbleView.Action) -> Void) {
        setHUDVisible(false)
        // 先让选区高亮画出来，玻璃里才能看到它。
        sampler.markDirty()
        sampler.update(.now)
        bubble.show(actions, over: engineHost.convert(rect, to: view), in: view, theme: themeStore.theme, handler: handler)
    }

    // MARK: 进度与计时

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 400_000_000)
            guard !Task.isCancelled else { return }
            self?.saveProgress()
        }
    }

    private func saveProgress() {
        guard let locatorJSON else { return }
        let progress = ReadingProgress(bookId: book.id, locatorJSON: locatorJSON, progression: progression, updatedAt: Date())
        let repository = repository
        Task.detached(priority: .userInitiated) { try? repository.saveProgress(progress) }
    }

    /// 退出、切到后台前立刻存盘。
    private func flush() {
        saveTask?.cancel()
        if let locatorJSON {
            try? repository.saveProgress(ReadingProgress(bookId: book.id, locatorJSON: locatorJSON, progression: progression, updatedAt: Date()))
        }
        clock.tick(at: ProcessInfo.processInfo.systemUptime)
        saveReadingTime()
    }

    private func startClock() {
        clock.activity(at: ProcessInfo.processInfo.systemUptime)
        clockTimer?.invalidate()
        let timer = Timer(timeInterval: 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.clock.tick(at: ProcessInfo.processInfo.systemUptime)
                self.saveReadingTime()
                if self.isHUDVisible { self.topHUD.updateStatus() }
            }
        }
        // 允许系统把唤醒合并到一起，省电。
        timer.tolerance = 6
        RunLoop.main.add(timer, forMode: .common)
        clockTimer = timer
    }

    private func pauseClock() {
        clockTimer?.invalidate()
        clockTimer = nil
        clock.pause(at: ProcessInfo.processInfo.systemUptime)
        saveReadingTime()
    }

    private func saveReadingTime() {
        let seconds = clock.takeSeconds()
        guard seconds > 0 else { return }
        let id = book.id
        let repository = repository
        Task.detached(priority: .utility) { try? repository.addReadingSeconds(seconds, to: id) }
    }

    // MARK: 系统事件

    private func observeSystem() {
        let center = NotificationCenter.default
        center.publisher(for: UIApplication.willResignActiveNotification)
            .sink { [weak self] _ in
                self?.flush()
                self?.pauseClock()
            }
            .store(in: &subscriptions)
        center.publisher(for: UIApplication.didBecomeActiveNotification)
            .sink { [weak self] _ in
                guard let self, view.window != nil, presentedViewController == nil else { return }
                startClock()
            }
            .store(in: &subscriptions)
        center.publisher(for: UIDevice.batteryLevelDidChangeNotification)
            .merge(with: center.publisher(for: UIDevice.batteryStateDidChangeNotification))
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.batteryChanged() }
            .store(in: &subscriptions)
    }

    private func batteryChanged() {
        topHUD.updateStatus()
        let device = UIDevice.current
        guard device.batteryState == .unplugged, device.batteryLevel >= 0 else {
            warnedLowBattery = false
            return
        }
        if device.batteryLevel <= 0.2, !warnedLowBattery {
            warnedLowBattery = true
            toast.show("电量还剩 \(Int((device.batteryLevel * 100).rounded()))%", busy: false)
        }
    }

    private func updateVolumePaginator() {
        volumePaginator?.stop()
        volumePaginator = nil
        guard themeStore.volumeKeysEnabled, view.window != nil else { return }
        let paginator = VolumeButtonPaginator { [weak self] button in
            guard let self, openPanel == nil, presentedViewController == nil else { return }
            setHUDVisible(false)
            button == .down ? engine.goNextPage() : engine.goPreviousPage()
        }
        paginator.start(in: view)
        volumePaginator = paginator
    }

    // MARK: 外接键盘

    override var keyCommands: [UIKeyCommand]? {
        let next = [UIKeyCommand.inputRightArrow, UIKeyCommand.inputDownArrow, " "]
            .map { UIKeyCommand(input: $0, modifierFlags: [], action: #selector(nextByKeyboard)) }
        let previous = [UIKeyCommand.inputLeftArrow, UIKeyCommand.inputUpArrow]
            .map { UIKeyCommand(input: $0, modifierFlags: [], action: #selector(previousByKeyboard)) }
        for command in next + previous { command.wantsPriorityOverSystemBehavior = true }
        return next + previous
    }

    @objc private func nextByKeyboard() { engine.goNextPage() }
    @objc private func previousByKeyboard() { engine.goPreviousPage() }
}

extension ReaderContainerViewController: ReaderEngineDelegate {
    func engineDidToggleHUD(_ engine: any ReaderEngine) {
        guard isLoaded, openPanel == nil else { return }
        if bubble.isShowing { return bubble.hide() }
        setHUDVisible(!isHUDVisible)
    }

    func engine(_ engine: any ReaderEngine, didUpdateProgress progression: Double, chapterTitle: String?, locatorJSON: String) {
        self.progression = progression
        self.chapterTitle = chapterTitle
        self.locatorJSON = locatorJSON
        clock.activity(at: ProcessInfo.processInfo.systemUptime)
        scheduleSave()
        if isHUDVisible {
            bottomHUD.update(title: chapterTitle, progression: progression)
            refreshBookmarkState()
        }
    }

    func engine(_ engine: any ReaderEngine, didSelectText selection: ReaderTextSelection) {
        guard openPanel == nil else { return }
        showBubble([.highlight, .note, .copy, .lookUp], over: selection.boundingRectInContainer) { [weak self] action in
            self?.handle(action, selection: selection)
        }
    }

    func engineDidClearSelection(_ engine: any ReaderEngine) { bubble.hide() }

    func engineDidFinishPageTurn(_ engine: any ReaderEngine) {
        sampler.markDirty()
        guard isGlassVisible else { return }
        // 等新的一页真正画到屏幕上。
        DispatchQueue.main.async { [weak self] in
            guard let self, isGlassVisible else { return }
            CATransaction.flush()
            sampler.update(.now)
        }
    }

    func engine(_ engine: any ReaderEngine, didTapHighlight id: String, rect: CGRect) {
        guard let highlight = highlights.first(where: { $0.id == id }) else { return }
        showBubble([.note, .copy, .lookUp, .delete], over: rect) { [weak self] action in
            self?.handle(action, highlight: highlight)
        }
    }

    func engine(_ engine: any ReaderEngine, didReachBoundaryAtEnd atEnd: Bool) {
        toast.show(atEnd ? "已经是最后一页了" : "已经是第一页了", busy: false)
    }
}
