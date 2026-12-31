#!/usr/bin/env python3
"""
Lumo CodexDeck 品牌图标全端构建脚本（极简立体叠层 Deck 几何美学）
- 设计语言：克制、高级、零花哨霓虹——深邃 Apple 钛金曜石底 + 三层悬浮等轴测液态玻璃叠卡（Deck）
- 完美兼容所有皮肤配色（经典蓝 / 青黛竹韵 / 樱花 / 黑金），16px~1024px 全尺寸极简高辨识度
- 生成 Apple Icon Composer 矢量分层包 (icons/AppIcon.icon)
- 调用 Xcode actool 编译 macOS 26/27 原生 Liquid Glass Assets.car（零灰框）+ AppIcon.icns
- 导出同源极简三叠层菜单栏模板图标 (MenuBarIcon@1x/2x/3x.png) 与 Windows AppIcon.ico/png
"""

import argparse
import json
import math
import os
import shutil
import struct
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
XCODE_DEV = Path.home() / "Applications/Xcode-27.3/Xcode.app/Contents/Developer"
ICTOOL = Path.home() / "Applications/Xcode-27.3/Xcode.app/Contents/Applications/Icon Composer.app/Contents/Executables/ictool"

CX, CY = 512.0, 512.0


def rounded_polygon_path(pts: list[tuple[float, float]], corner_r: float) -> str:
    """将任意凸多边形顶点平滑倒圆角为精确连续闭合 SVG 路径。"""
    n = len(pts)
    cmds = []
    for i in range(n):
        p_prev = pts[(i - 1) % n]
        p_curr = pts[i]
        p_next = pts[(i + 1) % n]

        v1x, v1y = p_prev[0] - p_curr[0], p_prev[1] - p_curr[1]
        v2x, v2y = p_next[0] - p_curr[0], p_next[1] - p_curr[1]
        l1 = math.hypot(v1x, v1y)
        l2 = math.hypot(v2x, v2y)
        r = min(corner_r, l1 * 0.42, l2 * 0.42)

        a = (p_curr[0] + v1x / l1 * r, p_curr[1] + v1y / l1 * r)
        b = (p_curr[0] + v2x / l2 * r, p_curr[1] + v2y / l2 * r)

        if i == 0:
            cmds.append(f"M {a[0]:.2f} {a[1]:.2f}")
        else:
            cmds.append(f"L {a[0]:.2f} {a[1]:.2f}")
        cmds.append(f"Q {p_curr[0]:.2f} {p_curr[1]:.2f} {b[0]:.2f} {b[1]:.2f}")
    cmds.append("Z")
    return " ".join(cmds)


def iso_card_points(cx: float, cy: float, rx: float, ry: float) -> list[tuple[float, float]]:
    """标准等轴测菱形圆角板（水平半宽 rx，垂直半高 ry）。"""
    return [
        (cx, cy - ry),       # 顶
        (cx + rx, cy),       # 右
        (cx, cy + ry),       # 底
        (cx - rx, cy),       # 左
    ]


def superellipse_path(cx: float, cy: float, half_size: float, n: float = 4.8, steps: int = 128) -> str:
    pts = []
    for i in range(steps):
        t = 2.0 * math.pi * i / steps
        ct, st = math.cos(t), math.sin(t)
        x = cx + half_size * (1 if ct >= 0 else -1) * (abs(ct) ** (2.0 / n))
        y = cy + half_size * (1 if st >= 0 else -1) * (abs(st) ** (2.0 / n))
        pts.append(f"{x:.2f} {y:.2f}")
    return "M " + " L ".join(pts) + " Z"


def build_layer_svgs() -> dict[str, str]:
    """
    三层极简悬浮等轴测玻璃叠卡（Pure Architectural Stacked Deck）：
    - 无任何多余中心色块/贴纸/字符——纯靠三片精雕等轴测玻璃平面与空间光感成就高级辨识度
    - Bottom Deck: 沉稳深钛灰半透明基底
    - Middle Deck: 清透光学蓝银玻璃夹层（自带一抹克制的简光冷调折射）
    - Top Deck: 纯净无瑕陶瓷白主工作台面
    """
    rx = 336.0
    ry = 190.0
    cr = 66.0

    # 垂直居中三层错落：y = 636 (底), 514 (中), 392 (顶)
    bot_d = rounded_polygon_path(iso_card_points(CX, 636.0, rx, ry), cr)
    mid_d = rounded_polygon_path(iso_card_points(CX, 514.0, rx, ry), cr)
    top_d = rounded_polygon_path(iso_card_points(CX, 392.0, rx, ry), cr)

    layer_bottom = f"""<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1024 1024" width="1024" height="1024">
  <defs>
    <linearGradient id="botGrad" x1="200" y1="490" x2="820" y2="800" gradientUnits="userSpaceOnUse">
      <stop offset="0%" stop-color="#586780"/>
      <stop offset="100%" stop-color="#2D3648"/>
    </linearGradient>
  </defs>
  <path d="{bot_d}" fill="url(#botGrad)"/>
</svg>
"""

    layer_middle = f"""<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1024 1024" width="1024" height="1024">
  <defs>
    <linearGradient id="midGrad" x1="220" y1="350" x2="820" y2="680" gradientUnits="userSpaceOnUse">
      <stop offset="0%" stop-color="#A5C8FF"/>
      <stop offset="52%" stop-color="#6B94D8"/>
      <stop offset="100%" stop-color="#4565A3"/>
    </linearGradient>
  </defs>
  <path d="{mid_d}" fill="url(#midGrad)"/>
</svg>
"""

    layer_top = f"""<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1024 1024" width="1024" height="1024">
  <defs>
    <linearGradient id="topGrad" x1="260" y1="210" x2="760" y2="570" gradientUnits="userSpaceOnUse">
      <stop offset="0%" stop-color="#FFFFFF"/>
      <stop offset="68%" stop-color="#F2F6FC"/>
      <stop offset="100%" stop-color="#DDE6F3"/>
    </linearGradient>
  </defs>
  <path d="{top_d}" fill="url(#topGrad)"/>
</svg>
"""

    return {
        "deck-bottom.svg": layer_bottom,
        "deck-middle.svg": layer_middle,
        "deck-top.svg": layer_top,
    }


def build_icon_json() -> dict:
    """
    Apple Icon Composer 26/27 原生分层配置：
    - 满幅钛金深空石墨渐变底板（中性高级、百搭所有主题，零灰框！）
    - 纯粹 3 层独立 Liquid Glass 折射叠卡，无多余装饰，原生呈现空间纵深与折光高光
    """
    return {
        "fill-specializations": [
            {
                "value": {
                    "linear-gradient": [
                        "display-p3:0.13500,0.15000,0.18800,1.00000",
                        "display-p3:0.06200,0.07000,0.09200,1.00000",
                    ]
                }
            },
            {
                "appearance": "dark",
                "value": {
                    "linear-gradient": [
                        "display-p3:0.09500,0.10500,0.13200,1.00000",
                        "display-p3:0.03600,0.04000,0.05500,1.00000",
                    ]
                },
            },
            {
                "appearance": "tinted",
                "value": {
                    "linear-gradient": [
                        "display-p3:0.14000,0.15500,0.18500,1.00000",
                        "display-p3:0.06500,0.07200,0.09000,1.00000",
                    ]
                },
            },
        ],
        "groups": [
            # 顶层主卡：纯净陶瓷白悬浮工作台
            {
                "name": "DeckTop",
                "lighting": "combined",
                "specular": True,
                "shadow": {"kind": "neutral", "opacity": 0.48},
                "translucency": {"enabled": False, "value": 0.0},
                "layers": [
                    {
                        "image-name": "deck-top.svg",
                        "name": "deck-top",
                        "glass": True,
                        "opacity": 1.0,
                    }
                ],
            },
            # 中层卡：清透光学蓝银玻璃夹层
            {
                "name": "DeckMiddle",
                "lighting": "combined",
                "specular": True,
                "shadow": {"kind": "layer-color", "opacity": 0.48},
                "translucency": {"enabled": True, "value": 0.30},
                "layers": [
                    {
                        "image-name": "deck-middle.svg",
                        "name": "deck-middle",
                        "glass": True,
                        "opacity": 0.92,
                    }
                ],
            },
            # 底层卡：钛灰基底景深层
            {
                "name": "DeckBottom",
                "lighting": "combined",
                "specular": True,
                "shadow": {"kind": "neutral", "opacity": 0.42},
                "translucency": {"enabled": True, "value": 0.42},
                "layers": [
                    {
                        "image-name": "deck-bottom.svg",
                        "name": "deck-bottom",
                        "glass": True,
                        "opacity": 0.84,
                    }
                ],
            },
        ],
        "supported-platforms": {
            "squares": ["macOS"],
        },
    }


def build_standalone_svg() -> str:
    rx, ry, cr = 336.0, 190.0, 66.0
    bot_d = rounded_polygon_path(iso_card_points(CX, 636.0, rx, ry), cr)
    mid_d = rounded_polygon_path(iso_card_points(CX, 514.0, rx, ry), cr)
    top_d = rounded_polygon_path(iso_card_points(CX, 392.0, rx, ry), cr)
    outer_squircle = superellipse_path(CX, CY, half_size=462.0, n=4.8)

    return f"""<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1024 1024" width="1024" height="1024">
  <defs>
    <clipPath id="squircleClip"><path d="{outer_squircle}"/></clipPath>
    <linearGradient id="bgGrad" x1="512" y1="50" x2="512" y2="974" gradientUnits="userSpaceOnUse">
      <stop offset="0%" stop-color="#222630"/>
      <stop offset="100%" stop-color="#101218"/>
    </linearGradient>
    <linearGradient id="botGrad" x1="200" y1="490" x2="820" y2="800" gradientUnits="userSpaceOnUse">
      <stop offset="0%" stop-color="#586780"/>
      <stop offset="100%" stop-color="#2D3648"/>
    </linearGradient>
    <linearGradient id="midGrad" x1="220" y1="350" x2="820" y2="680" gradientUnits="userSpaceOnUse">
      <stop offset="0%" stop-color="#A5C8FF"/>
      <stop offset="52%" stop-color="#6B94D8"/>
      <stop offset="100%" stop-color="#4565A3"/>
    </linearGradient>
    <linearGradient id="topGrad" x1="260" y1="210" x2="760" y2="570" gradientUnits="userSpaceOnUse">
      <stop offset="0%" stop-color="#FFFFFF"/>
      <stop offset="100%" stop-color="#DDE6F3"/>
    </linearGradient>
  </defs>
  <g clip-path="url(#squircleClip)">
    <rect width="1024" height="1024" fill="url(#bgGrad)"/>
    <path d="{bot_d}" fill="url(#botGrad)" opacity="0.86"/>
    <path d="{mid_d}" fill="url(#midGrad)" opacity="0.92"/>
    <path d="{top_d}" fill="url(#topGrad)"/>
  </g>
</svg>
"""


def build_menubar_template_svg() -> str:
    """
    同源极简三叠层菜单栏单色模板图标（17pt 光学加粗，像原生 Apple SF Symbol 一样干净锐利）。
    """
    top_d = rounded_polygon_path(iso_card_points(512.0, 344.0, 380.0, 212.0), 68.0)
    return f"""<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1024 1024" width="1024" height="1024">
  <path d="{top_d}" fill="#000000"/>
  <path d="M 164 532 L 512 728 L 860 532" fill="none" stroke="#000000" stroke-width="86" stroke-linecap="round" stroke-linejoin="round"/>
  <path d="M 164 708 L 512 904 L 860 708" fill="none" stroke="#000000" stroke-width="86" stroke-linecap="round" stroke-linejoin="round"/>
</svg>
"""


def write_icon_bundle(bundle_dir: Path) -> None:
    assets_dir = bundle_dir / "Assets"
    if bundle_dir.exists():
        shutil.rmtree(bundle_dir)
    assets_dir.mkdir(parents=True, exist_ok=True)
    for name, content in build_layer_svgs().items():
        (assets_dir / name).write_text(content, encoding="utf-8")
    (bundle_dir / "icon.json").write_text(
        json.dumps(build_icon_json(), indent=2, ensure_ascii=False) + "\n",
        encoding="utf-8",
    )


def render_ictool_previews(bundle_dir: Path, preview_dir: Path) -> dict[str, Path]:
    preview_dir.mkdir(parents=True, exist_ok=True)
    outputs = {}
    renditions = [
        ("default", "Default", []),
        ("dark", "Dark", []),
        ("clear-light", "ClearLight", []),
        ("clear-dark", "ClearDark", []),
        ("tinted-dark", "TintedDark", ["--tint-color", "0.55", "--tint-strength", "0.70"]),
    ]
    for slug, rend, extra in renditions:
        out_png = preview_dir / f"icon-mac27-{slug}.png"
        cmd = [
            str(ICTOOL),
            str(bundle_dir),
            "--export-image",
            "--output-file", str(out_png),
            "--platform", "macOS",
            "--rendition", rend,
            "--width", "512",
            "--height", "512",
            "--scale", "2",
            "--design-generation", "27",
            *extra,
        ]
        subprocess.run(cmd, check=True)
        outputs[slug] = out_png
    return outputs


def compile_assets_car_and_icns(bundle_dir: Path, out_dir: Path) -> tuple[Path, Path]:
    out_dir.mkdir(parents=True, exist_ok=True)
    env = os.environ.copy()
    env["DEVELOPER_DIR"] = str(XCODE_DEV)
    partial_plist = out_dir / "partial-icon.plist"
    cmd = [
        "xcrun", "actool",
        str(bundle_dir),
        "--compile", str(out_dir),
        "--output-format", "human-readable-text",
        "--notices", "--warnings", "--errors",
        "--output-partial-info-plist", str(partial_plist),
        "--app-icon", "AppIcon",
        "--include-all-app-icons",
        "--enable-on-demand-resources", "NO",
        "--development-region", "zh_CN",
        "--target-device", "mac",
        "--minimum-deployment-target", "13.0",
        "--platform", "macosx",
    ]
    res = subprocess.run(cmd, env=env, capture_output=True, text=True)
    print(res.stdout)
    if res.returncode != 0:
        print(res.stderr, file=sys.stderr)
        raise RuntimeError(f"actool failed with code {res.returncode}")
    if partial_plist.exists():
        partial_plist.unlink()
    return out_dir / "Assets.car", out_dir / "AppIcon.icns"


def rasterize_svg(svg_path: Path, out_png: Path, size: int) -> None:
    swift_code = f'''
import AppKit
import WebKit

class Loader: NSObject, WKNavigationDelegate {{
    let outPath: String
    let size: Int
    var webView: WKWebView!
    init(outPath: String, size: Int) {{
        self.outPath = outPath
        self.size = size
    }}
    func start(svgPath: String) {{
        let config = WKWebViewConfiguration()
        webView = WKWebView(frame: NSRect(x: 0, y: 0, width: size, height: size), configuration: config)
        webView.setValue(false, forKey: "drawsBackground")
        webView.navigationDelegate = self
        let svg = try! String(contentsOfFile: svgPath, encoding: .utf8)
        let html = """
        <!doctype html><html><head><style>
        html,body{{margin:0;padding:0;width:\\(size)px;height:\\(size)px;background:transparent;overflow:hidden;}}
        svg{{display:block;width:\\(size)px;height:\\(size)px;}}
        </style></head><body>\\(svg)</body></html>
        """
        webView.loadHTMLString(html, baseURL: nil)
    }}
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {{
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {{
            let snap = WKSnapshotConfiguration()
            snap.rect = CGRect(x: 0, y: 0, width: self.size, height: self.size)
            snap.snapshotWidth = NSNumber(value: self.size)
            webView.takeSnapshot(with: snap) {{ img, err in
                guard let img = img else {{ exit(1) }}
                var rect = NSRect(x: 0, y: 0, width: self.size, height: self.size)
                guard let cg = img.cgImage(forProposedRect: &rect, context: nil, hints: nil) else {{ exit(2) }}
                let cs = CGColorSpaceCreateDeviceRGB()
                let ctx = CGContext(data: nil, width: self.size, height: self.size, bitsPerComponent: 8, bytesPerRow: 0, space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
                ctx.interpolationQuality = .high
                ctx.draw(cg, in: CGRect(x: 0, y: 0, width: self.size, height: self.size))
                let rep = NSBitmapImageRep(cgImage: ctx.makeImage()!)
                try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: self.outPath))
                exit(0)
            }}
        }}
    }}
}}
let app = NSApplication.shared
app.setActivationPolicy(.prohibited)
let loader = Loader(outPath: "{out_png}", size: {size})
loader.start(svgPath: "{svg_path}")
app.run()
'''
    with tempfile.NamedTemporaryFile("w", suffix=".swift", delete=False) as tf:
        tf.write(swift_code)
        swift_file = tf.name
    try:
        env = os.environ.copy()
        env["DEVELOPER_DIR"] = str(XCODE_DEV)
        subprocess.run(["xcrun", "swift", swift_file], env=env, check=True)
    finally:
        os.unlink(swift_file)


def resize_png_sips(src_png: Path, dst_png: Path, size: int) -> None:
    dst_png.parent.mkdir(parents=True, exist_ok=True)
    shutil.copy2(src_png, dst_png)
    subprocess.run(
        ["sips", "-z", str(size), str(size), str(dst_png), "--out", str(dst_png)],
        check=True,
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
    )


def build_windows_ico(src_1024_png: Path, out_ico: Path) -> None:
    sizes = [16, 24, 32, 48, 64, 128, 256]
    images: list[tuple[int, bytes]] = []
    with tempfile.TemporaryDirectory() as td:
        for sz in sizes:
            p = Path(td) / f"icon_{sz}.png"
            resize_png_sips(src_1024_png, p, sz)
            images.append((sz, p.read_bytes()))
    header = struct.pack("<HHH", 0, 1, len(images))
    entries = bytearray()
    payload = bytearray()
    offset = 6 + 16 * len(images)
    for sz, png_bytes in images:
        dim = 0 if sz >= 256 else sz
        entries.extend(struct.pack("<BBBBHHII", dim, dim, 0, 0, 1, 32, len(png_bytes), offset))
        payload.extend(png_bytes)
        offset += len(png_bytes)
    out_ico.parent.mkdir(parents=True, exist_ok=True)
    out_ico.write_bytes(header + bytes(entries) + bytes(payload))


def make_contact_sheet(previews: dict[str, Path], menubar_png: Path, out_sheet: Path) -> None:
    swift_code = f'''
import AppKit

func load(_ path: String) -> CGImage {{
    let img = NSImage(contentsOfFile: path)!
    var rect = NSRect(origin: .zero, size: img.size)
    return img.cgImage(forProposedRect: &rect, context: nil, hints: nil)!
}}

let W = 1600, H = 980
let cs = CGColorSpaceCreateDeviceRGB()
let ctx = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: 0, space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
ctx.interpolationQuality = .high

ctx.setFillColor(CGColor(red: 0.93, green: 0.95, blue: 0.97, alpha: 1))
ctx.fill(CGRect(x: 0, y: 0, width: W, height: H))
ctx.setFillColor(CGColor(red: 0.11, green: 0.12, blue: 0.16, alpha: 1))
ctx.fill(CGRect(x: 0, y: 0, width: W, height: 470))

let items: [(String, CGRect)] = [
    ("{previews['default']}", CGRect(x: 60, y: 540, width: 320, height: 320)),
    ("{previews['clear-light']}", CGRect(x: 440, y: 540, width: 320, height: 320)),
    ("{previews['default']}", CGRect(x: 840, y: 690, width: 128, height: 128)),
    ("{previews['dark']}", CGRect(x: 60, y: 80, width: 320, height: 320)),
    ("{previews['clear-dark']}", CGRect(x: 440, y: 80, width: 320, height: 320)),
    ("{previews['tinted-dark']}", CGRect(x: 820, y: 80, width: 320, height: 320)),
]
for (path, rect) in items {{ ctx.draw(load(path), in: rect) }}
let defImg = load("{previews['default']}")
ctx.draw(defImg, in: CGRect(x: 1010, y: 720, width: 64, height: 64))
ctx.draw(defImg, in: CGRect(x: 1110, y: 736, width: 34, height: 34))

// 模拟暗色 Dock
ctx.setFillColor(CGColor(red: 0.22, green: 0.24, blue: 0.30, alpha: 0.85))
ctx.addPath(CGPath(roundedRect: CGRect(x: 1200, y: 120, width: 330, height: 120), cornerWidth: 28, cornerHeight: 28, transform: nil))
ctx.fillPath()
ctx.draw(defImg, in: CGRect(x: 1235, y: 138, width: 84, height: 84))
ctx.draw(load("{previews['dark']}"), in: CGRect(x: 1340, y: 138, width: 84, height: 84))
ctx.draw(load("{previews['clear-dark']}"), in: CGRect(x: 1435, y: 148, width: 64, height: 64))

// 菜单栏模拟（浅色条 + 深色条）
let mbImg = load("{menubar_png}")
ctx.setFillColor(CGColor(red: 0.96, green: 0.97, blue: 0.99, alpha: 1))
ctx.fill(CGRect(x: 1200, y: 740, width: 320, height: 64))
ctx.draw(mbImg, in: CGRect(x: 1230, y: 754, width: 36, height: 36))
ctx.draw(mbImg, in: CGRect(x: 1295, y: 763, width: 18, height: 18))

ctx.setFillColor(CGColor(red: 0.14, green: 0.16, blue: 0.21, alpha: 1))
ctx.fill(CGRect(x: 1200, y: 650, width: 320, height: 64))
ctx.saveGState()
ctx.clip(to: CGRect(x: 1230, y: 664, width: 36, height: 36), mask: mbImg)
ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.96))
ctx.fill(CGRect(x: 1230, y: 664, width: 36, height: 36))
ctx.restoreGState()
ctx.saveGState()
ctx.clip(to: CGRect(x: 1295, y: 673, width: 18, height: 18), mask: mbImg)
ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.96))
ctx.fill(CGRect(x: 1295, y: 673, width: 18, height: 18))
ctx.restoreGState()

let rep = NSBitmapImageRep(cgImage: ctx.makeImage()!)
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "{out_sheet}"))
'''
    with tempfile.NamedTemporaryFile("w", suffix=".swift", delete=False) as tf:
        tf.write(swift_code)
        swift_file = tf.name
    try:
        env = os.environ.copy()
        env["DEVELOPER_DIR"] = str(XCODE_DEV)
        subprocess.run(["xcrun", "swift", swift_file], env=env, check=True)
    finally:
        os.unlink(swift_file)


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--preview-only", action="store_true")
    parser.add_argument("--preview-dir", type=Path, default=Path("/tmp/codexdeck-icon-preview"))
    args = parser.parse_args()

    if args.preview_only:
        bundle_dir = args.preview_dir / "AppIcon.icon"
        write_icon_bundle(bundle_dir)
        previews = render_ictool_previews(bundle_dir, args.preview_dir)
        mb_svg = args.preview_dir / "MenuBarIcon.svg"
        mb_svg.write_text(build_menubar_template_svg(), encoding="utf-8")
        mb_54 = args.preview_dir / "MenuBarIcon@3x.png"
        rasterize_svg(mb_svg, mb_54, 54)
        sheet = args.preview_dir / "contact-sheet.png"
        make_contact_sheet(previews, mb_54, sheet)
        print("PREVIEW_OK:", sheet)
        return

    bundle_dir = ROOT / "icons/AppIcon.icon"
    write_icon_bundle(bundle_dir)

    with tempfile.TemporaryDirectory() as td:
        tmp = Path(td)
        car_path, icns_path = compile_assets_car_and_icns(bundle_dir, tmp / "compiled")
        shutil.copy2(car_path, ROOT / "assets/Assets.car")
        shutil.copy2(icns_path, ROOT / "assets/AppIcon.icns")

        previews = render_ictool_previews(bundle_dir, args.preview_dir)
        shutil.copy2(previews["default"], ROOT / "assets/app-icon.png")
        shutil.copy2(previews["default"], ROOT / "assets/redesign/app-icon.png")
        (ROOT / "assets/app-icon.svg").write_text(build_standalone_svg(), encoding="utf-8")

        build_windows_ico(previews["default"], ROOT / "windows/Assets/AppIcon.ico")
        resize_png_sips(previews["default"], ROOT / "windows/Assets/AppIcon.png", 256)

        mb_svg = tmp / "MenuBarIcon.svg"
        mb_svg.write_text(build_menubar_template_svg(), encoding="utf-8")
        rasterize_svg(mb_svg, ROOT / "assets/redesign/MenuBarIcon@3x.png", 54)
        rasterize_svg(mb_svg, ROOT / "assets/redesign/MenuBarIcon@2x.png", 36)
        rasterize_svg(mb_svg, ROOT / "assets/redesign/MenuBarIcon.png", 18)

        sheet = args.preview_dir / "contact-sheet.png"
        make_contact_sheet(previews, ROOT / "assets/redesign/MenuBarIcon@3x.png", sheet)

    print("ALL_BRAND_ICONS_BUILT_OK")


if __name__ == "__main__":
    main()
