import UIKit

final class SceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?
    private(set) var container: AppContainer!

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions) {
        guard let windowScene = scene as? UIWindowScene else { return }
        container = AppContainer.live()
        let window = UIWindow(windowScene: windowScene)
        window.rootViewController = PlaceholderViewController()
        window.makeKeyAndVisible()
        self.window = window
    }
}

final class PlaceholderViewController: UIViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = ReaderTheme.softPaper.background
    }
}
