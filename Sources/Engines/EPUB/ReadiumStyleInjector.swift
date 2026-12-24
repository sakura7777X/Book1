import CoreText
import ReadiumNavigator
import ReadiumShared
import UIKit
import WebKit

/// 把主题与排版参数翻译成 Readium 的设置，并注入自定义样式表。
@MainActor
enum ReadiumStyleInjector {
    /// 样式表里的基准页边距；用户的页边距以它的倍数传给 Readium。
    static let baseGutter: CGFloat = 24
    private static let browserFontSize: CGFloat = 16

    static func preferences(theme: ReaderTheme, typography: TypographyConfig, font: ReaderFont, isCJK: Bool) -> EPUBPreferences {
        EPUBPreferences(
            backgroundColor: Color(hex: theme.backgroundHex),
            columnCount: .one,
            fontFamily: FontFamily(rawValue: font.familyName),
            fontSize: Double(typography.fontSize / browserFontSize),
            language: isCJK ? Language(code: .bcp47("zh")) : nil,
            lineHeight: Double(typography.lineHeightMultiple),
            pageMargins: Double(typography.horizontalMargin / baseGutter),
            publisherStyles: false,
            scroll: false,
            spread: .never,
            textAlign: .justify,
            textColor: Color(hex: theme.textHex),
            theme: theme.isDark ? .dark : .light
        )
    }

    static func configuration(preferences: EPUBPreferences, fonts: [ReaderFont]) -> EPUBNavigatorViewController.Configuration {
        var configuration = EPUBNavigatorViewController.Configuration(
            preferences: preferences,
            editingActions: [],
            decorationTemplates: HTMLDecorationTemplate.defaultTemplates(
                defaultTint: UIColor(hex: Highlight.defaultColorHex), lineWeight: 1, cornerRadius: 3, alpha: 0.36
            ),
            fontFamilyDeclarations: fonts.map(declaration)
        )
        configuration.readiumCSSRSProperties = CSSRSProperties(
            pageGutter: CSSPxLength(Double(baseGutter)),
            maxMediaHeight: CSSVhLength(72)
        )
        return configuration
    }

    /// 中文字体回退链：其他字体 → 苹方 → 系统无衬线。Readium 会顺着每款字体的后备一路展开，
    /// 所以只能单向，互相指来指去会无限循环。用户导入的字体以及从苹果下载的字体要带上文件，网页进程才读得到。
    private static func declaration(for font: ReaderFont) -> AnyHTMLFontFamilyDeclaration {
        let fallbacks = [FontFamily(rawValue: font.id == ReaderFont.pingFang.id ? "sans-serif" : ReaderFont.pingFang.familyName)]
        var faces: [CSSFontFace] = []
        if let url = font.fileURL ?? installedFile(of: font), let file = FileURL(url: url) {
            faces = [CSSFontFace(file: file, style: .normal, weight: .standard(.normal))]
        }
        return CSSFontFamilyDeclaration(fontFamily: FontFamily(rawValue: font.familyName), alternates: fallbacks, fontFaces: faces)
            .eraseToAnyHTMLFontFamilyDeclaration()
    }

    private static func installedFile(of font: ReaderFont) -> URL? {
        // 苹方在网页里可以直接用；宋体、楷体可能是后来下载的，要给出文件位置。
        guard font.id != ReaderFont.pingFang.id, FontRegistry.isInstalled(font) else { return nil }
        let descriptor = CTFontDescriptorCreateWithNameAndSize(font.postScriptName as CFString, 12)
        guard
            let url = CTFontDescriptorCopyAttribute(descriptor, kCTFontURLAttribute) as? URL,
            // 字体合集（ttc）不能直接当网页字体用。
            ["ttf", "otf"].contains(url.pathExtension.lowercased()),
            FileManager.default.isReadableFile(atPath: url.path)
        else { return nil }
        return url
    }

    // MARK: 样式表注入

    static func userScript(isCJK: Bool) -> WKUserScript {
        var css = resource("lumina-base", "css").replacingOccurrences(of: "__PAPER_TEXTURE__", with: PaperTextureGenerator.tileDataURI)
        if isCJK { css += "\n" + resource("lumina-cjk", "css") }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        let literal = (try? encoder.encode(css)).map { String(decoding: $0, as: UTF8.self) } ?? "\"\""
        let source = resource("lumina", "js").replacingOccurrences(of: "__LUMINA_CSS__", with: literal)
        return WKUserScript(source: source, injectionTime: .atDocumentStart, forMainFrameOnly: false)
    }

    private static func resource(_ name: String, _ type: String) -> String {
        guard let url = Bundle.main.url(forResource: name, withExtension: type, subdirectory: "ReadiumCSS") else {
            assertionFailure("缺少 \(name).\(type)")
            return ""
        }
        return (try? String(contentsOf: url, encoding: .utf8)) ?? ""
    }

    /// 拦掉书里指向网络的图片、脚本等，保证看书时完全离线。
    static func offlineRules() async -> WKContentRuleList? {
        let rules = #"[{"trigger":{"url-filter":"^https?://"},"action":{"type":"block"}},{"trigger":{"url-filter":"^wss?://"},"action":{"type":"block"}}]"#
        return try? await WKContentRuleListStore.default().compileContentRuleList(forIdentifier: "lumina.offline", encodedContentRuleList: rules)
    }

    /// 网页四周露出的底色也带同样的纸纹。
    static func paperColor(for theme: ReaderTheme) -> UIColor {
        if let cached = paperColors[theme] { return cached }
        let tile = PaperTextureGenerator.tile
        let format = UIGraphicsImageRendererFormat()
        format.scale = tile.scale
        format.opaque = true
        let image = UIGraphicsImageRenderer(size: tile.size, format: format).image { context in
            theme.background.setFill()
            context.fill(CGRect(origin: .zero, size: tile.size))
            tile.draw(at: .zero)
        }
        let color = UIColor(patternImage: image)
        paperColors[theme] = color
        return color
    }

    private static var paperColors: [ReaderTheme: UIColor] = [:]

    /// 书名、作者或语言标记里有中日韩文字，就按中文排版处理。
    static func isCJK(_ publication: Publication, title: String) -> Bool {
        if let code = publication.metadata.languages.first?.lowercased() {
            if ["zh", "ja", "ko"].contains(where: code.hasPrefix) { return true }
            if !["en", "und", ""].contains(where: { code == $0 || code.hasPrefix($0 + "-") }) { return false }
        }
        let text = title + (publication.metadata.title ?? "")
        return text.unicodeScalars.contains { (0x2E80 ... 0x9FFF).contains($0.value) || (0xAC00 ... 0xD7AF).contains($0.value) }
    }
}
