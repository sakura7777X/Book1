import Foundation

/// 把任意编码的 TXT 转存成 UTF-8（无 BOM，统一 LF 换行）。分块处理，内存占用与文件大小无关。
enum TextNormalizer {
    struct Result: Sendable {
        var encoding: TextEncoding
        /// 是否重新写过文件；已经是干净 UTF-8 时直接复制。
        var converted: Bool
    }

    static let blockSize = 1 << 20

    static func normalize(source: URL, destination: URL) throws -> Result {
        let detection = try EncodingDetector.detect(fileAt: source)
        let data = try Data(contentsOf: source, options: .alwaysMapped)
        let fileManager = FileManager.default
        if fileManager.fileExists(atPath: destination.path) {
            try fileManager.removeItem(at: destination)
        }

        if detection.encoding == .utf8, detection.bomLength == 0, isCleanUTF8(data) {
            try fileManager.copyItem(at: source, to: destination)
            return Result(encoding: .utf8, converted: false)
        }

        fileManager.createFile(atPath: destination.path, contents: nil)
        let output = try FileHandle(forWritingTo: destination)
        defer { try? output.close() }
        try data.withUnsafeBytes { bytes in
            var offset = detection.bomLength
            while offset < bytes.count {
                let end = blockEnd(bytes, from: offset, encoding: detection.encoding)
                try autoreleasepool {
                    let block = UnsafeRawBufferPointer(rebasing: bytes[offset ..< end])
                    let text = decode(block, encoding: detection.encoding)
                    try output.write(contentsOf: cleaned(text))
                }
                offset = end
            }
        }
        return Result(encoding: detection.encoding, converted: true)
    }

    /// 整个文件都是合法 UTF-8，并且不含 `\r` 与 `\0`。
    private static func isCleanUTF8(_ data: Data) -> Bool {
        data.withUnsafeBytes { bytes in
            guard let base = bytes.baseAddress else { return true }
            if memchr(base, 0x0D, bytes.count) != nil { return false }
            if memchr(base, 0x00, bytes.count) != nil { return false }
            return isValidUTF8(bytes)
        }
    }

    /// 一块的结尾：优先断在换行处，保证不会把一个字切成两半。
    private static func blockEnd(_ bytes: UnsafeRawBufferPointer, from start: Int, encoding: TextEncoding) -> Int {
        let limit = start + blockSize
        guard limit < bytes.count else { return bytes.count }
        if encoding == .utf16LE || encoding == .utf16BE {
            var end = start + (limit - start) / 2 * 2
            // 不拆开代理对。
            let high = encoding == .utf16LE ? bytes[end - 1] : bytes[end - 2]
            if (0xD8 ... 0xDB).contains(high) { end -= 2 }
            return end
        }
        var index = limit - 1
        let floor = start + blockSize / 2
        while index > floor {
            if bytes[index] == 0x0A { return index + 1 }
            index -= 1
        }
        // 半兆之内都没有换行：逐字走到边界。
        index = start
        while index < limit { index += encoding.characterLength(bytes, at: index) }
        return min(index, bytes.count)
    }

    static func decode(_ bytes: UnsafeRawBufferPointer, encoding: TextEncoding) -> String {
        if encoding == .utf8 { return String(decoding: bytes, as: UTF8.self) }
        if let text = String(bytes: bytes, encoding: encoding.stringEncoding) { return text }
        // 有坏字节：逐行解，坏行再逐字解。
        var result = ""
        var lineStart = 0
        func consume(_ end: Int) {
            let line = UnsafeRawBufferPointer(rebasing: bytes[lineStart ..< end])
            if let text = String(bytes: line, encoding: encoding.stringEncoding) {
                result += text
                return
            }
            var index = 0
            while index < line.count {
                let length = max(1, encoding.characterLength(line, at: index))
                let character = UnsafeRawBufferPointer(rebasing: line[index ..< index + length])
                if let text = String(bytes: character, encoding: encoding.stringEncoding), !text.isEmpty {
                    result += text
                    index += length
                } else {
                    result += "\u{FFFD}"
                    index += encoding == .utf16LE || encoding == .utf16BE ? length : 1
                }
            }
        }
        if encoding == .utf16LE || encoding == .utf16BE {
            consume(bytes.count)
            return result
        }
        for index in 0 ..< bytes.count where bytes[index] == 0x0A {
            consume(index + 1)
            lineStart = index + 1
        }
        if lineStart < bytes.count { consume(bytes.count) }
        return result
    }

    /// 去掉 `\0`，把 `\r\n` 与单独的 `\r` 都变成 `\n`。
    static func cleaned(_ text: String) -> Data {
        var output = Data(capacity: text.utf8.count)
        var text = text
        text.withUTF8 { utf8 in
            var runStart = 0
            for index in 0 ..< utf8.count {
                let byte = utf8[index]
                guard byte == 0x0D || byte == 0 else { continue }
                output.append(contentsOf: utf8[runStart ..< index])
                runStart = index + 1
                if byte == 0x0D, index + 1 >= utf8.count || utf8[index + 1] != 0x0A {
                    output.append(0x0A)
                }
            }
            output.append(contentsOf: utf8[runStart ..< utf8.count])
        }
        return output
    }
}

private extension TextNormalizer {
    static func isValidUTF8(_ bytes: UnsafeRawBufferPointer) -> Bool {
        var index = 0
        let count = bytes.count
        while index < count {
            // 大段纯英文走快速通道。
            let first = bytes[index]
            if first < 0x80 { index += 1; continue }
            let length: Int
            switch first {
            case 0xC2 ... 0xDF: length = 2
            case 0xE0 ... 0xEF: length = 3
            case 0xF0 ... 0xF4: length = 4
            default: return false
            }
            guard index + length <= count else { return false }
            let second = bytes[index + 1]
            guard second & 0xC0 == 0x80 else { return false }
            if first == 0xE0, second < 0xA0 { return false }
            if first == 0xED, second > 0x9F { return false }
            if first == 0xF0, second < 0x90 { return false }
            if first == 0xF4, second > 0x8F { return false }
            if length > 2, bytes[index + 2] & 0xC0 != 0x80 { return false }
            if length > 3, bytes[index + 3] & 0xC0 != 0x80 { return false }
            index += length
        }
        return true
    }
}
