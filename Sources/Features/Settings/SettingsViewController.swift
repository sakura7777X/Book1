import SwiftUI
import UIKit

/// 设置页：SwiftUI 表单放进 UIKit 导航里。
final class SettingsViewController: UIHostingController<SettingsForm> {
    init(container: AppContainer) {
        super.init(rootView: SettingsForm(
            store: container.themeStore,
            fonts: container.fontRegistry,
            totalSeconds: (try? container.repository.totalReadingSeconds()) ?? 0
        ))
        rootView.openFonts = { [weak self] in
            self?.navigationController?.pushViewController(FontManagementViewController(container: container), animated: true)
        }
        title = "设置"
        navigationItem.largeTitleDisplayMode = .never
    }

    @available(*, unavailable)
    @MainActor dynamic required init?(coder: NSCoder) { fatalError() }
}

struct SettingsForm: View {
    @ObservedObject var store: ThemeStore
    @ObservedObject var fonts: FontRegistry
    var totalSeconds: Int
    var openFonts: () -> Void = {}

    var body: some View {
        Form {
            Section("阅读主题") {
                Picker("主题", selection: $store.theme) {
                    ForEach(ReaderTheme.allCases) { theme in
                        HStack(spacing: 12) {
                            Circle()
                                .fill(Color(theme.background))
                                .overlay(Circle().strokeBorder(Color(theme.accent), lineWidth: 1.5))
                                .frame(width: 24, height: 24)
                            Text(theme.displayName)
                        }
                        .tag(theme)
                    }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            }
            Section("翻页") {
                Picker("翻页方式", selection: $store.typography.pageTurnStyle) {
                    ForEach(PageTurnStyle.allCases) { Text($0.displayName).tag($0) }
                }
                Toggle("用音量键翻页", isOn: $store.volumeKeysEnabled)
            }
            Section("字体") {
                Button(action: openFonts) {
                    HStack {
                        Text("管理字体").foregroundColor(.primary)
                        Spacer()
                        Text(fonts.font(id: store.typography.fontID).displayName).foregroundColor(.secondary)
                        Image(systemName: "chevron.right")
                            .font(.footnote.weight(.semibold))
                            .foregroundColor(Color(.tertiaryLabel))
                    }
                }
                .accessibilityIdentifier("settings.fonts")
            }
            Section {
                LabeledContent("累计阅读", value: ReadingStatistics.durationText(totalSeconds))
            } header: {
                Text("统计")
            } footer: {
                Text("所有书籍、进度和统计都只保存在这台设备上。")
            }
        }
        .tint(Color(store.theme.accent))
    }
}
