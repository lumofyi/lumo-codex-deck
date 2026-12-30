using System.Diagnostics;
using System.Text.Json;

namespace CodexDeck.Services;

public sealed record CliInfo(string? CodexPath, string? CodextPath)
{
    public bool IsInstalled => CodexPath is not null || CodextPath is not null;
    public bool HasCodext => CodextPath is not null;
    public string? PreferredExecutable => CodextPath ?? CodexPath;

    public string StatusSummary
    {
        get
        {
            if (CodextPath is not null && CodexPath is not null) return "已检测到 codext（免重启）与 codex";
            if (CodextPath is not null) return "已检测到 codext（免重启切换）";
            if (CodexPath is not null) return "已检测到 codex（重开终端生效）";
            return "未检测到 Codex CLI";
        }
    }
}

public sealed record AccountInfo(
    int Number,
    string? AccountKey,
    string? Alias,
    string Email,
    string Plan,
    bool Active,
    double? FiveHourUsedPercent,
    double? FiveHourResetsAt,
    double? WeeklyUsedPercent,
    double? WeeklyResetsAt,
    int ResetCredits = 0,
    bool NeedsRelogin = false,
    string? AuthIssue = null
)
{
    public string UniqueId =>
        !string.IsNullOrEmpty(AccountKey) ? AccountKey
        : !string.IsNullOrEmpty(Alias) ? $"{Alias}|{Number}"
        : $"{Email}|{Number}";

    public string SwitchKey => !string.IsNullOrWhiteSpace(Alias) ? Alias : Email;

    public bool IsVerifiedActive(List<AccountInfo> accounts)
    {
        var active = accounts.Where(x => x.Active).ToList();
        if (active.Count != 1) return false;
        if (!string.IsNullOrEmpty(AccountKey)) return active[0].AccountKey == AccountKey;
        return string.Equals(active[0].Email, Email, StringComparison.OrdinalIgnoreCase)
            && accounts.Count(x => string.Equals(x.Email, Email, StringComparison.OrdinalIgnoreCase)) == 1;
    }

    public string DisplayName
    {
        get
        {
            if (!string.IsNullOrEmpty(Alias) && Alias.StartsWith("account", StringComparison.OrdinalIgnoreCase))
            {
                var suffix = Alias["account".Length..];
                if (!string.IsNullOrEmpty(suffix) && suffix.All(char.IsAsciiDigit))
                    return $"账号 {suffix}";
            }
            return string.IsNullOrEmpty(Alias) ? Email : Alias;
        }
    }

    public string PlanDisplay => Plan.ToLowerInvariant() switch
    {
        "plus" => "Plus",
        "pro" => "Pro",
        "prolite" => "Pro Lite",
        "team" => "Team",
        "business" => "Business",
        "enterprise" => "Enterprise",
        "edu" => "Edu",
        "free" => "Free",
        _ => string.IsNullOrEmpty(Plan) ? "-" : char.ToUpper(Plan[0]) + Plan[1..]
    };

    public bool HasFiveHourWindow => FiveHourUsedPercent is not null;
    public bool HasWeeklyWindow => WeeklyUsedPercent is not null;
    public int? FiveHourRemaining => ToRemaining(FiveHourUsedPercent);
    public int? WeeklyRemaining => ToRemaining(WeeklyUsedPercent);
    public int? HeadlineRemaining => FiveHourRemaining ?? WeeklyRemaining;

    private static int? ToRemaining(double? used) =>
        used is null ? null : Math.Clamp((int)Math.Round(100.0 - used.Value), 0, 100);
}

public static class CodexService
{
    private static readonly string[] AuthErrorKeywords =
    {
        "unauthorized", "invalid_grant", "invalid_token", "missing_auth", "token_expired", "auth_error"
    };

    public static string ResolveAuthExecutable()
    {
        var bundled = Path.Combine(AppContext.BaseDirectory, "codex-auth.exe");
        return File.Exists(bundled) ? bundled : "codex-auth";
    }

    public static async Task<List<AccountInfo>> FetchAccountsAsync(bool refreshApi, CancellationToken ct = default)
    {
        var args = refreshApi ? new[] { "list", "--json" } : new[] { "list", "--json", "--skip-api" };
        var (exitCode, stdout, stderr) = await RunAsync(ResolveAuthExecutable(), args, ct);
        if (exitCode != 0)
            throw new InvalidOperationException(string.IsNullOrWhiteSpace(stderr) ? $"codex-auth 退出码 {exitCode}" : stderr.Trim());

        return ParseAccountsJson(stdout, refreshApi);
    }

    public static List<AccountInfo> ParseAccountsJson(string json, bool refreshApi, DateTimeOffset? now = null)
    {
        var reference = now ?? DateTimeOffset.UtcNow;
        using var doc = JsonDocument.Parse(json);
        var list = new List<AccountInfo>();
        if (!doc.RootElement.TryGetProperty("accounts", out var accounts) || accounts.ValueKind != JsonValueKind.Array)
            return list;

        foreach (var item in accounts.EnumerateArray())
        {
            var email = item.TryGetProperty("email", out var e) ? e.GetString() ?? "" : "";
            if (string.IsNullOrEmpty(email)) continue;

            var number = item.TryGetProperty("number", out var n) && n.ValueKind == JsonValueKind.Number ? n.GetInt32() : list.Count + 1;
            var key = item.TryGetProperty("account_key", out var k) ? k.GetString() : null;
            var alias = item.TryGetProperty("alias", out var a) ? a.GetString() : null;
            var plan = item.TryGetProperty("plan", out var p) ? p.GetString() ?? "" : "";
            var active = item.TryGetProperty("active", out var act) && act.ValueKind == JsonValueKind.True;
            double? tokenExpiry = item.TryGetProperty("access_token_expires_at", out var exp) && exp.ValueKind == JsonValueKind.Number
                ? exp.GetDouble() : null;

            double? pUsed = null, pReset = null, sUsed = null, sReset = null;
            int? pWindow = null, sWindow = null;
            int resetCredits = 0;
            string? refreshStatus = null;
            int? httpStatus = null;
            string errorCode = "";

            if (item.TryGetProperty("usage", out var usage) && usage.ValueKind == JsonValueKind.Object)
            {
                if (usage.TryGetProperty("reset_credits", out var rc) && rc.ValueKind == JsonValueKind.Number)
                    resetCredits = Math.Max(0, rc.GetInt32());
                if (usage.TryGetProperty("primary", out var pri) && pri.ValueKind == JsonValueKind.Object)
                {
                    if (pri.TryGetProperty("used_percent", out var pu) && pu.ValueKind == JsonValueKind.Number) pUsed = pu.GetDouble();
                    if (pri.TryGetProperty("resets_at", out var pr) && pr.ValueKind == JsonValueKind.Number) pReset = pr.GetDouble();
                    if (pri.TryGetProperty("window_minutes", out var pw) && pw.ValueKind == JsonValueKind.Number) pWindow = pw.GetInt32();
                }
                if (usage.TryGetProperty("secondary", out var sec) && sec.ValueKind == JsonValueKind.Object)
                {
                    if (sec.TryGetProperty("used_percent", out var su) && su.ValueKind == JsonValueKind.Number) sUsed = su.GetDouble();
                    if (sec.TryGetProperty("resets_at", out var sr) && sr.ValueKind == JsonValueKind.Number) sReset = sr.GetDouble();
                    if (sec.TryGetProperty("window_minutes", out var sw) && sw.ValueKind == JsonValueKind.Number) sWindow = sw.GetInt32();
                }
                if (usage.TryGetProperty("refresh", out var refObj) && refObj.ValueKind == JsonValueKind.Object)
                {
                    if (refObj.TryGetProperty("status", out var rs)) refreshStatus = rs.GetString();
                    if (refObj.TryGetProperty("http_status", out var hs) && hs.ValueKind == JsonValueKind.Number) httpStatus = hs.GetInt32();
                    if (refObj.TryGetProperty("error_code", out var ec)) errorCode = (ec.GetString() ?? "").ToLowerInvariant();
                }
            }

            bool primaryIsWeekly = pWindow is >= 1440;
            bool secondaryIsFiveHour = sWindow is > 0 and < 1440;

            var fiveHourUsed = primaryIsWeekly ? (secondaryIsFiveHour ? sUsed : null) : pUsed;
            var fiveHourReset = primaryIsWeekly ? (secondaryIsFiveHour ? sReset : null) : pReset;
            var weeklyUsed = primaryIsWeekly ? pUsed : (secondaryIsFiveHour ? null : sUsed);
            var weeklyReset = primaryIsWeekly ? pReset : (secondaryIsFiveHour ? null : sReset);

            var needsRelogin = false;
            string? authIssue = null;
            if (refreshStatus == "missing_auth")
            {
                needsRelogin = true;
                authIssue = "登录凭据缺失";
            }
            else if ((refreshStatus == "http_error" || refreshStatus == "error") && httpStatus is 401 or 403)
            {
                needsRelogin = true;
                authIssue = $"授权已失效（HTTP {httpStatus}）";
            }
            else if (!string.IsNullOrEmpty(errorCode) && AuthErrorKeywords.Any(kWord => errorCode.Contains(kWord, StringComparison.Ordinal)))
            {
                needsRelogin = true;
                authIssue = $"授权已失效（{errorCode}）";
            }
            else if (tokenExpiry is not null && tokenExpiry.Value <= reference.ToUnixTimeSeconds()
                     && refreshApi && refreshStatus != "ok" && refreshStatus != "not_requested")
            {
                needsRelogin = true;
                authIssue = "访问令牌已过期";
            }

            list.Add(new AccountInfo(
                number, key, alias, email, plan, active,
                fiveHourUsed, fiveHourReset, weeklyUsed, weeklyReset,
                resetCredits, needsRelogin, authIssue
            ));
        }

        return list.OrderBy(x => x.Number).ToList();
    }

    public static async Task SwitchAccountAsync(string target, CancellationToken ct = default)
    {
        var (exitCode, _, stderr) = await RunAsync(ResolveAuthExecutable(), new[] { "switch", target }, ct);
        if (exitCode != 0)
            throw new InvalidOperationException(string.IsNullOrWhiteSpace(stderr) ? $"切换失败（{exitCode}）" : stderr.Trim());
    }

    public static async Task SetAliasAsync(string alias, string selector, CancellationToken ct = default)
    {
        var trimmed = alias.Trim();
        var args = string.IsNullOrEmpty(trimmed)
            ? new[] { "alias", "clear", selector }
            : new[] { "alias", "set", selector, trimmed };
        var (exitCode, _, stderr) = await RunAsync(ResolveAuthExecutable(), args, ct);
        if (exitCode != 0)
            throw new InvalidOperationException(string.IsNullOrWhiteSpace(stderr) ? $"修改备注失败（{exitCode}）" : stderr.Trim());
    }

    public static async Task RemoveAccountAsync(string selector, CancellationToken ct = default)
    {
        var (exitCode, _, stderr) = await RunAsync(ResolveAuthExecutable(), new[] { "remove", selector }, ct);
        if (exitCode != 0)
            throw new InvalidOperationException(string.IsNullOrWhiteSpace(stderr) ? $"移除账号失败（{exitCode}）" : stderr.Trim());
    }

    public static async Task RedeemResetCreditAsync(string selector, CancellationToken ct = default)
    {
        var (exitCode, _, stderr) = await RunAsync(ResolveAuthExecutable(), new[] { "reset", selector }, ct);
        if (exitCode != 0)
            throw new InvalidOperationException(string.IsNullOrWhiteSpace(stderr) ? $"激活重置卡失败（{exitCode}）" : stderr.Trim());
    }

    /// <summary>当当前账号剩余额度 ≤ 10%（或任一窗口归零）时，智能推荐剩余额度最充裕的备用账号。</summary>
    public static AccountInfo? RecommendSwitchTarget(List<AccountInfo> accounts)
    {
        var active = accounts.FirstOrDefault(a => a.Active);
        if (active is null || active.NeedsRelogin) return null;
        var activeHead = active.HeadlineRemaining ?? 100;
        var isLow = activeHead <= 10 || active.FiveHourRemaining == 0 || active.WeeklyRemaining == 0;
        if (!isLow) return null;
        return accounts
            .Where(a => !a.Active && !a.NeedsRelogin && a.HeadlineRemaining is int r && r >= 20 && r > activeHead)
            .OrderByDescending(a => a.HeadlineRemaining ?? 0)
            .FirstOrDefault();
    }

    public static CliInfo DetectCodexCli()
    {
        var dirs = new List<string>();
        var appData = Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData);
        var localAppData = Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);
        var userProfile = Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);

        if (!string.IsNullOrEmpty(appData)) dirs.Add(Path.Combine(appData, "npm"));
        if (!string.IsNullOrEmpty(userProfile))
        {
            dirs.Add(Path.Combine(userProfile, ".local", "bin"));
            dirs.Add(Path.Combine(userProfile, ".bun", "bin"));
        }
        if (!string.IsNullOrEmpty(localAppData))
            dirs.Add(Path.Combine(localAppData, "Programs", "nodejs"));

        var pathEnv = Environment.GetEnvironmentVariable("PATH");
        if (!string.IsNullOrEmpty(pathEnv))
            dirs.AddRange(pathEnv.Split(Path.PathSeparator, StringSplitOptions.RemoveEmptyEntries));

        string? Find(string name)
        {
            var exts = new[] { ".cmd", ".exe", ".bat", "" };
            foreach (var dir in dirs.Distinct(StringComparer.OrdinalIgnoreCase))
            {
                foreach (var ext in exts)
                {
                    try
                    {
                        var candidate = Path.Combine(dir.Trim(), name + ext);
                        if (File.Exists(candidate)) return candidate;
                    }
                    catch { }
                }
            }
            return null;
        }

        return new CliInfo(Find("codex"), Find("codext"));
    }

    public static void OpenTerminalWithCli(bool preferCodext = true)
    {
        var info = DetectCodexCli();
        var cmd = preferCodext && info.CodextPath is not null
            ? info.CodextPath
            : (info.CodexPath ?? info.CodextPath);
        if (cmd is null) return;
        LaunchInWindowsTerminal($"& '{cmd.Replace("'", "''")}'");
    }

    public static void OpenDeviceLoginInTerminal(string? restoreSwitchKey = null, string? restoreDisplayName = null)
    {
        var auth = ResolveAuthExecutable().Replace("'", "''");
        if (!string.IsNullOrWhiteSpace(restoreSwitchKey))
        {
            var restoreEsc = restoreSwitchKey.Replace("'", "''");
            var nameEsc = (restoreDisplayName ?? restoreSwitchKey).Replace("'", "''");
            var cmd = $"& '{auth}' login --device-auth; if ($LASTEXITCODE -eq 0) {{ & '{auth}' switch '{restoreEsc}' | Out-Null; Write-Host '已绑定/重登凭据，并继续保持使用 {nameEsc}（如需使用新账号请在面板点击切换）' -ForegroundColor Green }}";
            LaunchInWindowsTerminal(cmd);
        }
        else
        {
            LaunchInWindowsTerminal($"& '{auth}' login --device-auth");
        }
    }

    public static bool OpenDesktopApp()
    {
        var localAppData = Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);
        var candidates = new[]
        {
            Path.Combine(localAppData, "Programs", "ChatGPT", "ChatGPT.exe"),
            Path.Combine(localAppData, "Programs", "Codex", "Codex.exe")
        };
        foreach (var path in candidates)
        {
            if (File.Exists(path))
            {
                Process.Start(new ProcessStartInfo(path) { UseShellExecute = true });
                return true;
            }
        }
        // Fallback: try launching Microsoft Store ChatGPT protocol
        try
        {
            Process.Start(new ProcessStartInfo("chatgpt:") { UseShellExecute = true });
            return true;
        }
        catch
        {
            return false;
        }
    }

    private static void LaunchInWindowsTerminal(string psCommand)
    {
        var userProfile = Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);
        try
        {
            Process.Start(new ProcessStartInfo
            {
                FileName = "wt.exe",
                Arguments = $"-d \"{userProfile}\" powershell -NoExit -Command \"{psCommand}\"",
                UseShellExecute = true
            });
            return;
        }
        catch { }

        Process.Start(new ProcessStartInfo
        {
            FileName = "powershell.exe",
            Arguments = $"-NoExit -Command \"Set-Location '{userProfile.Replace("'", "''")}'; {psCommand}\"",
            UseShellExecute = true
        });
    }

    private static async Task<(int ExitCode, string StdOut, string StdErr)> RunAsync(string fileName, string[] arguments, CancellationToken ct)
    {
        var psi = new ProcessStartInfo
        {
            FileName = fileName,
            RedirectStandardOutput = true,
            RedirectStandardError = true,
            UseShellExecute = false,
            CreateNoWindow = true
        };
        psi.Environment["NO_COLOR"] = "1";
        psi.Environment.Remove("CODEX_API_KEY");
        foreach (var argument in arguments) psi.ArgumentList.Add(argument);

        using var timeout = CancellationTokenSource.CreateLinkedTokenSource(ct);
        timeout.CancelAfter(TimeSpan.FromSeconds(arguments.Length > 0 && arguments[0] == "switch" ? 130 : 30));
        using var proc = Process.Start(psi) ?? throw new InvalidOperationException($"无法启动 {fileName}");
        using var registration = timeout.Token.Register(() =>
        {
            try { proc.Kill(entireProcessTree: true); }
            catch (InvalidOperationException) { }
            catch (System.ComponentModel.Win32Exception) { }
        });
        var outTask = proc.StandardOutput.ReadToEndAsync(timeout.Token);
        var errTask = proc.StandardError.ReadToEndAsync(timeout.Token);
        await Task.WhenAll(proc.WaitForExitAsync(timeout.Token), outTask, errTask);
        return (proc.ExitCode, await outTask, await errTask);
    }
}
