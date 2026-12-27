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

/// 持久化的本地托管 `codex app-server` 状态，支持 App 更新重启后无损接管活跃连接，以及瞬间清理孤儿进程释放会话锁。
struct PersistedSeamlessServer: Codable, Equatable {
    let pid: Int32
    let port: Int
    let startedAt: TimeInterval
}

/// 跨平台官方合法无感切号引擎（macOS）：
/// 1. 托管官方原版 `codex app-server --listen ws://127.0.0.1:<port>` 本地回环服务（仅监听 127.0.0.1，零外网暴露）；
/// 2. 启动 ChatGPT/Codex 桌面端时注入官方原生环境变量 `CODEX_APP_SERVER_WS_URL=ws://127.0.0.1:<port>`，
///    使桌面端自动切换至官方 `WebsocketTransport`（其 `supportsReconnect() == true`）；
/// 3. 切号时：`codex-auth switch` 换好 `auth.json` → 彻底清理旧后端进程树并原地重启后台 `codex app-server`（~0.5–2 秒）→
///    桌面端窗口**完全不关闭、不闪退、不丢打开的界面**，自动重连新后端并立即生效新账号与新额度；
/// 4. **孤儿进程零残留机制**：持久化 `(pid, port)`，启动时自动接管仍有桌面端连接的活跃后端并立刻清扫无连接的孤儿后端，
///    桌面端退出时立刻关闭后端释放所有会话独占锁，彻底杜绝“已在另一个应用中打开”锁死问题；
/// 5. 内置 5 道防封号护栏：仅在触底（≤5% 或归零）时触发、检查最近会话空闲避免打断运行中的任务、
///    每小时最多 2 次冷却限频、绝不改写官方二进制/不碰内部未公开注入模式、严格走原版 OAuth 与 TLS 指纹。
final class SeamlessSwitchEngine {
    static let defaultPort = 18791
    static let maxManagedPort = 18815

    static var stateFileURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/LumoCodexDeck/seamless-server.json")
    }

    private let lock = NSLock()
    private var serverProcess: Process?
    private var managedPid: Int32?
    private var activePort: Int = SeamlessSwitchEngine.defaultPort
    private var lastSpawnedAt: Date = .distantPast
    private var launchedDesktopInSeamlessMode = false
    private let customStateURL: URL?

    init(stateFileURL: URL? = nil) {
        self.customStateURL = stateFileURL
    }

    private var resolvedStateURL: URL {
        customStateURL ?? Self.stateFileURL
    }

    var port: Int {
        lock.lock()
        defer { lock.unlock() }
        return activePort
    }

    var currentPid: Int32? {
        lock.lock()
        defer { lock.unlock() }
        return serverProcess?.isRunning == true ? serverProcess?.processIdentifier : managedPid
    }

    var wsURLString: String {
        "ws://127.0.0.1:\(port)"
    }

    /// 查找官方原版 `codex` 二进制：优先复用已安装的 Codex.app / ChatGPT.app 内置官方同版本 `codex-cli`，其次系统安装的 `codex`。
    static func resolveOfficialCodexBinary() -> String? {
        let fm = FileManager.default
        let appRoots = [
            CodexService.chatGPTAppURL.path,
            "/Applications/ChatGPT.app",
            "/Applications/Codex.app"
        ]
        for root in appRoots {
            let bundled = "\(root)/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex"
            if fm.isExecutableFile(atPath: bundled) { return bundled }
        }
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
        let nodeReplCandidates = [
            "\(CodexService.chatGPTAppURL.path)/Contents/Resources/cua_node/bin/node_repl",
            "/Applications/ChatGPT.app/Contents/Resources/cua_node/bin/node_repl",
            "/Applications/Codex.app/Contents/Resources/cua_node/bin/node_repl"
        ]
        if let nodeRepl = nodeReplCandidates.first(where: { fm.isExecutableFile(atPath: $0) }) {
            args.append(contentsOf: [
                "--plugin-mcp-launch-cwd", "unified-computer-use@openai-bundled", "cua_repl", home,
                "--mcp-launch-cwd", "node_repl", nodeRepl, home,
                "--mcp-launch-cwd", "artifact_session", nodeRepl, home
            ])
        }
        return args
    }

    /// 检测本地托管的 `codex app-server`（无论是当前进程拉起还是更新重启后接管）是否存活且 TCP 端口可连。
    func isServerRunning() -> Bool {
        lock.lock()
        let proc = serverProcess
        let pid = managedPid
        let p = activePort
        lock.unlock()
        if let proc, proc.isRunning {
            return Self.isLoopbackPortOpen(p)
        }
        if let pid, Self.isManagedCodexProcess(pid: pid, expectedPort: p) {
            return Self.isLoopbackPortOpen(p)
        }
        return false
    }

    /// 检查当前运行中的 ChatGPT 桌面端是否正在使用本无感通道。
    /// 通过实际托管状态 + 本地回环端口存活 + ChatGPT 运行态综合判断；若刚启动超过 15 秒则进一步核实是否有真实 TCP 连接。
    func isDesktopAttachedToSeamless() -> Bool {
        lock.lock()
        let launched = launchedDesktopInSeamlessMode
        let p = activePort
        let spawnedAt = lastSpawnedAt
        lock.unlock()
        guard isServerRunning(), !CodexService.runningChatGPTApps().isEmpty else { return false }
        if launched && Date().timeIntervalSince(spawnedAt) < 15 {
            return true
        }
        if Self.hasEstablishedClient(onPort: p) {
            lock.lock()
            launchedDesktopInSeamlessMode = true
            lock.unlock()
            return true
        }
        return false
    }

    /// 启动时对账与孤儿清扫：
    /// 1. 扫描持久化的 `seamless-server.json` 与本机 18791–18815 端口范围内遗留的托管 `codex app-server`；
    /// 2. 若某个后端当前**仍有 ChatGPT 客户端 ESTABLISHED 连接**，自动无损接管该 `(pid, port)`，绝不打断正在运行的对话；
    /// 3. 任何**无客户端连接**的遗留/重复孤儿后端立即连同子进程树彻底终止，彻底释放会话锁（防止“已在另一个应用中打开”）。
    @discardableResult
    func reconcileExistingServersOnStartup() -> Bool {
        var candidates: [(pid: Int32, port: Int)] = []
        if let saved = loadPersistedState(), Self.isManagedCodexProcess(pid: saved.pid, expectedPort: saved.port) {
            candidates.append((saved.pid, saved.port))
        }
        for found in Self.discoverManagedServers() {
            if !candidates.contains(where: { $0.pid == found.pid }) {
                candidates.append(found)
            }
        }
        guard !candidates.isEmpty else {
            clearPersistedState()
            return false
        }

        var adopted: (pid: Int32, port: Int)? = nil
        let desktopAlive = !CodexService.runningChatGPTApps().isEmpty
        for item in candidates {
            if adopted == nil && desktopAlive && Self.hasEstablishedClient(onPort: item.port) {
                adopted = item
            } else {
                Self.terminateManagedPID(item.pid, expectedPort: item.port)
            }
        }

        if let kept = adopted {
            lock.lock()
            self.managedPid = kept.pid
            self.activePort = kept.port
            self.launchedDesktopInSeamlessMode = true
            self.lastSpawnedAt = Date().addingTimeInterval(-30)
            lock.unlock()
            savePersistedState(PersistedSeamlessServer(pid: kept.pid, port: kept.port, startedAt: Date().timeIntervalSince1970))
            return true
        } else {
            clearPersistedState()
            return false
        }
    }

    /// 当 ChatGPT 桌面端退出或无任何活跃连接时，立即停止托管后端并释放全部会话独占锁。
    /// 若桌面端仍在连接使用中，则保持存活避免中断任务。
    @discardableResult
    func stopServerIfUnattached(forceWhenNoDesktop: Bool = true) -> Bool {
        lock.lock()
        let p = activePort
        let spawnedAt = lastSpawnedAt
        let hasManaged = (serverProcess?.isRunning == true) || (managedPid != nil)
        lock.unlock()
        guard hasManaged else { return false }

        // 刚刚拉起桌面端的 12 秒宽限期内不误杀，等待 Electron 完成 WebSocket 握手
        if Date().timeIntervalSince(spawnedAt) < 12 && !CodexService.runningChatGPTApps().isEmpty {
            return false
        }

        let noDesktop = forceWhenNoDesktop && CodexService.runningChatGPTApps().isEmpty
        if noDesktop || !Self.hasEstablishedClient(onPort: p) {
            stopServer()
            return true
        }
        return false
    }

    /// 确保本地 WebSocket `codex app-server` 已启动就绪，返回监听端口。
    @discardableResult
    func ensureServerRunning(preferredPort: Int = SeamlessSwitchEngine.defaultPort) throws -> Int {
        if isServerRunning() {
            return port
        }
        // 拉起新后端前，先彻底清扫任何已断开连接的孤儿后端，避免多开锁冲突与端口漂移
        _ = reconcileExistingServersOnStartup()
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
    /// 先彻底终止旧后端及其子进程树释放全部会话锁，再立刻原地拉起，并保留无感接入态与重连宽限期，桌面端窗口不关闭、自动重连生效新账号！
    func hotRestartBackend() throws {
        guard let codexBin = Self.resolveOfficialCodexBinary() else {
            throw CodexServiceError.commandFailed("未找到官方 Codex 内核")
        }
        lock.lock()
        let wasAttached = launchedDesktopInSeamlessMode
        let targetPort = activePort
        lock.unlock()

        stopServer()
        // 留出 150ms 给内核释放 TCP 端口监听与文件锁
        Thread.sleep(forTimeInterval: 0.15)
        try spawnServer(codexBinary: codexBin, port: targetPort)

        if wasAttached {
            lock.lock()
            launchedDesktopInSeamlessMode = true
            lastSpawnedAt = Date()
            lock.unlock()
        }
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
                env.removeValue(forKey: "CODEX_APP_SERVER_FORCE_CLI")
                config.environment = env

                NSWorkspace.shared.openApplication(at: CodexService.chatGPTAppURL, configuration: config) { _, error in
                    if let error {
                        DispatchQueue.main.async { completion(.failure(error)) }
                        return
                    }
                    self.lock.lock()
                    self.launchedDesktopInSeamlessMode = true
                    self.lastSpawnedAt = Date()
                    self.lock.unlock()
                    DispatchQueue.main.async { completion(.success(p)) }
                }
            } catch {
                DispatchQueue.main.async { completion(.failure(error)) }
            }
        }
    }

    /// 彻底停止本地托管的 `codex app-server` 及其全部子进程树（确保零残留、释放全部会话锁）。
    func stopServer() {
        lock.lock()
        let proc = serverProcess
        let pid = proc?.processIdentifier ?? managedPid
        let p = activePort
        serverProcess = nil
        managedPid = nil
        launchedDesktopInSeamlessMode = false
        lock.unlock()

        if let pid, pid > 0 {
            Self.terminateManagedPID(pid, expectedPort: p)
        }
        if let proc, proc.isRunning {
            proc.terminate()
            let deadline = Date().addingTimeInterval(1.0)
            while proc.isRunning && Date() < deadline {
                Thread.sleep(forTimeInterval: 0.05)
            }
            if proc.isRunning {
                kill(proc.processIdentifier, SIGKILL)
            }
        }
        clearPersistedState()
    }

    private func spawnServer(codexBinary: String, port: Int) throws {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: codexBinary)
        proc.arguments = Self.buildAppServerArguments(port: port)

        var env = ProcessInfo.processInfo.environment
        env.removeValue(forKey: "OPENAI_API_KEY")
        proc.environment = env

        let nullHandle = FileHandle.nullDevice
        proc.standardInput = nullHandle
        proc.standardOutput = nullHandle
        proc.standardError = nullHandle

        try proc.run()
        let pid = proc.processIdentifier

        // 轮询等待 WebSocket 端口就绪（最长 8 秒）
        let deadline = Date().addingTimeInterval(8)
        while Date() < deadline {
            if !proc.isRunning {
                throw CodexServiceError.commandFailed("官方 app-server 启动后意外退出（退出码 \(proc.terminationStatus)）")
            }
            if Self.isLoopbackPortOpen(port) {
                let nowTs = Date()
                lock.lock()
                self.serverProcess = proc
                self.managedPid = pid
                self.activePort = port
                self.lastSpawnedAt = nowTs
                lock.unlock()
                savePersistedState(PersistedSeamlessServer(pid: pid, port: port, startedAt: nowTs.timeIntervalSince1970))
                return
            }
            Thread.sleep(forTimeInterval: 0.08)
        }

        Self.terminateManagedPID(pid, expectedPort: port)
        throw CodexServiceError.commandFailed("等待本地 WebSocket app-server 就绪超时")
    }

    // MARK: - Persistence & Process-Tree Management

    private func loadPersistedState() -> PersistedSeamlessServer? {
        guard let data = try? Data(contentsOf: resolvedStateURL),
              let state = try? JSONDecoder().decode(PersistedSeamlessServer.self, from: data) else {
            return nil
        }
        return state
    }

    private func savePersistedState(_ state: PersistedSeamlessServer) {
        let fm = FileManager.default
        let dir = resolvedStateURL.deletingLastPathComponent()
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true,
                                attributes: [.posixPermissions: 0o700])
        guard let data = try? JSONEncoder().encode(state) else { return }
        try? data.write(to: resolvedStateURL, options: .atomic)
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: resolvedStateURL.path)
    }

    private func clearPersistedState() {
        try? FileManager.default.removeItem(at: resolvedStateURL)
    }

    /// 扫描当前系统中由本工具拉起的 `codex ... app-server --listen ws://127.0.0.1:<port>` 进程（端口限定在 18791–18815）。
    static func discoverManagedServers() -> [(pid: Int32, port: Int)] {
        let out = runQuickCommand("/bin/ps", ["-axo", "pid=,args="])
        guard !out.isEmpty else { return [] }
        var results: [(Int32, Int)] = []
        for rawLine in out.split(separator: "\n") {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard line.contains("app-server"), line.contains("--listen ws://127.0.0.1:") else { continue }
            guard let spaceIdx = line.firstIndex(where: { $0.isWhitespace }),
                  let pid = Int32(line[..<spaceIdx]),
                  let range = line.range(of: "--listen ws://127.0.0.1:") else { continue }
            let after = line[range.upperBound...]
            let digits = after.prefix { $0.isNumber }
            if let port = Int(digits), port >= defaultPort && port <= maxManagedPort {
                results.append((pid, port))
            }
        }
        return results
    }

    /// 校验指定 PID 确实仍为我们的 `codex app-server --listen ws://127.0.0.1:<port>`（绝不误杀系统复用的其他 PID）。
    static func isManagedCodexProcess(pid: Int32, expectedPort: Int) -> Bool {
        guard pid > 1, kill(pid, 0) == 0 else { return false }
        let args = runQuickCommand("/bin/ps", ["-p", "\(pid)", "-o", "args="])
        return args.contains("app-server") && args.contains("--listen ws://127.0.0.1:\(expectedPort)")
    }

    /// 检查 `127.0.0.1:<port>` 上当前是否有真实 `ESTABLISHED` TCP 客户端（即桌面端正在连接使用）。
    static func hasEstablishedClient(onPort port: Int) -> Bool {
        let out = runQuickCommand("/usr/sbin/lsof", ["-nP", "-iTCP:\(port)", "-sTCP:ESTABLISHED"])
        return out.contains("ESTABLISHED")
    }

    /// 先校验 PID 身份，再优雅终止主进程与全部子进程树（`SIGTERM` → 1.5s 后 `SIGKILL` 兜底），彻底释放会话独占锁。
    static func terminateManagedPID(_ pid: Int32, expectedPort: Int) {
        guard isManagedCodexProcess(pid: pid, expectedPort: expectedPort) else { return }
        let children = childPIDs(of: pid)
        for c in children { kill(c, SIGTERM) }
        kill(pid, SIGTERM)

        let deadline = Date().addingTimeInterval(1.5)
        while Date() < deadline && kill(pid, 0) == 0 {
            Thread.sleep(forTimeInterval: 0.05)
        }
        if kill(pid, 0) == 0 {
            let remainingChildren = childPIDs(of: pid)
            for c in remainingChildren { kill(c, SIGKILL) }
            kill(pid, SIGKILL)
            let killDeadline = Date().addingTimeInterval(0.5)
            while Date() < killDeadline && kill(pid, 0) == 0 {
                Thread.sleep(forTimeInterval: 0.04)
            }
        }
    }

    private static func childPIDs(of parentPid: Int32) -> [Int32] {
        let out = runQuickCommand("/usr/bin/pgrep", ["-P", "\(parentPid)"])
        return out.split(separator: "\n").compactMap { Int32($0.trimmingCharacters(in: .whitespaces)) }
    }

    private static func runQuickCommand(_ path: String, _ args: [String]) -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        do {
            try p.run()
        } catch {
            return ""
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return String(data: data, encoding: .utf8) ?? ""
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

        let nowTs = now.timeIntervalSince1970
        let lastHour = recentRelayTimestamps.filter { nowTs - $0 < 3600 }
        if lastHour.count >= maxRelaysPerHour {
            return .blocked(reason: "风控保护：1 小时内自动接力已达上限（\(maxRelaysPerHour) 次）")
        }
        if let latest = lastHour.max(), nowTs - latest < minCooldownSeconds {
            let waitMins = max(1, Int(ceil((minCooldownSeconds - (nowTs - latest)) / 60)))
            return .blocked(reason: "风控冷却中（还需等待约 \(waitMins) 分钟）")
        }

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
        for candidate in preferred...maxManagedPort {
            if !isLoopbackPortOpen(candidate) {
                return candidate
            }
        }
        return preferred
    }
}
