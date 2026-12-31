#!/usr/bin/env python3
"""
Lumo CodexDeck 3.0 品牌图标全端构建脚本
- 生成 Apple Icon Composer 原生分层矢量包 (icons/AppIcon.icon)
- 调用 Xcode actool 编译 macOS 26/27 原生 Liquid Glass Assets.car + macOS 13-15 兜底 AppIcon.icns
- 调用 Icon Composer ictool 渲染 Default / Dark / Clear / Tinted 真实系统效果预览图
- 导出 macOS 菜单栏模板图标 (MenuBarIcon@1x/2x/3x.png)
- 导出 Windows 多分辨率 AppIcon.ico (16~256px) 与主窗头标 AppIcon.png
- 导出文档展示用 assets/app-icon.png 与 assets/app-icon.svg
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

# 几何参数 (1024x1024 满幅画布，遵循 Apple HIG 2026/2027 Liquid Glass 图标规范)
CX, CY = 512.0, 512.0
RING_R = 352.0
RING_W = 74.0
TRACK_W = 56.0

# 顶部右上角 (-45°) 留出约 90° 星芒呼吸缺口：从 0°(3点钟) 顺时针扫到 270°(12点钟) (270° 液态能量星环)
# 能量从右下方蓄能顺时针充盈至正上方，最终指向右上角 Lumo 简光星芒
ARC_START_DEG = 2.0      # 右侧 3 点钟下方一点
ARC_END_DEG = 268.0      # 正上方 12 点钟左侧一点
STAR_ANGLE_DEG = -45.0   # 正右上角 45° 缺口中心


def polar(cx: float, cy: float, r: float, deg: float) -> tuple[float, float]:
    rad = math.radians(deg)
    return (cx + r * math.cos(rad), cy + r * math.sin(rad))


def arc_segment_path(cx: float, cy: float, r: float, start_deg: float, end_deg: float) -> str:
    x1, y1 = polar(cx, cy, r, start_deg)
    x2, y2 = polar(cx, cy, r, end_deg)
    sweep = (end_deg - start_deg) % 360.0
    large = 1 if sweep > 180.0 else 0
    return f"M {x1:.2f} {y1:.2f} A {r:.2f} {r:.2f} 0 {large} 1 {x2:.2f} {y2:.2f}"


def closed_arc_band_path(cx: float, cy: float, r: float, width: float, start_deg: float, end_deg: float) -> str:
    """将圆角圆弧展开为纯闭合填充路径（无 stroke 依赖，actool / CoreSVG 渲染 100% 锐利且完美支持 Liquid Glass 折射边缘）。"""
    ro = r + width / 2.0
    ri = r - width / 2.0
    cap_r = width / 2.0

    ox1, oy1 = polar(cx, cy, ro, start_deg)
    ox2, oy2 = polar(cx, cy, ro, end_deg)
    ix1, iy1 = polar(cx, cy, ri, start_deg)
    ix2, iy2 = polar(cx, cy, ri, end_deg)

    sweep = (end_deg - start_deg) % 360.0
    large = 1 if sweep > 180.0 else 0

    return (
        f"M {ox1:.2f} {oy1:.2f} "
        f"A {ro:.2f} {ro:.2f} 0 {large} 1 {ox2:.2f} {oy2:.2f} "
        f"A {cap_r:.2f} {cap_r:.2f} 0 0 1 {ix2:.2f} {iy2:.2f} "
        f"A {ri:.2f} {ri:.2f} 0 {large} 0 {ix1:.2f} {iy1:.2f} "
        f"A {cap_r:.2f} {cap_r:.2f} 0 0 1 {ox1:.2f} {oy1:.2f} Z"
    )


def four_point_star_path(cx: float, cy: float, r_outer: float, r_inner_ctrl: float, tip_r: float = 4.5) -> str:
    """精雕四角简光星芒（Lumo Optical Spark）：微圆润光学钻石尖角，消除极细针尖抗锯齿并完美适配 Liquid Glass 边缘折射。"""
    t = tip_r
    c = r_inner_ctrl
    ro = r_outer
    return (
        f"M {cx - t:.2f} {cy - ro + t:.2f} "
        f"Q {cx:.2f} {cy - ro - t * 0.35:.2f} {cx + t:.2f} {cy - ro + t:.2f} "
        f"C {cx + c * 0.35:.2f} {cy - c:.2f}, {cx + c:.2f} {cy - c * 0.35:.2f}, {cx + ro - t:.2f} {cy - t:.2f} "
        f"Q {cx + ro + t * 0.35:.2f} {cy:.2f} {cx + ro - t:.2f} {cy + t:.2f} "
        f"C {cx + c:.2f} {cy + c * 0.35:.2f}, {cx + c * 0.35:.2f} {cy + c:.2f}, {cx + t:.2f} {cy + ro - t:.2f} "
        f"Q {cx:.2f} {cy + ro + t * 0.35:.2f} {cx - t:.2f} {cy + ro - t:.2f} "
        f"C {cx - c * 0.35:.2f} {cy + c:.2f}, {cx - c:.2f} {cy + c * 0.35:.2f}, {cx - ro + t:.2f} {cy + t:.2f} "
        f"Q {cx - ro - t * 0.35:.2f} {cy:.2f} {cx - ro + t:.2f} {cy - t:.2f} "
        f"C {cx - c:.2f} {cy - c * 0.35:.2f}, {cx - c * 0.35:.2f} {cy - c:.2f}, {cx - t:.2f} {cy - ro + t:.2f} Z"
    )


def superellipse_path(cx: float, cy: float, half_size: float, n: float = 4.6, steps: int = 128) -> str:
    """Apple 连续曲率超椭圆（Squircle）路径。"""
    pts = []
    for i in range(steps):
        t = 2.0 * math.pi * i / steps
        ct, st = math.cos(t), math.sin(t)
        x = cx + half_size * (1 if ct >= 0 else -1) * (abs(ct) ** (2.0 / n))
        y = cy + half_size * (1 if st >= 0 else -1) * (abs(st) ** (2.0 / n))
        pts.append(f"{x:.2f} {y:.2f}")
    return "M " + " L ".join(pts) + " Z"


def build_layer_svgs() -> dict[str, str]:
    """构建 4 个高清矢量分层，专供 Icon Composer Liquid Glass 折射管线渲染。"""

    # 1. 底层轨道环（Recessed Cockpit Dial Track）——纯闭合环面，提供驾驶舱仪表盘刻度底衬
    track_ro = RING_R + TRACK_W / 2.0
    track_ri = RING_R - TRACK_W / 2.0
    layer_track = f"""<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1024 1024" width="1024" height="1024">
  <defs>
    <linearGradient id="trackGrad" x1="160" y1="140" x2="860" y2="880" gradientUnits="userSpaceOnUse">
      <stop offset="0%" stop-color="#8BB8FF" stop-opacity="0.46"/>
      <stop offset="50%" stop-color="#4A74E8" stop-opacity="0.30"/>
      <stop offset="100%" stop-color="#3B4FB8" stop-opacity="0.42"/>
    </linearGradient>
  </defs>
  <path fill-rule="evenodd" fill="url(#trackGrad)" d="
    M {CX:.1f} {CY - track_ro:.1f}
    A {track_ro:.1f} {track_ro:.1f} 0 1 0 {CX:.1f} {CY + track_ro:.1f}
    A {track_ro:.1f} {track_ro:.1f} 0 1 0 {CX:.1f} {CY - track_ro:.1f} Z
    M {CX:.1f} {CY - track_ri:.1f}
    A {track_ri:.1f} {track_ri:.1f} 0 1 1 {CX:.1f} {CY + track_ri:.1f}
    A {track_ri:.1f} {track_ri:.1f} 0 1 1 {CX:.1f} {CY - track_ri:.1f} Z
  "/>
</svg>
"""

    # 2. 液态能量主星环（Liquid Energy Gauge Arc）——266° 蓄能渐变闭合弧带（靛紫→电光蓝→冰青充能指向星芒）
    arc_d = closed_arc_band_path(CX, CY, RING_R, RING_W, ARC_START_DEG, ARC_END_DEG)
    layer_energy_arc = f"""<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1024 1024" width="1024" height="1024">
  <defs>
    <linearGradient id="arcGrad" x1="780" y1="770" x2="290" y2="160" gradientUnits="userSpaceOnUse">
      <stop offset="0%" stop-color="#8B6BFF"/>
      <stop offset="34%" stop-color="#4B7CFF"/>
      <stop offset="72%" stop-color="#38C6FF"/>
      <stop offset="100%" stop-color="#69FAFF"/>
    </linearGradient>
  </defs>
  <path d="{arc_d}" fill="url(#arcGrad)"/>
</svg>
"""

    # 3. 悬浮液态驾驶舱内核（Floating Glass Deck Core）——居中连续曲率超椭圆控制台模块，与外环保持宽裕呼吸通道
    pod_d = superellipse_path(CX, CY, half_size=214.0, n=4.5)
    layer_deck_pod = f"""<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1024 1024" width="1024" height="1024">
  <defs>
    <linearGradient id="podGrad" x1="295" y1="270" x2="735" y2="770" gradientUnits="userSpaceOnUse">
      <stop offset="0%" stop-color="#3678FF" stop-opacity="0.94"/>
      <stop offset="50%" stop-color="#1E46C2" stop-opacity="0.92"/>
      <stop offset="100%" stop-color="#13266E" stop-opacity="0.95"/>
    </linearGradient>
  </defs>
  <path d="{pod_d}" fill="url(#podGrad)"/>
</svg>
"""

    # 4. 前景英雄符号层（光学绝对居中 Codex >_ 主标 + 宝石质感 Lumo 简光星芒）
    star_x, star_y = polar(CX, CY, RING_R + 4.0, STAR_ANGLE_DEG)
    star_d = four_point_star_path(star_x, star_y, r_outer=94.0, r_inner_ctrl=29.0)

    # 光学居中校准：
    # '>' 顶点横向 396 -> 490，线宽 52 (左缘 370)；'_' x=520..654 (右缘 654) -> 水平视觉中心 = (370+654)/2 = 512.0
    # '>' 纵向上缘 414-26=388，下缘 602+26=628；'_' y=576..628 -> 与 '>' 底边绝对齐平！
    layer_hero_glyph = f"""<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1024 1024" width="1024" height="1024">
  <defs>
    <linearGradient id="glyphWhite" x1="365" y1="380" x2="660" y2="640" gradientUnits="userSpaceOnUse">
      <stop offset="0%" stop-color="#FFFFFF"/>
      <stop offset="100%" stop-color="#E4F3FF"/>
    </linearGradient>
    <linearGradient id="sparkGrad" x1="{star_x - 68:.1f}" y1="{star_y - 68:.1f}" x2="{star_x + 68:.1f}" y2="{star_y + 68:.1f}" gradientUnits="userSpaceOnUse">
      <stop offset="0%" stop-color="#FFFFFF"/>
      <stop offset="58%" stop-color="#E8FCFF"/>
      <stop offset="100%" stop-color="#7EEEFF"/>
    </linearGradient>
    <linearGradient id="pulseBarGrad" x1="520" y1="576" x2="654" y2="628" gradientUnits="userSpaceOnUse">
      <stop offset="0%" stop-color="#8DF0FF"/>
      <stop offset="100%" stop-color="#FFFFFF"/>
    </linearGradient>
  </defs>
  <!-- Codex 精雕指令尖角 '>' -->
  <path d="M 396 414 L 490 508 L 396 602"
        fill="none" stroke="url(#glyphWhite)" stroke-width="52"
        stroke-linecap="round" stroke-linejoin="round"/>
  <!-- 能量脉冲基线 '_' -->
  <rect x="520" y="576" width="134" height="52" rx="26" fill="url(#pulseBarGrad)"/>
  <!-- 右上角缺口中的 Lumo 简光星芒 -->
  <path d="{star_d}" fill="url(#sparkGrad)"/>
</svg>
"""

    return {
        "track.svg": layer_track,
        "energy-arc.svg": layer_energy_arc,
        "deck-pod.svg": layer_deck_pod,
        "hero-glyph.svg": layer_hero_glyph,
    }


def build_icon_json() -> dict:
    """
    Apple Icon Composer 26/27 原生分层配置：
    - full-bleed 满幅渐变底板（无预裁圆角，彻底消除 macOS 26/27 灰色“图标牢笼”外框！）
    - Default / Dark / Tinted 三态底板自适应
    - 多重 Liquid Glass 折射高光分组（能量环 + 悬浮驾驶舱核 + 前景星芒与指令标）
    """
    return {
        "fill-specializations": [
            {
                "value": {
                    "linear-gradient": [
                        "display-p3:0.12500,0.25800,0.61500,1.00000",
                        "display-p3:0.04400,0.09400,0.27800,1.00000",
                    ]
                }
            },
            {
                "appearance": "dark",
                "value": {
                    "linear-gradient": [
                        "display-p3:0.05600,0.09200,0.21500,1.00000",
                        "display-p3:0.01800,0.02800,0.07800,1.00000",
                    ]
                },
            },
            {
                "appearance": "tinted",
                "value": {
                    "linear-gradient": [
                        "display-p3:0.12500,0.19000,0.36000,1.00000",
                        "display-p3:0.04800,0.08000,0.16800,1.00000",
                    ]
                },
            },
        ],
        "groups": [
            # 顶层组：Codex >_ 与 Lumo 简光星芒（立体玻璃微折射 + 纯净强对比）
            {
                "name": "HeroGlyph",
                "lighting": "individual",
                "specular": True,
                "shadow": {"kind": "neutral", "opacity": 0.42},
                "translucency": {"enabled": False, "value": 0.0},
                "layers": [
                    {
                        "image-name": "hero-glyph.svg",
                        "name": "hero-glyph",
                        "glass": True,
                        "opacity": 1.0,
                    }
                ],
            },
            # 中层组：悬浮液态驾驶舱底座（Liquid Glass 通透半透明玻璃核）
            {
                "name": "DeckPod",
                "lighting": "combined",
                "specular": True,
                "shadow": {"kind": "layer-color", "opacity": 0.55},
                "translucency": {"enabled": True, "value": 0.32},
                "layers": [
                    {
                        "image-name": "deck-pod.svg",
                        "name": "deck-pod",
                        "glass": True,
                        "opacity": 0.92,
                    }
                ],
            },
            # 能量星环组：282° 液态配额能量环（高光液态玻璃折射管）
            {
                "name": "EnergyRing",
                "lighting": "combined",
                "specular": True,
                "shadow": {"kind": "layer-color", "opacity": 0.52},
                "translucency": {"enabled": True, "value": 0.22},
                "layers": [
                    {
                        "image-name": "energy-arc.svg",
                        "name": "energy-arc",
                        "glass": True,
                        "opacity": 1.0,
                    }
                ],
            },
            # 底层组：仪表盘凹槽轨道底环
            {
                "name": "TrackRing",
                "lighting": "combined",
                "specular": False,
                "shadow": {"kind": "neutral", "opacity": 0.20},
                "translucency": {"enabled": True, "value": 0.45},
                "layers": [
                    {
                        "image-name": "track.svg",
                        "name": "track",
                        "glass": False,
                        "opacity": 0.85,
                    }
                ],
            },
        ],
        "supported-platforms": {
            "squares": ["macOS"],
        },
    }


def build_standalone_svg() -> str:
    """独立可预览/文档使用的全尺寸矢量主图标 SVG（含 macOS Squircle 裁切与高光质感）。"""
    arc_d = closed_arc_band_path(CX, CY, RING_R, RING_W, ARC_START_DEG, ARC_END_DEG)
    pod_d = superellipse_path(CX, CY, half_size=214.0, n=4.5)
    star_x, star_y = polar(CX, CY, RING_R + 4.0, STAR_ANGLE_DEG)
    star_d = four_point_star_path(star_x, star_y, r_outer=94.0, r_inner_ctrl=29.0)
    outer_squircle = superellipse_path(CX, CY, half_size=462.0, n=4.8)
    track_ro = RING_R + TRACK_W / 2.0
    track_ri = RING_R - TRACK_W / 2.0

    return f"""<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1024 1024" width="1024" height="1024">
  <defs>
    <clipPath id="squircleClip">
      <path d="{outer_squircle}"/>
    </clipPath>
    <linearGradient id="bgGrad" x1="512" y1="50" x2="512" y2="974" gradientUnits="userSpaceOnUse">
      <stop offset="0%" stop-color="#20429D"/>
      <stop offset="100%" stop-color="#0B1847"/>
    </linearGradient>
    <radialGradient id="topGlow" cx="35%" cy="18%" r="70%">
      <stop offset="0%" stop-color="#60A5FA" stop-opacity="0.34"/>
      <stop offset="100%" stop-color="#60A5FA" stop-opacity="0"/>
    </radialGradient>
    <linearGradient id="arcGrad" x1="780" y1="770" x2="290" y2="160" gradientUnits="userSpaceOnUse">
      <stop offset="0%" stop-color="#8B6BFF"/>
      <stop offset="34%" stop-color="#4B7CFF"/>
      <stop offset="72%" stop-color="#38C6FF"/>
      <stop offset="100%" stop-color="#69FAFF"/>
    </linearGradient>
    <linearGradient id="podGrad" x1="295" y1="270" x2="735" y2="770" gradientUnits="userSpaceOnUse">
      <stop offset="0%" stop-color="#3678FF" stop-opacity="0.90"/>
      <stop offset="100%" stop-color="#13266E" stop-opacity="0.94"/>
    </linearGradient>
    <linearGradient id="rimGrad" x1="0%" y1="0%" x2="0%" y2="100%">
      <stop offset="0%" stop-color="#FFFFFF" stop-opacity="0.52"/>
      <stop offset="50%" stop-color="#FFFFFF" stop-opacity="0.08"/>
      <stop offset="100%" stop-color="#7DD3FC" stop-opacity="0.28"/>
    </linearGradient>
  </defs>
  <g clip-path="url(#squircleClip)">
    <rect width="1024" height="1024" fill="url(#bgGrad)"/>
    <rect width="1024" height="1024" fill="url(#topGlow)"/>
    <path fill-rule="evenodd" fill="#70A4FF" fill-opacity="0.22" d="
      M {CX:.1f} {CY - track_ro:.1f}
      A {track_ro:.1f} {track_ro:.1f} 0 1 0 {CX:.1f} {CY + track_ro:.1f}
      A {track_ro:.1f} {track_ro:.1f} 0 1 0 {CX:.1f} {CY - track_ro:.1f} Z
      M {CX:.1f} {CY - track_ri:.1f}
      A {track_ri:.1f} {track_ri:.1f} 0 1 1 {CX:.1f} {CY + track_ri:.1f}
      A {track_ri:.1f} {track_ri:.1f} 0 1 1 {CX:.1f} {CY - track_ri:.1f} Z
    "/>
    <path d="{arc_d}" fill="url(#arcGrad)"/>
    <path d="{pod_d}" fill="url(#podGrad)" stroke="url(#rimGrad)" stroke-width="5"/>
    <path d="M 396 414 L 490 508 L 396 602" fill="none" stroke="#FFFFFF" stroke-width="52" stroke-linecap="round" stroke-linejoin="round"/>
    <rect x="520" y="576" width="134" height="52" rx="26" fill="#C6F6FF"/>
    <path d="{star_d}" fill="#FFFFFF"/>
  </g>
  <path d="{outer_squircle}" fill="none" stroke="url(#rimGrad)" stroke-width="8"/>
</svg>
"""


def build_menubar_template_svg() -> str:
    """
    macOS 菜单栏单色模板图标 (Template Image，17pt 显示，渲染为 18 / 36 / 54px)：
    与主图标 100% 视觉同源——开放式能量星环 + 右上角简光星芒 + 中央清晰 >_，
    线宽经过 17pt 光学加粗校准，深浅菜单栏皆极致锐利。
    """
    r = 414.0
    w = 96.0
    arc_d = closed_arc_band_path(512.0, 512.0, r, w, 6.0, 264.0)
    sx, sy = polar(512.0, 512.0, r + 6.0, -45.0)
    star_d = four_point_star_path(sx, sy, r_outer=168.0, r_inner_ctrl=46.0)
    return f"""<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1024 1024" width="1024" height="1024">
  <path d="{arc_d}" fill="#000000"/>
  <path d="{star_d}" fill="#000000"/>
  <path d="M 342 386 L 474 510 L 342 634" fill="none" stroke="#000000" stroke-width="92" stroke-linecap="round" stroke-linejoin="round"/>
  <rect x="514" y="588" width="176" height="88" rx="44" fill="#000000"/>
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
        ("tinted-dark", "TintedDark", ["--tint-color", "0.60", "--tint-strength", "0.75"]),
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


def rasterize_svg_via_qlmanage_or_webkit(svg_path: Path, out_png: Path, size: int) -> None:
    """用 macOS 原生 Swift + WebKit/CoreImage 或 rsvg/sips 高清光栅化 SVG（使用 swift NSImage + PDF/WebKit 无第三方依赖）。"""
    # 利用 swift + WebKit 精确光栅化透明底 SVG 到指定像素，或 CoreGraphics 绘制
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
                guard let img = img else {{
                    fputs("snapshot failed: \\(String(describing: err))\\n", stderr)
                    exit(1)
                }}
                var rect = NSRect(x: 0, y: 0, width: self.size, height: self.size)
                guard let cg = img.cgImage(forProposedRect: &rect, context: nil, hints: nil) else {{ exit(2) }}
                // 强制输出精确 size x size (避免 Retina 2x 翻倍)
                let cs = CGColorSpaceCreateDeviceRGB()
                let ctx = CGContext(data: nil, width: self.size, height: self.size, bitsPerComponent: 8, bytesPerRow: 0, space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
                ctx.interpolationQuality = .high
                ctx.draw(cg, in: CGRect(x: 0, y: 0, width: self.size, height: self.size))
                let scaled = ctx.makeImage()!
                let rep = NSBitmapImageRep(cgImage: scaled)
                let data = rep.representation(using: .png, properties: [:])!
                try! data.write(to: URL(fileURLWithPath: self.outPath))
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
    """将高清 1024px 渲染 PNG 封装为标准 Windows 多分辨率 .ico (16/24/32/48/64/128/256px PNG-in-ICO)。"""
    sizes = [16, 24, 32, 48, 64, 128, 256]
    images: list[tuple[int, bytes]] = []
    with tempfile.TemporaryDirectory() as td:
        for sz in sizes:
            p = Path(td) / f"icon_{sz}.png"
            resize_png_sips(src_1024_png, p, sz)
            images.append((sz, p.read_bytes()))

    # ICONDIR header: reserved(2)=0, type(2)=1 (ICO), count(2)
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
    """合成一张包含 Default / Dark / ClearLight / ClearDark / TintedDark / 32px Dock 小尺寸 & 菜单栏预览的验收拼图。"""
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

// 背景分两半：左亮壁纸色，右暗壁纸色
ctx.setFillColor(CGColor(red: 0.90, green: 0.93, blue: 0.97, alpha: 1))
ctx.fill(CGRect(x: 0, y: 0, width: W, height: H))
ctx.setFillColor(CGColor(red: 0.11, green: 0.13, blue: 0.18, alpha: 1))
ctx.fill(CGRect(x: 0, y: 0, width: W, height: 470))

let items: [(String, String, CGRect)] = [
    ("Default (Light Dock)", "{previews['default']}", CGRect(x: 60, y: 540, width: 320, height: 320)),
    ("Clear Light", "{previews['clear-light']}", CGRect(x: 440, y: 540, width: 320, height: 320)),
    ("64px / 32px Dock Check", "{previews['default']}", CGRect(x: 840, y: 690, width: 128, height: 128)),
    ("Dark Mode", "{previews['dark']}", CGRect(x: 60, y: 80, width: 320, height: 320)),
    ("Clear Dark", "{previews['clear-dark']}", CGRect(x: 440, y: 80, width: 320, height: 320)),
    ("Tinted Dark", "{previews['tinted-dark']}", CGRect(x: 820, y: 80, width: 320, height: 320)),
]

for (_, path, rect) in items {{
    ctx.draw(load(path), in: rect)
}}
// 额外画 64px & 32px 实寸检查 + 模拟 Dock 条
let defImg = load("{previews['default']}")
ctx.draw(defImg, in: CGRect(x: 1010, y: 720, width: 64, height: 64))
ctx.draw(defImg, in: CGRect(x: 1110, y: 736, width: 32, height: 32))

// 模拟暗色 Dock 托盘里并排显示效果
ctx.setFillColor(CGColor(red: 0.22, green: 0.25, blue: 0.34, alpha: 0.85))
let dockRect = CGRect(x: 1200, y: 120, width: 330, height: 120)
let dockPath = CGPath(roundedRect: dockRect, cornerWidth: 28, cornerHeight: 28, transform: nil)
ctx.addPath(dockPath)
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

// 反转菜单栏白字图标到深色菜单栏
ctx.setFillColor(CGColor(red: 0.14, green: 0.16, blue: 0.22, alpha: 1))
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
    parser.add_argument("--preview-only", action="store_true", help="仅渲染到临时目录验收，不覆盖仓库文件")
    parser.add_argument("--preview-dir", type=Path, default=Path("/tmp/codexdeck-icon-preview"))
    args = parser.parse_args()

    if args.preview_only:
        bundle_dir = args.preview_dir / "AppIcon.icon"
        write_icon_bundle(bundle_dir)
        previews = render_ictool_previews(bundle_dir, args.preview_dir)
        mb_svg = args.preview_dir / "MenuBarIcon.svg"
        mb_svg.write_text(build_menubar_template_svg(), encoding="utf-8")
        mb_54 = args.preview_dir / "MenuBarIcon@3x.png"
        rasterize_svg_via_qlmanage_or_webkit(mb_svg, mb_54, 54)
        sheet = args.preview_dir / "contact-sheet.png"
        make_contact_sheet(previews, mb_54, sheet)
        print("PREVIEW_OK:", sheet)
        return

    # 正式写入仓库全部双端资产
    bundle_dir = ROOT / "icons/AppIcon.icon"
    write_icon_bundle(bundle_dir)

    with tempfile.TemporaryDirectory() as td:
        tmp = Path(td)
        car_path, icns_path = compile_assets_car_and_icns(bundle_dir, tmp / "compiled")
        shutil.copy2(car_path, ROOT / "assets/Assets.car")
        shutil.copy2(icns_path, ROOT / "assets/AppIcon.icns")

        previews = render_ictool_previews(bundle_dir, args.preview_dir)
        # 展示用高清 1024px 主图标 PNG（直接由苹果官方 ictool 以 macOS 27 Default 液态玻璃渲染！）
        shutil.copy2(previews["default"], ROOT / "assets/app-icon.png")
        shutil.copy2(previews["default"], ROOT / "assets/redesign/app-icon.png")
        (ROOT / "assets/app-icon.svg").write_text(build_standalone_svg(), encoding="utf-8")

        # Windows 图标：多分辨率 AppIcon.ico + 256px 窗口头标 PNG
        build_windows_ico(previews["default"], ROOT / "windows/Assets/AppIcon.ico")
        resize_png_sips(previews["default"], ROOT / "windows/Assets/AppIcon.png", 256)

        # macOS 菜单栏模板图标 (18 / 36 / 54 px)
        mb_svg = tmp / "MenuBarIcon.svg"
        mb_svg.write_text(build_menubar_template_svg(), encoding="utf-8")
        rasterize_svg_via_qlmanage_or_webkit(mb_svg, ROOT / "assets/redesign/MenuBarIcon@3x.png", 54)
        rasterize_svg_via_qlmanage_or_webkit(mb_svg, ROOT / "assets/redesign/MenuBarIcon@2x.png", 36)
        rasterize_svg_via_qlmanage_or_webkit(mb_svg, ROOT / "assets/redesign/MenuBarIcon.png", 18)

        sheet = args.preview_dir / "contact-sheet.png"
        make_contact_sheet(previews, ROOT / "assets/redesign/MenuBarIcon@3x.png", sheet)

    print("ALL_BRAND_ICONS_BUILT_OK")
    print("  macOS Assets.car:", (ROOT / "assets/Assets.car").stat().st_size, "bytes")
    print("  macOS AppIcon.icns:", (ROOT / "assets/AppIcon.icns").stat().st_size, "bytes")
    print("  Windows AppIcon.ico:", (ROOT / "windows/Assets/AppIcon.ico").stat().st_size, "bytes")
    print("  Preview sheet:", args.preview_dir / "contact-sheet.png")


if __name__ == "__main__":
    main()
