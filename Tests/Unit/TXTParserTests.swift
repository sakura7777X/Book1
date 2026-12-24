@testable import LuminaReader
import XCTest

final class TXTParserTests: XCTestCase {
    private func parse(_ text: String) -> [Chapter] {
        Array(text.utf8).withUnsafeBytes { TXTParser().parse($0, bookId: "b") }.chapters
    }

    func testRecognizesHeadings() {
        for title in [
            "第一章", "第一章 风起", "第1章：开端", "第１２章　全角数字", "第三千零二十一回 大结局", "第十二节　夜雨", "第二卷 北境", "第5集", "第一部 山海",
            "第一章风起云涌", "第十章你是谁？", "Chapter 1", "CHAPTER 23 The Sea", "Chapter IV", "序章", "楔子", "番外一 旧事", "番外：旧事", "尾声", "后记",
            "正文 第一章 风起", "【第一章】风起", "卷一 初见", "Prologue",
        ] {
            XCTAssertTrue(TXTParser.isHeading(title), title)
        }
    }

    func testRejectsOrdinarySentences() {
        for line in [
            "第一部分是关于历史的内容。", "第三回合，他终于站了起来。", "第二节课下课了", "第一章的内容我已经看完了。", "第一集团军已经出发", "第三部队伍",
            "序幕拉开了，众人都看向台上。", "尾声音量很小", "前言不搭后语", "他翻到第一章。", "Chapters are long", "番外的故事",
            "第一章 " + String(repeating: "很长", count: 30),
        ] {
            XCTAssertFalse(TXTParser.isHeading(line), line)
        }
    }

    func testChaptersCoverWholeFileWithoutGaps() {
        let text = "书名：山海\n作者：林一\n\n" + SampleText.novel(chapters: 12)
        let chapters = parse(text)
        XCTAssertEqual(chapters.count, 13)
        XCTAssertEqual(chapters[0].title, "开篇")
        XCTAssertEqual(chapters[1].title, "第1章 山海之间其1")
        XCTAssertEqual(chapters.map(\.chapterIndex), Array(0 ..< 13))
        var cursor = 0
        for chapter in chapters {
            XCTAssertEqual(chapter.byteOffset, cursor)
            cursor += chapter.byteLength
        }
        XCTAssertEqual(cursor, text.utf8.count)
        XCTAssertTrue(TXTDocument.isValid(chapters, fileLength: text.utf8.count))
    }

    func testBlankPrefaceMergesIntoFirstChapter() {
        let chapters = parse("\n\n　　\n第一章 风起\n正文。\n")
        XCTAssertEqual(chapters.map(\.title), ["第一章 风起"])
        XCTAssertEqual(chapters[0].byteOffset, 0)
    }

    func testListedContentsBecomeOneChapter() {
        let list = (1 ... 20).map { "第\($0)章 山海之间其\($0)" }.joined(separator: "\n") + "\n\n"
        let chapters = parse(list + SampleText.novel(chapters: 20))
        // 目录的最后一行与正文第 1 章都没有正文相隔，整段并作“目录”。
        XCTAssertEqual(chapters.first?.title, "目录")
        XCTAssertEqual(chapters.count, 21)
        XCTAssertEqual(chapters[1].title, "第1章 山海之间其1")
    }

    func testFallsBackToFixedSections() {
        let text = (0 ..< 900).map { SampleText.paragraph($0) }.joined(separator: "\n")
        let chapters = parse(text)
        XCTAssertEqual(chapters[0].title, "第 1 节")
        XCTAssertGreaterThan(chapters.count, 5)
        for chapter in chapters { XCTAssertLessThanOrEqual(chapter.byteLength, 23_000) }
        XCTAssertEqual(chapters.map(\.byteLength).reduce(0, +), text.utf8.count)
    }

    func testSplitNeverCutsACharacter() throws {
        let text = String(repeating: "没有换行的一整块文字", count: 20_000)
        let bytes = Array(text.utf8)
        for chapter in parse(text) {
            XCTAssertNotNil(String(bytes: bytes[chapter.byteOffset ..< chapter.byteOffset + chapter.byteLength], encoding: .utf8))
        }
    }

    func testOversizedChapterIsSplit() {
        let chapters = parse("第一章 长\n" + SampleText.chapterBody(1, paragraphs: 1200) + "\n第二章 短\n内容\n")
        XCTAssertEqual(chapters[0].title, "第一章 长")
        XCTAssertEqual(chapters[1].title, "第一章 长（2）")
        XCTAssertEqual(chapters.last?.title, "第二章 短")
        XCTAssertLessThanOrEqual(chapters.map(\.byteLength).max()!, TXTParser.maxChapterBytes * 3 / 2)
    }

    func testEmptyFile() {
        XCTAssertEqual(parse("").count, 1)
        XCTAssertEqual(parse("\n\n").count, 1)
    }

    func testChapterTextIsCleaned() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).txt")
        defer { try? FileManager.default.removeItem(at: url) }
        try "第一章　风起\n\n　　甲。  \n\n\n\t乙。\n第二章 雨落\n丙。".write(to: url, atomically: true, encoding: .utf8)
        let result = try TXTParser().parse(fileAt: url, bookId: "b")
        let document = try TXTDocument(url: url, chapters: result.chapters)
        XCTAssertEqual(document.text(ofChapter: 0).title, "第一章 风起")
        XCTAssertEqual(document.text(ofChapter: 0).body, "甲。\n乙。")
        XCTAssertEqual(document.text(ofChapter: 1).body, "丙。")
        XCTAssertEqual(result.wordCount, 6 + 2 + 2 + 5 + 2) // 标题里的全角空格也算一个字符

        // 进度与位置互换。
        for index in 0 ..< 2 {
            let value = document.progression(chapter: index, fraction: 0)
            XCTAssertEqual(document.locate(progression: value + 1e-6).chapter, index)
        }
        XCTAssertEqual(document.locate(progression: 1).chapter, 1)
        XCTAssertEqual(document.locate(progression: -1).chapter, 0)
    }
}
