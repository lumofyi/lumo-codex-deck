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

    public long UncachedInputTokens => Math.Max(0, InputTokens - CachedInputTokens);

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

public sealed record TokenUsageSummary(
    List<DailyTokenStat> Days,
    List<ModelTokenStat> Models7d,
    List<ModelTokenStat> ModelsMonth,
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
}

/// <summary>
/// 高性能本地 %USERPROFILE%\.codex\sessions Token 用量统计器（增量字节偏移续读 + 行首 256 字节过滤 + 持久化缓存）。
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
        public TokenTuple? PrevTotal { get; set; }
        public Dictionary<string, DailyTokenStat> Daily { get; set; } = new();
        public Dictionary<string, Dictionary<string, ModelTokenStat>> ModelsByDay { get; set; } = new();
    }

    private sealed class CacheStore
    {
        public int SchemaVersion { get; set; } = 3;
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
        var models7dMap = new Dictionary<string, ModelTokenStat>(StringComparer.Ordinal);
        var modelsMonthMap = new Dictionary<string, ModelTokenStat>(StringComparer.Ordinal);

        foreach (var path in activePaths)
        {
            if (!store.Files.TryGetValue(path, out var rec)) continue;
            foreach (var (day, stat) in rec.Daily)
            {
                if (!targetSet.Contains(day)) continue;
                var bucket = merged[day];
                bucket.InputTokens += stat.InputTokens;
                bucket.CachedInputTokens += stat.CachedInputTokens;
                bucket.OutputTokens += stat.OutputTokens;
                bucket.TotalTokens += stat.TotalTokens;
                bucket.EstimatedCostUsd += stat.EstimatedCostUsd;
            }
            foreach (var (day, dayModels) in rec.ModelsByDay)
            {
                if (!targetSet.Contains(day)) continue;
                var in7d = keys7Set.Contains(day);
                var inMonth = day.StartsWith(monthPrefix, StringComparison.Ordinal);
                if (!in7d && !inMonth) continue;
                foreach (var (modelName, mStat) in dayModels)
                {
                    if (in7d)
                    {
                        if (!models7dMap.TryGetValue(modelName, out var cur))
                            models7dMap[modelName] = cur = new ModelTokenStat { Model = modelName };
                        cur.TotalTokens += mStat.TotalTokens;
                        cur.EstimatedCostUsd += mStat.EstimatedCostUsd;
                    }
                    if (inMonth)
                    {
                        if (!modelsMonthMap.TryGetValue(modelName, out var cur))
                            modelsMonthMap[modelName] = cur = new ModelTokenStat { Model = modelName };
                        cur.TotalTokens += mStat.TotalTokens;
                        cur.EstimatedCostUsd += mStat.EstimatedCostUsd;
                    }
                }
            }
        }

        return new TokenUsageSummary(
            targetKeys.Select(k => merged[k]).ToList(),
            models7dMap.Values.OrderByDescending(m => m.EstimatedCostUsd).ToList(),
            modelsMonthMap.Values.OrderByDescending(m => m.EstimatedCostUsd).ToList(),
            reference
        );
    }

    private static CachedFileRecord ParseFileIncremental(string path, long creationTicks, CachedFileRecord? existing)
    {
        var currentModel = existing?.LastModel ?? "default";
        var prevTotal = existing?.PrevTotal;
        var buckets = existing is not null
            ? existing.Daily.ToDictionary(kv => kv.Key, kv => new DailyTokenStat
            {
                DayKey = kv.Value.DayKey,
                InputTokens = kv.Value.InputTokens,
                CachedInputTokens = kv.Value.CachedInputTokens,
                OutputTokens = kv.Value.OutputTokens,
                TotalTokens = kv.Value.TotalTokens,
                EstimatedCostUsd = kv.Value.EstimatedCostUsd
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
        var safeOffset = existing?.Offset ?? 0;

        try
        {
            using var fs = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite, 256 * 1024);
            if (safeOffset > 0 && safeOffset <= fs.Length)
                fs.Seek(safeOffset, SeekOrigin.Begin);
            else
            {
                safeOffset = 0;
                currentModel = "default";
                prevTotal = null;
                buckets.Clear();
                modelsByDay.Clear();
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
                            ProcessLine(buf.AsSpan(start, segLen), ref currentModel, ref prevTotal, buckets, modelsByDay);
                        }
                        else if (lineBuf.Length + segLen <= MaxTrackedLineBytes)
                        {
                            lineBuf.Write(buf, start, segLen);
                            ProcessLine(lineBuf.GetBuffer().AsSpan(0, (int)lineBuf.Length), ref currentModel, ref prevTotal, buckets, modelsByDay);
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
            PrevTotal = prevTotal,
            Daily = buckets,
            ModelsByDay = modelsByDay
        };
    }

    private static void ProcessLine(
        ReadOnlySpan<byte> line,
        ref string currentModel,
        ref TokenTuple? prevTotal,
        Dictionary<string, DailyTokenStat> buckets,
        Dictionary<string, Dictionary<string, ModelTokenStat>> modelsByDay)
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
                if (root.TryGetProperty("payload", out var ctxPayload)
                    && ctxPayload.TryGetProperty("model", out var mProp))
                {
                    var m = mProp.GetString();
                    if (!string.IsNullOrEmpty(m)) currentModel = m;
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

            var day = DayKey(ts);
            var pricing = ModelPricing.ForModel(currentModel);
            var cost = pricing.CostUsd(dIn, dCached, dOut, effectiveTotal);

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
                if (store is not null && store.SchemaVersion == 3) return store;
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
