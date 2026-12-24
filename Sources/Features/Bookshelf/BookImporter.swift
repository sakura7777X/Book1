import Foundation
import UIKit

enum BookImportError: LocalizedError {
    case unsupported(String)
    case empty(String)
    case duplicate(String)

    var errorDescription: String? {
        switch self {
        case let .unsupported(name): return "“\(name)”不是 TXT 或 EPUB 文件。"
        case let .empty(name): return "“\(name)”是空文件。"
        case let .duplicate(title): return "《\(title)》已经在书架上了。"
        }
    }
}

/// 把外部文件拷进沙盒并登记入库。与界面无关，方便单独测试。
final class BookImporter: Sendable {
    private let repository: BookRepository
    private let booksDirectory: URL
    private let coversDirectory: URL

    init(repository: BookRepository, booksDirectory: URL = AppPaths.books, coversDirectory: URL = AppPaths.covers) {
        self.repository = repository
        self.booksDirectory = booksDirectory
        self.coversDirectory = coversDirectory
        for url in [booksDirectory, coversDirectory] {
            try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        }
    }

    func importBook(at source: URL) async throws -> Book {
        try await Task.detached(priority: .userInitiated) { [self] in
            let scoped = source.startAccessingSecurityScopedResource()
            defer { if scoped { source.stopAccessingSecurityScopedResource() } }

            let name = source.lastPathComponent
            let size = (try FileManager.default.attributesOfItem(atPath: source.path)[.size] as? NSNumber)?.int64Value ?? 0
            guard size > 0 else { throw BookImportError.empty(name) }

            switch source.pathExtension.lowercased() {
            case "epub": return try await importEPUB(source, size: size)
            case "txt", "text": return try importTXT(source, size: size)
            default: throw BookImportError.unsupported(name)
            }
        }.value
    }

    func delete(_ book: Book) throws {
        try repository.delete(id: book.id)
        try? FileManager.default.removeItem(at: booksDirectory.appendingPathComponent(book.filePath))
        if let cover = book.coverPath {
            try? FileManager.default.removeItem(at: coversDirectory.appendingPathComponent(cover))
        }
    }

    func redrawGeneratedCover(for book: Book) throws {
        _ = try saveCover(CoverGenerator.image(title: book.title, author: book.author), id: book.id)
    }

    // MARK: 各格式

    private func importTXT(_ source: URL, size: Int64) throws -> Book {
        let info = Self.parseFileName(source.deletingPathExtension().lastPathComponent)
        try checkDuplicate(title: info.title, format: .txt, size: size)

        let id = UUID().uuidString
        let target = booksDirectory.appendingPathComponent("\(id).txt")
        do {
            let result = try TextNormalizer.normalize(source: source, destination: target)
            let cover = try saveCover(CoverGenerator.image(title: info.title, author: info.author), id: id)
            let book = Book(
                id: id, title: info.title, author: info.author, format: .txt,
                filePath: target.lastPathComponent, coverPath: cover,
                fileSize: size, encoding: result.encoding.rawValue
            )
            try repository.insert(book)
            return book
        } catch {
            cleanUp(id: id, file: target)
            throw error
        }
    }

    private func importEPUB(_ source: URL, size: Int64) async throws -> Book {
        let id = UUID().uuidString
        let target = booksDirectory.appendingPathComponent("\(id).epub")
        do {
            try FileManager.default.copyItem(at: source, to: target)
            let metadata = try await PublicationLoader.metadata(of: target)
            let fallback = Self.parseFileName(source.deletingPathExtension().lastPathComponent)
            let title = metadata.title.flatMap { $0.isEmpty ? nil : $0 } ?? fallback.title
            let author = metadata.author ?? fallback.author
            try checkDuplicate(title: title, format: .epub, size: size)
            let cover = try saveCover(metadata.cover ?? CoverGenerator.image(title: title, author: author), id: id)
            let book = Book(
                id: id, title: title, author: author, format: .epub,
                filePath: target.lastPathComponent, coverPath: cover, fileSize: size
            )
            try repository.insert(book)
            return book
        } catch {
            cleanUp(id: id, file: target)
            throw error
        }
    }

    // MARK: 辅助

    private func checkDuplicate(title: String, format: BookFormat, size: Int64) throws {
        let exists = try repository.books().contains { $0.title == title && $0.format == format && $0.fileSize == size }
        if exists { throw BookImportError.duplicate(title) }
    }

    private func cleanUp(id: String, file: URL) {
        try? FileManager.default.removeItem(at: file)
        try? FileManager.default.removeItem(at: coversDirectory.appendingPathComponent("\(id).jpg"))
    }

    private func saveCover(_ image: UIImage, id: String) throws -> String {
        let maxHeight: CGFloat = 1000
        let pixelHeight = image.size.height * image.scale
        let ratio = min(1, maxHeight / max(pixelHeight, 1))
        let target = CGSize(width: max(1, image.size.width * image.scale * ratio), height: max(1, pixelHeight * ratio))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let resized = UIGraphicsImageRenderer(size: target, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: target))
        }
        let name = "\(id).jpg"
        try resized.jpegData(compressionQuality: 0.88)?.write(to: coversDirectory.appendingPathComponent(name))
        return name
    }

    /// 从文件名里拆出书名和作者，例如“《山海旅人》作者：林一”“山海旅人 作者：林一”。
    static func parseFileName(_ raw: String) -> (title: String, author: String?) {
        var name = raw.replacingOccurrences(of: "_", with: " ").trimmingCharacters(in: .whitespaces)
        var author: String?
        let pattern = #"[\s\-—(（\[【]*(作者\s*[:：]?|\bby\b\s*[:：]?)\s*"#
        if let range = name.range(of: pattern, options: [.regularExpression, .caseInsensitive]),
           range.lowerBound > name.startIndex {
            let tail = name[range.upperBound...].trimmingCharacters(in: CharacterSet(charactersIn: " )）]】"))
            if !tail.isEmpty {
                author = tail
                name = String(name[..<range.lowerBound])
            }
        }
        if let open = name.firstIndex(of: "《"), let close = name.lastIndex(of: "》"), open < close {
            let inner = String(name[name.index(after: open) ..< close])
            if !inner.isEmpty { name = inner }
        }
        name = name.trimmingCharacters(in: .whitespaces)
        return (name.isEmpty ? raw : name, author)
    }
}
