import Foundation
import ReadiumShared
import ReadiumStreamer
import UIKit

enum PublicationError: LocalizedError {
    case unreadable
    case protected

    var errorDescription: String? {
        switch self {
        case .unreadable: return "这本 EPUB 已损坏或格式不标准，无法打开。"
        case .protected: return "这本 EPUB 带有版权保护（DRM），无法打开。"
        }
    }
}

/// 打开本地 EPUB。用的是一个永远不联网的 HTTP 客户端，确保阅读器不会向外发请求。
enum PublicationLoader {
    private struct OfflineHTTPClient: HTTPClient {
        func stream(
            request: any HTTPRequestConvertible,
            consume: @escaping (Data, Double?) -> HTTPResult<Void>
        ) async -> HTTPResult<HTTPResponse> {
            .failure(.offline(nil))
        }
    }

    struct Metadata {
        var title: String?
        var author: String?
        var cover: UIImage?
    }

    static func open(_ url: URL) async throws -> Publication {
        guard let file = FileURL(url: url) else { throw PublicationError.unreadable }
        let retriever = AssetRetriever(httpClient: OfflineHTTPClient())
        guard case let .success(asset) = await retriever.retrieve(url: file) else {
            throw PublicationError.unreadable
        }
        let opener = PublicationOpener(parser: EPUBParser())
        guard case let .success(publication) = await opener.open(asset: asset, allowUserInteraction: false) else {
            throw PublicationError.unreadable
        }
        guard !publication.isRestricted else { throw PublicationError.protected }
        return publication
    }

    static func metadata(of url: URL) async throws -> Metadata {
        let publication = try await open(url)
        let authors = publication.metadata.authors.map(\.name).joined(separator: "、")
        var cover: UIImage?
        if case let .success(image) = await publication.cover() { cover = image }
        return Metadata(
            title: publication.metadata.title?.trimmingCharacters(in: .whitespacesAndNewlines),
            author: authors.isEmpty ? nil : authors,
            cover: cover
        )
    }
}
