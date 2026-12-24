import UIKit

/// 玻璃面板的共同行为：弹簧进出、点外面关闭、拖动关闭。目录抽屉与外观面板都基于它。
class GlassPanelViewController: UIViewController {
    enum Edge { case leading, bottom }

    let edge: Edge
    let sampler: BackdropSampler
    let themeStore: ThemeStore
    let panel: LiquidGlassView
    private let scrim = UIControl()
    private var isOpen = false
    private var animator: UIViewPropertyAnimator?
    var onClose: (() -> Void)?

    init(edge: Edge, sampler: BackdropSampler, themeStore: ThemeStore) {
        self.edge = edge
        self.sampler = sampler
        self.themeStore = themeStore
        panel = LiquidGlassView(sampler: sampler)
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    /// 面板在容器中的位置。
    var panelFrame: CGRect { .zero }

    override func viewDidLoad() {
        super.viewDidLoad()
        scrim.frame = view.bounds
        scrim.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        scrim.alpha = 0
        scrim.accessibilityLabel = "关闭"
        scrim.accessibilityIdentifier = "panel.scrim"
        scrim.addAction(UIAction { [weak self] _ in self?.close() }, for: .touchUpInside)
        view.addSubview(scrim)
        panel.cornerRadius = 32
        view.addSubview(panel)
        let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan))
        pan.delegate = self
        panel.addGestureRecognizer(pan)
        apply(theme: themeStore.theme)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let frame = panelFrame
        panel.bounds = CGRect(origin: .zero, size: frame.size)
        panel.center = CGPoint(x: frame.midX, y: frame.midY)
        if !isOpen, animator == nil { panel.transform = closedTransform }
    }

    func apply(theme: ReaderTheme) {
        scrim.backgroundColor = UIColor(white: 0, alpha: theme.isDark ? 0.34 : 0.14)
        panel.style = .init(theme: theme, extraTint: 0.3, bevelWidth: 14, refraction: 26)
    }

    private var closedTransform: CGAffineTransform {
        switch edge {
        case .leading: return CGAffineTransform(translationX: -(panelFrame.maxX + 40), y: 0)
        case .bottom: return CGAffineTransform(translationX: 0, y: view.bounds.height - panelFrame.minY + 40)
        }
    }

    func open() {
        view.layoutIfNeeded()
        isOpen = true
        panel.transform = closedTransform
        animate(to: .identity, scrimAlpha: 1, velocity: .zero, completion: nil)
        UIAccessibility.post(notification: .screenChanged, argument: panel)
    }

    func close() { close(velocity: .zero) }

    private func close(velocity: CGVector) {
        guard isOpen else { return }
        isOpen = false
        onClose?()
        animate(to: closedTransform, scrimAlpha: 0, velocity: velocity) { [weak self] in
            self?.willMove(toParent: nil)
            self?.view.removeFromSuperview()
            self?.removeFromParent()
        }
    }

    private func animate(to transform: CGAffineTransform, scrimAlpha: CGFloat, velocity: CGVector, completion: (() -> Void)?) {
        animator?.stopAnimation(true)
        if animator != nil { panel.sleep() }
        let timing = UISpringTimingParameters(mass: 1, stiffness: 260, damping: 29, initialVelocity: velocity)
        let animator = UIViewPropertyAnimator(duration: 0, timingParameters: timing)
        animator.addAnimations {
            self.panel.transform = transform
            self.scrim.alpha = scrimAlpha
        }
        panel.wake()
        animator.addCompletion { [weak self] _ in
            guard let self, self.animator === animator else { return }
            self.animator = nil
            panel.sleep()
            completion?()
        }
        self.animator = animator
        animator.startAnimation()
    }

    @objc private func handlePan(_ gesture: UIPanGestureRecognizer) {
        let translation = gesture.translation(in: view)
        let velocity = gesture.velocity(in: view)
        // 往关闭方向的位移为正；反方向给阻力。
        let raw = edge == .leading ? -translation.x : translation.y
        let offset = raw > 0 ? raw : raw * 0.15
        let speed = edge == .leading ? -velocity.x : velocity.y
        let length = edge == .leading ? panelFrame.width : panelFrame.height
        switch gesture.state {
        case .began:
            panel.wake()
        case .changed:
            panel.transform = edge == .leading ? CGAffineTransform(translationX: -offset, y: 0) : CGAffineTransform(translationX: 0, y: offset)
            scrim.alpha = 1 - max(0, min(1, offset / length)) * 0.8
            sampler.update(.continuous)
        case .ended, .cancelled:
            panel.sleep()
            if gesture.state == .ended, speed > 500 || (offset > length * 0.35 && speed > -100) {
                let remaining = max(1, length - offset)
                let relative = min(10, max(0, speed / remaining))
                close(velocity: edge == .leading ? CGVector(dx: relative, dy: 0) : CGVector(dx: 0, dy: relative))
            } else {
                animate(to: .identity, scrimAlpha: 1, velocity: .zero, completion: nil)
            }
        default:
            break
        }
    }

    func shouldStartClosing(at point: CGPoint, velocity: CGPoint) -> Bool { true }
}

extension GlassPanelViewController: UIGestureRecognizerDelegate {
    func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool {
        guard let pan = gesture as? UIPanGestureRecognizer else { return true }
        let velocity = pan.velocity(in: view)
        let point = pan.location(in: panel)
        // 手指落在滑块上时不要拖动面板。
        if panel.hitTest(point, with: nil) is GlassSlider { return false }
        let towardsEdge = edge == .leading ? velocity.x < 0 && abs(velocity.x) > abs(velocity.y) : velocity.y > 0 && abs(velocity.y) > abs(velocity.x)
        return towardsEdge && shouldStartClosing(at: point, velocity: velocity)
    }
}
