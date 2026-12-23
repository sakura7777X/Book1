import CoreText
import UIKit

/// 一页要画的全部内容。
struct TXTPageContent {
    var layout: ChapterLayout
    var chapterIndex: Int
    var pageIndex: Int
    var progression: Double
    var metrics: PageMetrics

    var page: TextPage { layout.pages[pageIndex] }
}

/// 单页：纸感底色 + 页眉页脚 + CoreText 正文 + 划线 + 选区。
final class CoreTextPageView: UIView {
    struct Mark: Equatable {
        var id: String
        var range: NSRange
        var color: UIColor
        var hasNote: Bool
    }

    private struct RenderedLine {
        var line: CTLine
        var spec: TextLine
    }

    private(set) var content: TXTPageContent?
    private(set) var theme: ReaderTheme = .softPaper
    private var marks: [Mark] = []
    private var renderedLines: [RenderedLine] = []

    private let selectionLayer = CAShapeLayer()
    private let startHandle = SelectionHandle(isStart: true)
    private let endHandle = SelectionHandle(isStart: false)
    private(set) var selection: NSRange?

    /// 覆盖翻页时右侧的投影。
    private let edgeShadow = CAGradientLayer()

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = true
        contentMode = .redraw
        layer.addSublayer(selectionLayer)
        addSubview(startHandle)
        addSubview(endHandle)
        startHandle.isHidden = true
        endHandle.isHidden = true

        edgeShadow.colors = [UIColor(white: 0, alpha: 0.22).cgColor, UIColor(white: 0, alpha: 0.06).cgColor, UIColor.clear.cgColor]
        edgeShadow.locations = [0, 0.35, 1]
        edgeShadow.startPoint = CGPoint(x: 0, y: 0.5)
        edgeShadow.endPoint = CGPoint(x: 1, y: 0.5)
        edgeShadow.opacity = 0
        layer.addSublayer(edgeShadow)

        isAccessibilityElement = true
        accessibilityTraits = [.staticText, .causesPageTurn]
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    var showsEdgeShadow = false {
        didSet {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            edgeShadow.opacity = showsEdgeShadow ? 1 : 0
            CATransaction.commit()
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        edgeShadow.frame = CGRect(x: bounds.maxX, y: 0, width: 18, height: bounds.height)
        selectionLayer.frame = bounds
        CATransaction.commit()
    }

    func show(_ content: TXTPageContent?, theme: ReaderTheme, marks: [Mark]) {
        self.content = content
        self.theme = theme
        self.marks = marks
        renderedLines = content.map(Self.render) ?? []
        setSelection(nil)
        accessibilityLabel = content.map { $0.layout.text.substring(with: NSRange(location: $0.page.location, length: $0.page.length)) }
        setNeedsDisplay()
    }

    func update(theme: ReaderTheme, marks: [Mark]) {
        guard theme != self.theme || marks != self.marks else { return }
        self.theme = theme
        self.marks = marks
        updateSelectionAppearance()
        setNeedsDisplay()
    }

    // MARK: 生成 CTLine（两端对齐）

    private static func render(_ content: TXTPageContent) -> [RenderedLine] {
        content.page.lines.map { spec in
            let range = NSRange(location: spec.location, length: spec.length)
            let source = content.layout.attributed.attributedSubstring(from: range)
            return RenderedLine(line: justified(source, spec: spec, fontSize: content.layout.fontSize), spec: spec)
        }
    }

    /// 把多余（或不足）的宽度均匀分给字与字之间。英文单词内部不加宽。
    private static func justified(_ source: NSAttributedString, spec: TextLine, fontSize: CGFloat) -> CTLine {
        let line = CTLineCreateWithAttributedString(source)
        let natural = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil) - CTLineGetTrailingWhitespaceWidth(line))
        let extra = spec.width - natural
        // 段落末行只在超宽时收紧，不拉开。
        guard abs(extra) > 0.2, !spec.endsParagraph || extra < 0 else { return line }

        let text = source.string as NSString
        var length = text.length
        while length > 0, text.character(at: length - 1) == 0x20 { length -= 1 }
        var gaps: [Int] = []
        for index in 0 ..< max(0, length - 1) where isStretchable(text.character(at: index), text.character(at: index + 1)) {
            gaps.append(index)
        }
        guard !gaps.isEmpty else { return line }
        let perGap = extra / CGFloat(gaps.count)
        // 拉得太开反而难看，这种行保持左对齐。
        guard perGap < fontSize * 0.4 else { return line }

        let adjusted = NSMutableAttributedString(attributedString: source)
        for index in gaps {
            let existing = (source.attribute(.kern, at: index, effectiveRange: nil) as? NSNumber)?.doubleValue ?? 0
            adjusted.addAttribute(.kern, value: CGFloat(existing) + perGap, range: NSRange(location: index, length: 1))
        }
        return CTLineCreateWithAttributedString(adjusted)
    }

    private static func isStretchable(_ first: unichar, _ second: unichar) -> Bool {
        // 省略号、破折号必须连在一起；代理对不能拆。
        if first == second, first == 0x2026 || first == 0x2014 { return false }
        if UTF16.isLeadSurrogate(first) || (0xFE00 ... 0xFE0F).contains(second) { return false }
        return first == 0x20 || first >= 0x2E80 || second >= 0x2E80
    }

    // MARK: 绘制

    override func draw(_ rect: CGRect) {
        guard let context = UIGraphicsGetCurrentContext() else { return }
        PaperTextureGenerator.fill(bounds, theme: theme, in: context)
        guard let content else { return }
        drawCaptions(content)

        let origin = content.metrics.contentRect.origin
        drawMarks(origin: origin, layout: content.layout, in: context)

        context.saveGState()
        // CoreText 的坐标原点在左下，这里逐行翻转。
        context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        if content.page.showsTitle { drawTitle(content.layout.titleBlock, content: content, in: context) }
        context.setFillColor(theme.text.cgColor)
        let baselineOffset = (content.layout.lineHeight - content.layout.ascent - content.layout.descent) / 2 + content.layout.ascent
        for rendered in renderedLines {
            context.textPosition = CGPoint(x: origin.x + rendered.spec.x, y: (origin.y + rendered.spec.top + baselineOffset).rounded())
            CTLineDraw(rendered.line, context)
        }
        context.restoreGState()
    }

    private func drawTitle(_ block: TitleBlock, content: TXTPageContent, in context: CGContext) {
        let origin = content.metrics.contentRect.origin
        for line in block.lines {
            context.setFillColor((line.isLabel ? theme.accent : theme.text).cgColor)
            context.textPosition = CGPoint(x: origin.x, y: (origin.y + line.baseline).rounded())
            CTLineDraw(line.line, context)
        }
        context.setFillColor(theme.secondary.withAlphaComponent(0.45).cgColor)
        context.fill(CGRect(x: origin.x, y: origin.y + block.ruleY, width: content.metrics.contentRect.width, height: 0.5))
    }

    private func drawCaptions(_ content: TXTPageContent) {
        PageCaption.draw(
            header: content.page.showsTitle ? nil : content.layout.title,
            footer: PageCaption.footerText(page: content.pageIndex + 1, total: content.layout.pages.count, progression: content.progression),
            metrics: content.metrics, theme: theme
        )
    }

    private func drawMarks(origin: CGPoint, layout: ChapterLayout, in context: CGContext) {
        for mark in marks {
            context.setFillColor(mark.color.withAlphaComponent(theme.isDark ? 0.28 : 0.38).cgColor)
            for rect in rects(for: mark.range) {
                UIBezierPath(roundedRect: rect, cornerRadius: 3).fill()
                if mark.hasNote {
                    context.saveGState()
                    context.setFillColor(mark.color.cgColor)
                    context.fill(CGRect(x: rect.minX, y: rect.maxY - 1.5, width: rect.width, height: 1.5))
                    context.restoreGState()
                }
            }
        }
    }

    // MARK: 命中与区间

    /// 某个区间在本页上的矩形（视图坐标），每行一个。
    func rects(for range: NSRange) -> [CGRect] {
        guard let content else { return [] }
        let origin = content.metrics.contentRect.origin
        let layout = content.layout
        let height = min(layout.lineHeight, (layout.ascent + layout.descent) * 1.12)
        return renderedLines.compactMap { rendered in
            let start = max(range.location, rendered.spec.location)
            let end = min(range.location + range.length, rendered.spec.end)
            guard start < end else { return nil }
            let left = CTLineGetOffsetForStringIndex(rendered.line, start - rendered.spec.location, nil)
            let right = CTLineGetOffsetForStringIndex(rendered.line, end - rendered.spec.location, nil)
            return CGRect(
                x: origin.x + rendered.spec.x + left,
                y: origin.y + rendered.spec.top + (layout.lineHeight - height) / 2,
                width: max(1, right - left), height: height
            )
        }
    }

    /// 触点对应的正文位置；`nearest` 为真时取最近的一行。
    func textOffset(at point: CGPoint, nearest: Bool) -> Int? {
        guard let content, !renderedLines.isEmpty else { return nil }
        let local = CGPoint(x: point.x - content.metrics.contentRect.minX, y: point.y - content.metrics.contentRect.minY)
        let height = content.layout.lineHeight
        var candidate = renderedLines.first { local.y >= $0.spec.top && local.y < $0.spec.top + height }
        if candidate == nil, nearest {
            candidate = renderedLines.min { abs($0.spec.top + height / 2 - local.y) < abs($1.spec.top + height / 2 - local.y) }
        }
        guard let rendered = candidate else { return nil }
        let x = local.x - rendered.spec.x
        let width = CGFloat(CTLineGetTypographicBounds(rendered.line, nil, nil, nil))
        if !nearest, x < -12 || x > width + 12 { return nil }
        let index = CTLineGetStringIndexForPosition(rendered.line, CGPoint(x: max(0, min(x, width)), y: 0))
        guard index != kCFNotFound else { return nil }
        return rendered.spec.location + min(max(0, index), rendered.spec.length)
    }

    func mark(at point: CGPoint) -> (mark: Mark, rect: CGRect)? {
        for mark in marks.reversed() {
            let rects = rects(for: mark.range)
            if rects.contains(where: { $0.insetBy(dx: -4, dy: -6).contains(point) }) {
                return (mark, rects.reduce(CGRect.null) { $0.union($1) })
            }
        }
        return nil
    }

    /// 触点所在的词。用系统分词；标点或空白处退回单个字。
    func wordRange(at point: CGPoint) -> NSRange? {
        guard let content, let raw = textOffset(at: point, nearest: false) else { return nil }
        let text = content.layout.text
        let page = content.page
        guard page.length > 0 else { return nil }
        let offset = min(max(raw, page.location), page.end - 1)
        // 触点落在字的右半边时，`raw` 指向下一个字，先退回来看是否更近。
        var target = offset
        if offset > page.location, let rect = rects(for: NSRange(location: offset, length: 1)).first, point.x < rect.minX { target = offset - 1 }
        let paragraph = text.paragraphRange(for: NSRange(location: target, length: 0))
        guard paragraph.length > 0 else { return nil }
        let tokenizer = CFStringTokenizerCreate(
            nil, text, CFRange(location: paragraph.location, length: paragraph.length),
            kCFStringTokenizerUnitWord, Locale(identifier: "zh_CN") as CFLocale
        )
        CFStringTokenizerGoToTokenAtIndex(tokenizer, target)
        let token = CFStringTokenizerGetCurrentTokenRange(tokenizer)
        var range = text.rangeOfComposedCharacterSequence(at: target)
        if token.location != kCFNotFound, token.length > 0, token.location <= target, target < token.location + token.length {
            range = NSRange(location: token.location, length: token.length)
        }
        return clamp(range)
    }

    private func clamp(_ range: NSRange) -> NSRange? {
        guard let page = content?.page else { return nil }
        let start = max(range.location, page.location)
        let end = min(range.location + range.length, page.end)
        return end > start ? NSRange(location: start, length: end - start) : nil
    }

    // MARK: 选区

    func setSelection(_ range: NSRange?) {
        selection = range.flatMap(clamp)
        updateSelectionAppearance()
    }

    private func updateSelectionAppearance() {
        let rects = selection.map { self.rects(for: $0) } ?? []
        let path = UIBezierPath()
        for rect in rects { path.append(UIBezierPath(roundedRect: rect, cornerRadius: 2)) }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        selectionLayer.path = path.cgPath
        selectionLayer.fillColor = theme.accent.withAlphaComponent(0.26).cgColor
        CATransaction.commit()
        startHandle.isHidden = rects.isEmpty
        endHandle.isHidden = rects.isEmpty
        startHandle.tintColor = theme.accent
        endHandle.tintColor = theme.accent
        if let first = rects.first, let last = rects.last {
            startHandle.place(at: CGPoint(x: first.minX, y: first.minY), height: first.height)
            endHandle.place(at: CGPoint(x: last.maxX, y: last.minY), height: last.height)
        }
    }

    var selectionBounds: CGRect? {
        guard let selection else { return nil }
        let rects = rects(for: selection)
        return rects.isEmpty ? nil : rects.reduce(CGRect.null) { $0.union($1) }
    }

    enum HandleKind { case start, end }

    func handle(at point: CGPoint) -> HandleKind? {
        guard selection != nil else { return nil }
        let toStart = hypot(startHandle.center.x - point.x, startHandle.center.y - point.y)
        let toEnd = hypot(endHandle.center.x - point.x, endHandle.center.y - point.y)
        guard min(toStart, toEnd) < 34 else { return nil }
        return toStart < toEnd ? .start : .end
    }
}

/// 选区两端的小圆点把手。
private final class SelectionHandle: UIView {
    private let isStart: Bool
    private let bar = UIView()
    private let knob = UIView()

    init(isStart: Bool) {
        self.isStart = isStart
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        knob.layer.cornerRadius = 5
        addSubview(bar)
        addSubview(knob)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func tintColorDidChange() {
        super.tintColorDidChange()
        bar.backgroundColor = tintColor
        knob.backgroundColor = tintColor
    }

    func place(at point: CGPoint, height: CGFloat) {
        frame = CGRect(x: point.x - 5, y: point.y - (isStart ? 9 : 0), width: 10, height: height + 9)
        bar.frame = CGRect(x: 4, y: isStart ? 9 : 0, width: 2, height: height)
        knob.frame = CGRect(x: 0, y: isStart ? 0 : height - 1, width: 10, height: 10)
    }
}

/// 页眉与页脚。TXT 直接画进页面，EPUB 用同样的数据显示在标签里。
enum PageCaption {
    static var headerFont: UIFont { .systemFont(ofSize: PageMetrics.captionFontSize) }
    static var footerFont: UIFont { .monospacedDigitSystemFont(ofSize: PageMetrics.captionFontSize, weight: .regular) }

    static func footerText(page: Int, total: Int, progression: Double) -> String {
        "\(page) / \(total)　\(percentText(progression))"
    }

    static func percentText(_ progression: Double) -> String {
        String(format: "%.1f%%", min(1, max(0, progression)) * 100)
    }

    static func draw(header: String?, footer: String, metrics: PageMetrics, theme: ReaderTheme) {
        let left = NSMutableParagraphStyle()
        left.lineBreakMode = .byTruncatingTail
        let right = NSMutableParagraphStyle()
        right.alignment = .right
        let content = metrics.contentRect
        if let header {
            (header as NSString).draw(
                in: CGRect(x: content.minX, y: metrics.headerY, width: content.width * 0.8, height: PageMetrics.captionHeight + 2),
                withAttributes: [.font: headerFont, .foregroundColor: theme.secondary, .paragraphStyle: left]
            )
        }
        (footer as NSString).draw(
            in: CGRect(x: content.minX, y: metrics.footerY, width: content.width, height: PageMetrics.captionHeight + 2),
            withAttributes: [.font: footerFont, .foregroundColor: theme.secondary, .paragraphStyle: right]
        )
    }
}
