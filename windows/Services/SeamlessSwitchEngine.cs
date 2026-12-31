using System.Diagnostics;
using System.Net.NetworkInformation;
using System.Net.Sockets;
using System.Text.Json;

namespace CodexDeck.Services;

public enum AutoRelayStrategy
{
    ResetFirst,
    PriorityOrder,
    DepletedOnly
}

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

    // MARK: - Anti-Ban Safety Guardrails & Real-Time Local Exhaustion Detector

    public sealed record LocalExhaustionSignal(
        string? AccountKey,
        string FilePath,
        double OccurredAt,
        bool HitPrimary,
        bool HitSecondary,
        string? ErrorMessage)
    {
        public string DedupKey => $"{FilePath}|{(long)OccurredAt}";
    }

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
                    if (File.GetLastWriteTimeUtc(file) >= thresholdUtc && !IsSessionTailIdleOrExhausted(file))
                        return true;
                }
                catch { }
            }
        }
        return false;
    }

    public static bool IsSessionTailIdleOrExhausted(string filePath)
    {
        var lines = ReadTailLines(filePath, 16_384);
        if (lines is null) return false;
        for (int i = lines.Length - 1; i >= 0; i--)
        {
            var trimmed = lines[i].Trim();
            if (string.IsNullOrEmpty(trimmed)) continue;
            try
            {
                using var doc = JsonDocument.Parse(trimmed);
                var root = doc.RootElement;
                if (!root.TryGetProperty("type", out var tEl)) continue;
                var type = tEl.GetString() ?? "";
                if (type == "event_msg" && root.TryGetProperty("payload", out var pay) && pay.ValueKind == JsonValueKind.Object)
                {
                    var pt = pay.TryGetProperty("type", out var ptEl) ? ptEl.GetString() ?? "" : "";
                    if (pt is "task_complete" or "turn_aborted") return true;
                    if (pt is "error" or "warning")
                    {
                        var low = trimmed.ToLowerInvariant();
                        if (low.Contains("usage limit") || low.Contains("usage_limit") || low.Contains("rate_limit")) return true;
                    }
                    if (pt == "token_count")
                    {
                        if (pay.TryGetProperty("rate_limits", out var rl) && rl.ValueKind == JsonValueKind.Object)
                        {
                            var limId = rl.TryGetProperty("limit_id", out var lid) ? lid.GetString() ?? "codex" : "codex";
                            if (limId == "codex")
                            {
                                double pUsed = TryGetUsedPercent(rl, "primary");
                                double sUsed = TryGetUsedPercent(rl, "secondary");
                                if (pUsed >= 100.0 || sUsed >= 100.0) return true;
                            }
                        }
                        continue;
                    }
                    return false;
                }
                if (type == "response_item") return false;
            }
            catch { }
        }
        return false;
    }

    public static LocalExhaustionSignal? DetectRecentExhaustionSignal(
        double withinSeconds = 180,
        DateTimeOffset? now = null,
        IEnumerable<string>? roots = null,
        IReadOnlyList<AccountInfo>? accounts = null)
    {
        var refNow = now ?? DateTimeOffset.UtcNow;
        var thresholdUtc = refNow.UtcDateTime.AddSeconds(-withinSeconds);
        double cutoffTs = refNow.ToUnixTimeSeconds() - withinSeconds;
        var scanRoots = roots ?? TokenStatsService.DefaultSessionRoots();
        var recent = new List<(string Path, DateTime MtimeUtc)>();

        foreach (var root in scanRoots)
        {
            if (!Directory.Exists(root)) continue;
            try
            {
                foreach (var f in Directory.EnumerateFiles(root, "*.jsonl", SearchOption.AllDirectories))
                {
                    try
                    {
                        var mt = File.GetLastWriteTimeUtc(f);
                        if (mt >= thresholdUtc) recent.Add((f, mt));
                    }
                    catch { }
                }
            }
            catch { }
        }
        if (recent.Count == 0) return null;
        recent.Sort((a, b) => b.MtimeUtc.CompareTo(a.MtimeUtc));

        foreach (var item in recent.Take(3))
        {
            var lines = ReadTailLines(item.Path, 24_576);
            if (lines is null) continue;
            bool hitPrimary = false, hitSecondary = false, hitHas5h = false;
            double? hit5hReset = null, hitWkReset = null;
            string? errMsg = null;
            double eventTs = 0;

            for (int i = lines.Length - 1; i >= 0; i--)
            {
                var trimmed = lines[i].Trim();
                if (string.IsNullOrEmpty(trimmed)) continue;
                try
                {
                    using var doc = JsonDocument.Parse(trimmed);
                    var root = doc.RootElement;
                    if (!root.TryGetProperty("type", out var tEl) || tEl.GetString() != "event_msg") continue;
                    if (!root.TryGetProperty("payload", out var pay) || pay.ValueKind != JsonValueKind.Object) continue;
                    var pt = pay.TryGetProperty("type", out var ptEl) ? ptEl.GetString() ?? "" : "";
                    double ts = new DateTimeOffset(item.MtimeUtc, TimeSpan.Zero).ToUnixTimeSeconds();
                    if (root.TryGetProperty("timestamp", out var tsEl) && DateTimeOffset.TryParse(tsEl.GetString(), out var dto))
                        ts = dto.ToUnixTimeSeconds();
                    if (ts < cutoffTs) continue;

                    if (pt is "task_complete" or "error")
                    {
                        string? msg = null;
                        if (pay.TryGetProperty("error", out var errObj) && errObj.ValueKind == JsonValueKind.Object && errObj.TryGetProperty("message", out var em))
                            msg = em.GetString();
                        else if (pay.TryGetProperty("message", out var pm))
                            msg = pm.GetString();
                        if (!string.IsNullOrEmpty(msg))
                        {
                            var low = msg.ToLowerInvariant();
                            if (low.Contains("usage limit") || low.Contains("usage_limit") || low.Contains("rate_limit"))
                            {
                                errMsg = msg;
                                eventTs = Math.Max(eventTs, ts);
                            }
                        }
                    }
                    else if (pt == "token_count" && pay.TryGetProperty("rate_limits", out var rl) && rl.ValueKind == JsonValueKind.Object)
                    {
                        var limId = rl.TryGetProperty("limit_id", out var lid) ? lid.GetString() ?? "codex" : "codex";
                        if (limId != "codex") continue;
                        double pUsed = TryGetUsedPercent(rl, "primary");
                        double sUsed = TryGetUsedPercent(rl, "secondary");
                        if (pUsed >= 100.0 || sUsed >= 100.0)
                        {
                            if (pUsed >= 100.0) hitPrimary = true;
                            if (sUsed >= 100.0) hitSecondary = true;
                            bool hasP = rl.TryGetProperty("primary", out var pri) && pri.ValueKind == JsonValueKind.Object;
                            bool hasS = rl.TryGetProperty("secondary", out var sec) && sec.ValueKind == JsonValueKind.Object;
                            int pWin = hasP && pri.TryGetProperty("window_minutes", out var pw) && pw.TryGetInt32(out var pwv) ? pwv : 300;
                            int sWin = hasS && sec.TryGetProperty("window_minutes", out var sw) && sw.TryGetInt32(out var swv) ? swv : 10080;
                            hitHas5h = hasP && pWin <= 600;
                            hit5hReset = hitHas5h && pri.TryGetProperty("resets_at", out var pr) && pr.TryGetDouble(out var prv) ? prv : null;
                            double? sReset = hasS && sWin >= 1440 && sec.TryGetProperty("resets_at", out var sr) && sr.TryGetDouble(out var srv) ? srv : null;
                            double? pWkReset = hasP && pWin >= 1440 && pri.TryGetProperty("resets_at", out var pwr) && pwr.TryGetDouble(out var pwrv) ? pwrv : null;
                            hitWkReset = sReset ?? pWkReset;
                            eventTs = Math.Max(eventTs, ts);
                        }
                        if (pUsed < 100.0 && sUsed < 100.0 && errMsg is null) break;
                    }
                }
                catch { }
            }

            if (hitPrimary || hitSecondary || errMsg is not null)
            {
                var rawKey = ReadSessionAccountKey(item.Path);
                var resolvedKey = accounts is { Count: > 0 }
                    ? QuotaHistoryService.ResolveSampleAccountKey(rawKey, hitHas5h, hit5hReset, hitWkReset, accounts)
                    : rawKey;
                return new LocalExhaustionSignal(
                    resolvedKey,
                    item.Path,
                    eventTs > 0 ? eventTs : new DateTimeOffset(item.MtimeUtc, TimeSpan.Zero).ToUnixTimeSeconds(),
                    hitPrimary || errMsg is not null,
                    hitSecondary,
                    errMsg);
            }
        }
        return null;
    }

    private static double TryGetUsedPercent(JsonElement rl, string prop)
    {
        if (rl.TryGetProperty(prop, out var sub) && sub.ValueKind == JsonValueKind.Object
            && sub.TryGetProperty("used_percent", out var up) && up.TryGetDouble(out var v))
            return v;
        return 0;
    }

    private static string[]? ReadTailLines(string path, int maxBytes)
    {
        try
        {
            using var fs = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite);
            long start = Math.Max(0, fs.Length - maxBytes);
            fs.Seek(start, SeekOrigin.Begin);
            var buf = new byte[(int)(fs.Length - start)];
            int read = fs.Read(buf, 0, buf.Length);
            if (read <= 0) return null;
            var lines = System.Text.Encoding.UTF8.GetString(buf, 0, read).Split('\n');
            return start > 0 && lines.Length > 1 ? lines[1..] : lines;
        }
        catch { return null; }
    }

    private static string? ReadSessionAccountKey(string path)
    {
        try
        {
            using var sr = new StreamReader(new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite));
            var first = sr.ReadLine();
            if (string.IsNullOrEmpty(first)) return null;
            using var doc = JsonDocument.Parse(first);
            var root = doc.RootElement;
            if (!root.TryGetProperty("type", out var tEl) || tEl.GetString() != "session_meta") return null;
            if (!root.TryGetProperty("payload", out var pay) || pay.ValueKind != JsonValueKind.Object) return null;
            var uid = pay.TryGetProperty("creator_user_id", out var u) ? u.GetString() : null;
            var aid = pay.TryGetProperty("creator_account_id", out var a) ? a.GetString() : null;
            return !string.IsNullOrEmpty(uid) && !string.IsNullOrEmpty(aid) ? $"{uid}::{aid}" : null;
        }
        catch { return null; }
    }

    public static AutoRelayStrategy ParseStrategy(string? raw) => (raw ?? "").ToLowerInvariant() switch
    {
        "priorityorder" => AutoRelayStrategy.PriorityOrder,
        "depletedonly" => AutoRelayStrategy.DepletedOnly,
        _ => AutoRelayStrategy.ResetFirst
    };

    public static string StrategyKey(AutoRelayStrategy s) => s switch
    {
        AutoRelayStrategy.PriorityOrder => "priorityOrder",
        AutoRelayStrategy.DepletedOnly => "depletedOnly",
        _ => "resetFirst"
    };

    public static double EffectiveResetTimestamp(AccountInfo acc, DateTimeOffset now)
    {
        double nowTs = now.ToUnixTimeSeconds();
        var deadlines = new List<double>(2);
        bool hasUsable5h = (acc.FiveHourRemaining ?? 0) > 0 && (acc.WeeklyRemaining ?? 100) > 0;
        if (hasUsable5h)
        {
            deadlines.Add(acc.FiveHourResetsAt is double r5 && r5 > nowTs ? r5 : nowTs + 5 * 3600);
        }
        if ((acc.WeeklyRemaining ?? 0) > 0)
        {
            if (acc.WeeklyResetsAt is double rw && rw > nowTs)
                deadlines.Add(rw);
            else if (!hasUsable5h)
                deadlines.Add(nowTs + 7 * 86400);
        }
        return deadlines.Count > 0 ? deadlines.Min() : nowTs + 7 * 86400;
    }

    public static bool IsAccountExhausted(AccountInfo acc) =>
        acc.FiveHourRemaining == 0
        || acc.WeeklyRemaining == 0
        || (acc.HeadlineRemaining is int h && h <= 0);

    public static bool IsHealthyWithQuota(AccountInfo acc, int minRemaining = 1) =>
        !acc.NeedsRelogin && !IsAccountExhausted(acc) && (acc.HeadlineRemaining ?? 100) >= minRemaining;

    private static List<AccountInfo> RankCandidates(
        IEnumerable<AccountInfo> candidates,
        AutoRelayStrategy strategy,
        string? preferredAccountKey,
        DateTimeOffset now)
    {
        return strategy switch
        {
            AutoRelayStrategy.ResetFirst => candidates
                .OrderBy(a => Math.Floor(EffectiveResetTimestamp(a, now) / 60.0))
                .ThenByDescending(a => a.HeadlineRemaining ?? 0)
                .ToList(),
            AutoRelayStrategy.PriorityOrder => candidates
                .OrderByDescending(a => !string.IsNullOrEmpty(preferredAccountKey) && a.UniqueId == preferredAccountKey)
                .ThenBy(a => a.Number)
                .ThenByDescending(a => a.HeadlineRemaining ?? 0)
                .ToList(),
            _ => candidates
                .OrderByDescending(a => a.HeadlineRemaining ?? 0)
                .ToList()
        };
    }

    public static AutoRelayDecision EvaluateAutoRelay(
        bool enabled,
        List<AccountInfo> accounts,
        List<double> recentRelayTimestamps,
        bool sessionBusy,
        DateTimeOffset? now = null,
        AutoRelayStrategy strategy = AutoRelayStrategy.ResetFirst,
        string? preferredAccountKey = null,
        int triggerThresholdPercent = 0,
        int minBackupPercent = 25,
        double minCooldownSeconds = 15 * 60,
        int maxRelaysPerHour = 2,
        double exhaustedCooldownSeconds = 60,
        string? activeAccountKeyOverride = null)
    {
        if (!enabled) return new(AutoRelayOutcomeKind.NotNeeded);
        AccountInfo? active = null;
        if (!string.IsNullOrEmpty(activeAccountKeyOverride))
            active = accounts.FirstOrDefault(a => a.UniqueId == activeAccountKeyOverride || a.AccountKey == activeAccountKeyOverride);
        active ??= accounts.FirstOrDefault(a => a.Active);
        if (active is null || active.NeedsRelogin) return new(AutoRelayOutcomeKind.NotNeeded);

        var refNow = now ?? DateTimeOffset.UtcNow;
        double nowTs = refNow.ToUnixTimeSeconds();
        int activeHead = active.HeadlineRemaining ?? 100;
        bool exhausted = IsAccountExhausted(active) || activeHead <= triggerThresholdPercent;
        var lastHour = recentRelayTimestamps.Where(t => nowTs - t < 3600).ToList();
        int healthyPoolCount = accounts.Count(a => IsHealthyWithQuota(a, 1));

        AutoRelayDecision? CheckGuardrails(bool isExhausted)
        {
            int effectiveCap = isExhausted
                ? Math.Max(maxRelaysPerHour, Math.Min(12, Math.Max(4, healthyPoolCount + 1)))
                : maxRelaysPerHour;
            double effectiveCooldown = isExhausted ? exhaustedCooldownSeconds : minCooldownSeconds;

            if (lastHour.Count >= effectiveCap)
                return new(AutoRelayOutcomeKind.Blocked, null, $"风控保护：1 小时内自动切号已达上限（{effectiveCap} 次）");
            if (lastHour.Count > 0)
            {
                double latest = lastHour.Max();
                if (nowTs - latest < effectiveCooldown)
                {
                    int secs = (int)Math.Ceiling(effectiveCooldown - (nowTs - latest));
                    var waitStr = secs >= 60 ? $"约 {Math.Max(1, (int)Math.Ceiling(secs / 60.0))} 分钟" : $"{Math.Max(1, secs)} 秒";
                    return new(AutoRelayOutcomeKind.Blocked, null, $"风控冷却中（还需等待 {waitStr}）");
                }
            }
            if (sessionBusy)
                return new(AutoRelayOutcomeKind.Blocked, null, isExhausted
                    ? "当前账号已耗尽，待输出收尾后自动切号"
                    : "检测到任务仍在运行，待空闲后自动优先消耗");
            return null;
        }

        if (exhausted)
        {
            var pool = accounts.Where(a => a.UniqueId != active.UniqueId && IsHealthyWithQuota(a, 1));
            var target = RankCandidates(pool, strategy, preferredAccountKey, refNow).FirstOrDefault();
            if (target is null)
                return new(AutoRelayOutcomeKind.Blocked, null, "其他账号也暂无可用余量");
            if (CheckGuardrails(true) is AutoRelayDecision blocked)
                return blocked;
            return new(AutoRelayOutcomeKind.ShouldRelay, target, $"{active.DisplayName} 已用完（0%），自动接力");
        }

        if (strategy == AutoRelayStrategy.DepletedOnly)
            return new(AutoRelayOutcomeKind.NotNeeded);

        if (strategy == AutoRelayStrategy.ResetFirst)
        {
            var pool = accounts.Where(a => a.UniqueId != active.UniqueId && IsHealthyWithQuota(a, minBackupPercent));
            var best = RankCandidates(pool, AutoRelayStrategy.ResetFirst, preferredAccountKey, refNow).FirstOrDefault();
            if (best is null) return new(AutoRelayOutcomeKind.NotNeeded);

            bool activeHas5h = (active.FiveHourRemaining ?? 0) > 0 && (active.WeeklyRemaining ?? 100) > 0;
            bool bestHas5h = (best.FiveHourRemaining ?? 0) > 0 && (best.WeeklyRemaining ?? 100) > 0;
            double activeReset = EffectiveResetTimestamp(active, refNow);
            double bestReset = EffectiveResetTimestamp(best, refNow);
            bool shouldPreempt = (bestHas5h && !activeHas5h) || (activeReset - bestReset >= 3 * 3600);
            if (!shouldPreempt) return new(AutoRelayOutcomeKind.NotNeeded);

            if (CheckGuardrails(false) is AutoRelayDecision blocked)
                return blocked;
            var reason = bestHas5h && !activeHas5h
                ? $"重置优先：先消耗 {best.DisplayName} 的 5h 刷新额度"
                : $"重置优先：{best.DisplayName} 更快重置，优先消耗";
            return new(AutoRelayOutcomeKind.ShouldRelay, best, reason);
        }

        // PriorityOrder
        var prioPool = accounts.Where(a => a.UniqueId != active.UniqueId && IsHealthyWithQuota(a, minBackupPercent)).ToList();
        if (prioPool.Count == 0) return new(AutoRelayOutcomeKind.NotNeeded);
        var allHealthy = new List<AccountInfo> { active };
        allHealthy.AddRange(prioPool);
        var top = RankCandidates(allHealthy, AutoRelayStrategy.PriorityOrder, preferredAccountKey, refNow).FirstOrDefault();
        if (top is null || top.UniqueId == active.UniqueId) return new(AutoRelayOutcomeKind.NotNeeded);

        if (CheckGuardrails(false) is AutoRelayDecision blockedPrio)
            return blockedPrio;
        bool isPinned = !string.IsNullOrEmpty(preferredAccountKey) && top.UniqueId == preferredAccountKey;
        var prioReason = isPinned
            ? $"顺位优先：回归主力 {top.DisplayName} 优先消耗"
            : $"顺位优先：优先消耗顺位靠前的 {top.DisplayName}";
        return new(AutoRelayOutcomeKind.ShouldRelay, top, prioReason);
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
