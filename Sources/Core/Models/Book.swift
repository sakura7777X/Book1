import Foundation
import GRDB

enum BookFormat: String, Codable, CaseIterable, Sendable {
    case epub
    case txt
}

/// 书籍主表的一行。
struct Book: Codable, Identifiable, Hashable, Sendable {
    var id: String
    var title: String
    var author: String?
    var format: BookFormat
    /// 相对 `Documents/Books/` 的路径。
    var filePath: String
    /// 相对 `Documents/Covers/` 的路径。
    var coverPath: String?
    var fileSize: Int64
    /// TXT 检测到的原始编码名，例如 `UTF-8`、`GB18030`。
    var encoding: String?
    var totalWordCount: Int
    var addedAt: Date
    var lastOpenedAt: Date?
    var readingSeconds: Int

    init(
        id: String = UUID().uuidString,
        title: String,
        author: String? = nil,
        format: BookFormat,
        filePath: String,
        coverPath: String? = nil,
        fileSize: Int64,
        encoding: String? = nil,
        totalWordCount: Int = 0,
        addedAt: Date = Date(),
        lastOpenedAt: Date? = nil,
        readingSeconds: Int = 0
    ) {
        self.id = id
        self.title = title
        self.author = author
        self.format = format
        self.filePath = filePath
        self.coverPath = coverPath
        self.fileSize = fileSize
        self.encoding = encoding
        self.totalWordCount = totalWordCount
        self.addedAt = addedAt
        self.lastOpenedAt = lastOpenedAt
        self.readingSeconds = readingSeconds
    }
}

extension Book: FetchableRecord, PersistableRecord {
    static let databaseTableName = "books"
    static let databaseDateEncodingStrategy: DatabaseDateEncodingStrategy = .timeIntervalSince1970
    static let databaseDateDecodingStrategy: DatabaseDateDecodingStrategy = .timeIntervalSince1970

    enum Columns {
        static let id = Column(CodingKeys.id)
        static let title = Column(CodingKeys.title)
        static let author = Column(CodingKeys.author)
        static let addedAt = Column(CodingKeys.addedAt)
        static let lastOpenedAt = Column(CodingKeys.lastOpenedAt)
        static let readingSeconds = Column(CodingKeys.readingSeconds)
    }
}

extension Book {
    var fileURL: URL { AppPaths.books.appendingPathComponent(filePath) }
    var coverURL: URL? { coverPath.map { AppPaths.covers.appendingPathComponent($0) } }
}
