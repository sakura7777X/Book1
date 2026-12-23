import Foundation
import GRDB

enum BookSortOrder: String, CaseIterable, Identifiable, Sendable {
    case recentlyRead
    case recentlyAdded
    case title

    var id: String { rawValue }
    var displayName: String {
        switch self {
        case .recentlyRead: return "最近阅读"
        case .recentlyAdded: return "最近导入"
        case .title: return "书名"
        }
    }
}

/// 所有数据库读写都从这里走。方法是同步的，界面层用 `perform` 放到后台执行。
final class BookRepository: Sendable {
    private let database: AppDatabase
    private var writer: any DatabaseWriter { database.writer }

    init(database: AppDatabase) {
        self.database = database
    }

    /// 在后台线程执行一段仓库操作。
    func perform<T: Sendable>(_ work: @escaping @Sendable (BookRepository) throws -> T) async throws -> T {
        try await Task.detached(priority: .userInitiated) { try work(self) }.value
    }

    // MARK: 书籍

    func insert(_ book: Book) throws {
        try writer.write { db in
            try book.insert(db)
            try Self.reindex(book, in: db)
        }
    }

    func update(_ book: Book) throws {
        try writer.write { db in
            try book.update(db)
            try Self.reindex(book, in: db)
        }
    }

    func rename(id: String, title: String) throws {
        try writer.write { db in
            guard var book = try Book.fetchOne(db, key: id) else { return }
            book.title = title
            try book.update(db)
            try Self.reindex(book, in: db)
        }
    }

    func delete(id: String) throws {
        try writer.write { db in
            try db.execute(sql: "DELETE FROM book_search WHERE bookId = ?", arguments: [id])
            _ = try Book.deleteOne(db, key: id)
        }
    }

    func book(id: String) throws -> Book? {
        try writer.read { try Book.fetchOne($0, key: id) }
    }

    func books(sortedBy order: BookSortOrder = .recentlyRead) throws -> [Book] {
        let books = try writer.read { try Book.fetchAll($0) }
        switch order {
        case .recentlyRead:
            return books.sorted { ($0.lastOpenedAt ?? $0.addedAt) > ($1.lastOpenedAt ?? $1.addedAt) }
        case .recentlyAdded:
            return books.sorted { $0.addedAt > $1.addedAt }
        case .title:
            // 按拼音顺序。
            let locale = Locale(identifier: "zh_CN")
            return books.sorted { $0.title.compare($1.title, options: [.numeric, .caseInsensitive], locale: locale) == .orderedAscending }
        }
    }

    func markOpened(id: String, at date: Date = Date()) throws {
        try writer.write { db in
            try db.execute(
                sql: "UPDATE books SET lastOpenedAt = ? WHERE id = ?",
                arguments: [date.timeIntervalSince1970, id]
            )
        }
    }

    func addReadingSeconds(_ seconds: Int, to id: String) throws {
        guard seconds > 0 else { return }
        try writer.write { db in
            try db.execute(
                sql: "UPDATE books SET readingSeconds = readingSeconds + ? WHERE id = ?",
                arguments: [seconds, id]
            )
        }
    }

    func totalReadingSeconds() throws -> Int {
        try writer.read { try Int.fetchOne($0, sql: "SELECT COALESCE(SUM(readingSeconds), 0) FROM books") ?? 0 }
    }

    // MARK: 书架搜索（FTS5）

    /// 中文没有空格，逐字拆开后再交给 FTS5，搜索词按短语匹配。
    static func searchTokens(_ text: String) -> String {
        var result = ""
        for scalar in text.precomposedStringWithCompatibilityMapping.lowercased().unicodeScalars {
            if CharacterSet.alphanumerics.contains(scalar) {
                if scalar.value >= 0x2E80 {
                    result += " \(scalar) "
                } else {
                    result.unicodeScalars.append(scalar)
                }
            } else {
                result += " "
            }
        }
        return result.split(separator: " ").joined(separator: " ")
    }

    private static func reindex(_ book: Book, in db: Database) throws {
        try db.execute(sql: "DELETE FROM book_search WHERE bookId = ?", arguments: [book.id])
        try db.execute(
            sql: "INSERT INTO book_search (bookId, content) VALUES (?, ?)",
            arguments: [book.id, searchTokens(book.title + " " + (book.author ?? ""))]
        )
    }

    func searchBooks(_ query: String) throws -> [Book] {
        let tokens = Self.searchTokens(query)
        guard !tokens.isEmpty else { return [] }
        let pattern = "\"\(tokens)\" *"
        return try writer.read { db in
            try Book.fetchAll(db, sql: """
            SELECT books.* FROM books
            JOIN book_search ON book_search.bookId = books.id
            WHERE book_search MATCH ?
            ORDER BY rank
            """, arguments: [pattern])
        }
    }

    // MARK: TXT 章节

    func chapters(bookId: String) throws -> [Chapter] {
        try writer.read { db in
            try Chapter
                .filter(Chapter.Columns.bookId == bookId)
                .order(Chapter.Columns.chapterIndex)
                .fetchAll(db)
        }
    }

    /// 整体替换章节索引，并顺手写回字数。
    func replaceChapters(_ chapters: [Chapter], bookId: String, wordCount: Int?) throws {
        try writer.write { db in
            try Chapter.filter(Chapter.Columns.bookId == bookId).deleteAll(db)
            for var chapter in chapters {
                chapter.bookId = bookId
                try chapter.insert(db)
            }
            if let wordCount {
                try db.execute(sql: "UPDATE books SET totalWordCount = ? WHERE id = ?", arguments: [wordCount, bookId])
            }
        }
    }

    // MARK: 进度

    func progress(bookId: String) throws -> ReadingProgress? {
        try writer.read { try ReadingProgress.fetchOne($0, key: bookId) }
    }

    func allProgress() throws -> [String: Double] {
        try writer.read { db in
            try ReadingProgress.fetchAll(db).reduce(into: [:]) { $0[$1.bookId] = $1.progression }
        }
    }

    func saveProgress(_ progress: ReadingProgress) throws {
        try writer.write { db in
            // 书可能刚被删除，此时忽略即可。
            guard try Book.exists(db, key: progress.bookId) else { return }
            try progress.save(db)
        }
    }

    // MARK: 高亮与批注

    func highlights(bookId: String) throws -> [Highlight] {
        try writer.read { db in
            try Highlight
                .filter(Highlight.Columns.bookId == bookId)
                .order(Highlight.Columns.createdAt)
                .fetchAll(db)
        }
    }

    func saveHighlight(_ highlight: Highlight) throws {
        try writer.write { try highlight.save($0) }
    }

    func deleteHighlight(id: String) throws {
        _ = try writer.write { try Highlight.deleteOne($0, key: id) }
    }

    // MARK: 书签

    func bookmarks(bookId: String) throws -> [Bookmark] {
        try writer.read { db in
            try Bookmark
                .filter(Bookmark.Columns.bookId == bookId)
                .order(Bookmark.Columns.progression)
                .fetchAll(db)
        }
    }

    func saveBookmark(_ bookmark: Bookmark) throws {
        try writer.write { try bookmark.save($0) }
    }

    func deleteBookmark(id: String) throws {
        _ = try writer.write { try Bookmark.deleteOne($0, key: id) }
    }
}
