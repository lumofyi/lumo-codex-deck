import Foundation
import Darwin

enum HealthSeverity: String, Equatable {
    case ok
    case warning
    case issue
}

enum HealthFixKind: Equatable {
    case none
    case syncDesktopAuth
    case killOrphanProcesses([Int32])
    case cleanStaleLocks([String])
    case cleanStaleWorktrees([String])
    case jumpToCleaner
    case jumpToAccounts
}

struct HealthCheckItem: Identifiable, Equatable {
    let id: String
    let title: String
    let detail: String
    let severity: HealthSeverity
    let fixLabel: String?
    let fixKind: HealthFixKind
}

struct CodexHealthReport: Equatable {
    let score: Int
    let checkedAt: Date
    let items: [HealthCheckItem]

    var issueCount: Int { items.filter { $0.severity == .issue }.count }
    var warningCount: Int { items.filter { $0.severity == .warning }.count }
    var overallStatusText: String {
        if issueCount > 0 { return "发现 \(issueCount) 项异常待处理" }
        if warningCount > 0 { return "发现 \(warningCount) 项可优化提醒" }
        return "全部检查项状态良好"
    }
}

/// 1 秒本地系统与会话体检引擎：
/// - 检测孤儿 `codex app-server`、PPID=1 的僵尸 `node_repl` / MCP 子进程、超时残留 `.lock` 与临时文件、
///   桌面端账号与 `auth.json` 错位、久置 Git worktree、磁盘膨胀与需重登账号；
/// - 仅清理经过确认的孤儿与陈旧锁，绝不误杀用户正在运行的 Codex 主进程或活跃子进程。
enum CodexHealthService {
    struct ProcessEntry: Equatable {
        let pid: Int32
        let ppid: Int32
        let command: String
    }

    static var defaultCodexHome: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex", isDirectory: true)
    }

    static func runDiagnostics(
        isDesktopAuthDesynced: Bool,
        liveAccountName: String?,
        authAccountName: String?,
        managedSeamlessPid: Int32?,
        reloginAccountCount: Int,
        cliInstalled: Bool,
        codexHome: URL? = nil,
        processesOverride: [ProcessEntry]? = nil,
        now: Date = Date()
    ) -> CodexHealthReport {
        let home = codexHome ?? defaultCodexHome
        let procs = processesOverride ?? listProcesses()
        var items: [HealthCheckItem] = []

        // 1. 桌面端与 auth.json 账号一致性
        if isDesktopAuthDesynced {
            items.append(HealthCheckItem(
                id: "auth_desync",
                title: "桌面端与本地凭据账号错位",
                detail: "桌面端正在运行「\(liveAccountName ?? "未知")」，但磁盘 auth.json 停留在「\(authAccountName ?? "未知")」。",
                severity: .issue,
                fixLabel: "一键同步凭据",
                fixKind: .syncDesktopAuth
            ))
        } else {
            items.append(HealthCheckItem(
                id: "auth_desync",
                title: "桌面端与本地凭据一致",
                detail: "未检测到运行账号与磁盘 auth.json 错位。",
                severity: .ok,
                fixLabel: nil,
                fixKind: .none
            ))
        }

        // 2. 孤儿 codex app-server / 僵尸 node_repl（仅认定 ppid == 1 且非当前无感托管的进程！）
        let orphanPids = findOrphanCodexProcesses(in: procs, managedSeamlessPid: managedSeamlessPid)
        if !orphanPids.isEmpty {
            items.append(HealthCheckItem(
                id: "orphan_procs",
                title: "发现 \(orphanPids.count) 个孤儿后台进程",
                detail: "检测到父进程已退出（PPID=1）的残留 codex app-server / node_repl，可能占用内存或锁住会话（PID: \(orphanPids.map(String.init).joined(separator: ", "))）。",
                severity: .issue,
                fixLabel: "安全清理进程",
                fixKind: .killOrphanProcesses(orphanPids)
            ))
        } else {
            items.append(HealthCheckItem(
                id: "orphan_procs",
                title: "后台进程树健康",
                detail: "未发现孤儿 codex app-server 或僵尸 node_repl 子进程。",
                severity: .ok,
                fixLabel: nil,
                fixKind: .none
            ))
        }

        // 3. 陈旧 .lock 与全局状态中断临时文件（超过 2 小时未更新）
        let staleLocks = findStaleLockAndTmpFiles(codexHome: home, now: now)
        if !staleLocks.isEmpty {
            items.append(HealthCheckItem(
                id: "stale_locks",
                title: "发现 \(staleLocks.count) 个陈旧锁与临时残留",
                detail: "超过 2 小时未活动的 .lock 或 ..codex-global-state.json.tmp-* 文件，偶发引发会话卡锁或磁盘碎片。",
                severity: .warning,
                fixLabel: "清理陈旧锁",
                fixKind: .cleanStaleLocks(staleLocks)
            ))
        } else {
            items.append(HealthCheckItem(
                id: "stale_locks",
                title: "锁文件与状态目录正常",
                detail: "未检测到陈旧卡死锁或全局状态中断临时残留。",
                severity: .ok,
                fixLabel: nil,
                fixKind: .none
            ))
        }

        // 4. 久置 Git Worktree（超过 7 天）
        let staleWorktrees = findStaleWorktrees(codexHome: home, olderThanDays: 7, now: now)
        if !staleWorktrees.isEmpty {
            let wtBytes = staleWorktrees.reduce(Int64(0)) { $0 + CodexCleanerService.itemDiskSize(atPath: $1) }
            items.append(HealthCheckItem(
                id: "stale_worktrees",
                title: "发现 \(staleWorktrees.count) 个久置 Worktree（\(CodexCleanerService.formatBytes(wtBytes))）",
                detail: "~/.codex/worktrees 中存在超过 7 天未活动的副本目录，清理不影响正式仓库。",
                severity: .warning,
                fixLabel: "清理久置副本",
                fixKind: .cleanStaleWorktrees(staleWorktrees)
            ))
        } else {
            items.append(HealthCheckItem(
                id: "stale_worktrees",
                title: "Worktree 空间干净",
                detail: "未发现超过 7 天未活动的冗余 Git worktree。",
                severity: .ok,
                fixLabel: nil,
                fixKind: .none
            ))
        }

        // 5. 缓存与可视化媒体膨胀快速评估
        let mediaBytes = quickCacheOverheadBytes(codexHome: home)
        if mediaBytes >= 3 * 1_073_741_824 {
            items.append(HealthCheckItem(
                id: "disk_bloat",
                title: "Codex 可清理媒体与缓存偏大（\(CodexCleanerService.formatBytes(mediaBytes))）",
                detail: "visualizations / generated_images / 临时残留占用超过 3 GB，建议前往「空间清理」按需瘦身。",
                severity: .warning,
                fixLabel: "前往空间清理",
                fixKind: .jumpToCleaner
            ))
        } else {
            items.append(HealthCheckItem(
                id: "disk_bloat",
                title: "媒体缓存体量适中（\(CodexCleanerService.formatBytes(mediaBytes))）",
                detail: "visualizations、生图缓存与临时目录占用可控。",
                severity: .ok,
                fixLabel: nil,
                fixKind: .none
            ))
        }

        // 6. 账号授权与 CLI 环境
        if reloginAccountCount > 0 {
            items.append(HealthCheckItem(
                id: "relogin_accounts",
                title: "\(reloginAccountCount) 个已绑定账号登录已失效",
                detail: "建议前往号池管理重新登录失效账号，确保自动接力池充足。",
                severity: .warning,
                fixLabel: "前往号池管理",
                fixKind: .jumpToAccounts
            ))
        } else {
            items.append(HealthCheckItem(
                id: "cli_and_auth",
                title: cliInstalled ? "账号授权与 CLI 环境正常" : "账号授权正常（未检测到 CLI）",
                detail: cliInstalled ? "已绑定账号状态健康，本机已就绪 Codex CLI。" : "桌面端完全可用；若需终端模式可安装 codex/codext。",
                severity: .ok,
                fixLabel: nil,
                fixKind: .none
            ))
        }

        var score = 100
        for item in items {
            switch item.severity {
            case .issue: score -= 20
            case .warning: score -= 10
            case .ok: break
            }
        }
        return CodexHealthReport(score: max(10, score), checkedAt: now, items: items)
    }

    static func findOrphanCodexProcesses(in procs: [ProcessEntry], managedSeamlessPid: Int32?) -> [Int32] {
        let myPid = ProcessInfo.processInfo.processIdentifier
        var orphans: [Int32] = []
        for p in procs {
            guard p.pid > 1, p.pid != myPid else { continue }
            if let managed = managedSeamlessPid, p.pid == managed { continue }
            // 仅把父进程已消亡（被 launchd 领养，ppid == 1）的残留后端或 node_repl 判为孤儿，绝对不碰运行中桌面端的活跃子进程
            guard p.ppid == 1 else { continue }
            let cmd = p.command.lowercased()
            let isOrphanAppServer = cmd.contains("codex") && cmd.contains("app-server")
            let isOrphanNodeRepl = cmd.contains("cua_node/bin/node_repl") || (cmd.contains("node_repl") && cmd.contains("codex"))
            if isOrphanAppServer || isOrphanNodeRepl {
                orphans.append(p.pid)
            }
        }
        return orphans
    }

    static func findStaleLockAndTmpFiles(codexHome: URL, now: Date = Date()) -> [String] {
        let fm = FileManager.default
        let cutoff = now.addingTimeInterval(-2 * 3600)
        var result: [String] = []

        // 1. 顶层 ..codex-global-state.json.tmp-*
        if let rootEntries = try? fm.contentsOfDirectory(at: codexHome, includingPropertiesForKeys: [.contentModificationDateKey], options: []) {
            for e in rootEntries where e.lastPathComponent.hasPrefix("..codex-global-state.json.tmp-") {
                let mtime = (try? e.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                if mtime <= cutoff { result.append(e.path) }
            }
        }

        // 2. 子锁目录里的陈旧 .lock（仅清理明确可重建锁目录，不删顶层 auth.lock）
        for sub in ["thread-writer-locks", "mcp-oauth-locks", "project-metadata-locks"] {
            let dir = codexHome.appendingPathComponent(sub)
            guard let entries = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey], options: []) else { continue }
            for e in entries where e.pathExtension == "lock" {
                let rv = try? e.resourceValues(forKeys: [.contentModificationDateKey, .isRegularFileKey])
                if rv?.isRegularFile == true, (rv?.contentModificationDate ?? now) <= cutoff {
                    result.append(e.path)
                }
            }
        }
        return result
    }

    static func findStaleWorktrees(codexHome: URL, olderThanDays: Int, now: Date = Date()) -> [String] {
        let fm = FileManager.default
        let cutoff = now.addingTimeInterval(-TimeInterval(olderThanDays) * 86400)
        let dir = codexHome.appendingPathComponent("worktrees")
        guard let entries = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey], options: []) else {
            return []
        }
        var stale: [String] = []
        for e in entries where e.lastPathComponent != ".metadata_never_index" {
            let mtime = (try? e.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? now
            if mtime <= cutoff {
                stale.append(e.path)
            }
        }
        return stale
    }

    /// 安全终止指定孤儿 PID（先 SIGTERM）。
    static func terminateOrphanProcesses(_ pids: [Int32]) -> Int {
        var killed = 0
        for pid in pids where pid > 1 {
            if kill(pid, SIGTERM) == 0 {
                killed += 1
            }
        }
        return killed
    }

    /// 安全删除陈旧锁或久置 worktree（经过白名单二次校验）。
    static func removeSafePaths(_ paths: [String], codexHome: URL? = nil) -> Int {
        let home = codexHome ?? defaultCodexHome
        let fm = FileManager.default
        var removed = 0
        for p in paths {
            guard CodexCleanerService.isSafeToClean(path: p, codexHome: home) else { continue }
            if (try? fm.removeItem(atPath: p)) != nil {
                removed += 1
            }
        }
        return removed
    }

    private static func quickCacheOverheadBytes(codexHome: URL) -> Int64 {
        var total: Int64 = 0
        for sub in ["visualizations", "generated_images", ".tmp", "cache"] {
            total += CodexCleanerService.itemDiskSize(atPath: codexHome.appendingPathComponent(sub).path)
        }
        let cu = codexHome.appendingPathComponent("computer-use")
        if let entries = try? FileManager.default.contentsOfDirectory(at: cu, includingPropertiesForKeys: nil, options: []) {
            for e in entries where e.lastPathComponent.hasPrefix(".refresh-") {
                total += CodexCleanerService.itemDiskSize(atPath: e.path)
            }
        }
        return total
    }

    private static func listProcesses() -> [ProcessEntry] {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/ps")
        proc.arguments = ["-eo", "pid=,ppid=,command="]
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = FileHandle.nullDevice
        do {
            try proc.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            proc.waitUntilExit()
            guard let text = String(data: data, encoding: .utf8) else { return [] }
            var out: [ProcessEntry] = []
            for line in text.split(separator: "\n") {
                let s = line.trimmingCharacters(in: .whitespaces)
                let parts = s.split(maxSplits: 2, omittingEmptySubsequences: true, whereSeparator: { $0.isWhitespace })
                guard parts.count == 3,
                      let pid = Int32(parts[0]),
                      let ppid = Int32(parts[1]) else { continue }
                out.append(ProcessEntry(pid: pid, ppid: ppid, command: String(parts[2])))
            }
            return out
        } catch {
            return []
        }
    }
}
