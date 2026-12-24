@testable import LuminaReader
import XCTest

/// 仿真、覆盖、滑动三种翻页：样子分得清，翻成、退回、跨章的位置都对。
@MainActor
final class PageTurnTests: XCTestCase {
    private final class Recorder: ReaderEngineDelegate {
        var locator: String?
        var title: String?
        var progression = -1.0
        var boundaries: [Bool] = []
        func engineDidToggleHUD(_ engine: any ReaderEngine) {}
        func engine(_ engine: any ReaderEngine, didUpdateProgress progression: Double, chapterTitle: String?, locatorJSON: String) {
            self.progression = progression
            title = chapterTitle
            locator = locatorJSON
        }
        func engine(_ engine: any ReaderEngine, didSelectText selection: ReaderTextSelection) {}
        func engineDidClearSelection(_ engine: any ReaderEngine) {}
        func engineDidFinishPageTurn(_ engine: any ReaderEngine) {}
        func engine(_ engine: any ReaderEngine, didTapHighlight id: String, rect: CGRect) {}
        func engine(_ engine: any ReaderEngine, didReachBoundaryAtEnd atEnd: Bool) { boundaries.append(atEnd) }
    }

    private var directory: URL!
    private var repository: BookRepository!
    private var importer: BookImporter!
    private var fonts: FontRegistry!
    private var window: UIWindow!

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        repository = BookRepository(database: try AppDatabase.open(at: directory.appendingPathComponent("db.sqlite")))
        importer = BookImporter(repository: repository)
        fonts = FontRegistry(directory: directory.appendingPathComponent("Fonts"), bundledDirectory: nil)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        window = UIWindow(windowScene: scene)
        window.makeKeyAndVisible()
    }

    override func tearDown() async throws {
        for book in try repository.books() { try importer.delete(book) }
        window.isHidden = true
        window = nil
        try? FileManager.default.removeItem(at: directory)
    }

    // MARK: 工具

    private func pause(_ seconds: Double) async throws { try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000)) }

    private func wait(_ what: String, seconds: Double = 60, _ condition: () -> Bool) async throws {
        for _ in 0 ..< Int(seconds * 20) {
            if condition() { return }
            try await pause(0.05)
        }
        XCTFail("等待超时：\(what)")
    }

    @discardableResult
    private func shot(_ name: String) -> UIImage {
        let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        let attachment = XCTAttachment(image: image)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        return image
    }

    /// 两张图平均每个像素差多少，0 ~ 1。
    private func difference(_ first: UIImage, _ second: UIImage) throws -> Double {
        func pixels(_ image: UIImage) throws -> [UInt8] {
            var data = [UInt8](repeating: 0, count: 100 * 200 * 4)
            let context = try XCTUnwrap(CGContext(
                data: &data, width: 100, height: 200, bitsPerComponent: 8, bytesPerRow: 400,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ))
            context.draw(try XCTUnwrap(image.cgImage), in: CGRect(x: 0, y: 0, width: 100, height: 200))
            return data
        }
        let a = try pixels(first), b = try pixels(second)
        return zip(a, b).reduce(0.0) { $0 + abs(Double($1.0) - Double($1.1)) } / Double(a.count) / 255
    }

    private func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
        CGPoint(x: window.bounds.width * x, y: window.bounds.height * y)
    }

    private func openTXT(_ style: PageTurnStyle, theme: ReaderTheme = .softPaper) async throws -> (TXTEngineViewController, Recorder) {
        let url = directory.appendingPathComponent("《山海旅人》作者：林一.txt")
        if try repository.books().isEmpty {
            try XCTUnwrap(SampleText.novel(chapters: 6).data(using: .utf8)).write(to: url)
            _ = try await importer.importBook(at: url)
        }
        let book = try XCTUnwrap(repository.books().first)
        var typography = TypographyConfig()
        typography.pageTurnStyle = style
        let engine = TXTEngineViewController(repository: repository, fontRegistry: fonts, theme: theme, typography: typography)
        let recorder = Recorder()
        engine.engineDelegate = recorder
        window.rootViewController = engine
        window.layoutIfNeeded()
        try await engine.loadBook(book, initialLocatorJSON: TXTLocator(chapterIndex: 1, utf16Offset: 700).json)
        return (engine, recorder)
    }

    // MARK: 折痕

    func testFoldGeometry() {
        let size = CGSize(width: 390, height: 844)
        for start in [CGPoint(x: 360, y: 760), CGPoint(x: 340, y: 420), CGPoint(x: 350, y: 90)] {
            let grip = PageGrip(direction: .forward, size: size, start: start)
            XCTAssertEqual(PageFold(grab: grip.grab, held: grip.held(at: start), size: size).lift, 0, "刚按下时纸应当是平的")
            var last = CGFloat.infinity
            for x in stride(from: start.x, through: 0, by: -10) {
                let held = grip.held(at: CGPoint(x: x, y: start.y - 20))
                XCTAssertLessThanOrEqual(held.x, last + 0.01, "手指往左，纸边不能往右退")
                last = held.x
                let fold = PageFold(grab: grip.grab, held: held, size: size)
                XCTAssertTrue(fold.offset.isFinite && fold.radius > 0)
                XCTAssertEqual(hypot(fold.normal.dx, fold.normal.dy), 1, accuracy: 0.001)
            }
            XCTAssertEqual(last, 0, accuracy: 1, "拖到后面，纸边应当贴着手指")
            let end = PageFold(grab: grip.grab, held: grip.destination, size: size)
            XCTAssertLessThan(end.offset + end.radius, 0, "翻完后整张纸应当离开屏幕")
            XCTAssertLessThan(end.lift, 0.01, "翻完后不应留下影子")
        }
        let back = PageGrip(direction: .backward, size: size, start: CGPoint(x: 40, y: 500))
        XCTAssertEqual(back.held(at: CGPoint(x: 380, y: 500)).x, 357, accuracy: 2)
        XCTAssertEqual(PageFold(grab: back.grab, held: back.destination, size: size).lift, 0)
    }

    // MARK: TXT

    func testThreeStylesLookDifferent() async throws {
        var frames: [PageTurnStyle: UIImage] = [:]
        for style in PageTurnStyle.allCases {
            let (engine, _) = try await openTXT(style)
            engine.dragPage(.began, start: point(0.9, 0.8), point: point(0.88, 0.8), velocity: -100)
            engine.dragPage(.changed, start: point(0.9, 0.8), point: point(0.45, 0.68), velocity: -100)
            try await pause(0.5)
            frames[style] = shot("60-三种翻页-\(style.displayName)")
            engine.dragPage(.cancelled, start: point(0.9, 0.8), point: point(0.45, 0.68), velocity: 0)
        }
        for (first, second) in [(PageTurnStyle.curl, PageTurnStyle.cover), (.cover, .slide), (.curl, .slide)] {
            let value = try difference(XCTUnwrap(frames[first]), XCTUnwrap(frames[second]))
            print("LUMINA_METRIC turn difference \(first.displayName)/\(second.displayName) \(String(format: "%.3f", value))")
            XCTAssertGreaterThan(value, 0.03, "\(first.displayName)和\(second.displayName)看起来几乎一样")
        }
    }

    func testCurlFollowsFingerInEveryTheme() async throws {
        for theme in ReaderTheme.allCases {
            let (engine, _) = try await openTXT(.curl, theme: theme)
            let start = point(0.92, 0.86)
            engine.dragPage(.began, start: start, point: start, velocity: 0)
            engine.dragPage(.changed, start: start, point: point(0.4, 0.7), velocity: -100)
            try await pause(0.5)
            shot("61-仿真-\(theme.displayName)")
            engine.dragPage(.cancelled, start: start, point: start, velocity: 0)
        }
        let (engine, _) = try await openTXT(.curl)
        for (name, start, path) in [
            ("下角", point(0.95, 0.95), [point(0.8, 0.92), point(0.55, 0.8), point(0.1, 0.72)]),
            ("中间", point(0.9, 0.45), [point(0.7, 0.45), point(0.35, 0.47)]),
            ("上角", point(0.95, 0.12), [point(0.5, 0.25)]),
        ] {
            engine.dragPage(.began, start: start, point: start, velocity: 0)
            for (index, place) in path.enumerated() {
                engine.dragPage(.changed, start: start, point: place, velocity: -100)
                try await pause(0.4)
                shot("62-仿真-\(name)-\(index + 1)")
            }
            engine.dragPage(.cancelled, start: start, point: start, velocity: 0)
            try await pause(1.2)
        }
        let back = point(0.1, 0.8)
        engine.dragPage(.began, start: back, point: back, velocity: 0)
        for (index, x) in [0.3, 0.55].enumerated() {
            engine.dragPage(.changed, start: back, point: point(x, 0.78), velocity: 100)
            try await pause(0.4)
            shot("63-仿真-往回翻-\(index + 1)")
        }
        engine.dragPage(.cancelled, start: back, point: back, velocity: 0)
    }

    func testCurlTapAnimationFrames() async throws {
        let (engine, recorder) = try await openTXT(.curl)
        let before = try XCTUnwrap(recorder.locator)
        let begin = CACurrentMediaTime()
        engine.goNextPage()
        print("LUMINA_METRIC curl start \(Int((CACurrentMediaTime() - begin) * 1000))ms")
        // 截图本身要花时间，这里只求拍到中途的几帧。
        for index in 1 ... 5 {
            try await pause(0.02)
            shot("64-仿真-点按-\(index)")
        }
        try await wait("翻完", seconds: 10) { recorder.locator != before }
        try await pause(0.3)
        shot("65-仿真-翻完")
        let curl = try XCTUnwrap(engine.view.subviews.compactMap { $0 as? PageCurlView }.first)
        XCTAssertTrue(curl.isHidden)
        let frames = curl.frameCount
        try await pause(0.6)
        XCTAssertEqual(curl.frameCount, frames, "翻完以后不应继续绘制")

        // 截图会占住主线程、吃掉动画的时间，所以数帧数时另翻一页，中途什么也不做。
        let next = try XCTUnwrap(recorder.locator)
        engine.goPreviousPage()
        try await wait("翻回来", seconds: 10) { recorder.locator != next }
        try await pause(0.3)
        print("LUMINA_METRIC curl frames \(curl.frameCount - frames)")
        XCTAssertGreaterThan(curl.frameCount - frames, 3)
    }

    func testCommitCancelAndChapterCrossing() async throws {
        for style in PageTurnStyle.allCases {
            let (engine, recorder) = try await openTXT(style)
            let home = try XCTUnwrap(recorder.locator)
            let start = point(0.9, 0.8)

            // 拖一点就松手：退回原处。
            engine.dragPage(.began, start: start, point: start, velocity: 0)
            engine.dragPage(.changed, start: start, point: point(0.75, 0.8), velocity: -50)
            engine.dragPage(.ended, start: start, point: point(0.75, 0.8), velocity: 0)
            try await pause(1.5)
            XCTAssertEqual(recorder.locator, home, "\(style.displayName)：应当退回原处")

            // 甩一下：翻过去，再点左边翻回来。
            engine.dragPage(.began, start: start, point: start, velocity: 0)
            engine.dragPage(.changed, start: start, point: point(0.6, 0.8), velocity: -900)
            engine.dragPage(.ended, start: start, point: point(0.6, 0.8), velocity: -900)
            try await wait("\(style.displayName)：翻过去", seconds: 10) { recorder.locator != home }
            let next = try XCTUnwrap(recorder.locator)
            engine.goPreviousPage()
            try await wait("\(style.displayName)：翻回来", seconds: 10) { recorder.locator != next }
            XCTAssertEqual(TXTLocator(json: recorder.locator)?.chapterIndex, 1)

            // 连翻到下一章，再从章首往回拖。
            await engine.navigate(toLocatorJSON: TXTLocator(chapterIndex: 2, utf16Offset: 0).json)
            let chapterStart = try XCTUnwrap(recorder.locator)
            let left = point(0.1, 0.8)
            engine.dragPage(.began, start: left, point: left, velocity: 0)
            engine.dragPage(.changed, start: left, point: point(0.7, 0.8), velocity: 300)
            engine.dragPage(.ended, start: left, point: point(0.7, 0.8), velocity: 600)
            try await wait("\(style.displayName)：回到上一章", seconds: 10) { recorder.locator != chapterStart }
            XCTAssertEqual(TXTLocator(json: recorder.locator)?.chapterIndex, 1)
            engine.goNextPage()
            try await wait("\(style.displayName)：进入下一章", seconds: 10) { TXTLocator(json: recorder.locator)?.chapterIndex == 2 }
            XCTAssertEqual(recorder.locator, chapterStart)
        }
    }

    // MARK: EPUB

    func testEPUBTurns() async throws {
        let file = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "远山来信", withExtension: "epub"))
        let book = try await importer.importBook(at: file)
        var frames: [PageTurnStyle: UIImage] = [:]
        for style in [PageTurnStyle.curl, .cover] {
            var typography = TypographyConfig()
            typography.pageTurnStyle = style
            let engine = ReadiumEngineViewController(repository: repository, fontRegistry: fonts, theme: .softPaper, typography: typography)
            let recorder = Recorder()
            engine.engineDelegate = recorder
            window.rootViewController = engine
            window.layoutIfNeeded()
            try await engine.loadBook(book, initialLocatorJSON: nil)
            try await wait("第一次报告位置") { recorder.locator != nil }
            let toc = await engine.fetchTableOfContents()
            await engine.navigate(toLocatorJSON: toc[2].locatorJSON)
            try await wait("跳到第二章") { recorder.title == "第二章 石桥与旧信" }
            try await pause(1)

            let name = style.displayName
            var place = recorder.progression
            engine.goNextPage()
            try await wait("\(name)：点按翻页") { recorder.progression > place }
            XCTAssertEqual(recorder.title, "第二章 石桥与旧信")
            place = recorder.progression

            let start = point(0.92, 0.85)
            engine.dragPage(.began, start: start, point: point(0.9, 0.85), velocity: -100)
            engine.dragPage(.changed, start: start, point: point(0.45, 0.7), velocity: -100)
            try await pause(1.5)
            frames[style] = shot("70-EPUB-\(name)-往后翻")
            engine.dragPage(.ended, start: start, point: point(0.8, 0.8), velocity: 0)
            try await pause(2.5)
            XCTAssertEqual(recorder.progression, place, accuracy: 0.0001, "\(name)：应当退回原处")
            shot("71-EPUB-\(name)-退回后")

            let left = point(0.1, 0.8)
            engine.dragPage(.began, start: left, point: point(0.12, 0.8), velocity: 100)
            engine.dragPage(.changed, start: left, point: point(0.5, 0.78), velocity: 100)
            try await pause(1.5)
            shot("72-EPUB-\(name)-往回翻")
            engine.dragPage(.ended, start: left, point: point(0.6, 0.78), velocity: 600)
            try await wait("\(name)：往回翻一页") { recorder.progression < place }
            XCTAssertEqual(recorder.title, "第二章 石桥与旧信")

            // 章首再往回，进入上一章的最后一页；再往后，回到这一章。
            engine.goPreviousPage()
            try await wait("\(name)：回到上一章") { recorder.title == "第一章 雾中的码头" }
            engine.goNextPage()
            try await wait("\(name)：进入下一章") { recorder.title == "第二章 石桥与旧信" }
            try await pause(0.8)
            shot("73-EPUB-\(name)-跨章后")
        }
        let value = try difference(XCTUnwrap(frames[.curl]), XCTUnwrap(frames[.cover]))
        print("LUMINA_METRIC epub turn difference \(String(format: "%.3f", value))")
        XCTAssertGreaterThan(value, 0.03, "EPUB 里两种翻页看起来几乎一样")
    }

    // MARK: 升级

    func testUpgradeFromFirstVersionSwitchesOnce() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "lumina.turn.\(UUID().uuidString)"))
        let old = #"{"fontID":"pingfang","fontSize":21,"lineHeightMultiple":1.9,"horizontalMargin":30,"pageTurnStyle":"cover"}"#
        defaults.set(Data(old.utf8), forKey: "reader.typography")
        let first = ThemeStore(defaults: defaults)
        XCTAssertEqual(first.typography.pageTurnStyle, .curl, "升级后应当换成仿真翻页")
        XCTAssertEqual(first.typography.fontSize, 21, "其他设置要保留")
        XCTAssertEqual(first.typography.horizontalMargin, 30)
        XCTAssertEqual(ThemeStore(defaults: defaults).typography.pageTurnStyle, .curl)
        first.typography.pageTurnStyle = .slide
        XCTAssertEqual(ThemeStore(defaults: defaults).typography.pageTurnStyle, .slide, "之后以用户的选择为准")
    }
}
