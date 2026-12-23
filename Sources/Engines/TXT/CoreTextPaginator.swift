import CoreText
import UIKit

/// 一行：在本章正文里的区间，以及它在正文区里的位置。
struct TextLine: Hashable, Sendable {
    /// UTF-16 区间。
    var location: Int
    var length: Int
    var x: CGFloat
    var top: CGFloat
    /// 可用宽度（首行已扣除缩进）。
    var width: CGFloat
    /// 段落最后一行不两端对齐。
    var endsParagraph: Bool

    var end: Int { location + length }
}

struct TextPage: Hashable, Sendable {
    var lines: [TextLine]
    var showsTitle: Bool
    var location: Int
    var length: Int

    var end: Int { location + length }
}

/// 章节扉页：上方留白 + 序号 + 大号标题 + 细线。
struct TitleBlock {
    struct Line {
        var line: CTLine
        var baseline: CGFloat
        var isLabel: Bool
    }

    var lines: [Line]
    var ruleY: CGFloat
    var bottom: CGFloat
}

/// 排好版的一章。
final class ChapterLayout: @unchecked Sendable {
    let title: String
    let text: NSString
    let attributed: NSAttributedString
    let pages: [TextPage]
    let titleBlock: TitleBlock
    let lineHeight: CGFloat
    let ascent: CGFloat
    let descent: CGFloat
    let fontSize: CGFloat

    fileprivate init(
        title: String, attributed: NSAttributedString, pages: [TextPage], titleBlock: TitleBlock,
        lineHeight: CGFloat, ascent: CGFloat, descent: CGFloat, fontSize: CGFloat
    ) {
        self.title = title
        text = attributed.string as NSString
        self.attributed = attributed
        self.pages = pages
        self.titleBlock = titleBlock
        self.lineHeight = lineHeight
        self.ascent = ascent
        self.descent = descent
        self.fontSize = fontSize
    }

    func pageIndex(containing offset: Int) -> Int {
        var low = 0
        var high = pages.count - 1
        while low < high {
            let middle = (low + high + 1) / 2
            if pages[middle].location <= offset { low = middle } else { high = middle - 1 }
        }
        return low
    }
}

/// CoreText 分页器。每章一次排完，得到每页每行的区间；真正画字时才生成 `CTLine`。
enum CoreTextPaginator {
    /// 不能出现在行首的标点。
    static let lineStartProhibited = Set("，。！？；：、）》」』】”’〉〕…—～·,.!?;:)]}%".utf16)
    /// 不能留在行尾的标点。
    static let lineEndProhibited = Set("（《「『【“‘〈〔([{".utf16)

    static func layout(chapter: TXTChapterText, font: UIFont, typography: TypographyConfig, contentSize: CGSize) -> ChapterLayout {
        let attributed = attributedBody(chapter.body, font: font)
        let framesetter = CTFramesetterCreateWithAttributedString(attributed)
        let typesetter = CTFramesetterGetTypesetter(framesetter)
        let titleBlock = makeTitleBlock(chapter.title, font: font, contentSize: contentSize)
        let ascent = font.ascender
        let descent = -font.descender
        let lineHeight = typography.lineHeight
        let halfLeading = max(0, (lineHeight - ascent - descent) / 2)

        let text = attributed.string as NSString
        var pages: [TextPage] = []
        var lines: [TextLine] = []
        var showsTitle = true
        var y = titleBlock.bottom

        func flush() {
            let location = lines.first?.location ?? pages.last?.end ?? 0
            let end = lines.last?.end ?? location
            pages.append(TextPage(lines: lines, showsTitle: showsTitle, location: location, length: end - location))
            lines.removeAll(keepingCapacity: true)
            showsTitle = false
            y = 0
        }

        var paragraphStart = 0
        while paragraphStart < text.length {
            let newline = text.range(of: "\n", options: .literal, range: NSRange(location: paragraphStart, length: text.length - paragraphStart))
            let paragraphEnd = newline.location == NSNotFound ? text.length : newline.location
            var start = paragraphStart
            while start < paragraphEnd {
                let isFirstLine = start == paragraphStart
                let indent = isFirstLine ? min(typography.firstLineIndent, contentSize.width / 3) : 0
                let width = contentSize.width - indent
                let end = breakLine(typesetter, text: text, start: start, limit: paragraphEnd, width: width, fontSize: font.pointSize)
                // 行距的下半部分允许伸出底边，避免白白浪费一行。
                if y + lineHeight - halfLeading > contentSize.height, !(lines.isEmpty && !showsTitle) { flush() }
                lines.append(TextLine(
                    location: start, length: end - start, x: indent, top: y, width: width, endsParagraph: end >= paragraphEnd
                ))
                y += lineHeight
                start = end
            }
            y += typography.paragraphSpacing
            paragraphStart = paragraphEnd + 1
        }
        if !lines.isEmpty || pages.isEmpty { flush() }

        return ChapterLayout(
            title: chapter.title, attributed: attributed, pages: pages, titleBlock: titleBlock,
            lineHeight: lineHeight, ascent: ascent, descent: descent, fontSize: font.pointSize
        )
    }

    // MARK: 断行

    /// 先让 CoreText 给出断点，再按避头尾规则微调。
    static func breakLine(
        _ typesetter: CTTypesetter, text: NSString, start: Int, limit: Int, width: CGFloat, fontSize: CGFloat
    ) -> Int {
        let suggested = CTTypesetterSuggestLineBreak(typesetter, start, Double(width))
        var end = min(limit, start + max(1, suggested))
        guard end < limit else { return limit }

        // 1. 下一行行首是禁则标点：只超出一点点就压进本行（两端对齐时会把字距略微收紧）。
        var squeezed = end
        while squeezed < limit, lineStartProhibited.contains(text.character(at: squeezed)), squeezed - end < 2 { squeezed += 1 }
        if squeezed > end, squeezed == limit || !lineStartProhibited.contains(text.character(at: squeezed)) {
            let line = CTTypesetterCreateLine(typesetter, CFRange(location: start, length: squeezed - start))
            let overflow = CTLineGetTypographicBounds(line, nil, nil, nil) - Double(width)
            if overflow <= Double(fontSize) * 0.55 { return squeezed }
        }

        // 2. 否则把行尾的字带到下一行，直到行首、行尾都合规。
        var candidate = end
        var steps = 0
        while candidate > start + 1, steps < 4 {
            let next = text.character(at: candidate)
            let last = text.character(at: candidate - 1)
            let splitsPair = UTF16.isTrailSurrogate(next)
            if !splitsPair, !lineStartProhibited.contains(next), !lineEndProhibited.contains(last) { break }
            candidate -= 1
            steps += 1
        }
        if candidate > start + 1, steps < 4 { end = candidate }
        return end
    }

    // MARK: 正文属性（标点挤压）

    static func attributedBody(_ body: String, font: UIFont) -> NSAttributedString {
        let result = NSMutableAttributedString(string: body, attributes: [
            .font: font,
            // 颜色在绘制时由画布决定，换主题不必重新排版。
            NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true,
        ])
        let metrics = PunctuationMetrics.metrics(for: font)
        let text = body as NSString
        let length = text.length
        guard length > 1 else { return result }
        var buffer = [unichar](repeating: 0, count: length)
        text.getCharacters(&buffer, range: NSRange(location: 0, length: length))
        result.beginEditing()
        for index in 0 ..< length - 1 where buffer[index] >= 0x2018 {
            if let kern = metrics.kern(between: buffer[index], and: buffer[index + 1]) {
                result.addAttribute(.kern, value: kern, range: NSRange(location: index, length: 1))
            }
        }
        result.endEditing()
        return result
    }

    // MARK: 扉页

    /// “第十二章 山雨欲来” 拆成小号的序号与大号的标题。
    static func splitTitle(_ title: String) -> (label: String?, name: String) {
        guard let space = title.firstIndex(of: " ") else { return (nil, title) }
        let head = String(title[..<space])
        let tail = title[title.index(after: space)...].trimmingCharacters(in: .whitespaces)
        guard head.hasPrefix("第"), head.count <= 10, !tail.isEmpty, "章节節回卷集部篇".contains(head.last!) else { return (nil, title) }
        return (head, tail)
    }

    static func makeTitleBlock(_ title: String, font: UIFont, contentSize: CGSize) -> TitleBlock {
        let parts = splitTitle(title)
        var y = (contentSize.height * 0.18).rounded()
        var lines: [TitleBlock.Line] = []
        let color = NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String)
        if let label = parts.label {
            let labelFont = font.withSize(font.pointSize * 0.82)
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: label, attributes: [
                .font: labelFont, color: true, .kern: labelFont.pointSize * 0.12,
            ]))
            lines.append(.init(line: line, baseline: y + labelFont.ascender, isLabel: true))
            y += labelFont.pointSize * 1.9
        }
        let titleFont = font.emphasized.withSize(font.pointSize * 1.5)
        let attributed = NSAttributedString(string: parts.name, attributes: [.font: titleFont, color: true])
        let typesetter = CTTypesetterCreateWithAttributedString(attributed)
        var start = 0
        while start < attributed.length, lines.count < 6 {
            let count = max(1, CTTypesetterSuggestLineBreak(typesetter, start, Double(contentSize.width)))
            let line = CTTypesetterCreateLine(typesetter, CFRange(location: start, length: count))
            lines.append(.init(line: line, baseline: y + titleFont.ascender, isLabel: false))
            y += titleFont.pointSize * 1.45
            start += count
        }
        y += font.pointSize * 0.8
        let ruleY = y.rounded() + 0.25
        y += font.pointSize * 1.5
        return TitleBlock(lines: lines, ruleY: ruleY, bottom: y.rounded())
    }
}

extension UIFont {
    /// 同族的粗体；没有就保持原样。
    var emphasized: UIFont {
        let known = ["PingFangSC-Regular": "PingFangSC-Semibold", "STSongti-SC-Regular": "STSongti-SC-Bold", "STKaitiSC-Regular": "STKaitiSC-Bold"]
        if let name = known[fontName], let bold = UIFont(name: name, size: pointSize) { return bold }
        guard let descriptor = fontDescriptor.withSymbolicTraits(.traitBold) else { return self }
        return UIFont(descriptor: descriptor, size: pointSize)
    }
}

/// 量出全角标点两侧的空白，据此决定连续标点之间该收紧多少。
final class PunctuationMetrics: @unchecked Sendable {
    /// 空白在右边的标点。
    static let closing = Set("，。、；：！？）》」』】”’〉〕".utf16)
    /// 空白在左边的标点。
    static let opening = Set("（《「『【“‘〈〔".utf16)
    static let maxSqueeze: CGFloat = 0.42

    private struct Blank {
        var left: CGFloat
        var right: CGFloat
    }

    private let blanks: [unichar: Blank]
    private let fontSize: CGFloat

    private static let cache = NSCache<NSString, PunctuationMetrics>()

    static func metrics(for font: UIFont) -> PunctuationMetrics {
        let key = "\(font.fontName)-\(font.pointSize)" as NSString
        if let cached = cache.object(forKey: key) { return cached }
        let metrics = PunctuationMetrics(font: font)
        cache.setObject(metrics, forKey: key)
        return metrics
    }

    private init(font: UIFont) {
        fontSize = font.pointSize
        var blanks: [unichar: Blank] = [:]
        for unit in Self.closing.union(Self.opening) {
            let string = String(utf16CodeUnits: [unit], count: 1)
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: string, attributes: [.font: font]))
            let advance = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
            // 有的字体把引号做成半角，本来就不空，不能再压。
            guard advance >= font.pointSize * 0.8 else { continue }
            let box = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
            guard box.width > 0 else { continue }
            blanks[unit] = Blank(left: max(0, box.minX), right: max(0, advance - box.maxX))
        }
        self.blanks = blanks
    }

    /// 返回负的字距；不需要挤压时返回 nil。
    func kern(between first: unichar, and second: unichar) -> CGFloat? {
        guard let left = blanks[first], let right = blanks[second] else { return nil }
        // “开引号 + 句号”这类组合不存在挤压问题。
        if Self.opening.contains(first), Self.closing.contains(second) { return nil }
        let gap = left.right + right.left
        let squeeze = min(fontSize * Self.maxSqueeze, gap - fontSize * 0.08)
        return squeeze > fontSize * 0.05 ? -squeeze : nil
    }
}

/// 最近用过的章节排版结果。键是 `(章节, 版面尺寸, 字体参数)`。
final class ChapterLayoutCache: @unchecked Sendable {
    struct Key: Hashable, Sendable {
        var chapterIndex: Int
        var contentSize: CGSize
        var typography: TypographyConfig

        func hash(into hasher: inout Hasher) {
            hasher.combine(chapterIndex)
            hasher.combine(contentSize.width)
            hasher.combine(contentSize.height)
            hasher.combine(typography.fontID)
            hasher.combine(typography.fontSize)
            hasher.combine(typography.lineHeightMultiple)
        }

        static func == (lhs: Key, rhs: Key) -> Bool {
            lhs.chapterIndex == rhs.chapterIndex && lhs.contentSize == rhs.contentSize
                && lhs.typography.fontID == rhs.typography.fontID
                && lhs.typography.fontSize == rhs.typography.fontSize
                && lhs.typography.lineHeightMultiple == rhs.typography.lineHeightMultiple
        }
    }

    private let capacity: Int
    private let lock = NSLock()
    private var values: [Key: ChapterLayout] = [:]
    /// 越靠后越新。
    private var order: [Key] = []

    init(capacity: Int = 7) { self.capacity = capacity }

    subscript(key: Key) -> ChapterLayout? {
        get {
            lock.lock()
            defer { lock.unlock() }
            guard let value = values[key] else { return nil }
            touch(key)
            return value
        }
        set {
            lock.lock()
            defer { lock.unlock() }
            values[key] = newValue
            order.removeAll { $0 == key }
            guard newValue != nil else { return }
            order.append(key)
            while order.count > capacity { values[order.removeFirst()] = nil }
        }
    }

    var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return values.count
    }

    func removeAll() {
        lock.lock()
        defer { lock.unlock() }
        values.removeAll()
        order.removeAll()
    }

    private func touch(_ key: Key) {
        order.removeAll { $0 == key }
        order.append(key)
    }
}
