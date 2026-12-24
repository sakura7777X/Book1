import UIKit

/// 玻璃滑块：拖动时圆钮放大并沿速度方向拉长，松手弹回。
final class GlassSlider: UIControl {
    private let track = UIView()
    private let fill = UIView()
    private let thumb = UIView()
    private let thumbCore = UIView()
    /// 拖动时一起唤醒、形变的玻璃。
    weak var glass: LiquidGlassView?

    var range: ClosedRange<CGFloat> = 0 ... 1 { didSet { setNeedsLayout() } }
    /// 松手时吸附的步长；0 表示连续。
    var step: CGFloat = 0
    private(set) var value: CGFloat = 0
    private(set) var isDragging = false

    var onChange: ((CGFloat) -> Void)?
    var onCommit: ((CGFloat) -> Void)?
    var formatAccessibilityValue: ((CGFloat) -> String)?

    private var dragOffset: CGFloat = 0
    private var springAnimator: UIViewPropertyAnimator?
    private let thumbSize = CGSize(width: 30, height: 22)
    private let feedback = UISelectionFeedbackGenerator()

    override init(frame: CGRect) {
        super.init(frame: frame)
        for view in [track, fill, thumb] {
            view.isUserInteractionEnabled = false
            addSubview(view)
        }
        track.layer.cornerRadius = 2.5
        fill.layer.cornerRadius = 2.5
        thumb.layer.cornerRadius = thumbSize.height / 2
        thumb.layer.shadowColor = UIColor.black.cgColor
        thumb.layer.shadowOpacity = 0.22
        thumb.layer.shadowRadius = 5
        thumb.layer.shadowOffset = CGSize(width: 0, height: 2)
        thumb.layer.shadowPath = UIBezierPath(roundedRect: CGRect(origin: .zero, size: thumbSize), cornerRadius: thumbSize.height / 2).cgPath
        thumb.addSubview(thumbCore)
        thumbCore.frame = CGRect(origin: .zero, size: thumbSize)
        thumbCore.layer.cornerRadius = thumbSize.height / 2
        thumbCore.layer.borderWidth = 0.5
        isAccessibilityElement = true
        accessibilityTraits = .adjustable
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: CGSize { CGSize(width: UIView.noIntrinsicMetric, height: 36) }

    func apply(theme: ReaderTheme) {
        track.backgroundColor = theme.glassLabel.withAlphaComponent(theme.isDark ? 0.2 : 0.14)
        fill.backgroundColor = theme.accent
        thumbCore.backgroundColor = theme.isDark ? UIColor(hex: "#E9E4DB") : .white
        thumbCore.layer.borderColor = UIColor(white: theme.isDark ? 1 : 0, alpha: 0.08).cgColor
    }

    func setValue(_ value: CGFloat) {
        guard !isDragging else { return }
        self.value = clamp(value)
        accessibilityValue = formatAccessibilityValue?(self.value)
        setNeedsLayout()
        if window == nil { return }
        layoutIfNeeded()
    }

    private func clamp(_ value: CGFloat) -> CGFloat { min(max(value, range.lowerBound), range.upperBound) }

    private var travel: ClosedRange<CGFloat> {
        let inset = thumbSize.width / 2
        return inset ... max(inset + 1, bounds.width - inset)
    }

    private func position(of value: CGFloat) -> CGFloat {
        let ratio = (value - range.lowerBound) / max(0.0001, range.upperBound - range.lowerBound)
        return travel.lowerBound + ratio * (travel.upperBound - travel.lowerBound)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let y = bounds.midY
        let x = position(of: value)
        track.frame = CGRect(x: 0, y: y - 2.5, width: bounds.width, height: 5)
        fill.frame = CGRect(x: 0, y: y - 2.5, width: x, height: 5)
        thumb.bounds = CGRect(origin: .zero, size: thumbSize)
        thumb.center = CGPoint(x: x, y: y)
    }

    // MARK: 触摸

    override func beginTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
        let x = touch.location(in: self).x
        isDragging = true
        let current = position(of: value)
        // 按在圆钮上保持相对位置；按在别处直接跳过去。
        dragOffset = abs(x - current) < 28 ? current - x : 0
        glass?.wake()
        glass?.setPressed(true)
        feedback.prepare()
        springThumb(to: CGAffineTransform(scaleX: 1.18, y: 1.18))
        move(to: x + dragOffset)
        return true
    }

    override func continueTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
        let x = touch.location(in: self).x
        let speed = min(1, abs(x - touch.previousLocation(in: self).x) / 14)
        springAnimator?.stopAnimation(true)
        thumb.transform = CGAffineTransform(scaleX: 1.18 + 0.28 * speed, y: 1.18 - 0.14 * speed)
        move(to: x + dragOffset)
        return true
    }

    override func endTracking(_ touch: UITouch?, with event: UIEvent?) { finish() }
    override func cancelTracking(with event: UIEvent?) { finish() }

    private func finish() {
        guard isDragging else { return }
        isDragging = false
        springThumb(to: .identity)
        glass?.setPressed(false, haptic: false)
        glass?.sleep()
        onCommit?(value)
    }

    private func move(to x: CGFloat) {
        let ratio = (min(max(x, travel.lowerBound), travel.upperBound) - travel.lowerBound) / (travel.upperBound - travel.lowerBound)
        var new = range.lowerBound + ratio * (range.upperBound - range.lowerBound)
        if step > 0 { new = clamp((new / step).rounded() * step) }
        guard new != value else { return }
        value = new
        if step > 0 { feedback.selectionChanged() }
        accessibilityValue = formatAccessibilityValue?(new)
        setNeedsLayout()
        layoutIfNeeded()
        onChange?(new)
        sendActions(for: .valueChanged)
    }

    private func springThumb(to transform: CGAffineTransform) {
        springAnimator?.stopAnimation(true)
        let animator = UIViewPropertyAnimator(duration: 0, timingParameters: LiquidGlassView.spring)
        animator.addAnimations { self.thumb.transform = transform }
        animator.startAnimation()
        springAnimator = animator
    }

    override func accessibilityIncrement() { adjust(1) }
    override func accessibilityDecrement() { adjust(-1) }

    private func adjust(_ direction: CGFloat) {
        let amount = step > 0 ? step : (range.upperBound - range.lowerBound) / 20
        value = clamp(value + direction * amount)
        accessibilityValue = formatAccessibilityValue?(value)
        setNeedsLayout()
        onChange?(value)
        onCommit?(value)
    }
}
