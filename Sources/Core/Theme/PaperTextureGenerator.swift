import UIKit

/// 一次性生成 256×256 的可平铺噪点，叠在正文底色上，去掉屏幕的“电子塑料感”。
enum PaperTextureGenerator {
    static let tileSize = 256
    static let opacity: CGFloat = 0.025

    /// 带透明度的噪点图：每个像素是黑或白，透明度在 0 ~ `opacity * 2` 之间。
    static let tile: UIImage = makeTile(seed: 0x4C75_6D69)

    /// 直接可用作 `backgroundColor` 的图案色。
    static let patternColor = UIColor(patternImage: tile)

    /// 供 EPUB 的样式表内嵌使用。
    static let tileDataURI: String = {
        let data = tile.pngData() ?? Data()
        return "data:image/png;base64,\(data.base64EncodedString())"
    }()

    static func makeTile(seed: UInt64) -> UIImage {
        let size = tileSize
        var generator = SplitMix64(state: seed)
        var pixels = [UInt8](repeating: 0, count: size * size * 4)
        for index in 0 ..< size * size {
            let value = generator.next()
            // 两个均匀分布相减得到三角分布，颗粒更细腻。
            let first = CGFloat(value & 0xFFFF) / 65535
            let second = CGFloat((value >> 16) & 0xFFFF) / 65535
            let noise = first - second
            let alpha = UInt8(min(255, abs(noise) * opacity * 3 * 255))
            let white: UInt8 = noise > 0 ? alpha : 0
            // 预乘 alpha。
            pixels[index * 4] = white
            pixels[index * 4 + 1] = white
            pixels[index * 4 + 2] = white
            pixels[index * 4 + 3] = alpha
        }
        let provider = CGDataProvider(data: Data(pixels) as CFData)!
        let image = CGImage(
            width: size, height: size,
            bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: size * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
        )!
        return UIImage(cgImage: image, scale: 2, orientation: .up)
    }

    /// 在当前图形上下文中铺满底色和纸纹。
    static func fill(_ rect: CGRect, theme: ReaderTheme, in context: CGContext) {
        context.saveGState()
        context.setFillColor(theme.background.cgColor)
        context.fill(rect)
        patternColor.setFill()
        context.fill(rect)
        context.restoreGState()
    }
}

private struct SplitMix64 {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
