import UIKit

/// 顶部：左边返回胶囊，中间时间与电量，右边书签胶囊。
final class ReaderTopHUD: UIView {
    let backButton = GlassButton(symbol: "chevron.left", accessibilityLabel: "返回书架", identifier: "hud.back")
    let bookmarkButton = GlassButton(symbol: "bookmark", accessibilityLabel: "添加书签", identifier: "hud.bookmark")
    private let backBar: GlassCapsuleBar
    private let bookmarkBar: GlassCapsuleBar
    private let statusBar: GlassCapsuleBar
    private let statusLabel = UILabel()
    private let batteryIcon = UIImageView()
    private var theme: ReaderTheme = .softPaper

    var glassViews: [LiquidGlassView] { [backBar.glass, bookmarkBar.glass, statusBar.glass] }

    init(sampler: BackdropSampler) {
        backBar = GlassCapsuleBar(sampler: sampler, items: [backButton], inset: 2)
        bookmarkBar = GlassCapsuleBar(sampler: sampler, items: [bookmarkButton], inset: 2)
        batteryIcon.contentMode = .center
        batteryIcon.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 13, weight: .regular)
        statusLabel.font = .monospacedDigitSystemFont(ofSize: 13, weight: .medium)
        let status = UIStackView(arrangedSubviews: [statusLabel, batteryIcon])
        status.spacing = 7
        status.alignment = .center
        statusBar = GlassCapsuleBar(sampler: sampler, items: [status], inset: 14, height: 34)
        super.init(frame: .zero)
        for bar in [backBar, statusBar, bookmarkBar] {
            bar.translatesAutoresizingMaskIntoConstraints = false
            addSubview(bar)
        }
        NSLayoutConstraint.activate([
            backBar.leadingAnchor.constraint(equalTo: leadingAnchor),
            backBar.topAnchor.constraint(equalTo: topAnchor),
            backBar.bottomAnchor.constraint(equalTo: bottomAnchor),
            bookmarkBar.trailingAnchor.constraint(equalTo: trailingAnchor),
            bookmarkBar.topAnchor.constraint(equalTo: topAnchor),
            statusBar.centerXAnchor.constraint(equalTo: centerXAnchor),
            statusBar.centerYAnchor.constraint(equalTo: backBar.centerYAnchor),
        ])
        UIDevice.current.isBatteryMonitoringEnabled = true
        updateStatus()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func apply(theme: ReaderTheme) {
        self.theme = theme
        for glass in glassViews { glass.style.theme = theme }
        backButton.tintColor = theme.glassLabel
        statusLabel.textColor = theme.glassLabel
        updateBookmark()
        updateStatus()
    }

    var isBookmarked = false { didSet { updateBookmark() } }

    private func updateBookmark() {
        bookmarkButton.symbol = isBookmarked ? "bookmark.fill" : "bookmark"
        bookmarkButton.tintColor = isBookmarked ? theme.accent : theme.glassLabel
        bookmarkButton.accessibilityLabel = isBookmarked ? "取消书签" : "添加书签"
    }

    func updateStatus() {
        statusLabel.text = Date().formatted(date: .omitted, time: .shortened)
        let device = UIDevice.current
        let level = device.batteryLevel
        batteryIcon.isHidden = level < 0
        let charging = device.batteryState == .charging || device.batteryState == .full
        let isLow = !charging && level >= 0 && level <= 0.2
        let name: String
        switch level {
        case _ where charging: name = "battery.100.bolt"
        case ..<0.13: name = "battery.0"
        case ..<0.38: name = "battery.25"
        case ..<0.63: name = "battery.50"
        case ..<0.88: name = "battery.75"
        default: name = "battery.100"
        }
        batteryIcon.image = UIImage(systemName: name)
        batteryIcon.tintColor = isLow ? .systemRed : theme.glassLabel
        statusBar.isAccessibilityElement = true
        statusBar.accessibilityLabel = level < 0 ? statusLabel.text : "\(statusLabel.text ?? "")，电量 \(Int(level * 100))%"
    }
}
