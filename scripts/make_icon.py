"""生成 App 图标（纯代码绘制，没有使用任何第三方素材）。"""
from PIL import Image, ImageDraw, ImageFilter
import random, math
S = 2048
def lerp(a, b, t): return tuple(int(x + (y - x) * t) for x, y in zip(a, b))
bg = Image.new("RGB", (S, S))
d = ImageDraw.Draw(bg)
for y in range(S):
    d.line([(0, y), (S, y)], fill=lerp((250, 246, 238), (226, 211, 186), y / S))
def page(side):
    # 一侧书页：从书脊向外微微拱起
    pts = []
    cx, top, bottom, w = S / 2, 640, 1500, 640
    for i in range(61):
        t = i / 60
        x = cx + side * w * t
        lift = -110 * math.sin(math.pi * t) + 60 * t
        pts.append((x, top + lift))
    for i in range(60, -1, -1):
        t = i / 60
        x = cx + side * w * t
        lift = -110 * math.sin(math.pi * t) + 60 * t
        pts.append((x, bottom + lift))
    return pts
shadow = Image.new("RGBA", (S, S), (90, 55, 25, 0))
sd = ImageDraw.Draw(shadow)
for side in (-1, 1):
    sd.polygon([(x, y + 70) for x, y in page(side)], fill=(90, 55, 25, 120))
shadow = shadow.filter(ImageFilter.GaussianBlur(60))
im = bg.convert("RGBA"); im.alpha_composite(shadow)
layer = Image.new("RGBA", (S, S), (0, 0, 0, 0)); ld = ImageDraw.Draw(layer)
ld.polygon([(x, y + 34) for x, y in page(-1)], fill=(120, 74, 45, 255))
ld.polygon([(x, y + 34) for x, y in page(1)], fill=(120, 74, 45, 255))
ld.polygon(page(-1), fill=(255, 253, 248, 255))
ld.polygon(page(1), fill=(247, 241, 230, 255))
for side in (-1, 1):
    for r in range(5):
        base = 800 + r * 125
        pts = []
        for i in range(8, 53 if r < 4 else 34):
            t = i / 60
            lift = -110 * math.sin(math.pi * t) + 60 * t
            pts.append((S / 2 + side * 640 * t, base + lift))
        ld.line(pts, fill=(140, 90, 60, 120), width=20, joint="curve")
ld.line([(S / 2, 645), (S / 2, 1530)], fill=(140, 90, 60, 160), width=10)
im.alpha_composite(layer)
# 一颗玻璃感的光点
orb = Image.new("RGBA", (S, S), (0, 0, 0, 0)); od = ImageDraw.Draw(orb)
cx, cy, R = S // 2, 420, 150
for r in range(R, 0, -1):
    t = r / R
    od.ellipse([cx - r, cy - r, cx + r, cy + r], fill=lerp((255, 236, 200), (214, 146, 84), t ** 1.6) + (255,))
od.ellipse([cx - 90, cy - 118, cx + 50, cy - 30], fill=(255, 255, 255, 150))
mask = Image.new("L", (S, S), 0)
ImageDraw.Draw(mask).ellipse([cx - R - 40, cy - R - 40, cx + R + 40, cy + R + 40], fill=170)
glow = Image.new("RGBA", (S, S), (255, 205, 130, 0)); glow.putalpha(mask.filter(ImageFilter.GaussianBlur(80)))
im.alpha_composite(glow); im.alpha_composite(orb)
im.convert("RGB").resize((1024, 1024), Image.LANCZOS).save("Resources/Assets.xcassets/AppIcon.appiconset/AppIcon.png")
