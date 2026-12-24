@testable import LuminaReader
import XCTest

final class ImportTests: XCTestCase {
    func testFileNameParsing() {
        func check(_ raw: String, _ title: String, _ author: String?, line: UInt = #line) {
            let result = BookImporter.parseFileName(raw)
            XCTAssertEqual(result.title, title, line: line)
            XCTAssertEqual(result.author, author, line: line)
        }
        check("山海旅人", "山海旅人", nil)
        check("《山海旅人》作者：林一", "山海旅人", "林一")
        check("《山海旅人》（精校版）作者：林一", "山海旅人", "林一")
        check("山海旅人 作者 林一", "山海旅人", "林一")
        check("山海旅人（作者：林一）", "山海旅人", "林一")
        check("The Quiet Sea by A Writer", "The Quiet Sea", "A Writer")
        check("作者", "作者", nil)
        check("Baby Steps", "Baby Steps", nil)
    }

    func testGeneratedCovers() {
        XCTAssertTrue(CoverGenerator.isVertical("山海旅人"))
        XCTAssertFalse(CoverGenerator.isVertical("The Quiet Sea"))
        XCTAssertEqual(CoverGenerator.stableIndex("山海旅人", count: 8), CoverGenerator.stableIndex("山海旅人", count: 8))
        for (title, author) in [("山海旅人", "林一"), ("长安十二时辰外传", nil), ("The Quiet Sea", "A. Writer"), ("一本名字特别特别长的书：以及它的副标题 2026 修订版", "佚名")] as [(String, String?)] {
            let attachment = XCTAttachment(image: CoverGenerator.image(title: title, author: author))
            attachment.name = "cover-\(title)"
            attachment.lifetime = .keepAlways
            add(attachment)
        }
    }

    func testColumnCounts() {
        XCTAssertEqual(BookshelfViewController.columnCount(for: 393), 2)
        XCTAssertEqual(BookshelfViewController.columnCount(for: 320), 2)
        XCTAssertGreaterThanOrEqual(BookshelfViewController.columnCount(for: 820), 4)
    }

    func testProgressText() {
        XCTAssertEqual(BookCoverCell.progressText(nil), "未读")
        XCTAssertEqual(BookCoverCell.progressText(0.001), "已读 1%")
        XCTAssertEqual(BookCoverCell.progressText(0.356), "已读 35%")
        XCTAssertEqual(BookCoverCell.progressText(1), "已读完")
    }
}
