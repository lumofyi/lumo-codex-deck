import SwiftUI
import AppKit

/// 外观明暗模式（跟随系统 / 浅色 / 深色）。
enum AppAppearanceMode: String, CaseIterable, Identifiable, Codable {
    case system = "system"
    case light = "light"
    case dark = "dark"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .system: return "跟随系统"
        case .light: return "浅色"
        case .dark: return "深色"
        }
    }

    var icon: String {
        switch self {
        case .system: return "circle.lefthalf.filled"
        case .light: return "sun.max.fill"
        case .dark: return "moon.fill"
        }
    }

    var nsAppearance: NSAppearance? {
        switch self {
        case .system: return nil
        case .light: return NSAppearance(named: .aqua)
        case .dark: return NSAppearance(named: .darkAqua)
        }
    }
}

/// 兼容旧枚举接口的 6 套内置基础皮肤标识。
enum AppThemeSkin: String, CaseIterable, Identifiable {
    case classic = "classic"
    case lumoCrimson = "lumoCrimson"
    case auroraPurple = "auroraPurple"
    case emeraldMint = "emeraldMint"
    case sunsetAmber = "sunsetAmber"
    case obsidianGold = "obsidianGold"

    var id: String { rawValue }

    var package: SkinPackage {
        SkinStoreService.builtInSkins.first(where: { $0.id == rawValue }) ?? SkinStoreService.builtInSkins[0]
    }

    var title: String { package.name }
    var subtitle: String { package.subtitle }
    var accent: Color { package.accentColor }
    var secondaryAccent: Color { package.secondaryColor }
    var swatchGradient: LinearGradient { package.swatchGradient }
    var forcedAppearance: NSAppearance? { package.forcedNSAppearance }

    @ViewBuilder
    func ambientWash(for colorScheme: ColorScheme) -> some View {
        AppThemeBackdropLayer(skin: package, colorScheme: colorScheme)
    }
}

/// 可序列化、可下载安装与导入导出的 `.lumoskin.json` 皮肤包数据模型（纯声明式 JSON，零执行代码）。
struct SkinPackage: Codable, Identifiable, Equatable {
    let id: String
    let name: String
    let subtitle: String
    let category: String
    let author: String
    let version: String
    /// `"system"` | `"light"` | `"dark"`
    let appearance: String
    let accentHex: String
    let secondaryHex: String
    let windowBgStartHex: String
    let windowBgMidHex: String
    let windowBgEndHex: String
    let windowBgOpacity: Double
    let sidebarTintHex: String
    let sidebarOpacity: Double
    let cardSurfaceHex: String
    let cardSurfaceOpacity: Double
    let cardBorderHex: String
    /// `"none"` | `"meshGlow"` | `"cyberGrid"` | `"dotMatrix"` | `"auroraWave"` | `"sakuraGlow"` | `"inkWash"`
    let patternStyle: String
    let badgeText: String?
    let downloadUrl: String?

    var accentColor: Color { Color(lumoHex: accentHex) ?? Color(red: 0.04, green: 0.48, blue: 1.00) }
    var secondaryColor: Color { Color(lumoHex: secondaryHex) ?? Color(red: 0.24, green: 0.66, blue: 1.00) }
    var bgStartColor: Color { Color(lumoHex: windowBgStartHex) ?? Color.clear }
    var bgMidColor: Color { Color(lumoHex: windowBgMidHex) ?? Color.clear }
    var bgEndColor: Color { Color(lumoHex: windowBgEndHex) ?? Color.clear }
    var sidebarTintColor: Color { Color(lumoHex: sidebarTintHex) ?? Color.clear }
    var cardBorderColor: Color { Color(lumoHex: cardBorderHex) ?? accentColor }

    var swatchGradient: LinearGradient {
        LinearGradient(colors: [accentColor, secondaryColor], startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    var previewBackdropGradient: LinearGradient {
        if id == "classic" {
            return LinearGradient(
                colors: [Color(red: 0.90, green: 0.94, blue: 0.99), Color(red: 0.80, green: 0.88, blue: 0.98)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        }
        return LinearGradient(
            colors: [bgStartColor, bgMidColor, bgEndColor],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }

    /// 若皮肤声明了专属浅色或深色外观，应用时自动切换系统窗口外观确保配色与文字高对比度
    var forcedNSAppearance: NSAppearance? {
        switch appearance.lowercased() {
        case "dark": return NSAppearance(named: .darkAqua)
        case "light": return NSAppearance(named: .aqua)
        default: return nil
        }
    }

    var isBuiltIn: Bool {
        SkinStoreService.builtInIds.contains(id)
    }
}

/// 皮肤商店目录 JSON 载荷（托管在 GitHub `skins/catalog.json`，随时扩展无需发版）。
struct SkinCatalogPayload: Codable {
    let schemaVersion: Int
    let updatedAt: String?
    let skins: [SkinPackage]
}

extension Color {
    init?(lumoHex hex: String) {
        let clean = hex.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "#", with: "")
        guard clean.count == 6, let val = UInt64(clean, radix: 16) else { return nil }
        let r = Double((val >> 16) & 0xFF) / 255.0
        let g = Double((val >> 8) & 0xFF) / 255.0
        let b = Double(val & 0xFF) / 255.0
        self.init(red: r, green: g, blue: b)
    }
}

/// 高质感皮肤氛围渲染层（多段渐变底色 + 原生 GPU 矢量纹理 + 可选自定义毛玻璃壁纸）。
struct AppThemeBackdropLayer: View {
    let skin: SkinPackage
    let colorScheme: ColorScheme
    var customWallpaperPath: String? = nil
    var wallpaperOpacity: Double = 0.28

    var body: some View {
        ZStack {
            // 1. 可选自定义壁纸层（自动等比裁切 + 柔和虚化 + 对比度保护遮罩）
            if let path = customWallpaperPath, !path.isEmpty,
               let nsImg = SkinWallpaperCache.image(forPath: path) {
                Image(nsImage: nsImg)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .blur(radius: 10)
                    .opacity(max(0.08, min(0.65, wallpaperOpacity)))
                    .clipped()
                    .allowsHitTesting(false)
            }

            // 2. 皮肤专属多段渐变氛围背景
            if skin.id != "classic" && skin.windowBgOpacity > 0.01 {
                let effectiveOpacity: Double = {
                    if skin.appearance == "dark" || skin.appearance == "light" {
                        return skin.windowBgOpacity
                    }
                    return colorScheme == .dark ? min(0.42, skin.windowBgOpacity * 0.72) : min(0.48, skin.windowBgOpacity * 0.78)
                }()
                LinearGradient(
                    colors: [skin.bgStartColor, skin.bgMidColor, skin.bgEndColor],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                .opacity(effectiveOpacity)
                .allowsHitTesting(false)
            }

            // 3. 原生矢量纹理（meshGlow / cyberGrid / dotMatrix / auroraWave / sakuraGlow / inkWash）
            if skin.patternStyle != "none" {
                SkinPatternCanvas(skin: skin, colorScheme: colorScheme)
                    .allowsHitTesting(false)
            }
        }
    }
}

/// 轻量级壁纸内存缓存（避免 SwiftUI 刷新重复解码大图）。
enum SkinWallpaperCache {
    private static let lock = NSLock()
    private static var cachedPath: String?
    private static var cachedImage: NSImage?

    static func image(forPath path: String) -> NSImage? {
        lock.lock()
        defer { lock.unlock() }
        if cachedPath == path, let img = cachedImage { return img }
        guard FileManager.default.fileExists(atPath: path), let img = NSImage(contentsOfFile: path) else {
            return nil
        }
        cachedPath = path
        cachedImage = img
        return img
    }
}

/// 零外链图片、Retina 矢量 GPU 皮肤氛围纹理画布。
private struct SkinPatternCanvas: View {
    let skin: SkinPackage
    let colorScheme: ColorScheme

    var body: some View {
        Canvas { ctx, size in
            let w = size.width
            let h = size.height
            let isDark = colorScheme == .dark || skin.appearance == "dark"

            switch skin.patternStyle {
            case "cyberGrid":
                // 霓虹透视细网格 + 右上/左下光斑
                let glow1 = Path(ellipseIn: CGRect(x: w * 0.58, y: -h * 0.15, width: w * 0.55, height: h * 0.65))
                ctx.fill(glow1, with: .radialGradient(
                    Gradient(colors: [skin.accentColor.opacity(0.24), Color.clear]),
                    center: CGPoint(x: w * 0.85, y: h * 0.15),
                    startRadius: 10, endRadius: max(w, h) * 0.42
                ))
                let glow2 = Path(ellipseIn: CGRect(x: -w * 0.12, y: h * 0.48, width: w * 0.52, height: h * 0.6))
                ctx.fill(glow2, with: .radialGradient(
                    Gradient(colors: [skin.secondaryColor.opacity(0.18), Color.clear]),
                    center: CGPoint(x: w * 0.14, y: h * 0.78),
                    startRadius: 10, endRadius: max(w, h) * 0.38
                ))
                var grid = Path()
                let step: CGFloat = 34
                var x: CGFloat = 0
                while x <= w {
                    grid.move(to: CGPoint(x: x, y: 0))
                    grid.addLine(to: CGPoint(x: x, y: h))
                    x += step
                }
                var y: CGFloat = 0
                while y <= h {
                    grid.move(to: CGPoint(x: 0, y: y))
                    grid.addLine(to: CGPoint(x: w, y: y))
                    y += step
                }
                ctx.stroke(grid, with: .color(skin.secondaryColor.opacity(isDark ? 0.08 : 0.07)), lineWidth: 0.5)

            case "dotMatrix":
                // 终端矩阵微光点阵 + 顶部翡翠扫光
                let topGlow = Path(ellipseIn: CGRect(x: w * 0.25, y: -h * 0.25, width: w * 0.7, height: h * 0.55))
                ctx.fill(topGlow, with: .radialGradient(
                    Gradient(colors: [skin.accentColor.opacity(0.18), Color.clear]),
                    center: CGPoint(x: w * 0.6, y: 0),
                    startRadius: 8, endRadius: max(w, h) * 0.4
                ))
                let step: CGFloat = 24
                let dotColor = skin.accentColor.opacity(isDark ? 0.14 : 0.10)
                var y: CGFloat = 12
                while y < h {
                    var x: CGFloat = 12
                    while x < w {
                        ctx.fill(Path(ellipseIn: CGRect(x: x, y: y, width: 1.6, height: 1.6)), with: .color(dotColor))
                        x += step
                    }
                    y += step
                }

            case "auroraWave":
                // 极光流光弧带
                let p1 = Path(ellipseIn: CGRect(x: w * 0.18, y: -h * 0.28, width: w * 0.92, height: h * 0.68))
                ctx.fill(p1, with: .radialGradient(
                    Gradient(colors: [skin.accentColor.opacity(isDark ? 0.24 : 0.16), Color.clear]),
                    center: CGPoint(x: w * 0.68, y: h * 0.08),
                    startRadius: 12, endRadius: max(w, h) * 0.48
                ))
                let p2 = Path(ellipseIn: CGRect(x: -w * 0.1, y: h * 0.52, width: w * 0.75, height: h * 0.62))
                ctx.fill(p2, with: .radialGradient(
                    Gradient(colors: [skin.secondaryColor.opacity(isDark ? 0.20 : 0.14), Color.clear]),
                    center: CGPoint(x: w * 0.22, y: h * 0.85),
                    startRadius: 12, endRadius: max(w, h) * 0.42
                ))

            case "sakuraGlow":
                // 柔美樱花柔光晕染 + 角落花瓣光点
                let p1 = Path(ellipseIn: CGRect(x: w * 0.55, y: -h * 0.15, width: w * 0.60, height: h * 0.62))
                ctx.fill(p1, with: .radialGradient(
                    Gradient(colors: [skin.accentColor.opacity(0.20), Color.clear]),
                    center: CGPoint(x: w * 0.86, y: h * 0.12),
                    startRadius: 8, endRadius: max(w, h) * 0.42
                ))
                let p2 = Path(ellipseIn: CGRect(x: -w * 0.08, y: h * 0.58, width: w * 0.48, height: h * 0.52))
                ctx.fill(p2, with: .radialGradient(
                    Gradient(colors: [skin.secondaryColor.opacity(0.24), Color.clear]),
                    center: CGPoint(x: w * 0.12, y: h * 0.84),
                    startRadius: 8, endRadius: max(w, h) * 0.36
                ))
                let petals: [(CGFloat, CGFloat, CGFloat)] = [
                    (0.84, 0.14, 14), (0.91, 0.24, 10), (0.76, 0.09, 9),
                    (0.93, 0.38, 8), (0.14, 0.82, 11), (0.24, 0.90, 9)
                ]
                for (px, py, r) in petals {
                    let rect = CGRect(x: w * px, y: h * py, width: r, height: r * 0.62)
                    ctx.fill(Path(ellipseIn: rect), with: .color(skin.accentColor.opacity(0.16)))
                }

            case "inkWash":
                // 国风宣纸青黛水墨晕染
                let ink1 = Path(ellipseIn: CGRect(x: w * 0.62, y: -h * 0.12, width: w * 0.52, height: h * 0.58))
                ctx.fill(ink1, with: .radialGradient(
                    Gradient(colors: [skin.accentColor.opacity(0.16), Color.clear]),
                    center: CGPoint(x: w * 0.88, y: h * 0.15),
                    startRadius: 10, endRadius: max(w, h) * 0.42
                ))
                let ink2 = Path(ellipseIn: CGRect(x: -w * 0.1, y: h * 0.62, width: w * 0.55, height: h * 0.50))
                ctx.fill(ink2, with: .radialGradient(
                    Gradient(colors: [skin.secondaryColor.opacity(0.14), Color.clear]),
                    center: CGPoint(x: w * 0.15, y: h * 0.88),
                    startRadius: 10, endRadius: max(w, h) * 0.40
                ))

            default: // meshGlow
                let g1 = Path(ellipseIn: CGRect(x: w * 0.56, y: -h * 0.18, width: w * 0.58, height: h * 0.62))
                ctx.fill(g1, with: .radialGradient(
                    Gradient(colors: [skin.accentColor.opacity(isDark ? 0.20 : 0.14), Color.clear]),
                    center: CGPoint(x: w * 0.86, y: h * 0.12),
                    startRadius: 10, endRadius: max(w, h) * 0.42
                ))
                let g2 = Path(ellipseIn: CGRect(x: -w * 0.08, y: h * 0.56, width: w * 0.50, height: h * 0.55))
                ctx.fill(g2, with: .radialGradient(
                    Gradient(colors: [skin.secondaryColor.opacity(isDark ? 0.16 : 0.12), Color.clear]),
                    center: CGPoint(x: w * 0.14, y: h * 0.84),
                    startRadius: 10, endRadius: max(w, h) * 0.38
                ))
            }
        }
    }
}

/// 皮肤商店与本地皮肤包管理服务（支持在线刷新 GitHub 皮肤目录、下载安装 `.lumoskin.json`、卸载、本地导入导出）。
enum SkinStoreService {
    static let remoteCatalogURLString = "https://raw.githubusercontent.com/lumofyi/lumo-codex-deck/main/skins/catalog.json"

    static var installedSkinsDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/LumoCodexDeck/skins", isDirectory: true)
    }

    static let builtInIds: Set<String> = Set(builtInSkins.map(\.id))

    /// 6 套内置开箱即用皮肤（已升级为完整氛围渐变 + 矢量质感）
    static let builtInSkins: [SkinPackage] = [
        SkinPackage(
            id: "classic", name: "Codex 原生", subtitle: "OpenAI 原生极简黑白", category: "内置精选",
            author: "简光官方", version: "1.0.0", appearance: "system",
            accentHex: "#0D0D0D", secondaryHex: "#525252",
            windowBgStartHex: "#FFFFFF", windowBgMidHex: "#FFFFFF", windowBgEndHex: "#F7F7F7",
            windowBgOpacity: 0.0, sidebarTintHex: "#F7F7F7", sidebarOpacity: 0.0,
            cardSurfaceHex: "#FFFFFF", cardSurfaceOpacity: 0.0, cardBorderHex: "#181818",
            patternStyle: "none", badgeText: "默认", downloadUrl: nil
        ),
        SkinPackage(
            id: "lumoCrimson", name: "简光绯红", subtitle: "品牌朱红 · 暖玉微光", category: "内置精选",
            author: "简光官方", version: "1.0.0", appearance: "system",
            accentHex: "#B83824", secondaryHex: "#EB6B42",
            windowBgStartHex: "#FFF4F1", windowBgMidHex: "#FCE8E2", windowBgEndHex: "#FDF7F5",
            windowBgOpacity: 0.62, sidebarTintHex: "#F8D8CE", sidebarOpacity: 0.24,
            cardSurfaceHex: "#FFFFFF", cardSurfaceOpacity: 0.72, cardBorderHex: "#D95D44",
            patternStyle: "meshGlow", badgeText: "品牌联名", downloadUrl: nil
        ),
        SkinPackage(
            id: "auroraPurple", name: "赛博极光", subtitle: "幻彩紫蓝 · 极光流影", category: "内置精选",
            author: "简光官方", version: "1.0.0", appearance: "system",
            accentHex: "#7C5CFF", secondaryHex: "#33C2FA",
            windowBgStartHex: "#F2EEFF", windowBgMidHex: "#EAE8FF", windowBgEndHex: "#ECF8FF",
            windowBgOpacity: 0.66, sidebarTintHex: "#DFD7FF", sidebarOpacity: 0.25,
            cardSurfaceHex: "#FFFFFF", cardSurfaceOpacity: 0.74, cardBorderHex: "#7C5CFF",
            patternStyle: "auroraWave", badgeText: "极光流影", downloadUrl: nil
        ),
        SkinPackage(
            id: "emeraldMint", name: "森系薄荷", subtitle: "翡翠护眼绿 · 清新柔光", category: "内置精选",
            author: "简光官方", version: "1.0.0", appearance: "system",
            accentHex: "#10AD7A", secondaryHex: "#29CCAD",
            windowBgStartHex: "#EDFBF5", windowBgMidHex: "#E3F7EF", windowBgEndHex: "#F2FCF9",
            windowBgOpacity: 0.65, sidebarTintHex: "#CEEFE2", sidebarOpacity: 0.24,
            cardSurfaceHex: "#FFFFFF", cardSurfaceOpacity: 0.74, cardBorderHex: "#10AD7A",
            patternStyle: "meshGlow", badgeText: "清新护眼", downloadUrl: nil
        ),
        SkinPackage(
            id: "sunsetAmber", name: "落日琥珀", subtitle: "暖调金橘 · 黄昏霞光", category: "内置精选",
            author: "简光官方", version: "1.0.0", appearance: "system",
            accentHex: "#EB8514", secondaryHex: "#F0592E",
            windowBgStartHex: "#FFF7EC", windowBgMidHex: "#FDEBD6", windowBgEndHex: "#FFF9F0",
            windowBgOpacity: 0.65, sidebarTintHex: "#F9DFC0", sidebarOpacity: 0.25,
            cardSurfaceHex: "#FFFFFF", cardSurfaceOpacity: 0.74, cardBorderHex: "#EB8514",
            patternStyle: "meshGlow", badgeText: "暖调氛围", downloadUrl: nil
        ),
        SkinPackage(
            id: "obsidianGold", name: "极客黑金", subtitle: "深邃黑曜石 · 香槟流金", category: "内置精选",
            author: "简光官方", version: "1.0.0", appearance: "dark",
            accentHex: "#E0B04D", secondaryHex: "#F5D17A",
            windowBgStartHex: "#0D0D11", windowBgMidHex: "#16130E", windowBgEndHex: "#0E0D10",
            windowBgOpacity: 0.88, sidebarTintHex: "#15120D", sidebarOpacity: 0.48,
            cardSurfaceHex: "#1C1914", cardSurfaceOpacity: 0.68, cardBorderHex: "#E0B04D",
            patternStyle: "meshGlow", badgeText: "黑金旗舰", downloadUrl: nil
        )
    ]

    /// 8 套云端皮肤商店预制扩展包（离线镜像兜底 + 在线同步 GitHub `skins/catalog.json`）
    static let bundledStoreCatalog: [SkinPackage] = [
        SkinPackage(
            id: "sakura-breeze", name: "樱花物语", subtitle: "日系浅粉樱吹雪 · 柔光通透", category: "治愈浅色",
            author: "简光官方", version: "1.0.0", appearance: "light",
            accentHex: "#E85D88", secondaryHex: "#FF9BB8",
            windowBgStartHex: "#FFF1F5", windowBgMidHex: "#FFE4EE", windowBgEndHex: "#FDF7FA",
            windowBgOpacity: 0.78, sidebarTintHex: "#FFD9E8", sidebarOpacity: 0.32,
            cardSurfaceHex: "#FFFFFF", cardSurfaceOpacity: 0.78, cardBorderHex: "#F497B6",
            patternStyle: "sakuraGlow", badgeText: "人气爆款",
            downloadUrl: "https://raw.githubusercontent.com/lumofyi/lumo-codex-deck/main/skins/packs/sakura-breeze.lumoskin.json"
        ),
        SkinPackage(
            id: "cyberpunk-neon", name: "霓虹夜城 2077", subtitle: "赛博洋红 × 荧光青 · 科技网格", category: "极客暗黑",
            author: "简光官方", version: "1.0.0", appearance: "dark",
            accentHex: "#FF2E93", secondaryHex: "#00E5FF",
            windowBgStartHex: "#0B0818", windowBgMidHex: "#160B2B", windowBgEndHex: "#081422",
            windowBgOpacity: 0.88, sidebarTintHex: "#1A0D33", sidebarOpacity: 0.52,
            cardSurfaceHex: "#1B1330", cardSurfaceOpacity: 0.68, cardBorderHex: "#FF2E93",
            patternStyle: "cyberGrid", badgeText: "赛博炫酷",
            downloadUrl: "https://raw.githubusercontent.com/lumofyi/lumo-codex-deck/main/skins/packs/cyberpunk-neon.lumoskin.json"
        ),
        SkinPackage(
            id: "deep-ocean", name: "深海幽蓝", subtitle: "午夜深蓝极光 · 沉浸专注护眼", category: "极客暗黑",
            author: "简光官方", version: "1.0.0", appearance: "dark",
            accentHex: "#38BDF8", secondaryHex: "#2DD4BF",
            windowBgStartHex: "#061322", windowBgMidHex: "#0B2038", windowBgEndHex: "#071726",
            windowBgOpacity: 0.86, sidebarTintHex: "#0A1E36", sidebarOpacity: 0.48,
            cardSurfaceHex: "#0F2640", cardSurfaceOpacity: 0.62, cardBorderHex: "#38BDF8",
            patternStyle: "auroraWave", badgeText: "夜间护眼",
            downloadUrl: "https://raw.githubusercontent.com/lumofyi/lumo-codex-deck/main/skins/packs/deep-ocean.lumoskin.json"
        ),
        SkinPackage(
            id: "matcha-latte", name: "京都抹茶", subtitle: "低饱和奶油抹茶 · 清爽护眼浅色", category: "治愈浅色",
            author: "简光官方", version: "1.0.0", appearance: "light",
            accentHex: "#4D8B55", secondaryHex: "#88B872",
            windowBgStartHex: "#F4F8F0", windowBgMidHex: "#E8F2E2", windowBgEndHex: "#F8FAF4",
            windowBgOpacity: 0.80, sidebarTintHex: "#D9EBD1", sidebarOpacity: 0.34,
            cardSurfaceHex: "#FFFFFF", cardSurfaceOpacity: 0.80, cardBorderHex: "#88B872",
            patternStyle: "meshGlow", badgeText: "护眼推荐",
            downloadUrl: "https://raw.githubusercontent.com/lumofyi/lumo-codex-deck/main/skins/packs/matcha-latte.lumoskin.json"
        ),
        SkinPackage(
            id: "ink-bamboo", name: "水墨江南", subtitle: "宣纸青黛留白 · 东方雅致韵味", category: "国风雅韵",
            author: "简光官方", version: "1.0.0", appearance: "light",
            accentHex: "#2C6B74", secondaryHex: "#5E9494",
            windowBgStartHex: "#F4F3EE", windowBgMidHex: "#E9ECE8", windowBgEndHex: "#F5F4F0",
            windowBgOpacity: 0.82, sidebarTintHex: "#DCE3DF", sidebarOpacity: 0.36,
            cardSurfaceHex: "#FCFBF8", cardSurfaceOpacity: 0.82, cardBorderHex: "#7FA6A4",
            patternStyle: "inkWash", badgeText: "国风限定",
            downloadUrl: "https://raw.githubusercontent.com/lumofyi/lumo-codex-deck/main/skins/packs/ink-bamboo.lumoskin.json"
        ),
        SkinPackage(
            id: "nebula-violet", name: "星际紫雾", subtitle: "深空星云流光 · 梦幻紫罗兰", category: "极客暗黑",
            author: "简光官方", version: "1.0.0", appearance: "dark",
            accentHex: "#A855F7", secondaryHex: "#EC4899",
            windowBgStartHex: "#120A24", windowBgMidHex: "#21113B", windowBgEndHex: "#140D26",
            windowBgOpacity: 0.86, sidebarTintHex: "#1F1238", sidebarOpacity: 0.50,
            cardSurfaceHex: "#23173D", cardSurfaceOpacity: 0.65, cardBorderHex: "#C084FC",
            patternStyle: "auroraWave", badgeText: "流光质感",
            downloadUrl: "https://raw.githubusercontent.com/lumofyi/lumo-codex-deck/main/skins/packs/nebula-violet.lumoskin.json"
        ),
        SkinPackage(
            id: "matrix-terminal", name: "黑客终端", subtitle: "翡翠代码绿 × 纯黑点阵矩阵", category: "极客暗黑",
            author: "简光官方", version: "1.0.0", appearance: "dark",
            accentHex: "#22C55E", secondaryHex: "#10B981",
            windowBgStartHex: "#050D08", windowBgMidHex: "#0A1B11", windowBgEndHex: "#06100A",
            windowBgOpacity: 0.90, sidebarTintHex: "#091A10", sidebarOpacity: 0.55,
            cardSurfaceHex: "#0E2116", cardSurfaceOpacity: 0.68, cardBorderHex: "#22C55E",
            patternStyle: "dotMatrix", badgeText: "极客必装",
            downloadUrl: "https://raw.githubusercontent.com/lumofyi/lumo-codex-deck/main/skins/packs/matrix-terminal.lumoskin.json"
        ),
        SkinPackage(
            id: "warm-latte", name: "奶油拿铁", subtitle: "焦糖燕麦暖调 · 午后咖啡馆质感", category: "治愈浅色",
            author: "简光官方", version: "1.0.0", appearance: "light",
            accentHex: "#B46934", secondaryHex: "#DCA06B",
            windowBgStartHex: "#FBF5EE", windowBgMidHex: "#F5E9DB", windowBgEndHex: "#FAF6F0",
            windowBgOpacity: 0.80, sidebarTintHex: "#EDE0CF", sidebarOpacity: 0.36,
            cardSurfaceHex: "#FFFDF9", cardSurfaceOpacity: 0.82, cardBorderHex: "#D9B38C",
            patternStyle: "meshGlow", badgeText: "温暖舒适",
            downloadUrl: "https://raw.githubusercontent.com/lumofyi/lumo-codex-deck/main/skins/packs/warm-latte.lumoskin.json"
        )
    ]

    static func sanitizeId(_ raw: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        let cleaned = raw.unicodeScalars.filter { allowed.contains($0) }.map(String.init).joined()
        return cleaned.isEmpty ? "custom-skin" : cleaned
    }

    static func loadInstalledCustomSkins(directory: URL? = nil) -> [SkinPackage] {
        let dir = directory ?? installedSkinsDirectory
        guard let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else {
            return []
        }
        var result: [SkinPackage] = []
        for url in files where url.lastPathComponent.hasSuffix(".lumoskin.json") {
            if let data = try? Data(contentsOf: url),
               let pack = try? JSONDecoder().decode(SkinPackage.self, from: data),
               !pack.id.isEmpty, !builtInIds.contains(pack.id) {
                result.append(pack)
            }
        }
        return result.sorted { $0.name < $1.name }
    }

    static func saveInstalledSkin(_ pack: SkinPackage, directory: URL? = nil) throws {
        let dir = directory ?? installedSkinsDirectory
        let fm = FileManager.default
        try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let fileURL = dir.appendingPathComponent("\(sanitizeId(pack.id)).lumoskin.json")
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try enc.encode(pack)
        try data.write(to: fileURL, options: .atomic)
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
    }

    static func uninstallSkin(id: String, directory: URL? = nil) {
        guard !builtInIds.contains(id) else { return }
        let dir = directory ?? installedSkinsDirectory
        let fileURL = dir.appendingPathComponent("\(sanitizeId(id)).lumoskin.json")
        try? FileManager.default.removeItem(at: fileURL)
    }

    /// 优先从 GitHub 下载 `.lumoskin.json` 皮肤包；若离线或网络受限则无缝回退安装内置同款皮肤包。
    static func downloadAndInstallSkin(
        _ item: SkinPackage,
        directory: URL? = nil
    ) -> (skin: SkinPackage, downloadedFromCloud: Bool) {
        if let urlStr = item.downloadUrl,
           let url = URL(string: urlStr),
           url.scheme?.lowercased() == "https",
           let data = fetchDataSync(url: url, timeout: 7),
           let remotePack = try? JSONDecoder().decode(SkinPackage.self, from: data),
           !remotePack.id.isEmpty {
            try? saveInstalledSkin(remotePack, directory: directory)
            return (remotePack, true)
        }
        try? saveInstalledSkin(item, directory: directory)
        return (item, false)
    }

    /// 异步拉取 GitHub 云端最新皮肤商店目录并与内置目录合并去重。
    static func fetchMergedCatalog(timeout: TimeInterval = 7) -> (skins: [SkinPackage], fromCloud: Bool) {
        if let url = URL(string: remoteCatalogURLString),
           let data = fetchDataSync(url: url, timeout: timeout),
           let payload = try? JSONDecoder().decode(SkinCatalogPayload.self, from: data),
           !payload.skins.isEmpty {
            var seen = Set<String>()
            var merged: [SkinPackage] = []
            for s in payload.skins where !seen.contains(s.id) {
                seen.insert(s.id)
                merged.append(s)
            }
            for s in bundledStoreCatalog where !seen.contains(s.id) {
                seen.insert(s.id)
                merged.append(s)
            }
            return (merged, true)
        }
        return (bundledStoreCatalog, false)
    }

    static func importSkinFile(from sourceURL: URL, directory: URL? = nil) throws -> SkinPackage {
        let data = try Data(contentsOf: sourceURL)
        let pack = try JSONDecoder().decode(SkinPackage.self, from: data)
        guard !pack.id.isEmpty && !pack.name.isEmpty else {
            throw NSError(domain: "SkinStoreService", code: 1, userInfo: [NSLocalizedDescriptionKey: "皮肤包缺少 id 或名称字段"])
        }
        try saveInstalledSkin(pack, directory: directory)
        return pack
    }

    private static func fetchDataSync(url: URL, timeout: TimeInterval) -> Data? {
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        req.setValue("LumoCodexDeck/\(UpdateService.currentVersion)", forHTTPHeaderField: "User-Agent")
        let sem = DispatchSemaphore(value: 0)
        var out: Data?
        URLSession.shared.dataTask(with: req) { data, resp, err in
            if err == nil, let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) {
                out = data
            }
            sem.signal()
        }.resume()
        _ = sem.wait(timeout: .now() + timeout + 1)
        return out
    }
}
