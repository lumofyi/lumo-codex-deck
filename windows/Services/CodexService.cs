using System.Diagnostics;
using System.Text.Json;

namespace CodexDeck.Services;

public sealed record AccountInfo(
    int Number,
    string? AccountKey,
    string? Alias,
    string Email,
    string Plan,
    bool Active,
    double? FiveHourUsedPercent,
    double? WeeklyUsedPercent
)
{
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
        "free" => "Free",
        _ => string.IsNullOrEmpty(Plan) ? "-" : char.ToUpper(Plan[0]) + Plan[1..]
    };

    public int? FiveHourRemaining => ToRemaining(FiveHourUsedPercent);
    public int? WeeklyRemaining => ToRemaining(WeeklyUsedPercent);

    private static int? ToRemaining(double? used) =>
        used is null ? null : Math.Clamp((int)Math.Round(100.0 - used.Value), 0, 100);
}

public static class CodexService
{
    private static string ResolveAuthExecutable()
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

        using var doc = JsonDocument.Parse(stdout);
        var list = new List<AccountInfo>();
        if (!doc.RootElement.TryGetProperty("accounts", out var accounts))
            return list;

        foreach (var item in accounts.EnumerateArray())
        {
            var email = item.TryGetProperty("email", out var e) ? e.GetString() ?? "" : "";
            if (string.IsNullOrEmpty(email)) continue;

            var number = item.TryGetProperty("number", out var n) ? n.GetInt32() : list.Count + 1;
            var key = item.TryGetProperty("account_key", out var k) ? k.GetString() : null;
            var alias = item.TryGetProperty("alias", out var a) ? a.GetString() : null;
            var plan = item.TryGetProperty("plan", out var p) ? p.GetString() ?? "" : "";
            var active = item.TryGetProperty("active", out var act) && act.GetBoolean();

            double? pUsed = null, sUsed = null;
            int? pWindow = null, sWindow = null;

            if (item.TryGetProperty("usage", out var usage) && usage.ValueKind == JsonValueKind.Object)
            {
                if (usage.TryGetProperty("primary", out var pri) && pri.ValueKind == JsonValueKind.Object)
                {
                    if (pri.TryGetProperty("used_percent", out var pu) && pu.ValueKind == JsonValueKind.Number) pUsed = pu.GetDouble();
                    if (pri.TryGetProperty("window_minutes", out var pw) && pw.ValueKind == JsonValueKind.Number) pWindow = pw.GetInt32();
                }
                if (usage.TryGetProperty("secondary", out var sec) && sec.ValueKind == JsonValueKind.Object)
                {
                    if (sec.TryGetProperty("used_percent", out var su) && su.ValueKind == JsonValueKind.Number) sUsed = su.GetDouble();
                    if (sec.TryGetProperty("window_minutes", out var sw) && sw.ValueKind == JsonValueKind.Number) sWindow = sw.GetInt32();
                }
            }

            bool primaryIsWeekly = pWindow is >= 1440;
            bool secondaryIsFiveHour = sWindow is > 0 and < 1440;

            var fiveHour = primaryIsWeekly ? (secondaryIsFiveHour ? sUsed : null) : pUsed;
            var weekly = primaryIsWeekly ? pUsed : (secondaryIsFiveHour ? null : sUsed);

            list.Add(new AccountInfo(number, key, alias, email, plan, active, fiveHour, weekly));
        }
        return list.OrderBy(x => x.Number).ToList();
    }

    public static async Task SwitchAccountAsync(string target, CancellationToken ct = default)
    {
        var (exitCode, _, stderr) = await RunAsync(ResolveAuthExecutable(), new[] { "switch", target }, ct);
        if (exitCode != 0)
            throw new InvalidOperationException(string.IsNullOrWhiteSpace(stderr) ? $"切换失败（{exitCode}）" : stderr.Trim());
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
        foreach (var argument in arguments) psi.ArgumentList.Add(argument);
        using var timeout = CancellationTokenSource.CreateLinkedTokenSource(ct);
        timeout.CancelAfter(TimeSpan.FromSeconds(arguments[0] == "switch" ? 130 : 30));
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
