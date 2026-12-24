import Combine
import UIKit

/// 用户的主题、排版和阅读习惯设置，保存在本机 `UserDefaults`。
@MainActor
final class ThemeStore: ObservableObject {
    @Published var theme: ReaderTheme { didSet { save(theme.rawValue, .theme) } }
    @Published var typography: TypographyConfig { didSet { saveTypography() } }
    @Published var volumeKeysEnabled: Bool { didSet { save(volumeKeysEnabled, .volumeKeys) } }
    @Published var sortOrder: BookSortOrder { didSet { save(sortOrder.rawValue, .sortOrder) } }

    private enum Key: String {
        case theme = "reader.theme"
        case typography = "reader.typography"
        case volumeKeys = "reader.volumeKeys"
        case sortOrder = "shelf.sortOrder"
        case curlIntroduced = "reader.curlIntroduced"
        case lastDay = "reader.lastDayTheme"
        case lastNight = "reader.lastNightTheme"
    }

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        theme = defaults.string(forKey: Key.theme.rawValue).flatMap(ReaderTheme.init) ?? .softPaper
        var typography = defaults.data(forKey: Key.typography.rawValue)
            .flatMap { try? JSONDecoder().decode(TypographyConfig.self, from: $0) }?
            .clamped() ?? TypographyConfig()
        // 从 1.0 升级上来时换成新的仿真翻页，只换这一次，之后以用户的选择为准。
        if !defaults.bool(forKey: Key.curlIntroduced.rawValue) {
            typography.pageTurnStyle = .curl
            if let data = try? JSONEncoder().encode(typography) { defaults.set(data, forKey: Key.typography.rawValue) }
            defaults.set(true, forKey: Key.curlIntroduced.rawValue)
        }
        self.typography = typography
        volumeKeysEnabled = defaults.bool(forKey: Key.volumeKeys.rawValue)
        sortOrder = defaults.string(forKey: Key.sortOrder.rawValue).flatMap(BookSortOrder.init) ?? .recentlyRead
    }

    /// 日夜一键切换：记住各自最后用过的主题。
    func toggleDayNight() {
        if theme.isDark {
            defaults.set(theme.rawValue, forKey: Key.lastNight.rawValue)
            theme = defaults.string(forKey: Key.lastDay.rawValue).flatMap(ReaderTheme.init) ?? .softPaper
        } else {
            defaults.set(theme.rawValue, forKey: Key.lastDay.rawValue)
            theme = defaults.string(forKey: Key.lastNight.rawValue).flatMap(ReaderTheme.init) ?? .pineSoot
        }
    }

    private func save(_ value: Any, _ key: Key) {
        defaults.set(value, forKey: key.rawValue)
    }

    private func saveTypography() {
        if let data = try? JSONEncoder().encode(typography) {
            defaults.set(data, forKey: Key.typography.rawValue)
        }
    }
}
