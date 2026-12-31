using System.Globalization;
using System.Text;
using System.Text.Json;
using System.Text.RegularExpressions;

namespace CodexDeck.Services;

public sealed record SessionRecord(
    string Id,
    string FilePath,
    long FileSizeBytes,
    string Title,
    string FirstUserPrompt,
    string ProjectPath,
    string AccountKey,
    string Model,
    List<string> ModelsUsed,
    string Originator,
    bool IsSubagent,
    double StartedAt,
    double EndedAt,
    double WallDurationSeconds,
    double ActiveDurationSeconds,
    int TurnCount,
    int CompletedTurnCount,
    double? AvgFirstResponseSeconds,
    double? MinFirstResponseSeconds,
    double? AvgTurnDurationSeconds,
    double? MaxTurnDurationSeconds,
    long InputTokens,
    long CachedInputTokens,
    long OutputTokens,
    long TotalTokens,
    double EstimatedCostUsd,
    double CacheSavedUsd,
    double ActiveGenSeconds,
    double? OutputTokensPerSecond,
    double? TotalTokensPerSecond,
    Dictionary<string, int> Skills,
    Dictionary<string, int> McpServers,
    Dictionary<string, int> McpTools,
    Dictionary<string, int> ToolCalls,
    int TotalToolCallCount,
    string SearchText)
{
    public string ProjectName
    {
        get
        {
            if (string.IsNullOrWhiteSpace(ProjectPath)) return "未归属工作区";
            var name = Path.GetFileName(ProjectPath.TrimEnd(Path.DirectorySeparatorChar, Path.AltDirectorySeparatorChar));
            return string.IsNullOrWhiteSpace(name) ? ProjectPath : name;
        }
    }

    public int? CacheHitRate =>
        InputTokens <= 0 ? null : Math.Clamp((int)Math.Round((double)CachedInputTokens / InputTokens * 100.0), 0, 100);
}

public sealed record SessionTranscriptMessage(int Id, string Role, double? Timestamp, string Text);

public static class SessionHistoryService
{
    private sealed class TokenTuple
    {
        public long Input { get; set; }
        public long Cached { get; set; }
        public long Output { get; set; }
        public long Total { get; set; }
    }

    private sealed class CachedSessionEntry
    {
        public long CreationTicks { get; set; }
        public long Offset { get; set; }
        public long FileSize { get; set; }
        public string SessionId { get; set; } = "";
        public string TitleFromPrompt { get; set; } = "";
        public string FirstUserPrompt { get; set; } = "";
        public string ProjectPath { get; set; } = "";
        public string AccountKey { get; set; } = "";
        public string CurrentModel { get; set; } = "default";
        public List<string> ModelsUsed { get; set; } = new();
        public string Originator { get; set; } = "";
        public bool IsSubagent { get; set; }

        public double StartedAt { get; set; }
        public double EndedAt { get; set; }
        public double? PendingTurnStart { get; set; }
        public bool AwaitingFirstResponse { get; set; }
        public double? LastGenTick { get; set; }

        public int TurnCount { get; set; }
        public int CompletedTurnCount { get; set; }
        public double ActiveDurationSeconds { get; set; }
        public double MaxTurnDurationSeconds { get; set; }
        public double FirstResponseSum { get; set; }
        public int FirstResponseCount { get; set; }
        public double MinFirstResponseSeconds { get; set; }

        public TokenTuple? PrevTotal { get; set; }
        public long InputTokens { get; set; }
        public long CachedInputTokens { get; set; }
        public long OutputTokens { get; set; }
        public long TotalTokens { get; set; }
        public double EstimatedCostUsd { get; set; }
        public double UncachedListCostUsd { get; set; }
        public double ActiveGenSeconds { get; set; }
        public long TimedOutputTokens { get; set; }

        public Dictionary<string, int> Skills { get; set; } = new(StringComparer.Ordinal);
        public Dictionary<string, int> McpServers { get; set; } = new(StringComparer.Ordinal);
        public Dictionary<string, int> McpTools { get; set; } = new(StringComparer.Ordinal);
        public Dictionary<string, int> ToolCalls { get; set; } = new(StringComparer.Ordinal);
        public int TotalToolCallCount { get; set; }
        public List<string> SearchSnippets { get; set; } = new();
    }

    private sealed class CacheStore
    {
        public int SchemaVersion { get; set; } = 1;
        public Dictionary<string, CachedSessionEntry> Files { get; set; } = new(StringComparer.OrdinalIgnoreCase);
    }

    private static readonly object CacheLock = new();
    private static readonly Regex SkillPathRegex = new(@"/skills/([A-Za-z0-9._-]+)/SKILL\.md", RegexOptions.Compiled);

    public static string DefaultCachePath => Path.Combine(SettingsStore.DataDirectory, "session-history-cache.json");

    public static string FormatDuration(double seconds)
    {
        double s = Math.Max(0, seconds);
        if (s < 60) return $"{s:0.0}s";
        int total = (int)Math.Round(s);
        int h = total / 3600;
        int m = (total % 3600) / 60;
        int rem = total % 60;
        if (h > 0) return $"{h}h {m}m";
        return rem > 0 ? $"{m}m {rem}s" : $"{m}m";
    }

    public static string FormatSpeed(double? tokPerSec)
    {
        if (tokPerSec is not double v || v <= 0) return "--";
        if (v >= 1000) return $"{v / 1000.0:0.0}K tok/s";
        if (v >= 100) return $"{v:0} tok/s";
        return $"{v:0.0} tok/s";
    }

    public static List<SessionRecord> LoadSessions(
        int dayCount = 90,
        int maxSessions = 300,
        DateTimeOffset? now = null,
        string[]? roots = null,
        string? codexHome = null,
        string? cachePath = null)
    {
        var refNow = now ?? DateTimeOffset.Now;
        var home = codexHome ?? CodexCleanerService.DefaultCodexHome;
        var searchRoots = roots ?? new[] { Path.Combine(home, "sessions"), Path.Combine(home, "archived_sessions") };
        var resolvedCache = cachePath ?? DefaultCachePath;
        var threadNames = LoadSessionIndexTitles(home);
        var cutoffUtc = refNow.AddDays(-Math.Max(7, dayCount)).UtcDateTime;

        var candidates = new List<(string Path, DateTime MtimeUtc, long CreationTicks, long Size)>();
        foreach (var root in searchRoots)
        {
            if (!Directory.Exists(root)) continue;
            try
            {
                foreach (var file in Directory.EnumerateFiles(root, "*.jsonl", SearchOption.AllDirectories))
                {
                    try
                    {
                        var fi = new FileInfo(file);
                        if (fi.LastWriteTimeUtc < cutoffUtc) continue;
                        candidates.Add((file, fi.LastWriteTimeUtc, fi.CreationTimeUtc.Ticks, fi.Length));
                    }
                    catch { }
                }
            }
            catch { }
        }

        var selected = candidates.OrderByDescending(c => c.MtimeUtc).Take(maxSessions).ToList();
        var activePaths = new HashSet<string>(selected.Select(c => c.Path), StringComparer.OrdinalIgnoreCase);

        CacheStore store;
        lock (CacheLock) { store = LoadCache(resolvedCache); }

        var pending = new List<(string Path, long CreationTicks, long Size, CachedSessionEntry? Existing)>();
        foreach (var c in selected)
        {
            if (store.Files.TryGetValue(c.Path, out var cached) && cached.CreationTicks == c.CreationTicks && cached.Offset == c.Size)
                continue;
            var reusable = (cached is not null && cached.CreationTicks == c.CreationTicks && cached.Offset > 0 && cached.Offset < c.Size)
                ? cached : null;
            pending.Add((c.Path, c.CreationTicks, c.Size, reusable));
        }

        bool dirty = false;
        if (pending.Count > 0)
        {
            dirty = true;
            var updated = new System.Collections.Concurrent.ConcurrentDictionary<string, CachedSessionEntry>(StringComparer.OrdinalIgnoreCase);
            Parallel.ForEach(pending, new ParallelOptions { MaxDegreeOfParallelism = Math.Min(4, pending.Count) }, item =>
            {
                updated[item.Path] = ParseFileIncremental(item.Path, item.CreationTicks, item.Size, item.Existing);
            });
            foreach (var kv in updated) store.Files[kv.Key] = kv.Value;
        }

        var stale = store.Files.Keys.Where(k => !activePaths.Contains(k)).ToList();
        if (stale.Count > 0)
        {
            foreach (var k in stale) store.Files.Remove(k);
            dirty = true;
        }

        if (dirty)
        {
            lock (CacheLock) { SaveCache(store, resolvedCache); }
        }

        var records = new List<SessionRecord>();
        foreach (var c in selected)
        {
            if (!store.Files.TryGetValue(c.Path, out var e)) continue;
            var mtimeTs = new DateTimeOffset(c.MtimeUtc, TimeSpan.Zero).ToUnixTimeSeconds();
            var rawTitle = (!string.IsNullOrEmpty(e.SessionId) && threadNames.TryGetValue(e.SessionId, out var idxTitle) && !string.IsNullOrEmpty(idxTitle))
                ? idxTitle
                : (!string.IsNullOrEmpty(e.TitleFromPrompt) ? e.TitleFromPrompt : Path.GetFileNameWithoutExtension(c.Path));
            var resolvedTitle = SanitizeDisplayTitle(rawTitle);
            bool isSub = e.IsSubagent || resolvedTitle == "Guardian review";
            double startTs = e.StartedAt > 0 ? e.StartedAt : mtimeTs;
            double endTs = e.EndedAt > 0 ? Math.Max(e.EndedAt, startTs) : Math.Max(mtimeTs, startTs);
            double wallSec = Math.Max(0, endTs - startTs);
            double activeSec = e.ActiveDurationSeconds > 0 ? e.ActiveDurationSeconds : Math.Min(wallSec, e.ActiveGenSeconds);
            double? avgFirst = e.FirstResponseCount > 0 ? e.FirstResponseSum / e.FirstResponseCount : null;
            double? minFirst = e.FirstResponseCount > 0 ? e.MinFirstResponseSeconds : null;
            double? avgTurn = e.CompletedTurnCount > 0 ? e.ActiveDurationSeconds / e.CompletedTurnCount : null;
            double? maxTurn = e.MaxTurnDurationSeconds > 0 ? e.MaxTurnDurationSeconds : null;
            double? outSpeed = (e.ActiveGenSeconds >= 0.5 && e.TimedOutputTokens > 0)
                ? e.TimedOutputTokens / e.ActiveGenSeconds
                : ((activeSec >= 1.0 && e.OutputTokens > 0) ? e.OutputTokens / activeSec : null);
            double? totalSpeed = (activeSec >= 1.0 && e.TotalTokens > 0) ? e.TotalTokens / activeSec : null;

            var searchText = string.Join(" ", new[]
            {
                resolvedTitle, e.ProjectPath, e.CurrentModel,
                string.Join(" ", e.Skills.Keys),
                string.Join(" ", e.McpServers.Keys),
                string.Join(" ", e.ToolCalls.Keys),
                string.Join(" ", e.SearchSnippets)
            }).ToLowerInvariant();

            records.Add(new SessionRecord(
                string.IsNullOrEmpty(e.SessionId) ? c.Path : e.SessionId,
                c.Path, c.Size, resolvedTitle, e.FirstUserPrompt, e.ProjectPath, e.AccountKey,
                e.CurrentModel, new List<string>(e.ModelsUsed), e.Originator, isSub,
                startTs, endTs, wallSec, activeSec,
                Math.Max(e.TurnCount, e.CompletedTurnCount), e.CompletedTurnCount,
                avgFirst, minFirst, avgTurn, maxTurn,
                e.InputTokens, e.CachedInputTokens, e.OutputTokens, e.TotalTokens,
                e.EstimatedCostUsd, Math.Max(0, e.UncachedListCostUsd - e.EstimatedCostUsd),
                e.ActiveGenSeconds, outSpeed, totalSpeed,
                new Dictionary<string, int>(e.Skills),
                new Dictionary<string, int>(e.McpServers),
                new Dictionary<string, int>(e.McpTools),
                new Dictionary<string, int>(e.ToolCalls),
                e.TotalToolCallCount, searchText));
        }

        return records.OrderByDescending(r => r.EndedAt).ToList();
    }

    public static List<SessionTranscriptMessage> LoadTranscript(string filePath, int maxMessages = 60)
    {
        var list = new List<SessionTranscriptMessage>();
        try
        {
            using var sr = new StreamReader(new FileStream(filePath, FileMode.Open, FileAccess.Read, FileShare.ReadWrite, 128 * 1024));
            int nextId = 1;
            string? line;
            while (list.Count < maxMessages && (line = sr.ReadLine()) is not null)
            {
                if (line.Length > 120_000 || !line.Contains("\"message\"", StringComparison.Ordinal)) continue;
                using var doc = JsonDocument.Parse(line);
                var root = doc.RootElement;
                if (!root.TryGetProperty("type", out var tEl) || tEl.GetString() != "response_item") continue;
                if (!root.TryGetProperty("payload", out var pay) || pay.ValueKind != JsonValueKind.Object) continue;
                if (!pay.TryGetProperty("type", out var pt) || pt.GetString() != "message") continue;
                if (!pay.TryGetProperty("role", out var roleEl)) continue;
                var role = roleEl.GetString() ?? "";
                if (role != "user" && role != "assistant") continue;

                var text = ExtractMessageText(pay);
                if (string.IsNullOrEmpty(text)) continue;
                if (role == "user" && IsBoilerplateUserMessage(text)) continue;
                double? ts = root.TryGetProperty("timestamp", out var tsEl) && DateTimeOffset.TryParse(tsEl.GetString(), CultureInfo.InvariantCulture, DateTimeStyles.RoundtripKind, out var dto)
                    ? dto.ToUnixTimeSeconds() : null;
                if (text.Length > 2400) text = text[..2400] + "\n…（已截断）";
                list.Add(new SessionTranscriptMessage(nextId++, role, ts, text));
            }
        }
        catch { }
        return list;
    }

    public static string BuildMarkdownReport(SessionRecord s, string accountName, List<SessionTranscriptMessage> messages)
    {
        var sb = new StringBuilder();
        sb.AppendLine($"# {s.Title}\n");
        sb.AppendLine("## 会话效率与消耗复盘\n");
        sb.AppendLine("| 指标 | 数值 |");
        sb.AppendLine("| --- | --- |");
        sb.AppendLine($"| 工作区 | `{(string.IsNullOrEmpty(s.ProjectPath) ? "未归属" : s.ProjectPath)}` |");
        sb.AppendLine($"| 账号 / 模型 | {accountName} · `{s.Model}` |");
        sb.AppendLine($"| 持续时间 | 活跃 {FormatDuration(s.ActiveDurationSeconds)}（总跨度 {FormatDuration(s.WallDurationSeconds)}，{s.TurnCount} 轮） |");
        sb.AppendLine($"| 响应时间 | 平均首响 {(s.AvgFirstResponseSeconds is double f ? FormatDuration(f) : "--")} · 平均轮耗时 {(s.AvgTurnDurationSeconds is double td ? FormatDuration(td) : "--")} |");
        sb.AppendLine($"| Token 速度 | 输出 {FormatSpeed(s.OutputTokensPerSecond)} · 吞吐 {FormatSpeed(s.TotalTokensPerSecond)} |");
        sb.AppendLine($"| Token 消耗 | {TokenStatsService.FormatTokens(s.TotalTokens)}（输出 {TokenStatsService.FormatTokens(s.OutputTokens)} · 缓存命中 {(s.CacheHitRate is int hr ? $"{hr}%" : "--")}） |");
        sb.AppendLine($"| API 折算价值 | {TokenStatsService.FormatUsd(s.EstimatedCostUsd)}（{TokenStatsService.FormatCny(s.EstimatedCostUsd)}） |");
        if (s.Skills.Count > 0)
            sb.AppendLine($"| 调用技能 | {string.Join("、", s.Skills.OrderByDescending(kv => kv.Value).Select(kv => $"`{kv.Key}`×{kv.Value}"))} |");
        if (s.McpServers.Count > 0)
            sb.AppendLine($"| 调用 MCP | {string.Join("、", s.McpServers.OrderByDescending(kv => kv.Value).Select(kv => $"`{kv.Key}`×{kv.Value}"))} |");
        sb.AppendLine("\n---\n\n## 对话摘录\n");
        foreach (var m in messages)
        {
            sb.AppendLine(m.Role == "user" ? "### 👤 用户\n" : "### 🤖 Codex\n");
            sb.AppendLine(m.Text + "\n");
        }
        sb.AppendLine("\n---\n_由 Lumo CodexDeck 本地生成_");
        return sb.ToString();
    }

    public static (string? McpServer, string? McpToolKey, string DisplayTool) ClassifyToolAndMcp(string rawName, string rawNamespace)
    {
        var ns = (rawNamespace ?? "").Trim();
        var nm = (rawName ?? "").Trim();
        if (ns.StartsWith("mcp__", StringComparison.Ordinal))
        {
            var srv = ns[5..];
            var tool = string.IsNullOrEmpty(nm) ? "call" : nm;
            return (srv, $"{srv}:{tool}", $"{srv}:{tool}");
        }
        if (!string.IsNullOrEmpty(ns) && ns is not ("collaboration" or "default" or "builtin"))
        {
            var tool = string.IsNullOrEmpty(nm) ? "call" : nm;
            return (ns, $"{ns}:{tool}", $"{ns}:{tool}");
        }
        if (nm.StartsWith("mcp__", StringComparison.Ordinal))
        {
            var rest = nm[5..];
            var idx = rest.IndexOf("__", StringComparison.Ordinal);
            if (idx > 0)
            {
                var srv = rest[..idx];
                var tool = rest[(idx + 2)..];
                return (srv, $"{srv}:{tool}", $"{srv}:{tool}");
            }
            return (rest, rest, rest);
        }
        var disp = string.IsNullOrEmpty(ns) ? nm : $"{ns}:{nm}";
        return (null, null, string.IsNullOrEmpty(disp) ? "tool" : disp);
    }

    public static List<string> ExtractSkillNames(string text)
    {
        var list = new List<string>();
        foreach (Match m in SkillPathRegex.Matches(text))
        {
            var name = m.Groups[1].Value;
            if (!string.IsNullOrEmpty(name) && !list.Contains(name))
                list.Add(name);
        }
        return list;
    }

    private static CachedSessionEntry ParseFileIncremental(string path, long creationTicks, long fileSize, CachedSessionEntry? existing)
    {
        var entry = existing ?? new CachedSessionEntry { CreationTicks = creationTicks, FileSize = fileSize };
        entry.CreationTicks = creationTicks;
        entry.FileSize = fileSize;

        try
        {
            using var fs = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite, 256 * 1024);
            long safeOffset = entry.Offset;
            if (safeOffset > 0 && safeOffset <= fs.Length) fs.Seek(safeOffset, SeekOrigin.Begin);
            else { safeOffset = 0; fs.Seek(0, SeekOrigin.Begin); }

            var buf = new byte[256 * 1024];
            var lineBuf = new MemoryStream(4096);
            long curLineBytes = 0;
            bool oversized = false;
            const int MaxLineBytes = 128 * 1024;
            int read;
            while ((read = fs.Read(buf, 0, buf.Length)) > 0)
            {
                int start = 0;
                for (int i = 0; i < read; i++)
                {
                    if (buf[i] != (byte)'\n') continue;
                    int segLen = i - start + 1;
                    curLineBytes += segLen;
                    safeOffset += curLineBytes;
                    if (!oversized)
                    {
                        if (lineBuf.Length == 0) ProcessLine(buf.AsSpan(start, segLen), entry);
                        else if (lineBuf.Length + segLen <= MaxLineBytes)
                        {
                            lineBuf.Write(buf, start, segLen);
                            ProcessLine(lineBuf.GetBuffer().AsSpan(0, (int)lineBuf.Length), entry);
                        }
                    }
                    curLineBytes = 0;
                    oversized = false;
                    if (lineBuf.Length > 0) lineBuf.SetLength(0);
                    start = i + 1;
                }
                if (start < read)
                {
                    int rem = read - start;
                    curLineBytes += rem;
                    if (!oversized)
                    {
                        if (lineBuf.Length + rem <= MaxLineBytes) lineBuf.Write(buf, start, rem);
                        else oversized = true;
                    }
                }
            }
            entry.Offset = safeOffset;
        }
        catch { }

        return entry;
    }

    private static void ProcessLine(ReadOnlySpan<byte> lineBytes, CachedSessionEntry entry)
    {
        var headLen = Math.Min(lineBytes.Length, 280);
        var headStr = Encoding.UTF8.GetString(lineBytes[..headLen]);
        bool relevant = headStr.Contains("\"session_meta\"", StringComparison.Ordinal)
            || headStr.Contains("\"turn_context\"", StringComparison.Ordinal)
            || headStr.Contains("\"token_count\"", StringComparison.Ordinal)
            || headStr.Contains("\"task_started\"", StringComparison.Ordinal)
            || headStr.Contains("\"task_complete\"", StringComparison.Ordinal)
            || headStr.Contains("\"turn_aborted\"", StringComparison.Ordinal)
            || headStr.Contains("\"function_call\"", StringComparison.Ordinal)
            || headStr.Contains("\"custom_tool_call\"", StringComparison.Ordinal)
            || headStr.Contains("\"mcp_tool_call\"", StringComparison.Ordinal)
            || (lineBytes.Length <= 65_536 && headStr.Contains("\"message\"", StringComparison.Ordinal));
        if (!relevant) return;

        try
        {
            using var doc = JsonDocument.Parse(lineBytes.ToArray());
            var root = doc.RootElement;
            if (!root.TryGetProperty("type", out var tEl)) return;
            var type = tEl.GetString() ?? "";

            double? ts = null;
            if (root.TryGetProperty("timestamp", out var tsEl)
                && DateTimeOffset.TryParse(tsEl.GetString(), CultureInfo.InvariantCulture, DateTimeStyles.RoundtripKind, out var dto))
            {
                ts = dto.ToUnixTimeMilliseconds() / 1000.0;
                if (entry.StartedAt == 0 || ts.Value < entry.StartedAt) entry.StartedAt = ts.Value;
                if (ts.Value > entry.EndedAt) entry.EndedAt = ts.Value;
            }

            if (!root.TryGetProperty("payload", out var pay) || pay.ValueKind != JsonValueKind.Object) return;

            if (type == "session_meta")
            {
                if (pay.TryGetProperty("id", out var idEl) && !string.IsNullOrEmpty(idEl.GetString())) entry.SessionId = idEl.GetString()!;
                else if (pay.TryGetProperty("session_id", out var sidEl) && !string.IsNullOrEmpty(sidEl.GetString())) entry.SessionId = sidEl.GetString()!;
                if (pay.TryGetProperty("cwd", out var cwdEl) && !string.IsNullOrEmpty(cwdEl.GetString())) entry.ProjectPath = cwdEl.GetString()!;
                if (pay.TryGetProperty("creator_user_id", out var uEl) && pay.TryGetProperty("creator_account_id", out var aEl)
                    && !string.IsNullOrEmpty(uEl.GetString()) && !string.IsNullOrEmpty(aEl.GetString()))
                    entry.AccountKey = $"{uEl.GetString()}::{aEl.GetString()}";
                if (pay.TryGetProperty("originator", out var oEl) && !string.IsNullOrEmpty(oEl.GetString())) entry.Originator = oEl.GetString()!;
                if (pay.TryGetProperty("parent_thread_id", out var pEl) && !string.IsNullOrEmpty(pEl.GetString())) entry.IsSubagent = true;
                return;
            }

            if (type == "turn_context")
            {
                if (pay.TryGetProperty("model", out var mEl) && !string.IsNullOrEmpty(mEl.GetString()))
                {
                    var m = mEl.GetString()!;
                    entry.CurrentModel = m;
                    if (!entry.ModelsUsed.Contains(m)) entry.ModelsUsed.Add(m);
                }
                if (string.IsNullOrEmpty(entry.ProjectPath) && pay.TryGetProperty("cwd", out var cwdEl) && !string.IsNullOrEmpty(cwdEl.GetString()))
                    entry.ProjectPath = cwdEl.GetString()!;
                return;
            }

            if (type == "event_msg" && pay.TryGetProperty("type", out var ptEl))
            {
                var pt = ptEl.GetString() ?? "";
                if (pt == "task_started")
                {
                    entry.TurnCount++;
                    if (ts is double t) { entry.PendingTurnStart = t; entry.AwaitingFirstResponse = true; entry.LastGenTick = t; }
                }
                else if (pt is "task_complete" or "turn_aborted")
                {
                    if (ts is double t && entry.PendingTurnStart is double s)
                    {
                        var dt = t - s;
                        if (dt >= 0.1 && dt <= 7200)
                        {
                            entry.ActiveDurationSeconds += dt;
                            entry.CompletedTurnCount++;
                            if (dt > entry.MaxTurnDurationSeconds) entry.MaxTurnDurationSeconds = dt;
                        }
                    }
                    entry.PendingTurnStart = null;
                    entry.AwaitingFirstResponse = false;
                    if (pay.TryGetProperty("last_agent_message", out var lam) && lam.ValueKind == JsonValueKind.String
                        && entry.SearchSnippets.Count < 10)
                    {
                        var lastMsgStr = lam.GetString() ?? "";
                        if (!string.IsNullOrEmpty(lastMsgStr)) entry.SearchSnippets.Add(lastMsgStr.Length > 160 ? lastMsgStr[..160] : lastMsgStr);
                    }
                }
                else if (pt == "token_count"
                         && pay.TryGetProperty("info", out var info) && info.ValueKind == JsonValueKind.Object
                         && info.TryGetProperty("total_token_usage", out var tu) && tu.ValueKind == JsonValueKind.Object)
                {
                    var cur = new TokenTuple
                    {
                        Input = GetLong(tu, "input_tokens"),
                        Cached = GetLong(tu, "cached_input_tokens"),
                        Output = GetLong(tu, "output_tokens"),
                        Total = GetLong(tu, "total_tokens")
                    };
                    if (entry.PrevTotal is not null && entry.PrevTotal.Input == cur.Input && entry.PrevTotal.Cached == cur.Cached && entry.PrevTotal.Output == cur.Output && entry.PrevTotal.Total == cur.Total)
                        return;
                    long dIn = Math.Max(0, cur.Input - (entry.PrevTotal?.Input ?? 0));
                    long dCache = Math.Max(0, cur.Cached - (entry.PrevTotal?.Cached ?? 0));
                    long dOut = Math.Max(0, cur.Output - (entry.PrevTotal?.Output ?? 0));
                    long dTot = Math.Max(0, cur.Total - (entry.PrevTotal?.Total ?? 0));
                    entry.PrevTotal = cur;

                    long eff = Math.Max(dTot, dIn + dOut);
                    if (eff <= 0) return;
                    var pricing = ModelPricing.ForModel(entry.CurrentModel);
                    entry.InputTokens += dIn;
                    entry.CachedInputTokens += dCache;
                    entry.OutputTokens += dOut;
                    entry.TotalTokens += eff;
                    entry.EstimatedCostUsd += pricing.CostUsd(dIn, dCache, dOut, eff);
                    entry.UncachedListCostUsd += pricing.UncachedListCostUsd(dIn, dOut, eff);

                    if (ts is double t)
                    {
                        RecordFirstResp(entry, t);
                        if (dOut > 0)
                        {
                            var last = entry.LastGenTick ?? entry.PendingTurnStart;
                            if (last is double l)
                            {
                                var dt = t - l;
                                if (dt >= 0.15 && dt <= 180)
                                {
                                    entry.ActiveGenSeconds += dt;
                                    entry.TimedOutputTokens += dOut;
                                }
                            }
                            entry.LastGenTick = t;
                        }
                    }
                }
                return;
            }

            if (type == "response_item" && pay.TryGetProperty("type", out var rptEl))
            {
                var rpt = rptEl.GetString() ?? "";
                if (rpt is "function_call" or "custom_tool_call" or "mcp_tool_call")
                {
                    if (ts is double t) RecordFirstResp(entry, t);
                    entry.TotalToolCallCount++;
                    var rawName = pay.TryGetProperty("name", out var n1) ? n1.GetString() ?? "" : (pay.TryGetProperty("tool", out var n2) ? n2.GetString() ?? "" : rpt);
                    var rawNs = pay.TryGetProperty("namespace", out var ns1) ? ns1.GetString() ?? "" : (pay.TryGetProperty("server", out var ns2) ? ns2.GetString() ?? "" : "");
                    var cls = ClassifyToolAndMcp(rawName, rawNs);
                    if (!string.IsNullOrEmpty(cls.McpServer))
                    {
                        entry.McpServers[cls.McpServer] = entry.McpServers.GetValueOrDefault(cls.McpServer) + 1;
                        if (!string.IsNullOrEmpty(cls.McpToolKey))
                            entry.McpTools[cls.McpToolKey] = entry.McpTools.GetValueOrDefault(cls.McpToolKey) + 1;
                    }
                    entry.ToolCalls[cls.DisplayTool] = entry.ToolCalls.GetValueOrDefault(cls.DisplayTool) + 1;

                    var fullStr = Encoding.UTF8.GetString(lineBytes);
                    if (fullStr.Contains("SKILL.md", StringComparison.Ordinal))
                    {
                        foreach (var sk in ExtractSkillNames(fullStr))
                            entry.Skills[sk] = entry.Skills.GetValueOrDefault(sk) + 1;
                    }
                }
                else if (rpt == "message" && pay.TryGetProperty("role", out var roleEl))
                {
                    var role = roleEl.GetString() ?? "";
                    if (role == "assistant")
                    {
                        if (ts is double t) RecordFirstResp(entry, t);
                        if (entry.SearchSnippets.Count < 10)
                        {
                            var txt = ExtractMessageText(pay);
                            if (!string.IsNullOrEmpty(txt)) entry.SearchSnippets.Add(txt.Length > 150 ? txt[..150] : txt);
                        }
                    }
                    else if (role == "user")
                    {
                        var txt = ExtractMessageText(pay);
                        if (!string.IsNullOrEmpty(txt) && !IsBoilerplateUserMessage(txt))
                        {
                            var clean = txt.Replace('\n', ' ').Trim();
                            if (string.IsNullOrEmpty(entry.FirstUserPrompt))
                            {
                                entry.FirstUserPrompt = clean.Length > 220 ? clean[..220] : clean;
                                entry.TitleFromPrompt = clean.Length > 72 ? clean[..72] : clean;
                            }
                            if (entry.SearchSnippets.Count < 10)
                                entry.SearchSnippets.Add(clean.Length > 200 ? clean[..200] : clean);
                            if (txt.Contains("SKILL.md", StringComparison.Ordinal))
                            {
                                foreach (var sk in ExtractSkillNames(txt))
                                    entry.Skills[sk] = entry.Skills.GetValueOrDefault(sk) + 1;
                            }
                        }
                    }
                }
            }
        }
        catch { }
    }

    private static void RecordFirstResp(CachedSessionEntry entry, double ts)
    {
        if (!entry.AwaitingFirstResponse || entry.PendingTurnStart is not double start) return;
        var dt = ts - start;
        if (dt >= 0.05 && dt <= 300)
        {
            entry.FirstResponseSum += dt;
            entry.FirstResponseCount++;
            if (entry.FirstResponseCount == 1 || dt < entry.MinFirstResponseSeconds)
                entry.MinFirstResponseSeconds = dt;
        }
        entry.AwaitingFirstResponse = false;
    }

    private static string ExtractMessageText(JsonElement payload)
    {
        if (!payload.TryGetProperty("content", out var content) || content.ValueKind != JsonValueKind.Array) return "";
        var sb = new StringBuilder();
        foreach (var item in content.EnumerateArray())
        {
            if (item.ValueKind == JsonValueKind.Object && item.TryGetProperty("text", out var t) && t.ValueKind == JsonValueKind.String)
            {
                if (sb.Length > 0) sb.Append('\n');
                sb.Append(t.GetString());
            }
        }
        return sb.ToString().Trim();
    }

    private static bool IsBoilerplateUserMessage(string text)
    {
        var t = text.TrimStart();
        return t.StartsWith("# AGENTS.md instructions", StringComparison.Ordinal)
            || t.StartsWith("<environment_context>", StringComparison.Ordinal)
            || t.StartsWith("<INSTRUCTIONS>", StringComparison.Ordinal)
            || t.StartsWith("<app-context>", StringComparison.Ordinal)
            || t.StartsWith("<send_user_message_question_reply>", StringComparison.Ordinal)
            || t.StartsWith("The following is the Codex agent history", StringComparison.Ordinal);
    }

    private static Dictionary<string, string> LoadSessionIndexTitles(string codexHome)
    {
        var map = new Dictionary<string, string>(StringComparer.Ordinal);
        var path = Path.Combine(codexHome, "session_index.jsonl");
        if (!File.Exists(path)) return map;
        try
        {
            foreach (var line in File.ReadLines(path))
            {
                if (string.IsNullOrWhiteSpace(line)) continue;
                using var doc = JsonDocument.Parse(line);
                if (doc.RootElement.TryGetProperty("id", out var idEl) && doc.RootElement.TryGetProperty("thread_name", out var nEl))
                {
                    var id = idEl.GetString();
                    var name = nEl.GetString();
                    if (!string.IsNullOrEmpty(id) && !string.IsNullOrEmpty(name)) map[id] = name;
                }
            }
        }
        catch { }
        return map;
    }

    /// <summary>清洗系统自动唤醒或注入的 XML 标签（如 &lt;wake reason="mention" ...&gt;），避免会话标题暴露原始标签。</summary>
    public static string SanitizeDisplayTitle(string raw)
    {
        var trimmed = (raw ?? "").Trim();
        if (string.IsNullOrEmpty(trimmed)) return "未命名会话";
        if (trimmed.StartsWith('<'))
        {
            var stripped = System.Text.RegularExpressions.Regex.Replace(
                trimmed,
                @"<(wake|system_[a-z_]+|environment_context|instructions|turn_aborted)\b[^>]*>(?:.*?</\1>)?",
                " ",
                System.Text.RegularExpressions.RegexOptions.Singleline | System.Text.RegularExpressions.RegexOptions.IgnoreCase);
            stripped = System.Text.RegularExpressions.Regex.Replace(stripped, @"<[^>]+>", " ");
            stripped = System.Text.RegularExpressions.Regex.Replace(stripped, @"\s+", " ").Trim();
            if (!string.IsNullOrEmpty(stripped)) return stripped;
            if (trimmed.Contains("<wake", StringComparison.OrdinalIgnoreCase)) return "定时 / 提及自动唤醒会话";
            return "自动化系统会话";
        }
        return trimmed;
    }

    private static long GetLong(JsonElement obj, string key)
    {
        if (!obj.TryGetProperty(key, out var el)) return 0;
        if (el.ValueKind == JsonValueKind.Number && el.TryGetInt64(out var n)) return n;
        if (el.ValueKind == JsonValueKind.String && long.TryParse(el.GetString(), out var s)) return s;
        return 0;
    }

    private static CacheStore LoadCache(string path)
    {
        try
        {
            if (File.Exists(path))
            {
                var decoded = JsonSerializer.Deserialize<CacheStore>(File.ReadAllText(path));
                if (decoded is not null && decoded.SchemaVersion == 1) return decoded;
            }
        }
        catch { }
        return new CacheStore();
    }

    private static void SaveCache(CacheStore store, string path)
    {
        try
        {
            Directory.CreateDirectory(Path.GetDirectoryName(path)!);
            File.WriteAllText(path, JsonSerializer.Serialize(store));
        }
        catch { }
    }
}
