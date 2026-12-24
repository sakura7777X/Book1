import UIKit

/// 写批注的小页面。
final class NoteEditorViewController: UIViewController {
    private let quote: String
    private let initialNote: String
    private let theme: ReaderTheme
    private let textView = UITextView()
    var onSave: ((String) -> Void)?

    init(quote: String, note: String?, theme: ReaderTheme) {
        self.quote = quote
        initialNote = note ?? ""
        self.theme = theme
        super.init(nibName: nil, bundle: nil)
        title = "批注"
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    /// 包好导航栏与半屏样式，直接拿去弹出。
    static func wrapped(quote: String, note: String?, theme: ReaderTheme, onSave: @escaping (String) -> Void) -> UIViewController {
        let editor = NoteEditorViewController(quote: quote, note: note, theme: theme)
        editor.onSave = onSave
        let navigation = UINavigationController(rootViewController: editor)
        navigation.overrideUserInterfaceStyle = theme.interfaceStyle
        if let sheet = navigation.sheetPresentationController {
            sheet.detents = [.medium(), .large()]
            sheet.prefersGrabberVisible = true
            sheet.preferredCornerRadius = 28
        }
        return navigation
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = theme.background
        view.tintColor = theme.accent
        navigationItem.leftBarButtonItem = UIBarButtonItem(title: "取消", primaryAction: UIAction { [weak self] _ in self?.dismiss(animated: true) })
        navigationItem.rightBarButtonItem = UIBarButtonItem(title: "保存", primaryAction: UIAction { [weak self] _ in
            guard let self else { return }
            onSave?(textView.text.trimmingCharacters(in: .whitespacesAndNewlines))
            dismiss(animated: true)
        })
        navigationItem.rightBarButtonItem?.accessibilityIdentifier = "note.save"

        let bar = UIView()
        bar.backgroundColor = theme.accent.withAlphaComponent(0.6)
        bar.layer.cornerRadius = 1.5
        let quoteLabel = UILabel()
        quoteLabel.text = quote
        quoteLabel.numberOfLines = 3
        quoteLabel.font = .systemFont(ofSize: 14)
        quoteLabel.textColor = theme.secondary
        textView.text = initialNote
        textView.font = .systemFont(ofSize: 17)
        textView.textColor = theme.text
        textView.backgroundColor = .clear
        textView.textContainerInset = .zero
        textView.textContainer.lineFragmentPadding = 0
        textView.accessibilityIdentifier = "note.text"
        for item in [bar, quoteLabel, textView] {
            item.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(item)
        }
        NSLayoutConstraint.activate([
            bar.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 24),
            bar.widthAnchor.constraint(equalToConstant: 3),
            bar.topAnchor.constraint(equalTo: quoteLabel.topAnchor, constant: 1),
            bar.bottomAnchor.constraint(equalTo: quoteLabel.bottomAnchor, constant: -1),
            quoteLabel.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 18),
            quoteLabel.leadingAnchor.constraint(equalTo: bar.trailingAnchor, constant: 12),
            quoteLabel.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -24),
            textView.topAnchor.constraint(equalTo: quoteLabel.bottomAnchor, constant: 20),
            textView.leadingAnchor.constraint(equalTo: bar.leadingAnchor),
            textView.trailingAnchor.constraint(equalTo: quoteLabel.trailingAnchor),
            textView.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor, constant: -12),
        ])
    }

    /// 面板往上滑的同时就把键盘叫出来，两个动画并成一个。
    override func viewIsAppearing(_ animated: Bool) {
        super.viewIsAppearing(animated)
        textView.becomeFirstResponder()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        // 滑动途中没拿到输入焦点就补一次。
        if !textView.isFirstResponder { textView.becomeFirstResponder() }
    }
}
