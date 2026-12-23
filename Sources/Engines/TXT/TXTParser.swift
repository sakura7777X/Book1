import Foundation

struct TXTParseResult: Sendable {
    var chapters: [Chapter]
    var wordCount: Int
}

/// TXT 解析接口。以后若要换成 Rust 实现，只需另写一个遵守它的类型。
protocol TXTParserProtocol: Sendable {
    /// `url` 必须是 UTF-8 文件；返回的字节区间首尾相接，覆盖整个文件。
    func parse(fileAt url: URL, bookId: String) throws -> TXTParseResult
}

/// 纯 Swift 实现：`mmap` 映射文件，只扫描一遍字节，遇到像标题的短行才转成字符串做正则判断。
struct TXTParser: TXTParserProtocol {
    /// 没有识别出任何章节时，每段的目标字节数。
    static let autoSectionBytes = 15_000
    /// 单章过大时继续切开，保证排版始终很快。
    static let maxChapterBytes = 90_000
    /// 标题最长字符数。
    static let maxTitleLength = 45

    private struct Heading {
        var title: String
        var offset: Int
        /// 从标题行末尾到下一个标题之间，非空白的字节数。
        var bodyBytes = 0
    }

    func parse(fileAt url: URL, bookId: String) throws -> TXTParseResult {
        let data = try Data(contentsOf: url, options: .alwaysMapped)
        return data.withUnsafeBytes { parse($0, bookId: bookId) }
    }

    func parse(_ bytes: UnsafeRawBufferPointer, bookId: String) -> TXTParseResult {
        let count = bytes.count
        guard count > 0, let base = bytes.baseAddress else {
            return TXTParseResult(chapters: [Chapter(bookId: bookId, chapterIndex: 0, title: "正文", byteOffset: 0, byteLength: 0)], wordCount: 0)
        }

        var headings: [Heading] = []
        var prefaceBytes = 0
        var wordCount = 0
        var lineStart = 0
        while lineStart < count {
            let found = memchr(base + lineStart, 0x0A, count - lineStart)
            let lineEnd = found.map { base.distance(to: UnsafeRawPointer($0)) } ?? count
            let line = Self.trim(bytes, lineStart, lineEnd)
            if line.start < line.end {
                wordCount += Self.countCharacters(bytes, line.start, line.end)
                if let title = Self.heading(bytes, line.start, line.end) {
                    headings.append(Heading(title: title, offset: lineStart))
                } else if headings.isEmpty {
                    prefaceBytes += line.end - line.start
                } else {
                    headings[headings.count - 1].bodyBytes += line.end - line.start
                }
            }
            lineStart = lineEnd + 1
        }

        headings = Self.dropListedContents(headings)
        guard !headings.isEmpty else {
            return TXTParseResult(chapters: autoSections(bytes, bookId: bookId), wordCount: wordCount)
        }

        var chapters: [Chapter] = []
        func add(_ title: String, _ start: Int, _ end: Int) {
            for (index, range) in Self.split(bytes, start, end, limit: Self.maxChapterBytes).enumerated() {
                chapters.append(Chapter(
                    bookId: bookId, chapterIndex: chapters.count,
                    title: index == 0 ? title : "\(title)（\(index + 1)）",
                    byteOffset: range.lowerBound, byteLength: range.count
                ))
            }
        }
        // 第一个标题之前的文字（书名、简介等）单独成章；全是空白就并入第一章。
        var first = headings[0].offset
        if prefaceBytes > 0 { add("开篇", 0, first) } else { first = 0 }
        for (index, heading) in headings.enumerated() {
            let start = index == 0 ? first : heading.offset
            let end = index + 1 < headings.count ? headings[index + 1].offset : count
            add(heading.title, start, end)
        }
        return TXTParseResult(chapters: chapters, wordCount: wordCount)
    }

    // MARK: 标题识别

    private static let numerals = "零〇一二两三四五六七八九十百千万0-9０-９"
    private static let numbered = try! NSRegularExpression(
        pattern: "^(?:正文\\s*)?[【〖\\[]?\\s*第\\s*[\(numerals)]+\\s*([章节節回卷集部篇])(.*)$"
    )
    private static let volume = try! NSRegularExpression(pattern: "^卷[\(numerals)]+(?:[\\s　:：、.．·—\\-].*)?$")
    private static let english = try! NSRegularExpression(
        pattern: "^(?:chapter|part|book)\\s+(?:\\d+|[ivxlc]+)\\b.*$|^(?:prologue|epilogue)\\b.{0,30}$", options: .caseInsensitive
    )
    private static let named = try! NSRegularExpression(
        pattern: "^(?:正文\\s*)?[【〖\\[]?(?:序章|序幕|序言|自序|序|楔子|引子|引言|前言|番外篇?|尾声|尾聲|后记|後記|终章|終章|大结局|大結局|完本感言)[】〗\\]]?"
            + "(?:$|[\\s　:：、.．·—\\-（(].*$|[\(numerals)]+.*$)"
    )
    /// 这些字紧跟在“第一部”“第三回”后面时，多半是普通句子（第一部分、第三回合……）。
    private static let continuations: [Character: Set<Character>] = [
        "章": Set("的是里裡中末就和与與，。、；"),
        "节": Set("的是里中末就和与课目点，。、；"),
        "節": Set("的是裡中末就和與課目點，。、；"),
        "回": Set("的是里裡就和与與合到来來头頭见見，。、；"),
        "卷": Set("的是里裡中末就和与與轴軸子，。、；"),
        "集": Set("的是里裡中就和与與团團合体體，。、；"),
        "部": Set("的是里裡中就和与與分队隊门門电電长長署落曲作，。、；"),
        "篇": Set("的是里裡中末就和与與文章幅日，。、；"),
    ]
    private static let separators = Set<Character>(" \u{3000}\t:：、.．·—-】〗](（《「『“")

    static func isHeading(_ line: String) -> Bool {
        guard line.count <= maxTitleLength else { return false }
        let range = NSRange(line.startIndex..., in: line)
        if let match = numbered.firstMatch(in: line, range: range),
           let unitRange = Range(match.range(at: 1), in: line), let unit = line[unitRange].first,
           let restRange = Range(match.range(at: 2), in: line) {
            let rest = line[restRange]
            guard let next = rest.first else { return true }
            if separators.contains(next) { return true }
            if continuations[unit]?.contains(next) == true { return false }
            let sentence = rest.contains { "，。；,;".contains($0) }
            return unit == "章" ? !(sentence && rest.count > 12) : !sentence && rest.count <= 16
        }
        return [volume, english, named].contains { $0.firstMatch(in: line, range: range) != nil }
    }

    /// 只有首字符可疑的短行才值得转成字符串。
    private static func heading(_ bytes: UnsafeRawBufferPointer, _ start: Int, _ end: Int) -> String? {
        guard end - start <= maxTitleLength * 4 else { return nil }
        let first = bytes[start]
        if first < 0x80 {
            switch first {
            case 0x43, 0x63, 0x50, 0x70, 0x42, 0x62, 0x45, 0x65, 0x5B: break // C P B E [
            default: return nil
            }
        } else {
            guard end - start >= 3 else { return nil }
            let key = UInt32(first) << 16 | UInt32(bytes[start + 1]) << 8 | UInt32(bytes[start + 2])
            guard leadKeys.contains(key) else { return nil }
        }
        let line = String(decoding: UnsafeRawBufferPointer(rebasing: bytes[start ..< end]), as: UTF8.self)
        guard isHeading(line) else { return nil }
        return normalizeTitle(line)
    }

    private static let leadKeys: Set<UInt32> = Set("第卷正序自楔引前番尾后後终終大完【〖".map { character in
        Array(String(character).utf8).reduce(0) { $0 << 8 | UInt32($1) }
    })

    /// 去掉首尾空白，把连续空白并成一个空格。
    static func normalizeTitle(_ line: String) -> String {
        line.split(whereSeparator: { $0.isWhitespace || $0 == "\u{3000}" }).joined(separator: " ")
    }

    /// 有的书开头会把全部章节名列一遍。连续 5 个以上没有正文的“标题”视为目录页，不单独成章。
    private static func dropListedContents(_ headings: [Heading]) -> [Heading] {
        var result: [Heading] = []
        var index = 0
        while index < headings.count {
            var end = index
            while end < headings.count, headings[end].bodyBytes == 0 { end += 1 }
            if end - index >= 5 {
                result.append(Heading(title: "目录", offset: headings[index].offset, bodyBytes: 1))
                index = end
            } else {
                result.append(headings[index])
                index += 1
            }
        }
        // 全书只有一串标题、没有正文时保持原样。
        return result.count == 1 && result[0].title == "目录" ? headings : result
    }

    // MARK: 切分

    private func autoSections(_ bytes: UnsafeRawBufferPointer, bookId: String) -> [Chapter] {
        Self.split(bytes, 0, bytes.count, limit: Self.autoSectionBytes).enumerated().map { index, range in
            Chapter(bookId: bookId, chapterIndex: index, title: "第 \(index + 1) 节", byteOffset: range.lowerBound, byteLength: range.count)
        }
    }

    /// 把一段切成若干块，每块约 `limit` 字节，优先断在换行处，绝不切开一个字。
    static func split(_ bytes: UnsafeRawBufferPointer, _ start: Int, _ end: Int, limit: Int) -> [Range<Int>] {
        guard end - start > limit + limit / 2 else { return [start ..< end] }
        var result: [Range<Int>] = []
        var cursor = start
        while end - cursor > limit + limit / 2 {
            var cut = cursor + limit
            let searchEnd = min(end, cut + limit / 2)
            if let found = memchr(bytes.baseAddress! + cut, 0x0A, searchEnd - cut) {
                cut = bytes.baseAddress!.distance(to: UnsafeRawPointer(found)) + 1
            } else {
                while cut < end, bytes[cut] & 0xC0 == 0x80 { cut += 1 }
            }
            result.append(cursor ..< cut)
            cursor = cut
        }
        if cursor < end { result.append(cursor ..< end) }
        return result
    }

    // MARK: 字节工具

    /// 去掉首尾空格、制表符、`\r`、全角空格、不换行空格与 BOM。
    static func trim(_ bytes: UnsafeRawBufferPointer, _ start: Int, _ end: Int) -> (start: Int, end: Int) {
        var start = start
        var end = end
        while start < end {
            let byte = bytes[start]
            if byte == 0x20 || byte == 0x09 || byte == 0x0D { start += 1; continue }
            if byte == 0xE3, end - start >= 3, bytes[start + 1] == 0x80, bytes[start + 2] == 0x80 { start += 3; continue }
            if byte == 0xC2, end - start >= 2, bytes[start + 1] == 0xA0 { start += 2; continue }
            if byte == 0xEF, end - start >= 3, bytes[start + 1] == 0xBB, bytes[start + 2] == 0xBF { start += 3; continue }
            break
        }
        while end > start {
            let byte = bytes[end - 1]
            if byte == 0x20 || byte == 0x09 || byte == 0x0D { end -= 1; continue }
            if byte == 0x80, end - start >= 3, bytes[end - 2] == 0x80, bytes[end - 3] == 0xE3 { end -= 3; continue }
            if byte == 0xA0, end - start >= 2, bytes[end - 2] == 0xC2 { end -= 2; continue }
            break
        }
        return (start, end)
    }

    private static func countCharacters(_ bytes: UnsafeRawBufferPointer, _ start: Int, _ end: Int) -> Int {
        var total = 0
        for index in start ..< end {
            let byte = bytes[index]
            // 只数每个字的首字节，空格不算。
            if byte & 0xC0 != 0x80, byte > 0x20 { total += 1 }
        }
        return total
    }
}
