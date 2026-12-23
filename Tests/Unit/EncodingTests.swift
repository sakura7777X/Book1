@testable import LuminaReader
import XCTest

final class EncodingTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: directory) }

    private let simplified = "第一章 风起\n　　清晨的雾还没有散，他说：“我们走吧。”这个时候，大家都在等着看会发生什么事情。\n"
    private let traditional = "第一章 風起\n　　清晨的霧還沒有散，他說：「我們走吧。」這個時候，大家都在等著看會發生什麼事情。\n"
    private let japanese = "第一章 風\n　朝の霧はまだ晴れていない。彼は「行こう」と言った。みんなが何が起こるのかを待っていた。\n"

    private func detect(_ text: String, _ encoding: TextEncoding, repeats: Int = 40) throws -> TextEncoding {
        let data = try XCTUnwrap(String(repeating: text, count: repeats).data(using: encoding.stringEncoding))
        return EncodingDetector.detect(data).encoding
    }

    func testDetectsEachEncoding() throws {
        XCTAssertEqual(try detect(simplified, .utf8), .utf8)
        XCTAssertEqual(try detect(simplified, .gb18030), .gb18030)
        XCTAssertEqual(try detect(traditional, .big5), .big5)
        XCTAssertEqual(try detect(japanese, .shiftJIS), .shiftJIS)
        XCTAssertEqual(try detect(simplified, .utf16LE), .utf16LE)
        XCTAssertEqual(try detect(simplified, .utf16BE), .utf16BE)
        XCTAssertEqual(try detect("Plain ASCII text.\n", .utf8), .utf8)
        XCTAssertEqual(try detect("Plain ASCII text.\n", .utf16BE), .utf16BE)
        XCTAssertEqual(try detect("Plain ASCII text.\n", .utf16LE), .utf16LE)
        XCTAssertEqual(try detect(simplified + "\0", .utf8), .utf8)
        XCTAssertEqual(try detect(simplified + "\0", .gb18030), .gb18030)
    }

    func testDetectsWhenSampleCutsACharacter() throws {
        // 大于 64KB，采样末尾必然可能切到半个字。
        for encoding in [TextEncoding.utf8, .gb18030, .big5] {
            let text = encoding == .big5 ? traditional : simplified
            for padding in 0 ..< 3 {
                XCTAssertEqual(try detect(String(repeating: "a", count: padding) + text, encoding, repeats: 900), encoding)
            }
        }
    }

    func testDetectsLongTextWithoutNewlines() throws {
        let line = simplified.replacingOccurrences(of: "\n", with: "")
        XCTAssertEqual(try detect(line, .gb18030, repeats: 900), .gb18030)
    }

    func testBOMs() {
        XCTAssertEqual(EncodingDetector.detect(Data([0xEF, 0xBB, 0xBF, 0x41])), .init(encoding: .utf8, bomLength: 3))
        XCTAssertEqual(EncodingDetector.detect(Data([0xFF, 0xFE, 0x41, 0x00])), .init(encoding: .utf16LE, bomLength: 2))
        XCTAssertEqual(EncodingDetector.detect(Data([0xFE, 0xFF, 0x00, 0x41])), .init(encoding: .utf16BE, bomLength: 2))
    }

    private func normalize(_ data: Data) throws -> (String, TextNormalizer.Result) {
        let source = directory.appendingPathComponent("source.txt")
        let target = directory.appendingPathComponent("target.txt")
        try data.write(to: source)
        let result = try TextNormalizer.normalize(source: source, destination: target)
        return (try String(contentsOf: target, encoding: .utf8), result)
    }

    func testRoundTripAcrossBlocks() throws {
        // 约 3MB，跨越多个转换块，任何一个字都不能丢或变。
        let text = SampleText.novel(minimumUTF8Bytes: 3_000_000)
        for encoding in [TextEncoding.gb18030, .utf16LE] {
            let data = try XCTUnwrap(text.data(using: encoding.stringEncoding))
            let (output, result) = try normalize(data)
            XCTAssertEqual(result.encoding, encoding)
            XCTAssertTrue(output == text, "\(encoding) 转换后内容不一致")
        }
    }

    func testLineEndingsAndBOMAreCleaned() throws {
        let (output, result) = try normalize(Data([0xEF, 0xBB, 0xBF]) + Data("甲\r\n乙\r丙\n丁\0".utf8))
        XCTAssertEqual(output, "甲\n乙\n丙\n丁")
        XCTAssertTrue(result.converted)
    }

    func testCleanUTF8IsCopiedUntouched() throws {
        let (output, result) = try normalize(Data(simplified.utf8))
        XCTAssertEqual(output, simplified)
        XCTAssertFalse(result.converted)
    }

    func testBadBytesOnlyDamageThemselves() throws {
        var data = try XCTUnwrap(String(repeating: simplified, count: 30).data(using: TextEncoding.gb18030.stringEncoding))
        data.insert(0xFF, at: data.firstIndex(of: 0x0A)! + 1)
        let (output, result) = try normalize(data)
        XCTAssertEqual(result.encoding, .gb18030)
        XCTAssertEqual(output.replacingOccurrences(of: "\u{FFFD}", with: ""), String(repeating: simplified, count: 30))
    }
}
