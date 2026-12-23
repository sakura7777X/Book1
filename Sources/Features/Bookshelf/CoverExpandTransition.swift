import UIKit

/// 封面共享元素转场：打开时封面弹簧放大成全屏并淡入正文，退出时缩回书架原位。
final class CoverExpandTransition: NSObject, UIViewControllerTransitioningDelegate, UIViewControllerAnimatedTransitioning {
    private let bookID: String
    private weak var shelf: BookshelfViewController?
    private weak var reader: ReaderContainerViewController?
    private var isPresenting = true

    init(bookID: String, shelf: BookshelfViewController, reader: ReaderContainerViewController) {
        self.bookID = bookID
        self.shelf = shelf
        self.reader = reader
    }

    func animationController(
        forPresented presented: UIViewController, presenting: UIViewController, source: UIViewController
    ) -> (any UIViewControllerAnimatedTransitioning)? {
        isPresenting = true
        return self
    }

    func animationController(forDismissed dismissed: UIViewController) -> (any UIViewControllerAnimatedTransitioning)? {
        isPresenting = false
        return self
    }

    func transitionDuration(using context: (any UIViewControllerContextTransitioning)?) -> TimeInterval {
        UIAccessibility.isReduceMotionEnabled ? 0.25 : 0.55
    }

    func animateTransition(using context: any UIViewControllerContextTransitioning) {
        isPresenting ? expand(context) : collapse(context)
    }

    // MARK: 展开

    private func expand(_ context: any UIViewControllerContextTransitioning) {
        guard let controller = context.viewController(forKey: .to), let readerView = context.view(forKey: .to) else {
            return context.completeTransition(false)
        }
        let stage = context.containerView
        let full = context.finalFrame(for: controller)
        readerView.frame = full
        guard let cover = shelf?.coverView(for: bookID), !UIAccessibility.isReduceMotionEnabled else {
            return fade(readerView, in: stage, context: context)
        }

        let origin = cover.convert(cover.bounds, to: stage)
        let panel = ExpandingPanel(cover: cover.imageView.image, page: readerView, pageSize: full.size)
        stage.addSubview(panel)
        panel.apply(frame: origin, cornerRadius: BookCoverView.cornerRadius)
        panel.coverAlpha = 1
        cover.isHidden = true

        let animator = Self.springAnimator(stiffness: 190, damping: 25)
        animator.addAnimations { panel.apply(frame: full, cornerRadius: Self.screenCornerRadius) }
        // 封面在放大到一半左右时让位给正文。
        UIView.animate(withDuration: 0.26, delay: 0.07, options: .curveEaseInOut) { panel.coverAlpha = 0 }
        animator.addCompletion { _ in
            readerView.transform = .identity
            readerView.frame = full
            stage.addSubview(readerView)
            panel.removeFromSuperview()
            cover.isHidden = false
            context.completeTransition(!context.transitionWasCancelled)
        }
        animator.startAnimation()
    }

    // MARK: 收回

    private func collapse(_ context: any UIViewControllerContextTransitioning) {
        let stage = context.containerView
        guard let readerView = context.view(forKey: .from) else { return context.completeTransition(false) }
        if let shelfView = context.view(forKey: .to), let controller = context.viewController(forKey: .to) {
            shelfView.frame = context.finalFrame(for: controller)
            stage.insertSubview(shelfView, belowSubview: readerView)
            shelfView.layoutIfNeeded()
        }
        reader?.prepareForExitTransition()
        let cover = shelf?.coverView(for: bookID)
        guard let cover, cover.window != nil, !UIAccessibility.isReduceMotionEnabled else {
            UIView.animate(withDuration: 0.25, animations: { readerView.alpha = 0 }, completion: { _ in
                context.completeTransition(!context.transitionWasCancelled)
            })
            return
        }

        let target = cover.convert(cover.bounds, to: stage)
        let full = readerView.frame
        let panel = ExpandingPanel(cover: cover.imageView.image, page: readerView, pageSize: full.size)
        stage.addSubview(panel)
        panel.apply(frame: full, cornerRadius: Self.screenCornerRadius)
        panel.coverAlpha = 0
        cover.isHidden = true

        let animator = Self.springAnimator(stiffness: 230, damping: 29)
        animator.addAnimations { panel.apply(frame: target, cornerRadius: BookCoverView.cornerRadius) }
        UIView.animate(withDuration: 0.24, delay: 0.04, options: .curveEaseInOut) { panel.coverAlpha = 1 }
        animator.addCompletion { _ in
            cover.isHidden = false
            panel.removeFromSuperview()
            context.completeTransition(!context.transitionWasCancelled)
        }
        animator.startAnimation()
    }

    private func fade(_ view: UIView, in stage: UIView, context: any UIViewControllerContextTransitioning) {
        stage.addSubview(view)
        view.alpha = 0
        UIView.animate(withDuration: 0.25, animations: { view.alpha = 1 }, completion: { _ in
            context.completeTransition(!context.transitionWasCancelled)
        })
    }

    private static func springAnimator(stiffness: CGFloat, damping: CGFloat) -> UIViewPropertyAnimator {
        UIViewPropertyAnimator(duration: 0, timingParameters: UISpringTimingParameters(
            mass: 1, stiffness: stiffness, damping: damping, initialVelocity: .zero
        ))
    }

    /// 接近全面屏机身圆角，展开到最后与屏幕边缘自然贴合。
    private static let screenCornerRadius: CGFloat = 38
}

/// 转场中飞行的那块“书”：底下是正文页，上面盖着封面。
private final class ExpandingPanel: UIView {
    private let clip = UIView()
    private let coverImage = UIImageView()
    private let page: UIView
    private let pageSize: CGSize

    var coverAlpha: CGFloat {
        get { coverImage.alpha }
        set { coverImage.alpha = newValue }
    }

    init(cover: UIImage?, page: UIView, pageSize: CGSize) {
        self.page = page
        self.pageSize = pageSize
        super.init(frame: .zero)
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.28
        layer.shadowRadius = 22
        layer.shadowOffset = CGSize(width: 0, height: 12)
        clip.clipsToBounds = true
        clip.layer.cornerCurve = .continuous
        addSubview(clip)
        page.transform = .identity
        page.frame = CGRect(origin: .zero, size: pageSize)
        clip.addSubview(page)
        coverImage.image = cover
        coverImage.contentMode = .scaleAspectFill
        coverImage.clipsToBounds = true
        clip.addSubview(coverImage)
        isUserInteractionEnabled = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    /// 正文页按宽度等比缩放，超出部分被裁掉。
    func apply(frame: CGRect, cornerRadius: CGFloat) {
        self.frame = frame
        clip.frame = bounds
        clip.layer.cornerRadius = cornerRadius
        coverImage.frame = clip.bounds
        let scale = max(frame.width / pageSize.width, frame.height / pageSize.height)
        page.transform = CGAffineTransform(scaleX: scale, y: scale)
        page.center = CGPoint(x: clip.bounds.midX, y: clip.bounds.midY)
        layer.shadowPath = UIBezierPath(roundedRect: bounds, cornerRadius: cornerRadius).cgPath
    }
}
