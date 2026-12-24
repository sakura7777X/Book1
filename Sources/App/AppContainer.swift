import UIKit

/// 依赖注入容器。整个 App 只在启动时创建一次。
@MainActor
final class AppContainer {
    let database: AppDatabase
    let repository: BookRepository
    let themeStore: ThemeStore
    let fontRegistry: FontRegistry
    let importer: BookImporter

    init(database: AppDatabase, themeStore: ThemeStore, fontRegistry: FontRegistry) {
        self.database = database
        repository = BookRepository(database: database)
        self.themeStore = themeStore
        self.fontRegistry = fontRegistry
        importer = BookImporter(repository: repository)
    }

    static func live() -> AppContainer {
        TestHooks.resetIfRequested()
        AppPaths.createAll()
        do {
            return AppContainer(
                database: try AppDatabase.open(at: AppPaths.database),
                themeStore: ThemeStore(),
                fontRegistry: FontRegistry()
            )
        } catch {
            fatalError("数据库无法打开：\(error)")
        }
    }
}
