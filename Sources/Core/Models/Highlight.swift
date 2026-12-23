import Foundation
import GRDB

struct Highlight: Codable, Identifiable, Hashable, Sendable {
    var id: String
    var bookId: String
    var locatorJSON: String
    var selectedText: String
    var note: String?
    var colorHex: String
    var createdAt: Date

    static let defaultColorHex = "#F2C94C"

    init(
        id: String = UUID().uuidString,
        bookId: String,
        locatorJSON: String,
        selectedText: String,
        note: String? = nil,
        colorHex: String = Highlight.defaultColorHex,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.bookId = bookId
        self.locatorJSON = locatorJSON
        self.selectedText = selectedText
        self.note = note
        self.colorHex = colorHex
        self.createdAt = createdAt
    }
}

extension Highlight: FetchableRecord, PersistableRecord {
    static let databaseTableName = "highlights"
    static let databaseDateEncodingStrategy: DatabaseDateEncodingStrategy = .timeIntervalSince1970
    static let databaseDateDecodingStrategy: DatabaseDateDecodingStrategy = .timeIntervalSince1970

    enum Columns {
        static let bookId = Column(CodingKeys.bookId)
        static let createdAt = Column(CodingKeys.createdAt)
    }
}

/// 书签（规格书的顶栏有书签按钮，但原表结构里没有对应的表，因此补了这一张）。
struct Bookmark: Codable, Identifiable, Hashable, Sendable {
    var id: String
    var bookId: String
    var locatorJSON: String
    var chapterTitle: String?
    var excerpt: String?
    var progression: Double
    var createdAt: Date

    init(
        id: String = UUID().uuidString,
        bookId: String,
        locatorJSON: String,
        chapterTitle: String?,
        excerpt: String?,
        progression: Double,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.bookId = bookId
        self.locatorJSON = locatorJSON
        self.chapterTitle = chapterTitle
        self.excerpt = excerpt
        self.progression = progression
        self.createdAt = createdAt
    }
}

extension Bookmark: FetchableRecord, PersistableRecord {
    static let databaseTableName = "bookmarks"
    static let databaseDateEncodingStrategy: DatabaseDateEncodingStrategy = .timeIntervalSince1970
    static let databaseDateDecodingStrategy: DatabaseDateDecodingStrategy = .timeIntervalSince1970

    enum Columns {
        static let bookId = Column(CodingKeys.bookId)
        static let progression = Column(CodingKeys.progression)
    }
}
