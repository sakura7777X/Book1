import CoreGraphics
import Foundation

enum PageTurnStyle: String, Codable, CaseIterable, Identifiable, Sendable {
    /// 像真书一样把纸卷起来
    case curl
    /// 平滑覆盖
    case cover
    /// 左右滑动
    case slide

    var id: String { rawValue }
    var displayName: String {
        switch self {
        case .curl: return "仿真"
        case .cover: return "覆盖"
        case .slide: return "滑动"
        }
    }
}

/// 排版参数。默认值与范围取自规格书 6.2。
struct TypographyConfig: Codable, Hashable, Sendable {
    /// 字体标识，见 `FontRegistry`。
    var fontID: String = ReaderFont.pingFang.id
    var fontSize: CGFloat = 18.5
    var lineHeightMultiple: CGFloat = 1.75
    var horizontalMargin: CGFloat = 24
    var pageTurnStyle: PageTurnStyle = .curl

    static let fontSizeRange: ClosedRange<CGFloat> = 14 ... 28
    static let lineHeightRange: ClosedRange<CGFloat> = 1.4 ... 2.2
    static let marginRange: ClosedRange<CGFloat> = 16 ... 40
    /// 安全区之外的上下留白。
    static let verticalMargin: CGFloat = 16
    /// iPad 单栏限宽。
    static let maxColumnWidth: CGFloat = 640

    var paragraphSpacing: CGFloat { fontSize * 0.65 }
    var firstLineIndent: CGFloat { fontSize * 2 }
    var lineHeight: CGFloat { fontSize * lineHeightMultiple }

    func clamped() -> TypographyConfig {
        var copy = self
        copy.fontSize = min(max(fontSize, Self.fontSizeRange.lowerBound), Self.fontSizeRange.upperBound)
        copy.lineHeightMultiple = min(max(lineHeightMultiple, Self.lineHeightRange.lowerBound), Self.lineHeightRange.upperBound)
        copy.horizontalMargin = min(max(horizontalMargin, Self.marginRange.lowerBound), Self.marginRange.upperBound)
        return copy
    }
}
