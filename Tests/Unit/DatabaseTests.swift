import GRDB
@testable import LuminaReader
import XCTest

final class DatabaseTests: XCTestCase {
    private var directory: URL!
    private var repository: BookRepository!
    private var database: AppDatabase!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        database = try AppDatabase.open(at: directory.appendingPathComponent("test.sqlite"))
        repository = BookRepository(database: database)
    }

    override func tearDownWithError() throws {
        database = nil
        repository = nil
        try? FileManager.default.removeItem(at: directory)
    }

    private func makeBook(_ title: String = "测试书", author: String? = nil) -> Book {
        Book(title: title, author: author, format: .txt, filePath: "a.txt", fileSize: 42, encoding: "UTF-8")
    }

    func testSchemaAndPragmas() throws {
        try database.writer.read { db in
            for table in ["books", "txt_chapters", "reading_progress", "highlights", "bookmarks", "book_search"] {
                XCTAssertTrue(try db.tableExists(table), table)
            }
            XCTAssertEqual(try String.fetchOne(db, sql: "PRAGMA journal_mode"), "wal")
            XCTAssertEqual(try Int.fetchOne(db, sql: "PRAGMA foreign_keys"), 1)
            XCTAssertEqual(
                Set(try db.columns(in: "books").map(\.name)),
                ["id", "title", "author", "format", "filePath", "coverPath", "fileSize", "encoding",
                 "totalWordCount", "addedAt", "lastOpenedAt", "readingSeconds"]
            )
            let indexes = try String.fetchAll(db, sql: "SELECT name FROM sqlite_master WHERE type = 'index'")
            XCTAssertTrue(indexes.contains("idx_txt_chapters_book"))
            XCTAssertTrue(indexes.contains("idx_highlights_book"))
        }
    }

    func testBookCRUD() throws {
        var book = makeBook()
        try repository.insert(book)
        let loaded = try XCTUnwrap(repository.book(id: book.id))
        XCTAssertEqual(loaded.title, "测试书")
        XCTAssertEqual(loaded.addedAt.timeIntervalSince1970, book.addedAt.timeIntervalSince1970, accuracy: 0.001)

        book.author = "佚名"
        try repository.update(book)
        XCTAssertEqual(try repository.book(id: book.id)?.author, "佚名")

        try repository.rename(id: book.id, title: "新名字")
        XCTAssertEqual(try repository.book(id: book.id)?.title, "新名字")

        try repository.addReadingSeconds(30, to: book.id)
        try repository.addReadingSeconds(12, to: book.id)
        XCTAssertEqual(try repository.book(id: book.id)?.readingSeconds, 42)
        XCTAssertEqual(try repository.totalReadingSeconds(), 42)

        try repository.delete(id: book.id)
        XCTAssertNil(try repository.book(id: book.id))
    }

    func testDatesAreStoredAsReal() throws {
        try repository.insert(makeBook())
        try database.writer.read { db in
            XCTAssertEqual(try String.fetchOne(db, sql: "SELECT typeof(addedAt) FROM books"), "real")
        }
    }

    func testDeletingBookCascades() throws {
        let book = makeBook()
        try repository.insert(book)
        try repository.replaceChapters(
            [Chapter(bookId: book.id, chapterIndex: 0, title: "第一章", byteOffset: 0, byteLength: 10)],
            bookId: book.id, wordCount: 5
        )
        try repository.saveProgress(ReadingProgress(bookId: book.id, locatorJSON: "{}", progression: 0.5, updatedAt: Date()))
        try repository.saveHighlight(Highlight(bookId: book.id, locatorJSON: "{}", selectedText: "字"))
        try repository.saveBookmark(Bookmark(bookId: book.id, locatorJSON: "{}", chapterTitle: nil, excerpt: nil, progression: 0))
        XCTAssertEqual(try repository.book(id: book.id)?.totalWordCount, 5)

        try repository.delete(id: book.id)
        XCTAssertTrue(try repository.chapters(bookId: book.id).isEmpty)
        XCTAssertNil(try repository.progress(bookId: book.id))
        XCTAssertTrue(try repository.highlights(bookId: book.id).isEmpty)
        XCTAssertTrue(try repository.bookmarks(bookId: book.id).isEmpty)
    }

    func testProgressUpsertAndOrphanIsIgnored() throws {
        let book = makeBook()
        try repository.insert(book)
        for value in [0.1, 0.7] {
            try repository.saveProgress(ReadingProgress(bookId: book.id, locatorJSON: "{}", progression: value, updatedAt: Date()))
        }
        XCTAssertEqual(try repository.progress(bookId: book.id)?.progression, 0.7)
        XCTAssertNoThrow(try repository.saveProgress(
            ReadingProgress(bookId: "missing", locatorJSON: "{}", progression: 0, updatedAt: Date())
        ))
    }

    func testDataSurvivesReopen() throws {
        let book = makeBook("重启后还在")
        try repository.insert(book)
        let reopened = BookRepository(database: try AppDatabase.open(at: directory.appendingPathComponent("test.sqlite")))
        XCTAssertEqual(try reopened.books().map(\.title), ["重启后还在"])
    }

    func testShelfSearch() throws {
        try repository.insert(makeBook("山海旅人", author: "林一"))
        try repository.insert(makeBook("The Quiet Sea", author: "A. Writer"))
        XCTAssertEqual(try repository.searchBooks("海旅").map(\.title), ["山海旅人"])
        XCTAssertEqual(try repository.searchBooks("林一").map(\.title), ["山海旅人"])
        XCTAssertEqual(try repository.searchBooks("qui").map(\.title), ["The Quiet Sea"])
        XCTAssertTrue(try repository.searchBooks("旅海").isEmpty)
        XCTAssertTrue(try repository.searchBooks("\"*(").isEmpty)
    }

    func testSortOrders() throws {
        var first = makeBook("乙")
        first.addedAt = Date(timeIntervalSince1970: 100)
        first.lastOpenedAt = Date(timeIntervalSince1970: 900)
        var second = makeBook("甲")
        second.addedAt = Date(timeIntervalSince1970: 200)
        try repository.insert(first)
        try repository.insert(second)
        XCTAssertEqual(try repository.books(sortedBy: .recentlyRead).map(\.title), ["乙", "甲"])
        XCTAssertEqual(try repository.books(sortedBy: .recentlyAdded).map(\.title), ["甲", "乙"])
        XCTAssertEqual(try repository.books(sortedBy: .title).map(\.title), ["甲", "乙"])
    }
}

final class ThemeTests: XCTestCase {
    func testThemeTokensMatchSpec() {
        XCTAssertEqual(ReaderTheme.allCases.map(\.displayName), ["柔纸", "羊皮", "松烟", "墨夜"])
        XCTAssertEqual(ReaderTheme.allCases.map(\.backgroundHex), ["#F6F3EC", "#EFE7D6", "#1B1C1E", "#0D0E10"])
        XCTAssertEqual(ReaderTheme.allCases.map(\.textHex), ["#262422", "#2F271E", "#C9C5BD", "#ABA79F"])
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0
        UIColor(hex: "#8C5A3C").getRed(&red, green: &green, blue: &blue, alpha: nil)
        XCTAssertEqual([red, green, blue].map { Int(($0 * 255).rounded()) }, [0x8C, 0x5A, 0x3C])
    }

    func testPaperTextureIsSubtleTile() throws {
        let image = try XCTUnwrap(PaperTextureGenerator.tile.cgImage)
        XCTAssertEqual(image.width, 256)
        XCTAssertEqual(image.height, 256)
        let data = try XCTUnwrap(image.dataProvider?.data as Data?)
        let alphas = stride(from: 3, to: data.count, by: 4).map { Double(data[$0]) / 255 }
        let mean = alphas.reduce(0, +) / Double(alphas.count)
        XCTAssertEqual(mean, 0.025, accuracy: 0.01)
    }
}
