import UIKit

/// 把书架与阅读页接起来，并持有转场对象。
@MainActor
final class ReaderPresenter {
    private let container: AppContainer
    private var transition: CoverExpandTransition?
    private var isBusy = false

    init(container: AppContainer) { self.container = container }

    func open(_ book: Book, from shelf: BookshelfViewController) {
        guard !isBusy, shelf.presentedViewController == nil else { return }
        isBusy = true
        let reader = ReaderContainerViewController(book: book, container: container)
        let transition = CoverExpandTransition(bookID: book.id, shelf: shelf, reader: reader)
        self.transition = transition
        reader.modalPresentationStyle = .fullScreen
        reader.modalPresentationCapturesStatusBarAppearance = true
        reader.transitioningDelegate = transition
        reader.onExit = { [weak self, weak reader, weak shelf] in
            guard let self, let reader, let shelf, !isBusy else { return }
            isBusy = true
            Task {
                // 先把书架排好序，封面才能缩回正确的格位。
                await shelf.prepareForReturn(to: book.id)
                reader.dismiss(animated: true) {
                    self.isBusy = false
                    self.transition = nil
                }
            }
        }
        shelf.present(reader, animated: true) { [weak self] in self?.isBusy = false }
    }
}
