#include <metal_stdlib>
using namespace metal;

// 仿真翻页：把纸绕着一根看不见的圆柱卷起来。
// 不搭三维网格，而是对每个像素反推它落在纸的哪一处，边缘和文字始终清晰。

struct CurlVertexOut {
    float4 position [[position]];
    float2 uv;
};

vertex CurlVertexOut lumina_curl_vertex(uint id [[vertex_id]]) {
    float2 uv = float2((id << 1) & 2, id & 2);
    CurlVertexOut out;
    out.position = float4(uv * float2(2.0, -2.0) + float2(-1.0, 1.0), 0.0, 1.0);
    out.uv = uv;
    return out;
}

struct CurlUniforms {
    float4 paper;    // 纸背的颜色
    float2 size;     // 页面大小（点）
    float2 normal;   // 折痕的朝向，指向被掀起的一侧
    float offset;    // 折痕的位置
    float radius;    // 圆柱半径
    float lift;      // 掀起程度，0 时没有影子
    float dark;      // 夜间主题为 1
    float scale;     // 每点几个像素
    float3 padding;
};

constexpr sampler sheetSampler(filter::linear, address::clamp_to_edge);

/// 到纸边的距离，纸外为正。
static float outside(float2 p, float2 size) {
    float2 d = abs(p - size * 0.5) - size * 0.5;
    return length(max(d, 0.0)) + min(max(d.x, d.y), 0.0);
}

static float bump(float x, float center, float width) {
    float t = (x - center) / width;
    return exp(-t * t);
}

/// 输出带透明度：没有纸的地方只画影子，露出下面真正的那一页。
fragment float4 lumina_page_curl(CurlVertexOut in [[stage_in]],
                                 texture2d<float> sheet [[texture(0)]],
                                 constant CurlUniforms &c [[buffer(0)]]) {
    float2 q = in.uv * c.size;
    float2 n = c.normal;
    float r = max(c.radius, 0.001);
    float u = dot(q, n) - c.offset;
    float bend = clamp(u / r, 0.0, 1.0);
    float angle = asin(bend);
    bool dark = c.dark > 0.5;

    // 投在下一页上的影子：贴着纸卷最深，往外化开。
    float reach = max(u - r, 0.0);
    float beyond = max(outside(q + n * (M_PI_F * 0.5 * r - u), c.size), 0.0);
    float cast = c.lift * ((dark ? 0.62 : 0.27) * exp(-reach / (0.42 * r)) + 0.09 * exp(-reach / (1.9 * r)))
        * exp(-beyond / (1.1 * r));
    float4 color = float4(0.0, 0.0, 0.0, cast);

    // 卷过来的纸背此刻在这个像素上方的哪一处
    float backDistance = u > 0.0 ? r * (M_PI_F - angle) : M_PI_F * r - u;
    float2 back = q + n * (backDistance - u);
    float backEdge = outside(back, c.size);

    // 纸的正面：平放的部分，以及刚开始翘起的部分
    if (u <= r) {
        float2 front = u > 0.0 ? q + n * (r * angle - u) : q;
        float cover = u > 0.0 ? clamp(0.5 - outside(front, c.size) * c.scale, 0.0, 1.0) : 1.0;
        float3 ink = sheet.sample(sheetSampler, front / c.size).rgb;
        ink *= 1.0 - (dark ? 0.5 : 0.38) * bend * bend;
        float gap = max(backEdge, 0.0);
        ink *= 1.0 - c.lift * ((dark ? 0.5 : 0.2) * exp(-gap / (0.34 * r)) + 0.06 * exp(-gap / (1.4 * r)));
        color = color * (1.0 - cover) + float4(ink, 1.0) * cover;
    }

    // 纸的背面：透出一点正面的字
    float cover = clamp(0.5 - backEdge * c.scale, 0.0, 1.0) * clamp((r - u) * c.scale + 0.5, 0.0, 1.0);
    if (cover > 0.0) {
        float3 ink = sheet.sample(sheetSampler, back / c.size).rgb;
        float3 tone = mix(c.paper.rgb, ink, 0.1);
        float shade, shine;
        if (dark) {
            tone = tone * 1.35 + 0.012;
            shade = 1.0 - 0.62 * pow(bend, 2.2);
            shine = 0.05 * bump(u / r, 0.42, 0.26);
        } else {
            tone *= 0.965;
            shade = 1.0 - 0.4 * pow(bend, 2.4);
            shine = 0.045 * bump(u / r, 0.42, 0.24);
        }
        shade *= 1.0 - 0.05 * bump(u / r, -0.55, 0.75);
        float3 lit = clamp(tone * shade + shine * c.lift, 0.0, 1.0);
        color = color * (1.0 - cover) + float4(lit, 1.0) * cover;
    }
    return color;
}
