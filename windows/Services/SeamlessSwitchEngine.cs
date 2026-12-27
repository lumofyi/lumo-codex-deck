using System.Diagnostics;
using System.Net.Sockets;

namespace CodexDeck.Services;

public enum AutoRelayOutcomeKind
{
    NotNeeded,
    Blocked,
    ShouldRelay
}

public sealed record AutoRelayDecision(
    AutoRelayOutcomeKind Kind,
    AccountInfo? Target = null,
    string? Reason = null);

/// <summary>
/// Windows 端官方合法免重启热切号引擎与安全自动接力保护（与 macOS 端同架构）：
/// 1. 托管官方原版 `codex app-server --listen ws://127.0.0.1:&lt;port&gt;` 本地回环进程；
/// 2. 启动桌面端时注入官方原生环境变量 `CODEX_APP_SERVER_WS_URL=ws://127.0.0.1:&lt;port&gt;`，
///    切号时仅热重启后台 `app-server`（~2 秒），桌面端窗口不关闭、自动重连即生效新账号；
/// 3. 内置 5 道防封号护栏：触底阈值（≤5% 或归零）、会话忙碌检测、1 小时最多 2 次冷却、≥15 分钟间隔、仅用官方原版二进制。
/// </summary>
public sealed class SeamlessSwitchEngine : IDisposable
{
    public const int DefaultPort = 18791;

    private readonly object _lock = new();
    private Process? _serverProcess;
    private int _activePort = DefaultPort;
    private bool _launchedDesktopInSeamlessMode;

    public int Port
    {
        get { lock (_lock) { return _activePort; } }
    }

    public string WsUrl => $"ws://127.0.0.1:{Port}";

    public static string? ResolveOfficialCodexBinary()
    {
        var cli = CodexService.DetectCodexCli();
        if (!string.IsNullOrWhiteSpace(cli.CodexPath) && File.Exists(cli.CodexPath))
            return cli.CodexPath;
        return null;
    }

    public static string[] BuildAppServerArguments(int port) => new[]
    {
        "-c", "features.code_mode_host=true",
        "app-server",
        "--listen", $"ws://127.0.0.1:{port}",
        "--analytics-default-enabled",
        "-c", "features.statsig_gates=true"
    };

    public bool IsServerRunning()
    {
        Process? proc;
        int p;
        lock (_lock)
        {
            proc = _serverProcess;
            p = _activePort;
        }
        if (proc is not null && !proc.HasExited)
            return IsLoopbackPortOpen(p);
        return false;
    }

    public bool IsDesktopAttachedToSeamless()
    {
        lock (_lock)
        {
            if (!_launchedDesktopInSeamlessMode) return false;
        }
        return IsServerRunning();
    }

    public int EnsureServerRunning(int preferredPort = DefaultPort)
    {
        if (IsServerRunning()) return Port;
        var codexBin = ResolveOfficialCodexBinary()
            ?? throw new InvalidOperationException("未检测到官方 codex 可执行文件，请先安装 Codex CLI 或桌面端。");
        int targetPort = PickAvailableLoopbackPort(preferredPort);
        SpawnServer(codexBin, targetPort);
        return targetPort;
    }

    public void HotRestartBackend()
    {
        var codexBin = ResolveOfficialCodexBinary()
            ?? throw new InvalidOperationException("未检测到官方 codex 可执行文件。");
        int targetPort = Port;
        StopServer();
        Thread.Sleep(150);
        SpawnServer(codexBin, targetPort);
    }

    public int LaunchDesktopWithSeamlessChannel()
    {
        int port = EnsureServerRunning();
        var wsUrl = $"ws://127.0.0.1:{port}";

        // 通过设置当前用户级启动子进程环境拉起 ChatGPT/Codex 桌面端
        var localAppData = Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);
        var candidates = new[]
        {
            Path.Combine(localAppData, "Programs", "ChatGPT", "ChatGPT.exe"),
            Path.Combine(localAppData, "Programs", "Codex", "Codex.exe")
        };
        var exe = candidates.FirstOrDefault(File.Exists);
        if (exe is not null)
        {
            var psi = new ProcessStartInfo(exe) { UseShellExecute = false };
            psi.Environment["CODEX_APP_SERVER_WS_URL"] = wsUrl;
            psi.Environment.Remove("CODEX_APP_SERVER_FORCE_CLI");
            Process.Start(psi);
        }
        else
        {
            Process.Start(new ProcessStartInfo("https://chatgpt.com") { UseShellExecute = true });
        }

        lock (_lock) { _launchedDesktopInSeamlessMode = true; }
        return port;
    }

    public void StopServer()
    {
        Process? proc;
        lock (_lock)
        {
            proc = _serverProcess;
            _serverProcess = null;
        }
        if (proc is null) return;
        try
        {
            if (!proc.HasExited)
            {
                proc.Kill(entireProcessTree: true);
                proc.WaitForExit(2500);
            }
        }
        catch { }
        finally
        {
            proc.Dispose();
        }
    }

    public void Dispose() => StopServer();

    private void SpawnServer(string codexBinary, int port)
    {
        var psi = new ProcessStartInfo
        {
            FileName = codexBinary,
            UseShellExecute = false,
            CreateNoWindow = true,
            RedirectStandardInput = true,
            RedirectStandardOutput = true,
            RedirectStandardError = true
        };
        foreach (var a in BuildAppServerArguments(port))
            psi.ArgumentList.Add(a);
        psi.Environment.Remove("OPENAI_API_KEY");

        var proc = Process.Start(psi)
            ?? throw new InvalidOperationException("无法启动官方 codex app-server。");

        // 异步丢弃输出流避免管道满阻塞
        _ = Task.Run(() => { try { _ = proc.StandardOutput.ReadToEnd(); } catch { } });
        _ = Task.Run(() => { try { _ = proc.StandardError.ReadToEnd(); } catch { } });

        var deadline = DateTime.UtcNow.AddSeconds(8);
        while (DateTime.UtcNow < deadline)
        {
            if (proc.HasExited)
                throw new InvalidOperationException($"官方 app-server 启动后意外退出（退出码 {proc.ExitCode}）。");
            if (IsLoopbackPortOpen(port))
            {
                lock (_lock)
                {
                    _serverProcess = proc;
                    _activePort = port;
                }
                return;
            }
            Thread.Sleep(80);
        }

        try { if (!proc.HasExited) proc.Kill(entireProcessTree: true); } catch { }
        proc.Dispose();
        throw new TimeoutException("等待本地 WebSocket app-server 就绪超时。");
    }

    // MARK: - Anti-Ban Safety Guardrails

    public static bool IsAnySessionBusy(
        double quietSeconds = 45,
        DateTimeOffset? now = null,
        IEnumerable<string>? roots = null)
    {
        var thresholdUtc = (now ?? DateTimeOffset.UtcNow).UtcDateTime.AddSeconds(-quietSeconds);
        var scanRoots = roots ?? TokenStatsService.DefaultSessionRoots();
        foreach (var root in scanRoots)
        {
            if (!Directory.Exists(root)) continue;
            IEnumerable<string> files;
            try { files = Directory.EnumerateFiles(root, "*.jsonl", SearchOption.AllDirectories); }
            catch { continue; }
            foreach (var file in files)
            {
                try
                {
                    if (File.GetLastWriteTimeUtc(file) >= thresholdUtc)
                        return true;
                }
                catch { }
            }
        }
        return false;
    }

    public static AutoRelayDecision EvaluateAutoRelay(
        bool enabled,
        List<AccountInfo> accounts,
        List<double> recentRelayTimestamps,
        bool sessionBusy,
        DateTimeOffset? now = null,
        int triggerThresholdPercent = 5,
        int minBackupPercent = 25,
        double minCooldownSeconds = 15 * 60,
        int maxRelaysPerHour = 2)
    {
        if (!enabled) return new(AutoRelayOutcomeKind.NotNeeded);
        var active = accounts.FirstOrDefault(a => a.Active);
        if (active is null || active.NeedsRelogin) return new(AutoRelayOutcomeKind.NotNeeded);

        int activeHead = active.HeadlineRemaining ?? 100;
        bool exhausted = activeHead <= triggerThresholdPercent
            || active.FiveHourRemaining == 0
            || active.WeeklyRemaining == 0;
        if (!exhausted) return new(AutoRelayOutcomeKind.NotNeeded);

        var target = accounts
            .Where(a => !a.Active && !a.NeedsRelogin && a.HeadlineRemaining is int r && r >= minBackupPercent && r > activeHead)
            .OrderByDescending(a => a.HeadlineRemaining ?? 0)
            .FirstOrDefault();
        if (target is null)
            return new(AutoRelayOutcomeKind.Blocked, null, $"暂无余量 ≥{minBackupPercent}% 的健康备用号");

        double nowTs = (now ?? DateTimeOffset.UtcNow).ToUnixTimeSeconds();
        var lastHour = recentRelayTimestamps.Where(t => nowTs - t < 3600).ToList();
        if (lastHour.Count >= maxRelaysPerHour)
            return new(AutoRelayOutcomeKind.Blocked, null, $"风控保护：1 小时内自动接力已达上限（{maxRelaysPerHour} 次）");
        if (lastHour.Count > 0)
        {
            double latest = lastHour.Max();
            if (nowTs - latest < minCooldownSeconds)
            {
                int mins = Math.Max(1, (int)Math.Ceiling((minCooldownSeconds - (nowTs - latest)) / 60.0));
                return new(AutoRelayOutcomeKind.Blocked, null, $"风控冷却中（还需等待约 {mins} 分钟）");
            }
        }

        if (sessionBusy)
            return new(AutoRelayOutcomeKind.Blocked, null, "检测到任务仍在运行，待空闲后自动安全接力");

        var reason = activeHead == 0
            ? $"{active.DisplayName} 额度已耗尽"
            : $"{active.DisplayName} 剩余仅 {activeHead}%";
        return new(AutoRelayOutcomeKind.ShouldRelay, target, reason);
    }

    public static bool IsLoopbackPortOpen(int port)
    {
        try
        {
            using var client = new TcpClient();
            var task = client.ConnectAsync("127.0.0.1", port);
            return task.Wait(250) && client.Connected;
        }
        catch
        {
            return false;
        }
    }

    public static int PickAvailableLoopbackPort(int preferred)
    {
        for (int candidate = preferred; candidate < preferred + 20; candidate++)
        {
            if (!IsLoopbackPortOpen(candidate))
                return candidate;
        }
        return preferred;
    }
}
