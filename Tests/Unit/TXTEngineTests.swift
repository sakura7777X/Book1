@testable import LuminaReader
import XCTest

/// 把 TXT 引擎放进真实窗口里跑一遍：打开、翻页、退出重进。
@MainActor
final class TXTEngineTests: XCTestCase {
    private final class Recorder: ReaderEngineDelegate {
        var locator: String?
        var progression = -1.0
        var boundaries: [Bool] = []
        var selection: ReaderTextSelection?
        func engineDidToggleHUD(_ engine: any ReaderEngine) {}
        func engine(_ engine: any ReaderEngine, didUpdateProgress progression: Double, chapterTitle: String?, locatorJSON: String) {
            self.progression = progression
            locator = locatorJSON
        }
        func engine(_ engine: any ReaderEngine, didSelectText selection: ReaderTextSelection) { self.selection = selection }
        func engineDidClearSelection(_ engine: any ReaderEngine) {}
        func engineDidFinishPageTurn(_ engine: any ReaderEngine) {}
        func engine(_ engine: any ReaderEngine, didTapHighlight id: String, rect: CGRect) {}
        func engine(_ engine: any ReaderEngine, didReachBoundaryAtEnd atEnd: Bool) { boundaries.append(atEnd) }
    }

    private var directory: URL!
    private var repository: BookRepository!
    private var importer: BookImporter!
    private var window: UIWindow!
    private var fonts: FontRegistry!

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        repository = BookRepository(database: try AppDatabase.open(at: directory.appendingPathComponent("db.sqlite")))
        // `Book.fileURL` 指向正式目录，所以书也导入到那里，结束时删除。
        importer = BookImporter(repository: repository)
        fonts = FontRegistry(directory: directory.appendingPathComponent("Fonts"), bundledDirectory: nil)
        window = UIWindow(frame: CGRect(x: 0, y: 0, width: 393, height: 852))
        window.isHidden = false
    }

    override func tearDown() async throws {
        for book in try repository.books() { try importer.delete(book) }
        window.isHidden = true
        window = nil
        try? FileManager.default.removeItem(at: directory)
    }

    private func importNovel(_ text: String, encoding: TextEncoding = .gb18030, name: String = "《山海旅人》作者：林一") async throws -> Book {
        let url = directory.appendingPathComponent("\(name).txt")
        try XCTUnwrap(text.data(using: encoding.stringEncoding)).write(to: url)
        return try await importer.importBook(at: url)
    }

    private func open(_ book: Book, at locator: String? = nil) async throws -> (TXTEngineViewController, Recorder) {
        let engine = TXTEngineViewController(repository: repository, fontRegistry: fonts, theme: .softPaper, typography: TypographyConfig())
        let recorder = Recorder()
        engine.engineDelegate = recorder
        window.rootViewController = engine
        window.layoutIfNeeded()
        try await engine.loadBook(book, initialLocatorJSON: locator)
        return (engine, recorder)
    }

    func testImportOpenTurnAndRestore() async throws {
        let book = try await importNovel(SampleText.novel(chapters: 8))
        XCTAssertEqual(book.title, "山海旅人")
        XCTAssertEqual(book.author, "林一")
        XCTAssertEqual(book.encoding, "GB18030")

        let (engine, recorder) = try await open(book)
        XCTAssertEqual(recorder.progression, 0)
        for _ in 0 ..< 25 { engine.goNextPage() }
        engine.apply(theme: .pineSoot, typography: TypographyConfig()) // 顺带让最后一次动画立刻完成
        let locator = try XCTUnwrap(recorder.locator)
        let excerpt = await engine.currentExcerpt()
        XCTAssertGreaterThan(recorder.progression, 0.1)
        XCTAssertGreaterThan(try XCTUnwrap(TXTLocator(json: locator)).chapterIndex, 0)

        let (reopened, second) = try await open(book, at: locator)
        let restored = await reopened.currentExcerpt()
        XCTAssertEqual(restored, excerpt)
        XCTAssertEqual(second.locator, locator)
        XCTAssertEqual(second.progression, recorder.progression, accuracy: 1e-9)
        XCTAssertGreaterThan(try XCTUnwrap(repository.book(id: book.id)).totalWordCount, 1000)
    }

    func testForwardThenBackwardReturnsToSamePlace() async throws {
        let book = try await importNovel(SampleText.novel(chapters: 4), encoding: .utf8)
        let (engine, recorder) = try await open(book)
        for _ in 0 ..< 14 { engine.goNextPage() }
        for _ in 0 ..< 14 { engine.goPreviousPage() }
        engine.apply(theme: .softPaper, typography: TypographyConfig())
        XCTAssertEqual(recorder.locator, TXTLocator(chapterIndex: 0, utf16Offset: 0).json)
        engine.goPreviousPage()
        XCTAssertEqual(recorder.boundaries, [false])
    }

    func testJumpsAndTableOfContents() async throws {
        let book = try await importNovel(SampleText.novel(chapters: 6))
        let (engine, recorder) = try await open(book)
        let toc = await engine.fetchTableOfContents()
        XCTAssertEqual(toc.count, 6)
        await engine.navigate(toLocatorJSON: toc[4].locatorJSON)
        XCTAssertEqual(TXTLocator(json: recorder.locator)?.chapterIndex, 4)
        await engine.navigate(toProgression: 1)
        XCTAssertEqual(recorder.progression, 1)
        engine.goNextPage()
        XCTAssertEqual(recorder.boundaries, [true])
        await engine.navigate(toProgression: 0.5)
        XCTAssertEqual(recorder.progression, 0.5, accuracy: 0.05)
        XCTAssertEqual(engine.chapterTitle(atProgression: 0), "第1章 山海之间其1")
    }

    func testAllThemesRenderDistinctPages() async throws {
        let book = try await importNovel(SampleText.novel(chapters: 2))
        let (engine, _) = try await open(book)
        for theme in ReaderTheme.allCases {
            engine.apply(theme: theme, typography: TypographyConfig())
            window.layoutIfNeeded()
            let image = UIGraphicsImageRenderer(bounds: window.bounds).image { engine.view.layer.render(in: $0.cgContext) }
            let attachment = XCTAttachment(image: image)
            attachment.name = "txt-page-\(theme.rawValue)"
            attachment.lifetime = .keepAlways
            add(attachment)
        }
    }

    /// 规格书：10MB 以上的 GBK / UTF-8 小说，首次解析不卡主线程，二次打开 200ms 以内。
    func testLargeFilePerformance() async throws {
        let text = SampleText.novel(minimumUTF8Bytes: 16_000_000)
        for encoding in [TextEncoding.gb18030, .utf8] {
            let size = Double(try XCTUnwrap(text.data(using: encoding.stringEncoding)).count) / 1_048_576
            XCTAssertGreaterThan(size, 10)

            var start = CFAbsoluteTimeGetCurrent()
            let book = try await importNovel(text, encoding: encoding, name: "大文件\(encoding.rawValue)")
            let importTime = CFAbsoluteTimeGetCurrent() - start

            // 解析期间主线程每 5ms 报到一次，记录最长的一次停顿。
            let monitor = MainThreadMonitor()
            monitor.start()
            start = CFAbsoluteTimeGetCurrent()
            _ = try await open(book)
            let firstOpen = CFAbsoluteTimeGetCurrent() - start
            let stall = monitor.stop()

            start = CFAbsoluteTimeGetCurrent()
            let (engine, _) = try await open(book, at: TXTLocator(chapterIndex: 1500, utf16Offset: 300).json)
            engine.view.layoutIfNeeded()
            let secondOpen = CFAbsoluteTimeGetCurrent() - start

            var slowest = 0.0
            for _ in 0 ..< 60 {
                start = CFAbsoluteTimeGetCurrent()
                engine.goNextPage()
                slowest = max(slowest, CFAbsoluteTimeGetCurrent() - start)
            }
            print(String(format: "LUMINA_METRIC %@ %.1fMB import=%.0fms firstOpen=%.0fms maxMainStall=%.0fms secondOpen=%.0fms slowestTurn=%.1fms",
                         encoding.rawValue, size, importTime * 1000, firstOpen * 1000, stall * 1000, secondOpen * 1000, slowest * 1000))
            XCTAssertLessThan(secondOpen, 0.2, "二次打开应小于 200ms")
            XCTAssertLessThan(stall, 0.25, "首次解析不应长时间占住主线程")
        }
    }
}

@MainActor
private final class MainThreadMonitor {
    private var timer: Timer?
    private var last = CFAbsoluteTimeGetCurrent()
    private var longest = 0.0

    func start() {
        last = CFAbsoluteTimeGetCurrent()
        let timer = Timer(timeInterval: 0.005, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func tick() {
        let now = CFAbsoluteTimeGetCurrent()
        longest = max(longest, now - last)
        last = now
    }

    func stop() -> Double {
        tick()
        timer?.invalidate()
        return longest
    }
}
