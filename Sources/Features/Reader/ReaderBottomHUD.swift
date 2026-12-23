import UIKit

/// 底部：进度滑块 + 目录 / 日夜 / 外观。
final class ReaderBottomHUD: UIView {
    let slider = GlassSlider()
    let tocButton = GlassButton(symbol: "list.bullet", title: "目录", accessibilityLabel: "目录", identifier: "hud.toc")
    let nightButton = GlassButton(symbol: "moon", title: "夜间", accessibilityLabel: "切换日间与夜间", identifier: "hud.night")
    let appearanceButton = GlassButton(symbol: "textformat.size", title: "外观", accessibilityLabel: "外观设置", identifier: "hud.appearance")
    let glass: LiquidGlassView
    private let titleLabel = UILabel()
    private let percentLabel = UILabel()

    init(sampler: BackdropSampler) {
        glass = LiquidGlassView(sampler: sampler)
        super.init(frame: .zero)
        glass.cornerRadius = 30
        glass.translatesAutoresizingMaskIntoConstraints = false
        addSubview(glass)

        titleLabel.font = .systemFont(ofSize: 13, weight: .medium)
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        percentLabel.font = .monospacedDigitSystemFont(ofSize: 13, weight: .medium)
        percentLabel.accessibilityIdentifier = "hud.percent"
        slider.glass = glass
        slider.accessibilityLabel = "阅读进度"
        slider.accessibilityIdentifier = "hud.slider"
        slider.formatAccessibilityValue = { PageCaption.percentText(Double($0)) }

        let caption = UIStackView(arrangedSubviews: [titleLabel, percentLabel])
        caption.spacing = 12
        let buttons = UIStackView(arrangedSubviews: [tocButton, nightButton, appearanceButton])
        buttons.distribution = .fillEqually
        for button in [tocButton, nightButton, appearanceButton] { button.glass = glass }
        let stack = UIStackView(arrangedSubviews: [caption, slider, buttons])
        stack.axis = .vertical
        stack.spacing = 4
        stack.setCustomSpacing(6, after: slider)
        stack.translatesAutoresizingMaskIntoConstraints = false
        glass.contentView.addSubview(stack)
        NSLayoutConstraint.activate([
            glass.topAnchor.constraint(equalTo: topAnchor),
            glass.bottomAnchor.constraint(equalTo: bottomAnchor),
            glass.leadingAnchor.constraint(equalTo: leadingAnchor),
            glass.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 16),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 22),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -22),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -10),
            buttons.heightAnchor.constraint(equalToConstant: 48),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func apply(theme: ReaderTheme) {
        glass.style.theme = theme
        titleLabel.textColor = theme.glassLabel
        percentLabel.textColor = theme.glassSecondaryLabel
        slider.apply(theme: theme)
        for button in [tocButton, nightButton, appearanceButton] { button.tintColor = theme.glassLabel }
        nightButton.symbol = theme.isDark ? "sun.max" : "moon"
        nightButton.title = theme.isDark ? "日间" : "夜间"
    }

    func update(title: String?, progression: Double, movesSlider: Bool = true) {
        titleLabel.text = title
        percentLabel.text = PageCaption.percentText(progression)
        if movesSlider { slider.setValue(CGFloat(progression)) }
    }
}
