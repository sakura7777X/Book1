import UIKit

struct TOCItem: Hashable, Sendable {
    let id: String
    let title: String
    let level: Int
    let locatorJSON: String
    let progression: Double?
}

struct ReaderTextSelection: Sendable {
    let text: String
    let locatorJSON: String
    let boundingRectInContainer: CGRect
}

@MainActor
protocol ReaderEngineDelegate: AnyObject {
    func engineDidToggleHUD(_ engine: any ReaderEngine)
    func engine(_ engine: any ReaderEngine, didUpdateProgress progression: Double, chapterTitle: String?, locatorJSON: String)
    func engine(_ engine: any ReaderEngine, didSelectText selection: ReaderTextSelection)
    func engineDidClearSelection(_ engine: any ReaderEngine)
    /// 通知液态玻璃刷新背景采样。
    func engineDidFinishPageTurn(_ engine: any ReaderEngine)
    /// 点到了一条已有的划线。
    func engine(_ engine: any ReaderEngine, didTapHighlight id: String, rect: CGRect)
    /// 已经在第一页或最后一页，没法再翻。
    func engine(_ engine: any ReaderEngine, didReachBoundaryAtEnd atEnd: Bool)
}

/// 统一阅读引擎协议。外层容器与所有玻璃浮层只认这个协议，不关心书的格式。
@MainActor
protocol ReaderEngine: UIViewController {
    var engineDelegate: ReaderEngineDelegate? { get set }
    /// 当前位置，供书签使用。
    var currentLocatorJSON: String? { get }

    func loadBook(_ book: Book, initialLocatorJSON: String?) async throws
    func apply(theme: ReaderTheme, typography: TypographyConfig)
    func fetchTableOfContents() async -> [TOCItem]
    func navigate(toLocatorJSON locatorJSON: String) async
    func navigate(toProgression progression: Double) async
    func goNextPage()
    func goPreviousPage()
    func addHighlight(_ highlight: Highlight)
    func removeHighlight(id: String)

    func clearSelection()
    /// 当前页开头的一小段文字，用作书签摘要。
    func currentExcerpt() async -> String
    /// 拖动进度条时显示的章节名。
    func chapterTitle(atProgression progression: Double) -> String?
}

/// 点击分区：左 28% 上一页，右 28% 下一页，中间 44% 呼出菜单。
enum TapZone: Equatable {
    case previous, next, menu

    static func zone(for x: CGFloat, width: CGFloat) -> TapZone {
        guard width > 0 else { return .menu }
        let ratio = x / width
        if ratio < 0.28 { return .previous }
        if ratio > 0.72 { return .next }
        return .menu
    }
}

/// 页眉页脚与正文区域的位置。两种引擎共用，保证视觉一致。
struct PageMetrics: Hashable {
    var pageSize: CGSize
    var contentRect: CGRect
    var headerY: CGFloat
    var footerY: CGFloat
    static let captionHeight: CGFloat = 14
    static let captionFontSize: CGFloat = 11

    init(pageSize: CGSize, safeArea: UIEdgeInsets, horizontalMargin: CGFloat) {
        self.pageSize = pageSize
        // 没有刘海的机型在状态栏隐藏后安全区会归零，这里取固定下限，避免呼出菜单时正文跳动。
        let safeTop = max(safeArea.top, 20)
        let safeBottom = max(safeArea.bottom, 14)
        headerY = safeTop
        footerY = pageSize.height - safeBottom - Self.captionHeight + (safeArea.bottom > 20 ? 10 : 0)
        let top = headerY + Self.captionHeight + TypographyConfig.verticalMargin
        let bottom = footerY - TypographyConfig.verticalMargin
        let available = pageSize.width - safeArea.left - safeArea.right - horizontalMargin * 2
        let width = max(80, min(available, TypographyConfig.maxColumnWidth))
        let x = safeArea.left + (pageSize.width - safeArea.left - safeArea.right - width) / 2
        contentRect = CGRect(x: x, y: top, width: width, height: max(60, bottom - top)).integral
    }
}

extension UIView {
    /// 整个窗口的安全区。转场动画会缩放阅读页，视图自身的 `safeAreaInsets` 会跟着变，用它排版会反复重排。
    var windowSafeArea: UIEdgeInsets {
        if let window { return window.safeAreaInsets }
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        return scenes.flatMap(\.windows).first(where: \.isKeyWindow)?.safeAreaInsets ?? .zero
    }
}
