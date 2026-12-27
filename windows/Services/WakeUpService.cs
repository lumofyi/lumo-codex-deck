using System.Net.Http.Headers;
using System.Text;
using System.Text.Json;

namespace CodexDeck.Services;

public enum WakeUpTargetScope
{
    ActiveOnly,
    AllAccounts
}

public sealed record AccountWakeUpOutcome(
    string AccountName,
    string? AccountKey,
    bool Succeeded,
    string? SkippedReason,
    string? ModelUsed,
    string? ErrorMessage)
{
    public bool WasSkipped => SkippedReason is not null;
}

public sealed record WakeUpBatchResult(
    DateTimeOffset TriggeredAt,
    List<AccountWakeUpOutcome> Outcomes)
{
    public int SucceededCount => Outcomes.Count(o => o.Succeeded && !o.WasSkipped);
    public int SkippedCount => Outcomes.Count(o => o.WasSkipped);
    public int FailedCount => Outcomes.Count(o => !o.Succeeded && !o.WasSkipped);

    public string ShortSummary
    {
        get
        {
            if (Outcomes.Count == 0) return "暂无可唤醒账号";
            var parts = new List<string>();
            if (SucceededCount > 0) parts.Add($"已唤醒 {SucceededCount} 个");
            if (SkippedCount > 0) parts.Add($"跳过 {SkippedCount} 个");
            if (FailedCount > 0) parts.Add($"失败 {FailedCount} 个");
            return string.Join(" · ", parts);
        }
    }
}

public sealed record WakeUpCredentials(string AccessToken, string? AccountId);

/// <summary>
/// 每日定时自动唤醒服务（Windows 端与 macOS 端同口径）：
/// 在设定时间对目标账号发送极简 store=false 请求，提前触发 5h/周窗口倒计时，避免额度闲置浪费；
/// 直接读取 ~/.codex/accounts/&lt;base64url(account_key)&gt;.auth.json，不改写当前 auth.json，不打断使用中会话。
/// </summary>
public static class WakeUpService
{
    private static readonly HttpClient Http = new()
    {
        Timeout = TimeSpan.FromSeconds(22)
    };

    public static WakeUpTargetScope ParseScope(string? raw) =>
        string.Equals(raw, "all", StringComparison.OrdinalIgnoreCase)
            ? WakeUpTargetScope.AllAccounts
            : WakeUpTargetScope.ActiveOnly;

    public static string ScopeToString(WakeUpTargetScope scope) =>
        scope == WakeUpTargetScope.AllAccounts ? "all" : "active";

    public static string AuthFileName(string accountKey)
    {
        var b64 = Convert.ToBase64String(Encoding.UTF8.GetBytes(accountKey))
            .Replace('+', '-')
            .Replace('/', '_')
            .TrimEnd('=');
        return $"{b64}.auth.json";
    }

    public static WakeUpCredentials? LoadCredentials(AccountInfo account, string? codexHome = null)
    {
        var home = codexHome ?? Path.Combine(
            Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), ".codex");
        var candidates = new List<string>();
        if (!string.IsNullOrWhiteSpace(account.AccountKey))
            candidates.Add(Path.Combine(home, "accounts", AuthFileName(account.AccountKey)));
        if (account.Active)
            candidates.Add(Path.Combine(home, "auth.json"));

        foreach (var path in candidates)
        {
            if (!File.Exists(path)) continue;
            try
            {
                using var doc = JsonDocument.Parse(File.ReadAllText(path));
                if (!doc.RootElement.TryGetProperty("tokens", out var tokens) || tokens.ValueKind != JsonValueKind.Object)
                    continue;
                if (!tokens.TryGetProperty("access_token", out var tokEl) || tokEl.ValueKind != JsonValueKind.String)
                    continue;
                var token = tokEl.GetString();
                if (string.IsNullOrWhiteSpace(token)) continue;
                string? acctId = null;
                if (tokens.TryGetProperty("account_id", out var acctEl) && acctEl.ValueKind == JsonValueKind.String)
                    acctId = acctEl.GetString();
                if (string.IsNullOrWhiteSpace(acctId) && !string.IsNullOrWhiteSpace(account.AccountKey))
                {
                    var parts = account.AccountKey.Split("::", StringSplitOptions.RemoveEmptyEntries);
                    if (parts.Length > 1) acctId = parts[^1];
                }
                return new WakeUpCredentials(token, acctId);
            }
            catch { }
        }
        return null;
    }

    public static bool ShouldTriggerScheduledWakeUp(
        bool enabled,
        int hour,
        int minute,
        string? lastRunDayKey,
        DateTimeOffset? now = null)
    {
        if (!enabled) return false;
        var current = (now ?? DateTimeOffset.Now).ToLocalTime();
        var todayKey = TokenStatsService.DayKey(current);
        if (string.Equals(lastRunDayKey, todayKey, StringComparison.Ordinal)) return false;

        int h = Math.Clamp(hour, 0, 23);
        int m = Math.Clamp(minute, 0, 59);
        var scheduled = new DateTimeOffset(current.Year, current.Month, current.Day, h, m, 0, current.Offset);
        var elapsed = current - scheduled;
        return elapsed >= TimeSpan.Zero && elapsed <= TimeSpan.FromHours(4);
    }

    public static string NextScheduleLabel(int hour, int minute, string? lastRunDayKey, DateTimeOffset? now = null)
    {
        int h = Math.Clamp(hour, 0, 23);
        int m = Math.Clamp(minute, 0, 59);
        var hhmm = $"{h:D2}:{m:D2}";
        var current = (now ?? DateTimeOffset.Now).ToLocalTime();
        var todayKey = TokenStatsService.DayKey(current);
        if (string.Equals(lastRunDayKey, todayKey, StringComparison.Ordinal))
            return $"明天 {hhmm}";

        var scheduled = new DateTimeOffset(current.Year, current.Month, current.Day, h, m, 0, current.Offset);
        if (current < scheduled) return $"今天 {hhmm}";
        if (current - scheduled <= TimeSpan.FromHours(4)) return $"即将唤醒 ({hhmm})";
        return $"明天 {hhmm}";
    }

    public static List<AccountInfo> SelectTargets(List<AccountInfo> accounts, WakeUpTargetScope scope)
    {
        if (scope == WakeUpTargetScope.AllAccounts) return accounts;
        var active = accounts.FirstOrDefault(a => a.Active) ?? accounts.FirstOrDefault();
        return active is null ? new() : new() { active };
    }

    public static string? SkipReasonIfAlreadyActive(AccountInfo account)
    {
        if (account.NeedsRelogin) return "需重新登录";
        if (account.FiveHourRemaining is int fh && fh <= 98) return "5h 窗口已激活";
        if (account.WeeklyRemaining is int wk && wk == 0) return "周额度已耗尽";
        return null;
    }

    public static async Task<WakeUpBatchResult> RunWakeUpBatchAsync(
        List<AccountInfo> accounts,
        WakeUpTargetScope scope,
        bool skipIfAlreadyActive,
        string? codexHome = null,
        Func<WakeUpCredentials, Task<string>>? pinger = null)
    {
        var targets = SelectTargets(accounts, scope);
        var exec = pinger ?? SendLightweightPingAsync;
        var outcomes = new List<AccountWakeUpOutcome>();

        foreach (var acc in targets)
        {
            if (acc.NeedsRelogin)
            {
                outcomes.Add(new(acc.DisplayName, acc.AccountKey, false, "需重新登录", null, null));
                continue;
            }
            if (skipIfAlreadyActive && SkipReasonIfAlreadyActive(acc) is string reason)
            {
                outcomes.Add(new(acc.DisplayName, acc.AccountKey, true, reason, null, null));
                continue;
            }
            var creds = LoadCredentials(acc, codexHome);
            if (creds is null)
            {
                outcomes.Add(new(acc.DisplayName, acc.AccountKey, false, null, null, "未找到本地登录令牌"));
                continue;
            }
            try
            {
                var model = await exec(creds);
                outcomes.Add(new(acc.DisplayName, acc.AccountKey, true, null, model, null));
            }
            catch (Exception ex)
            {
                outcomes.Add(new(acc.DisplayName, acc.AccountKey, false, null, null, AppFormat.ShortMessage(ex.Message)));
            }
        }
        return new WakeUpBatchResult(DateTimeOffset.Now, outcomes);
    }

    public static async Task<string> SendLightweightPingAsync(WakeUpCredentials creds)
    {
        var model = await FetchLightestModelAsync(creds) ?? "gpt-5.4";
        using var req = new HttpRequestMessage(HttpMethod.Post, "https://chatgpt.com/backend-api/codex/responses");
        req.Headers.Authorization = new AuthenticationHeaderValue("Bearer", creds.AccessToken);
        if (!string.IsNullOrWhiteSpace(creds.AccountId))
            req.Headers.TryAddWithoutValidation("ChatGPT-Account-Id", creds.AccountId);
        req.Headers.TryAddWithoutValidation("originator", "codex_cli_rs");
        req.Headers.TryAddWithoutValidation("User-Agent", "codex-cli/0.180.0");
        req.Headers.Accept.Add(new MediaTypeWithQualityHeaderValue("text/event-stream"));

        var payload = new
        {
            model,
            instructions = "Reply with OK.",
            input = new[]
            {
                new
                {
                    role = "user",
                    content = new[] { new { type = "input_text", text = "hi" } }
                }
            },
            reasoning = new { effort = "low" },
            store = false,
            stream = true
        };
        req.Content = new StringContent(JsonSerializer.Serialize(payload), Encoding.UTF8, "application/json");

        using var resp = await Http.SendAsync(req);
        if (!resp.IsSuccessStatusCode)
        {
            int code = (int)resp.StatusCode;
            if (code == 401 || code == 403)
                throw new InvalidOperationException($"登录令牌已过期（HTTP {code}），请重新登录");
            var errText = await resp.Content.ReadAsStringAsync();
            throw new InvalidOperationException(
                string.IsNullOrWhiteSpace(errText) ? $"唤醒失败（HTTP {code}）" : $"唤醒失败（HTTP {code}）：{AppFormat.ShortMessage(errText)}");
        }
        return model;
    }

    private static async Task<string?> FetchLightestModelAsync(WakeUpCredentials creds)
    {
        try
        {
            using var req = new HttpRequestMessage(HttpMethod.Get, "https://chatgpt.com/backend-api/codex/models?client_version=0.180.0");
            req.Headers.Authorization = new AuthenticationHeaderValue("Bearer", creds.AccessToken);
            if (!string.IsNullOrWhiteSpace(creds.AccountId))
                req.Headers.TryAddWithoutValidation("ChatGPT-Account-Id", creds.AccountId);
            req.Headers.TryAddWithoutValidation("originator", "codex_cli_rs");
            req.Headers.TryAddWithoutValidation("User-Agent", "codex-cli/0.180.0");

            using var resp = await Http.SendAsync(req);
            if (!resp.IsSuccessStatusCode) return null;
            using var doc = JsonDocument.Parse(await resp.Content.ReadAsStringAsync());
            if (!doc.RootElement.TryGetProperty("models", out var arr) || arr.ValueKind != JsonValueKind.Array)
                return null;
            var slugs = new List<string>();
            foreach (var item in arr.EnumerateArray())
            {
                if (item.TryGetProperty("slug", out var sEl) && sEl.ValueKind == JsonValueKind.String)
                {
                    var s = sEl.GetString();
                    if (!string.IsNullOrWhiteSpace(s)) slugs.Add(s);
                }
            }
            return slugs.FirstOrDefault(s =>
                s.Contains("mini", StringComparison.OrdinalIgnoreCase)
                || s.Contains("spark", StringComparison.OrdinalIgnoreCase))
                ?? slugs.FirstOrDefault();
        }
        catch
        {
            return null;
        }
    }
}
