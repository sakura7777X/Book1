import UIKit

/// 玻璃上的图标按钮。
final class GlassButton: UIControl {
    private let imageView = UIImageView()
    private let label = UILabel()
    /// 按下时一起形变的玻璃。
    weak var glass: LiquidGlassView?

    init(symbol: String, title: String? = nil, accessibilityLabel text: String, identifier: String) {
        super.init(frame: .zero)
        imageView.contentMode = .center
        imageView.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: title == nil ? 18 : 17, weight: .medium)
        imageView.image = UIImage(systemName: symbol)
        label.text = title
        label.font = .systemFont(ofSize: 11, weight: .medium)
        label.isHidden = title == nil
        let stack = UIStackView(arrangedSubviews: [imageView, label])
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 4
        stack.isUserInteractionEnabled = false
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
            widthAnchor.constraint(greaterThanOrEqualToConstant: 44),
            heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
        ])
        isAccessibilityElement = true
        accessibilityLabel = text
        accessibilityIdentifier = identifier
        accessibilityTraits = .button
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    var symbol: String = "" { didSet { if symbol != oldValue { imageView.image = UIImage(systemName: symbol) } } }
    var title: String? { didSet { label.text = title } }

    override func tintColorDidChange() {
        super.tintColorDidChange()
        imageView.tintColor = tintColor
        label.textColor = tintColor
    }

    override var isHighlighted: Bool {
        didSet {
            guard isHighlighted != oldValue else { return }
            glass?.setPressed(isHighlighted)
            UIView.animate(withDuration: 0.15, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
                self.alpha = self.isHighlighted ? 0.55 : 1
            }
        }
    }

    func onTap(_ action: @escaping () -> Void) {
        addAction(UIAction { _ in action() }, for: .touchUpInside)
    }
}

/// 悬浮胶囊容器：一块液态玻璃，横向排列若干按钮。
final class GlassCapsuleBar: UIView {
    let glass: LiquidGlassView
    let stack = UIStackView()

    init(sampler: BackdropSampler, items: [UIView], inset: CGFloat = 4, height: CGFloat = 48) {
        glass = LiquidGlassView(sampler: sampler)
        super.init(frame: .zero)
        glass.cornerRadius = height / 2
        glass.translatesAutoresizingMaskIntoConstraints = false
        addSubview(glass)
        stack.axis = .horizontal
        stack.distribution = .fill
        stack.alignment = .fill
        stack.translatesAutoresizingMaskIntoConstraints = false
        glass.contentView.addSubview(stack)
        for item in items {
            (item as? GlassButton)?.glass = glass
            stack.addArrangedSubview(item)
        }
        NSLayoutConstraint.activate([
            glass.topAnchor.constraint(equalTo: topAnchor),
            glass.bottomAnchor.constraint(equalTo: bottomAnchor),
            glass.leadingAnchor.constraint(equalTo: leadingAnchor),
            glass.trailingAnchor.constraint(equalTo: trailingAnchor),
            heightAnchor.constraint(equalToConstant: height),
            // 相对外层定位，内容不受玻璃内部手动布局的影响。
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: inset),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -inset),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }
}
