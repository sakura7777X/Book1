import Combine
import UIKit

final class SceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?
    private var container: AppContainer!
    private var bookshelf: BookshelfViewController!
    private var presenter: ReaderPresenter!
    private var themeSubscription: AnyCancellable?

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions) {
        guard let windowScene = scene as? UIWindowScene else { return }
        container = AppContainer.live()
        if let theme = TestHooks.theme { container.themeStore.theme = theme }
        if let font = TestHooks.fontToImport { _ = try? container.fontRegistry.importFont(from: font) }

        bookshelf = BookshelfViewController(container: container)
        presenter = ReaderPresenter(container: container)
        bookshelf.onOpenBook = { [weak self] book, shelf in self?.presenter.open(book, from: shelf) }
        let navigation = ShelfNavigationController(rootViewController: bookshelf)
        navigation.navigationBar.prefersLargeTitles = true

        let window = UIWindow(windowScene: windowScene)
        window.rootViewController = navigation
        window.makeKeyAndVisible()
        self.window = window
        // 长按菜单、系统弹窗由窗口呈现，深浅色跟随阅读主题。
        themeSubscription = container.themeStore.$theme.sink { [weak window] theme in
            window?.overrideUserInterfaceStyle = theme.interfaceStyle
        }

        let files = TestHooks.filesToImport + connectionOptions.urlContexts.map(\.url)
        if !files.isEmpty { Task { await bookshelf.importFiles(files) } }
    }

    /// 从“文件”等 App 里用“用 LuminaReader 打开”进来。
    func scene(_ scene: UIScene, openURLContexts URLContexts: Set<UIOpenURLContext>) {
        let files = URLContexts.map(\.url)
        Task { await bookshelf.importFiles(files) }
    }
}

/// 状态栏颜色跟随当前页面。
final class ShelfNavigationController: UINavigationController {
    override var childForStatusBarStyle: UIViewController? { topViewController }
}
