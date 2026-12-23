import Metal
import QuartzCore
import UIKit

/// 把正文画面拍成一张半分辨率纹理，并做好模糊，供所有玻璃视图共用。
///
/// 只在四种时机更新：菜单即将出现、菜单显示时翻页或换主题、拖动过程中（最高 30Hz）、尺寸变化。
/// 画面没有变化时直接跳过，不做无用功。
@MainActor
final class BackdropSampler {
    enum Trigger {
        /// 立即更新。
        case now
        /// 拖动过程中的节流更新。
        case continuous
    }

    static let resolutionScale: CGFloat = 0.5

    /// 被采样的视图（只含正文，不含任何玻璃）。
    private(set) weak var source: UIView?
    private(set) var sharp: (any MTLTexture)?
    private(set) var blurred: (any MTLTexture)?
    /// 累计采样次数，供测试确认“静止时不采样”。
    private(set) var captureCount = 0

    private let renderer: GlassRenderer?
    private var levels: [any MTLTexture] = []
    private var pixels: UnsafeMutableRawPointer?
    private var pixelSize = (width: 0, height: 0)
    private let glassViews = NSHashTable<LiquidGlassView>.weakObjects()
    private var lastCapture: CFTimeInterval = 0
    private var trailing: Task<Void, Never>?
    private var isDirty = true

    init(source: UIView, renderer: GlassRenderer? = .shared) {
        self.source = source
        self.renderer = renderer
    }

    deinit { pixels?.deallocate() }

    func register(_ view: LiquidGlassView) { glassViews.add(view) }

    /// 正文变了（翻页、换主题、划线）。真正采样要等玻璃可见时才做。
    func markDirty() { isDirty = true }

    private var minimumInterval: CFTimeInterval {
        // 低电量模式下减半。
        ProcessInfo.processInfo.isLowPowerModeEnabled ? 1.0 / 15 : 1.0 / 30
    }

    func update(_ trigger: Trigger) {
        guard isDirty else { return }
        let elapsed = CACurrentMediaTime() - lastCapture
        if trigger == .now || elapsed >= minimumInterval {
            trailing?.cancel()
            trailing = nil
            capture()
        } else if trailing == nil {
            let delay = minimumInterval - elapsed
            trailing = Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                guard let self, !Task.isCancelled else { return }
                trailing = nil
                update(.now)
            }
        }
    }

    /// 释放纹理（菜单隐藏一段时间或收到内存警告后）。
    func purge() {
        trailing?.cancel()
        trailing = nil
        sharp = nil
        blurred = nil
        levels = []
        pixels?.deallocate()
        pixels = nil
        pixelSize = (0, 0)
        isDirty = true
    }

    // MARK: 采样

    private func capture() {
        guard let renderer, let source, source.window != nil, source.bounds.width > 1, source.bounds.height > 1 else { return }
        let scale = (source.window?.screen.scale ?? 2) * Self.resolutionScale
        let width = Int((source.bounds.width * scale).rounded(.up))
        let height = Int((source.bounds.height * scale).rounded(.up))
        guard prepare(width: width, height: height, device: renderer.device), let pixels, let sharp else { return }

        let bytesPerRow = width * 4
        guard let context = CGContext(
            data: pixels, width: width, height: height, bitsPerComponent: 8, bytesPerRow: bytesPerRow,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        ) else { return }
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: scale, y: -scale)
        UIGraphicsPushContext(context)
        // `drawHierarchy` 能拍到网页内容（EPUB），`layer.render` 拍不到；不在屏幕上时才退回后者。
        if !source.drawHierarchy(in: source.bounds, afterScreenUpdates: false) {
            source.layer.render(in: context)
        }
        UIGraphicsPopContext()

        sharp.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0, withBytes: pixels, bytesPerRow: bytesPerRow)
        blur(renderer)
        captureCount += 1
        lastCapture = CACurrentMediaTime()
        isDirty = false
        for view in glassViews.allObjects { view.backdropDidChange() }
    }

    private func prepare(width: Int, height: Int, device: any MTLDevice) -> Bool {
        if pixelSize == (width, height), sharp != nil { return true }
        pixels?.deallocate()
        pixels = UnsafeMutableRawPointer.allocate(byteCount: width * height * 4, alignment: 64)
        memset(pixels!, 0, width * height * 4)
        pixelSize = (width, height)

        func texture(_ divisor: Int, _ usage: MTLTextureUsage) -> (any MTLTexture)? {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .bgra8Unorm, width: max(1, width / divisor), height: max(1, height / divisor), mipmapped: false
            )
            descriptor.usage = usage
            descriptor.storageMode = usage.contains(.renderTarget) ? .private : .shared
            return device.makeTexture(descriptor: descriptor)
        }
        sharp = texture(1, .shaderRead)
        levels = [2, 4, 8].compactMap { texture($0, [.shaderRead, .renderTarget]) }
        blurred = texture(2, [.shaderRead, .renderTarget])
        return sharp != nil && blurred != nil && levels.count == 3
    }

    /// 两轮 Dual-Kawase，每轮缩到 1/8 再放大回来。第二轮在第一轮结果上继续，字行完全化开，不留条纹。
    private func blur(_ renderer: GlassRenderer) {
        guard let sharp, let blurred, levels.count == 3, let commands = renderer.queue.makeCommandBuffer() else { return }
        commands.label = "Lumina backdrop blur"
        pass(commands, renderer.downPipeline, from: sharp, to: levels[0], spread: 1.5)
        var source = levels[0]
        for _ in 0 ..< 2 {
            pass(commands, renderer.downPipeline, from: source, to: levels[1], spread: 2)
            pass(commands, renderer.downPipeline, from: levels[1], to: levels[2], spread: 2)
            pass(commands, renderer.upPipeline, from: levels[2], to: levels[1], spread: 2)
            pass(commands, renderer.upPipeline, from: levels[1], to: blurred, spread: 2)
            source = blurred
        }
        commands.commit()
    }

    private func pass(
        _ commands: any MTLCommandBuffer, _ pipeline: any MTLRenderPipelineState,
        from source: any MTLTexture, to target: any MTLTexture, spread: Float
    ) {
        let descriptor = MTLRenderPassDescriptor()
        descriptor.colorAttachments[0].texture = target
        descriptor.colorAttachments[0].loadAction = .dontCare
        descriptor.colorAttachments[0].storeAction = .store
        guard let encoder = commands.makeRenderCommandEncoder(descriptor: descriptor) else { return }
        var uniforms = BlurUniforms(halfPixel: SIMD2(0.5 / Float(source.width), 0.5 / Float(source.height)), spread: spread)
        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentTexture(source, index: 0)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<BlurUniforms>.stride, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
    }
}
