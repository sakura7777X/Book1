import UIKit

/// 给没有封面的书自动画一张：纯色底 + 纸纹 + 大号竖排或横排书名 + 细线边框。
enum CoverGenerator {
    static let size = CGSize(width: 360, height: 500)

    private struct Palette {
        var background: String
        var ink: String
    }

    private static let palettes = [
        Palette(background: "#7A4B3A", ink: "#F5EBDD"),
        Palette(background: "#3F5A52", ink: "#EFEBDC"),
        Palette(background: "#2F4358", ink: "#EDE8DC"),
        Palette(background: "#C9B28A", ink: "#3A2C1C"),
        Palette(background: "#8B3A3A", ink: "#F6E9DC"),
        Palette(background: "#5B5470", ink: "#F0EBE4"),
        Palette(background: "#D9CFBF", ink: "#3B342B"),
        Palette(background: "#4A4F3C", ink: "#EEE9D8"),
    ]

    static func image(title: String, author: String?) -> UIImage {
        let palette = palettes[stableIndex(title, count: palettes.count)]
        let ink = UIColor(hex: palette.ink)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        format.opaque = true
        return UIGraphicsImageRenderer(size: size, format: format).image { renderer in
            let context = renderer.cgContext
            let bounds = CGRect(origin: .zero, size: size)
            UIColor(hex: palette.background).setFill()
            context.fill(bounds)
            // 纸纹叠两层，封面比正文更有颗粒感。
            PaperTextureGenerator.patternColor.setFill()
            context.fill(bounds)
            context.fill(bounds)
            drawShading(in: context, bounds: bounds)
            drawFrame(ink: ink, bounds: bounds, in: context)
            if isVertical(title) {
                drawVertical(title, ink: ink, bounds: bounds)
            } else {
                drawHorizontal(title, ink: ink, bounds: bounds)
            }
            if let author, !author.isEmpty {
                drawAuthor(author, ink: ink, bounds: bounds)
            }
        }
    }

    /// 书名全是汉字且不太长时竖排。
    static func isVertical(_ title: String) -> Bool {
        title.count <= 12 && title.unicodeScalars.allSatisfy { (0x3400 ... 0x9FFF).contains($0.value) || $0 == "·" }
    }

    /// 不用 `hashValue`：它每次启动都不一样，同一本书的封面颜色应当固定。
    static func stableIndex(_ text: String, count: Int) -> Int {
        var hash: UInt64 = 0xCBF2_9CE4_8422_2325
        for byte in text.utf8 { hash = (hash ^ UInt64(byte)) &* 0x100_0000_01B3 }
        return Int((hash >> 16) % UInt64(count))
    }

    private static func serif(_ size: CGFloat) -> UIFont {
        // 宋体没装时用苹方中黑。
        UIFont(name: "STSongti-SC-Bold", size: size)
            ?? UIFont(name: "PingFangSC-Semibold", size: size)
            ?? .systemFont(ofSize: size, weight: .semibold)
    }

    private static func drawShading(in context: CGContext, bounds: CGRect) {
        let colors = [UIColor(white: 1, alpha: 0.10).cgColor, UIColor(white: 0, alpha: 0.12).cgColor] as CFArray
        guard let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 1]) else { return }
        context.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: bounds.maxX, y: bounds.maxY), options: [])
    }

    private static func drawFrame(ink: UIColor, bounds: CGRect, in context: CGContext) {
        ink.withAlphaComponent(0.55).setStroke()
        context.setLineWidth(1.5)
        context.stroke(bounds.insetBy(dx: 24, dy: 24))
        ink.withAlphaComponent(0.3).setStroke()
        context.setLineWidth(0.75)
        context.stroke(bounds.insetBy(dx: 30, dy: 30))
    }

    private static func drawVertical(_ title: String, ink: UIColor, bounds: CGRect) {
        let characters = Array(title)
        let perColumn = characters.count <= 6 ? characters.count : (characters.count + 1) / 2
        let available = bounds.height - 180
        let fontSize = min(62, available / CGFloat(max(perColumn, 4)) / 1.16)
        let step = fontSize * 1.16
        let columns = stride(from: 0, to: characters.count, by: perColumn).map {
            Array(characters[$0 ..< min($0 + perColumn, characters.count)])
        }
        let attributes: [NSAttributedString.Key: Any] = [.font: serif(fontSize), .foregroundColor: ink]
        // 从右往左排。
        let spacing = fontSize * 1.35
        var x = bounds.midX + spacing * CGFloat(columns.count - 1) / 2
        for column in columns {
            var y: CGFloat = 74
            for character in column {
                let text = String(character) as NSString
                let glyph = text.size(withAttributes: attributes)
                text.draw(at: CGPoint(x: x - glyph.width / 2, y: y), withAttributes: attributes)
                y += step
            }
            x -= spacing
        }
    }

    private static func drawHorizontal(_ title: String, ink: UIColor, bounds: CGRect) {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        paragraph.lineSpacing = 8
        paragraph.lineBreakMode = .byWordWrapping
        let width = bounds.width - 100
        let maxHeight = bounds.height - 230
        var fontSize: CGFloat = 50
        var attributes: [NSAttributedString.Key: Any] = [:]
        var height: CGFloat = 0
        repeat {
            attributes = [.font: serif(fontSize), .foregroundColor: ink, .paragraphStyle: paragraph]
            height = (title as NSString).boundingRect(
                with: CGSize(width: width, height: .greatestFiniteMagnitude),
                options: .usesLineFragmentOrigin, attributes: attributes, context: nil
            ).height
            fontSize -= 3
        } while height > maxHeight && fontSize > 18
        let rect = CGRect(x: 50, y: 90 + max(0, (maxHeight - height) * 0.35), width: width, height: min(height, maxHeight) + 4)
        (title as NSString).draw(with: rect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: attributes, context: nil)
    }

    private static func drawAuthor(_ author: String, ink: UIColor, bounds: CGRect) {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        paragraph.lineBreakMode = .byTruncatingTail
        (author as NSString).draw(
            in: CGRect(x: 50, y: bounds.height - 78, width: bounds.width - 100, height: 30),
            withAttributes: [
                .font: UIFont(name: "PingFangSC-Regular", size: 19) ?? .systemFont(ofSize: 19),
                .foregroundColor: ink.withAlphaComponent(0.8),
                .paragraphStyle: paragraph,
            ]
        )
    }
}
