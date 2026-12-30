import Foundation
import Darwin

/// 可安全清理的磁盘分类标识。
enum CodexCleanCategoryID: String, CaseIterable, Identifiable {
    case visualizations = "visualizations"
    case generatedImages = "generated_images"
    case computerUseRefresh = "computer_use_refresh"
    case tempFiles = "temp_files"
    case worktrees = "worktrees"
    case cacheLogs = "cache_logs"
    case archivedSessions = "archived_sessions"
    case oldSessions = "old_sessions"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .visualizations: return "可视化预览与录像"
        case .generatedImages: return "AI 生成图片缓存"
        case .computerUseRefresh: return "Computer Use 更新残留"
        case .tempFiles: return "临时目录与中断残留"
        case .worktrees: return "残留 Git Worktree"
        case .cacheLogs: return "缓存与快照日志"
        case .archivedSessions: return "已归档历史会话"
        case .oldSessions: return "久远会话日志（谨慎）"
        }
    }

    var subtitle: String {
        switch self {
        case .visualizations: return "visualizations/ · 可视化回放与渲染产物"
        case .generatedImages: return "generated_images/ · 历史生图本地缓存"
        case .computerUseRefresh: return "computer-use/.refresh-* · 仅清升级残留，保留主程序"
        case .tempFiles: return ".tmp/git-* 与全局状态临时残留文件"
        case .worktrees: return "worktrees/ · 历史并行开发副本目录"
        case .cacheLogs: return "cache / shell_snapshots / turn-diff / logs"
        case .archivedSessions: return "archived_sessions/ · 已归档旧对话"
        case .oldSessions: return "sessions/ · 仅清理超过保留天数的旧 JSONL（默认不勾选）"
        }
    }

    var icon: String {
        switch self {
        case .visualizations: return "film.stack"
        case .generatedImages: return "photo.stack"
        case .computerUseRefresh: return "arrow.triangle.2.circlepath.circle"
        case .tempFiles: return "doc.badge.clock"
        case .worktrees: return "arrow.triangle.branch"
        case .cacheLogs: return "internaldrive"
        case .archivedSessions: return "archivebox"
        case .oldSessions: return "clock.arrow.circlepath"
        }
    }

    /// 默认勾选批量清理的类别（默认不勾活跃 sessions，杜绝误删近期会话统计）
    var defaultSelected: Bool {
        self != .oldSessions
    }

    /// 即使选择“全部”，也不删除最近 10 分钟内被写入的文件，保护运行中的 Codex
    var minGuardAgeSeconds: TimeInterval {
        switch self {
        case .oldSessions: return 7 * 86400
        case .archivedSessions: return 86400
        default: return 600
        }
    }
}

/// 单个磁盘清理分类的扫描结果。
struct CodexCleanCategory: Identifiable, Equatable {
    let category: CodexCleanCategoryID
    let totalBytes: Int64
    let reclaimableBytes: Int64
    let totalItems: Int
    let reclaimableItems: Int
    let reclaimablePaths: [String]

    var id: CodexCleanCategoryID { category }
}

/// 磁盘扫描总快照。
struct CodexDiskScanSummary: Equatable {
    let codexHomePath: String
    let retentionDays: Int
    let categories: [CodexCleanCategory]
    let scannedAt: Date

    var totalBytes: Int64 { categories.reduce(0) { $0 + $1.totalBytes } }
    var totalReclaimableBytes: Int64 { categories.reduce(0) { $0 + $1.reclaimableBytes } }
    var totalReclaimableItems: Int { categories.reduce(0) { $0 + $1.reclaimableItems } }
}

/// 清理执行结果。
struct CodexCleanResult: Equatable {
    let freedBytes: Int64
    let removedItems: Int
    let skippedItems: Int
}

/// 100% 本地安全磁盘瘦身引擎：
/// - 硬编码保护清单：绝不触碰 `auth.json`、`accounts/`、`config.toml`、`AGENTS.md`、`hooks.json`、`skills/`、`plugins/`、`memories*`、`*.sqlite*` 与 `.app` 应用包；
/// - 支持按保留天数（7 / 14 / 30 天 / 全部可清）计算可释放空间，并带活跃文件 10 分钟防误删保护。
enum CodexCleanerService {
    /// 受绝对保护的顶层名称（任何情况下绝不删除）
    private static let protectedTopNames: Set<String> = [
        "auth.json", "accounts", "config.toml", "AGENTS.md", "hooks.json",
        "rules", "skills", "plugins", "memories", "memories_v2", "agents",
        "automations", "scripts", "session_index.jsonl", "history.jsonl",
        "installation_id", "models_cache.json"
    ]

    static var defaultCodexHome: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex", isDirectory: true)
    }

    /// 校验某个路径是否允许被清理（双保险防护，防止符号链接越界或误删敏感文件）。
    static func isSafeToClean(path: String, codexHome: URL) -> Bool {
        let stdHome = codexHome.standardizedFileURL.path
        let stdTarget = URL(fileURLWithPath: path).standardizedFileURL.path
        guard stdTarget.hasPrefix(stdHome + "/") else { return false }
        let rel = String(stdTarget.dropFirst(stdHome.count + 1))
        guard !rel.isEmpty else { return false }

        let components = rel.split(separator: "/").map(String.init)
        guard let first = components.first else { return false }
        if protectedTopNames.contains(first) { return false }
        if first.hasPrefix("auth.json") || first.hasPrefix("config.toml") { return false }
        if first.hasSuffix(".sqlite") || first.hasSuffix(".sqlite-wal") || first.hasSuffix(".sqlite-shm") { return false }
        // 绝不删除任何 .app 应用本体（例如 computer-use/Codex Computer Use.app）
        if components.contains(where: { $0.hasSuffix(".app") }) { return false }
        if components.last == ".metadata_never_index" { return false }
        return true
    }

    static func formatBytes(_ bytes: Int64) -> String {
        let b = Double(max(0, bytes))
        if b >= 1_073_741_824 {
            return String(format: "%.2f GB", b / 1_073_741_824.0)
        }
        if b >= 1_048_576 {
            let mb = b / 1_048_576.0
            return mb >= 100 ? String(format: "%.0f MB", mb) : String(format: "%.1f MB", mb)
        }
        if b >= 1024 {
            return String(format: "%.0f KB", b / 1024.0)
        }
        return "\(bytes) B"
    }

    /// 扫描 `~/.codex/` 各分类占用及按 `retentionDays`（0 表示全部可清，但仍遵守类别最小保护期）可释放大小。
    static func scan(
        retentionDays: Int = 14,
        now: Date = Date(),
        codexHome: URL? = nil
    ) -> CodexDiskScanSummary {
        let home = codexHome ?? defaultCodexHome
        let categories = CodexCleanCategoryID.allCases.map { cat in
            scanCategory(cat, retentionDays: retentionDays, now: now, codexHome: home)
        }.sorted { a, b in
            if a.totalBytes != b.totalBytes { return a.totalBytes > b.totalBytes }
            return a.reclaimableBytes > b.reclaimableBytes
        }
        return CodexDiskScanSummary(
            codexHomePath: home.path,
            retentionDays: retentionDays,
            categories: categories,
            scannedAt: now
        )
    }

    /// 安全删除指定分类中的可清理项。
    static func clean(
        categories: [CodexCleanCategory],
        codexHome: URL? = nil
    ) -> CodexCleanResult {
        let home = codexHome ?? defaultCodexHome
        let fm = FileManager.default
        var freed: Int64 = 0
        var removed = 0
        var skipped = 0

        for cat in categories {
            for path in cat.reclaimablePaths {
                guard isSafeToClean(path: path, codexHome: home) else {
                    skipped += 1
                    continue
                }
                let size = itemDiskSize(atPath: path)
                do {
                    try fm.removeItem(atPath: path)
                    freed += size
                    removed += 1
                } catch {
                    skipped += 1
                }
            }
        }
        return CodexCleanResult(freedBytes: freed, removedItems: removed, skippedItems: skipped)
    }

    // MARK: - Per-Category Scanners

    private static func scanCategory(
        _ cat: CodexCleanCategoryID,
        retentionDays: Int,
        now: Date,
        codexHome: URL
    ) -> CodexCleanCategory {
        let effectiveAgeSec = max(cat.minGuardAgeSeconds, TimeInterval(max(0, retentionDays)) * 86400.0)
        let cutoff = now.addingTimeInterval(-effectiveAgeSec)
        let fm = FileManager.default

        switch cat {
        case .visualizations:
            return scanFilesRecursively(
                cat: cat,
                roots: [codexHome.appendingPathComponent("visualizations")],
                cutoff: cutoff,
                codexHome: codexHome
            )
        case .generatedImages:
            return scanFilesRecursively(
                cat: cat,
                roots: [codexHome.appendingPathComponent("generated_images")],
                cutoff: cutoff,
                codexHome: codexHome
            )
        case .computerUseRefresh:
            let base = codexHome.appendingPathComponent("computer-use")
            guard let entries = try? fm.contentsOfDirectory(at: base, includingPropertiesForKeys: [.contentModificationDateKey], options: []) else {
                return CodexCleanCategory(category: cat, totalBytes: 0, reclaimableBytes: 0, totalItems: 0, reclaimableItems: 0, reclaimablePaths: [])
            }
            var totalB: Int64 = 0, recB: Int64 = 0, totalC = 0, recC = 0
            var paths: [String] = []
            for entry in entries where entry.lastPathComponent.hasPrefix(".refresh-") {
                let sz = itemDiskSize(atPath: entry.path)
                let mtime = (try? entry.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                totalB += sz
                totalC += 1
                if mtime <= cutoff && isSafeToClean(path: entry.path, codexHome: codexHome) {
                    recB += sz
                    recC += 1
                    paths.append(entry.path)
                }
            }
            return CodexCleanCategory(category: cat, totalBytes: totalB, reclaimableBytes: recB, totalItems: totalC, reclaimableItems: recC, reclaimablePaths: paths)

        case .tempFiles:
            var totalB: Int64 = 0, recB: Int64 = 0, totalC = 0, recC = 0
            var paths: [String] = []
            // 1. 顶层 ..codex-global-state.json.tmp-* 残留
            if let rootEntries = try? fm.contentsOfDirectory(at: codexHome, includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey], options: []) {
                for entry in rootEntries where entry.lastPathComponent.hasPrefix("..codex-global-state.json.tmp-") {
                    let sz = itemDiskSize(atPath: entry.path)
                    let mtime = (try? entry.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                    totalB += sz; totalC += 1
                    if mtime <= cutoff && isSafeToClean(path: entry.path, codexHome: codexHome) {
                        recB += sz; recC += 1; paths.append(entry.path)
                    }
                }
            }
            // 2. ~/.codex/.tmp/git-* 与非锁临时项
            let dotTmp = codexHome.appendingPathComponent(".tmp")
            if let entries = try? fm.contentsOfDirectory(at: dotTmp, includingPropertiesForKeys: [.contentModificationDateKey], options: []) {
                for entry in entries {
                    let name = entry.lastPathComponent
                    if name.hasPrefix(".staging") || name.hasSuffix(".lock") { continue }
                    let sz = itemDiskSize(atPath: entry.path)
                    let mtime = (try? entry.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                    totalB += sz; totalC += 1
                    if mtime <= cutoff && isSafeToClean(path: entry.path, codexHome: codexHome) {
                        recB += sz; recC += 1; paths.append(entry.path)
                    }
                }
            }
            return CodexCleanCategory(category: cat, totalBytes: totalB, reclaimableBytes: recB, totalItems: totalC, reclaimableItems: recC, reclaimablePaths: paths)

        case .worktrees:
            let base = codexHome.appendingPathComponent("worktrees")
            guard let entries = try? fm.contentsOfDirectory(at: base, includingPropertiesForKeys: [.contentModificationDateKey], options: []) else {
                return CodexCleanCategory(category: cat, totalBytes: 0, reclaimableBytes: 0, totalItems: 0, reclaimableItems: 0, reclaimablePaths: [])
            }
            var totalB: Int64 = 0, recB: Int64 = 0, totalC = 0, recC = 0
            var paths: [String] = []
            for entry in entries where entry.lastPathComponent != ".metadata_never_index" {
                let sz = itemDiskSize(atPath: entry.path)
                let mtime = (try? entry.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                totalB += sz; totalC += 1
                if mtime <= cutoff && isSafeToClean(path: entry.path, codexHome: codexHome) {
                    recB += sz; recC += 1; paths.append(entry.path)
                }
            }
            return CodexCleanCategory(category: cat, totalBytes: totalB, reclaimableBytes: recB, totalItems: totalC, reclaimableItems: recC, reclaimablePaths: paths)

        case .cacheLogs:
            let roots = ["cache", "shell_snapshots", "turn-diff-snapshots", "log", "logs"].map {
                codexHome.appendingPathComponent($0)
            }
            return scanFilesRecursively(cat: cat, roots: roots, cutoff: cutoff, codexHome: codexHome)

        case .archivedSessions:
            return scanFilesRecursively(
                cat: cat,
                roots: [codexHome.appendingPathComponent("archived_sessions")],
                cutoff: cutoff,
                codexHome: codexHome
            )

        case .oldSessions:
            return scanFilesRecursively(
                cat: cat,
                roots: [codexHome.appendingPathComponent("sessions")],
                cutoff: cutoff,
                codexHome: codexHome,
                onlyExtension: "jsonl"
            )
        }
    }

    private static func scanFilesRecursively(
        cat: CodexCleanCategoryID,
        roots: [URL],
        cutoff: Date,
        codexHome: URL,
        onlyExtension: String? = nil
    ) -> CodexCleanCategory {
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]
        var totalB: Int64 = 0, recB: Int64 = 0, totalC = 0, recC = 0
        var paths: [String] = []

        for root in roots where fm.fileExists(atPath: root.path) {
            guard let en = fm.enumerator(at: root, includingPropertiesForKeys: keys, options: [.skipsPackageDescendants]) else { continue }
            for case let url as URL in en {
                if let ext = onlyExtension, url.pathExtension != ext { continue }
                guard let rv = try? url.resourceValues(forKeys: Set(keys)),
                      rv.isRegularFile == true else { continue }
                let sz = Int64(rv.fileSize ?? 0)
                let mtime = rv.contentModificationDate ?? .distantPast
                totalB += sz
                totalC += 1
                if mtime <= cutoff && isSafeToClean(path: url.path, codexHome: codexHome) {
                    recB += sz
                    recC += 1
                    paths.append(url.path)
                }
            }
        }
        return CodexCleanCategory(
            category: cat,
            totalBytes: totalB,
            reclaimableBytes: recB,
            totalItems: totalC,
            reclaimableItems: recC,
            reclaimablePaths: paths
        )
    }

    static func itemDiskSize(atPath path: String) -> Int64 {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: path, isDirectory: &isDir) else { return 0 }
        if !isDir.boolValue {
            let attrs = try? fm.attributesOfItem(atPath: path)
            return (attrs?[.size] as? NSNumber)?.int64Value ?? 0
        }
        var total: Int64 = 0
        let url = URL(fileURLWithPath: path)
        if let en = fm.enumerator(at: url, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey], options: []) {
            for case let f as URL in en {
                if let rv = try? f.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                   rv.isRegularFile == true {
                    total += Int64(rv.fileSize ?? 0)
                }
            }
        }
        return total
    }
}
