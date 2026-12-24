import UIKit

/// 用“拍下来的一页”演出翻页，给 EPUB 用：网页没法像 TXT 那样随时重画，就先拍照，再让照片动起来。
/// 盖在正文上面；没有纸的地方透明，直接露出下面的网页。
final class PageTurnStage: UIView {
    private let curl = PageCurlView()
    /// 往回翻时垫在下面的“当前页”。
    private let floorView = UIImageView()
    private let dimView = UIView()
    private let sheetView = UIImageView()
    private let edge = SheetEdgeView()

    private var direction = PageTurnDirection.forward
    private var curls = false
    private var theme: ReaderTheme = .softPaper
    private var start: CGPoint?
    private var progress: CGFloat = 0
    private var animator: UIViewPropertyAnimator?
    private var completion: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        accessibilityElementsHidden = true
        clipsToBounds = true
        isHidden = true
        dimView.backgroundColor = .black
        for item in [floorView, dimView, sheetView, curl].compactMap({ $0 }) {
            item.frame = bounds
            item.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            item.isHidden = true
            addSubview(item)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    /// 用一张照片盖住正文，下面换页时看不见。
    func cover(with image: UIImage) {
        floorView.image = image
        floorView.isHidden = false
        isHidden = false
    }

    func begin(sheet image: UIImage, direction: PageTurnDirection, style: PageTurnStyle, from start: CGPoint?, theme: ReaderTheme) {
        self.direction = direction
        self.theme = theme
        self.start = start
        isHidden = false
        curls = style == .curl
            && curl?.begin(direction: direction, from: start, theme: theme, draw: { [bounds] _ in image.draw(in: bounds) }) == true
        if !curls {
            sheetView.image = image
            sheetView.transform = .identity
            sheetView.isHidden = false
            dimView.isHidden = false
            edge.attach(to: sheetView, theme: theme)
            setProgress(0)
        }
        // 往前翻时下面就是真正的网页，不能挡住。
        if direction == .forward { floorView.isHidden = true }
    }

    func drag(to point: CGPoint) {
        if curls {
            curl?.drag(to: point)
            return
        }
        guard let start else { return }
        let moved = direction == .forward ? start.x - point.x : point.x - start.x
        setProgress(min(1, max(0, moved / max(1, bounds.width))))
    }

    /// 自己走完：`velocity` 为空表示点按翻页。
    func settle(commit: Bool, velocity: CGFloat?, completion: @escaping () -> Void) {
        if curls, let curl {
            self.completion = completion
            if let velocity {
                curl.settle(commit: commit, velocity: velocity) { [weak self] in self?.finish() }
            } else {
                curl.play { [weak self] in self?.finish() }
            }
            return
        }
        self.completion = completion
        let timing = UISpringTimingParameters(
            mass: 1, stiffness: 230, damping: 30, initialVelocity: CGVector(dx: velocity ?? 0, dy: 0)
        )
        let animator = UIViewPropertyAnimator(duration: 0, timingParameters: timing)
        animator.addAnimations { [weak self] in self?.setProgress(commit ? 1 : 0) }
        animator.addCompletion { [weak self] _ in
            guard let self, self.animator === animator else { return }
            self.animator = nil
            finish()
        }
        self.animator = animator
        animator.startAnimation()
    }

    /// 又来了新的翻页：立刻走完手上这一次。
    func hurry() {
        guard completion != nil else { return }
        if let running = animator {
            animator = nil
            running.stopAnimation(true)
        }
        curl?.end()
        finish()
    }

    /// 撤掉这一层，露出正文。
    func clear() {
        animator?.stopAnimation(true)
        animator = nil
        completion = nil
        curl?.end()
        curl?.purge()
        for item in [floorView, sheetView] {
            item.image = nil
            item.isHidden = true
        }
        sheetView.transform = .identity
        dimView.isHidden = true
        isHidden = true
    }

    private func finish() {
        let completion = completion
        self.completion = nil
        completion?()
    }

    private func setProgress(_ value: CGFloat) {
        progress = value
        let travel = bounds.width + SheetEdgeView.width
        let away = direction == .forward ? value : 1 - value
        sheetView.transform = CGAffineTransform(translationX: -travel * away, y: 0)
        dimView.alpha = (theme.isDark ? 0.5 : 0.3) * (1 - away)
    }
}
