import Foundation
import GRDB

/// 阅读进度。EPUB 存 Readium Locator JSON，TXT 存 `TXTLocator` JSON。
struct ReadingProgress: Codable, Hashable, Sendable {
    var bookId: String
    var locatorJSON: String
    /// 0.0 ~ 1.0 全书总进度。
    var progression: Double
    var updatedAt: Date
}

extension ReadingProgress: FetchableRecord, PersistableRecord {
    static let databaseTableName = "reading_progress"
    static let databaseDateEncodingStrategy: DatabaseDateEncodingStrategy = .timeIntervalSince1970
    static let databaseDateDecodingStrategy: DatabaseDateDecodingStrategy = .timeIntervalSince1970
}

/// TXT 位置：第几章 + 该章正文里的 UTF-16 偏移。与字号、屏幕大小无关。
struct TXTLocator: Codable, Hashable, Sendable {
    var chapterIndex: Int
    var utf16Offset: Int
    /// 仅划线使用：选中文字的长度。
    var utf16Length: Int?

    init(chapterIndex: Int, utf16Offset: Int, utf16Length: Int? = nil) {
        self.chapterIndex = chapterIndex
        self.utf16Offset = utf16Offset
        self.utf16Length = utf16Length
    }

    init?(json: String?) {
        guard
            let data = json?.data(using: .utf8),
            let value = try? JSONDecoder().decode(TXTLocator.self, from: data)
        else { return nil }
        self = value
    }

    var json: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(self) else { return "{}" }
        return String(decoding: data, as: UTF8.self)
    }
}
