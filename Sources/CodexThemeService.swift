import Foundation
import SwiftUI

/// 官方 GPT Codex 桌面端皮肤包（100% 遵循官方 `~/.codex/config.toml` `[desktop]` 外观协议与 `codex-theme-v1` 导入规范）。
struct CodexThemePack: Codable, Identifiable, Equatable {
    let id: String
    let name: String
    let subtitle: String
    let category: String
    let author: String
    let version: String
    /// `"dark"` | `"light"`
    let variant: String
    /// 必须属于 Codex 官方内置 29 套代码主题 ID
    let codeThemeId: String
    let accent: String
    let surface: String
    let ink: String
    let contrast: Int
    let opaqueWindows: Bool
    let diffAdded: String
    let diffRemoved: String
    let skill: String
    let badgeText: String?
    let downloadUrl: String?

    var isDark: Bool { variant.lowercased() == "dark" }
    var isBuiltIn: Bool { CodexThemeService.builtInIds.contains(id) }

    var accentColor: Color { Color(lumoHex: accent) ?? Color.accentColor }
    var surfaceColor: Color { Color(lumoHex: surface) ?? (isDark ? Color(red: 0.09, green: 0.09, blue: 0.09) : Color.white) }
    var inkColor: Color { Color(lumoHex: ink) ?? (isDark ? Color.white : Color.black) }
    var diffAddedColor: Color { Color(lumoHex: diffAdded) ?? Color.green }
    var diffRemovedColor: Color { Color(lumoHex: diffRemoved) ?? Color.red }
    var skillColor: Color { Color(lumoHex: skill) ?? Color.purple }

    /// 生成官方 Codex 桌面端（设置 → 外观 → 导入）可直接粘贴生效的 `codex-theme-v1:{...}` 主题口令（零重启即时生效）。
    var codexThemeV1String: String {
        let clampedContrast = max(0, min(100, contrast))
        let safeCodeId = CodexThemeService.validCodeThemeIds.contains(codeThemeId) ? codeThemeId : "codex"
        let safeVariant = isDark ? "dark" : "light"
        return "codex-theme-v1:{\"codeThemeId\":\"\(safeCodeId)\",\"theme\":{\"accent\":\"\(accent)\",\"contrast\":\(clampedContrast),\"fonts\":{\"code\":null,\"ui\":null},\"ink\":\"\(ink)\",\"opaqueWindows\":\(opaqueWindows ? "true" : "false"),\"semanticColors\":{\"diffAdded\":\"\(diffAdded)\",\"diffRemoved\":\"\(diffRemoved)\",\"skill\":\"\(skill)\"},\"surface\":\"\(surface)\"},\"variant\":\"\(safeVariant)\"}"
    }
}

struct CodexThemeCatalogPayload: Codable {
    let schemaVersion: Int
    let updatedAt: String?
    let skins: [CodexThemePack]
}

/// 当前 `~/.codex/config.toml` 中检测到的 Codex 桌面端皮肤状态。
struct CurrentCodexDesktopTheme: Equatable {
    let appearanceTheme: String // "system" | "light" | "dark"
    let codeThemeId: String
    let accent: String?
    let surface: String?
    let ink: String?
    let matchedPackId: String?
    let matchedPackName: String?
}

/// GPT Codex 官方桌面端皮肤管理与可下载皮肤商店引擎：
/// - **零改包、零注入、零封号风险**：严格写入官方 `agentAccess: "read-write"` 公开配置 `~/.codex/config.toml` 的 `[desktop]` 区块；
/// - 写前自动生成 `~/.codex/config.toml.codexdeck.bak` 备份，绝不破坏其他配置与注释；
/// - 支持 6 套内置经典 + 8 套云端免费下载包 + 任意 `codex-theme-v1:` 口令导入/复制 + 一键恢复官方默认。
enum CodexThemeService {
    static let remoteCatalogURLString = "https://raw.githubusercontent.com/lumofyi/lumo-codex-deck/main/skins/codex-catalog.json"

    /// 官方 Codex 桌面端内置校验通过的 29 个 `codeThemeId`
    static let validCodeThemeIds: Set<String> = [
        "ayu", "catppuccin", "codex", "dracula", "everforest", "github", "gruvbox",
        "linear", "lobster", "material", "matrix", "monokai", "absolutely", "night-owl",
        "nord", "notion", "og", "oscurange", "one", "proof", "raycast", "rose-pine",
        "sentry", "solarized", "temple", "tokyo-night", "vercel", "vscode-plus", "xcode"
    ]

    static var defaultCodexHome: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex", isDirectory: true)
    }

    static var installedCodexSkinsDir: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/LumoCodexDeck/codex-skins", isDirectory: true)
    }

    static let builtInIds: Set<String> = Set(builtInPacks.map(\.id))

    /// 6 套内置即装即用的 Codex 桌面端经典皮肤
    static let builtInPacks: [CodexThemePack] = [
        CodexThemePack(
            id: "codex-default-dark", name: "Codex 官方暗黑", subtitle: "OpenAI 原生液态玻璃暗黑主题",
            category: "内置经典", author: "OpenAI 官方", version: "1.0.0",
            variant: "dark", codeThemeId: "codex",
            accent: "#339CFF", surface: "#181818", ink: "#FFFFFF",
            contrast: 60, opaqueWindows: false,
            diffAdded: "#40C977", diffRemoved: "#FA423E", skill: "#AD7BF9",
            badgeText: "官方原生", downloadUrl: nil
        ),
        CodexThemePack(
            id: "codex-default-light", name: "Codex 官方浅色", subtitle: "OpenAI 原生纯净通透浅色主题",
            category: "内置经典", author: "OpenAI 官方", version: "1.0.0",
            variant: "light", codeThemeId: "codex",
            accent: "#339CFF", surface: "#FFFFFF", ink: "#1A1C1F",
            contrast: 45, opaqueWindows: false,
            diffAdded: "#00A240", diffRemoved: "#BA2623", skill: "#924FF7",
            badgeText: "官方原生", downloadUrl: nil
        ),
        CodexThemePack(
            id: "codex-tokyo-night", name: "东京夜色 · Tokyo Night", subtitle: "深邃靛蓝夜空 · 霓虹蓝紫高亮与高辨识代码色",
            category: "极客暗黑", author: "简光官方", version: "1.0.0",
            variant: "dark", codeThemeId: "tokyo-night",
            accent: "#7AA2F7", surface: "#1A1B26", ink: "#C0CAF5",
            contrast: 58, opaqueWindows: true,
            diffAdded: "#9ECE6A", diffRemoved: "#F7768E", skill: "#BB9AF7",
            badgeText: "开发者最爱", downloadUrl: nil
        ),
        CodexThemePack(
            id: "codex-catppuccin-mocha", name: "Catppuccin 莫兰迪暗夜", subtitle: "柔雾炭黑底色 · 薰衣草紫高亮与低疲劳对比",
            category: "极客暗黑", author: "简光官方", version: "1.0.0",
            variant: "dark", codeThemeId: "catppuccin",
            accent: "#CBA6F7", surface: "#1E1E2E", ink: "#CDD6F4",
            contrast: 56, opaqueWindows: true,
            diffAdded: "#A6E3A1", diffRemoved: "#F38BA8", skill: "#F5C2E7",
            badgeText: "温柔护眼", downloadUrl: nil
        ),
        CodexThemePack(
            id: "codex-catppuccin-latte", name: "Catppuccin 拿铁浅色", subtitle: "柔和薰衣草拿铁浅色 · 莫兰迪紫罗兰强调色",
            category: "治愈浅色", author: "简光官方", version: "1.0.0",
            variant: "light", codeThemeId: "catppuccin",
            accent: "#7C3AED", surface: "#E6E9F4", ink: "#2A2E45",
            contrast: 56, opaqueWindows: true,
            diffAdded: "#40A02B", diffRemoved: "#D20F39", skill: "#EA76CB",
            badgeText: "清新浅色", downloadUrl: nil
        ),
        CodexThemePack(
            id: "codex-nord", name: "Nord 北欧极昼", subtitle: "冰川雾蓝暗夜 · 极简克制长时编码神器",
            category: "极客暗黑", author: "简光官方", version: "1.0.0",
            variant: "dark", codeThemeId: "nord",
            accent: "#88C0D0", surface: "#242933", ink: "#ECEFF4",
            contrast: 55, opaqueWindows: true,
            diffAdded: "#A3BE8C", diffRemoved: "#BF616A", skill: "#B48EAD",
            badgeText: "极简冰川", downloadUrl: nil
        )
    ]

    /// 8 套云端精选可下载 Codex 皮肤包（内置离线镜像兜底 + 同步 GitHub `skins/codex-catalog.json`）
    static let bundledStorePacks: [CodexThemePack] = [
        CodexThemePack(
            id: "codex-sakura", name: "樱花物语 · Sakura", subtitle: "日系樱粉柔白底色 · 玫瑰红高亮与紫樱技能色",
            category: "治愈浅色", author: "简光官方", version: "1.0.0",
            variant: "light", codeThemeId: "rose-pine",
            accent: "#D93B72", surface: "#FCE6F0", ink: "#2D1520",
            contrast: 56, opaqueWindows: true,
            diffAdded: "#16A34A", diffRemoved: "#E11D48", skill: "#A855F7",
            badgeText: "人气爆款",
            downloadUrl: "https://raw.githubusercontent.com/lumofyi/lumo-codex-deck/main/skins/codex-packs/codex-sakura.codexskin.json"
        ),
        CodexThemePack(
            id: "codex-cyberpunk", name: "霓虹夜城 2077", subtitle: "深空紫黑底色 · 赛博洋红高亮与荧光青技能色",
            category: "极客暗黑", author: "简光官方", version: "1.0.0",
            variant: "dark", codeThemeId: "dracula",
            accent: "#FF2E93", surface: "#0E0A1D", ink: "#F4F1FF",
            contrast: 62, opaqueWindows: true,
            diffAdded: "#00E5A0", diffRemoved: "#FF4D6D", skill: "#00E5FF",
            badgeText: "赛博炫酷",
            downloadUrl: "https://raw.githubusercontent.com/lumofyi/lumo-codex-deck/main/skins/codex-packs/codex-cyberpunk.codexskin.json"
        ),
        CodexThemePack(
            id: "codex-matrix", name: "黑客矩阵 · Matrix", subtitle: "纯黑终端绿 · 极客代码高亮与高对比度护眼",
            category: "极客暗黑", author: "简光官方", version: "1.0.0",
            variant: "dark", codeThemeId: "matrix",
            accent: "#22C55E", surface: "#070F0A", ink: "#E6FBE9",
            contrast: 64, opaqueWindows: true,
            diffAdded: "#4ADE80", diffRemoved: "#F87171", skill: "#2DD4BF",
            badgeText: "极客必装",
            downloadUrl: "https://raw.githubusercontent.com/lumofyi/lumo-codex-deck/main/skins/codex-packs/codex-matrix.codexskin.json"
        ),
        CodexThemePack(
            id: "codex-matcha", name: "京都抹茶 · Everforest", subtitle: "低饱和柔绿浅色 · 长时阅读与写代码零眼疲劳",
            category: "治愈浅色", author: "简光官方", version: "1.0.0",
            variant: "light", codeThemeId: "everforest",
            accent: "#2D6E3E", surface: "#E5EFE1", ink: "#18261B",
            contrast: 56, opaqueWindows: true,
            diffAdded: "#2F855A", diffRemoved: "#C53030", skill: "#7C3AED",
            badgeText: "护眼推荐",
            downloadUrl: "https://raw.githubusercontent.com/lumofyi/lumo-codex-deck/main/skins/codex-packs/codex-matcha.codexskin.json"
        ),
        CodexThemePack(
            id: "codex-rose-pine", name: "玫瑰松林 · Rosé Pine", subtitle: "暗紫丝绒夜色 · 珊瑚粉点缀与薰衣草技能色",
            category: "极客暗黑", author: "简光官方", version: "1.0.0",
            variant: "dark", codeThemeId: "rose-pine",
            accent: "#EB6F92", surface: "#191724", ink: "#E0DEF4",
            contrast: 58, opaqueWindows: false,
            diffAdded: "#9CCFD8", diffRemoved: "#EB6F92", skill: "#C4A7E7",
            badgeText: "设计师最爱",
            downloadUrl: "https://raw.githubusercontent.com/lumofyi/lumo-codex-deck/main/skins/codex-packs/codex-rose-pine.codexskin.json"
        ),
        CodexThemePack(
            id: "codex-obsidian-gold", name: "极客黑金 · Obsidian", subtitle: "黑曜石质感底色 · 香槟流金高亮与琥珀代码主题",
            category: "极客暗黑", author: "简光官方", version: "1.0.0",
            variant: "dark", codeThemeId: "oscurange",
            accent: "#E5B54F", surface: "#111115", ink: "#F7F3E8",
            contrast: 60, opaqueWindows: true,
            diffAdded: "#4ADE80", diffRemoved: "#F87171", skill: "#F59E0B",
            badgeText: "黑金旗舰",
            downloadUrl: "https://raw.githubusercontent.com/lumofyi/lumo-codex-deck/main/skins/codex-packs/codex-obsidian-gold.codexskin.json"
        ),
        CodexThemePack(
            id: "codex-ink-bamboo", name: "水墨江南 · 宣纸青黛", subtitle: "东方青竹宣纸底色 · 青黛主色与温润阅读体验",
            category: "国风雅韵", author: "简光官方", version: "1.0.0",
            variant: "light", codeThemeId: "notion",
            accent: "#1F6E78", surface: "#E8EDE5", ink: "#162424",
            contrast: 58, opaqueWindows: true,
            diffAdded: "#1E7F5C", diffRemoved: "#C0392B", skill: "#6D5CAE",
            badgeText: "国风限定",
            downloadUrl: "https://raw.githubusercontent.com/lumofyi/lumo-codex-deck/main/skins/codex-packs/codex-ink-bamboo.codexskin.json"
        ),
        CodexThemePack(
            id: "codex-gruvbox", name: "暖调复古 · Gruvbox", subtitle: "经典温暖暗褐底色 · 琥珀橘高亮与护眼低蓝光",
            category: "极客暗黑", author: "简光官方", version: "1.0.0",
            variant: "dark", codeThemeId: "gruvbox",
            accent: "#FE8019", surface: "#1D2021", ink: "#EBDBB2",
            contrast: 58, opaqueWindows: true,
            diffAdded: "#B8BB26", diffRemoved: "#FB4934", skill: "#D3869B",
            badgeText: "经典护眼",
            downloadUrl: "https://raw.githubusercontent.com/lumofyi/lumo-codex-deck/main/skins/codex-packs/codex-gruvbox.codexskin.json"
        )
    ]

    // MARK: - Installed Local Codex Skins Store

    static func loadInstalledCustomPacks(directory: URL? = nil) -> [CodexThemePack] {
        let dir = directory ?? installedCodexSkinsDir
        guard let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else {
            return []
        }
        var out: [CodexThemePack] = []
        for url in files where url.lastPathComponent.hasSuffix(".codexskin.json") {
            if let data = try? Data(contentsOf: url),
               let pack = try? JSONDecoder().decode(CodexThemePack.self, from: data),
               !pack.id.isEmpty, !builtInIds.contains(pack.id) {
                out.append(pack)
            }
        }
        return out.sorted { $0.name < $1.name }
    }

    static func saveInstalledPack(_ pack: CodexThemePack, directory: URL? = nil) throws {
        let dir = directory ?? installedCodexSkinsDir
        let fm = FileManager.default
        try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let fileURL = dir.appendingPathComponent("\(SkinStoreService.sanitizeId(pack.id)).codexskin.json")
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try enc.encode(pack)
        try data.write(to: fileURL, options: .atomic)
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
    }

    static func uninstallPack(id: String, directory: URL? = nil) {
        guard !builtInIds.contains(id) else { return }
        let dir = directory ?? installedCodexSkinsDir
        let fileURL = dir.appendingPathComponent("\(SkinStoreService.sanitizeId(id)).codexskin.json")
        try? FileManager.default.removeItem(at: fileURL)
    }

    static func downloadAndInstallPack(
        _ item: CodexThemePack,
        directory: URL? = nil
    ) -> (pack: CodexThemePack, fromCloud: Bool) {
        if let urlStr = item.downloadUrl,
           let url = URL(string: urlStr),
           url.scheme?.lowercased() == "https",
           let data = fetchDataSync(url: url, timeout: 7),
           let remote = try? JSONDecoder().decode(CodexThemePack.self, from: data),
           !remote.id.isEmpty {
            try? saveInstalledPack(remote, directory: directory)
            return (remote, true)
        }
        try? saveInstalledPack(item, directory: directory)
        return (item, false)
    }

    static func fetchMergedCatalog(timeout: TimeInterval = 7) -> (packs: [CodexThemePack], fromCloud: Bool) {
        if let url = URL(string: remoteCatalogURLString),
           let data = fetchDataSync(url: url, timeout: timeout),
           let payload = try? JSONDecoder().decode(CodexThemeCatalogPayload.self, from: data),
           !payload.skins.isEmpty {
            var seen = Set<String>()
            var merged: [CodexThemePack] = []
            for p in payload.skins + bundledStorePacks where !seen.contains(p.id) {
                seen.insert(p.id)
                merged.append(p)
            }
            return (merged, true)
        }
        return (bundledStorePacks, false)
    }

    /// 解析任意 `codex-theme-v1:{...}` 社区分享口令，一键转为可安装与应用的 `CodexThemePack`。
    static func parseCodexThemeV1String(_ raw: String, customName: String? = nil) -> CodexThemePack? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("codex-theme-v1:") else { return nil }
        let jsonPart = String(trimmed.dropFirst("codex-theme-v1:".count)).trimmingCharacters(in: .whitespacesAndNewlines)
        guard let data = jsonPart.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let theme = obj["theme"] as? [String: Any],
              let accent = theme["accent"] as? String,
              let surface = theme["surface"] as? String,
              let ink = theme["ink"] as? String,
              isValidHex(accent), isValidHex(surface), isValidHex(ink) else {
            return nil
        }
        let variant = ((obj["variant"] as? String)?.lowercased() == "light") ? "light" : "dark"
        let rawCodeId = (obj["codeThemeId"] as? String) ?? "codex"
        let codeId = validCodeThemeIds.contains(rawCodeId) ? rawCodeId : "codex"
        let contrast = max(0, min(100, (theme["contrast"] as? Int) ?? (variant == "dark" ? 60 : 45)))
        let opaque = (theme["opaqueWindows"] as? Bool) ?? true
        let sem = theme["semanticColors"] as? [String: Any]
        let diffAdd = (sem?["diffAdded"] as? String).flatMap { isValidHex($0) ? $0 : nil } ?? (variant == "dark" ? "#40C977" : "#00A240")
        let diffRem = (sem?["diffRemoved"] as? String).flatMap { isValidHex($0) ? $0 : nil } ?? (variant == "dark" ? "#FA423E" : "#BA2623")
        let skill = (sem?["skill"] as? String).flatMap { isValidHex($0) ? $0 : nil } ?? (variant == "dark" ? "#AD7BF9" : "#924FF7")
        let title = (customName?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 }
            ?? "导入皮肤 · \(codeId)"
        let id = "imported-\(Int(Date().timeIntervalSince1970))"
        return CodexThemePack(
            id: id, name: title, subtitle: "通过 codex-theme-v1 口令导入（\(codeId)）",
            category: variant == "dark" ? "极客暗黑" : "治愈浅色",
            author: "用户导入", version: "1.0.0",
            variant: variant, codeThemeId: codeId,
            accent: accent, surface: surface, ink: ink,
            contrast: contrast, opaqueWindows: opaque,
            diffAdded: diffAdd, diffRemoved: diffRem, skill: skill,
            badgeText: "口令导入", downloadUrl: nil
        )
    }

    // MARK: - Surgical Official ~/.codex/config.toml Reader & Writer

    static func readCurrentDesktopTheme(codexHome: URL? = nil, installedPacks: [CodexThemePack]? = nil) -> CurrentCodexDesktopTheme {
        let home = codexHome ?? defaultCodexHome
        let cfgURL = home.appendingPathComponent("config.toml")
        let raw = (try? String(contentsOf: cfgURL, encoding: .utf8)) ?? ""
        let lines = raw.components(separatedBy: .newlines)

        var section = ""
        var appTheme = "system"
        var darkCode = "codex"
        var lightCode = "codex"
        var darkAccent: String?, darkSurface: String?, darkInk: String?
        var lightAccent: String?, lightSurface: String?, lightInk: String?

        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed.hasPrefix("#") { continue }
            if trimmed.hasPrefix("[") && trimmed.hasSuffix("]") && !trimmed.hasPrefix("[[") {
                section = String(trimmed.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces)
                continue
            }
            guard let eq = trimmed.firstIndex(of: "=") else { continue }
            let k = trimmed[..<eq].trimmingCharacters(in: .whitespaces)
            let v = unquote(String(trimmed[trimmed.index(after: eq)...]))
            if section == "desktop" {
                if k == "appearanceTheme" { appTheme = v }
                else if k == "appearanceDarkCodeThemeId" { darkCode = v }
                else if k == "appearanceLightCodeThemeId" { lightCode = v }
            } else if section == "desktop.appearanceDarkChromeTheme" {
                if k == "accent" { darkAccent = v }
                else if k == "surface" { darkSurface = v }
                else if k == "ink" { darkInk = v }
            } else if section == "desktop.appearanceLightChromeTheme" {
                if k == "accent" { lightAccent = v }
                else if k == "surface" { lightSurface = v }
                else if k == "ink" { lightInk = v }
            }
        }

        let isLight = appTheme.lowercased() == "light"
        let activeCode = isLight ? lightCode : darkCode
        let activeAccent = isLight ? lightAccent : darkAccent
        let activeSurface = isLight ? lightSurface : darkSurface
        let activeInk = isLight ? lightInk : darkInk

        let pool = installedPacks ?? (builtInPacks + loadInstalledCustomPacks())
        let matched = pool.first { p in
            p.variant.lowercased() == (isLight ? "light" : "dark")
                && p.codeThemeId.lowercased() == activeCode.lowercased()
                && p.surface.lowercased() == (activeSurface ?? "").lowercased()
                && p.accent.lowercased() == (activeAccent ?? "").lowercased()
        }

        return CurrentCodexDesktopTheme(
            appearanceTheme: appTheme,
            codeThemeId: activeCode,
            accent: activeAccent,
            surface: activeSurface,
            ink: activeInk,
            matchedPackId: matched?.id,
            matchedPackName: matched?.name
        )
    }

    /// 安全写入官方 `~/.codex/config.toml` `[desktop]` 外观区块（写前自动备份 `config.toml.codexdeck.bak`）。
    static func applyToCodexDesktop(_ pack: CodexThemePack, codexHome: URL? = nil) throws {
        let home = codexHome ?? defaultCodexHome
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        let cfgURL = home.appendingPathComponent("config.toml")
        let original = (try? String(contentsOf: cfgURL, encoding: .utf8)) ?? ""
        backupConfigIfExists(cfgURL)
        let patched = patchConfigToml(original, applying: pack)
        try patched.write(to: cfgURL, atomically: true, encoding: .utf8)
    }

    /// 一键恢复 Codex 桌面端至官方原生默认皮肤。
    static func resetCodexDesktopToDefault(codexHome: URL? = nil) throws {
        let home = codexHome ?? defaultCodexHome
        let cfgURL = home.appendingPathComponent("config.toml")
        guard FileManager.default.fileExists(atPath: cfgURL.path) else { return }
        let original = (try? String(contentsOf: cfgURL, encoding: .utf8)) ?? ""
        backupConfigIfExists(cfgURL)
        let patched = patchConfigTomlReset(original)
        try patched.write(to: cfgURL, atomically: true, encoding: .utf8)
    }

    /// 纯函数：将 `CodexThemePack` 精确注入 TOML 文本（便于单元测试及 `tomllib` 严格语法验证）。
    static func patchConfigToml(_ text: String, applying pack: CodexThemePack) -> String {
        let isDark = pack.isDark
        let variantStr = isDark ? "dark" : "light"
        let codeKey = isDark ? "appearanceDarkCodeThemeId" : "appearanceLightCodeThemeId"
        let chromeTable = isDark ? "desktop.appearanceDarkChromeTheme" : "desktop.appearanceLightChromeTheme"
        let safeCodeId = validCodeThemeIds.contains(pack.codeThemeId) ? pack.codeThemeId : "codex"
        let clampedContrast = max(0, min(100, pack.contrast))

        // 1. 移除旧的同 variant ChromeTheme 及其子表（.fonts / .semanticColors）
        var result = removeSections(in: text, matchingPrefixes: [chromeTable])

        // 2. 在 [desktop] 表中 upsert `appearanceTheme`、`appearance*CodeThemeId`，
        //    并关闭 `accessibilityHighContrast`（防止高对比度模式将自定义皮肤强行覆盖为纯白/纯黑）
        result = upsertKeyInSection(in: result, section: "desktop", key: "appearanceTheme", rawValue: "\"\(variantStr)\"")
        result = upsertKeyInSection(in: result, section: "desktop", key: codeKey, rawValue: "\"\(safeCodeId)\"")
        result = upsertKeyInSection(in: result, section: "desktop", key: "accessibilityHighContrast", rawValue: "false")

        // 3. 在 [desktop] 之后追加结构清晰的标准 TOML 子表：
        //    注意：Codex Desktop 的 Zod 校验要求 `fonts.code` 与 `fonts.ui` 必须存在（string | null，不可缺失），
        //    写入 `""` 可 100% 通过 Zod 校验并在加载时由 `o.trim() || null` 自动归一化为官方默认字体！
        let blockLines: [String] = [
            "",
            "[\(chromeTable)]",
            "accent = \"\(pack.accent)\"",
            "accentSource = \"custom\"",
            "contrast = \(clampedContrast)",
            "ink = \"\(pack.ink)\"",
            "opaqueWindows = \(pack.opaqueWindows ? "true" : "false")",
            "surface = \"\(pack.surface)\"",
            "",
            "[\(chromeTable).fonts]",
            "code = \"\"",
            "ui = \"\"",
            "",
            "[\(chromeTable).semanticColors]",
            "diffAdded = \"\(pack.diffAdded)\"",
            "diffRemoved = \"\(pack.diffRemoved)\"",
            "skill = \"\(pack.skill)\""
        ]
        result = insertBlockAfterSection(in: result, section: "desktop", blockLines: blockLines)
        return result.hasSuffix("\n") ? result : result + "\n"
    }

    static func patchConfigTomlReset(_ text: String) -> String {
        var result = removeSections(in: text, matchingPrefixes: [
            "desktop.appearanceDarkChromeTheme",
            "desktop.appearanceLightChromeTheme"
        ])
        result = upsertKeyInSection(in: result, section: "desktop", key: "appearanceTheme", rawValue: "\"system\"")
        result = upsertKeyInSection(in: result, section: "desktop", key: "appearanceDarkCodeThemeId", rawValue: "\"codex\"")
        result = upsertKeyInSection(in: result, section: "desktop", key: "appearanceLightCodeThemeId", rawValue: "\"codex\"")
        result = upsertKeyInSection(in: result, section: "desktop", key: "accessibilityHighContrast", rawValue: "\"system\"")
        return result.hasSuffix("\n") ? result : result + "\n"
    }

    // MARK: - TOML Helpers

    private static func removeSections(in text: String, matchingPrefixes prefixes: [String]) -> String {
        let lines = text.components(separatedBy: "\n")
        var out: [String] = []
        var skipping = false

        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("[") && trimmed.hasSuffix("]") && !trimmed.hasPrefix("[[") {
                let inner = String(trimmed.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces)
                skipping = prefixes.contains { p in inner == p || inner.hasPrefix(p + ".") }
                if skipping { continue }
            }
            if !skipping {
                out.append(line)
            }
        }
        // 压缩连续超过 2 行的空行
        var compacted: [String] = []
        var emptyRun = 0
        for l in out {
            if l.trimmingCharacters(in: .whitespaces).isEmpty {
                emptyRun += 1
                if emptyRun <= 2 { compacted.append(l) }
            } else {
                emptyRun = 0
                compacted.append(l)
            }
        }
        return compacted.joined(separator: "\n")
    }

    private static func upsertKeyInSection(in text: String, section: String, key: String, rawValue: String) -> String {
        var lines = text.isEmpty ? [] : text.components(separatedBy: "\n")
        var secStart: Int?
        var secEnd = lines.count

        for i in 0..<lines.count {
            let t = lines[i].trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("[") && t.hasSuffix("]") && !t.hasPrefix("[[") {
                let inner = String(t.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces)
                if secStart != nil {
                    secEnd = i
                    break
                }
                if inner == section {
                    secStart = i
                }
            }
        }

        let newLine = "\(key) = \(rawValue)"
        guard let start = secStart else {
            if !lines.isEmpty && !(lines.last?.isEmpty ?? true) { lines.append("") }
            lines.append("[\(section)]")
            lines.append(newLine)
            return lines.joined(separator: "\n")
        }

        for i in (start + 1)..<secEnd {
            let t = lines[i].trimmingCharacters(in: .whitespaces)
            if let eq = t.firstIndex(of: "=") {
                let k = t[..<eq].trimmingCharacters(in: .whitespaces)
                if k == key {
                    lines[i] = newLine
                    return lines.joined(separator: "\n")
                }
            }
        }

        var insertAt = secEnd
        while insertAt > start + 1 && lines[insertAt - 1].trimmingCharacters(in: .whitespaces).isEmpty {
            insertAt -= 1
        }
        lines.insert(newLine, at: insertAt)
        return lines.joined(separator: "\n")
    }

    private static func insertBlockAfterSection(in text: String, section: String, blockLines: [String]) -> String {
        var lines = text.components(separatedBy: "\n")
        var secStart: Int?
        var secEnd = lines.count
        for i in 0..<lines.count {
            let t = lines[i].trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("[") && t.hasSuffix("]") && !t.hasPrefix("[[") {
                let inner = String(t.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces)
                if secStart != nil {
                    secEnd = i
                    break
                }
                if inner == section { secStart = i }
            }
        }
        var insertAt = secEnd
        while insertAt > 0 && lines[insertAt - 1].trimmingCharacters(in: .whitespaces).isEmpty {
            insertAt -= 1
        }
        lines.insert(contentsOf: blockLines + [""], at: insertAt)
        return lines.joined(separator: "\n")
    }

    private static func backupConfigIfExists(_ cfgURL: URL) {
        let fm = FileManager.default
        guard fm.fileExists(atPath: cfgURL.path) else { return }
        let bak = cfgURL.deletingLastPathComponent().appendingPathComponent("config.toml.codexdeck.bak")
        if fm.fileExists(atPath: bak.path) { try? fm.removeItem(at: bak) }
        try? fm.copyItem(at: cfgURL, to: bak)
    }

    private static func isValidHex(_ s: String) -> Bool {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        guard t.count == 7, t.hasPrefix("#") else { return false }
        return UInt64(t.dropFirst(), radix: 16) != nil
    }

    private static func unquote(_ raw: String) -> String {
        let s = raw.trimmingCharacters(in: .whitespaces)
        if s.count >= 2 && ((s.hasPrefix("\"") && s.hasSuffix("\"")) || (s.hasPrefix("'") && s.hasSuffix("'"))) {
            return String(s.dropFirst().dropLast())
        }
        return s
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
