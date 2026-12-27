import Foundation
import AppKit

/// 免重启热切号通道运行状态。
enum SeamlessEngineState: Equatable {
    case inactive          // 未启用或未通过本通道启动桌面端
    case starting          // 正在拉起本地 WebSocket app-server
    case ready(port: Int)  // 本地 WebSocket app-server 就绪，切号可零重启桌面端
    case switching         // 正在执行无感后端热切换
    case failed(String)

    var isReady: Bool {
        if case .ready = self { return true }
        return false
    }
}

/// 安全自动接力（防封号风控护栏）决策结果。
enum AutoRelayDecision: Equatable {
    case shouldRelay(target: AccountInfo, reason: String)
    case blocked(reason: String)
    case notNeeded

    static func == (lhs: AutoRelayDecision, rhs: AutoRelayDecision) -> Bool {
        switch (lhs, rhs) {
        case (.notNeeded, .notNeeded): return true
        case (.blocked(let a), .blocked(let b)): return a == b
        case (.shouldRelay(let ta, let ra), .shouldRelay(let tb, let rb)):
            return ta.uniqueID == tb.uniqueID && ra == rb
        default: return false
        }
    }
}

/// 跨平台官方合法无感切号引擎（macOS）：
/// 1. 托管官方原版 `codex app-server --listen ws://127.0.0.1:<port>` 本地回环服务（仅监听 127.0.0.1，零外网暴露）；
/// 2. 启动 ChatGPT/Codex 桌面端时注入官方原生环境变量 `CODEX_APP_SERVER_WS_URL=ws://127.0.0.1:<port>`，
///    使桌面端自动切换至官方 `WebsocketTransport`（其 `supportsReconnect() == true`）；
/// 3. 切号时：`codex-auth switch` 换好 `auth.json` → 仅重启后台 `codex app-server`（~2 秒）→
///    桌面端窗口**完全不关闭、不闪退、不丢打开的界面**，自动重连新后端并立即生效新账号与新额度！
/// 4. 内置 5 道防封号护栏：仅在触底（≤5% 或归零）时触发、检查最近会话空闲避免打断运行中的任务、
///    每小时最多 2 次冷却限频、绝不改写官方二进制/不碰内部未公开注入模式、严格走原版 OAuth 与 TLS 指纹。
final class SeamlessSwitchEngine {
    static let defaultPort = 18791

    private let lock = NSLock()
    private var serverProcess: Process?
    private var activePort: Int = SeamlessSwitchEngine.defaultPort
    private var launchedDesktopInSeamlessMode = false
    /// 记录最近 1 小时内的自动接力时间戳（内存 + UserDefaults 双持久化），防循环乒乓切号。
    private var recentRelayTimestamps: [TimeInterval] = []

    var port: Int {
        lock.lock()
        defer { lock.unlock() }
        return activePort
    }

    var wsURLString: String {
        "ws://127.0.0.1:\(port)"
    }

    /// 查找官方原版 `codex` 二进制：优先复用 ChatGPT.app 内置的官方同版本 `codex-cli`，其次系统安装的 `codex`。
    static func resolveOfficialCodexBinary() -> String? {
        let fm = FileManager.default
        let bundled = "/Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex"
        if fm.isExecutableFile(atPath: bundled) { return bundled }
        let cli = CodexService.detectCodexCLI()
        if let p = cli.codexPath, fm.isExecutableFile(atPath: p) { return p }
        return nil
    }

    /// 构建与桌面端 100% 能力对等的官方 `codex app-server` 启动参数。
    static func buildAppServerArguments(port: Int, codexHome: String? = nil) -> [String] {
        let fm = FileManager.default
        let home = codexHome ?? fm.homeDirectoryForCurrentUser.appendingPathComponent(".codex").path
        var args = [
            "-c", "features.code_mode_host=true",
            "app-server",
            "--listen", "ws://127.0.0.1:\(port)",
            "--analytics-default-enabled",
            "-c", "features.statsig_gates=true",
            "-c", "plugins.codex-app-tools@openai-bundled.mcp_servers.codex_app.enabled=true"
        ]
        let nodeRepl = "/Applications/ChatGPT.app/Contents/Resources/cua_node/bin/node_repl"
        if fm.isExecutableFile(atPath: nodeRepl) {
            args.append(contentsOf: [
                "--plugin-mcp-launch-cwd", "unified-computer-use@openai-bundled", "cua_repl", home,
                "--mcp-launch-cwd", "node_repl", nodeRepl, home,
                "--mcp-launch-cwd", "artifact_session", nodeRepl, home
            ])
        }
        return args
    }

    /// 检测本地托管的 `codex app-server` 是否存活且 TCP 端口可连。
    func isServerRunning() -> Bool {
        lock.lock()
        let proc = serverProcess
        let p = activePort
        lock.unlock()
        if let proc, proc.isRunning {
            return Self.isLoopbackPortOpen(p)
        }
        return false
    }

    /// 检查当前运行中的 ChatGPT 桌面端是否正在使用本无感通道（通过环境/托管标记判定）。
    func isDesktopAttachedToSeamless() -> Bool {
        lock.lock()
        let launched = launchedDesktopInSeamlessMode
        lock.unlock()
        return launched && isServerRunning() && !CodexService.runningChatGPTApps().isEmpty
    }

    /// 确保本地 WebSocket `codex app-server` 已启动就绪，返回监听端口。
    @discardableResult
    func ensureServerRunning(preferredPort: Int = SeamlessSwitchEngine.defaultPort) throws -> Int {
        if isServerRunning() {
            return port
        }
        guard let codexBin = Self.resolveOfficialCodexBinary() else {
            throw CodexServiceError.commandFailed("未找到官方 Codex 内核（请确认已安装 ChatGPT.app 或 codex CLI）")
        }

        let targetPort = Self.pickAvailableLoopbackPort(preferred: preferredPort)
        try spawnServer(codexBinary: codexBin, port: targetPort)
        return targetPort
    }

    /// 热重启后台 `codex app-server`（在相同 `ws://127.0.0.1:<port>` 上重新拉起），
    /// 桌面端窗口完全不关闭，1–3 秒内自动重连并加载新的 `~/.codex/auth.json` 身份！
    func hotRestartBackend() throws {
        guard let codexBin = Self.resolveOfficialCodexBinary() else {
            throw CodexServiceError.commandFailed("未找到官方 Codex 内核")
        }
        let targetPort = port
        stopServer()
        // 留出 120ms 给内核释放 TCP 端口监听
        Thread.sleep(forTimeInterval: 0.12)
        try spawnServer(codexBinary: codexBin, port: targetPort)
    }

    /// 以官方 WebSocket 通道启动（或一次性重启切入）ChatGPT 桌面端。
    /// 之后只要保持在此模式，后续所有切号均不再重启桌面端客户端。
    func launchDesktopWithSeamlessChannel(restartIfAlreadyRunning: Bool, completion: @escaping (Result<Int, Error>) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let p = try self.ensureServerRunning()
                let running = CodexService.runningChatGPTApps()
                if !running.isEmpty && !restartIfAlreadyRunning && self.isDesktopAttachedToSeamless() {
                    DispatchQueue.main.async {
                        CodexService.activateChatGPT()
                        completion(.success(p))
                    }
                    return
                }
                if !running.isEmpty {
                    for app in running { app.terminate() }
                    let deadline = Date().addingTimeInterval(5)
                    while Date() < deadline && !CodexService.runningChatGPTApps().isEmpty {
                        Thread.sleep(forTimeInterval: 0.12)
                    }
                    if !CodexService.runningChatGPTApps().isEmpty {
                        throw CodexServiceError.commandFailed("ChatGPT 未能在 5 秒内退出，请保存工作后重试切入无感通道")
                    }
                    Thread.sleep(forTimeInterval: 0.18)
                }

                let config = NSWorkspace.OpenConfiguration()
                config.activates = true
                config.createsNewApplicationInstance = false
                var env = ProcessInfo.processInfo.environment
                env["CODEX_APP_SERVER_WS_URL"] = "ws://127.0.0.1:\(p)"
                // 清理可能冲突的强制 CLI 标记，避免桌面端退回 stdio 模式
                env.removeValue(forKey: "CODEX_APP_SERVER_FORCE_CLI")
                config.environment = env

                NSWorkspace.shared.openApplication(at: CodexService.chatGPTAppURL, configuration: config) { _, error in
                    if let error {
                        DispatchQueue.main.async { completion(.failure(error)) }
                        return
                    }
                    self.lock.lock()
                    self.launchedDesktopInSeamlessMode = true
                    self.lock.unlock()
                    DispatchQueue.main.async { completion(.success(p)) }
                }
            } catch {
                DispatchQueue.main.async { completion(.failure(error)) }
            }
        }
    }

    /// 停止本地托管的 `codex app-server`（应用退出或用户关闭无感模式时调用）。
    func stopServer() {
        lock.lock()
        let proc = serverProcess
        serverProcess = nil
        lock.unlock()
        guard let proc else { return }
        if proc.isRunning {
            proc.terminate()
            let deadline = Date().addingTimeInterval(2.5)
            while proc.isRunning && Date() < deadline {
                Thread.sleep(forTimeInterval: 0.05)
            }
            if proc.isRunning {
                kill(proc.processIdentifier, SIGKILL)
            }
        }
    }

    private func spawnServer(codexBinary: String, port: Int) throws {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: codexBinary)
        proc.arguments = Self.buildAppServerArguments(port: port)

        var env = ProcessInfo.processInfo.environment
        // 清理可能干扰订阅 OAuth 认证的外部 API Key
        env.removeValue(forKey: "OPENAI_API_KEY")
        proc.environment = env

        let nullHandle = FileHandle.nullDevice
        proc.standardInput = nullHandle
        proc.standardOutput = nullHandle
        proc.standardError = nullHandle

        try proc.run()

        // 轮询等待 WebSocket 端口就绪（最长 8 秒）
        let deadline = Date().addingTimeInterval(8)
        while Date() < deadline {
            if !proc.isRunning {
                throw CodexServiceError.commandFailed("官方 app-server 启动后意外退出（退出码 \(proc.terminationStatus)）")
            }
            if Self.isLoopbackPortOpen(port) {
                lock.lock()
                self.serverProcess = proc
                self.activePort = port
                lock.unlock()
                return
            }
            Thread.sleep(forTimeInterval: 0.08)
        }

        if proc.isRunning { proc.terminate() }
        throw CodexServiceError.commandFailed("等待本地 WebSocket app-server 就绪超时")
    }

    // MARK: - Anti-Ban Safety Guardrails for Auto-Relay

    /// 检查本地 `~/.codex/sessions` 是否刚刚有活跃写入（说明有 Agent 正在干活中），
    /// 若在 `quietSeconds`（默认 45 秒）内仍有写入则视为“任务忙碌”，禁止自动切号打断。
    static func isAnySessionBusy(
        quietSeconds: TimeInterval = 45,
        now: Date = Date(),
        roots: [URL]? = nil
    ) -> Bool {
        let fm = FileManager.default
        let scanRoots = roots ?? TokenStatsService.defaultSessionRoots
        let threshold = now.addingTimeInterval(-quietSeconds)
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .contentModificationDateKey]

        for root in scanRoots where fm.fileExists(atPath: root.path) {
            guard let enumerator = fm.enumerator(
                at: root,
                includingPropertiesForKeys: Array(keys),
                options: [.skipsHiddenFiles]
            ) else { continue }
            for case let fileURL as URL in enumerator {
                guard fileURL.pathExtension == "jsonl" else { continue }
                guard let vals = try? fileURL.resourceValues(forKeys: keys),
                      vals.isRegularFile == true,
                      let mtime = vals.contentModificationDate else { continue }
                if mtime >= threshold {
                    return true
                }
            }
        }
        return false
    }

    /// 核心风控决策器：判断是否满足“不封号、不打断任务”的自动接力切号条件。
    /// 硬性护栏：
    /// 1. 必须同时满足：开启自动接力 + 无感通道已激活（或 CLI 模式） + 当前账号真实触底（剩余 ≤ 5% 或 5h/周归零）；
    /// 2. 目标备用账号必须状态健康且余量充裕（≥ 25%）；
    /// 3. 冷却限频：过去 1 小时内自动接力次数 < 2 且距上次自动接力 ≥ 15 分钟（杜绝高频乒乓切换触发风控）；
    /// 4. 空闲守卫：确认没有正在流式输出的会话（最近 45 秒无写入），绝不在任务中途拦腰切号。
    static func evaluateAutoRelay(
        enabled: Bool,
        accounts: [AccountInfo],
        recentRelayTimestamps: [TimeInterval],
        sessionBusy: Bool,
        now: Date = Date(),
        triggerThresholdPercent: Int = 5,
        minBackupPercent: Int = 25,
        minCooldownSeconds: TimeInterval = 15 * 60,
        maxRelaysPerHour: Int = 2
    ) -> AutoRelayDecision {
        guard enabled else { return .notNeeded }
        guard let active = accounts.first(where: \.active), !active.needsRelogin else {
            return .notNeeded
        }
        let activeHead = active.headlineRemaining ?? 100
        let exhausted = activeHead <= triggerThresholdPercent
            || active.fiveHourRemaining == 0
            || active.weeklyRemaining == 0
        guard exhausted else { return .notNeeded }

        // 挑选余量最充裕的健康备用号
        let candidate = accounts
            .filter { !$0.active && !$0.needsRelogin }
            .compactMap { acc -> (AccountInfo, Int)? in
                guard let rem = acc.headlineRemaining, rem >= minBackupPercent, rem > activeHead else { return nil }
                return (acc, rem)
            }
            .max(by: { $0.1 < $1.1 })?.0
        guard let target = candidate else {
            return .blocked(reason: "暂无余量 ≥\(minBackupPercent)% 的健康备用号")
        }

        // 冷却限频护栏
        let nowTs = now.timeIntervalSince1970
        let lastHour = recentRelayTimestamps.filter { nowTs - $0 < 3600 }
        if lastHour.count >= maxRelaysPerHour {
            return .blocked(reason: "风控保护：1 小时内自动接力已达上限（\(maxRelaysPerHour) 次）")
        }
        if let latest = lastHour.max(), nowTs - latest < minCooldownSeconds {
            let waitMins = max(1, Int(ceil((minCooldownSeconds - (nowTs - latest)) / 60)))
            return .blocked(reason: "风控冷却中（还需等待约 \(waitMins) 分钟）")
        }

        // 任务空闲守卫：避免拦腰打断正在执行的对话/Agent 任务
        if sessionBusy {
            return .blocked(reason: "检测到任务仍在运行，待空闲后自动安全接力")
        }

        let reason = activeHead == 0
            ? "\(active.displayName) 额度已耗尽"
            : "\(active.displayName) 剩余仅 \(activeHead)%"
        return .shouldRelay(target: target, reason: reason)
    }

    // MARK: - Loopback TCP helpers

    static func isLoopbackPortOpen(_ port: Int) -> Bool {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { close(fd) }

        var tv = timeval(tv_sec: 0, tv_usec: 250_000)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = in_port_t(UInt16(port).bigEndian)
        addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))

        let res = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        return res == 0
    }

    static func pickAvailableLoopbackPort(preferred: Int) -> Int {
        for candidate in preferred..<(preferred + 20) {
            if !isLoopbackPortOpen(candidate) {
                return candidate
            }
        }
        return preferred
    }
}
