import UIKit

/// 空书架引导。
final class ShelfEmptyView: UIStackView {
    let button = UIButton(configuration: .filled())
    private let icon = UIImageView()
    private let titleLabel = UILabel()
    private let messageLabel = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        axis = .vertical
        alignment = .center
        spacing = 10
        icon.image = UIImage(systemName: "books.vertical", withConfiguration: UIImage.SymbolConfiguration(pointSize: 46, weight: .thin))
        titleLabel.font = .systemFont(ofSize: 20, weight: .semibold)
        messageLabel.font = .systemFont(ofSize: 15)
        messageLabel.numberOfLines = 0
        messageLabel.textAlignment = .center
        button.configuration?.title = "导入书籍"
        button.configuration?.cornerStyle = .capsule
        button.configuration?.contentInsets = .init(top: 12, leading: 26, bottom: 12, trailing: 26)
        button.accessibilityIdentifier = "empty.import"
        for view in [icon, titleLabel, messageLabel, button] { addArrangedSubview(view) }
        setCustomSpacing(18, after: icon)
        setCustomSpacing(24, after: messageLabel)
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError() }

    func show(isSearching: Bool) {
        titleLabel.text = isSearching ? "没有找到" : "书架还是空的"
        messageLabel.text = isSearching ? "换个书名或作者试试" : "从“文件”里选 TXT 或 EPUB，\n书会保存在这台设备上"
        button.isHidden = isSearching
        icon.isHidden = isSearching
    }

    func apply(theme: ReaderTheme) {
        icon.tintColor = theme.secondary
        titleLabel.textColor = theme.text
        messageLabel.textColor = theme.secondary
        button.configuration?.baseBackgroundColor = theme.accent
        button.configuration?.baseForegroundColor = theme.isDark ? theme.background : .white
    }
}

/// 底部的小提示条。
final class ToastView: UIView {
    private let label = UILabel()
    private let spinner = UIActivityIndicatorView(style: .medium)
    private var hideTask: Task<Void, Never>?

    override init(frame: CGRect) {
        super.init(frame: frame)
        label.font = .systemFont(ofSize: 15, weight: .medium)
        label.numberOfLines = 2
        label.textAlignment = .center
        let stack = UIStackView(arrangedSubviews: [spinner, label])
        stack.spacing = 10
        stack.alignment = .center
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 12),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -12),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -20),
        ])
        layer.cornerRadius = 22
        layer.cornerCurve = .continuous
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.18
        layer.shadowRadius = 14
        layer.shadowOffset = CGSize(width: 0, height: 5)
        layer.zPosition = 10
        alpha = 0
        isUserInteractionEnabled = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func apply(theme: ReaderTheme) {
        backgroundColor = theme.isDark ? UIColor(hex: "#34353A") : .white
        label.textColor = theme.glassLabel
        spinner.color = theme.secondary
    }

    func show(_ text: String, busy: Bool) {
        hideTask?.cancel()
        label.text = text
        spinner.isHidden = !busy
        if busy { spinner.startAnimating() } else { spinner.stopAnimating() }
        UIView.animate(withDuration: 0.22) { self.alpha = 1 }
        UIAccessibility.post(notification: .announcement, argument: text)
        guard !busy else { return }
        hideTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_900_000_000)
            if !Task.isCancelled { self?.hide() }
        }
    }

    func hide() {
        UIView.animate(withDuration: 0.25) { self.alpha = 0 }
    }
}
