import UIKit
import UniformTypeIdentifiers

/// 负责弹出系统“文件”选择器，并把选中的文件交给 `BookImporter`。
@MainActor
final class BookImportCoordinator: NSObject, UIDocumentPickerDelegate {
    struct Summary {
        var imported: [Book] = []
        var failures: [String] = []
    }

    private let importer: BookImporter
    private weak var presenter: UIViewController?
    var onProgress: ((String?) -> Void)?
    var onFinish: ((Summary) -> Void)?

    init(importer: BookImporter, presenter: UIViewController) {
        self.importer = importer
        self.presenter = presenter
    }

    func presentPicker() {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.epub, .plainText], asCopy: true)
        picker.allowsMultipleSelection = true
        picker.shouldShowFileExtensions = true
        picker.delegate = self
        presenter?.present(picker, animated: true)
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        Task { await importFiles(urls) }
    }

    @discardableResult
    func importFiles(_ urls: [URL]) async -> Summary {
        var summary = Summary()
        for (index, url) in urls.enumerated() {
            onProgress?(urls.count > 1 ? "正在导入 \(index + 1) / \(urls.count)" : "正在导入…")
            do {
                summary.imported.append(try await importer.importBook(at: url))
            } catch {
                summary.failures.append(error.localizedDescription)
            }
        }
        onProgress?(nil)
        onFinish?(summary)
        return summary
    }
}
