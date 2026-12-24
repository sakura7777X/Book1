import Metal
import ReadiumShared
@testable import LuminaReader
import XCTest

final class ReadingClockTests: XCTestCase {
    func testCountsActiveTimeOnly() {
        var clock = ReadingClock()
        clock.activity(at: 100)
        clock.tick(at: 130)
        XCTAssertEqual(clock.takeSeconds(), 30)
        clock.activity(at: 160)
        // 放着不动一小时：最多只算 5 分钟。
        clock.tick(at: 160 + 3600)
        XCTAssertEqual(clock.takeSeconds(), 30 + 300)
        clock.pause(at: 5000)
        clock.tick(at: 9000)
        XCTAssertEqual(clock.takeSeconds(), 0)
        clock.activity(at: 10000)
        clock.pause(at: 10010.5)
        XCTAssertEqual(clock.takeSeconds(), 10)
    }

    func testDurationText() {
        XCTAssertEqual(ReadingStatistics.durationText(30), "不到 1 分钟")
        XCTAssertEqual(ReadingStatistics.durationText(600), "10 分钟")
        XCTAssertEqual(ReadingStatistics.durationText(3600), "1 小时")
        XCTAssertEqual(ReadingStatistics.durationText(5460), "1 小时 31 分钟")
        XCTAssertEqual(ReadingStatistics.wordCountText(123_456), "12.3 万字")
    }
}

final class BubblePlacementTests: XCTestCase {
    private let area = CGRect(x: 0, y: 59, width: 393, height: 759)
    private let size = CGSize(width: 248, height: 58)

    func testPlacement() {
        XCTAssertEqual(SelectionBubbleView.origin(for: size, over: CGRect(x: 150, y: 400, width: 60, height: 30), in: area).y, 326)
        XCTAssertEqual(SelectionBubbleView.origin(for: size, over: CGRect(x: 150, y: 80, width: 60, height: 30), in: area).y, 128)
        let left = SelectionBubbleView.origin(for: size, over: CGRect(x: 0, y: 400, width: 20, height: 30), in: area)
        XCTAssertEqual(left.x, 12)
        let right = SelectionBubbleView.origin(for: size, over: CGRect(x: 380, y: 400, width: 10, height: 30), in: area)
        XCTAssertEqual(right.x, 393 - 248 - 12)
        let huge = SelectionBubbleView.origin(for: size, over: area, in: area)
        XCTAssertTrue(area.contains(CGRect(origin: huge, size: size)))
    }
}

@MainActor
final class FontRegistryTests: XCTestCase {
    private var directory: URL!

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: directory) }

    func testImportRegisterReloadAndRemove() throws {
        let file = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "LuminaTest", withExtension: "ttf"))
        let registry = FontRegistry(directory: directory, bundledDirectory: nil)
        XCTAssertNil(UIFont(name: "LuminaTest-Regular", size: 12))
        let font = try registry.importFont(from: file)
        XCTAssertEqual(registry.uiFont(id: font.id, size: 20).fontName, "LuminaTest-Regular")
        XCTAssertThrowsError(try registry.importFont(from: file)) { XCTAssertTrue($0 is FontImportError) }

        // 相当于重启：新的登记处从同一目录重新加载。
        let reloaded = FontRegistry(directory: directory, bundledDirectory: nil)
        XCTAssertEqual(reloaded.importedFonts.map(\.id), [font.id])

        reloaded.remove(reloaded.importedFonts[0])
        XCTAssertTrue(reloaded.importedFonts.isEmpty)
        XCTAssertEqual(reloaded.uiFont(id: font.id, size: 20).fontName, "PingFangSC-Regular")
    }

    func testRejectsNonFonts() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let fake = directory.appendingPathComponent("fake.ttf")
        try Data("not a font".utf8).write(to: fake)
        XCTAssertThrowsError(try FontRegistry(directory: directory.appendingPathComponent("f"), bundledDirectory: nil).importFont(from: fake))
    }

    func testReportsSystemFonts() {
        for font in ReaderFont.systemFonts {
            print("LUMINA_METRIC font \(font.displayName) installed=\(FontRegistry.isInstalled(font))")
        }
        XCTAssertTrue(FontRegistry.isInstalled(.pingFang))
    }
}

@MainActor
final class LiquidGlassTests: XCTestCase {
    private var window: UIWindow!

    override func setUp() async throws {
        window = UIWindow(frame: CGRect(x: 0, y: 0, width: 393, height: 852))
        window.isHidden = false
    }

    override func tearDown() async throws {
        window.isHidden = true
        window = nil
    }

    func testUniformLayoutMatchesShader() {
        XCTAssertEqual(MemoryLayout<GlassUniforms>.stride, 80)
        XCTAssertEqual(MemoryLayout<GlassUniforms>.offset(of: \.size), 48)
        XCTAssertEqual(MemoryLayout<BlurUniforms>.stride, 16)
    }

    func testSamplerCapturesOnlyWhenDirtyAndGlassSleeps() async throws {
        try XCTSkipIf(GlassRenderer.shared == nil, "这台机器没有 Metal")
        let source = UIView(frame: window.bounds)
        source.backgroundColor = .red
        window.addSubview(source)
        let sampler = BackdropSampler(source: source)
        let glass = LiquidGlassView(sampler: sampler)
        glass.frame = CGRect(x: 40, y: 300, width: 300, height: 120)
        window.addSubview(glass)
        window.layoutIfNeeded()
        XCTAssertTrue(glass.isAsleep)

        sampler.update(.now)
        XCTAssertEqual(sampler.captureCount, 1)
        XCTAssertEqual(sampler.sharp?.width, Int((393 * window.screen.scale * 0.5).rounded(.up)))
        // 画面没变，再怎么请求也不会重复采样。
        sampler.update(.now)
        sampler.update(.continuous)
        XCTAssertEqual(sampler.captureCount, 1)
        // 拖动时最高 30Hz：20ms 内的第二次被推迟。
        sampler.markDirty()
        sampler.update(.continuous)
        sampler.markDirty()
        sampler.update(.continuous)
        XCTAssertLessThanOrEqual(sampler.captureCount, 2)
        try await Task.sleep(nanoseconds: 120_000_000)
        XCTAssertLessThanOrEqual(sampler.captureCount, 3)

        glass.setPressed(true, haptic: false)
        XCTAssertFalse(glass.isAsleep, "形变期间应当醒着")
        glass.setPressed(false, haptic: false)
        glass.wake()
        glass.sleep()
        for _ in 0 ..< 60 where !glass.isAsleep { try await Task.sleep(nanoseconds: 100_000_000) }
        XCTAssertTrue(glass.isAsleep, "动画结束后必须休眠")
    }

    /// 视图用完能释放，没有循环引用。
    func testNoLeaks() async throws {
        weak var weakSampler: BackdropSampler?
        weak var weakGlass: LiquidGlassView?
        autoreleasepool {
            let source = UIView(frame: window.bounds)
            window.addSubview(source)
            let sampler = BackdropSampler(source: source)
            let glass = LiquidGlassView(sampler: sampler)
            glass.frame = CGRect(x: 0, y: 0, width: 200, height: 60)
            window.addSubview(glass)
            sampler.update(.now)
            glass.setPressed(true, haptic: false)
            weakSampler = sampler
            weakGlass = glass
            glass.removeFromSuperview()
            source.removeFromSuperview()
        }
        for _ in 0 ..< 40 where weakGlass != nil || weakSampler != nil { try await Task.sleep(nanoseconds: 100_000_000) }
        XCTAssertNil(weakGlass)
        XCTAssertNil(weakSampler)
    }
}

@MainActor
final class EPUBEngineTests: XCTestCase {
    private final class Recorder: ReaderEngineDelegate {
        var locator: String?
        var progression = -1.0
        var history: [Double] = []
        var title: String?
        func engineDidToggleHUD(_ engine: any ReaderEngine) {}
        func engine(_ engine: any ReaderEngine, didUpdateProgress progression: Double, chapterTitle: String?, locatorJSON: String) {
            self.progression = progression
            history.append(progression)
            locator = locatorJSON
            title = chapterTitle
        }
        func engine(_ engine: any ReaderEngine, didSelectText selection: ReaderTextSelection) {}
        func engineDidClearSelection(_ engine: any ReaderEngine) {}
        func engineDidFinishPageTurn(_ engine: any ReaderEngine) {}
        func engine(_ engine: any ReaderEngine, didTapHighlight id: String, rect: CGRect) {}
        func engine(_ engine: any ReaderEngine, didReachBoundaryAtEnd atEnd: Bool) {}
    }

    private var directory: URL!
    private var repository: BookRepository!
    private var importer: BookImporter!
    private var window: UIWindow!

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        repository = BookRepository(database: try AppDatabase.open(at: directory.appendingPathComponent("db.sqlite")))
        importer = BookImporter(repository: repository)
        // 必须挂在真实场景上，网页才会按正常节奏排版。
        window = UIWindow(windowScene: try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene))
        window.makeKeyAndVisible()
    }

    override func tearDown() async throws {
        for book in try repository.books() { try importer.delete(book) }
        window.isHidden = true
        window = nil
        try? FileManager.default.removeItem(at: directory)
    }

    private func open(_ book: Book, at locator: String? = nil) async throws -> (ReadiumEngineViewController, Recorder) {
        let fonts = FontRegistry(directory: directory.appendingPathComponent("Fonts"), bundledDirectory: nil)
        let engine = ReadiumEngineViewController(repository: repository, fontRegistry: fonts, theme: .softPaper, typography: TypographyConfig())
        let recorder = Recorder()
        engine.engineDelegate = recorder
        window.rootViewController = engine
        window.layoutIfNeeded()
        try await engine.loadBook(book, initialLocatorJSON: locator)
        try await wait("第一次报告位置") { recorder.locator != nil }
        return (engine, recorder)
    }

    private func wait(_ what: String, seconds: Double = 60, _ condition: () -> Bool) async throws {
        for _ in 0 ..< Int(seconds * 10) {
            if condition() { return }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        XCTFail("等待超时：\(what)")
    }

    func testImportMetadataTOCAndRestore() async throws {
        let file = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "远山来信", withExtension: "epub"))
        let book = try await importer.importBook(at: file)
        XCTAssertEqual(book.title, "远山来信")
        XCTAssertEqual(book.author, "林一")
        XCTAssertNotNil(book.coverURL.flatMap { UIImage(contentsOfFile: $0.path) })
        do {
            _ = try await importer.importBook(at: file)
            XCTFail("重复导入应当提示")
        } catch { XCTAssertTrue(error is BookImportError) }

        let (engine, recorder) = try await open(book)
        let toc = await engine.fetchTableOfContents()
        XCTAssertEqual(toc.map(\.level), [0, 1, 1, 1, 0, 1, 1, 1])
        XCTAssertEqual(toc[2].title, "第二章 石桥与旧信")
        XCTAssertNotNil(toc[2].progression)

        await engine.navigate(toLocatorJSON: toc[6].locatorJSON)
        try await wait("跳到第五章") { recorder.title == "第五章 靠岸" }
        let before = try XCTUnwrap(recorder.locator)
        let chapterStart = recorder.progression
        engine.goNextPage()
        XCTAssertEqual(engine.chapterTitle(atProgression: 0.13), "第一章 雾中的码头", "同一处的“上卷”和“第一章”应显示章名")
        try await wait("翻到下一页") { recorder.locator != before }
        let locator = try XCTUnwrap(recorder.locator)
        XCTAssertEqual(recorder.title, "第五章 靠岸", "跳章后马上翻页，不应跳过这一章")
        let progression = recorder.progression
        XCTAssertGreaterThan(progression, 0.4)
        XCTAssertGreaterThan(progression, chapterStart + 0.005, "页翻过去了，记下的却还是上一页")
        try await Task.sleep(nanoseconds: 3_000_000_000)
        XCTAssertEqual(recorder.progression, progression, accuracy: 0.005, "翻完页又弹回去了")
        let text = await engine.currentExcerpt()
        XCTAssertFalse(text.contains("第五章"), "翻完页又弹回了章首")
        XCTAssertFalse(text.isEmpty)

        // 不只看报来的数字，还要看屏幕上真的是同一页的字。
        let (reopened, second) = try await open(book, at: locator)
        try await wait("恢复进度") { abs(second.progression - progression) < 0.01 }
        XCTAssertEqual(second.title, "第五章 靠岸")
        // 云端机器冷启动时，网页可能过几秒还会重排一次，多看一会儿；期间不能报出别的位置，否则进度就存错了。
        try await Task.sleep(nanoseconds: 5_000_000_000)
        var now = await reopened.currentExcerpt()
        for _ in 0 ..< 50 where now != text {
            try await Task.sleep(nanoseconds: 100_000_000)
            now = await reopened.currentExcerpt()
        }
        XCTAssertEqual(now, text, "重开后停在了别的页")
        XCTAssertTrue(second.history.allSatisfy { abs($0 - progression) < 0.01 }, "重开后报过别的位置：\(second.history)")

        // 拖进度条跳到另一章的中间，也要停在那一页。
        await reopened.navigate(toProgression: 0.45)
        try await wait("跳到 45%") { abs(second.progression - 0.45) < 0.03 }
        try await Task.sleep(nanoseconds: 3_000_000_000)
        let landed = await reopened.currentExcerpt()
        await reopened.navigate(toLocatorJSON: locator)
        await reopened.navigate(toProgression: 0.45)
        try await wait("再跳到 45%") { abs(second.progression - 0.45) < 0.03 }
        try await Task.sleep(nanoseconds: 3_000_000_000)
        let again = await reopened.currentExcerpt()
        XCTAssertEqual(again, landed)
        XCTAssertFalse(landed.contains("第二章"), "停在了这一章的开头")
    }

    /// 走真实路径：从书架点开，经过封面放大的转场，正文要能显示出来。
    func testOpensFromShelfThroughTransition() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "lumina.tests.\(UUID().uuidString)"))
        let container = AppContainer(
            database: try AppDatabase.open(at: directory.appendingPathComponent("shelf.sqlite")),
            themeStore: ThemeStore(defaults: defaults),
            fontRegistry: FontRegistry(directory: directory.appendingPathComponent("Fonts"), bundledDirectory: nil)
        )
        let file = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "远山来信", withExtension: "epub"))
        let book = try await container.importer.importBook(at: file)
        let shelf = BookshelfViewController(container: container)
        let presenter = ReaderPresenter(container: container)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UINavigationController(rootViewController: shelf)
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        await shelf.reloadNow()
        try await wait("书架上的封面") { shelf.coverView(for: book.id) != nil }

        presenter.open(book, from: shelf)
        func views(_ root: UIView) -> [UIView] { [root] + root.subviews.flatMap(views) }
        func footer() -> String? {
            let all = window.subviews.flatMap(views)
            return all.first { $0.accessibilityIdentifier == "epub.footer" }.flatMap { ($0 as? UILabel)?.text }
        }
        let start = Date()
        try await wait("页脚出现页码", seconds: 60) { !(footer() ?? "").isEmpty }
        print("LUMINA_METRIC epub open from shelf \(Int(Date().timeIntervalSince(start) * 1000))ms footer=\(footer() ?? "-")")
        try await wait("转场结束") { shelf.presentedViewController?.view.superview?.superview == window }

        func shot(_ name: String) async throws {
            try await Task.sleep(nanoseconds: 900_000_000)
            let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
                window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
            }
            let attachment = XCTAttachment(image: image)
            attachment.name = name
            attachment.lifetime = .keepAlways
            add(attachment)
        }
        let reader = try XCTUnwrap(shelf.presentedViewController as? ReaderContainerViewController)
        let engine = try XCTUnwrap(reader.children.first as? ReadiumEngineViewController)
        try await shot("50-EPUB-封面")
        engine.goNextPage()
        try await wait("进入第一章") { !(footer() ?? "").hasSuffix("0.0%") }
        try await shot("51-EPUB-章节开头")

        // 把第一章一页页翻完，页码逐页加一，不跳页也不漏页。
        var seen = [try XCTUnwrap(footer())]
        for _ in 0 ..< 3 {
            let before = footer()
            engine.goNextPage()
            try await wait("翻页") { footer() != before }
            seen.append(footer() ?? "")
        }
        print("LUMINA_METRIC epub pages \(seen)")
        let numbers = seen.compactMap { Int($0.split(separator: " ").first ?? "") }
        XCTAssertEqual(numbers, Array(numbers[0] ..< numbers[0] + 4), "\(seen)")
        try await shot("52-EPUB-正文")

        reader.engineDidToggleHUD(engine)
        try await shot("53-EPUB-玻璃菜单")
        for theme in [ReaderTheme.parchment, .pineSoot, .inkNight] {
            container.themeStore.theme = theme
            try await Task.sleep(nanoseconds: 1_000_000_000)
            try await shot("54-EPUB-\(theme.rawValue)")
        }
        reader.engineDidToggleHUD(engine)
        container.themeStore.theme = .softPaper
        container.themeStore.typography.fontSize = 26
        try await Task.sleep(nanoseconds: 1_000_000_000)
        try await shot("55-EPUB-大字号")
        try container.importer.delete(book)
    }

    func testStylesheetIsInjected() async throws {
        let script = ReadiumStyleInjector.userScript(isCJK: true).source
        XCTAssertTrue(script.contains("lumina-paragraph"))
        XCTAssertTrue(script.contains("data:image/png;base64,"))
        XCTAssertFalse(script.contains("__LUMINA_CSS__"))
        XCTAssertFalse(script.contains("__PAPER_TEXTURE__"))
        let rules = await ReadiumStyleInjector.offlineRules()
        XCTAssertNotNil(rules)
    }

    func testBrokenFileReportsError() async throws {
        let file = directory.appendingPathComponent("坏文件.epub")
        try Data("not an epub".utf8).write(to: file)
        do {
            _ = try await importer.importBook(at: file)
            XCTFail("损坏的文件不应导入成功")
        } catch { XCTAssertFalse(error.localizedDescription.isEmpty) }
        XCTAssertTrue(try repository.books().isEmpty)
    }
}
