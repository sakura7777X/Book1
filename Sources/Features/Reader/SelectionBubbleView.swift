import UIKit

/// 划词气泡：一小条液态玻璃，跟着选区出现。
final class SelectionBubbleView: UIView {
    enum Action {
        case highlight, note, copy, lookUp, delete

        var title: String {
            switch self {
            case .highlight: return "高亮"
            case .note: return "批注"
            case .copy: return "复制"
            case .lookUp: return "查词"
            case .delete: return "删除"
            }
        }

        var symbol: String {
            switch self {
            case .highlight: return "highlighter"
            case .note: return "square.and.pencil"
            case .copy: return "doc.on.doc"
            case .lookUp: return "character.book.closed"
            case .delete: return "trash"
            }
        }
    }

    private let sampler: BackdropSampler
    private var bar: GlassCapsuleBar?
    private(set) var isShowing = false

    init(sampler: BackdropSampler) {
        self.sampler = sampler
        super.init(frame: .zero)
        isHidden = true
        accessibilityIdentifier = "bubble"
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func show(_ actions: [Action], over rect: CGRect, in container: UIView, theme: ReaderTheme, handler: @escaping (Action) -> Void) {
        bar?.removeFromSuperview()
        let buttons = actions.map { action -> GlassButton in
            let button = GlassButton(symbol: action.symbol, title: action.title, accessibilityLabel: action.title, identifier: "bubble.\(action.title)")
            button.tintColor = action == .delete ? .systemRed : theme.glassLabel
            button.widthAnchor.constraint(equalToConstant: 58).isActive = true
            button.onTap { handler(action) }
            return button
        }
        let bar = GlassCapsuleBar(sampler: sampler, items: buttons, inset: 8, height: 58)
        bar.glass.cornerRadius = 24
        bar.glass.style = .init(theme: theme, extraTint: 0.18)
        addSubview(bar)
        self.bar = bar

        let size = CGSize(width: CGFloat(actions.count) * 58 + 16, height: 58)
        frame = CGRect(origin: Self.origin(for: size, over: rect, in: container.bounds.inset(by: container.safeAreaInsets)), size: size)
        bar.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            bar.leadingAnchor.constraint(equalTo: leadingAnchor), bar.trailingAnchor.constraint(equalTo: trailingAnchor),
            bar.topAnchor.constraint(equalTo: topAnchor),
        ])
        layoutIfNeeded()

        isShowing = true
        isHidden = false
        alpha = 0
        transform = CGAffineTransform(scaleX: 0.86, y: 0.86)
        let animator = UIViewPropertyAnimator(duration: 0, timingParameters: LiquidGlassView.spring)
        animator.addAnimations {
            self.alpha = 1
            self.transform = .identity
        }
        bar.glass.stayAwake(during: animator)
        animator.startAnimation()
    }

    func hide() {
        guard isShowing else { return }
        isShowing = false
        UIView.animate(withDuration: 0.16, delay: 0, options: .beginFromCurrentState, animations: { self.alpha = 0 }, completion: { _ in
            guard !self.isShowing else { return }
            self.isHidden = true
            self.bar?.removeFromSuperview()
            self.bar = nil
        })
    }

    /// 优先放在选区上方；放不下就放下方；都放不下则居中压在选区上。
    static func origin(for size: CGSize, over rect: CGRect, in area: CGRect) -> CGPoint {
        let x = min(max(rect.midX - size.width / 2, area.minX + 12), max(area.minX + 12, area.maxX - size.width - 12))
        let above = rect.minY - size.height - 16
        if above >= area.minY + 4 { return CGPoint(x: x, y: above) }
        let below = rect.maxY + 18
        if below + size.height <= area.maxY - 4 { return CGPoint(x: x, y: below) }
        return CGPoint(x: x, y: rect.midY - size.height / 2)
    }
}
