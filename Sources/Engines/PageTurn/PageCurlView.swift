import Metal
import QuartzCore
import simd
import UIKit

/// 与 `PageCurl.metal` 中的结构体逐字段对应。
struct CurlUniforms {
    var paper: SIMD4<Float>
    var size: SIMD2<Float>
    var normal: SIMD2<Float>
    var offset: Float
    var radius: Float
    var lift: Float
    var dark: Float
    var scale: Float
    var padding = SIMD3<Float>()

    init(fold: PageFold, size: CGSize, scale: CGFloat, theme: ReaderTheme) {
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0
        theme.background.getRed(&red, green: &green, blue: &blue, alpha: nil)
        paper = SIMD4(Float(red), Float(green), Float(blue), 1)
        self.size = SIMD2(Float(size.width), Float(size.height))
        normal = SIMD2(Float(fold.normal.dx), Float(fold.normal.dy))
        offset = Float(fold.offset)
        radius = Float(fold.radius)
        lift = Float(fold.lift)
        dark = theme.isDark ? 1 : 0
        self.scale = Float(scale)
    }
}

/// 仿真翻页用的 Metal 管线，全 App 共用一份。
final class PageCurlRenderer {
    static let shared = GlassRenderer.shared.flatMap(PageCurlRenderer.init)

    let device: any MTLDevice
    let queue: any MTLCommandQueue
    private let pipeline: any MTLRenderPipelineState

    private init?(_ glass: GlassRenderer) {
        device = glass.device
        queue = glass.queue
        guard let library = device.makeDefaultLibrary() else { return nil }
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.label = "Page curl"
        descriptor.vertexFunction = library.makeFunction(name: "lumina_curl_vertex")
        descriptor.fragmentFunction = library.makeFunction(name: "lumina_page_curl")
        descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
        guard descriptor.fragmentFunction != nil, let state = try? device.makeRenderPipelineState(descriptor: descriptor) else { return nil }
        pipeline = state
    }

    /// 把一页画成纹理。`reusing` 大小合适时直接覆盖它。
    func texture(size: CGSize, scale: CGFloat, reusing old: (any MTLTexture)?, draw: (CGContext) -> Void) -> (any MTLTexture)? {
        let width = Int((size.width * scale).rounded())
        let height = Int((size.height * scale).rounded())
        guard
            width > 0, height > 0,
            let context = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
            )
        else { return nil }
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: scale, y: -scale)
        UIGraphicsPushContext(context)
        draw(context)
        UIGraphicsPopContext()

        var texture = old
        if old?.width != width || old?.height != height {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
            descriptor.usage = .shaderRead
            descriptor.storageMode = .shared
            texture = device.makeTexture(descriptor: descriptor)
        }
        guard let texture, let data = context.data else { return nil }
        texture.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0, withBytes: data, bytesPerRow: width * 4)
        return texture
    }

    func encode(_ commands: any MTLCommandBuffer, sheet: any MTLTexture, uniforms: CurlUniforms, to target: any MTLTexture) {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        guard let encoder = commands.makeRenderCommandEncoder(descriptor: pass) else { return }
        var uniforms = uniforms
        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentTexture(sheet, index: 0)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<CurlUniforms>.stride, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
    }
}

/// 盖在正文上的一层：把“正在翻的那张纸”画成卷起来的样子，其余地方透明，露出下面的那一页。
/// 只在翻页的那一刻绘制，平时完全停着。
final class PageCurlView: UIView {
    private enum Motion {
        case dragging
        case settling(from: CGPoint, to: CGPoint, start: CFTimeInterval, spring: CGFloat?, arc: CGFloat)
    }

    override class var layerClass: AnyClass { CAMetalLayer.self }
    private var metalLayer: CAMetalLayer { layer as! CAMetalLayer }

    private let renderer: PageCurlRenderer
    private var sheet: (any MTLTexture)?
    private var theme: ReaderTheme = .softPaper
    private var grip: PageGrip?
    private var motion: Motion?
    private var held = CGPoint.zero
    private var target = CGPoint.zero
    private var link: CADisplayLink?
    private var lastTick: CFTimeInterval = 0
    private var completion: (() -> Void)?

    /// 点按翻一页用多久。
    static let tapDuration: CGFloat = 0.62

    /// 松手后正在自己走完，还是手指仍捏着。
    var isSettling: Bool {
        if case .settling = motion { return true }
        return false
    }

    /// 累计画了多少帧，供测试确认静止时不绘制。
    private(set) var frameCount = 0

    init?(renderer: PageCurlRenderer? = .shared) {
        guard let renderer else { return nil }
        self.renderer = renderer
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        isOpaque = false
        isHidden = true
        metalLayer.device = renderer.device
        metalLayer.pixelFormat = .bgra8Unorm
        metalLayer.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        metalLayer.isOpaque = false
        metalLayer.maximumDrawableCount = 3
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    // MARK: 使用

    /// 拿起一张纸。`start` 是手指按下的位置，点按翻页时为空。`draw` 画出这张纸的正面。
    func begin(direction: PageTurnDirection, from start: CGPoint?, theme: ReaderTheme, draw: (CGContext) -> Void) -> Bool {
        let size = bounds.size
        guard size.width > 1, size.height > 1 else { return false }
        let scale = window?.screen.scale ?? UIScreen.main.scale
        guard let texture = renderer.texture(size: size, scale: scale, reusing: sheet, draw: draw) else { return false }
        sheet = texture
        self.theme = theme
        metalLayer.contentsScale = scale
        metalLayer.drawableSize = CGSize(width: texture.width, height: texture.height)
        let grip = start.map { PageGrip(direction: direction, size: size, start: $0) } ?? PageGrip(direction: direction, size: size)
        self.grip = grip
        held = grip.origin
        target = held
        motion = .dragging
        // 第一帧与界面其他改动同时出现，避免闪一下。
        render(synchronously: true)
        isHidden = false
        startLink()
        return true
    }

    func drag(to point: CGPoint) {
        guard let grip, case .dragging = motion else { return }
        target = grip.held(at: point)
    }

    /// 松手：翻过去或退回原处。`velocity` 是相对剩余路程的初速度。
    func settle(commit: Bool, velocity: CGFloat, completion: @escaping () -> Void) {
        guard let grip else { return completion() }
        self.completion = completion
        motion = .settling(from: held, to: commit ? grip.destination : grip.origin, start: CACurrentMediaTime(), spring: velocity, arc: 0)
        startLink()
    }

    /// 点按或音量键：自己走完一整页，纸角带一点弧线。
    func play(completion: @escaping () -> Void) {
        guard let grip else { return completion() }
        self.completion = completion
        motion = .settling(from: grip.origin, to: grip.destination, start: CACurrentMediaTime(), spring: nil, arc: bounds.height * 0.16)
        startLink()
    }

    /// 收起这一层。
    func end() {
        stopLink()
        motion = nil
        grip = nil
        completion = nil
        isHidden = true
    }

    /// 释放纹理。
    func purge() {
        guard motion == nil else { return }
        sheet = nil
    }

    /// 供测试与截图：直接把纸摆到某个样子。
    func hold(at point: CGPoint) {
        guard let grip else { return }
        target = grip.held(at: point)
        held = target
        render(synchronously: true)
    }

    // MARK: 每一帧

    private func startLink() {
        guard link == nil else { return }
        let link = CADisplayLink(target: LinkTarget(self), selector: #selector(LinkTarget.tick))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        self.link = link
        lastTick = CACurrentMediaTime()
    }

    private func stopLink() {
        link?.invalidate()
        link = nil
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { stopLink() }
    }

    fileprivate func tick() {
        let now = CACurrentMediaTime()
        let elapsed = min(0.05, now - lastTick)
        lastTick = now
        switch motion {
        case .dragging:
            // 纸有一点点惯性：跟得上手指，但不会一格一格地跳。
            let follow = CGFloat(1 - exp(-elapsed * 32))
            let next = CGPoint(x: held.x + (target.x - held.x) * follow, y: held.y + (target.y - held.y) * follow)
            guard hypot(next.x - held.x, next.y - held.y) > 0.02 else { return }
            held = next
            render(synchronously: false)
        case let .settling(from, to, start, spring, arc):
            let time = CGFloat(now - start)
            let progress: CGFloat
            if let spring {
                // 临界阻尼弹簧：带着手的速度走，到位时自然停住。
                let stiffness: CGFloat = 10.5
                let drift: CGFloat = 1 + (stiffness - min(spring, stiffness)) * time
                progress = 1 - CGFloat(exp(Double(-stiffness * time))) * drift
            } else {
                let t: CGFloat = min(1, time / Self.tapDuration)
                let eased: CGFloat = 1 - (1 - t) * (1 - t) * (1 - t)
                progress = 0.55 * PageFold.smooth(t) + 0.45 * eased
            }
            held = CGPoint(
                x: from.x + (to.x - from.x) * progress,
                y: from.y + (to.y - from.y) * progress - arc * sin(.pi * progress)
            )
            let done = spring == nil ? time >= Self.tapDuration : progress > 0.997
            if done { held = to }
            render(synchronously: false)
            if done {
                let completion = completion
                self.completion = nil
                stopLink()
                completion?()
            }
        case nil:
            stopLink()
        }
    }

    private func render(synchronously: Bool) {
        guard let sheet, let grip, metalLayer.drawableSize.width > 0, let drawable = metalLayer.nextDrawable(),
              let commands = renderer.queue.makeCommandBuffer() else { return }
        let uniforms = CurlUniforms(
            fold: PageFold(grab: grip.grab, held: held, size: bounds.size), size: bounds.size,
            scale: metalLayer.contentsScale, theme: theme
        )
        renderer.encode(commands, sheet: sheet, uniforms: uniforms, to: drawable.texture)
        frameCount += 1
        metalLayer.presentsWithTransaction = synchronously
        if synchronously {
            commands.commit()
            commands.waitUntilScheduled()
            drawable.present()
        } else {
            commands.present(drawable)
            commands.commit()
        }
    }

    /// `CADisplayLink` 会强引用目标，所以经由一个小对象转发。
    private final class LinkTarget: NSObject {
        private weak var view: PageCurlView?
        init(_ view: PageCurlView) { self.view = view }

        @MainActor @objc func tick(_ link: CADisplayLink) {
            guard let view else { return link.invalidate() }
            view.tick()
        }
    }
}
