using System.Diagnostics;
using System.Net.NetworkInformation;
using System.Net.Sockets;
using System.Text.Json;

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

public sealed record PersistedSeamlessServer(int Pid, int Port, long StartedAtUnix);

/// <summary>
/// Windows 端官方合法免重启热切号引擎与安全自动接力保护（与 macOS 端同架构）：
/// 1. 托管官方原版 `codex app-server --listen ws://127.0.0.1:&lt;port&gt;` 本地回环进程并持久化 `(pid, port)`；
/// 2. 启动时自动接管仍有桌面端 TCP ESTABLISHED 连接的活跃后端，并彻底清理无连接的孤儿进程树释放会话独占锁；
/// 3. 切号时彻底终止旧后端进程树并原地重启（~1–2 秒），桌面端窗口不关闭、自动重连即生效新账号；
/// 4. 内置 5 道防封号护栏：触底阈值（≤5% 或归零）、会话忙碌检测、1 小时最多 2 次冷却、≥15 分钟间隔、仅用官方原版二进制。
/// </summary>
public sealed class SeamlessSwitchEngine : IDisposable
{
    public const int DefaultPort = 18791;
    public const int MaxManagedPort = 18815;

    private readonly object _lock = new();
    private Process? _serverProcess;
    private int? _managedPid;
    private int _activePort = DefaultPort;
    private DateTimeOffset _lastSpawnedAt = DateTimeOffset.MinValue;
    private DateTimeOffset _graceDeadline = DateTimeOffset.MinValue;
    private bool _isTransitioning;
    private bool _launchedDesktopInSeamlessMode;
    private readonly string _statePath;

    public SeamlessSwitchEngine(string? statePath = null)
    {
        _statePath = statePath ?? Path.Combine(SettingsStore.DataDirectory, "seamless-server.json");
    }

    public bool IsTransitioningOrInGracePeriod
    {
        get
        {
            lock (_lock)
            {
                return _isTransitioning || DateTimeOffset.UtcNow < _graceDeadline;
            }
        }
    }

    public void BeginTransition(double graceSeconds = 30)
    {
        lock (_lock)
        {
            _isTransitioning = true;
            var next = DateTimeOffset.UtcNow.AddSeconds(graceSeconds);
            if (next > _graceDeadline) _graceDeadline = next;
        }
    }

    public void EndTransition(double extendGraceSeconds = 25)
    {
        lock (_lock)
        {
            _isTransitioning = false;
            if (extendGraceSeconds > 0)
            {
                var next = DateTimeOffset.UtcNow.AddSeconds(extendGraceSeconds);
                if (next > _graceDeadline) _graceDeadline = next;
            }
            else
            {
                _graceDeadline = DateTimeOffset.MinValue;
            }
        }
    }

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

    public bool IsServerProcessAlive()
    {
        Process? proc;
        int? pid;
        lock (_lock)
        {
            proc = _serverProcess;
            pid = _managedPid;
        }
        if (proc is not null && !proc.HasExited) return true;
        if (pid is int existingPid && IsCodexProcessAlive(existingPid)) return true;
        return false;
    }

    public bool IsServerRunning()
    {
        Process? proc;
        int? pid;
        int p;
        lock (_lock)
        {
            proc = _serverProcess;
            pid = _managedPid;
            p = _activePort;
        }
        if (proc is not null && !proc.HasExited)
            return IsLoopbackPortOpen(p);
        if (pid is int existingPid && IsCodexProcessAlive(existingPid))
            return IsLoopbackPortOpen(p);
        return false;
    }

    public bool IsDesktopAttachedToSeamless()
    {
        bool launched;
        int p;
        DateTimeOffset spawned;
        bool transitioning;
        DateTimeOffset grace;
        lock (_lock)
        {
            launched = _launchedDesktopInSeamlessMode;
            p = _activePort;
            spawned = _lastSpawnedAt;
            transitioning = _isTransitioning;
            grace = _graceDeadline;
        }
        if (!IsServerProcessAlive() || !IsDesktopAppRunning()) return false;
        if (transitioning || DateTimeOffset.UtcNow < grace || (launched && (DateTimeOffset.UtcNow - spawned).TotalSeconds < 25))
            return true;
        if (HasEstablishedClient(p))
        {
            lock (_lock) { _launchedDesktopInSeamlessMode = true; }
            return true;
        }
        return false;
    }

    /// <summary>
    /// 启动时对账：若上次托管的后端仍在服务已连接的桌面端，无损接管；若已断开成为孤儿，立刻整树终止释放会话锁。
    /// </summary>
    public bool ReconcileExistingServerOnStartup()
    {
        var saved = LoadPersistedState();
        if (saved is null) return false;
        if (!IsCodexProcessAlive(saved.Pid) || !IsLoopbackPortOpen(saved.Port))
        {
            ClearPersistedState();
            return false;
        }
        if (HasEstablishedClient(saved.Port))
        {
            lock (_lock)
            {
                _managedPid = saved.Pid;
                _activePort = saved.Port;
                _launchedDesktopInSeamlessMode = true;
                _lastSpawnedAt = DateTimeOffset.UtcNow.AddSeconds(-30);
            }
            return true;
        }
        TerminatePidTree(saved.Pid);
        ClearPersistedState();
        return false;
    }

    /// <summary>
    /// 若已无任何桌面端客户端连接，立刻停止托管后端并释放会话锁；
    /// 过渡期或 25 秒握手宽限期内绝不误杀（根治 ECONNREFUSED 竞态）。
    /// </summary>
    public bool StopServerIfUnattached()
    {
        int p;
        DateTimeOffset spawned;
        bool transitioning;
        DateTimeOffset grace;
        bool hasManaged;
        lock (_lock)
        {
            p = _activePort;
            spawned = _lastSpawnedAt;
            transitioning = _isTransitioning;
            grace = _graceDeadline;
            hasManaged = (_serverProcess is not null && !_serverProcess.HasExited) || _managedPid.HasValue;
        }
        if (!hasManaged) return false;
        if (transitioning || DateTimeOffset.UtcNow < grace) return false;
        if ((DateTimeOffset.UtcNow - spawned).TotalSeconds < 20 && IsDesktopAppRunning()) return false;
        if (!IsDesktopAppRunning() || !HasEstablishedClient(p))
        {
            StopServer();
            return true;
        }
        return false;
    }

    public int EnsureServerRunning(int preferredPort = DefaultPort)
    {
        if (IsServerRunning() && IsServerHttpReady(Port)) return Port;
        ReconcileExistingServerOnStartup();
        if (IsServerRunning() && IsServerHttpReady(Port)) return Port;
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
        bool wasAttached;
        int targetPort;
        lock (_lock)
        {
            wasAttached = _launchedDesktopInSeamlessMode;
            targetPort = _activePort;
        }
        BeginTransition(graceSeconds: 30);
        bool ok = false;
        try
        {
            StopServer(preserveTransition: true);
            Thread.Sleep(200);
            try
            {
                SpawnServer(codexBin, targetPort);
            }
            catch
            {
                Thread.Sleep(600);
                SpawnServer(codexBin, targetPort);
            }
            ok = true;
            if (wasAttached)
            {
                lock (_lock)
                {
                    _launchedDesktopInSeamlessMode = true;
                    _lastSpawnedAt = DateTimeOffset.UtcNow;
                }
            }
        }
        finally
        {
            EndTransition(extendGraceSeconds: ok ? 25 : 0);
        }
    }

    public static bool IsDesktopAppRunning()
    {
        try
        {
            return Process.GetProcessesByName("ChatGPT").Length > 0
                || Process.GetProcessesByName("Codex").Length > 0;
        }
        catch { return false; }
    }

    public int LaunchDesktopWithSeamlessChannel(bool restartIfAlreadyRunning = true)
    {
        var localAppData = Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);
        var candidates = new[]
        {
            Path.Combine(localAppData, "Programs", "ChatGPT", "ChatGPT.exe"),
            Path.Combine(localAppData, "Programs", "Codex", "Codex.exe")
        };
        var exe = candidates.FirstOrDefault(File.Exists);
        if (exe is null)
            throw new InvalidOperationException("未检测到标准安装版 ChatGPT.exe / Codex.exe，暂无法注入本地 WebSocket 无感通道。");

        BeginTransition(graceSeconds: 35);
        bool ok = false;
        try
        {
            // 1. 先关闭旧普通模式单实例窗口释放全部锁，避免与新后端冲突或 Electron 单实例锁吞掉环境变量
            if (restartIfAlreadyRunning && IsDesktopAppRunning())
            {
                foreach (var name in new[] { "ChatGPT", "Codex" })
                {
                    foreach (var p in Process.GetProcessesByName(name))
                    {
                        try
                        {
                            p.CloseMainWindow();
                            if (!p.WaitForExit(3500) && !p.HasExited)
                            {
                                p.Kill(entireProcessTree: true);
                                p.WaitForExit(1500);
                            }
                        }
                        catch { }
                        finally { p.Dispose(); }
                    }
                }
                Thread.Sleep(300);
            }

            // 2. 旧实例彻底退出后再启动本地 WebSocket app-server 并等待 /readyz 真正就绪
            int port = EnsureServerRunning();
            if (!IsServerProcessAlive() || !IsServerHttpReady(port))
            {
                StopServer(preserveTransition: true);
                throw new InvalidOperationException("本地 WebSocket 后端未能稳定就绪，已中止重启以避免客户端报错。");
            }

            // 3. 注入官方环境变量启动桌面端
            var wsUrl = $"ws://127.0.0.1:{port}";
            var psi = new ProcessStartInfo(exe) { UseShellExecute = false };
            psi.Environment["CODEX_APP_SERVER_WS_URL"] = wsUrl;
            psi.Environment.Remove("CODEX_APP_SERVER_FORCE_CLI");
            Process.Start(psi);

            lock (_lock)
            {
                _launchedDesktopInSeamlessMode = true;
                _lastSpawnedAt = DateTimeOffset.UtcNow;
            }
            ok = true;
            return port;
        }
        finally
        {
            EndTransition(extendGraceSeconds: ok ? 25 : 0);
        }
    }

    public void StopServer(bool preserveTransition = false)
    {
        Process? proc;
        int? pid;
        lock (_lock)
        {
            proc = _serverProcess;
            pid = proc?.Id ?? _managedPid;
            _serverProcess = null;
            _managedPid = null;
            _launchedDesktopInSeamlessMode = false;
            if (!preserveTransition)
            {
                _isTransitioning = false;
                _graceDeadline = DateTimeOffset.MinValue;
            }
        }
        if (proc is not null)
        {
            try
            {
                if (!proc.HasExited)
                {
                    proc.Kill(entireProcessTree: true);
                    proc.WaitForExit(2500);
                }
            }
            catch { }
            finally { proc.Dispose(); }
        }
        else if (pid is int existingPid)
        {
            TerminatePidTree(existingPid);
        }
        ClearPersistedState();
    }

    public void Dispose()
    {
        // 若仍有桌面端活跃连接，保留状态文件供重启后接管；若无连接则立刻清理防止孤儿锁
        StopServerIfUnattached();
    }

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

        _ = Task.Run(() => { try { _ = proc.StandardOutput.ReadToEnd(); } catch { } });
        _ = Task.Run(() => { try { _ = proc.StandardError.ReadToEnd(); } catch { } });

        var deadline = DateTime.UtcNow.AddSeconds(15);
        while (DateTime.UtcNow < deadline)
        {
            if (proc.HasExited)
                throw new InvalidOperationException($"官方 app-server 启动后意外退出（退出码 {proc.ExitCode}）。");
            if (IsServerHttpReady(port))
            {
                var now = DateTimeOffset.UtcNow;
                lock (_lock)
                {
                    _serverProcess = proc;
                    _managedPid = proc.Id;
                    _activePort = port;
                    _lastSpawnedAt = now;
                }
                SavePersistedState(new PersistedSeamlessServer(proc.Id, port, now.ToUnixTimeSeconds()));
                return;
            }
            Thread.Sleep(120);
        }

        try { if (!proc.HasExited) proc.Kill(entireProcessTree: true); } catch { }
        proc.Dispose();
        throw new TimeoutException("等待本地 WebSocket app-server 就绪超时（15 秒）。");
    }

    public static bool IsServerHttpReady(int port)
    {
        try
        {
            using var client = new TcpClient();
            var ar = client.BeginConnect("127.0.0.1", port, null, null);
            if (!ar.AsyncWaitHandle.WaitOne(400)) return false;
            client.EndConnect(ar);
            client.ReceiveTimeout = 400;
            client.SendTimeout = 400;
            var stream = client.GetStream();
            var req = System.Text.Encoding.ASCII.GetBytes($"GET /readyz HTTP/1.1\r\nHost: 127.0.0.1:{port}\r\nConnection: close\r\n\r\n");
            stream.Write(req, 0, req.Length);
            var buf = new byte[64];
            int n = stream.Read(buf, 0, buf.Length);
            if (n < 12) return false;
            var head = System.Text.Encoding.ASCII.GetString(buf, 0, n);
            return head.StartsWith("HTTP/1.", StringComparison.Ordinal);
        }
        catch
        {
            return false;
        }
    }

    // MARK: - Persistence & Process Helpers

    private PersistedSeamlessServer? LoadPersistedState()
    {
        try
        {
            if (!File.Exists(_statePath)) return null;
            return JsonSerializer.Deserialize<PersistedSeamlessServer>(File.ReadAllText(_statePath));
        }
        catch { return null; }
    }

    private void SavePersistedState(PersistedSeamlessServer state)
    {
        try
        {
            var dir = Path.GetDirectoryName(_statePath);
            if (!string.IsNullOrEmpty(dir)) Directory.CreateDirectory(dir);
            File.WriteAllText(_statePath, JsonSerializer.Serialize(state));
        }
        catch { }
    }

    private void ClearPersistedState()
    {
        try { if (File.Exists(_statePath)) File.Delete(_statePath); } catch { }
    }

    private static bool IsCodexProcessAlive(int pid)
    {
        try
        {
            using var p = Process.GetProcessById(pid);
            return !p.HasExited && p.ProcessName.Contains("codex", StringComparison.OrdinalIgnoreCase);
        }
        catch { return false; }
    }

    private static void TerminatePidTree(int pid)
    {
        try
        {
            using var p = Process.GetProcessById(pid);
            if (!p.HasExited && p.ProcessName.Contains("codex", StringComparison.OrdinalIgnoreCase))
            {
                p.Kill(entireProcessTree: true);
                p.WaitForExit(2500);
            }
        }
        catch { }
    }

    public static bool HasEstablishedClient(int port)
    {
        try
        {
            var conns = IPGlobalProperties.GetIPGlobalProperties().GetActiveTcpConnections();
            return conns.Any(c =>
                c.State == TcpState.Established
                && c.LocalEndPoint.Address.Equals(System.Net.IPAddress.Loopback)
                && c.LocalEndPoint.Port == port);
        }
        catch
        {
            return false;
        }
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
        for (int candidate = preferred; candidate <= MaxManagedPort; candidate++)
        {
            if (!IsLoopbackPortOpen(candidate))
                return candidate;
        }
        return preferred;
    }
}
