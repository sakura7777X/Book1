import Combine
import UIKit
import UniformTypeIdentifiers

/// 导入、预览、选用和删除字体。
final class FontManagementViewController: UITableViewController, UIDocumentPickerDelegate {
    private enum Section: Int, CaseIterable {
        case system, imported
    }

    private let container: AppContainer
    private var registry: FontRegistry { container.fontRegistry }
    private var subscriptions = Set<AnyCancellable>()
    private var downloading: [String: Double] = [:]

    init(container: AppContainer) {
        self.container = container
        super.init(style: .insetGrouped)
        title = "字体"
        navigationItem.largeTitleDisplayMode = .never
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        tableView.accessibilityIdentifier = "fonts"
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "font")
        let add = UIBarButtonItem(systemItem: .add, primaryAction: UIAction { [weak self] _ in self?.pickFont() })
        add.accessibilityLabel = "导入字体"
        navigationItem.rightBarButtonItem = add
        view.tintColor = container.themeStore.theme.accent
        registry.objectWillChange
            .merge(with: container.themeStore.objectWillChange)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.tableView.reloadData() }
            .store(in: &subscriptions)
    }

    private func fonts(in section: Int) -> [ReaderFont] {
        switch Section(rawValue: section) {
        case .system: return ReaderFont.systemFonts + registry.bundledFonts
        case .imported: return registry.importedFonts
        case nil: return []
        }
    }

    override func numberOfSections(in tableView: UITableView) -> Int { Section.allCases.count }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        Section(rawValue: section) == .system ? "自带" : "我导入的"
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        guard Section(rawValue: section) == .imported else { return nil }
        return "点右上角的加号，可以从“文件”里导入 .ttf 或 .otf 字体，例如霞鹜文楷、思源宋体。向左滑动可以删除。"
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        max(fonts(in: section).count, Section(rawValue: section) == .imported ? 1 : 0)
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "font", for: indexPath)
        let fonts = fonts(in: indexPath.section)
        var content = UIListContentConfiguration.subtitleCell()
        guard fonts.indices.contains(indexPath.row) else {
            content.text = "还没有导入字体"
            content.textProperties.color = .secondaryLabel
            cell.contentConfiguration = content
            cell.accessoryType = .none
            return cell
        }
        let font = fonts[indexPath.row]
        content.text = font.displayName
        content.textProperties.font = .systemFont(ofSize: 16)
        content.secondaryText = "山高月小，水落石出。Reading 123"
        content.secondaryTextProperties.font = FontRegistry.uiFont(for: font, size: 19)
        content.secondaryTextProperties.color = .secondaryLabel
        content.textToSecondaryTextVerticalPadding = 5
        content.directionalLayoutMargins = .init(top: 12, leading: 0, bottom: 12, trailing: 0)
        if let progress = downloading[font.id] {
            content.secondaryText = "正在从苹果下载 \(Int(progress * 100))%"
            content.secondaryTextProperties.font = .systemFont(ofSize: 14)
        } else if !FontRegistry.isInstalled(font) {
            content.secondaryText = "点一下，从苹果下载这款系统字体"
            content.secondaryTextProperties.font = .systemFont(ofSize: 14)
        }
        cell.contentConfiguration = content
        cell.accessoryType = container.themeStore.typography.fontID == font.id ? .checkmark : .none
        cell.accessibilityIdentifier = "font.\(font.id)"
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        let fonts = fonts(in: indexPath.section)
        guard fonts.indices.contains(indexPath.row) else { return pickFont() }
        select(fonts[indexPath.row])
    }

    private func select(_ font: ReaderFont) {
        guard !FontRegistry.isInstalled(font) else {
            container.themeStore.typography.fontID = font.id
            return
        }
        guard downloading[font.id] == nil else { return }
        downloading[font.id] = 0
        tableView.reloadData()
        Task {
            do {
                try await registry.installSystemFont(font) { [weak self] progress in
                    self?.downloading[font.id] = progress
                    self?.tableView.reloadData()
                }
                container.themeStore.typography.fontID = font.id
            } catch {
                show(message: error.localizedDescription)
            }
            downloading[font.id] = nil
            tableView.reloadData()
        }
    }

    override func tableView(
        _ tableView: UITableView,
        trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath
    ) -> UISwipeActionsConfiguration? {
        let fonts = fonts(in: indexPath.section)
        guard fonts.indices.contains(indexPath.row), fonts[indexPath.row].isImported else { return nil }
        let font = fonts[indexPath.row]
        return UISwipeActionsConfiguration(actions: [
            UIContextualAction(style: .destructive, title: "删除") { [weak self] _, _, completion in
                guard let self else { return completion(false) }
                if container.themeStore.typography.fontID == font.id {
                    container.themeStore.typography.fontID = ReaderFont.pingFang.id
                }
                registry.remove(font)
                completion(true)
            },
        ])
    }

    // MARK: 导入

    private func pickFont() {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: FontRegistry.supportedTypes, asCopy: true)
        picker.allowsMultipleSelection = true
        picker.delegate = self
        present(picker, animated: true)
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        var messages: [String] = []
        for url in urls {
            do { try registry.importFont(from: url) } catch { messages.append(error.localizedDescription) }
        }
        if !messages.isEmpty { show(message: messages.joined(separator: "\n")) }
    }

    private func show(message: String) {
        let alert = UIAlertController(title: nil, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "知道了", style: .default))
        present(alert, animated: true)
    }
}
