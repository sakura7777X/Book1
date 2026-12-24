import Foundation

/// 一章的可排版内容。`body` 已去掉标题行、行首空白与空行，段落之间用 `\n` 分隔。
struct TXTChapterText: Sendable {
    var title: String
    var body: String
}

/// 打开着的一本 TXT：文件走 `mmap`，翻到哪章才解码哪章。
final class TXTDocument: Sendable {
    let data: Data
    let chapters: [Chapter]

    init(url: URL, chapters: [Chapter]) throws {
        data = try Data(contentsOf: url, options: .alwaysMapped)
        self.chapters = chapters
    }

    /// 章节索引与文件是否对得上（文件被改动过时需要重新解析）。
    static func isValid(_ chapters: [Chapter], fileLength: Int) -> Bool {
        guard let first = chapters.first, let last = chapters.last else { return false }
        return first.byteOffset == 0 && last.byteOffset + last.byteLength == fileLength
    }

    func text(ofChapter index: Int) -> TXTChapterText {
        let chapter = chapters[index]
        let body: String = data.withUnsafeBytes { bytes in
            let end = min(chapter.byteOffset + chapter.byteLength, bytes.count)
            var output = [UInt8]()
            output.reserveCapacity(chapter.byteLength)
            var isFirstLine = true
            var lineStart = chapter.byteOffset
            while lineStart < end {
                let found = memchr(bytes.baseAddress! + lineStart, 0x0A, end - lineStart)
                let lineEnd = found.map { bytes.baseAddress!.distance(to: UnsafeRawPointer($0)) } ?? end
                let line = TXTParser.trim(bytes, lineStart, lineEnd)
                lineStart = lineEnd + 1
                guard line.start < line.end else { continue }
                let slice = UnsafeRawBufferPointer(rebasing: bytes[line.start ..< line.end])
                if isFirstLine {
                    isFirstLine = false
                    if slice.count <= TXTParser.maxTitleLength * 4,
                       TXTParser.normalizeTitle(String(decoding: slice, as: UTF8.self)) == chapter.title { continue }
                }
                if !output.isEmpty { output.append(0x0A) }
                output.append(contentsOf: slice)
            }
            return String(decoding: output, as: UTF8.self)
        }
        return TXTChapterText(title: chapter.title, body: body)
    }

    // MARK: 位置与进度互换

    /// 章内偏移（占本章的比例）换算成全书进度。
    func progression(chapter index: Int, fraction: Double) -> Double {
        guard !data.isEmpty, chapters.indices.contains(index) else { return 0 }
        let chapter = chapters[index]
        return min(1, max(0, (Double(chapter.byteOffset) + Double(chapter.byteLength) * fraction) / Double(data.count)))
    }

    func locate(progression: Double) -> (chapter: Int, fraction: Double) {
        guard !data.isEmpty, !chapters.isEmpty else { return (0, 0) }
        let target = Int(Double(data.count) * min(1, max(0, progression)))
        var low = 0
        var high = chapters.count - 1
        while low < high {
            let middle = (low + high + 1) / 2
            if chapters[middle].byteOffset <= target { low = middle } else { high = middle - 1 }
        }
        let chapter = chapters[low]
        let fraction = chapter.byteLength > 0 ? Double(target - chapter.byteOffset) / Double(chapter.byteLength) : 0
        return (low, min(1, max(0, fraction)))
    }
}
