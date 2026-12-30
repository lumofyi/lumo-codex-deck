import SwiftUI
import AppKit

/// 外观明暗模式（跟随系统 / 浅色 / 深色）。
enum AppAppearanceMode: String, CaseIterable, Identifiable {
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

/// 6 套高颜值一键换肤主题（基于 Apple Liquid Glass 设计令牌驱动，切换零卡顿、零重启）。
enum AppThemeSkin: String, CaseIterable, Identifiable {
    case classic = "classic"           // 经典蓝（Apple 原生液态玻璃）
    case lumoCrimson = "lumoCrimson"   // 简光绯红（品牌朱红 #B13621）
    case auroraPurple = "auroraPurple" // 赛博极光（幻彩紫蓝）
    case emeraldMint = "emeraldMint"   // 森系薄荷（翡翠护眼绿）
    case sunsetAmber = "sunsetAmber"   // 落日琥珀（温暖金橘）
    case obsidianGold = "obsidianGold" // 极客黑金（深邃黑曜石 + 香槟金）

    var id: String { rawValue }

    var title: String {
        switch self {
        case .classic: return "经典蓝"
        case .lumoCrimson: return "简光绯红"
        case .auroraPurple: return "赛博极光"
        case .emeraldMint: return "森系薄荷"
        case .sunsetAmber: return "落日琥珀"
        case .obsidianGold: return "极客黑金"
        }
    }

    var subtitle: String {
        switch self {
        case .classic: return "原生液态玻璃"
        case .lumoCrimson: return "简光品牌联名"
        case .auroraPurple: return "科技紫蓝渐变"
        case .emeraldMint: return "清新护眼绿"
        case .sunsetAmber: return "暖调金琥珀"
        case .obsidianGold: return "深邃暗黑金"
        }
    }

    /// 主题主强调色
    var accent: Color {
        switch self {
        case .classic: return Color(red: 0.04, green: 0.48, blue: 1.00)
        case .lumoCrimson: return Color(red: 0.72, green: 0.22, blue: 0.14)
        case .auroraPurple: return Color(red: 0.49, green: 0.36, blue: 1.00)
        case .emeraldMint: return Color(red: 0.06, green: 0.68, blue: 0.48)
        case .sunsetAmber: return Color(red: 0.92, green: 0.52, blue: 0.08)
        case .obsidianGold: return Color(red: 0.88, green: 0.69, blue: 0.30)
        }
    }

    /// 主题副强调色（用于渐变动效与双色色块）
    var secondaryAccent: Color {
        switch self {
        case .classic: return Color(red: 0.24, green: 0.66, blue: 1.00)
        case .lumoCrimson: return Color(red: 0.92, green: 0.42, blue: 0.26)
        case .auroraPurple: return Color(red: 0.20, green: 0.76, blue: 0.98)
        case .emeraldMint: return Color(red: 0.16, green: 0.80, blue: 0.68)
        case .sunsetAmber: return Color(red: 0.94, green: 0.35, blue: 0.18)
        case .obsidianGold: return Color(red: 0.96, green: 0.82, blue: 0.48)
        }
    }

    /// 皮肤色块预览渐变
    var swatchGradient: LinearGradient {
        LinearGradient(colors: [accent, secondaryAccent], startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    /// 若该皮肤为专属暗黑风格（如黑金），自动优先强制深色外观
    var forcedAppearance: NSAppearance? {
        self == .obsidianGold ? NSAppearance(named: .darkAqua) : nil
    }

    /// 叠加在系统毛玻璃之上的克制氛围光晕（保持 100% 文字对比度与通透质感）
    @ViewBuilder
    func ambientWash(for colorScheme: ColorScheme) -> some View {
        switch self {
        case .classic:
            Color.clear
        case .obsidianGold:
            LinearGradient(
                colors: [
                    Color(red: 0.07, green: 0.07, blue: 0.09).opacity(0.62),
                    Color(red: 0.12, green: 0.10, blue: 0.07).opacity(0.45)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .allowsHitTesting(false)
        default:
            let opTop: Double = colorScheme == .dark ? 0.13 : 0.075
            let opBot: Double = colorScheme == .dark ? 0.06 : 0.035
            LinearGradient(
                colors: [accent.opacity(opTop), secondaryAccent.opacity(opBot), Color.clear],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .allowsHitTesting(false)
        }
    }
}
