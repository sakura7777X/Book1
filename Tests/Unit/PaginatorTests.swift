import CoreText
@testable import LuminaReader
import XCTest

final class PaginatorTests: XCTestCase {
    private let typography = TypographyConfig()
    private var font: UIFont { UIFont(name: "PingFangSC-Regular", size: typography.fontSize)! }
    private let size = CGSize(width: 345, height: 640)

    private func layout(_ body: String, title: String = "第一章 风起", size: CGSize? = nil) -> ChapterLayout {
        CoreTextPaginator.layout(
            chapter: TXTChapterText(title: title, body: body), font: font, typography: typography, contentSize: size ?? self.size
        )
    }

    private var body: String {
        (0 ..< 60).map { SampleText.paragraph($0) }.joined(separator: "\n")
    }

    func testEveryCharacterAppearsExactlyOnce() {
        let layout = layout(body)
        XCTAssertGreaterThan(layout.pages.count, 5)
        var covered = IndexSet()
        for line in layout.pages.flatMap(\.lines) {
            XCTAssertFalse(covered.intersects(integersIn: line.location ..< line.end))
            covered.insert(integersIn: line.location ..< line.end)
        }
        let text = layout.text
        for index in 0 ..< text.length where !covered.contains(index) {
            XCTAssertEqual(text.character(at: index), 0x0A, "第 \(index) 个字没有排进任何一行")
        }
    }

    func testLinesStayInsidePage() {
        for size in [CGSize(width: 345, height: 640), CGSize(width: 640, height: 900), CGSize(width: 700, height: 250)] {
            let layout = layout(body, size: size)
            for page in layout.pages {
                for line in page.lines {
                    XCTAssertGreaterThanOrEqual(line.top, 0)
                    let glyphBottom = line.top + (layout.lineHeight + layout.ascent + layout.descent) / 2
                    XCTAssertLessThanOrEqual(glyphBottom, size.height + 1)
                    XCTAssertLessThanOrEqual(line.x + line.width, size.width + 0.01)
                }
            }
        }
    }

    func testKinsoku() {
        let layout = layout(body)
        let text = layout.text
        var checked = 0
        for line in layout.pages.flatMap(\.lines) {
            let isParagraphStart = line.location == 0 || text.character(at: line.location - 1) == 0x0A
            if !isParagraphStart {
                XCTAssertFalse(CoreTextPaginator.lineStartProhibited.contains(text.character(at: line.location)), "行首出现禁则标点")
                checked += 1
            }
            if !line.endsParagraph {
                XCTAssertFalse(CoreTextPaginator.lineEndProhibited.contains(text.character(at: line.end - 1)), "行尾出现开引号或开括号")
            }
        }
        XCTAssertGreaterThan(checked, 100)
    }

    func testFirstPageReservesTitleSpace() {
        let layout = layout(body)
        XCTAssertTrue(layout.pages[0].showsTitle)
        XCTAssertFalse(layout.pages[1].showsTitle)
        XCTAssertGreaterThanOrEqual(layout.titleBlock.lines[0].baseline, size.height * 0.18)
        XCTAssertGreaterThan(layout.pages[0].lines[0].top, size.height * 0.18)
        XCTAssertEqual(layout.pages[1].lines[0].top, 0)
    }

    func testIndentAndSpacing() {
        let layout = layout("第一段。\n第二段。")
        let lines = layout.pages[0].lines
        XCTAssertEqual(lines[0].x, typography.fontSize * 2)
        XCTAssertEqual(lines[1].top - lines[0].top, typography.lineHeight + typography.fontSize * 0.65, accuracy: 0.01)
    }

    func testPunctuationSqueeze() throws {
        let attributed = CoreTextPaginator.attributedBody("他说：“走吧。”（笑），好。", font: font)
        let text = attributed.string as NSString
        func kern(_ needle: String) -> CGFloat? {
            attributed.attribute(.kern, at: text.range(of: needle).location, effectiveRange: nil) as? CGFloat
        }
        for pair in ["）"] {
            let value = try XCTUnwrap(kern(pair), pair)
            XCTAssertLessThan(value, -typography.fontSize * 0.2)
            XCTAssertGreaterThanOrEqual(value, -typography.fontSize * 0.45)
        }
        XCTAssertNil(kern("说"))
        XCTAssertNil(attributed.attribute(.kern, at: text.length - 1, effectiveRange: nil))
        let plain = NSAttributedString(string: attributed.string, attributes: [.font: font])
        let width = { (value: NSAttributedString) in CTLineGetTypographicBounds(CTLineCreateWithAttributedString(value), nil, nil, nil) }
        XCTAssertLessThan(width(attributed), width(plain) - Double(typography.fontSize) * 0.4)
    }

    func testEmptyChapterStillHasOnePage() {
        let layout = layout("", title: "第二卷 北境")
        XCTAssertEqual(layout.pages.count, 1)
        XCTAssertTrue(layout.pages[0].lines.isEmpty)
    }

    func testPageLookup() {
        let layout = layout(body)
        for (index, page) in layout.pages.enumerated() {
            XCTAssertEqual(layout.pageIndex(containing: page.location), index)
            XCTAssertEqual(layout.pageIndex(containing: page.end - 1), index)
        }
    }

    /// 换字号再换回来，同一段文字仍在当前页。
    func testAnchorSurvivesFontChanges() {
        let anchor = 1234
        for size in [14, 18.5, 22, 28] as [CGFloat] {
            var config = typography
            config.fontSize = size
            let layout = CoreTextPaginator.layout(
                chapter: TXTChapterText(title: "一", body: body), font: font.withSize(size), typography: config, contentSize: self.size
            )
            let page = layout.pages[layout.pageIndex(containing: anchor)]
            XCTAssertTrue((page.location ..< page.end + 1).contains(anchor))
        }
    }

    func testTitleSplitting() {
        XCTAssertEqual(CoreTextPaginator.splitTitle("第十二章 山雨欲来").label, "第十二章")
        XCTAssertEqual(CoreTextPaginator.splitTitle("第十二章 山雨欲来").name, "山雨欲来")
        XCTAssertNil(CoreTextPaginator.splitTitle("楔子").label)
        XCTAssertNil(CoreTextPaginator.splitTitle("第 3 节").label)
    }

    func testCacheEvictsOldest() {
        let cache = ChapterLayoutCache(capacity: 3)
        let layout = layout("短。")
        func key(_ index: Int) -> ChapterLayoutCache.Key { .init(chapterIndex: index, contentSize: size, typography: typography) }
        for index in 0 ..< 3 { cache[key(index)] = layout }
        _ = cache[key(0)]
        cache[key(3)] = layout
        XCTAssertNotNil(cache[key(0)])
        XCTAssertNil(cache[key(1)])
        XCTAssertEqual(cache.count, 3)
        var other = key(0)
        other.typography.fontSize = 20
        XCTAssertNil(cache[other])
    }

    func testTapZones() {
        XCTAssertEqual(TapZone.zone(for: 27, width: 100), .previous)
        XCTAssertEqual(TapZone.zone(for: 29, width: 100), .menu)
        XCTAssertEqual(TapZone.zone(for: 71, width: 100), .menu)
        XCTAssertEqual(TapZone.zone(for: 73, width: 100), .next)
    }

    func testIPadColumnIsLimited() {
        let metrics = PageMetrics(pageSize: CGSize(width: 1024, height: 1366), safeArea: .init(top: 24, left: 0, bottom: 20, right: 0), horizontalMargin: 24)
        XCTAssertEqual(metrics.contentRect.width, 640)
        let characters = metrics.contentRect.width / typography.fontSize
        XCTAssertTrue((30 ... 36).contains(characters))
    }
}
