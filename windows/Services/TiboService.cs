using System.Globalization;
using System.Text.Json;
using System.Text.RegularExpressions;

namespace CodexDeck.Services;

public sealed record TiboResetEvent(string Id, DateTimeOffset Date, string? UrlString, string Summary);

public sealed record TiboStatus(
    string Answer,
    int? Probability24,
    int? Probability48,
    bool PromiseActive,
    string? PromiseQuote,
    string? PromiseUrl,
    bool TeaseActive,
    string? TeaseQuote,
    string? TeaseUrl,
    string? LastResetId,
    DateTimeOffset? LastResetAt,
    string? LastResetText,
    string? LastResetUrl,
    string? WindowLabel,
    DateTimeOffset? WindowEnd,
    DateTimeOffset? WindowTargetAt
)
{
    public bool IsPromised => PromiseActive || Answer == "promised";
}

public sealed record TiboFetchResult(TiboStatus Status, List<TiboResetEvent> History, string? Warning);

public static class TiboService
{
    public const string NotifyUrl = "https://tiboreset.com/wp-content/uploads/tiboreset/v1/notify.json";
    public const string ForecastUrl = "https://codex-reset.com/api/forecast";
    public const string TimelineUrl = "https://codex-reset.com/api/timeline";

    private static readonly HttpClient Http = CreateClient();
    private static readonly object TranslationLock = new();
    private static Dictionary<string, string>? _translations;

    private static HttpClient CreateClient()
    {
        var c = new HttpClient { Timeout = TimeSpan.FromSeconds(15) };
        c.DefaultRequestHeaders.UserAgent.ParseAdd($"LumoCodexDeck/{UpdateService.CurrentVersion} (Windows)");
        c.DefaultRequestHeaders.Accept.ParseAdd("application/json");
        return c;
    }

    private static string TranslationCachePath => Path.Combine(SettingsStore.DataDirectory, "tibo-translations.json");

    public static string CleanQuote(string? text)
    {
        if (string.IsNullOrWhiteSpace(text)) return "";
        var withoutLinks = Regex.Replace(text, @"https?://\S+", "");
        return Regex.Replace(withoutLinks, @"\s+", " ").Trim();
    }

    public static string ActiveQuote(TiboStatus status)
    {
        if (status.IsPromised) return CleanQuote(status.PromiseQuote);
        if (status.TeaseActive) return CleanQuote(status.TeaseQuote);
        return "";
    }

    public static string? ActiveQuoteUrl(TiboStatus status) =>
        status.IsPromised ? status.PromiseUrl : (status.TeaseActive ? status.TeaseUrl : null);

    public static bool ContainsMostlyChinese(string text)
    {
        if (string.IsNullOrWhiteSpace(text)) return false;
        int total = 0, cjk = 0;
        foreach (var ch in text)
        {
            if (char.IsWhiteSpace(ch)) continue;
            total++;
            if (ch >= '\u4E00' && ch <= '\u9FFF') cjk++;
        }
        return total > 0 && (double)cjk / total >= 0.3;
    }

    public static string DeadlineDescription(DateTimeOffset deadline, DateTimeOffset? now = null)
    {
        var reference = now ?? DateTimeOffset.Now;
        if (deadline <= reference) return "已到预告窗口，等待生效";
        return $"{AppFormat.Countdown(deadline.ToUnixTimeSeconds(), reference)}到点";
    }

    public static string FallbackChineseSummary(TiboStatus status, string rawQuote)
    {
        if (ContainsMostlyChinese(rawQuote)) return rawQuote;
        if (status.IsPromised)
        {
            var deadline = status.WindowTargetAt ?? status.WindowEnd;
            if (deadline is not null)
                return $"Tibo 已预告下一次全员重置，预计 {AppFormat.ShortResetDate(deadline.Value.ToUnixTimeSeconds())} 前到账。";
            return "Tibo 已发布下一次全员重置预告，请留意到账时间。";
        }
        if (status.TeaseActive)
            return "Tibo 发布了疑似全员重置信号，可点击查看原文。";
        return rawQuote;
    }

    public static string PolishChineseTranslation(string translated)
    {
        var result = translated;
        var replacements = new (string Old, string New)[]
        {
            ("主要是传播。", "大部分账号已同步生效。"),
            ("主要是传播", "大部分账号已同步生效"),
            ("主要传播", "大部分账号已同步生效"),
            ("大部分已传播", "大部分账号已同步生效"),
            ("已传播", "已同步生效"),
            ("着陆。", "到账。"),
            ("着陆", "到账"),
            ("落地", "到账"),
            ("第二次重置", "第二波全员重置"),
            ("（太平洋标准时间）", "（太平洋时间）"),
            ("享受假期。", "祝假期愉快。"),
            ("享受假期", "祝假期愉快"),
            ("再加上重置", "Plus 重置"),
            ("另外重置", "Plus 重置"),
            ("太平洋标准时间", "太平洋时间")
        };
        foreach (var (oldVal, newVal) in replacements)
            result = result.Replace(oldVal, newVal, StringComparison.Ordinal);
        return result.Trim();
    }

    public static async Task<TiboFetchResult> FetchAllAsync(CancellationToken ct = default)
    {
        var notifyJson = await Http.GetStringAsync(NotifyUrl, ct);
        using var notifyDoc = JsonDocument.Parse(notifyJson);
        var notify = notifyDoc.RootElement;

        var answer = GetString(notify, "answer") ?? "no";
        var promiseActive = GetBool(notify, "promise_active");
        var teaseActive = GetBool(notify, "tease_active");
        var needsWindow = promiseActive || answer == "promised" || teaseActive;

        var timelineTask = TryGetStringAsync(TimelineUrl, ct);
        var forecastTask = needsWindow ? TryGetStringAsync(ForecastUrl, ct) : Task.FromResult<(string?, string?)>((null, null));
        await Task.WhenAll(timelineTask, forecastTask);

        (string? label, DateTimeOffset? end, DateTimeOffset? target) window = (null, null, null);
        if (forecastTask.Result.Item1 is string fJson)
            window = ParseWindow(fJson);

        var status = new TiboStatus(
            Answer: answer,
            Probability24: GetInt(notify, "prob_24"),
            Probability48: GetInt(notify, "prob_48"),
            PromiseActive: promiseActive,
            PromiseQuote: GetString(notify, "promise_quote"),
            PromiseUrl: GetString(notify, "promise_url"),
            TeaseActive: teaseActive,
            TeaseQuote: GetString(notify, "tease_quote"),
            TeaseUrl: GetString(notify, "tease_url"),
            LastResetId: GetString(notify, "last_reset_id"),
            LastResetAt: ParseDate(GetString(notify, "last_reset_at")),
            LastResetText: GetString(notify, "last_reset_text"),
            LastResetUrl: GetString(notify, "last_reset_url"),
            WindowLabel: window.label,
            WindowEnd: window.end,
            WindowTargetAt: window.target
        );

        var history = new List<TiboResetEvent>();
        string? warning = null;
        if (timelineTask.Result.Item1 is string tJson)
            history = ParseHistory(tJson);
        else if (timelineTask.Result.Item2 is string err)
            warning = $"历史记录获取失败：{AppFormat.ShortMessage(err)}";

        if (history.Count == 0 && status.LastResetAt is DateTimeOffset lastAt)
        {
            history.Add(new TiboResetEvent(
                status.LastResetId ?? "last-reset",
                lastAt,
                status.LastResetUrl,
                CleanQuote(status.LastResetText)
            ));
        }

        return new TiboFetchResult(status, history, warning);
    }

    public static async Task<string?> TranslateToChineseAsync(string rawText, CancellationToken ct = default)
    {
        var key = CleanQuote(rawText);
        if (string.IsNullOrEmpty(key)) return null;
        if (ContainsMostlyChinese(key)) return key;

        if (TryGetCachedTranslation(key, out var cached)) return cached;

        try
        {
            var url = $"https://translate.googleapis.com/translate_a/single?client=gtx&sl=auto&tl=zh-CN&dt=t&q={Uri.EscapeDataString(key)}";
            var json = await Http.GetStringAsync(url, ct);
            using var doc = JsonDocument.Parse(json);
            if (doc.RootElement.ValueKind != JsonValueKind.Array || doc.RootElement.GetArrayLength() == 0) return null;
            var segments = doc.RootElement[0];
            if (segments.ValueKind != JsonValueKind.Array) return null;

            var parts = new List<string>();
            foreach (var seg in segments.EnumerateArray())
            {
                if (seg.ValueKind == JsonValueKind.Array && seg.GetArrayLength() > 0 && seg[0].ValueKind == JsonValueKind.String)
                    parts.Add(seg[0].GetString() ?? "");
            }
            var rawTranslated = string.Concat(parts).Trim();
            if (string.IsNullOrEmpty(rawTranslated)) return null;

            var polished = PolishChineseTranslation(rawTranslated);
            SaveCachedTranslation(key, polished);
            return polished;
        }
        catch
        {
            return null;
        }
    }

    public static (string? Label, DateTimeOffset? End, DateTimeOffset? Target) ParseWindow(string forecastJson)
    {
        try
        {
            using var doc = JsonDocument.Parse(forecastJson);
            if (!doc.RootElement.TryGetProperty("official_signal", out var signal) || signal.ValueKind != JsonValueKind.Object)
                return (null, null, null);
            if (!signal.TryGetProperty("window", out var w) || w.ValueKind != JsonValueKind.Object)
                return (null, null, null);
            return (GetString(w, "label"), ParseDate(GetString(w, "end_at")), ParseDate(GetString(w, "target_at")));
        }
        catch
        {
            return (null, null, null);
        }
    }

    public static List<TiboResetEvent> ParseHistory(string timelineJson)
    {
        var list = new List<TiboResetEvent>();
        var seen = new HashSet<string>(StringComparer.Ordinal);
        try
        {
            using var doc = JsonDocument.Parse(timelineJson);
            if (!doc.RootElement.TryGetProperty("events", out var events) || events.ValueKind != JsonValueKind.Array)
                return list;
            foreach (var raw in events.EnumerateArray())
            {
                if (GetString(raw, "type") != "reset"
                    || !GetBool(raw, "confirmed")
                    || GetString(raw, "scope") != "global")
                    continue;
                var id = GetString(raw, "id");
                if (string.IsNullOrEmpty(id) || !seen.Add(id)) continue;
                var date = ParseDate(GetString(raw, "announced_at")) ?? ParseDate(GetString(raw, "observed_at"));
                if (date is null) continue;
                list.Add(new TiboResetEvent(id, date.Value, GetString(raw, "url"), CleanQuote(GetString(raw, "summary"))));
            }
        }
        catch { }
        return list.OrderByDescending(x => x.Date).Take(6).ToList();
    }

    private static bool TryGetCachedTranslation(string key, out string value)
    {
        lock (TranslationLock)
        {
            _translations ??= LoadTranslations();
            if (!_translations.TryGetValue(key, out var raw))
            {
                value = "";
                return false;
            }
            value = PolishChineseTranslation(raw);
            if (!string.Equals(value, raw, StringComparison.Ordinal))
            {
                _translations[key] = value;
                try
                {
                    Directory.CreateDirectory(SettingsStore.DataDirectory);
                    File.WriteAllText(TranslationCachePath, JsonSerializer.Serialize(_translations));
                }
                catch { }
            }
            return true;
        }
    }

    private static void SaveCachedTranslation(string key, string value)
    {
        lock (TranslationLock)
        {
            _translations ??= LoadTranslations();
            _translations[key] = value;
            if (_translations.Count > 30)
                _translations = _translations.Take(30).ToDictionary(k => k.Key, v => v.Value);
            try
            {
                Directory.CreateDirectory(SettingsStore.DataDirectory);
                File.WriteAllText(TranslationCachePath, JsonSerializer.Serialize(_translations));
            }
            catch { }
        }
    }

    private static Dictionary<string, string> LoadTranslations()
    {
        try
        {
            if (File.Exists(TranslationCachePath))
                return JsonSerializer.Deserialize<Dictionary<string, string>>(File.ReadAllText(TranslationCachePath)) ?? new();
        }
        catch { }
        return new();
    }

    private static async Task<(string?, string?)> TryGetStringAsync(string url, CancellationToken ct)
    {
        try { return (await Http.GetStringAsync(url, ct), null); }
        catch (Exception ex) { return (null, ex.Message); }
    }

    private static string? GetString(JsonElement obj, string name) =>
        obj.TryGetProperty(name, out var p) && p.ValueKind == JsonValueKind.String ? p.GetString() : null;

    private static bool GetBool(JsonElement obj, string name) =>
        obj.TryGetProperty(name, out var p) && p.ValueKind == JsonValueKind.True;

    private static int? GetInt(JsonElement obj, string name)
    {
        if (!obj.TryGetProperty(name, out var p)) return null;
        if (p.ValueKind == JsonValueKind.Number && p.TryGetInt32(out var n)) return n;
        if (p.ValueKind == JsonValueKind.String && int.TryParse(p.GetString(), out var s)) return s;
        return null;
    }

    public static DateTimeOffset? ParseDate(string? raw)
    {
        if (string.IsNullOrWhiteSpace(raw)) return null;
        return DateTimeOffset.TryParse(raw, CultureInfo.InvariantCulture, DateTimeStyles.RoundtripKind, out var dt) ? dt : null;
    }
}
