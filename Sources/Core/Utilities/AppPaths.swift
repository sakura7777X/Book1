import Foundation

/// 沙盒里的固定目录。
enum AppPaths {
    static let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    static let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    static let books = documents.appendingPathComponent("Books", isDirectory: true)
    static let covers = documents.appendingPathComponent("Covers", isDirectory: true)
    static let fonts = documents.appendingPathComponent("Fonts", isDirectory: true)
    static let database = support.appendingPathComponent("Lumina/lumina.sqlite")

    static func createAll() {
        for url in [books, covers, fonts, database.deletingLastPathComponent()] {
            try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        }
    }
}
