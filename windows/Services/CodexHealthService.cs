using System.Diagnostics;

namespace CodexDeck.Services;

public enum HealthSeverity { Ok, Warning, Issue }

public enum HealthFixKind
{
    None,
    SyncDesktopAuth,
    KillOrphanProcesses,
    CleanStaleLocks,
    CleanStaleWorktrees,
    JumpToCleaner,
    JumpToAccounts
}

public sealed record HealthCheckItem(
    string Id,
    string Title,
    string Detail,
    HealthSeverity Severity,
    string? FixLabel,
    HealthFixKind FixKind,
    List<int>? FixPids = null,
    List<string>? FixPaths = null
);

public sealed record CodexHealthReport(int Score, DateTimeOffset CheckedAt, List<HealthCheckItem> Items)
{
    public int IssueCount => Items.Count(i => i.Severity == HealthSeverity.Issue);
    public int WarningCount => Items.Count(i => i.Severity == HealthSeverity.Warning);
    public string OverallStatusText =>
        IssueCount > 0 ? $"发现 {IssueCount} 项异常待处理"
        : (WarningCount > 0 ? $"发现 {WarningCount} 项可优化提醒" : "全部检查项状态良好");
}

public static class CodexHealthService
{
    public static CodexHealthReport RunDiagnostics(
        bool isDesktopAuthDesynced,
        string? liveAccountName,
        string? authAccountName,
        int? managedSeamlessPid,
        int reloginAccountCount,
        bool cliInstalled,
        string? codexHome = null,
        DateTimeOffset? now = null)
    {
        var refNow = now ?? DateTimeOffset.Now;
        var home = codexHome ?? CodexCleanerService.DefaultCodexHome;
        var items = new List<HealthCheckItem>();

        // 1. 桌面端与 auth.json 账号一致性
        if (isDesktopAuthDesynced)
        {
            items.Add(new HealthCheckItem("auth_desync", "桌面端与本地凭据账号错位",
                $"桌面端正在运行「{liveAccountName ?? "未知"}」，但磁盘 auth.json 停留在「{authAccountName ?? "未知"}」。",
                HealthSeverity.Issue, "一键同步凭据", HealthFixKind.SyncDesktopAuth));
        }
        else
        {
            items.Add(new HealthCheckItem("auth_desync", "桌面端与本地凭据一致",
                "未检测到运行账号与磁盘 auth.json 错位。", HealthSeverity.Ok, null, HealthFixKind.None));
        }

        // 2. 孤儿后台进程（当桌面端未运行时遗留的 node_repl / 非托管 codex）
        var orphanPids = FindOrphanProcesses(managedSeamlessPid);
        if (orphanPids.Count > 0)
        {
            items.Add(new HealthCheckItem("orphan_procs", $"发现 {orphanPids.Count} 个孤儿后台进程",
                $"检测到桌面端未运行时残留的后台进程（PID: {string.Join(", ", orphanPids)}）。",
                HealthSeverity.Issue, "安全清理进程", HealthFixKind.KillOrphanProcesses, FixPids: orphanPids));
        }
        else
        {
            items.Add(new HealthCheckItem("orphan_procs", "后台进程树健康",
                "未发现孤儿 codex app-server 或僵尸 node_repl 子进程。", HealthSeverity.Ok, null, HealthFixKind.None));
        }

        // 3. 陈旧 .lock 与临时残留
        var staleLocks = FindStaleLocks(home, refNow);
        if (staleLocks.Count > 0)
        {
            items.Add(new HealthCheckItem("stale_locks", $"发现 {staleLocks.Count} 个陈旧锁与临时残留",
                "超过 2 小时未活动的 .lock 或 ..codex-global-state.json.tmp-* 文件。",
                HealthSeverity.Warning, "清理陈旧锁", HealthFixKind.CleanStaleLocks, FixPaths: staleLocks));
        }
        else
        {
            items.Add(new HealthCheckItem("stale_locks", "锁文件与状态目录正常",
                "未检测到陈旧卡死锁或全局状态中断临时残留。", HealthSeverity.Ok, null, HealthFixKind.None));
        }

        // 4. 久置 Git Worktree
        var staleWorktrees = FindStaleWorktrees(home, 7, refNow);
        if (staleWorktrees.Count > 0)
        {
            var bytes = staleWorktrees.Sum(CodexCleanerService.ItemDiskSize);
            items.Add(new HealthCheckItem("stale_worktrees", $"发现 {staleWorktrees.Count} 个久置 Worktree（{CodexCleanerService.FormatBytes(bytes)}）",
                "~/.codex/worktrees 中存在超过 7 天未活动的副本目录。",
                HealthSeverity.Warning, "清理久置副本", HealthFixKind.CleanStaleWorktrees, FixPaths: staleWorktrees));
        }
        else
        {
            items.Add(new HealthCheckItem("stale_worktrees", "Worktree 空间干净",
                "未发现超过 7 天未活动的冗余 Git worktree。", HealthSeverity.Ok, null, HealthFixKind.None));
        }

        // 5. 缓存体量
        var cacheBytes = QuickCacheOverheadBytes(home);
        if (cacheBytes >= 3L * 1_073_741_824)
        {
            items.Add(new HealthCheckItem("disk_bloat", $"Codex 可清理媒体与缓存偏大（{CodexCleanerService.FormatBytes(cacheBytes)}）",
                "visualizations / generated_images / 临时残留占用超过 3 GB。",
                HealthSeverity.Warning, "前往空间清理", HealthFixKind.JumpToCleaner));
        }
        else
        {
            items.Add(new HealthCheckItem("disk_bloat", $"媒体缓存体量适中（{CodexCleanerService.FormatBytes(cacheBytes)}）",
                "visualizations、生图缓存与临时目录占用可控。", HealthSeverity.Ok, null, HealthFixKind.None));
        }

        // 6. 账号授权与 CLI
        if (reloginAccountCount > 0)
        {
            items.Add(new HealthCheckItem("relogin_accounts", $"{reloginAccountCount} 个已绑定账号登录已失效",
                "建议前往号池管理重新登录失效账号。", HealthSeverity.Warning, "前往号池管理", HealthFixKind.JumpToAccounts));
        }
        else
        {
            items.Add(new HealthCheckItem("cli_and_auth", cliInstalled ? "账号授权与 CLI 环境正常" : "账号授权正常（未检测到 CLI）",
                cliInstalled ? "已绑定账号状态健康，本机已就绪 Codex CLI。" : "桌面端完全可用；若需终端模式可安装 codex/codext。",
                HealthSeverity.Ok, null, HealthFixKind.None));
        }

        int score = 100 - items.Count(i => i.Severity == HealthSeverity.Issue) * 20
                        - items.Count(i => i.Severity == HealthSeverity.Warning) * 10;
        return new CodexHealthReport(Math.Max(10, score), refNow, items);
    }

    public static List<string> FindStaleLocks(string codexHome, DateTimeOffset now)
    {
        var cutoff = now.AddHours(-2).UtcDateTime;
        var list = new List<string>();
        if (Directory.Exists(codexHome))
        {
            foreach (var f in Directory.EnumerateFiles(codexHome, "..codex-global-state.json.tmp-*"))
            {
                if (File.GetLastWriteTimeUtc(f) <= cutoff) list.Add(f);
            }
        }
        foreach (var sub in new[] { "thread-writer-locks", "mcp-oauth-locks", "project-metadata-locks" })
        {
            var dir = Path.Combine(codexHome, sub);
            if (!Directory.Exists(dir)) continue;
            foreach (var f in Directory.EnumerateFiles(dir, "*.lock"))
            {
                if (File.GetLastWriteTimeUtc(f) <= cutoff) list.Add(f);
            }
        }
        return list;
    }

    public static List<string> FindStaleWorktrees(string codexHome, int olderThanDays, DateTimeOffset now)
    {
        var cutoff = now.AddDays(-olderThanDays).UtcDateTime;
        var dir = Path.Combine(codexHome, "worktrees");
        var list = new List<string>();
        if (!Directory.Exists(dir)) return list;
        foreach (var e in Directory.EnumerateFileSystemEntries(dir))
        {
            if (string.Equals(Path.GetFileName(e), ".metadata_never_index", StringComparison.OrdinalIgnoreCase)) continue;
            var mtime = Directory.Exists(e) ? Directory.GetLastWriteTimeUtc(e) : File.GetLastWriteTimeUtc(e);
            if (mtime <= cutoff) list.Add(e);
        }
        return list;
    }

    public static int TerminateOrphanProcesses(IEnumerable<int> pids)
    {
        int killed = 0;
        foreach (var pid in pids)
        {
            try
            {
                using var p = Process.GetProcessById(pid);
                p.Kill(entireProcessTree: true);
                killed++;
            }
            catch { }
        }
        return killed;
    }

    public static int RemoveSafePaths(IEnumerable<string> paths, string? codexHome = null)
    {
        var home = codexHome ?? CodexCleanerService.DefaultCodexHome;
        int removed = 0;
        foreach (var p in paths)
        {
            if (!CodexCleanerService.IsSafeToClean(p, home)) continue;
            try
            {
                if (Directory.Exists(p)) Directory.Delete(p, recursive: true);
                else if (File.Exists(p)) File.Delete(p);
                else continue;
                removed++;
            }
            catch { }
        }
        return removed;
    }

    private static List<int> FindOrphanProcesses(int? managedPid)
    {
        var result = new List<int>();
        if (SeamlessSwitchEngine.IsDesktopAppRunning()) return result;
        int myPid = Environment.ProcessId;
        foreach (var name in new[] { "node_repl" })
        {
            try
            {
                foreach (var p in Process.GetProcessesByName(name))
                {
                    if (p.Id != myPid && p.Id != managedPid) result.Add(p.Id);
                    p.Dispose();
                }
            }
            catch { }
        }
        return result;
    }

    private static long QuickCacheOverheadBytes(string codexHome)
    {
        long total = 0;
        foreach (var sub in new[] { "visualizations", "generated_images", ".tmp", "cache" })
            total += CodexCleanerService.ItemDiskSize(Path.Combine(codexHome, sub));
        var cu = Path.Combine(codexHome, "computer-use");
        if (Directory.Exists(cu))
        {
            foreach (var d in Directory.EnumerateDirectories(cu, ".refresh-*"))
                total += CodexCleanerService.ItemDiskSize(d);
        }
        return total;
    }
}
