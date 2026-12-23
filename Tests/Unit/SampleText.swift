import Foundation

/// 测试用的原创小说文本，全部由程序拼出来。
enum SampleText {
    static let sentences = [
        "清晨的雾还没有散，码头上的灯一盏接一盏地熄灭了。",
        "“你真的要走吗？”她把手里的信折了又折，声音很轻。",
        "他没有回答，只是望着远处那艘正在靠岸的旧船。",
        "山路比想象中更长，石阶上长满了青苔，踩上去有些滑。",
        "老人说：“这座桥修了三次，每一次都比上一次更结实。”",
        "风从谷口吹过来，带着松针和雨水的味道……",
        "屋檐下挂着一串铜铃，风一吹，叮叮当当响个不停。",
        "“别怕，”他笑了笑，“天亮之前我们一定能到。”",
        "书页已经泛黄，边角（尤其是最后几页）被人反复翻过。",
        "远处传来钟声，一下，两下，三下；然后一切又安静下来。",
    ]

    static func paragraph(_ seed: Int) -> String {
        (0 ..< 3 + seed % 4).map { sentences[(seed * 7 + $0 * 3) % sentences.count] }.joined()
    }

    static func chapterBody(_ index: Int, paragraphs: Int = 24) -> String {
        (0 ..< paragraphs).map { "　　" + paragraph(index * 31 + $0) }.joined(separator: "\n")
    }

    static func novel(chapters: Int, paragraphs: Int = 24) -> String {
        (1 ... chapters).map { "第\($0)章 山海之间其\($0)\n\n\(chapterBody($0, paragraphs: paragraphs))\n\n" }.joined()
    }

    /// 至少 `bytes` 字节（按 UTF-8 计）的长篇。
    static func novel(minimumUTF8Bytes bytes: Int) -> String {
        let block = novel(chapters: 1).utf8.count
        return novel(chapters: bytes / block + 2)
    }
}
