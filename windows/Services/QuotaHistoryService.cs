using System.Collections.Concurrent;
using System.Globalization;
using System.Text;
using System.Text.Json;

namespace CodexDeck.Services;

public sealed record QuotaSamplePoint(
    double Timestamp,
    int? FiveHourRemaining,
    int? WeeklyRemaining,
    string? AccountKey,
    double? FiveHourResetsAt = null,
    double? WeeklyResetsAt = null
);

public sealed record QuotaChartPoint(
    double Timestamp,
    int Remaining,
    bool IsResetPeak,
    bool IsLowest
);

public enum QuotaResetSource
{
    Observed,
    ScheduledWindow,
    TiboGlobal
}

public sealed record QuotaResetJump(
    double Timestamp,
    int FromRemaining,
    int ToRemaining,
    QuotaResetSource Source = QuotaResetSource.Observed,
    double? ObservedAt = null
);

public enum QuotaWindowMetric { FiveHour, Weekly }
public enum QuotaTrendRange { Hours24, Days7 }

public sealed record QuotaTrendSeries(
    QuotaTrendRange Range,
    QuotaWindowMetric Metric,
    double StartAt,
    double EndAt,
    List<QuotaChartPoint> Points,
    List<QuotaResetJump> Resets,
    QuotaChartPoint? MinPoint,
    QuotaChartPoint? LatestPoint
)
{
    public bool IsEmpty => Points.Count == 0;

    /// 判断从上一数据点到当前数据点是否应绘制“先水平保持、再垂直拉满/落差”的直角阶跃：
    /// 1. 任何向上跃升（重置回满或切到高额度账号）：剩余额度不会缓慢斜坡上升，必须垂直拉满；
    /// 2. 长时间静默后突然大幅跌落（如切换回低额度账号）：同样水平保持再垂直落差，避免虚假斜坡。
    public bool ShouldStepBefore(QuotaChartPoint prev, QuotaChartPoint next)
    {
        if (next.IsResetPeak || next.Remaining > prev.Remaining)
            return true;
        double bucketSeconds = Range == QuotaTrendRange.Hours24 ? 10 * 60 : 90 * 60;
        double gap = next.Timestamp - prev.Timestamp;
        return gap >= bucketSeconds * 2.5 && prev.Remaining - next.Remaining >= 35;
    }

    public QuotaChartPoint? NearestPoint(double targetTs, double snapTolerance)
    {
        if (Points.Count == 0) return null;
        int nextIdx = Points.FindIndex(p => p.Timestamp >= targetTs);
        if (nextIdx > 0)
        {
            var prev = Points[nextIdx - 1];
            var next = Points[nextIdx];
            if (ShouldStepBefore(prev, next))
                return (next.Timestamp - targetTs) <= snapTolerance ? next : prev;
        }
        return Points.OrderBy(p => Math.Abs(p.Timestamp - targetTs)).FirstOrDefault();
    }
}

/// <summary>
/// 额度历史持久化 + 本地 sessions rate_limits 增量扫描 + 抗并发抖动趋势曲线构建器（与 macOS 同算法同口径）。
/// </summary>
public static class QuotaHistoryService
{
    private sealed class PersistedHistory
    {
        public int SchemaVersion { get; set; } = 1;
        public List<QuotaSamplePoint> Samples { get; set; } = new();
    }

    private sealed class SessionRateCacheRecord
    {
        public long CreationTicks { get; set; }
        public long Offset { get; set; }
        public string? AccountKey { get; set; }
        public List<QuotaSamplePoint> Samples { get; set; } = new();
    }

    private sealed class SessionRateCacheStore
    {
        public int SchemaVersion { get; set; } = 3;
        public Dictionary<string, SessionRateCacheRecord> Files { get; set; } = new(StringComparer.OrdinalIgnoreCase);
    }

    private static readonly object StoreLock = new();
    private const double RetentionSeconds = 14 * 86400;
    private static readonly byte[] TokenNeedle = Encoding.UTF8.GetBytes("\"token_count\"");
    private static readonly byte[] RateNeedle = Encoding.UTF8.GetBytes("\"rate_limits\"");
    private static readonly byte[] NullNeedle1 = Encoding.UTF8.GetBytes("\"rate_limits\":null");
    private static readonly byte[] NullNeedle2 = Encoding.UTF8.GetBytes("\"rate_limits\": null");

    public static string DefaultHistoryPath => Path.Combine(SettingsStore.DataDirectory, "quota-history.json");
    public static string DefaultSessionCachePath => Path.Combine(SettingsStore.DataDirectory, "quota-session-cache.json");

    public static void RecordAppSnapshot(List<AccountInfo> accounts, DateTimeOffset? now = null, string? historyPath = null)
    {
        var eligible = accounts.Where(a => !a.NeedsRelogin && (a.FiveHourRemaining is not null || a.WeeklyRemaining is not null)).ToList();
        if (eligible.Count == 0) return;

        var ts = (now ?? DateTimeOffset.UtcNow).ToUnixTimeSeconds();
        var path = historyPath ?? DefaultHistoryPath;

        lock (StoreLock)
        {
            var store = LoadPersisted(path);
            var cutoff = ts - RetentionSeconds;
            store.Samples.RemoveAll(s => s.Timestamp < cutoff);

            bool changed = false;
            foreach (var acc in eligible)
            {
                var sample = new QuotaSamplePoint(
                    ts,
                    acc.FiveHourRemaining,
                    acc.WeeklyRemaining,
                    acc.UniqueId,
                    acc.FiveHourResetsAt,
                    acc.WeeklyResetsAt);

                var last = store.Samples.LastOrDefault(s => s.AccountKey == sample.AccountKey);
                if (last is not null
                    && last.FiveHourRemaining == sample.FiveHourRemaining
                    && last.WeeklyRemaining == sample.WeeklyRemaining
                    && (last.FiveHourResetsAt is not null || sample.FiveHourResetsAt is null)
                    && (last.WeeklyResetsAt is not null || sample.WeeklyResetsAt is null)
                    && Math.Abs(sample.Timestamp - last.Timestamp) < 240)
                {
                    continue;
                }
                store.Samples.Add(sample);
                changed = true;
            }

            if (!changed) return;
            if (store.Samples.Count > 25000)
                store.Samples = store.Samples.Skip(store.Samples.Count - 25000).ToList();
            SaveJson(store, path);
        }
    }

    public static List<QuotaSamplePoint> LoadMergedSamples(
        DateTimeOffset? now = null,
        string? historyPath = null,
        IEnumerable<string>? sessionRoots = null,
        string? sessionCachePath = null)
    {
        var reference = now ?? DateTimeOffset.UtcNow;
        var nowTs = reference.ToUnixTimeSeconds();
        var cutoffTs = nowTs - 7.5 * 86400;

        List<QuotaSamplePoint> appSamples;
        lock (StoreLock)
        {
            appSamples = LoadPersisted(historyPath ?? DefaultHistoryPath)
                .Samples
                .Where(s => s.Timestamp >= cutoffTs && s.Timestamp <= nowTs + 60)
                .ToList();
        }

        var sessionSamples = LoadSessionRateLimits(
            DateTimeOffset.FromUnixTimeSeconds((long)cutoffTs).UtcDateTime,
            sessionRoots ?? TokenStatsService.DefaultSessionRoots(),
            sessionCachePath ?? DefaultSessionCachePath
        ).Where(s => s.Timestamp >= cutoffTs && s.Timestamp <= nowTs + 60);

        return appSamples.Concat(sessionSamples).OrderBy(s => s.Timestamp).ToList();
    }

    public static List<QuotaWindowMetric> AvailableMetrics(
        List<QuotaSamplePoint> samples,
        QuotaTrendRange range,
        DateTimeOffset? now = null,
        string? accountKey = null)
    {
        var duration = range == QuotaTrendRange.Hours24 ? 24 * 3600.0 : 7 * 86400.0;
        var startAt = (now ?? DateTimeOffset.UtcNow).ToUnixTimeSeconds() - duration;
        bool has5h = false, hasWeek = false;
        foreach (var s in samples)
        {
            if (s.Timestamp < startAt) continue;
            if (!string.IsNullOrEmpty(accountKey) && !string.Equals(s.AccountKey, accountKey, StringComparison.Ordinal))
                continue;
            if (s.FiveHourRemaining is not null) has5h = true;
            if (s.WeeklyRemaining is not null) hasWeek = true;
            if (has5h && hasWeek) break;
        }
        var res = new List<QuotaWindowMetric>();
        if (has5h) res.Add(QuotaWindowMetric.FiveHour);
        if (hasWeek) res.Add(QuotaWindowMetric.Weekly);
        return res;
    }

    /// <summary>
    /// 检测当前桌面端 Codex 实际正在运行的账号标识（需存在比 auth.json 更新晚 ≥15 秒的近期桌面会话）。
    /// </summary>
    public static string? DetectLiveDesktopAccountKey(
        DateTimeOffset? now = null,
        string? authFilePath = null,
        IEnumerable<string>? sessionRoots = null,
        double maxSessionAgeSeconds = 6 * 3600)
    {
        var refNow = (now ?? DateTimeOffset.UtcNow).UtcDateTime;
        var authPath = authFilePath ?? Path.Combine(
            Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), ".codex", "auth.json");
        DateTime authMtime = File.Exists(authPath) ? File.GetLastWriteTimeUtc(authPath) : DateTime.MinValue;
        var cutoff = refNow.AddSeconds(-maxSessionAgeSeconds);
        if (authMtime != DateTime.MinValue && authMtime.AddSeconds(15) > cutoff)
            cutoff = authMtime.AddSeconds(15);

        var candidates = new List<(string Path, DateTime Mtime)>();
        foreach (var root in sessionRoots ?? TokenStatsService.DefaultSessionRoots())
        {
            if (!Directory.Exists(root)) continue;
            IEnumerable<string> files;
            try { files = Directory.EnumerateFiles(root, "*.jsonl", SearchOption.AllDirectories); }
            catch { continue; }
            foreach (var f in files)
            {
                try
                {
                    var mt = File.GetLastWriteTimeUtc(f);
                    if (mt > cutoff) candidates.Add((f, mt));
                }
                catch { }
            }
        }
        if (candidates.Count == 0) return null;
        candidates.Sort((a, b) => b.Mtime.CompareTo(a.Mtime));

        foreach (var item in candidates.Take(8))
        {
            try
            {
                using var fs = new FileStream(item.Path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite);
                var headBuf = new byte[64 * 1024];
                int n = fs.Read(headBuf, 0, headBuf.Length);
                if (n <= 0) continue;
                int nl = Array.IndexOf(headBuf, (byte)'\n', 0, n);
                using var doc = JsonDocument.Parse(headBuf.AsMemory(0, nl > 0 ? nl : n));
                if (!doc.RootElement.TryGetProperty("payload", out var payload) || payload.ValueKind != JsonValueKind.Object) continue;
                var uid = payload.TryGetProperty("creator_user_id", out var u) && u.ValueKind == JsonValueKind.String ? u.GetString() : null;
                var aid = payload.TryGetProperty("creator_account_id", out var a) && a.ValueKind == JsonValueKind.String ? a.GetString() : null;
                if (string.IsNullOrEmpty(uid) || string.IsNullOrEmpty(aid)) continue;
                var orig = payload.TryGetProperty("originator", out var o) && o.ValueKind == JsonValueKind.String ? (o.GetString() ?? "") : "";
                if (string.IsNullOrEmpty(orig) || orig.Contains("desktop", StringComparison.OrdinalIgnoreCase))
                    return $"{uid}::{aid}";
            }
            catch { }
        }
        return null;
    }

    public static QuotaTrendSeries BuildSeries(
        List<QuotaSamplePoint> samples,
        QuotaTrendRange range,
        QuotaWindowMetric metric,
        DateTimeOffset? now = null,
        IEnumerable<double>? knownResetTimestamps = null,
        string? accountKey = null)
    {
        var endAt = (double)(now ?? DateTimeOffset.UtcNow).ToUnixTimeSeconds();
        var duration = range == QuotaTrendRange.Hours24 ? 24 * 3600.0 : 7 * 86400.0;
        var bucketWidth = range == QuotaTrendRange.Hours24 ? 10 * 60.0 : 90 * 60.0;
        var startAt = endAt - duration;

        var raw = new List<(double Ts, int Rem, double? ResetsAt, string? AccountKey)>();
        foreach (var s in samples)
        {
            if (s.Timestamp < startAt || s.Timestamp > endAt + 60) continue;
            if (!string.IsNullOrEmpty(accountKey) && !string.Equals(s.AccountKey, accountKey, StringComparison.Ordinal))
                continue;
            var v = metric == QuotaWindowMetric.FiveHour ? s.FiveHourRemaining : s.WeeklyRemaining;
            var rAt = metric == QuotaWindowMetric.FiveHour ? s.FiveHourResetsAt : s.WeeklyResetsAt;
            if (v is int rem)
                raw.Add((Math.Min(s.Timestamp, endAt), Math.Clamp(rem, 0, 100), rAt, s.AccountKey));
        }
        raw.Sort((a, b) => a.Ts.CompareTo(b.Ts));

        if (raw.Count == 0)
            return new QuotaTrendSeries(range, metric, startAt, endAt, new(), new(), null, null);

        var sortedKnownResets = knownResetTimestamps is null
            ? new List<double>()
            : knownResetTimestamps.OrderBy(t => t).ToList();

        (double Ts, int PeakRem, QuotaResetSource Source, double? ObservedAt) CalibrateJump(
            double prevPointTs,
            (double Ts, int Rem, double? ResetsAt, string? AccountKey) observedItem)
        {
            double observedTs = observedItem.Ts;
            int highRem = observedItem.Rem;
            if (highRem < 85) return (observedTs, highRem, QuotaResetSource.Observed, null);

            double gapStart = prevPointTs;
            for (int i = raw.Count - 1; i >= 0; i--)
            {
                if (raw[i].Ts < observedTs && raw[i].Rem <= highRem - 20)
                {
                    gapStart = Math.Max(prevPointTs, raw[i].Ts);
                    break;
                }
            }
            if (observedTs - gapStart < 3 * 60)
                return (observedTs, highRem, QuotaResetSource.Observed, null);

            double windowLow = gapStart - 120;
            double windowHigh = observedTs - 60;
            if (windowHigh <= windowLow)
                return (observedTs, highRem, QuotaResetSource.Observed, null);

            var candidates = new List<(double Ts, QuotaResetSource Source)>();

            // 1. 休眠前官方返回的周期重置时间 resets_at
            for (int i = raw.Count - 1; i >= 0; i--)
            {
                var r = raw[i];
                if (r.Ts >= observedTs) continue;
                if (r.Ts < gapStart - 6 * 3600) break;
                if (r.Rem <= highRem - 20 && r.ResetsAt is double sched)
                {
                    if (sched > windowLow && sched < windowHigh)
                        candidates.Add((sched, QuotaResetSource.ScheduledWindow));
                    break;
                }
            }

            // 2. Tibo 官方确认的全员重置时间线
            foreach (var tiboTs in sortedKnownResets)
            {
                if (tiboTs > windowLow && tiboTs < windowHigh)
                    candidates.Add((tiboTs, QuotaResetSource.TiboGlobal));
            }

            // 3. 兜底：已在其他设备率先消耗部分新额度（rem < 100）时反推新周期起点
            if (candidates.Count == 0 && highRem < 100 && observedItem.ResetsAt is double nextReset)
            {
                double winSec = metric == QuotaWindowMetric.FiveHour ? 5 * 3600.0 : 7 * 86400.0;
                double inferredStart = nextReset - winSec;
                if (inferredStart > windowLow && inferredStart < windowHigh)
                    candidates.Add((inferredStart, QuotaResetSource.ScheduledWindow));
            }

            if (candidates.Count == 0)
                return (observedTs, highRem, QuotaResetSource.Observed, null);

            var earliest = candidates.OrderBy(c => c.Ts).First();
            double minAllowed = Math.Max(startAt, prevPointTs + 1);
            double clamped = Math.Max(minAllowed, Math.Min(earliest.Ts, observedTs - 1));
            if (clamped >= observedTs)
                return (observedTs, highRem, QuotaResetSource.Observed, null);

            return (clamped, Math.Max(highRem, 100), earliest.Source, observedTs);
        }

        var grouped = new SortedDictionary<int, List<(double Ts, int Rem, double? ResetsAt, string? AccountKey)>>();
        foreach (var item in raw)
        {
            int idx = (int)Math.Floor((item.Ts - startAt) / bucketWidth);
            if (!grouped.TryGetValue(idx, out var list))
                grouped[idx] = list = new();
            list.Add(item);
        }

        var clean = new List<(double Ts, int Rem, bool IsResetPeak, string? AccountKey)>();
        var resets = new List<QuotaResetJump>();
        double lastResetObservedTs = double.NegativeInfinity;
        int? recentResetFloor = null;

        foreach (var kv in grouped)
        {
            var items = kv.Value;
            int minVal = items.Min(x => x.Rem);
            int maxVal = items.Max(x => x.Rem);
            var firstItem = items[0];
            var lastItem = items[^1];

            if (recentResetFloor is int floorVal
                && lastItem.Ts - lastResetObservedTs < 35 * 60
                && maxVal >= floorVal - 12
                && minVal < floorVal - 25)
            {
                var pick = items.LastOrDefault(x => x.Rem >= floorVal - 15);
                if (pick.Ts > 0)
                {
                    clean.Add((pick.Ts, pick.Rem, false, pick.AccountKey));
                    continue;
                }
            }
            else if (lastItem.Ts - lastResetObservedTs >= 35 * 60)
            {
                recentResetFloor = null;
            }

            int minPos = items.FindIndex(x => x.Rem == minVal);
            int maxPos = items.FindLastIndex(x => x.Rem == maxVal);
            if (maxVal - minVal >= 20 && maxPos > minPos)
            {
                var lowItem = items[minPos];
                int lastLowPos = items.FindLastIndex(x => x.Rem <= minVal + 2 && x.Rem < maxVal - 15);
                if (lastLowPos < 0) lastLowPos = minPos;
                int stableHighPos = items.FindIndex(lastLowPos, x => x.Rem == maxVal);
                if (stableHighPos < 0) stableHighPos = maxPos;
                var highItem = items[stableHighPos];
                var prevVal = clean.Count > 0 ? clean[^1].Rem : lowItem.Rem;
                if (clean.Count == 0 || clean[^1].Rem != lowItem.Rem)
                    clean.Add((lowItem.Ts, lowItem.Rem, false, lowItem.AccountKey));
                double anchorPrevTs = clean.Count > 0 ? clean[^1].Ts : items[lastLowPos].Ts;
                bool isCrossAccount = !string.IsNullOrEmpty(lowItem.AccountKey)
                    && !string.IsNullOrEmpty(highItem.AccountKey)
                    && !string.Equals(lowItem.AccountKey, highItem.AccountKey, StringComparison.Ordinal);
                var isNewReset = !isCrossAccount && (highItem.Ts - lastResetObservedTs) > 45 * 60;
                if (isNewReset)
                {
                    var cal = CalibrateJump(anchorPrevTs, highItem);
                    clean.Add((cal.Ts, cal.PeakRem, true, highItem.AccountKey));
                    if (cal.ObservedAt is double obsTs && obsTs - cal.Ts >= 60)
                        clean.Add((obsTs, highItem.Rem, false, highItem.AccountKey));
                    resets.Add(new QuotaResetJump(cal.Ts, Math.Min(prevVal, lowItem.Rem), cal.PeakRem, cal.Source, cal.ObservedAt));
                    lastResetObservedTs = highItem.Ts;
                    recentResetFloor = cal.PeakRem;
                }
                else
                {
                    clean.Add((highItem.Ts, highItem.Rem, false, highItem.AccountKey));
                }
                continue;
            }

            if (clean.Count > 0 && maxVal - clean[^1].Rem >= 20)
            {
                var highItem = items.First(x => x.Rem == maxVal);
                var prev = clean[^1];
                bool isCrossAccount = !string.IsNullOrEmpty(prev.AccountKey)
                    && !string.IsNullOrEmpty(highItem.AccountKey)
                    && !string.Equals(prev.AccountKey, highItem.AccountKey, StringComparison.Ordinal);
                var isNewReset = !isCrossAccount && (highItem.Ts - lastResetObservedTs) > 45 * 60;
                if (isNewReset)
                {
                    var cal = CalibrateJump(prev.Ts, highItem);
                    clean.Add((cal.Ts, cal.PeakRem, true, highItem.AccountKey));
                    if (cal.ObservedAt is double obsTs && obsTs - cal.Ts >= 60)
                        clean.Add((obsTs, highItem.Rem, false, highItem.AccountKey));
                    resets.Add(new QuotaResetJump(cal.Ts, prev.Rem, cal.PeakRem, cal.Source, cal.ObservedAt));
                    lastResetObservedTs = highItem.Ts;
                    recentResetFloor = cal.PeakRem;
                }
                else
                {
                    clean.Add((highItem.Ts, highItem.Rem, false, highItem.AccountKey));
                }
                continue;
            }

            var chosen = items.Last(x => x.Rem == minVal);
            clean.Add((chosen.Ts, chosen.Rem, false, chosen.AccountKey));
        }

        int globalMin = clean.Min(p => p.Rem);
        bool markedLow = false;
        var chartPoints = new List<QuotaChartPoint>(clean.Count);
        foreach (var p in clean)
        {
            bool isLow = false;
            if (!markedLow && p.Rem == globalMin)
            {
                markedLow = true;
                isLow = true;
            }
            chartPoints.Add(new QuotaChartPoint(p.Ts, p.Rem, p.IsResetPeak, isLow));
        }

        return new QuotaTrendSeries(
            range, metric, startAt, endAt, chartPoints, resets,
            chartPoints.FirstOrDefault(p => p.IsLowest),
            chartPoints[^1]
        );
    }

    private static List<QuotaSamplePoint> LoadSessionRateLimits(DateTime cutoffUtc, IEnumerable<string> roots, string cachePath)
    {
        SessionRateCacheStore store;
        lock (StoreLock) { store = LoadSessionCache(cachePath); }

        var active = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        var work = new List<(string Path, long CreationTicks, SessionRateCacheRecord? Existing)>();

        foreach (var root in roots)
        {
            if (!Directory.Exists(root)) continue;
            IEnumerable<string> files;
            try { files = Directory.EnumerateFiles(root, "*.jsonl", SearchOption.AllDirectories); }
            catch { continue; }

            foreach (var file in files)
            {
                FileInfo fi;
                try { fi = new FileInfo(file); } catch { continue; }
                if (!fi.Exists || fi.LastWriteTimeUtc < cutoffUtc) continue;
                active.Add(file);

                var cTicks = fi.CreationTimeUtc.Ticks;
                var size = fi.Length;
                if (store.Files.TryGetValue(file, out var cached) && cached.CreationTicks == cTicks && cached.Offset == size)
                    continue;

                var reusable = store.Files.TryGetValue(file, out var prev) && prev.CreationTicks == cTicks && prev.Offset > 0 && prev.Offset < size
                    ? prev : null;
                work.Add((file, cTicks, reusable));
            }
        }

        bool dirty = false;
        if (work.Count > 0)
        {
            dirty = true;
            var bag = new ConcurrentDictionary<string, SessionRateCacheRecord>(StringComparer.OrdinalIgnoreCase);
            Parallel.ForEach(work, new ParallelOptions { MaxDegreeOfParallelism = 4 }, item =>
            {
                bag[item.Path] = ParseFileIncremental(item.Path, item.CreationTicks, item.Existing);
            });
            foreach (var kv in bag) store.Files[kv.Key] = kv.Value;
        }

        var stale = store.Files.Keys.Where(k => !active.Contains(k)).ToList();
        if (stale.Count > 0)
        {
            foreach (var k in stale) store.Files.Remove(k);
            dirty = true;
        }

        if (dirty)
        {
            lock (StoreLock) { SaveJson(store, cachePath); }
        }

        var result = new List<QuotaSamplePoint>();
        foreach (var path in active)
        {
            if (store.Files.TryGetValue(path, out var rec))
                result.AddRange(rec.Samples);
        }
        return result;
    }

    private static SessionRateCacheRecord ParseFileIncremental(string path, long creationTicks, SessionRateCacheRecord? existing)
    {
        var samples = existing is not null ? new List<QuotaSamplePoint>(existing.Samples) : new List<QuotaSamplePoint>();
        long safeOffset = existing?.Offset ?? 0;
        string? sessionAccountKey = existing?.AccountKey;

        try
        {
            using var fs = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite, 256 * 1024);
            if (safeOffset == 0 || string.IsNullOrEmpty(sessionAccountKey))
            {
                fs.Seek(0, SeekOrigin.Begin);
                sessionAccountKey = ReadSessionAccountKey(fs) ?? sessionAccountKey;
            }
            if (safeOffset > 0 && safeOffset <= fs.Length)
                fs.Seek(safeOffset, SeekOrigin.Begin);
            else
            {
                fs.Seek(0, SeekOrigin.Begin);
                safeOffset = 0;
                samples.Clear();
            }

            var buf = new byte[256 * 1024];
            var lineBuf = new MemoryStream(4096);
            long lineBytes = 0;
            bool oversized = false;
            const int MaxTracked = 16 * 1024;
            int read;

            while ((read = fs.Read(buf, 0, buf.Length)) > 0)
            {
                int start = 0;
                for (int i = 0; i < read; i++)
                {
                    if (buf[i] != (byte)'\n') continue;
                    int segLen = i - start + 1;
                    lineBytes += segLen;
                    safeOffset += lineBytes;

                    if (!oversized)
                    {
                        if (lineBuf.Length == 0 && segLen <= MaxTracked)
                        {
                            ProcessLine(buf.AsSpan(start, segLen), sessionAccountKey, samples);
                        }
                        else if (lineBuf.Length + segLen <= MaxTracked)
                        {
                            lineBuf.Write(buf, start, segLen);
                            ProcessLine(lineBuf.GetBuffer().AsSpan(0, (int)lineBuf.Length), sessionAccountKey, samples);
                        }
                    }

                    lineBytes = 0;
                    oversized = false;
                    if (lineBuf.Length > 0) lineBuf.SetLength(0);
                    start = i + 1;
                }
                if (start < read)
                {
                    int rem = read - start;
                    lineBytes += rem;
                    if (!oversized)
                    {
                        if (lineBuf.Length + rem <= MaxTracked)
                            lineBuf.Write(buf, start, rem);
                        else
                            oversized = true;
                    }
                }
            }
        }
        catch { }

        return new SessionRateCacheRecord { CreationTicks = creationTicks, Offset = safeOffset, AccountKey = sessionAccountKey, Samples = samples };
    }

    private static string? ReadSessionAccountKey(FileStream fs)
    {
        try
        {
            var headBuf = new byte[64 * 1024];
            int n = fs.Read(headBuf, 0, headBuf.Length);
            if (n <= 0) return null;
            int nl = Array.IndexOf(headBuf, (byte)'\n', 0, n);
            int len = nl > 0 ? nl : n;
            using var doc = JsonDocument.Parse(headBuf.AsMemory(0, len));
            if (doc.RootElement.TryGetProperty("payload", out var payload) && payload.ValueKind == JsonValueKind.Object)
            {
                var uid = payload.TryGetProperty("creator_user_id", out var u) && u.ValueKind == JsonValueKind.String ? u.GetString() : null;
                var aid = payload.TryGetProperty("creator_account_id", out var a) && a.ValueKind == JsonValueKind.String ? a.GetString() : null;
                if (!string.IsNullOrEmpty(uid) && !string.IsNullOrEmpty(aid))
                    return $"{uid}::{aid}";
            }
        }
        catch { }
        return null;
    }

    private static void ProcessLine(ReadOnlySpan<byte> line, string? sessionAccountKey, List<QuotaSamplePoint> samples)
    {
        var head = line.Length > 256 ? line[..256] : line;
        if (head.IndexOf(TokenNeedle) < 0) return;
        if (line.IndexOf(RateNeedle) < 0) return;
        if (line.IndexOf(NullNeedle1) >= 0 || line.IndexOf(NullNeedle2) >= 0) return;

        try
        {
            using var doc = JsonDocument.Parse(line.ToArray());
            var root = doc.RootElement;
            if (!root.TryGetProperty("payload", out var payload)
                || !payload.TryGetProperty("rate_limits", out var rl) || rl.ValueKind != JsonValueKind.Object
                || !root.TryGetProperty("timestamp", out var tsProp)
                || !DateTimeOffset.TryParse(tsProp.GetString(), CultureInfo.InvariantCulture, DateTimeStyles.RoundtripKind, out var dt))
                return;

            int? fiveH = null, weekly = null;
            double? fiveHResets = null, weeklyResets = null;
            foreach (var key in new[] { "primary", "secondary" })
            {
                if (!rl.TryGetProperty(key, out var win) || win.ValueKind != JsonValueKind.Object) continue;
                if (!win.TryGetProperty("used_percent", out var up) || up.ValueKind != JsonValueKind.Number) continue;
                int rem = Math.Clamp((int)Math.Round(100.0 - up.GetDouble()), 0, 100);
                int mins = win.TryGetProperty("window_minutes", out var wm) && wm.ValueKind == JsonValueKind.Number
                    ? wm.GetInt32()
                    : (key == "secondary" ? 10080 : 300);
                double? resetAt = win.TryGetProperty("resets_at", out var ra) && ra.ValueKind == JsonValueKind.Number && ra.GetDouble() > 0
                    ? ra.GetDouble()
                    : null;
                if (mins >= 1440)
                {
                    weekly = rem;
                    if (resetAt is not null) weeklyResets = resetAt;
                }
                else
                {
                    fiveH = rem;
                    if (resetAt is not null) fiveHResets = resetAt;
                }
            }
            if (fiveH is null && weekly is null) return;

            double ts = dt.ToUnixTimeSeconds();
            if (samples.Count > 0)
            {
                var last = samples[^1];
                if (last.FiveHourRemaining == fiveH
                    && last.WeeklyRemaining == weekly
                    && (last.FiveHourResetsAt is not null || fiveHResets is null)
                    && (last.WeeklyResetsAt is not null || weeklyResets is null)
                    && Math.Abs(ts - last.Timestamp) < 300)
                    return;
            }
            samples.Add(new QuotaSamplePoint(ts, fiveH, weekly, sessionAccountKey, fiveHResets, weeklyResets));
        }
        catch { }
    }

    private static PersistedHistory LoadPersisted(string path)
    {
        try
        {
            if (File.Exists(path))
            {
                var v = JsonSerializer.Deserialize<PersistedHistory>(File.ReadAllText(path));
                if (v is not null && v.SchemaVersion == 1) return v;
            }
        }
        catch { }
        return new PersistedHistory();
    }

    private static SessionRateCacheStore LoadSessionCache(string path)
    {
        try
        {
            if (File.Exists(path))
            {
                var v = JsonSerializer.Deserialize<SessionRateCacheStore>(File.ReadAllText(path));
                if (v is not null && v.SchemaVersion == 3) return v;
            }
        }
        catch { }
        return new SessionRateCacheStore();
    }

    private static void SaveJson<T>(T value, string path)
    {
        try
        {
            var dir = Path.GetDirectoryName(path);
            if (!string.IsNullOrEmpty(dir)) Directory.CreateDirectory(dir);
            var tmp = path + ".tmp";
            File.WriteAllText(tmp, JsonSerializer.Serialize(value));
            File.Move(tmp, path, overwrite: true);
        }
        catch { }
    }
}
