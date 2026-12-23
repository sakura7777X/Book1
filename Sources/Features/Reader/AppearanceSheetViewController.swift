import Combine
import UIKit

/// 外观玻璃面板：主题、字体、字号、行距、页边距、翻页方式、音量键。
final class AppearanceSheetViewController: GlassPanelViewController {
    private let fontRegistry: FontRegistry
    private let stack = UIStackView()
    private var swatches: [ThemeSwatch] = []
    private var rowLabels: [UILabel] = []
    private var valueLabels: [ObjectIdentifier: UILabel] = [:]
    private let sizeSlider = GlassSlider()
    private let lineSlider = GlassSlider()
    private let marginSlider = GlassSlider()
    private let fontButton = UIButton(configuration: .gray())
    private let turnControl = UISegmentedControl(items: PageTurnStyle.allCases.map(\.displayName))
    private let volumeSwitch = UISwitch()
    private var throttle: Task<Void, Never>?
    private var pending: TypographyConfig?
    private var subscriptions = Set<AnyCancellable>()
    private let showsPageTurnStyle: Bool

    var onManageFonts: (() -> Void)?

    init(sampler: BackdropSampler, themeStore: ThemeStore, fontRegistry: FontRegistry, showsPageTurnStyle: Bool) {
        self.fontRegistry = fontRegistry
        self.showsPageTurnStyle = showsPageTurnStyle
        super.init(edge: .bottom, sampler: sampler, themeStore: themeStore)
    }

    override var panelFrame: CGRect {
        let safe = view.safeAreaInsets
        let width = min(480, view.bounds.width - safe.left - safe.right - 20)
        let fitting = stack.systemLayoutSizeFitting(
            CGSize(width: width - 44, height: 0), withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel
        ).height + 46
        let height = min(fitting, view.bounds.height - safe.top - 24)
        let bottom = max(safe.bottom - 14, 10)
        return CGRect(x: safe.left + (view.bounds.width - safe.left - safe.right - width) / 2, y: view.bounds.height - height - bottom, width: width, height: height)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.accessibilityIdentifier = "appearance.sheet"
        build()
        syncControls()
        apply(theme: themeStore.theme)
        fontRegistry.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] _ in self?.updateFontMenu() }.store(in: &subscriptions)
        themeStore.$typography.receive(on: DispatchQueue.main).sink { [weak self] _ in self?.updateFontMenu() }.store(in: &subscriptions)
    }

    override func apply(theme: ReaderTheme) {
        super.apply(theme: theme)
        overrideUserInterfaceStyle = theme.interfaceStyle
        for swatch in swatches { swatch.update(isSelected: swatch.theme == theme, panelTheme: theme) }
        for label in rowLabels { label.textColor = theme.glassLabel }
        for label in valueLabels.values { label.textColor = theme.glassSecondaryLabel }
        for slider in [sizeSlider, lineSlider, marginSlider] { slider.apply(theme: theme) }
        fontButton.configuration?.baseForegroundColor = theme.glassLabel
        fontButton.configuration?.baseBackgroundColor = theme.glassLabel.withAlphaComponent(0.08)
        turnControl.selectedSegmentTintColor = theme.isDark ? UIColor(white: 1, alpha: 0.18) : UIColor(white: 1, alpha: 0.85)
        turnControl.setTitleTextAttributes([.foregroundColor: theme.glassLabel], for: .normal)
        volumeSwitch.onTintColor = theme.accent
    }

    // MARK: 搭建

    private func build() {
        stack.axis = .vertical
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        let scroll = UIScrollView()
        scroll.showsVerticalScrollIndicator = false
        scroll.alwaysBounceVertical = false
        scroll.delaysContentTouches = false
        scroll.translatesAutoresizingMaskIntoConstraints = false
        panel.contentView.clipsToBounds = true
        panel.contentView.addSubview(scroll)
        scroll.addSubview(stack)
        let content = panel.contentView
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: content.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 26),
            stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -20),
            stack.leadingAnchor.constraint(equalTo: scroll.frameLayoutGuide.leadingAnchor, constant: 22),
            stack.trailingAnchor.constraint(equalTo: scroll.frameLayoutGuide.trailingAnchor, constant: -22),
        ])

        swatches = ReaderTheme.allCases.map { theme in
            let swatch = ThemeSwatch(theme: theme)
            swatch.addAction(UIAction { [weak self] _ in self?.themeStore.theme = theme }, for: .touchUpInside)
            return swatch
        }
        let themes = UIStackView(arrangedSubviews: swatches)
        themes.distribution = .fillEqually
        themes.spacing = 10
        stack.addArrangedSubview(themes)
        stack.setCustomSpacing(18, after: themes)

        configure(sizeSlider, id: "appearance.size", range: TypographyConfig.fontSizeRange, step: 0.5) { "\(Self.number($0)) 号" } set: { $0.fontSize = $1 }
        configure(lineSlider, id: "appearance.line", range: TypographyConfig.lineHeightRange, step: 0.05) { String(format: "%.2f 倍", $0) } set: { $0.lineHeightMultiple = $1 }
        configure(marginSlider, id: "appearance.margin", range: TypographyConfig.marginRange, step: 2) { Self.number($0) } set: { $0.horizontalMargin = $1 }
        stack.addArrangedSubview(sliderRow("字号", sizeSlider))
        stack.addArrangedSubview(sliderRow("行距", lineSlider))
        stack.addArrangedSubview(sliderRow("边距", marginSlider))

        fontButton.configuration?.cornerStyle = .capsule
        fontButton.configuration?.image = UIImage(systemName: "chevron.up.chevron.down", withConfiguration: UIImage.SymbolConfiguration(pointSize: 10, weight: .semibold))
        fontButton.configuration?.imagePlacement = .trailing
        fontButton.configuration?.imagePadding = 6
        fontButton.showsMenuAsPrimaryAction = true
        fontButton.accessibilityIdentifier = "appearance.font"
        stack.addArrangedSubview(row("字体", fontButton))
        if showsPageTurnStyle {
            turnControl.addAction(UIAction { [weak self] _ in
                guard let self else { return }
                themeStore.typography.pageTurnStyle = PageTurnStyle.allCases[turnControl.selectedSegmentIndex]
            }, for: .valueChanged)
            turnControl.widthAnchor.constraint(equalToConstant: 150).isActive = true
            stack.addArrangedSubview(row("翻页", turnControl))
        }
        volumeSwitch.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            themeStore.volumeKeysEnabled = volumeSwitch.isOn
        }, for: .valueChanged)
        volumeSwitch.accessibilityIdentifier = "appearance.volume"
        stack.addArrangedSubview(row("音量键翻页", volumeSwitch))
        updateFontMenu()
    }

    private static func number(_ value: CGFloat) -> String {
        value.rounded() == value ? "\(Int(value))" : String(format: "%.1f", value)
    }

    private func configure(
        _ slider: GlassSlider, id: String, range: ClosedRange<CGFloat>, step: CGFloat,
        format: @escaping (CGFloat) -> String, set: @escaping (inout TypographyConfig, CGFloat) -> Void
    ) {
        slider.range = range
        slider.step = step
        slider.glass = panel
        slider.accessibilityIdentifier = id
        slider.formatAccessibilityValue = format
        let label = UILabel()
        label.font = .monospacedDigitSystemFont(ofSize: 13, weight: .regular)
        label.textAlignment = .right
        label.widthAnchor.constraint(equalToConstant: 58).isActive = true
        valueLabels[ObjectIdentifier(slider)] = label
        slider.onChange = { [weak self] value in
            label.text = format(value)
            self?.change { set(&$0, value) }
        }
        slider.onCommit = { [weak self] _ in self?.flush() }
    }

    private func sliderRow(_ title: String, _ slider: GlassSlider) -> UIView {
        slider.accessibilityLabel = title
        let label = makeLabel(title)
        label.widthAnchor.constraint(equalToConstant: 38).isActive = true
        let row = UIStackView(arrangedSubviews: [label, slider, valueLabels[ObjectIdentifier(slider)]!])
        row.spacing = 12
        row.alignment = .center
        return row
    }

    private func row(_ title: String, _ control: UIView) -> UIView {
        let row = UIStackView(arrangedSubviews: [makeLabel(title), UIView(), control])
        row.alignment = .center
        row.heightAnchor.constraint(greaterThanOrEqualToConstant: 36).isActive = true
        return row
    }

    private func makeLabel(_ text: String) -> UILabel {
        let label = UILabel()
        label.text = text
        label.font = .systemFont(ofSize: 15, weight: .medium)
        rowLabels.append(label)
        return label
    }

    private func syncControls() {
        let typography = themeStore.typography
        for (slider, value) in [(sizeSlider, typography.fontSize), (lineSlider, typography.lineHeightMultiple), (marginSlider, typography.horizontalMargin)] {
            slider.setValue(value)
            valueLabels[ObjectIdentifier(slider)]?.text = slider.formatAccessibilityValue?(value)
        }
        turnControl.selectedSegmentIndex = PageTurnStyle.allCases.firstIndex(of: typography.pageTurnStyle) ?? 0
        volumeSwitch.isOn = themeStore.volumeKeysEnabled
    }

    private func updateFontMenu() {
        let current = themeStore.typography.fontID
        fontButton.configuration?.title = fontRegistry.font(id: current).displayName
        let fonts = fontRegistry.allFonts.map { font in
            UIAction(title: font.displayName, subtitle: FontRegistry.isInstalled(font) ? nil : "需要先下载", state: font.id == current ? .on : .off) { [weak self] _ in
                guard let self else { return }
                // 没装的系统字体到字体管理页里下载，那里能看到进度。
                if FontRegistry.isInstalled(font) { themeStore.typography.fontID = font.id } else { onManageFonts?() }
            }
        }
        fontButton.menu = UIMenu(children: [
            UIMenu(options: [.displayInline, .singleSelection], children: fonts),
            UIAction(title: "导入与管理字体…", image: UIImage(systemName: "plus")) { [weak self] _ in self?.onManageFonts?() },
        ])
    }

    // MARK: 拖动时实时预览（节流）

    private func change(_ mutate: (inout TypographyConfig) -> Void) {
        var config = pending ?? themeStore.typography
        mutate(&config)
        pending = config
        guard throttle == nil else { return }
        throttle = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 140_000_000)
            self?.throttle = nil
            self?.flush()
        }
    }

    private func flush() {
        guard let config = pending else { return }
        pending = nil
        if themeStore.typography != config { themeStore.typography = config }
    }
}

/// 主题色块。
private final class ThemeSwatch: UIControl {
    let theme: ReaderTheme
    private let plate = UIView()
    private let sample = UILabel()
    private let nameLabel = UILabel()

    init(theme: ReaderTheme) {
        self.theme = theme
        super.init(frame: .zero)
        plate.backgroundColor = theme.background
        plate.layer.cornerRadius = 18
        plate.layer.cornerCurve = .continuous
        plate.isUserInteractionEnabled = false
        sample.text = "文"
        sample.font = UIFont(name: "PingFangSC-Medium", size: 20) ?? .systemFont(ofSize: 20, weight: .medium)
        sample.textColor = theme.text
        nameLabel.text = theme.displayName
        nameLabel.font = .systemFont(ofSize: 12, weight: .medium)
        for view in [plate, sample, nameLabel] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            plate.topAnchor.constraint(equalTo: topAnchor),
            plate.leadingAnchor.constraint(equalTo: leadingAnchor),
            plate.trailingAnchor.constraint(equalTo: trailingAnchor),
            plate.heightAnchor.constraint(equalToConstant: 54),
            sample.centerXAnchor.constraint(equalTo: plate.centerXAnchor),
            sample.centerYAnchor.constraint(equalTo: plate.centerYAnchor),
            nameLabel.topAnchor.constraint(equalTo: plate.bottomAnchor, constant: 6),
            nameLabel.centerXAnchor.constraint(equalTo: centerXAnchor),
            nameLabel.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        isAccessibilityElement = true
        accessibilityLabel = theme.displayName
        accessibilityIdentifier = "theme.\(theme.rawValue)"
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func update(isSelected: Bool, panelTheme: ReaderTheme) {
        plate.layer.borderWidth = isSelected ? 2 : 0.5
        plate.layer.borderColor = (isSelected ? panelTheme.accent : panelTheme.glassLabel.withAlphaComponent(0.18)).cgColor
        nameLabel.textColor = isSelected ? panelTheme.accent : panelTheme.glassSecondaryLabel
        accessibilityTraits = isSelected ? [.button, .selected] : .button
    }

    override var isHighlighted: Bool {
        didSet {
            let animator = UIViewPropertyAnimator(duration: 0, timingParameters: LiquidGlassView.spring)
            animator.addAnimations { self.transform = self.isHighlighted ? CGAffineTransform(scaleX: 0.95, y: 0.95) : .identity }
            animator.startAnimation()
        }
    }
}
