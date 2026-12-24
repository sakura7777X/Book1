import Metal
import simd
import UIKit

/// 与 `LiquidGlass.metal` 中的结构体逐字段对应。
struct GlassUniforms {
    var uvRect: SIMD4<Float>
    var tint: SIMD4<Float>
    var rim: SIMD4<Float>
    var size: SIMD2<Float>
    var cornerRadius: Float
    var bevelWidth: Float
    var refraction: Float
    var aberration: Float
    var pixel: Float
    var highlight: Float
}

struct BlurUniforms {
    var halfPixel: SIMD2<Float>
    var spread: Float
    var padding: Float = 0
}

/// 全 App 共用一份 Metal 设备与管线。设备不支持 Metal 时为 nil，界面自动退回普通半透明面板。
final class GlassRenderer {
    static let shared = GlassRenderer()

    let device: any MTLDevice
    let queue: any MTLCommandQueue
    let glassPipeline: any MTLRenderPipelineState
    let downPipeline: any MTLRenderPipelineState
    let upPipeline: any MTLRenderPipelineState

    private init?() {
        guard
            let device = MTLCreateSystemDefaultDevice(),
            let queue = device.makeCommandQueue(),
            let library = device.makeDefaultLibrary(),
            let vertex = library.makeFunction(name: "lumina_fullscreen_vertex")
        else { return nil }

        func pipeline(_ name: String, blending: Bool) -> (any MTLRenderPipelineState)? {
            let descriptor = MTLRenderPipelineDescriptor()
            descriptor.label = name
            descriptor.vertexFunction = vertex
            descriptor.fragmentFunction = library.makeFunction(name: name)
            guard descriptor.fragmentFunction != nil, let attachment = descriptor.colorAttachments[0] else { return nil }
            attachment.pixelFormat = .bgra8Unorm
            attachment.isBlendingEnabled = blending
            if blending {
                // 片元输出已预乘 alpha。
                attachment.sourceRGBBlendFactor = .one
                attachment.sourceAlphaBlendFactor = .one
                attachment.destinationRGBBlendFactor = .oneMinusSourceAlpha
                attachment.destinationAlphaBlendFactor = .oneMinusSourceAlpha
            }
            return try? device.makeRenderPipelineState(descriptor: descriptor)
        }
        guard
            let glass = pipeline("lumina_glass", blending: true),
            let down = pipeline("lumina_kawase_down", blending: false),
            let up = pipeline("lumina_kawase_up", blending: false)
        else { return nil }
        self.device = device
        self.queue = queue
        glassPipeline = glass
        downPipeline = down
        upPipeline = up
    }
}
