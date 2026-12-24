import UIKit

/// 四套阅读主题。颜色取自规格书 6.1。
enum ReaderTheme: String, Codable, CaseIterable, Identifiable, Sendable {
    /// 柔纸（默认日间）
    case softPaper
    /// 羊皮（护眼暖调）
    case parchment
    /// 松烟（深炭夜间）
    case pineSoot
    /// 墨夜（OLED 极夜）
    case inkNight

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .softPaper: return "柔纸"
        case .parchment: return "羊皮"
        case .pineSoot: return "松烟"
        case .inkNight: return "墨夜"
        }
    }

    var isDark: Bool { self == .pineSoot || self == .inkNight }

    var backgroundHex: String {
        switch self {
        case .softPaper: return "#F6F3EC"
        case .parchment: return "#EFE7D6"
        case .pineSoot: return "#1B1C1E"
        case .inkNight: return "#0D0E10"
        }
    }

    var textHex: String {
        switch self {
        case .softPaper: return "#262422"
        case .parchment: return "#2F271E"
        case .pineSoot: return "#C9C5BD"
        case .inkNight: return "#ABA79F"
        }
    }

    var secondaryHex: String {
        switch self {
        case .softPaper: return "#8A847A"
        case .parchment: return "#8C7F6C"
        case .pineSoot: return "#6E6D6A"
        case .inkNight: return "#555553"
        }
    }

    var accentHex: String {
        switch self {
        case .softPaper: return "#8C5A3C"
        case .parchment: return "#9A5B25"
        case .pineSoot: return "#C89B6E"
        case .inkNight: return "#B5895E"
        }
    }

    var glassTintHex: String {
        switch self {
        case .softPaper: return "#FFFFFF"
        case .parchment: return "#FAF5EB"
        case .pineSoot: return "#2C2D30"
        case .inkNight: return "#1C1D20"
        }
    }

    var glassTintAlpha: CGFloat {
        switch self {
        case .softPaper: return 0.42
        case .parchment: return 0.45
        case .pineSoot: return 0.48
        case .inkNight: return 0.52
        }
    }

    var background: UIColor { UIColor(hex: backgroundHex) }
    var text: UIColor { UIColor(hex: textHex) }
    var secondary: UIColor { UIColor(hex: secondaryHex) }
    var accent: UIColor { UIColor(hex: accentHex) }
    var glassTint: UIColor { UIColor(hex: glassTintHex).withAlphaComponent(glassTintAlpha) }
    /// 玻璃面板上的文字：比正文略重，保证在半透明底上清楚。
    var glassLabel: UIColor { isDark ? UIColor(hex: "#ECE8E0") : UIColor(hex: "#262422") }
    var glassSecondaryLabel: UIColor { glassLabel.withAlphaComponent(0.62) }

    var statusBarStyle: UIStatusBarStyle { isDark ? .lightContent : .darkContent }
    var interfaceStyle: UIUserInterfaceStyle { isDark ? .dark : .light }
}

extension UIColor {
    /// 支持 `#RRGGBB` 与 `RRGGBB`。
    convenience init(hex: String, alpha: CGFloat = 1) {
        var value: UInt64 = 0
        let digits = hex.trimmingCharacters(in: CharacterSet(charactersIn: "# "))
        Scanner(string: digits).scanHexInt64(&value)
        self.init(
            red: CGFloat((value >> 16) & 0xFF) / 255,
            green: CGFloat((value >> 8) & 0xFF) / 255,
            blue: CGFloat(value & 0xFF) / 255,
            alpha: alpha
        )
    }
}
