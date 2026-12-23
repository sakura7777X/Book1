import MetalKit
import UIKit

/// 通用液态玻璃视图。把内容放进 `contentView`。
///
/// 零功耗休眠：内部的 `MTKView` 平时 `isPaused = true`，只有动画、按压拖拽或背景刷新时才短暂唤醒。
final class LiquidGlassView: UIView {
    struct Style: Equatable {
        var theme: ReaderTheme = .softPaper
        /// 面板类（目录、外观）文字多，底色要更实一些。
        var extraTint: CGFloat = 0
        var bevelWidth: CGFloat = 13
        var refraction: CGFloat = 22
    }

    /// 弹簧参数取自规格书 5.2。
    static var spring: UISpringTimingParameters {
        UISpringTimingParameters(mass: 1.0, stiffness: 360, damping: 28, initialVelocity: .zero)
    }

    static let pressedScale: CGFloat = 1.03

    let contentView = UIView()
    var style = Style() { didSet { if style != oldValue { applyStyle() } } }
    var cornerRadius: CGFloat = 24 { didSet { if cornerRadius != oldValue { setNeedsLayout() } } }

    private weak var sampler: BackdropSampler?
    private let metalView: MTKView?
    private let fallbackView = UIView()
    private let shadowView = UIView()
    private var wakeCount = 0
    private var pressAnimator: UIViewPropertyAnimator?
    private lazy var impact = UIImpactFeedbackGenerator(style: .light)

    init(sampler: BackdropSampler) {
        self.sampler = sampler
        if let renderer = GlassRenderer.shared {
            metalView = MTKView(frame: .zero, device: renderer.device)
        } else {
            metalView = nil
        }
        super.init(frame: .zero)
        backgroundColor = .clear

        shadowView.isUserInteractionEnabled = false
        shadowView.layer.shadowColor = UIColor.black.cgColor
        shadowView.layer.shadowRadius = 18
        shadowView.layer.shadowOffset = CGSize(width: 0, height: 8)
        addSubview(shadowView)

        fallbackView.isUserInteractionEnabled = false
        fallbackView.layer.cornerCurve = .continuous
        fallbackView.layer.borderWidth = 1 / UIScreen.main.scale
        addSubview(fallbackView)

        if let metalView {
            metalView.isPaused = true
            metalView.enableSetNeedsDisplay = true
            metalView.framebufferOnly = true
            metalView.isOpaque = false
            metalView.backgroundColor = .clear
            metalView.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
            metalView.colorPixelFormat = .bgra8Unorm
            metalView.preferredFramesPerSecond = UIScreen.main.maximumFramesPerSecond
            metalView.isUserInteractionEnabled = false
            metalView.delegate = self
            // 与位移动画同一帧提交，避免玻璃与内容错位。
            (metalView.layer as? CAMetalLayer)?.presentsWithTransaction = false
            addSubview(metalView)
        }
        addSubview(contentView)
        sampler.register(self)
        applyStyle()
        NotificationCenter.default.addObserver(
            self, selector: #selector(accessibilityChanged),
            name: UIAccessibility.reduceTransparencyStatusDidChangeNotification, object: nil
        )
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    /// 供测试与自检：当前是否真的在休眠。
    var isAsleep: Bool { metalView?.isPaused ?? true }
    var usesMetal: Bool { metalView != nil && !UIAccessibility.isReduceTransparencyEnabled }

    override func layoutSubviews() {
        super.layoutSubviews()
        // 用 bounds 与 center，避免在变形动画中被 frame 干扰。
        for view in [shadowView, fallbackView, metalView, contentView].compactMap({ $0 }) {
            view.bounds = CGRect(origin: .zero, size: bounds.size)
            view.center = CGPoint(x: bounds.midX, y: bounds.midY)
        }
        let radius = min(cornerRadius, min(bounds.width, bounds.height) / 2)
        fallbackView.layer.cornerRadius = radius
        contentView.layer.cornerRadius = radius
        shadowView.layer.shadowPath = UIBezierPath(roundedRect: bounds, cornerRadius: radius).cgPath
        renderOnce()
    }

    private func applyStyle() {
        let theme = style.theme
        let usesMetal = usesMetal
        metalView?.isHidden = !usesMetal
        fallbackView.isHidden = usesMetal
        fallbackView.backgroundColor = UIColor(hex: theme.glassTintHex).withAlphaComponent(0.97)
        fallbackView.layer.borderColor = theme.secondary.withAlphaComponent(0.3).cgColor
        shadowView.layer.shadowOpacity = theme.isDark ? 0.42 : 0.16
        renderOnce()
    }

    @objc private func accessibilityChanged() { applyStyle() }

    // MARK: 唤醒与休眠

    func backdropDidChange() { renderOnce() }

    /// 只画一帧，然后继续休眠。
    private func renderOnce() {
        guard let metalView, window != nil, !isHidden, metalView.isPaused, bounds.width > 0 else { return }
        metalView.setNeedsDisplay()
    }

    /// 开始连续渲染；必须与 `sleep()` 成对调用。
    func wake() {
        wakeCount += 1
        guard let metalView, usesMetal, wakeCount == 1 else { return }
        metalView.enableSetNeedsDisplay = false
        metalView.isPaused = false
    }

    func sleep() {
        wakeCount = max(0, wakeCount - 1)
        guard let metalView, wakeCount == 0 else { return }
        metalView.isPaused = true
        metalView.enableSetNeedsDisplay = true
        renderOnce()
    }

    /// 让玻璃在一段动画期间保持清醒，动画结束自动休眠。
    func stayAwake(during animator: UIViewPropertyAnimator) {
        wake()
        animator.addCompletion { [weak self] _ in self?.sleep() }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil {
            // 离开屏幕时无条件挂起。
            wakeCount = 0
            metalView?.isPaused = true
            metalView?.enableSetNeedsDisplay = true
        } else {
            renderOnce()
        }
    }

    override var isHidden: Bool { didSet { if !isHidden { renderOnce() } } }

    // MARK: 按压形变

    func setPressed(_ pressed: Bool, haptic: Bool = true) {
        if pressed, haptic { impact.impactOccurred() }
        pressAnimator?.stopAnimation(true)
        // 被打断的动画不会再回调，先把它欠的休眠还上。
        if pressAnimator != nil { sleep() }
        let animator = UIViewPropertyAnimator(duration: 0, timingParameters: Self.spring)
        animator.addAnimations {
            self.transform = pressed ? CGAffineTransform(scaleX: Self.pressedScale, y: Self.pressedScale) : .identity
        }
        wake()
        animator.addCompletion { [weak self] _ in
            guard let self, pressAnimator === animator else { return }
            pressAnimator = nil
            sleep()
        }
        pressAnimator = animator
        animator.startAnimation()
    }
}

extension LiquidGlassView: MTKViewDelegate {
    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        guard
            let renderer = GlassRenderer.shared, let sampler,
            let blurred = sampler.blurred, let sharp = sampler.sharp, let source = sampler.source,
            source.bounds.width > 0, source.bounds.height > 0,
            let descriptor = view.currentRenderPassDescriptor,
            let commands = renderer.queue.makeCommandBuffer(),
            let encoder = commands.makeRenderCommandEncoder(descriptor: descriptor)
        else { return }

        // 用“正在显示的”图层位置，弹簧动画中折射才会跟着背景走。
        let layer = layer.presentation() ?? layer
        let sourceLayer = source.layer.presentation() ?? source.layer
        let rect = layer.convert(layer.bounds, to: sourceLayer)
        let press = max(0, min(1.5, (rect.width / max(1, bounds.width) - 1) / (Self.pressedScale - 1)))
        var uniforms = uniforms(rect: rect, source: source.bounds.size, press: press, scale: view.contentScaleFactor)

        encoder.setRenderPipelineState(renderer.glassPipeline)
        encoder.setFragmentTexture(blurred, index: 0)
        encoder.setFragmentTexture(sharp, index: 1)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<GlassUniforms>.stride, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
        if let drawable = view.currentDrawable { commands.present(drawable) }
        commands.commit()
    }

    private func uniforms(rect: CGRect, source: CGSize, press: CGFloat, scale: CGFloat) -> GlassUniforms {
        let theme = style.theme
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0
        UIColor(hex: theme.glassTintHex).getRed(&red, green: &green, blue: &blue, alpha: nil)
        let alpha = min(0.96, theme.glassTintAlpha + style.extraTint)
        // 矮胶囊的折射带不能超过半高，否则上下两边会互相打架。
        let bevel = min(style.bevelWidth, min(bounds.width, bounds.height) * 0.42)
        return GlassUniforms(
            uvRect: SIMD4(
                Float(rect.minX / source.width), Float(rect.minY / source.height),
                Float(rect.width / source.width), Float(rect.height / source.height)
            ),
            tint: SIMD4(Float(red), Float(green), Float(blue), Float(alpha)),
            rim: SIMD4(1, 1, 1, theme.isDark ? 0.16 : 0.65),
            size: SIMD2(Float(bounds.width), Float(bounds.height)),
            cornerRadius: Float(cornerRadius),
            bevelWidth: Float(bevel),
            refraction: Float(style.refraction * (1 + 0.45 * press)),
            aberration: 0.0015,
            pixel: Float(1 / max(1, scale)),
            highlight: theme.isDark ? 0.45 : 1
        )
    }
}
