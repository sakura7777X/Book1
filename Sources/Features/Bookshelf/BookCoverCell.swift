import UIKit

/// 一本书的封面：左侧 2px 高光 + 4px 柔暗折痕，配一层微阴影。
final class BookCoverView: UIView {
    let imageView = UIImageView()
    private let highlight = UIView()
    private let crease = CAGradientLayer()
    private let edge = CALayer()

    static let cornerRadius: CGFloat = 5

    override init(frame: CGRect) {
        super.init(frame: frame)
        imageView.contentMode = .scaleAspectFill
        imageView.clipsToBounds = true
        imageView.layer.cornerRadius = Self.cornerRadius
        imageView.layer.cornerCurve = .continuous
        addSubview(imageView)

        highlight.backgroundColor = UIColor(white: 1, alpha: 0.28)
        imageView.addSubview(highlight)

        crease.colors = [UIColor(white: 0, alpha: 0.26).cgColor, UIColor(white: 0, alpha: 0).cgColor]
        crease.startPoint = CGPoint(x: 0, y: 0.5)
        crease.endPoint = CGPoint(x: 1, y: 0.5)
        imageView.layer.addSublayer(crease)

        edge.borderColor = UIColor(white: 0, alpha: 0.08).cgColor
        edge.borderWidth = 0.5
        edge.cornerRadius = Self.cornerRadius
        imageView.layer.addSublayer(edge)

        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.22
        layer.shadowRadius = 9
        layer.shadowOffset = CGSize(width: 0, height: 6)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        imageView.frame = bounds
        highlight.frame = CGRect(x: 0, y: 0, width: 2, height: bounds.height)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        crease.frame = CGRect(x: 2, y: 0, width: 4, height: bounds.height)
        edge.frame = imageView.bounds
        CATransaction.commit()
        layer.shadowPath = UIBezierPath(roundedRect: bounds, cornerRadius: Self.cornerRadius).cgPath
    }
}

final class BookCoverCell: UICollectionViewCell {
    static let reuseIdentifier = "BookCoverCell"
    /// 封面高 / 宽。
    static let coverRatio: CGFloat = 500.0 / 360.0

    let cover = BookCoverView()
    private let titleLabel = UILabel()
    private let detailLabel = UILabel()
    private(set) var bookID: String?

    override init(frame: CGRect) {
        super.init(frame: frame)
        titleLabel.font = UIFontMetrics(forTextStyle: .subheadline)
            .scaledFont(for: .systemFont(ofSize: 15, weight: .medium), maximumPointSize: 22)
        titleLabel.adjustsFontForContentSizeCategory = true
        detailLabel.font = UIFontMetrics(forTextStyle: .caption1)
            .scaledFont(for: .systemFont(ofSize: 12), maximumPointSize: 17)
        detailLabel.adjustsFontForContentSizeCategory = true
        for view in [cover, titleLabel, detailLabel] {
            view.translatesAutoresizingMaskIntoConstraints = false
            contentView.addSubview(view)
        }
        NSLayoutConstraint.activate([
            cover.topAnchor.constraint(equalTo: contentView.topAnchor),
            cover.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            cover.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            cover.heightAnchor.constraint(equalTo: cover.widthAnchor, multiplier: Self.coverRatio),
            titleLabel.topAnchor.constraint(equalTo: cover.bottomAnchor, constant: 12),
            titleLabel.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 2),
            titleLabel.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            detailLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 3),
            detailLabel.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
            detailLabel.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            detailLabel.bottomAnchor.constraint(lessThanOrEqualTo: contentView.bottomAnchor),
        ])
        isAccessibilityElement = true
        accessibilityTraits = .button
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isHighlighted: Bool {
        didSet {
            UIView.animate(withDuration: 0.18, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
                self.cover.transform = self.isHighlighted ? CGAffineTransform(scaleX: 0.97, y: 0.97) : .identity
            }
        }
    }

    func configure(book: Book, progress: Double?, image: UIImage?, theme: ReaderTheme) {
        bookID = book.id
        titleLabel.text = book.title
        titleLabel.textColor = theme.text
        detailLabel.textColor = theme.secondary
        detailLabel.text = Self.progressText(progress)
        cover.imageView.image = image
        cover.imageView.backgroundColor = theme.secondary.withAlphaComponent(0.3)
        cover.layer.shadowOpacity = theme.isDark ? 0.6 : 0.22
        accessibilityLabel = "\(book.title)，\(detailLabel.text ?? "")"
        accessibilityIdentifier = "book.\(book.title)"
    }

    func setImage(_ image: UIImage?, for id: String) {
        guard bookID == id else { return }
        cover.imageView.image = image
    }

    static func progressText(_ progress: Double?) -> String {
        guard let progress else { return "未读" }
        if progress >= 0.995 { return "已读完" }
        return "已读 \(max(1, Int((progress * 100).rounded(.down))))%"
    }
}
