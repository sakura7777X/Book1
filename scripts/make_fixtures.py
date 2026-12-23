"""生成测试用的示例书与示例字体。全部内容为本项目原创，可自由分发。"""
import io, math, os, random, zipfile
from PIL import Image, ImageDraw, ImageFilter
from fontTools.fontBuilder import FontBuilder
from fontTools.pens.ttGlyphPen import TTGlyphPen

OUT = os.path.join(os.path.dirname(__file__), "..", "Tests", "Fixtures")
os.makedirs(OUT, exist_ok=True)

SENTENCES = [
    "清晨的雾还没有散，码头上的灯一盏接一盏地熄灭了。",
    "“你真的要走吗？”她把手里的信折了又折，声音很轻。",
    "他没有回答，只是望着远处那艘正在靠岸的旧船。",
    "山路比想象中更长，石阶上长满了青苔，踩上去有些滑。",
    "老人说：“这座桥修了三次，每一次都比上一次更结实。”",
    "风从谷口吹过来，带着松针和雨水的味道……",
    "屋檐下挂着一串铜铃，风一吹，叮叮当当响个不停。",
    "“别怕，”他笑了笑，“天亮之前我们一定能到。”",
    "书页已经泛黄，边角（尤其是最后几页）被人反复翻过。",
    "远处传来钟声，一下，两下，三下；然后一切又安静下来。",
]
def paragraph(seed): return "".join(SENTENCES[(seed * 7 + i * 3) % 10] for i in range(3 + seed % 4))

NAMES = ["雾中的码头", "石桥与旧信", "松针落下之前", "钟声", "靠岸", "长夜将尽", "归途", "山海之间"]
NUM = "一二三四五六七八"

# ── TXT（GBK 编码） ──
text = "《山海旅人》\n作者：林一\n\n"
for c in range(8):
    text += f"第{NUM[c]}章 {NAMES[c]}\r\n\r\n" + "".join(f"　　{paragraph(c * 31 + p)}\r\n" for p in range(26)) + "\r\n"
open(os.path.join(OUT, "《山海旅人》作者：林一.txt"), "wb").write(text.encode("gb18030"))

# ── 插图与封面 ──
def landscape(w, h, seed, night=False):
    r = random.Random(seed)
    im = Image.new("RGB", (w, h)); d = ImageDraw.Draw(im)
    top, bottom = ((28, 38, 66), (92, 84, 110)) if night else ((250, 222, 184), (172, 200, 204))
    for y in range(h):
        t = y / h; d.line([(0, y), (w, y)], fill=tuple(int(a + (b - a) * t) for a, b in zip(top, bottom)))
    cx, cy, cr = int(w * .7), int(h * .28), int(min(w, h) * .09)
    d.ellipse([cx - cr, cy - cr, cx + cr, cy + cr], fill=(255, 246, 224))
    for layer in range(4):
        base = h * (.45 + layer * .14); amp = h * (.13 - layer * .02); p = [r.random() * 6 for _ in range(3)]
        pts = [(x, base - amp * (math.sin(x / w * 5 + p[0]) + .5 * math.sin(x / w * 11 + p[1]) + .25 * math.sin(x / w * 23 + p[2]))) for x in range(0, w + 8, 8)]
        k = layer / 3; c0, c1 = ((74, 78, 110), (20, 24, 40)) if night else ((132, 160, 158), (44, 74, 72))
        d.polygon(pts + [(w, h), (0, h)], fill=tuple(int(a + (b - a) * k) for a, b in zip(c0, c1)))
    return im.filter(ImageFilter.GaussianBlur(.6))
def jpeg(im):
    b = io.BytesIO(); im.save(b, "JPEG", quality=86); return b.getvalue()

cover = landscape(720, 1000, 5, night=True)

# ── EPUB ──
HEAD = '<?xml version="1.0" encoding="utf-8"?>\n<!DOCTYPE html>\n<html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops" xml:lang="zh-CN" lang="zh-CN"><head><title>{t}</title><link rel="stylesheet" type="text/css" href="style.css"/></head><body>{b}</body></html>'
files = {}
files["OEBPS/style.css"] = "body{font-family:serif;margin:5%}p{text-indent:0;margin:1em 0;color:#333}.note{font-size:.85em}.center{text-align:center}a{color:blue}"
files["OEBPS/cover.xhtml"] = HEAD.format(t="封面", b='<div class="center"><img src="cover.jpg" alt="封面"/></div>')
manifest = spine = nav = ""
for c in range(6):
    body = f"<h2>第{NUM[c]}章 {NAMES[c]}</h2>"
    for p in range(16):
        body += f"<p>{paragraph(c * 17 + p + 3)}</p>"
        if p == 2 and c % 2 == 0: body += f'<p><img src="art{c}.jpg" alt="插图"/></p><p class="center">图 {c + 1}　远山</p>'
        if p == 5 and c == 0: body += '<p>这座桥的来历另有说法<a epub:type="noteref" href="#n1">[注]</a>，也可以先看<a href="c3.xhtml">第三章</a>。</p>'
    if c == 0: body += '<aside epub:type="footnote" id="n1" class="note"><p>据当地人说，桥是三兄弟修的。</p></aside>'
    if c % 2 == 0: files[f"OEBPS/art{c}.jpg"] = jpeg(landscape(1000, 640, c + 20)); manifest += f'<item id="art{c}" href="art{c}.jpg" media-type="image/jpeg"/>'
    files[f"OEBPS/c{c + 1}.xhtml"] = HEAD.format(t=NAMES[c], b=body)
    manifest += f'<item id="c{c + 1}" href="c{c + 1}.xhtml" media-type="application/xhtml+xml"/>'; spine += f'<itemref idref="c{c + 1}"/>'
li = lambda c: f'<li><a href="c{c + 1}.xhtml">第{NUM[c]}章 {NAMES[c]}</a></li>'
nav = '<nav epub:type="toc"><ol><li><a href="c1.xhtml">上卷</a><ol>' + "".join(map(li, range(3))) + '</ol></li><li><a href="c4.xhtml">下卷</a><ol>' + "".join(map(li, range(3, 6))) + "</ol></li></ol></nav>"
files["OEBPS/nav.xhtml"] = HEAD.format(t="目录", b=nav)
files["OEBPS/cover.jpg"] = jpeg(cover)
files["OEBPS/content.opf"] = f'''<?xml version="1.0" encoding="utf-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="id"><metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:identifier id="id">urn:uuid:6c756d69-6e61-4000-8000-000000000001</dc:identifier><dc:title>远山来信</dc:title><dc:creator>林一</dc:creator><dc:language>zh-CN</dc:language><meta property="dcterms:modified">2026-12-24T00:00:00Z</meta></metadata>
<manifest><item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/><item id="css" href="style.css" media-type="text/css"/><item id="cover-image" href="cover.jpg" media-type="image/jpeg" properties="cover-image"/><item id="cover" href="cover.xhtml" media-type="application/xhtml+xml"/>{manifest}</manifest><spine><itemref idref="cover"/>{spine}</spine></package>'''
files["META-INF/container.xml"] = '<?xml version="1.0"?><container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles></container>'
def info(name, method):
    z = zipfile.ZipInfo(name, (2026, 12, 24, 0, 0, 0)); z.compress_type = method; return z
with zipfile.ZipFile(os.path.join(OUT, "远山来信.epub"), "w") as z:
    z.writestr(info("mimetype", zipfile.ZIP_STORED), "application/epub+zip")
    for name, data in files.items(): z.writestr(info(name, zipfile.ZIP_DEFLATED), data)

# ── 只有几个方块字母的迷你字体，用来测试“导入字体” ──
def box(w):
    pen = TTGlyphPen(None)
    for x0, y0, x1, y1 in [(60, 0, w - 60, 700)]:
        pen.moveTo((x0, y0)); pen.lineTo((x0, y1)); pen.lineTo((x1, y1)); pen.lineTo((x1, y0)); pen.closePath()
    return pen.glyph()
order = [".notdef", "space"] + [chr(c) for c in range(65, 91)]
fb = FontBuilder(1000, isTTF=True); fb.setupGlyphOrder(order)
fb.setupCharacterMap({32: "space", **{c: chr(c) for c in range(65, 91)}, **{c + 32: chr(c) for c in range(65, 91)}})
fb.setupGlyf({g: TTGlyphPen(None).glyph() if g == "space" else box(600) for g in order})
fb.setupHorizontalMetrics({g: (600, 60) for g in order}); fb.setupHorizontalHeader(ascent=800, descent=-200)
fb.setupNameTable({"familyName": "Lumina Test", "styleName": "Regular", "psName": "LuminaTest-Regular", "fullName": "Lumina Test Regular", "uniqueFontIdentifier": "LuminaTest-1"})
fb.setupOS2(sTypoAscender=800, sTypoDescender=-200, usWinAscent=800, usWinDescent=200); fb.setupPost()
fb.save(os.path.join(OUT, "LuminaTest.ttf"))
