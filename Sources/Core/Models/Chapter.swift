import Foundation
import GRDB

/// TXT 章节索引表的一行。`byteOffset` / `byteLength` 指向 UTF-8 正文文件。
struct Chapter: Codable, Hashable, Sendable {
    var id: Int64?
    var bookId: String
    var chapterIndex: Int
    var title: String
    var byteOffset: Int
    var byteLength: Int
}

extension Chapter: FetchableRecord, MutablePersistableRecord {
    static let databaseTableName = "txt_chapters"

    enum Columns {
        static let bookId = Column(CodingKeys.bookId)
        static let chapterIndex = Column(CodingKeys.chapterIndex)
    }

    mutating func didInsert(_ inserted: InsertionSuccess) {
        id = inserted.rowID
    }
}
