import UIKit

/// 玻璃侧滑抽屉：目录 / 书签 / 批注。
final class TOCDrawerViewController: GlassPanelViewController {
    enum Tab: Int, CaseIterable {
        case contents, bookmarks, notes

        var title: String {
            switch self {
            case .contents: return "目录"
            case .bookmarks: return "书签"
            case .notes: return "批注"
            }
        }
    }

    private struct Row {
        var title: String
        var detail: String?
        var level = 0
        var locatorJSON: String
        var trailing: String?
        var deleteID: String?
        var color: UIColor?
    }

    private let bookTitle: String
    private let items: [TOCItem]
    private var bookmarks: [Bookmark]
    private var highlights: [Highlight]
    private let currentIndex: Int?
    private var rows: [Row] = []
    private var selectedTab: Tab = .contents

    var onSelect: ((String) -> Void)?
    var onDeleteBookmark: ((String) -> Void)?
    var onDeleteHighlight: ((String) -> Void)?

    private let titleLabel = UILabel()
    private let segments = UISegmentedControl(items: Tab.allCases.map(\.title))
    private let tableView = UITableView(frame: .zero, style: .plain)
    private let emptyLabel = UILabel()

    init(
        bookTitle: String, items: [TOCItem], currentTitle: String?, progression: Double,
        bookmarks: [Bookmark], highlights: [Highlight], sampler: BackdropSampler, themeStore: ThemeStore
    ) {
        self.bookTitle = bookTitle
        self.items = items
        self.bookmarks = bookmarks
        self.highlights = highlights.sorted { $0.createdAt > $1.createdAt }
        // 章节名可能重复，先按进度找，再用名字确认。
        let byProgress = items.lastIndex { ($0.progression ?? 2) <= progression + 1e-6 }
        if let byProgress, items[byProgress].title == currentTitle || currentTitle == nil {
            currentIndex = byProgress
        } else {
            currentIndex = items.lastIndex { $0.title == currentTitle && ($0.progression ?? 0) <= progression + 0.02 } ?? byProgress
        }
        super.init(edge: .leading, sampler: sampler, themeStore: themeStore)
    }

    override var panelFrame: CGRect {
        let safe = view.safeAreaInsets
        let width = min(360, view.bounds.width - safe.left - 64)
        let top = max(safe.top, 14)
        let bottom = max(safe.bottom, 14)
        return CGRect(x: safe.left + 10, y: top, width: width, height: view.bounds.height - top - bottom)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.accessibilityIdentifier = "toc.drawer"
        titleLabel.text = bookTitle
        titleLabel.font = .systemFont(ofSize: 20, weight: .semibold)
        titleLabel.numberOfLines = 2
        segments.selectedSegmentIndex = 0
        segments.accessibilityIdentifier = "toc.tabs"
        segments.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            selectedTab = Tab(rawValue: segments.selectedSegmentIndex) ?? .contents
            reload()
            revealCurrent()
        }, for: .valueChanged)

        tableView.backgroundColor = .clear
        tableView.separatorStyle = .none
        tableView.rowHeight = UITableView.automaticDimension
        tableView.estimatedRowHeight = 46
        tableView.dataSource = self
        tableView.delegate = self
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "row")
        tableView.accessibilityIdentifier = "toc.table"
        tableView.contentInset = .init(top: 4, left: 0, bottom: 16, right: 0)
        emptyLabel.font = .systemFont(ofSize: 15)
        emptyLabel.textAlignment = .center
        emptyLabel.numberOfLines = 0

        panel.contentView.clipsToBounds = true
        for view in [titleLabel, segments, tableView, emptyLabel] {
            view.translatesAutoresizingMaskIntoConstraints = false
            panel.contentView.addSubview(view)
        }
        let content = panel.contentView
        NSLayoutConstraint.activate([
            titleLabel.topAnchor.constraint(equalTo: content.topAnchor, constant: 24),
            titleLabel.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 22),
            titleLabel.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -22),
            segments.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 16),
            segments.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 18),
            segments.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -18),
            tableView.topAnchor.constraint(equalTo: segments.bottomAnchor, constant: 10),
            tableView.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            tableView.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            tableView.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            emptyLabel.centerYAnchor.constraint(equalTo: tableView.centerYAnchor, constant: -30),
            emptyLabel.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 30),
            emptyLabel.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -30),
        ])
        reload()
    }

    override func open() {
        super.open()
        revealCurrent()
    }

    override func apply(theme: ReaderTheme) {
        super.apply(theme: theme)
        overrideUserInterfaceStyle = theme.interfaceStyle
        titleLabel.textColor = theme.glassLabel
        emptyLabel.textColor = theme.glassSecondaryLabel
        segments.selectedSegmentTintColor = theme.isDark ? UIColor(white: 1, alpha: 0.18) : UIColor(white: 1, alpha: 0.85)
        segments.setTitleTextAttributes([.foregroundColor: theme.glassLabel], for: .normal)
        tableView.reloadData()
    }

    private func revealCurrent() {
        guard selectedTab == .contents, let currentIndex, rows.indices.contains(currentIndex) else { return }
        tableView.layoutIfNeeded()
        tableView.scrollToRow(at: IndexPath(row: currentIndex, section: 0), at: .middle, animated: false)
    }

    private func reload() {
        switch selectedTab {
        case .contents:
            rows = items.map {
                Row(title: $0.title, level: $0.level, locatorJSON: $0.locatorJSON, trailing: $0.progression.map(PageCaption.percentText))
            }
            emptyLabel.text = "这本书没有目录"
        case .bookmarks:
            rows = bookmarks.map {
                Row(title: $0.chapterTitle ?? "书签", detail: $0.excerpt, locatorJSON: $0.locatorJSON,
                    trailing: PageCaption.percentText($0.progression), deleteID: $0.id)
            }
            emptyLabel.text = "还没有书签\n看书时点右上角的书签按钮就能加上"
        case .notes:
            rows = highlights.map {
                Row(title: $0.selectedText.replacingOccurrences(of: "\n", with: " "), detail: $0.note, locatorJSON: $0.locatorJSON,
                    deleteID: $0.id, color: UIColor(hex: $0.colorHex))
            }
            emptyLabel.text = "还没有划线或批注\n长按正文选中文字就能添加"
        }
        emptyLabel.isHidden = !rows.isEmpty
        tableView.reloadData()
    }

    private func delete(_ row: Row) {
        guard let id = row.deleteID else { return }
        if selectedTab == .bookmarks {
            bookmarks.removeAll { $0.id == id }
            onDeleteBookmark?(id)
        } else {
            highlights.removeAll { $0.id == id }
            onDeleteHighlight?(id)
        }
        reload()
    }

    /// 可以左滑删除的行不参与“左滑关闭抽屉”。
    override func shouldStartClosing(at point: CGPoint, velocity: CGPoint) -> Bool {
        let inTable = tableView.frame.contains(panel.convert(point, to: panel.contentView))
        return !(inTable && selectedTab != .contents && !rows.isEmpty)
    }
}

extension TOCDrawerViewController: UITableViewDataSource, UITableViewDelegate {
    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { rows.count }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "row", for: indexPath)
        let row = rows[indexPath.row]
        let theme = themeStore.theme
        let isCurrent = selectedTab == .contents && indexPath.row == currentIndex
        var content = UIListContentConfiguration.subtitleCell()
        content.text = row.title
        content.textProperties.font = .systemFont(ofSize: 16, weight: isCurrent ? .semibold : .regular)
        content.textProperties.color = isCurrent ? theme.accent : theme.glassLabel
        content.textProperties.numberOfLines = selectedTab == .contents ? 2 : 3
        content.secondaryText = row.detail
        content.secondaryTextProperties.font = .systemFont(ofSize: 13)
        content.secondaryTextProperties.color = theme.glassSecondaryLabel
        content.secondaryTextProperties.numberOfLines = 3
        content.textToSecondaryTextVerticalPadding = 4
        if let color = row.color {
            content.image = UIImage(systemName: "circle.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 9))
            content.imageProperties.tintColor = color
            content.imageToTextPadding = 10
        }
        content.directionalLayoutMargins = .init(top: 11, leading: 22 + CGFloat(min(row.level, 4)) * 16, bottom: 11, trailing: 12)
        cell.contentConfiguration = content
        var background = UIBackgroundConfiguration.clear()
        background.backgroundColor = isCurrent ? theme.accent.withAlphaComponent(0.13) : .clear
        background.cornerRadius = 14
        background.backgroundInsets = .init(top: 1, leading: 10, bottom: 1, trailing: 10)
        cell.backgroundConfiguration = background
        if let trailing = row.trailing {
            let label = (cell.accessoryView as? UILabel) ?? UILabel()
            label.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
            label.textColor = theme.glassSecondaryLabel
            label.text = trailing
            label.sizeToFit()
            cell.accessoryView = label
        } else {
            cell.accessoryView = nil
        }
        return cell
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        onSelect?(rows[indexPath.row].locatorJSON)
        close()
    }

    func tableView(_ tableView: UITableView, trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath) -> UISwipeActionsConfiguration? {
        let row = rows[indexPath.row]
        guard row.deleteID != nil else { return nil }
        return UISwipeActionsConfiguration(actions: [
            UIContextualAction(style: .destructive, title: "删除") { [weak self] _, _, completion in
                self?.delete(row)
                completion(true)
            },
        ])
    }
}
