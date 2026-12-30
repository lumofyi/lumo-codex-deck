namespace CodexDeck.Services;

public enum CodexCleanCategoryId
{
    Visualizations,
    GeneratedImages,
    ComputerUseRefresh,
    TempFiles,
    Worktrees,
    CacheLogs,
    ArchivedSessions,
    OldSessions
}

public sealed record CodexCleanCategory(
    CodexCleanCategoryId Category,
    string Title,
    string Subtitle,
    bool DefaultSelected,
    long TotalBytes,
    long ReclaimableBytes,
    int TotalItems,
    int ReclaimableItems,
    List<string> ReclaimablePaths
);

public sealed record CodexDiskScanSummary(
    string CodexHomePath,
    int RetentionDays,
    List<CodexCleanCategory> Categories,
    DateTimeOffset ScannedAt)
{
    public long TotalBytes => Categories.Sum(c => c.TotalBytes);
    public long TotalReclaimableBytes => Categories.Sum(c => c.ReclaimableBytes);
    public int TotalReclaimableItems => Categories.Sum(c => c.ReclaimableItems);
}

public sealed record CodexCleanResult(long FreedBytes, int RemovedItems, int SkippedItems);

public static class CodexCleanerService
{
    private static readonly HashSet<string> ProtectedTopNames = new(StringComparer.OrdinalIgnoreCase)
    {
        "auth.json", "accounts", "config.toml", "AGENTS.md", "hooks.json",
        "rules", "skills", "plugins", "memories", "memories_v2", "agents",
        "automations", "scripts", "session_index.jsonl", "history.jsonl",
        "installation_id", "models_cache.json"
    };

    public static string DefaultCodexHome =>
        Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), ".codex");

    public static bool IsSafeToClean(string path, string codexHome)
    {
        try
        {
            var stdHome = Path.GetFullPath(codexHome).TrimEnd(Path.DirectorySeparatorChar, Path.AltDirectorySeparatorChar);
            var stdTarget = Path.GetFullPath(path);
            if (!stdTarget.StartsWith(stdHome + Path.DirectorySeparatorChar, StringComparison.OrdinalIgnoreCase))
                return false;
            var rel = stdTarget[(stdHome.Length + 1)..];
            if (string.IsNullOrWhiteSpace(rel)) return false;

            var parts = rel.Split(new[] { Path.DirectorySeparatorChar, Path.AltDirectorySeparatorChar }, StringSplitOptions.RemoveEmptyEntries);
            if (parts.Length == 0) return false;
            var first = parts[0];
            if (ProtectedTopNames.Contains(first)) return false;
            if (first.StartsWith("auth.json", StringComparison.OrdinalIgnoreCase) || first.StartsWith("config.toml", StringComparison.OrdinalIgnoreCase))
                return false;
            if (first.EndsWith(".sqlite", StringComparison.OrdinalIgnoreCase)
                || first.EndsWith(".sqlite-wal", StringComparison.OrdinalIgnoreCase)
                || first.EndsWith(".sqlite-shm", StringComparison.OrdinalIgnoreCase))
                return false;
            if (parts.Any(p => p.EndsWith(".app", StringComparison.OrdinalIgnoreCase) || p.EndsWith(".exe", StringComparison.OrdinalIgnoreCase)))
                return false;
            if (string.Equals(parts[^1], ".metadata_never_index", StringComparison.OrdinalIgnoreCase))
                return false;
            return true;
        }
        catch
        {
            return false;
        }
    }

    public static string FormatBytes(long bytes)
    {
        double b = Math.Max(0, bytes);
        if (b >= 1_073_741_824) return $"{b / 1_073_741_824.0:0.00} GB";
        if (b >= 1_048_576)
        {
            double mb = b / 1_048_576.0;
            return mb >= 100 ? $"{mb:0} MB" : $"{mb:0.0} MB";
        }
        if (b >= 1024) return $"{b / 1024.0:0} KB";
        return $"{bytes} B";
    }

    public static CodexDiskScanSummary Scan(int retentionDays = 14, DateTimeOffset? now = null, string? codexHome = null)
    {
        var refNow = now ?? DateTimeOffset.Now;
        var home = codexHome ?? DefaultCodexHome;
        var list = Enum.GetValues<CodexCleanCategoryId>()
            .Select(c => ScanCategory(c, retentionDays, refNow, home))
            .OrderByDescending(c => c.TotalBytes)
            .ThenByDescending(c => c.ReclaimableBytes)
            .ToList();
        return new CodexDiskScanSummary(home, retentionDays, list, refNow);
    }

    public static CodexCleanResult Clean(IEnumerable<CodexCleanCategory> categories, string? codexHome = null)
    {
        var home = codexHome ?? DefaultCodexHome;
        long freed = 0;
        int removed = 0, skipped = 0;

        foreach (var cat in categories)
        {
            foreach (var p in cat.ReclaimablePaths)
            {
                if (!IsSafeToClean(p, home)) { skipped++; continue; }
                var sz = ItemDiskSize(p);
                try
                {
                    if (Directory.Exists(p))
                        Directory.Delete(p, recursive: true);
                    else if (File.Exists(p))
                        File.Delete(p);
                    else
                        continue;
                    freed += sz;
                    removed++;
                }
                catch
                {
                    skipped++;
                }
            }
        }
        return new CodexCleanResult(freed, removed, skipped);
    }

    private static (string Title, string Subtitle, bool DefaultSel, double MinGuardSec) MetaFor(CodexCleanCategoryId cat) => cat switch
    {
        CodexCleanCategoryId.Visualizations => ("可视化预览与录像", "visualizations/ · 可视化回放与渲染产物", true, 600),
        CodexCleanCategoryId.GeneratedImages => ("AI 生成图片缓存", "generated_images/ · 历史生图本地缓存", true, 600),
        CodexCleanCategoryId.ComputerUseRefresh => ("Computer Use 更新残留", "computer-use/.refresh-* · 仅清升级残留", true, 600),
        CodexCleanCategoryId.TempFiles => ("临时目录与中断残留", ".tmp/git-* 与全局状态临时残留文件", true, 600),
        CodexCleanCategoryId.Worktrees => ("残留 Git Worktree", "worktrees/ · 历史并行开发副本目录", true, 600),
        CodexCleanCategoryId.CacheLogs => ("缓存与快照日志", "cache / shell_snapshots / turn-diff / logs", true, 600),
        CodexCleanCategoryId.ArchivedSessions => ("已归档历史会话", "archived_sessions/ · 已归档旧对话", true, 86400),
        _ => ("久远会话日志（谨慎）", "sessions/ · 仅清超过保留天数的旧 JSONL（默认不勾选）", false, 7 * 86400)
    };

    private static CodexCleanCategory ScanCategory(CodexCleanCategoryId cat, int retentionDays, DateTimeOffset now, string home)
    {
        var (title, subtitle, defaultSel, minGuard) = MetaFor(cat);
        var effSec = Math.Max(minGuard, Math.Max(0, retentionDays) * 86400.0);
        var cutoff = now.AddSeconds(-effSec).UtcDateTime;

        return cat switch
        {
            CodexCleanCategoryId.Visualizations => ScanFilesRecursive(cat, title, subtitle, defaultSel, new[] { Path.Combine(home, "visualizations") }, cutoff, home),
            CodexCleanCategoryId.GeneratedImages => ScanFilesRecursive(cat, title, subtitle, defaultSel, new[] { Path.Combine(home, "generated_images") }, cutoff, home),
            CodexCleanCategoryId.ComputerUseRefresh => ScanPrefixedDirs(cat, title, subtitle, defaultSel, Path.Combine(home, "computer-use"), ".refresh-", cutoff, home),
            CodexCleanCategoryId.TempFiles => ScanTempItems(cat, title, subtitle, defaultSel, cutoff, home),
            CodexCleanCategoryId.Worktrees => ScanWorktreeItems(cat, title, subtitle, defaultSel, cutoff, home),
            CodexCleanCategoryId.CacheLogs => ScanFilesRecursive(cat, title, subtitle, defaultSel, new[] { "cache", "shell_snapshots", "turn-diff-snapshots", "log", "logs" }.Select(s => Path.Combine(home, s)).ToArray(), cutoff, home),
            CodexCleanCategoryId.ArchivedSessions => ScanFilesRecursive(cat, title, subtitle, defaultSel, new[] { Path.Combine(home, "archived_sessions") }, cutoff, home),
            _ => ScanFilesRecursive(cat, title, subtitle, defaultSel, new[] { Path.Combine(home, "sessions") }, cutoff, home, ".jsonl")
        };
    }

    private static CodexCleanCategory ScanFilesRecursive(CodexCleanCategoryId cat, string title, string sub, bool defSel, string[] roots, DateTime cutoffUtc, string home, string? extFilter = null)
    {
        long totalB = 0, recB = 0;
        int totalC = 0, recC = 0;
        var paths = new List<string>();
        foreach (var root in roots)
        {
            if (!Directory.Exists(root)) continue;
            try
            {
                foreach (var file in Directory.EnumerateFiles(root, "*", SearchOption.AllDirectories))
                {
                    if (extFilter is not null && !file.EndsWith(extFilter, StringComparison.OrdinalIgnoreCase)) continue;
                    try
                    {
                        var fi = new FileInfo(file);
                        totalB += fi.Length;
                        totalC++;
                        if (fi.LastWriteTimeUtc <= cutoffUtc && IsSafeToClean(file, home))
                        {
                            recB += fi.Length;
                            recC++;
                            paths.Add(file);
                        }
                    }
                    catch { }
                }
            }
            catch { }
        }
        return new CodexCleanCategory(cat, title, sub, defSel, totalB, recB, totalC, recC, paths);
    }

    private static CodexCleanCategory ScanPrefixedDirs(CodexCleanCategoryId cat, string title, string sub, bool defSel, string parent, string prefix, DateTime cutoffUtc, string home)
    {
        long totalB = 0, recB = 0;
        int totalC = 0, recC = 0;
        var paths = new List<string>();
        if (Directory.Exists(parent))
        {
            foreach (var dir in Directory.EnumerateDirectories(parent))
            {
                var name = Path.GetFileName(dir);
                if (!name.StartsWith(prefix, StringComparison.OrdinalIgnoreCase)) continue;
                var sz = ItemDiskSize(dir);
                var mtime = Directory.GetLastWriteTimeUtc(dir);
                totalB += sz; totalC++;
                if (mtime <= cutoffUtc && IsSafeToClean(dir, home))
                {
                    recB += sz; recC++; paths.Add(dir);
                }
            }
        }
        return new CodexCleanCategory(cat, title, sub, defSel, totalB, recB, totalC, recC, paths);
    }

    private static CodexCleanCategory ScanTempItems(CodexCleanCategoryId cat, string title, string sub, bool defSel, DateTime cutoffUtc, string home)
    {
        long totalB = 0, recB = 0;
        int totalC = 0, recC = 0;
        var paths = new List<string>();
        if (Directory.Exists(home))
        {
            foreach (var f in Directory.EnumerateFiles(home, "..codex-global-state.json.tmp-*"))
            {
                var sz = ItemDiskSize(f);
                totalB += sz; totalC++;
                if (File.GetLastWriteTimeUtc(f) <= cutoffUtc && IsSafeToClean(f, home))
                {
                    recB += sz; recC++; paths.Add(f);
                }
            }
        }
        var dotTmp = Path.Combine(home, ".tmp");
        if (Directory.Exists(dotTmp))
        {
            foreach (var entry in Directory.EnumerateFileSystemEntries(dotTmp))
            {
                var name = Path.GetFileName(entry);
                if (name.StartsWith(".staging", StringComparison.OrdinalIgnoreCase) || name.EndsWith(".lock", StringComparison.OrdinalIgnoreCase))
                    continue;
                var sz = ItemDiskSize(entry);
                var mtime = Directory.Exists(entry) ? Directory.GetLastWriteTimeUtc(entry) : File.GetLastWriteTimeUtc(entry);
                totalB += sz; totalC++;
                if (mtime <= cutoffUtc && IsSafeToClean(entry, home))
                {
                    recB += sz; recC++; paths.Add(entry);
                }
            }
        }
        return new CodexCleanCategory(cat, title, sub, defSel, totalB, recB, totalC, recC, paths);
    }

    private static CodexCleanCategory ScanWorktreeItems(CodexCleanCategoryId cat, string title, string sub, bool defSel, DateTime cutoffUtc, string home)
    {
        long totalB = 0, recB = 0;
        int totalC = 0, recC = 0;
        var paths = new List<string>();
        var dir = Path.Combine(home, "worktrees");
        if (Directory.Exists(dir))
        {
            foreach (var entry in Directory.EnumerateFileSystemEntries(dir))
            {
                var name = Path.GetFileName(entry);
                if (string.Equals(name, ".metadata_never_index", StringComparison.OrdinalIgnoreCase)) continue;
                var sz = ItemDiskSize(entry);
                var mtime = Directory.Exists(entry) ? Directory.GetLastWriteTimeUtc(entry) : File.GetLastWriteTimeUtc(entry);
                totalB += sz; totalC++;
                if (mtime <= cutoffUtc && IsSafeToClean(entry, home))
                {
                    recB += sz; recC++; paths.Add(entry);
                }
            }
        }
        return new CodexCleanCategory(cat, title, sub, defSel, totalB, recB, totalC, recC, paths);
    }

    public static long ItemDiskSize(string path)
    {
        try
        {
            if (File.Exists(path)) return new FileInfo(path).Length;
            if (!Directory.Exists(path)) return 0;
            long sum = 0;
            foreach (var f in Directory.EnumerateFiles(path, "*", SearchOption.AllDirectories))
            {
                try { sum += new FileInfo(f).Length; } catch { }
            }
            return sum;
        }
        catch
        {
            return 0;
        }
    }
}
