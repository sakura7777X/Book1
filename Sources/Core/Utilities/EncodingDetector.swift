import Foundation

enum TextEncoding: String, CaseIterable, Sendable {
    case utf8 = "UTF-8"
    case gb18030 = "GB18030"
    case big5 = "Big5"
    case shiftJIS = "Shift_JIS"
    case utf16LE = "UTF-16LE"
    case utf16BE = "UTF-16BE"

    var stringEncoding: String.Encoding {
        switch self {
        case .utf8: return .utf8
        case .gb18030: return Self.cf(.GB_18030_2000)
        case .big5: return Self.cf(.big5_HKSCS_1999)
        case .shiftJIS: return Self.cf(.dosJapanese)
        case .utf16LE: return .utf16LittleEndian
        case .utf16BE: return .utf16BigEndian
        }
    }

    private static func cf(_ encoding: CFStringEncodings) -> String.Encoding {
        String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(encoding.rawValue)))
    }

    /// 从 `offset` 开始的那个字符占几个字节（仅多字节编码使用）。
    func characterLength(_ bytes: UnsafeRawBufferPointer, at offset: Int) -> Int {
        let remaining = bytes.count - offset
        let first = bytes[offset]
        switch self {
        case .utf16LE, .utf16BE:
            return min(2, remaining)
        case .utf8:
            if first < 0x80 { return 1 }
            if first >= 0xF0 { return min(4, remaining) }
            if first >= 0xE0 { return min(3, remaining) }
            if first >= 0xC0 { return min(2, remaining) }
            return 1
        case .gb18030:
            guard first >= 0x81, first != 0xFF, remaining >= 2 else { return 1 }
            if (0x30 ... 0x39).contains(bytes[offset + 1]) { return min(4, remaining) }
            return 2
        case .big5:
            return first >= 0x81 && first != 0xFF && remaining >= 2 ? 2 : 1
        case .shiftJIS:
            let isLead = (0x81 ... 0x9F).contains(first) || (0xE0 ... 0xFC).contains(first)
            return isLead && remaining >= 2 ? 2 : 1
        }
    }
}

/// 编码探测：BOM → UTF-8 严格校验 → GB18030 → Big5 → Shift_JIS → UTF-16。
///
/// 只看“能不能解码”不够：Big5 或日文的字节流往往也能按 GB18030 解出一堆生僻字。
/// 所以几种双字节编码都能解时，再比较谁解出来的常用字更多，打平才按上面的优先级。
enum EncodingDetector {
    static let sampleSize = 64 * 1024

    struct Detection: Equatable, Sendable {
        var encoding: TextEncoding
        var bomLength: Int
    }

    static func detect(fileAt url: URL) throws -> Detection {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let head = try handle.read(upToCount: sampleSize) ?? Data()
        return detect(head)
    }

    static func detect(_ head: Data) -> Detection {
        let bytes = [UInt8](head.prefix(sampleSize))
        if bytes.starts(with: [0xEF, 0xBB, 0xBF]) { return Detection(encoding: .utf8, bomLength: 3) }
        if bytes.starts(with: [0xFF, 0xFE]) { return Detection(encoding: .utf16LE, bomLength: 2) }
        if bytes.starts(with: [0xFE, 0xFF]) { return Detection(encoding: .utf16BE, bomLength: 2) }

        // 正常文本里不会有 0x00；出现了，说明是没有 BOM 的 UTF-16。
        if let utf16 = utf16WithoutBOM(bytes) { return Detection(encoding: utf16, bomLength: 0) }

        let isTruncated = bytes.count == sampleSize
        let quality = utf8Quality(bytes, truncated: isTruncated)
        if quality.invalid == 0 { return Detection(encoding: .utf8, bomLength: 0) }

        var best: (encoding: TextEncoding, score: Double)?
        for encoding in [TextEncoding.gb18030, .big5, .shiftJIS] {
            guard let score = score(bytes, as: encoding, truncated: isTruncated) else { continue }
            if best == nil || score > best!.score + 0.02 { best = (encoding, score) }
        }

        // 个别坏字节的 UTF-8 仍按 UTF-8 处理，坏掉的字显示为 �。
        if quality.multibyte > 20, Double(quality.invalid) < Double(quality.multibyte) * 0.02 {
            return Detection(encoding: .utf8, bomLength: 0)
        }
        return Detection(encoding: best?.encoding ?? .gb18030, bomLength: 0)
    }

    // MARK: 各项检查

    private static func utf16WithoutBOM(_ bytes: [UInt8]) -> TextEncoding? {
        let zeros = bytes.lazy.filter { $0 == 0 }.count
        guard zeros > 0, bytes.count >= 4 else { return nil }
        // 混进个别 0x00 的 UTF-8 文件，不算 UTF-16。
        if zeros * 10 < bytes.count, utf8Quality(bytes, truncated: true).invalid == 0 { return nil }
        // 不能数 0x00 落在单数位还是双数位：全角空格 U+3000 自己就带一个。两种顺序都读一遍，看哪种更像文章。
        let units = min(bytes.count / 2, 8192)
        func likeness(_ value: (Int) -> UInt32) -> Double {
            var good = 0
            for index in 0 ..< units {
                let code = value(index * 2)
                if (0x20 ... 0x7E).contains(code) || code == 0x0A || code == 0x0D || code == 0x09 || code == 0x3000 {
                    good += 1
                } else if let scalar = Unicode.Scalar(code), isCommon(scalar) {
                    good += 1
                }
            }
            return Double(good) / Double(units)
        }
        let little = likeness { UInt32(bytes[$0]) | UInt32(bytes[$0 + 1]) << 8 }
        let big = likeness { UInt32(bytes[$0]) << 8 | UInt32(bytes[$0 + 1]) }
        guard max(little, big) >= 0.3 else { return nil }
        return little >= big ? .utf16LE : .utf16BE
    }

    static func utf8Quality(_ bytes: [UInt8], truncated: Bool) -> (multibyte: Int, invalid: Int) {
        var index = 0
        var multibyte = 0
        var invalid = 0
        let count = bytes.count
        while index < count {
            let first = bytes[index]
            if first < 0x80 { index += 1; continue }
            let length: Int
            switch first {
            case 0xC2 ... 0xDF: length = 2
            case 0xE0 ... 0xEF: length = 3
            case 0xF0 ... 0xF4: length = 4
            default: invalid += 1; index += 1; continue
            }
            if index + length > count {
                if !truncated { invalid += 1 }
                break
            }
            let second = bytes[index + 1]
            var valid = second & 0xC0 == 0x80
            if first == 0xE0, second < 0xA0 { valid = false }
            if first == 0xED, second > 0x9F { valid = false }
            if first == 0xF0, second < 0x90 { valid = false }
            if first == 0xF4, second > 0x8F { valid = false }
            if length > 2 {
                for offset in 2 ..< length where bytes[index + offset] & 0xC0 != 0x80 { valid = false }
            }
            if valid { multibyte += 1; index += length } else { invalid += 1; index += 1 }
        }
        return (multibyte, invalid)
    }

    /// 返回常用字占比；坏字节太多则返回 nil。
    private static func score(_ bytes: [UInt8], as encoding: TextEncoding, truncated: Bool) -> Double? {
        // 逐行解码：换行符不会出现在这几种编码的后续字节里。
        var decoded = 0
        var common = 0
        var failures = 0
        var lineStart = 0
        func consume(_ end: Int) {
            guard end > lineStart else { return }
            if let line = String(bytes: bytes[lineStart ..< end], encoding: encoding.stringEncoding) {
                for scalar in line.unicodeScalars where scalar.value >= 0x80 {
                    decoded += 1
                    if isCommon(scalar) { common += 1 }
                    if (0xE000 ... 0xF8FF).contains(scalar.value) || scalar.value == 0xFFFD { failures += 1 }
                }
            } else {
                failures += 4
            }
        }
        for index in 0 ..< bytes.count where bytes[index] == 0x0A {
            consume(index)
            lineStart = index + 1
        }
        // 采样被截断时，最后一行可能断在半个字上，丢弃它；但若整段没有换行就去掉末尾几个字节再试。
        if !truncated {
            consume(bytes.count)
        } else if lineStart == 0 {
            for trim in 0 ..< 4 {
                if String(bytes: bytes[0 ..< bytes.count - trim], encoding: encoding.stringEncoding) != nil {
                    consume(bytes.count - trim)
                    break
                }
            }
        }
        guard decoded > 0, Double(failures) <= Double(decoded) * 0.05 + 1 else { return nil }
        return Double(common - failures) / Double(decoded)
    }

    private static func isCommon(_ scalar: Unicode.Scalar) -> Bool {
        // 平假名、片假名、全角标点都算常见。
        if (0x3040 ... 0x30FF).contains(scalar.value) { return true }
        return commonCharacters.contains(scalar)
    }

    private static let commonCharacters: Set<Unicode.Scalar> = Set(
        // 简体与繁体高频字
        """
        的一是不了在人有我他这个们中来上大为和国地到以说时要就出会可也你对生能而子那得于着下自之年过发后作里用道行所然家种事成方多经么去法学如都同现当没动面起看定天分还进好小部其些主样理心她本前开但因只从想实日军者意无力它与长把机十民第公此已工使情明性知全三又关点正业外将两高间由问很最重并物手应战向头文体政美相见被利什二等产或新己制身果加西斯月话合回特代内信表化老给世位次度门任常先海通教儿原东声提立及比员解水名真论处走义各入几口认条平系气题活尔更别打女变四神总何电数安少报才结反受目太量再感建务做接必场件计管期市直德资命山金指克许统区保至队形社便空决治展马科司五基眼书非则听白却界达光放强即像难且权思王象完设式色路记南品住告类求据程北边死张该交规万取拉格望觉术领共确传师观清今切院让识候带导争运笑飞风步改收根干造言联持组每济车亲极林服快办议往元英士证近失转夫令准布始怎呢存未远叫台单影具罗字爱击流备兵连调深商算质团集百需价花党华城石级整府离况亚请技际约示复病息究线似官火断精满支视消越器容照须九增研写称企八功吗包片史委乎查轻易早曾除农找装广显吧阿李标谈吃图念六引历首医局突专费号尽另周较注语仅考落青随选列
        這個們來為國說時會對過發後種經麼學現當沒動還進樣開從實軍無與長機關點業將兩間問並應戰頭體見產話內給門東聲員論處義幾認條氣題爾別變總電數報結務場計資許統區隊決馬書則聽卻達強難權設記類據邊張該規萬覺術領確傳師觀讓識帶導爭運飛風幹聯組濟車親極辦議證轉準遠單羅愛擊備連調團價黨華級離況亞請際約復線斷滿視須寫稱嗎烏輕農裝廣顯標談圖曆醫專費號盡較註語僅隨選
        ，。！？；：、（）《》「」『』“”‘’…—　・
        """.unicodeScalars.filter { !CharacterSet.whitespacesAndNewlines.contains($0) }
    )
}
