import Foundation

/// 只在调试版里生效的开关，供云端界面测试使用；正式安装包里全部是空操作。
enum TestHooks {
    private static func value(_ key: String) -> String? {
        #if DEBUG
        return ProcessInfo.processInfo.environment[key]
        #else
        return nil
        #endif
    }

    /// 清空沙盒，从零开始。
    static func resetIfRequested() {
        guard value("LUMINA_RESET") == "1" else { return }
        for url in [AppPaths.books, AppPaths.covers, AppPaths.fonts, AppPaths.database.deletingLastPathComponent()] {
            try? FileManager.default.removeItem(at: url)
        }
        if let domain = Bundle.main.bundleIdentifier {
            UserDefaults.standard.removePersistentDomain(forName: domain)
        }
    }

    /// 启动后自动导入的文件，用 `|` 分隔。
    static var filesToImport: [URL] {
        (value("LUMINA_IMPORT") ?? "").split(separator: "|").map { URL(fileURLWithPath: String($0)) }
    }

    static var fontToImport: URL? {
        value("LUMINA_FONT").map { URL(fileURLWithPath: $0) }
    }

    static var theme: ReaderTheme? {
        value("LUMINA_THEME").flatMap(ReaderTheme.init)
    }
}
