#!/usr/bin/env python3
"""从双卡叠台设计生成 macOS 原生图标、菜单栏模板与 Windows 图标。"""

import argparse
import json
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

# 保留方案 2 的 220 × 220 坐标，外框由 macOS 原生蒙版处理。
BACK = '<rect x="68" y="38" width="114" height="118" rx="22" fill="#2C2C2C" stroke="#454545" stroke-width="1.5"/>'
FRONT = """<rect x="38" y="64" width="120" height="118" rx="22" fill="#FFFFFF"/>
  <path d="M66 104L90 122L66 140 M100 141H132" fill="none" stroke="#0D0D0D" stroke-width="11" stroke-linecap="round" stroke-linejoin="round"/>
  <circle cx="136" cy="84" r="5.5" fill="#00A240"/>"""


def svg(content: str) -> str:
    return f"""<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 220 220" width="1024" height="1024">
  {content}
</svg>
"""


def build_layer_svgs() -> dict[str, str]:
    return {"deck-top.svg": svg(FRONT), "deck-bottom.svg": svg(BACK)}


def build_icon_json() -> dict:
    return {
        "fill-specializations": [{"value": {"linear-gradient": [
            "display-p3:0.10588,0.10588,0.10588,1.00000",
            "display-p3:0.05490,0.05490,0.05490,1.00000",
        ]}}],
        "groups": [
            {
                "name": name,
                "lighting": "combined",
                "specular": False,
                "shadow": {"kind": "neutral", "opacity": 0.0},
                "translucency": {"enabled": False, "value": 0.0},
                "layers": [{"image-name": name + ".svg", "name": name, "glass": False}],
            }
            for name in ("deck-top", "deck-bottom")
        ],
        "supported-platforms": {"squares": ["macOS"]},
    }


def build_standalone_svg() -> str:
    return svg(f"""<defs>
    <linearGradient id="bg" x1="0" y1="0" x2="0" y2="1">
      <stop offset="0%" stop-color="#1B1B1B"/>
      <stop offset="100%" stop-color="#0E0E0E"/>
    </linearGradient>
  </defs>
  <rect width="220" height="220" rx="50" fill="url(#bg)"/>
  <rect x="0.75" y="0.75" width="218.5" height="218.5" rx="49.25" fill="none" stroke="#FFFFFF" stroke-opacity="0.12" stroke-width="1.5"/>
  {BACK}
  {FRONT}""")


def build_menubar_template_svg() -> str:
    return """<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 18 18" width="18" height="18" fill="none" stroke="#000" stroke-width="1.4" stroke-linecap="round" stroke-linejoin="round">
  <path d="M5.5 4.5V3.5C5.5 2.7 6.2 2 7 2H14.5C15.3 2 16 2.7 16 3.5V11C16 11.8 15.3 12.5 14.5 12.5H13.5"/>
  <rect x="2" y="5.5" width="10.5" height="10.5" rx="2.2" stroke-width="1.5"/>
  <path d="M4.6 9L6.8 10.7L4.6 12.4 M7.8 12.5H10"/>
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
    parser.add_argument("--preview-dir", type=Path, default=ROOT / "build/icon-preview")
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
