import UIKit

/// 依赖注入容器。整个 App 只在启动时创建一次。
@MainActor
final class AppContainer {
    let database: AppDatabase
    let repository: BookRepository
    let themeStore: ThemeStore

    init(database: AppDatabase, themeStore: ThemeStore) {
        self.database = database
        repository = BookRepository(database: database)
        self.themeStore = themeStore
    }

    static func live() -> AppContainer {
        AppPaths.createAll()
        do {
            return AppContainer(database: try AppDatabase.open(at: AppPaths.database), themeStore: ThemeStore())
        } catch {
            fatalError("数据库无法打开：\(error)")
        }
    }
}
