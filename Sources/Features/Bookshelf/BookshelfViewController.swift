import Combine
import UIKit

final class BookshelfViewController: UIViewController {
    private enum Section { case main }

    let container: AppContainer
    private var repository: BookRepository { container.repository }
    private var themeStore: ThemeStore { container.themeStore }

    private var collectionView: UICollectionView!
    private var dataSource: UICollectionViewDiffableDataSource<Section, String>!
    private var books: [Book] = []
    private var progress: [String: Double] = [:]
    private var searchText = ""
    private let covers = NSCache<NSString, UIImage>()
    private let emptyView = ShelfEmptyView()
    private let toast = ToastView()
    private let textureView = UIView()
    private var subscriptions = Set<AnyCancellable>()
    private lazy var importCoordinator = BookImportCoordinator(importer: container.importer, presenter: self)

    /// 打开阅读器的动作，由外层注入。
    var onOpenBook: ((Book, BookshelfViewController) -> Void)?

    init(container: AppContainer) {
        self.container = container
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var preferredStatusBarStyle: UIStatusBarStyle { themeStore.theme.statusBarStyle }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "书架"
        navigationItem.largeTitleDisplayMode = .always
        configureCollectionView()
        configureEmptyView()
        configureSearch()
        configureImport()
        updateMenu()

        view.addSubview(toast)
        toast.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            toast.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            toast.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -28),
            toast.widthAnchor.constraint(lessThanOrEqualTo: view.widthAnchor, constant: -48),
        ])

        themeStore.$theme
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.apply(theme: $0) }
            .store(in: &subscriptions)
        themeStore.$sortOrder
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.updateMenu()
                self?.reload()
            }
            .store(in: &subscriptions)
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        reload()
    }

    // MARK: 数据

    func reload() {
        Task { await reloadNow() }
    }

    func reloadNow() async {
        // 目前只有装载之后才会刷新；这里保底，免得以后在装载前调用时闪退。
        loadViewIfNeeded()
        let query = searchText
        let order = themeStore.sortOrder
        let result = try? await repository.perform { repository -> ([Book], [String: Double]) in
            let books = query.isEmpty ? try repository.books(sortedBy: order) : try repository.searchBooks(query)
            return (books, try repository.allProgress())
        }
        guard let result, query == searchText else { return }
        show(books: result.0, progress: result.1)
    }

    private func show(books: [Book], progress: [String: Double]) {
        let changedBooks = Set(self.books).symmetricDifference(books).map(\.id)
        let changedProgress = progress.filter { self.progress[$0.key] != $0.value }.map(\.key)
        self.books = books
        self.progress = progress

        var snapshot = NSDiffableDataSourceSnapshot<Section, String>()
        snapshot.appendSections([.main])
        snapshot.appendItems(books.map(\.id))
        let existing = Set(dataSource.snapshot().itemIdentifiers)
        let refresh = Set(changedBooks + changedProgress).intersection(existing).intersection(books.map(\.id))
        snapshot.reconfigureItems(Array(refresh))
        dataSource.apply(snapshot, animatingDifferences: view.window != nil && !existing.isEmpty)

        emptyView.isHidden = !books.isEmpty
        emptyView.show(isSearching: !searchText.isEmpty)
    }

    // MARK: 封面转场需要的信息

    func coverView(for bookID: String) -> BookCoverView? {
        guard let indexPath = dataSource.indexPath(for: bookID) else { return nil }
        return (collectionView.cellForItem(at: indexPath) as? BookCoverCell)?.cover
    }

    /// 返回书架前先排好序，并保证那本书在可见范围里。
    func prepareForReturn(to bookID: String) async {
        await reloadNow()
        guard let indexPath = dataSource.indexPath(for: bookID) else { return }
        collectionView.layoutIfNeeded()
        if !collectionView.indexPathsForVisibleItems.contains(indexPath) {
            collectionView.scrollToItem(at: indexPath, at: .centeredVertically, animated: false)
            collectionView.layoutIfNeeded()
        }
    }

    // MARK: 布局

    nonisolated static func columnCount(for width: CGFloat) -> Int {
        max(2, Int((width - 48 + 22) / (168 + 22)))
    }

    private func configureCollectionView() {
        let layout = UICollectionViewCompositionalLayout { _, environment in
            let width = environment.container.effectiveContentSize.width
            let columns = Self.columnCount(for: width)
            let itemWidth = (width - 48 - 22 * CGFloat(columns - 1)) / CGFloat(columns)
            let height = NSCollectionLayoutDimension.estimated(itemWidth * BookCoverCell.coverRatio + 54)
            let item = NSCollectionLayoutItem(
                layoutSize: .init(widthDimension: .fractionalWidth(1 / CGFloat(columns)), heightDimension: height)
            )
            let group = NSCollectionLayoutGroup.horizontal(
                layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: height),
                repeatingSubitem: item, count: columns
            )
            group.interItemSpacing = .fixed(22)
            let section = NSCollectionLayoutSection(group: group)
            section.interGroupSpacing = 30
            section.contentInsets = .init(top: 14, leading: 24, bottom: 48, trailing: 24)
            return section
        }
        collectionView = UICollectionView(frame: view.bounds, collectionViewLayout: layout)
        collectionView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        collectionView.backgroundColor = .clear
        collectionView.alwaysBounceVertical = true
        collectionView.keyboardDismissMode = .onDrag
        collectionView.delegate = self
        collectionView.accessibilityIdentifier = "bookshelf"
        collectionView.register(BookCoverCell.self, forCellWithReuseIdentifier: BookCoverCell.reuseIdentifier)
        textureView.backgroundColor = PaperTextureGenerator.patternColor
        collectionView.backgroundView = textureView
        view.addSubview(collectionView)

        dataSource = UICollectionViewDiffableDataSource(collectionView: collectionView) { [weak self] collectionView, indexPath, id in
            let cell = collectionView.dequeueReusableCell(withReuseIdentifier: BookCoverCell.reuseIdentifier, for: indexPath)
            guard let self, let cell = cell as? BookCoverCell, let book = books.first(where: { $0.id == id }) else { return cell }
            cell.configure(book: book, progress: progress[id], image: covers.object(forKey: id as NSString), theme: themeStore.theme)
            loadCover(for: book, into: cell)
            return cell
        }
    }

    private func loadCover(for book: Book, into cell: BookCoverCell) {
        guard covers.object(forKey: book.id as NSString) == nil, let url = book.coverURL else { return }
        Task { [weak cell] in
            let image = await Task.detached(priority: .userInitiated) {
                UIImage(contentsOfFile: url.path)?.preparingForDisplay()
            }.value
            guard let image else { return }
            covers.setObject(image, forKey: book.id as NSString)
            cell?.setImage(image, for: book.id)
        }
    }

    private func configureEmptyView() {
        emptyView.translatesAutoresizingMaskIntoConstraints = false
        emptyView.isHidden = true
        emptyView.button.addAction(UIAction { [weak self] _ in self?.importCoordinator.presentPicker() }, for: .touchUpInside)
        view.addSubview(emptyView)
        NSLayoutConstraint.activate([
            emptyView.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            emptyView.centerYAnchor.constraint(equalTo: view.safeAreaLayoutGuide.centerYAnchor, constant: -20),
            emptyView.widthAnchor.constraint(lessThanOrEqualTo: view.widthAnchor, constant: -64),
        ])
    }

    private func configureSearch() {
        let search = UISearchController(searchResultsController: nil)
        search.searchResultsUpdater = self
        search.obscuresBackgroundDuringPresentation = false
        search.searchBar.placeholder = "搜索书名或作者"
        navigationItem.searchController = search
        definesPresentationContext = true
    }

    private func apply(theme: ReaderTheme) {
        view.backgroundColor = theme.background
        navigationController?.overrideUserInterfaceStyle = theme.interfaceStyle
        view.tintColor = theme.accent
        navigationController?.navigationBar.tintColor = theme.accent

        let standard = UINavigationBarAppearance()
        standard.configureWithDefaultBackground()
        standard.backgroundColor = theme.background.withAlphaComponent(0.8)
        let edge = UINavigationBarAppearance()
        edge.configureWithTransparentBackground()
        for appearance in [standard, edge] {
            appearance.titleTextAttributes = [.foregroundColor: theme.text]
            appearance.largeTitleTextAttributes = [
                .foregroundColor: theme.text,
                .font: UIFont.systemFont(ofSize: 34, weight: .semibold),
            ]
        }
        navigationItem.standardAppearance = standard
        navigationItem.compactAppearance = standard
        navigationItem.scrollEdgeAppearance = edge
        emptyView.apply(theme: theme)
        toast.apply(theme: theme)
        setNeedsStatusBarAppearanceUpdate()

        var snapshot = dataSource.snapshot()
        snapshot.reconfigureItems(snapshot.itemIdentifiers)
        dataSource.apply(snapshot, animatingDifferences: false)
    }

    // MARK: 菜单

    private func updateMenu() {
        let add = UIBarButtonItem(systemItem: .add, primaryAction: UIAction { [weak self] _ in
            self?.importCoordinator.presentPicker()
        })
        add.accessibilityLabel = "导入书籍"
        add.accessibilityIdentifier = "import"

        let sorting = BookSortOrder.allCases.map { order in
            UIAction(title: order.displayName, state: order == themeStore.sortOrder ? .on : .off) { [weak self] _ in
                self?.themeStore.sortOrder = order
            }
        }
        let menu = UIMenu(children: [
            UIMenu(title: "排序", options: [.displayInline, .singleSelection], children: sorting),
            UIAction(title: "设置", image: UIImage(systemName: "gearshape")) { [weak self] _ in self?.openSettings() },
        ])
        let more = UIBarButtonItem(image: UIImage(systemName: "ellipsis.circle"), menu: menu)
        more.accessibilityLabel = "排序与设置"
        more.accessibilityIdentifier = "more"
        navigationItem.rightBarButtonItems = [add, more]
    }

    private func openSettings() {
        navigationController?.pushViewController(SettingsViewController(container: container), animated: true)
    }

    // MARK: 导入

    private func configureImport() {
        importCoordinator.onProgress = { [weak self] message in
            if let message { self?.toast.show(message, busy: true) } else { self?.toast.hide() }
        }
        importCoordinator.onFinish = { [weak self] summary in
            guard let self else { return }
            reload()
            if summary.failures.isEmpty {
                let count = summary.imported.count
                toast.show(count == 1 ? "已导入《\(summary.imported[0].title)》" : "已导入 \(count) 本书", busy: false)
            } else {
                let alert = UIAlertController(
                    title: "有文件没能导入", message: summary.failures.joined(separator: "\n"), preferredStyle: .alert
                )
                alert.addAction(UIAlertAction(title: "知道了", style: .default))
                present(alert, animated: true)
            }
        }
    }

    func importFiles(_ urls: [URL]) async {
        await importCoordinator.importFiles(urls)
    }

    // MARK: 重命名与删除

    func rename(_ book: Book) {
        let alert = UIAlertController(title: "重命名", message: nil, preferredStyle: .alert)
        alert.addTextField {
            $0.text = book.title
            $0.clearButtonMode = .whileEditing
            $0.accessibilityIdentifier = "rename.field"
        }
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.addAction(UIAlertAction(title: "保存", style: .default) { [weak self, weak alert] _ in
            let title = alert?.textFields?.first?.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard let self, !title.isEmpty, title != book.title else { return }
            Task { await self.commitRename(book, title: title) }
        })
        present(alert, animated: true)
    }

    func commitRename(_ book: Book, title: String) async {
        let importer = container.importer
        try? await repository.perform { repository in
            try repository.rename(id: book.id, title: title)
            // 自动生成的封面上印着书名，改名后要重画；书自带的封面不动。
            guard book.format == .txt, let updated = try repository.book(id: book.id) else { return }
            try importer.redrawGeneratedCover(for: updated)
        }
        covers.removeObject(forKey: book.id as NSString)
        reload()
    }

    private func confirmDelete(_ book: Book) {
        let alert = UIAlertController(
            title: "删除《\(book.title)》？",
            message: "这本书的阅读进度、书签和批注也会一起删除，无法恢复。",
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.addAction(UIAlertAction(title: "删除", style: .destructive) { [weak self] _ in
            guard let self else { return }
            let importer = container.importer
            Task {
                try? await self.repository.perform { _ in try importer.delete(book) }
                self.covers.removeObject(forKey: book.id as NSString)
                self.reload()
            }
        })
        present(alert, animated: true)
    }
}

extension BookshelfViewController: UISearchResultsUpdating {
    func updateSearchResults(for searchController: UISearchController) {
        let text = searchController.searchBar.text?.trimmingCharacters(in: .whitespaces) ?? ""
        guard text != searchText else { return }
        searchText = text
        reload()
    }
}

extension BookshelfViewController: UICollectionViewDelegate {
    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        collectionView.deselectItem(at: indexPath, animated: false)
        guard let id = dataSource.itemIdentifier(for: indexPath), let book = books.first(where: { $0.id == id }) else { return }
        onOpenBook?(book, self)
    }

    func collectionView(
        _ collectionView: UICollectionView,
        contextMenuConfigurationForItemsAt indexPaths: [IndexPath],
        point: CGPoint
    ) -> UIContextMenuConfiguration? {
        guard
            let indexPath = indexPaths.first,
            let id = dataSource.itemIdentifier(for: indexPath),
            let book = books.first(where: { $0.id == id })
        else { return nil }
        return UIContextMenuConfiguration(identifier: id as NSString, previewProvider: nil) { [weak self] _ in
            UIMenu(title: Self.detail(of: book), children: [
                UIAction(title: "重命名", image: UIImage(systemName: "pencil")) { _ in self?.rename(book) },
                UIAction(title: "删除", image: UIImage(systemName: "trash"), attributes: .destructive) { _ in
                    self?.confirmDelete(book)
                },
            ])
        }
    }

    func collectionView(
        _ collectionView: UICollectionView,
        contextMenuConfiguration configuration: UIContextMenuConfiguration,
        highlightPreviewForItemAt indexPath: IndexPath
    ) -> UITargetedPreview? {
        coverPreview(at: indexPath)
    }

    func collectionView(
        _ collectionView: UICollectionView,
        contextMenuConfiguration configuration: UIContextMenuConfiguration,
        dismissalPreviewForItemAt indexPath: IndexPath
    ) -> UITargetedPreview? {
        coverPreview(at: indexPath)
    }

    private func coverPreview(at indexPath: IndexPath) -> UITargetedPreview? {
        guard let cell = collectionView.cellForItem(at: indexPath) as? BookCoverCell, cell.window != nil else { return nil }
        let parameters = UIPreviewParameters()
        parameters.backgroundColor = .clear
        parameters.visiblePath = UIBezierPath(roundedRect: cell.cover.bounds, cornerRadius: BookCoverView.cornerRadius)
        return UITargetedPreview(view: cell.cover, parameters: parameters)
    }

    private static func detail(of book: Book) -> String {
        var parts = [book.format.rawValue.uppercased(), ByteCountFormatter.string(fromByteCount: book.fileSize, countStyle: .file)]
        if book.totalWordCount > 0 { parts.append(ReadingStatistics.wordCountText(book.totalWordCount)) }
        if book.readingSeconds >= 60 { parts.append("读了 " + ReadingStatistics.durationText(book.readingSeconds)) }
        return parts.joined(separator: " · ")
    }
}

enum ReadingStatistics {
    static func durationText(_ seconds: Int) -> String {
        let minutes = seconds / 60
        if minutes < 1 { return "不到 1 分钟" }
        if minutes < 60 { return "\(minutes) 分钟" }
        return minutes % 60 == 0 ? "\(minutes / 60) 小时" : "\(minutes / 60) 小时 \(minutes % 60) 分钟"
    }

    static func wordCountText(_ count: Int) -> String {
        count >= 10000 ? String(format: "%.1f 万字", Double(count) / 10000) : "\(count) 字"
    }
}
