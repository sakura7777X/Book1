import UIKit

/// “覆盖”翻页时贴在纸右边的一条：能看见的纸张厚度，加上投在下一页的影子。
final class SheetEdgeView: UIView {
    static let width: CGFloat = 52
    private static let thickness: CGFloat = 4

    private let shadow = CAGradientLayer()
    private let layers = (0 ..< 3).map { _ in CALayer() }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        shadow.startPoint = CGPoint(x: 0, y: 0.5)
        shadow.endPoint = CGPoint(x: 1, y: 0.5)
        shadow.locations = [0, 0.18, 0.5, 1]
        layer.addSublayer(shadow)
        layers.forEach(layer.addSublayer)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func apply(theme: ReaderTheme) {
        let strength: [CGFloat] = theme.isDark ? [0.75, 0.45, 0.16, 0] : [0.42, 0.24, 0.08, 0]
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        shadow.colors = strength.map { UIColor(white: 0, alpha: $0).cgColor }
        // 叠着的几张纸边，一深一浅。
        let tones: [CGFloat] = theme.isDark ? [0.34, 0.2, 0.28] : [0.99, 0.8, 0.93]
        for (layer, tone) in zip(layers, tones) { layer.backgroundColor = UIColor(white: tone, alpha: 1).cgColor }
        CATransaction.commit()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let step = Self.thickness / CGFloat(layers.count)
        for (index, layer) in layers.enumerated() {
            layer.frame = CGRect(x: CGFloat(index) * step, y: 0, width: step, height: bounds.height)
        }
        shadow.frame = CGRect(x: Self.thickness, y: 0, width: bounds.width - Self.thickness, height: bounds.height)
        CATransaction.commit()
    }

    /// 放到 `sheet` 的右边缘外侧。
    func attach(to sheet: UIView, theme: ReaderTheme) {
        apply(theme: theme)
        frame = CGRect(x: sheet.bounds.maxX, y: 0, width: Self.width, height: sheet.bounds.height)
        if superview !== sheet { sheet.addSubview(self) }
        isHidden = false
    }
}
