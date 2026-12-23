import CoreText
import UIKit

/// 一款可选的正文字体。
struct ReaderFont: Hashable, Identifiable, Sendable {
    var id: String
    var displayName: String
    /// CoreText / CSS 使用的字体名。
    var postScriptName: String
    var familyName: String
    /// 用户导入的字体文件；系统字体为 nil。
    var fileURL: URL?

    var isCustom: Bool { fileURL != nil }

    static let pingFang = ReaderFont(id: "system.pingfang", displayName: "苹方", postScriptName: "PingFangSC-Regular", familyName: "PingFang SC")
    static let songti = ReaderFont(id: "system.songti", displayName: "宋体", postScriptName: "STSongti-SC-Regular", familyName: "Songti SC")
    static let kaiti = ReaderFont(id: "system.kaiti", displayName: "楷体", postScriptName: "STKaitiSC-Regular", familyName: "Kaiti SC")
    static let systemFonts = [pingFang, songti, kaiti]
}
