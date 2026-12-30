using System.Globalization;
using System.Text;
using System.Text.Json;

namespace CodexDeck.Services;

public sealed class DailyTokenStat
{
    public string DayKey { get; set; } = "";
    public long InputTokens { get; set; }
    public long CachedInputTokens { get; set; }
    public long OutputTokens { get; set; }
    public long TotalTokens { get; set; }
    public double EstimatedCostUsd { get; set; }
    public double UncachedListCostUsd { get; set; }

    public long UncachedInputTokens => Math.Max(0, InputTokens - CachedInputTokens);
    public double CacheSavedUsd => Math.Max(0, UncachedListCostUsd - EstimatedCostUsd);

    public int? CacheHitRate =>
        InputTokens <= 0 ? null : Math.Clamp((int)Math.Round((double)CachedInputTokens / InputTokens * 100.0), 0, 100);

    public static DailyTokenStat Empty(string dayKey) => new() { DayKey = dayKey };
}

public sealed class ModelTokenStat
{
    public string Model { get; set; } = "";
    public long TotalTokens { get; set; }
    public double EstimatedCostUsd { get; set; }
    public string DisplayName => Model == "default" ? "默认模型" : Model;
}

public sealed class ProjectTokenStat
{
    public string ProjectPath { get; set; } = "";
    public long TotalTokens { get; set; }
    public double EstimatedCostUsd { get; set; }
    public int SessionCount { get; set; }
    public string DisplayName
    {
        get
        {
            if (string.IsNullOrWhiteSpace(ProjectPath)) return "未归属工作区";
            var name = Path.GetFileName(ProjectPath.TrimEnd(Path.DirectorySeparatorChar, Path.AltDirectorySeparatorChar));
            return string.IsNullOrWhiteSpace(name) ? ProjectPath : name;
        }
    }
}

public sealed class AccountTokenStat
{
    public string AccountKey { get; set; } = "";
    public long TotalTokens { get; set; }
    public double EstimatedCostUsd { get; set; }
    public int SessionCount { get; set; }
}

public sealed class HourlyTokenStat
{
    public int Hour { get; set; }
    public long TotalTokens { get; set; }
    public double EstimatedCostUsd { get; set; }
}

public sealed record TokenPeriodBreakdown(
    long TotalTokens,
    long InputTokens,
    long CachedInputTokens,
    long OutputTokens,
    double EstimatedCostUsd,
    double CacheSavedUsd,
    int SessionCount,
    List<ProjectTokenStat> Projects,
    List<AccountTokenStat> Accounts,
    List<ModelTokenStat> Models,
    List<HourlyTokenStat> Hourly)
{
    public int? CacheHitRate =>
        InputTokens <= 0 ? null : Math.Clamp((int)Math.Round((double)CachedInputTokens / InputTokens * 100.0), 0, 100);
}

public sealed record TokenCostForecast(
    double MonthActualUsd,
    double MonthForecastUsd,
    double WeekForecastUsd,
    double RecentDailyAvgUsd,
    int ElapsedDaysInMonth,
    int TotalDaysInMonth,
    int RemainingDaysInMonth,
    double CacheSavedMonthUsd)
{
    public double PlusValueMultiple => MonthForecastUsd / 20.0;
}

public sealed record TokenUsageSummary(
    List<DailyTokenStat> Days,
    List<ModelTokenStat> Models7d,
    List<ModelTokenStat> ModelsMonth,
    TokenPeriodBreakdown BreakdownToday,
    TokenPeriodBreakdown Breakdown7d,
    TokenPeriodBreakdown BreakdownMonth,
    TokenCostForecast Forecast,
    DateTimeOffset UpdatedAt)
{
    public DailyTokenStat Today => Days.FirstOrDefault() ?? DailyTokenStat.Empty(TokenStatsService.DayKey(DateTimeOffset.Now));
    public List<DailyTokenStat> Days7 => Days.Take(7).ToList();
    public List<DailyTokenStat> MonthDays
    {
        get
        {
            var prefix = Today.DayKey.Length >= 7 ? Today.DayKey[..7] : Today.DayKey;
            return Days.Where(d => d.DayKey.StartsWith(prefix, StringComparison.Ordinal)).ToList();
        }
    }
    public long Total7dTokens => Days7.Sum(d => d.TotalTokens);
    public double Total7dCostUsd => Days7.Sum(d => d.EstimatedCostUsd);
    public long TotalMonthTokens => MonthDays.Sum(d => d.TotalTokens);
    public double TotalMonthCostUsd => MonthDays.Sum(d => d.EstimatedCostUsd);
    public long MaxDailyTokens7d => Days7.Count == 0 ? 0 : Days7.Max(d => d.TotalTokens);
    public long MaxDailyTokens => MaxDailyTokens7d;

    public TokenPeriodBreakdown BreakdownFor(string range) => range switch
    {
        "today" => BreakdownToday,
        "week" => Breakdown7d,
        _ => BreakdownMonth
    };
}

public readonly record struct ModelPricing(double InputPerMillion, double CachedInputPerMillion, double OutputPerMillion)
{
    public static ModelPricing ForModel(string rawModel)
    {
        var m = (rawModel ?? "").ToLowerInvariant();
        if (m.Contains("mini"))
        {
            if (m.Contains("o4")) return new(1.10, 0.275, 4.40);
            return new(0.25, 0.025, 2.00);
        }
        if (m.StartsWith("o3")) return new(2.00, 0.50, 8.00);
        if (m.Contains("gpt-5.2") || m.Contains("gpt-5.3") || m.Contains("auto-review"))
            return new(1.75, 0.175, 14.00);
        if (m.StartsWith("gpt-5-codex") || m == "gpt-5" || m.StartsWith("gpt-5.1"))
            return new(1.25, 0.125, 10.00);
        return new(2.50, 0.25, 15.00);
    }

    public double CostUsd(long input, long cachedInput, long output, long totalFallback)
    {
        if (input == 0 && output == 0 && totalFallback > 0)
            return totalFallback / 1_000_000.0 * CachedInputPerMillion;
        var uncached = Math.Max(0, input - cachedInput);
        var cached = Math.Min(input, Math.Max(0, cachedInput));
        return (uncached * InputPerMillion + cached * CachedInputPerMillion + Math.Max(0, output) * OutputPerMillion) / 1_000_000.0;
    }

    public double UncachedListCostUsd(long input, long output, long totalFallback)
    {
        if (input == 0 && output == 0 && totalFallback > 0)
            return totalFallback / 1_000_000.0 * InputPerMillion;
        return (Math.Max(0, input) * InputPerMillion + Math.Max(0, output) * OutputPerMillion) / 1_000_000.0;
    }
}

/// <summary>
/// 高性能本地 %USERPROFILE%\.codex\sessions Token 用量统计器（增量字节偏移续读 + 行首 256 字节过滤 + 项目/账号/模型/时段分布 + 月度价值预告）。
/// </summary>
public static class TokenStatsService
{
    private sealed class TokenTuple
    {
        public long Input { get; set; }
        public long Cached { get; set; }
        public long Output { get; set; }
        public long Total { get; set; }
    }

    private sealed class CachedFileRecord
    {
        public long CreationTicks { get; set; }
        public long Offset { get; set; }
        public string LastModel { get; set; } = "default";
        public string ProjectPath { get; set; } = "";
        public string AccountKey { get; set; } = "";
        public TokenTuple? PrevTotal { get; set; }
        public Dictionary<string, DailyTokenStat> Daily { get; set; } = new();
        public Dictionary<string, Dictionary<string, ModelTokenStat>> ModelsByDay { get; set; } = new();
        public Dictionary<string, Dictionary<int, HourlyTokenStat>> HourlyByDay { get; set; } = new();
    }

    private sealed class CacheStore
    {
        public int SchemaVersion { get; set; } = 4;
        public Dictionary<string, CachedFileRecord> Files { get; set; } = new(StringComparer.OrdinalIgnoreCase);
    }

    private static readonly object CacheLock = new();
    private static readonly byte[] TokenNeedle = Encoding.UTF8.GetBytes("\"token_count\"");
    private static readonly byte[] ContextNeedle = Encoding.UTF8.GetBytes("\"turn_context\"");

    public const double UsdToCnyRate = 7.25;

    public static string DefaultCachePath => Path.Combine(SettingsStore.DataDirectory, "token-stats-cache.json");

    public static string[] DefaultSessionRoots()
    {
        var codex = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), ".codex");
        return new[]
        {
            Path.Combine(codex, "sessions"),
            Path.Combine(codex, "archived_sessions")
        };
    }

    public static string DayKey(DateTimeOffset date) =>
        date.ToLocalTime().ToString("yyyy-MM-dd", CultureInfo.InvariantCulture);

    public static string ShortDayLabel(string dayKey, DateTimeOffset? now = null)
    {
        var reference = now ?? DateTimeOffset.Now;
        if (dayKey == DayKey(reference)) return "今天";
        if (dayKey == DayKey(reference.AddDays(-1))) return "昨天";
        var parts = dayKey.Split('-');
        if (parts.Length == 3 && int.TryParse(parts[1], out var m) && int.TryParse(parts[2], out var d))
            return $"{m}/{d}";
        return dayKey;
    }

    public static string FormatTokens(long count)
    {
        var v = Math.Max(0, count);
        if (v >= 1_000_000_000) return $"{v / 1_000_000_000.0:0.00}B";
        if (v >= 1_000_000)
        {
            var m = v / 1_000_000.0;
            return m >= 100 ? $"{m:0}M" : $"{m:0.0}M";
        }
        if (v >= 1_000)
        {
            var k = v / 1_000.0;
            return k >= 100 ? $"{k:0}K" : $"{k:0.0}K";
        }
        return v.ToString(CultureInfo.InvariantCulture);
    }

    public static string FormatUsd(double usd)
    {
        if (usd <= 0) return "$0.00";
        if (usd < 0.01) return "<$0.01";
        if (usd >= 1000) return $"${usd:0}";
        if (usd >= 100) return $"${usd:0.0}";
        return $"${usd:0.00}";
    }

    public static string FormatCny(double usd)
    {
        var cny = Math.Max(0, usd * UsdToCnyRate);
        if (cny < 0.1) return "¥0";
        if (cny >= 100) return $"¥{cny:0}";
        return $"¥{cny:0.0}";
    }

    public static TokenUsageSummary LoadSummary(
        int dayCount = 31,
        DateTimeOffset? now = null,
        IEnumerable<string>? roots = null,
        string? cachePath = null)
    {
        var reference = now ?? DateTimeOffset.Now;
        var days = Math.Max(7, dayCount);
        var targetKeys = new List<string>(days);
        for (int i = 0; i < days; i++)
            targetKeys.Add(DayKey(reference.AddDays(-i)));
        var targetSet = new HashSet<string>(targetKeys, StringComparer.Ordinal);
        var keys7Set = new HashSet<string>(targetKeys.Take(7), StringComparer.Ordinal);
        var monthPrefix = targetKeys[0].Length >= 7 ? targetKeys[0][..7] : targetKeys[0];
        var cutoff = reference.AddDays(-(days + 1)).UtcDateTime;

        var searchRoots = roots ?? DefaultSessionRoots();
        var resolvedCache = cachePath ?? DefaultCachePath;

        CacheStore store;
        lock (CacheLock) { store = LoadCache(resolvedCache); }

        var cacheDirty = false;
        var activePaths = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        var work = new List<(string Path, long CreationTicks, CachedFileRecord? Existing)>();

        foreach (var root in searchRoots)
        {
            if (!Directory.Exists(root)) continue;
            IEnumerable<string> files;
            try { files = Directory.EnumerateFiles(root, "*.jsonl", SearchOption.AllDirectories); }
            catch { continue; }

            foreach (var file in files)
            {
                FileInfo fi;
                try { fi = new FileInfo(file); }
                catch { continue; }
                if (!fi.Exists || fi.LastWriteTimeUtc < cutoff) continue;

                activePaths.Add(file);
                var creationTicks = fi.CreationTimeUtc.Ticks;
                var size = fi.Length;

                if (store.Files.TryGetValue(file, out var cached)
                    && cached.CreationTicks == creationTicks
                    && cached.Offset == size)
                {
                    continue;
                }

                var reusable = store.Files.TryGetValue(file, out var prev)
                               && prev.CreationTicks == creationTicks
                               && prev.Offset > 0
                               && prev.Offset < size
                    ? prev : null;
                work.Add((file, creationTicks, reusable));
            }
        }

        if (work.Count > 0)
        {
            cacheDirty = true;
            var results = new System.Collections.Concurrent.ConcurrentDictionary<string, CachedFileRecord>(StringComparer.OrdinalIgnoreCase);
            Parallel.ForEach(work, new ParallelOptions { MaxDegreeOfParallelism = 4 }, item =>
            {
                results[item.Path] = ParseFileIncremental(item.Path, item.CreationTicks, item.Existing);
            });
            foreach (var kv in results)
                store.Files[kv.Key] = kv.Value;
        }

        var stale = store.Files.Keys.Where(k => !activePaths.Contains(k)).ToList();
        if (stale.Count > 0)
        {
            foreach (var k in stale) store.Files.Remove(k);
            cacheDirty = true;
        }

        if (cacheDirty)
        {
            lock (CacheLock) { SaveCache(store, resolvedCache); }
        }

        var merged = targetKeys.ToDictionary(k => k, DailyTokenStat.Empty, StringComparer.Ordinal);
        var todayKey = targetKeys[0];

        var accToday = new PeriodAccum();
        var acc7d = new PeriodAccum();
        var accMonth = new PeriodAccum();

        foreach (var path in activePaths)
        {
            if (!store.Files.TryGetValue(path, out var rec)) continue;
            var todayMatch = new List<string>();
            var d7Match = new List<string>();
            var monthMatch = new List<string>();
            foreach (var (day, stat) in rec.Daily)
            {
                if (!targetSet.Contains(day)) continue;
                var bucket = merged[day];
                bucket.InputTokens += stat.InputTokens;
                bucket.CachedInputTokens += stat.CachedInputTokens;
                bucket.OutputTokens += stat.OutputTokens;
                bucket.TotalTokens += stat.TotalTokens;
                bucket.EstimatedCostUsd += stat.EstimatedCostUsd;
                bucket.UncachedListCostUsd += stat.UncachedListCostUsd > 0 ? stat.UncachedListCostUsd : stat.EstimatedCostUsd;

                if (day == todayKey) todayMatch.Add(day);
                if (keys7Set.Contains(day)) d7Match.Add(day);
                if (day.StartsWith(monthPrefix, StringComparison.Ordinal)) monthMatch.Add(day);
            }
            accToday.Add(rec, todayMatch);
            acc7d.Add(rec, d7Match);
            accMonth.Add(rec, monthMatch);
        }

        var orderedDays = targetKeys.Select(k => merged[k]).ToList();
        var bdToday = accToday.Build();
        var bd7d = acc7d.Build();
        var bdMonth = accMonth.Build();
        var forecast = ComputeForecast(orderedDays, bd7d, bdMonth, reference);

        return new TokenUsageSummary(
            orderedDays,
            bd7d.Models,
            bdMonth.Models,
            bdToday,
            bd7d,
            bdMonth,
            forecast,
            reference
        );
    }

    public static TokenCostForecast ComputeForecast(
        List<DailyTokenStat> days,
        TokenPeriodBreakdown breakdown7d,
        TokenPeriodBreakdown breakdownMonth,
        DateTimeOffset? now = null)
    {
        var refNow = (now ?? DateTimeOffset.Now).ToLocalTime();
        int totalDaysInMonth = DateTime.DaysInMonth(refNow.Year, refNow.Month);
        int elapsedDays = Math.Clamp(refNow.Day, 1, totalDaysInMonth);
        int remainingDays = Math.Max(0, totalDaysInMonth - elapsedDays);

        var days7 = days.Take(7).ToList();
        int activeDays7 = Math.Max(1, days7.Count(d => d.TotalTokens > 0));
        double denom = Math.Max(Math.Min(7, elapsedDays), activeDays7);
        double recentDailyAvg = breakdown7d.EstimatedCostUsd / Math.Max(1.0, denom);

        double monthActual = breakdownMonth.EstimatedCostUsd;
        double monthForecast = monthActual + recentDailyAvg * remainingDays;
        double weekForecast = Math.Max(breakdown7d.EstimatedCostUsd, recentDailyAvg * 7.0);

        return new TokenCostForecast(
            monthActual,
            monthForecast,
            weekForecast,
            recentDailyAvg,
            elapsedDays,
            totalDaysInMonth,
            remainingDays,
            breakdownMonth.CacheSavedUsd);
    }

    private sealed class PeriodAccum
    {
        public long TotalTokens;
        public long InputTokens;
        public long CachedInputTokens;
        public long OutputTokens;
        public double CostUsd;
        public double ListCostUsd;
        public int SessionCount;
        public readonly Dictionary<string, ProjectTokenStat> Projects = new(StringComparer.OrdinalIgnoreCase);
        public readonly Dictionary<string, AccountTokenStat> Accounts = new(StringComparer.Ordinal);
        public readonly Dictionary<string, ModelTokenStat> Models = new(StringComparer.Ordinal);
        public readonly Dictionary<int, HourlyTokenStat> Hourly = new();

        public void Add(CachedFileRecord rec, List<string> matchingDays)
        {
            if (matchingDays.Count == 0) return;
            long fileTok = 0;
            double fileCost = 0;
            foreach (var day in matchingDays)
            {
                if (rec.Daily.TryGetValue(day, out var stat))
                {
                    InputTokens += stat.InputTokens;
                    CachedInputTokens += stat.CachedInputTokens;
                    OutputTokens += stat.OutputTokens;
                    TotalTokens += stat.TotalTokens;
                    CostUsd += stat.EstimatedCostUsd;
                    ListCostUsd += stat.UncachedListCostUsd > 0 ? stat.UncachedListCostUsd : stat.EstimatedCostUsd;
                    fileTok += stat.TotalTokens;
                    fileCost += stat.EstimatedCostUsd;
                }
                if (rec.ModelsByDay.TryGetValue(day, out var dayModels))
                {
                    foreach (var (mName, mStat) in dayModels)
                    {
                        if (!Models.TryGetValue(mName, out var cur))
                            Models[mName] = cur = new ModelTokenStat { Model = mName };
                        cur.TotalTokens += mStat.TotalTokens;
                        cur.EstimatedCostUsd += mStat.EstimatedCostUsd;
                    }
                }
                if (rec.HourlyByDay.TryGetValue(day, out var dayHours))
                {
                    foreach (var (h, hStat) in dayHours)
                    {
                        if (h < 0 || h >= 24) continue;
                        if (!Hourly.TryGetValue(h, out var cur))
                            Hourly[h] = cur = new HourlyTokenStat { Hour = h };
                        cur.TotalTokens += hStat.TotalTokens;
                        cur.EstimatedCostUsd += hStat.EstimatedCostUsd;
                    }
                }
            }
            if (fileTok > 0)
            {
                SessionCount++;
                var pKey = rec.ProjectPath ?? "";
                if (!Projects.TryGetValue(pKey, out var proj))
                    Projects[pKey] = proj = new ProjectTokenStat { ProjectPath = pKey };
                proj.TotalTokens += fileTok;
                proj.EstimatedCostUsd += fileCost;
                proj.SessionCount++;

                var aKey = string.IsNullOrEmpty(rec.AccountKey) ? "unknown" : rec.AccountKey;
                if (!Accounts.TryGetValue(aKey, out var acct))
                    Accounts[aKey] = acct = new AccountTokenStat { AccountKey = aKey };
                acct.TotalTokens += fileTok;
                acct.EstimatedCostUsd += fileCost;
                acct.SessionCount++;
            }
        }

        public TokenPeriodBreakdown Build()
        {
            var hrs = Enumerable.Range(0, 24)
                .Select(h => Hourly.TryGetValue(h, out var v) ? v : new HourlyTokenStat { Hour = h })
                .ToList();
            return new TokenPeriodBreakdown(
                TotalTokens, InputTokens, CachedInputTokens, OutputTokens,
                CostUsd, Math.Max(0, ListCostUsd - CostUsd), SessionCount,
                Projects.Values.OrderByDescending(p => p.EstimatedCostUsd).ToList(),
                Accounts.Values.OrderByDescending(a => a.EstimatedCostUsd).ToList(),
                Models.Values.OrderByDescending(m => m.EstimatedCostUsd).ToList(),
                hrs);
        }
    }

    private static CachedFileRecord ParseFileIncremental(string path, long creationTicks, CachedFileRecord? existing)
    {
        var currentModel = existing?.LastModel ?? "default";
        var projectPath = existing?.ProjectPath ?? "";
        var accountKey = existing?.AccountKey ?? "";
        var prevTotal = existing?.PrevTotal;
        var buckets = existing is not null
            ? existing.Daily.ToDictionary(kv => kv.Key, kv => new DailyTokenStat
            {
                DayKey = kv.Value.DayKey,
                InputTokens = kv.Value.InputTokens,
                CachedInputTokens = kv.Value.CachedInputTokens,
                OutputTokens = kv.Value.OutputTokens,
                TotalTokens = kv.Value.TotalTokens,
                EstimatedCostUsd = kv.Value.EstimatedCostUsd,
                UncachedListCostUsd = kv.Value.UncachedListCostUsd
            }, StringComparer.Ordinal)
            : new Dictionary<string, DailyTokenStat>(StringComparer.Ordinal);
        var modelsByDay = existing is not null
            ? existing.ModelsByDay.ToDictionary(
                kv => kv.Key,
                kv => kv.Value.ToDictionary(mk => mk.Key, mk => new ModelTokenStat
                {
                    Model = mk.Value.Model,
                    TotalTokens = mk.Value.TotalTokens,
                    EstimatedCostUsd = mk.Value.EstimatedCostUsd
                }, StringComparer.Ordinal),
                StringComparer.Ordinal)
            : new Dictionary<string, Dictionary<string, ModelTokenStat>>(StringComparer.Ordinal);
        var hourlyByDay = existing is not null
            ? existing.HourlyByDay.ToDictionary(
                kv => kv.Key,
                kv => kv.Value.ToDictionary(hk => hk.Key, hk => new HourlyTokenStat
                {
                    Hour = hk.Value.Hour,
                    TotalTokens = hk.Value.TotalTokens,
                    EstimatedCostUsd = hk.Value.EstimatedCostUsd
                }),
                StringComparer.Ordinal)
            : new Dictionary<string, Dictionary<int, HourlyTokenStat>>(StringComparer.Ordinal);
        var safeOffset = existing?.Offset ?? 0;

        try
        {
            using var fs = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite, 256 * 1024);
            if (safeOffset == 0 || (string.IsNullOrEmpty(projectPath) && string.IsNullOrEmpty(accountKey)))
            {
                fs.Seek(0, SeekOrigin.Begin);
                var meta = ReadSessionMeta(fs);
                if (!string.IsNullOrEmpty(meta.Cwd)) projectPath = meta.Cwd;
                if (!string.IsNullOrEmpty(meta.AccountKey)) accountKey = meta.AccountKey;
            }
            if (safeOffset > 0 && safeOffset <= fs.Length)
                fs.Seek(safeOffset, SeekOrigin.Begin);
            else
            {
                fs.Seek(0, SeekOrigin.Begin);
                safeOffset = 0;
                currentModel = "default";
                prevTotal = null;
                buckets.Clear();
                modelsByDay.Clear();
                hourlyByDay.Clear();
            }

            var buf = new byte[256 * 1024];
            var lineBuf = new MemoryStream(4096);
            long currentLineBytes = 0;
            bool currentLineOversized = false;
            const int MaxTrackedLineBytes = 64 * 1024;
            int read;
            while ((read = fs.Read(buf, 0, buf.Length)) > 0)
            {
                int start = 0;
                for (int i = 0; i < read; i++)
                {
                    if (buf[i] != (byte)'\n') continue;
                    int segLen = i - start + 1;
                    currentLineBytes += segLen;
                    safeOffset += currentLineBytes;

                    if (!currentLineOversized)
                    {
                        if (lineBuf.Length == 0)
                        {
                            ProcessLine(buf.AsSpan(start, segLen), ref currentModel, ref projectPath, ref prevTotal, buckets, modelsByDay, hourlyByDay);
                        }
                        else if (lineBuf.Length + segLen <= MaxTrackedLineBytes)
                        {
                            lineBuf.Write(buf, start, segLen);
                            ProcessLine(lineBuf.GetBuffer().AsSpan(0, (int)lineBuf.Length), ref currentModel, ref projectPath, ref prevTotal, buckets, modelsByDay, hourlyByDay);
                        }
                    }

                    currentLineBytes = 0;
                    currentLineOversized = false;
                    if (lineBuf.Length > 0) lineBuf.SetLength(0);
                    start = i + 1;
                }
                if (start < read)
                {
                    int rem = read - start;
                    currentLineBytes += rem;
                    if (!currentLineOversized)
                    {
                        if (lineBuf.Length + rem <= MaxTrackedLineBytes)
                            lineBuf.Write(buf, start, rem);
                        else
                            currentLineOversized = true;
                    }
                }
            }
        }
        catch { }

        return new CachedFileRecord
        {
            CreationTicks = creationTicks,
            Offset = safeOffset,
            LastModel = currentModel,
            ProjectPath = projectPath,
            AccountKey = accountKey,
            PrevTotal = prevTotal,
            Daily = buckets,
            ModelsByDay = modelsByDay,
            HourlyByDay = hourlyByDay
        };
    }

    private static (string? Cwd, string? AccountKey) ReadSessionMeta(FileStream fs)
    {
        try
        {
            var headBuf = new byte[64 * 1024];
            int n = fs.Read(headBuf, 0, headBuf.Length);
            if (n <= 0) return (null, null);
            int nl = Array.IndexOf(headBuf, (byte)'\n', 0, n);
            using var doc = JsonDocument.Parse(headBuf.AsMemory(0, nl > 0 ? nl : n));
            if (doc.RootElement.TryGetProperty("payload", out var payload) && payload.ValueKind == JsonValueKind.Object)
            {
                var cwd = payload.TryGetProperty("cwd", out var c) && c.ValueKind == JsonValueKind.String ? c.GetString() : null;
                var uid = payload.TryGetProperty("creator_user_id", out var u) && u.ValueKind == JsonValueKind.String ? u.GetString() : null;
                var aid = payload.TryGetProperty("creator_account_id", out var a) && a.ValueKind == JsonValueKind.String ? a.GetString() : null;
                var key = (!string.IsNullOrEmpty(uid) && !string.IsNullOrEmpty(aid)) ? $"{uid}::{aid}" : null;
                return (cwd, key);
            }
        }
        catch { }
        return (null, null);
    }

    private static void ProcessLine(
        ReadOnlySpan<byte> line,
        ref string currentModel,
        ref string projectPath,
        ref TokenTuple? prevTotal,
        Dictionary<string, DailyTokenStat> buckets,
        Dictionary<string, Dictionary<string, ModelTokenStat>> modelsByDay,
        Dictionary<string, Dictionary<int, HourlyTokenStat>> hourlyByDay)
    {
        var head = line.Length > 256 ? line[..256] : line;
        var hasToken = head.IndexOf(TokenNeedle) >= 0;
        var hasContext = !hasToken && head.IndexOf(ContextNeedle) >= 0;
        if (!hasToken && !hasContext) return;

        try
        {
            using var doc = JsonDocument.Parse(line.ToArray());
            var root = doc.RootElement;
            if (!root.TryGetProperty("type", out var typeProp)) return;
            var type = typeProp.GetString();

            if (type == "turn_context")
            {
                if (root.TryGetProperty("payload", out var ctxPayload) && ctxPayload.ValueKind == JsonValueKind.Object)
                {
                    if (ctxPayload.TryGetProperty("model", out var mProp))
                    {
                        var m = mProp.GetString();
                        if (!string.IsNullOrEmpty(m)) currentModel = m;
                    }
                    if (string.IsNullOrEmpty(projectPath)
                        && ctxPayload.TryGetProperty("cwd", out var cwdProp)
                        && cwdProp.ValueKind == JsonValueKind.String)
                    {
                        projectPath = cwdProp.GetString() ?? "";
                    }
                }
                return;
            }

            if (type != "event_msg"
                || !root.TryGetProperty("payload", out var payload)
                || !payload.TryGetProperty("type", out var pt) || pt.GetString() != "token_count"
                || !payload.TryGetProperty("info", out var info) || info.ValueKind != JsonValueKind.Object
                || !info.TryGetProperty("total_token_usage", out var tot) || tot.ValueKind != JsonValueKind.Object)
                return;

            var cur = new TokenTuple
            {
                Input = ReadInt64(tot, "input_tokens"),
                Cached = ReadInt64(tot, "cached_input_tokens"),
                Output = ReadInt64(tot, "output_tokens"),
                Total = ReadInt64(tot, "total_tokens")
            };

            if (prevTotal is not null
                && prevTotal.Input == cur.Input
                && prevTotal.Cached == cur.Cached
                && prevTotal.Output == cur.Output
                && prevTotal.Total == cur.Total)
                return;

            long dIn = prevTotal is null ? Math.Max(0, cur.Input) : Math.Max(0, cur.Input - prevTotal.Input);
            long dCached = prevTotal is null ? Math.Max(0, cur.Cached) : Math.Max(0, cur.Cached - prevTotal.Cached);
            long dOut = prevTotal is null ? Math.Max(0, cur.Output) : Math.Max(0, cur.Output - prevTotal.Output);
            long dTotal = prevTotal is null ? Math.Max(0, cur.Total) : Math.Max(0, cur.Total - prevTotal.Total);
            prevTotal = cur;

            var effectiveTotal = Math.Max(dTotal, dIn + dOut);
            if (effectiveTotal <= 0) return;

            if (!root.TryGetProperty("timestamp", out var tsProp)
                || !DateTimeOffset.TryParse(tsProp.GetString(), CultureInfo.InvariantCulture, DateTimeStyles.RoundtripKind, out var ts))
                return;

            var localTs = ts.ToLocalTime();
            var day = DayKey(localTs);
            int hour = localTs.Hour;
            var pricing = ModelPricing.ForModel(currentModel);
            var cost = pricing.CostUsd(dIn, dCached, dOut, effectiveTotal);
            var listCost = pricing.UncachedListCostUsd(dIn, dOut, effectiveTotal);

            if (!buckets.TryGetValue(day, out var bucket))
            {
                bucket = DailyTokenStat.Empty(day);
                buckets[day] = bucket;
            }
            bucket.InputTokens += dIn;
            bucket.CachedInputTokens += dCached;
            bucket.OutputTokens += dOut;
            bucket.TotalTokens += effectiveTotal;
            bucket.EstimatedCostUsd += cost;
            bucket.UncachedListCostUsd += listCost;

            if (!modelsByDay.TryGetValue(day, out var dayModels))
            {
                dayModels = new Dictionary<string, ModelTokenStat>(StringComparer.Ordinal);
                modelsByDay[day] = dayModels;
            }
            if (!dayModels.TryGetValue(currentModel, out var mBucket))
            {
                mBucket = new ModelTokenStat { Model = currentModel };
                dayModels[currentModel] = mBucket;
            }
            mBucket.TotalTokens += effectiveTotal;
            mBucket.EstimatedCostUsd += cost;

            if (!hourlyByDay.TryGetValue(day, out var dayHours))
            {
                dayHours = new Dictionary<int, HourlyTokenStat>();
                hourlyByDay[day] = dayHours;
            }
            if (!dayHours.TryGetValue(hour, out var hBucket))
            {
                hBucket = new HourlyTokenStat { Hour = hour };
                dayHours[hour] = hBucket;
            }
            hBucket.TotalTokens += effectiveTotal;
            hBucket.EstimatedCostUsd += cost;
        }
        catch { }
    }

    private static long ReadInt64(JsonElement obj, string name)
    {
        if (!obj.TryGetProperty(name, out var prop)) return 0;
        if (prop.ValueKind == JsonValueKind.Number && prop.TryGetInt64(out var n)) return n;
        if (prop.ValueKind == JsonValueKind.String && long.TryParse(prop.GetString(), out var s)) return s;
        return 0;
    }

    private static CacheStore LoadCache(string path)
    {
        try
        {
            if (File.Exists(path))
            {
                var store = JsonSerializer.Deserialize<CacheStore>(File.ReadAllText(path));
                if (store is not null && store.SchemaVersion == 4) return store;
            }
        }
        catch { }
        return new CacheStore();
    }

    private static void SaveCache(CacheStore store, string path)
    {
        try
        {
            var dir = Path.GetDirectoryName(path);
            if (!string.IsNullOrEmpty(dir)) Directory.CreateDirectory(dir);
            var tmp = path + ".tmp";
            File.WriteAllText(tmp, JsonSerializer.Serialize(store));
            File.Move(tmp, path, overwrite: true);
        }
        catch { }
    }
}
