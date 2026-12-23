#include <metal_stdlib>
using namespace metal;

// ───────────── 公共部分 ─────────────

struct VertexOut {
    float4 position [[position]];
    float2 uv;
};

/// 一个盖满画布的大三角形，不需要顶点缓冲。
vertex VertexOut lumina_fullscreen_vertex(uint id [[vertex_id]]) {
    float2 uv = float2((id << 1) & 2, id & 2);
    VertexOut out;
    out.position = float4(uv * float2(2.0, -2.0) + float2(-1.0, 1.0), 0.0, 1.0);
    out.uv = uv;
    return out;
}

constexpr sampler linearClamp(filter::linear, address::clamp_to_edge);

// ───────────── Pass 1：Dual-Kawase 模糊 ─────────────

struct BlurUniforms {
    float2 halfPixel;   // 源纹理半个像素对应的 UV
    float spread;
    float padding;
};

fragment float4 lumina_kawase_down(VertexOut in [[stage_in]],
                                   texture2d<float> source [[texture(0)]],
                                   constant BlurUniforms &u [[buffer(0)]]) {
    float2 h = u.halfPixel * u.spread;
    float4 sum = source.sample(linearClamp, in.uv) * 4.0;
    sum += source.sample(linearClamp, in.uv - h);
    sum += source.sample(linearClamp, in.uv + h);
    sum += source.sample(linearClamp, in.uv + float2(h.x, -h.y));
    sum += source.sample(linearClamp, in.uv + float2(-h.x, h.y));
    return sum / 8.0;
}

fragment float4 lumina_kawase_up(VertexOut in [[stage_in]],
                                 texture2d<float> source [[texture(0)]],
                                 constant BlurUniforms &u [[buffer(0)]]) {
    float2 h = u.halfPixel * u.spread;
    float4 sum = source.sample(linearClamp, in.uv + float2(-h.x * 2.0, 0.0));
    sum += source.sample(linearClamp, in.uv + float2(-h.x, h.y)) * 2.0;
    sum += source.sample(linearClamp, in.uv + float2(0.0, h.y * 2.0));
    sum += source.sample(linearClamp, in.uv + float2(h.x, h.y)) * 2.0;
    sum += source.sample(linearClamp, in.uv + float2(h.x * 2.0, 0.0));
    sum += source.sample(linearClamp, in.uv + float2(h.x, -h.y)) * 2.0;
    sum += source.sample(linearClamp, in.uv + float2(0.0, -h.y * 2.0));
    sum += source.sample(linearClamp, in.uv + float2(-h.x, -h.y)) * 2.0;
    return sum / 12.0;
}

// ───────────── Pass 2：液态折射合成 ─────────────

struct GlassUniforms {
    float4 uvRect;        // 玻璃在背景纹理中的位置：origin.xy, size.xy
    float4 tint;          // 主题底色与不透明度
    float4 rim;           // 菲涅尔描边颜色与强度
    float2 size;          // 玻璃尺寸（pt）
    float cornerRadius;
    float bevelWidth;     // 边缘折射带宽度（pt）
    float refraction;     // 最大折射位移（pt）
    float aberration;     // 红蓝通道的 UV 偏移
    float pixel;          // 一个物理像素是多少 pt
    float highlight;      // 顶部柔光强度
};

/// 圆角矩形有向距离场：内部为负，边界为零。
static float roundedBoxSDF(float2 p, float2 halfSize, float radius) {
    float2 q = abs(p) - halfSize + radius;
    return length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - radius;
}

/// 距离场的梯度，即指向外侧的法线。
static float2 roundedBoxNormal(float2 p, float2 halfSize, float radius) {
    const float e = 0.5;
    float2 gradient = float2(
        roundedBoxSDF(p + float2(e, 0), halfSize, radius) - roundedBoxSDF(p - float2(e, 0), halfSize, radius),
        roundedBoxSDF(p + float2(0, e), halfSize, radius) - roundedBoxSDF(p - float2(0, e), halfSize, radius));
    float magnitude = length(gradient);
    return magnitude > 1e-4 ? gradient / magnitude : float2(0.0, -1.0);
}

fragment float4 lumina_glass(VertexOut in [[stage_in]],
                             texture2d<float> blurred [[texture(0)]],
                             texture2d<float> sharp [[texture(1)]],
                             constant GlassUniforms &u [[buffer(0)]]) {
    float2 point = in.uv * u.size;
    float2 halfSize = u.size * 0.5;
    float radius = min(u.cornerRadius, min(halfSize.x, halfSize.y));
    float distance = roundedBoxSDF(point - halfSize, halfSize, radius);

    // 边缘抗锯齿。
    float coverage = 1.0 - smoothstep(-u.pixel, u.pixel * 0.25, distance);
    if (coverage <= 0.0) { return float4(0.0); }

    float2 normal = roundedBoxNormal(point - halfSize, halfSize, radius);
    // 0 = 玻璃中部，1 = 边界。
    float edge = saturate(1.0 + distance / u.bevelWidth);

    // 圆弧形倒角：越靠边弯折越急，像厚玻璃的边缘。
    float bend = 1.0 - sqrt(max(0.0, 1.0 - edge * edge));
    float2 uvPerPoint = u.uvRect.zw / u.size;
    float2 base = u.uvRect.xy + in.uv * u.uvRect.zw;
    float2 offset = -normal * bend * u.refraction * uvPerPoint;
    float2 fringe = normal * u.aberration * edge * edge;

    // 边缘处露出更清晰的背景，折射才看得见；中部保持柔焦，文字才清楚。
    float clarity = mix(0.06, 0.72, smoothstep(0.15, 1.0, edge));
    float2 uv = base + offset;
    float3 soft = float3(blurred.sample(linearClamp, uv + fringe).r,
                         blurred.sample(linearClamp, uv).g,
                         blurred.sample(linearClamp, uv - fringe).b);
    float3 crisp = float3(sharp.sample(linearClamp, uv + fringe).r,
                          sharp.sample(linearClamp, uv).g,
                          sharp.sample(linearClamp, uv - fringe).b);
    float3 color = mix(soft, crisp, clarity);

    // 半透明主题底色；边缘薄一些，让折射透出来。
    float tintAmount = u.tint.a * mix(1.0, 0.55, edge * edge);
    color = mix(color, u.tint.rgb, tintAmount);

    // 顶部柔光带：模拟来自上方的光。
    float band = 1.0 - smoothstep(0.0, min(u.size.y * 0.55, 46.0), point.y);
    color += u.highlight * 0.10 * band;

    // 沿边缘的镜面高光：左上与右下最亮。
    float2 light = normalize(float2(-0.45, -0.9));
    float facing = dot(normal, light);
    float specular = pow(saturate(abs(facing)), 3.0) * pow(edge, 5.0);
    color += u.highlight * 0.22 * specular * (facing > 0.0 ? 1.0 : 0.55);
    // 背光一侧轻微压暗，增加厚度感。
    color *= 1.0 - 0.07 * saturate(-facing) * edge * edge;

    // 1px 菲涅尔内描边。
    float line = smoothstep(-2.0 * u.pixel - 0.6, -u.pixel, distance);
    color = mix(color, u.rim.rgb, u.rim.a * line * (0.55 + 0.45 * abs(facing)));

    return float4(saturate(color) * coverage, coverage);
}
