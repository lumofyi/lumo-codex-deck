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

/// 智能号池自动调度策略（零新增封号风险：全部基于空闲间隙 + 官方无感通道，绝不做反代轮询或假刷请求）。
enum AutoRelayStrategy: String, CaseIterable, Equatable {
    case resetFirst = "resetFirst"       // 重置优先：优先消耗 5h 等最快重置窗口，用完(0%)自动切备用号，刷新后空闲回切
    case priorityOrder = "priorityOrder" // 顺位优先：优先消耗指定星标账号/顺位靠前账号，用完(0%)自动接力，回满空闲回切
    case depletedOnly = "depletedOnly"   // 用完再切：仅当前账号用完(0%)时自动无感切换到健康备用号

    var title: String {
        switch self {
        case .resetFirst: return "重置优先"
        case .priorityOrder: return "顺位优先"
        case .depletedOnly: return "用完再切"
        }
    }

    var shortHint: String {
        switch self {
        case .resetFirst: return "用完(0%)自动切 · 空闲优先消耗最快重置号"
        case .priorityOrder: return "用完(0%)自动切 · 空闲优先消耗指定主力号"
        case .depletedOnly: return "当前账号用完(0%)时自动无感切至健康备用号"
        }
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

/// 本地会话日志实时捕获到的额度耗尽（100% / usage limit）信号。
struct LocalExhaustionSignal: Equatable {
    let accountKey: String?
    let filePath: String
    let occurredAt: TimeInterval
    let hitPrimary: Bool
    let hitSecondary: Bool
    let errorMessage: String?

    var dedupKey: String {
        "\(filePath)|\(Int(occurredAt))"
    }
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
    private var graceDeadline: Date = .distantPast
    private var isTransitioning = false
    private var launchedDesktopInSeamlessMode = false
    private let customStateURL: URL?

    init(stateFileURL: URL? = nil) {
        self.customStateURL = stateFileURL
    }

    /// 当正在接入无感通道、重启旧桌面端或热重载后端（及随后 25 秒握手宽限期）时返回 `true`。
    /// 此期间绝不允许退出监听或后台巡检误杀刚刚启动的 `codex app-server`！
    var isTransitioningOrInGracePeriod: Bool {
        lock.lock()
        defer { lock.unlock() }
        return isTransitioning || Date() < graceDeadline
    }

    /// 供单元测试与内部流程显式设置过渡/宽限保护窗口。
    func beginTransition(graceSeconds: TimeInterval = 30) {
        lock.lock()
        isTransitioning = true
        let next = Date().addingTimeInterval(graceSeconds)
        if next > graceDeadline { graceDeadline = next }
        lock.unlock()
    }

    func endTransition(extendGraceSeconds: TimeInterval = 25) {
        lock.lock()
        isTransitioning = false
        if extendGraceSeconds > 0 {
            let next = Date().addingTimeInterval(extendGraceSeconds)
            if next > graceDeadline { graceDeadline = next }
        } else {
            graceDeadline = .distantPast
        }
        lock.unlock()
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

    /// 轻量级零 Socket 存活检测（供 SwiftUI 高频渲染使用，绝不在主线程频繁向 WebSocket 端口发起空 TCP 连接）。
    func isServerProcessAlive() -> Bool {
        lock.lock()
        let proc = serverProcess
        let pid = managedPid
        lock.unlock()
        if let proc, proc.isRunning {
            return true
        }
        if let pid, pid > 1, kill(pid, 0) == 0 {
            return true
        }
        return false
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
    /// 通过实际托管状态 + 本地回环端口存活 + ChatGPT 运行态综合判断；过渡/宽限期内直接视为活跃，避免握手尚未完成时闪回未接入。
    func isDesktopAttachedToSeamless() -> Bool {
        lock.lock()
        let launched = launchedDesktopInSeamlessMode
        let p = activePort
        let spawnedAt = lastSpawnedAt
        let transitioning = isTransitioning
        let grace = graceDeadline
        lock.unlock()
        guard isServerProcessAlive(), !CodexService.runningChatGPTApps().isEmpty else { return false }
        if transitioning || Date() < grace || (launched && Date().timeIntervalSince(spawnedAt) < 25) {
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
    /// 若正处于启动/重启/热切过渡期或 25 秒握手宽限期，或桌面端仍在连接使用中，则绝不误杀！
    @discardableResult
    func stopServerIfUnattached(forceWhenNoDesktop: Bool = true) -> Bool {
        lock.lock()
        let p = activePort
        let spawnedAt = lastSpawnedAt
        let transitioning = isTransitioning
        let grace = graceDeadline
        let hasManaged = (serverProcess?.isRunning == true) || (managedPid != nil)
        lock.unlock()
        guard hasManaged else { return false }

        // 铁律：正在重启旧桌面端、拉起新桌面端或热重载后端期间（含 25 秒握手宽限），
        // 即使瞬间 runningChatGPTApps() 为空，也绝不能杀掉刚拉起的后端（根治 ECONNREFUSED 127.0.0.1:18791）！
        if transitioning || Date() < grace {
            return false
        }
        if Date().timeIntervalSince(spawnedAt) < 20 && !CodexService.runningChatGPTApps().isEmpty {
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
        if isServerRunning() && Self.isServerHTTPReady(port: port) {
            return port
        }
        // 拉起新后端前，先彻底清扫任何已断开连接的孤儿后端，避免多开锁冲突与端口漂移
        _ = reconcileExistingServersOnStartup()
        if isServerRunning() && Self.isServerHTTPReady(port: port) {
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
    /// 先彻底终止旧后端及其子进程树释放全部会话锁，再立刻原地拉起（失败自动重试一次），
    /// 全程持有过渡锁防止被后台巡检误杀，桌面端窗口不关闭、自动重连生效新账号！
    func hotRestartBackend() throws {
        guard let codexBin = Self.resolveOfficialCodexBinary() else {
            throw CodexServiceError.commandFailed("未找到官方 Codex 内核")
        }
        lock.lock()
        let wasAttached = launchedDesktopInSeamlessMode
        let targetPort = activePort
        lock.unlock()

        beginTransition(graceSeconds: 30)
        var succeeded = false
        defer {
            endTransition(extendGraceSeconds: succeeded ? 25 : 0)
        }

        stopServer(preserveTransition: true)
        // 留出 200ms 给内核释放 TCP 端口监听与文件锁
        Thread.sleep(forTimeInterval: 0.20)
        do {
            try spawnServer(codexBinary: codexBin, port: targetPort)
        } catch {
            // 若旧端口刚处于短暂 TIME_WAIT / 退出收尾，延迟 0.6s 原端口重试一次，防止客户端连不上原 WS 地址
            Thread.sleep(forTimeInterval: 0.60)
            try spawnServer(codexBinary: codexBin, port: targetPort)
        }

        succeeded = true
        if wasAttached {
            lock.lock()
            launchedDesktopInSeamlessMode = true
            lastSpawnedAt = Date()
            lock.unlock()
        }
    }

    /// 以官方 WebSocket 通道启动（或一次性重启切入）ChatGPT 桌面端。
    /// 正确顺序（根治 ECONNREFUSED 竞态）：
    /// 1. 立即上过渡锁（30s 宽限），阻断 `didTerminateApplicationNotification` 与后台巡检误杀；
    /// 2. 先优雅关闭旧普通模式 ChatGPT 并等待完全退出（释放全部 `~/.codex` 会话与 SQLite 锁）；
    /// 3. 再启动官方 `codex app-server` 并等待 `/readyz` HTTP 就绪；
    /// 4. 最后注入 `CODEX_APP_SERVER_WS_URL` 启动新桌面端并续期 25 秒握手宽限。
    func launchDesktopWithSeamlessChannel(restartIfAlreadyRunning: Bool, completion: @escaping (Result<Int, Error>) -> Void) {
        beginTransition(graceSeconds: 35)
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let running = CodexService.runningChatGPTApps()
                if !running.isEmpty && !restartIfAlreadyRunning && self.isDesktopAttachedToSeamless() {
                    let existingPort = self.port
                    self.endTransition(extendGraceSeconds: 10)
                    DispatchQueue.main.async {
                        CodexService.activateChatGPT()
                        completion(.success(existingPort))
                    }
                    return
                }

                // 1) 必须先退出旧普通模式桌面端，避免它退出时触发清理通知，也避免新旧后端抢占 ~/.codex 文件锁
                if !running.isEmpty {
                    for app in running { app.terminate() }
                    let deadline = Date().addingTimeInterval(6)
                    while Date() < deadline && !CodexService.runningChatGPTApps().isEmpty {
                        Thread.sleep(forTimeInterval: 0.12)
                    }
                    if !CodexService.runningChatGPTApps().isEmpty {
                        self.endTransition(extendGraceSeconds: 0)
                        throw CodexServiceError.commandFailed("ChatGPT 未能在 6 秒内退出，请保存工作后重试切入无感通道")
                    }
                    Thread.sleep(forTimeInterval: 0.25)
                }

                // 2) 旧桌面端已彻底退出，现在拉起本地官方 WebSocket app-server 并等待 /readyz 真正就绪
                let p = try self.ensureServerRunning()

                // 3) 拉起桌面端前最后一次实检后端存活且端口已就绪，杜绝向桌面端传入死端口
                guard self.isServerProcessAlive() && Self.isServerHTTPReady(port: p) else {
                    self.stopServer()
                    self.endTransition(extendGraceSeconds: 0)
                    throw CodexServiceError.commandFailed("本地 WebSocket 后端未能稳定就绪，已中止重启以避免报错")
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
                        self.stopServer()
                        self.endTransition(extendGraceSeconds: 0)
                        DispatchQueue.main.async { completion(.failure(error)) }
                        return
                    }
                    self.lock.lock()
                    self.launchedDesktopInSeamlessMode = true
                    self.lastSpawnedAt = Date()
                    self.lock.unlock()
                    self.endTransition(extendGraceSeconds: 25)
                    DispatchQueue.main.async { completion(.success(p)) }
                }
            } catch {
                self.endTransition(extendGraceSeconds: 0)
                DispatchQueue.main.async { completion(.failure(error)) }
            }
        }
    }

    /// 彻底停止本地托管的 `codex app-server` 及其全部子进程树（确保零残留、释放全部会话锁）。
    func stopServer(preserveTransition: Bool = false) {
        lock.lock()
        let proc = serverProcess
        let pid = proc?.processIdentifier ?? managedPid
        let p = activePort
        serverProcess = nil
        managedPid = nil
        launchedDesktopInSeamlessMode = false
        if !preserveTransition {
            isTransitioning = false
            graceDeadline = .distantPast
        }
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

        // 轮询等待 WebSocket 端口监听且 /readyz HTTP 真正就绪（最长 15 秒，兼容冷启动 3–6 秒耗时）
        let deadline = Date().addingTimeInterval(15)
        while Date() < deadline {
            if !proc.isRunning {
                throw CodexServiceError.commandFailed("官方 app-server 启动后意外退出（退出码 \(proc.terminationStatus)）")
            }
            if Self.isServerHTTPReady(port: port) {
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
            Thread.sleep(forTimeInterval: 0.12)
        }

        Self.terminateManagedPID(pid, expectedPort: port)
        throw CodexServiceError.commandFailed("等待本地 WebSocket app-server 就绪超时（15 秒）")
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

    /// 检查本地 `~/.codex/sessions` 是否刚刚有**仍在持续生成/执行工具中**的活跃写入：
    /// 若某文件 45 秒内有写入，再读末尾 12 KB 判断最后一事件是否已经是 `task_complete` / `turn_aborted` / 触顶报错；
    /// 已结束或已撞上限的会话绝不误判为“忙碌”，确保用完（0%）后 3–8 秒内秒速无感接力！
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
                    if !isSessionTailIdleOrExhausted(fileURL: fileURL) {
                        return true
                    }
                }
            }
        }
        return false
    }

    /// 检查会话文件末尾最后一个有效事件是否已结束（`task_complete` / `turn_aborted`）或撞上额度上限报错。
    static func isSessionTailIdleOrExhausted(fileURL: URL) -> Bool {
        guard let lines = readTailLines(fileURL: fileURL, maxBytes: 16_384) else { return false }
        for line in lines.reversed() {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { continue }
            guard let data = trimmed.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let type = obj["type"] as? String else { continue }
            if type == "event_msg", let payload = obj["payload"] as? [String: Any],
               let pt = payload["type"] as? String {
                if pt == "task_complete" || pt == "turn_aborted" {
                    return true
                }
                if pt == "error" || pt == "warning" {
                    let low = trimmed.lowercased()
                    if low.contains("usage limit") || low.contains("usage_limit") || low.contains("rate_limit") {
                        return true
                    }
                }
                if pt == "token_count" {
                    if let rl = payload["rate_limits"] as? [String: Any],
                       (rl["limit_id"] as? String ?? "codex") == "codex" {
                        let pUsed = (rl["primary"] as? [String: Any])?["used_percent"] as? Double ?? 0
                        let sUsed = (rl["secondary"] as? [String: Any])?["used_percent"] as? Double ?? 0
                        if pUsed >= 100.0 || sUsed >= 100.0 {
                            return true
                        }
                    }
                    continue
                }
                // 其它活跃事件说明仍在运行中
                return false
            }
            if type == "response_item" {
                return false
            }
        }
        return false
    }

    /// 纯本地毫秒级实时撞上限探测器（零网络、零 API 请求、零封号风险）：
    /// 扫描过去 `withinSeconds`（默认 180 秒）内修改过的最近 3 条 `.jsonl` 末尾 24 KB，
    /// 实时捕捉 `rate_limits.used_percent >= 100` 或 `task_complete.error` 中的 `"hit your usage limit"`，
    /// 彻底消除 5 分钟 API 轮询盲区，实现撞上限 3–8 秒内秒级感知！
    static func detectRecentExhaustionSignal(
        withinSeconds: TimeInterval = 180,
        now: Date = Date(),
        roots: [URL]? = nil,
        accounts: [AccountInfo] = []
    ) -> LocalExhaustionSignal? {
        let fm = FileManager.default
        let scanRoots = roots ?? TokenStatsService.defaultSessionRoots
        let threshold = now.addingTimeInterval(-withinSeconds)
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .contentModificationDateKey]

        var recentFiles: [(url: URL, mtime: Date)] = []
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
                      let mtime = vals.contentModificationDate,
                      mtime >= threshold else { continue }
                recentFiles.append((fileURL, mtime))
            }
        }
        guard !recentFiles.isEmpty else { return nil }
        recentFiles.sort { $0.mtime > $1.mtime }

        let cutoffTs = threshold.timeIntervalSince1970
        for item in recentFiles.prefix(3) {
            guard let lines = readTailLines(fileURL: item.url, maxBytes: 24_576) else { continue }
            var hitPrimary = false
            var hitSecondary = false
            var hitHas5h = false
            var hit5hReset: TimeInterval?
            var hitWkReset: TimeInterval?
            var errMsg: String?
            var eventTs: TimeInterval = 0

            for line in lines.reversed() {
                let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.isEmpty { continue }
                guard let data = trimmed.data(using: .utf8),
                      let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      (obj["type"] as? String) == "event_msg",
                      let payload = obj["payload"] as? [String: Any],
                      let pt = payload["type"] as? String else { continue }

                let ts = TiboService.parseDate(obj["timestamp"])?.timeIntervalSince1970 ?? item.mtime.timeIntervalSince1970
                guard ts >= cutoffTs else { continue }

                if pt == "task_complete" || pt == "error" {
                    if let errObj = payload["error"] as? [String: Any],
                       let msg = errObj["message"] as? String {
                        let low = msg.lowercased()
                        if low.contains("usage limit") || low.contains("usage_limit") || low.contains("rate_limit") {
                            errMsg = msg
                            eventTs = max(eventTs, ts)
                        }
                    } else if let msg = payload["message"] as? String {
                        let low = msg.lowercased()
                        if low.contains("usage limit") || low.contains("usage_limit") || low.contains("rate_limit") {
                            errMsg = msg
                            eventTs = max(eventTs, ts)
                        }
                    }
                } else if pt == "token_count",
                          let rl = payload["rate_limits"] as? [String: Any],
                          (rl["limit_id"] as? String ?? "codex") == "codex" {
                    let pDict = rl["primary"] as? [String: Any]
                    let sDict = rl["secondary"] as? [String: Any]
                    let pUsed = (pDict?["used_percent"] as? Double) ?? 0
                    let sUsed = (sDict?["used_percent"] as? Double) ?? 0
                    let pWin = (pDict?["window_minutes"] as? NSNumber)?.intValue
                    let sWin = (sDict?["window_minutes"] as? NSNumber)?.intValue
                    let isP5h = pDict != nil && ((pWin ?? 300) <= 600)
                    let isPWk = pDict != nil && ((pWin ?? 0) >= 1440)
                    let isSWk = sDict != nil && ((sWin ?? 10080) >= 1440)
                    if pUsed >= 100.0 || sUsed >= 100.0 {
                        if pUsed >= 100.0 { hitPrimary = true }
                        if sUsed >= 100.0 { hitSecondary = true }
                        hitHas5h = isP5h
                        hit5hReset = isP5h ? (pDict?["resets_at"] as? NSNumber)?.doubleValue : nil
                        hitWkReset = isSWk ? (sDict?["resets_at"] as? NSNumber)?.doubleValue : (isPWk ? (pDict?["resets_at"] as? NSNumber)?.doubleValue : nil)
                        eventTs = max(eventTs, ts)
                    }
                    // 如果在最新一条 codex rate_limits 里发现尚未触顶且没有后续报错，则该会话正常
                    if pUsed < 100.0 && sUsed < 100.0 && errMsg == nil {
                        break
                    }
                }
            }

            if hitPrimary || hitSecondary || errMsg != nil {
                let rawKey = readSessionAccountKey(fileURL: item.url)
                let resolvedKey = accounts.isEmpty
                    ? rawKey
                    : QuotaHistoryService.resolveSampleAccountKey(
                        originalAccountKey: rawKey,
                        hasFiveHourWindow: hitHas5h,
                        fiveHourResetsAt: hit5hReset,
                        weeklyResetsAt: hitWkReset,
                        accounts: accounts
                    )
                return LocalExhaustionSignal(
                    accountKey: resolvedKey,
                    filePath: item.url.path,
                    occurredAt: eventTs > 0 ? eventTs : item.mtime.timeIntervalSince1970,
                    hitPrimary: hitPrimary || errMsg != nil,
                    hitSecondary: hitSecondary,
                    errorMessage: errMsg
                )
            }
        }
        return nil
    }

    private static func readTailLines(fileURL: URL, maxBytes: UInt64) -> [String]? {
        guard let fh = try? FileHandle(forReadingFrom: fileURL) else { return nil }
        defer { try? fh.close() }
        let fileSize = (try? fh.seekToEnd()) ?? 0
        guard fileSize > 0 else { return nil }
        let start = fileSize > maxBytes ? fileSize - maxBytes : 0
        try? fh.seek(toOffset: start)
        guard let data = try? fh.readToEnd(),
              let text = String(data: data, encoding: .utf8) else { return nil }
        var lines = text.components(separatedBy: "\n")
        if start > 0 && !lines.isEmpty {
            lines.removeFirst() // 丢弃从字节中间截断的首行残片
        }
        return lines
    }

    private static func readSessionAccountKey(fileURL: URL) -> String? {
        guard let fh = try? FileHandle(forReadingFrom: fileURL) else { return nil }
        defer { try? fh.close() }
        guard let head = try? fh.read(upToCount: 4096),
              let text = String(data: head, encoding: .utf8),
              let firstLine = text.components(separatedBy: "\n").first,
              let data = firstLine.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              (obj["type"] as? String) == "session_meta",
              let payload = obj["payload"] as? [String: Any],
              let uid = payload["creator_user_id"] as? String, !uid.isEmpty,
              let aid = payload["creator_account_id"] as? String, !aid.isEmpty else {
            return nil
        }
        return "\(uid)::\(aid)"
    }

    /// 计算账号当前可用窗口的“最早过期/重置时间戳”：
    /// 取所有可用窗口（5h 与周额度）中最早到达的重置时间 `min(r5, rw)`，
    /// 确保「即将过期清仓的周额度账号」与「5h 短周期可再生账号」都能被精准识别并最先消耗。
    static func effectiveResetTimestamp(for account: AccountInfo, now: Date) -> TimeInterval {
        let nowTs = now.timeIntervalSince1970
        var deadlines: [TimeInterval] = []
        let hasUsable5h = (account.fiveHourRemaining ?? 0) > 0 && (account.weeklyRemaining ?? 100) > 0
        if hasUsable5h {
            if let r5 = account.fiveHourResetsAt, r5 > nowTs {
                deadlines.append(r5)
            } else {
                deadlines.append(nowTs + 5 * 3600)
            }
        }
        if (account.weeklyRemaining ?? 0) > 0 {
            if let rw = account.weeklyResetsAt, rw > nowTs {
                deadlines.append(rw)
            } else if !hasUsable5h {
                deadlines.append(nowTs + 7 * 86400)
            }
        }
        return deadlines.min() ?? (nowTs + 7 * 86400)
    }

    /// 账号当前是否已彻底耗尽（0%）：无阈值浪费，真正用完再切。
    static func isAccountExhausted(_ account: AccountInfo) -> Bool {
        if account.fiveHourRemaining == 0 || account.weeklyRemaining == 0 {
            return true
        }
        if let head = account.headlineRemaining, head <= 0 {
            return true
        }
        return false
    }

    /// 判断账号是否健康且仍有可用余量。
    static func isHealthyWithQuota(_ account: AccountInfo, minRemaining: Int = 1) -> Bool {
        guard !account.needsRelogin, !isAccountExhausted(account) else { return false }
        let head = account.headlineRemaining ?? 100
        return head >= minRemaining
    }

    /// 按策略对候选健康账号排定优先消耗顺序。
    private static func rankCandidates(
        _ candidates: [AccountInfo],
        strategy: AutoRelayStrategy,
        preferredAccountKey: String?,
        now: Date
    ) -> [AccountInfo] {
        switch strategy {
        case .resetFirst:
            return candidates.sorted { a, b in
                let ra = effectiveResetTimestamp(for: a, now: now)
                let rb = effectiveResetTimestamp(for: b, now: now)
                if abs(ra - rb) >= 60 { return ra < rb }
                return (a.headlineRemaining ?? 0) > (b.headlineRemaining ?? 0)
            }
        case .priorityOrder:
            return candidates.sorted { a, b in
                let aPref = (preferredAccountKey != nil && a.uniqueID == preferredAccountKey)
                let bPref = (preferredAccountKey != nil && b.uniqueID == preferredAccountKey)
                if aPref != bPref { return aPref }
                if a.number != b.number { return a.number < b.number }
                return (a.headlineRemaining ?? 0) > (b.headlineRemaining ?? 0)
            }
        case .depletedOnly:
            return candidates.sorted { ($0.headlineRemaining ?? 0) > ($1.headlineRemaining ?? 0) }
        }
    }

    /// 核心智能号池调度 + 防封号风控决策器（兼容 2–50+ 超多账号高强度消耗场景）：
    /// 1. 零阈值浪费：当前账号真正用完（0%）时，立即按策略切到最佳健康备用号；
    ///    真正耗尽（0%）采用轻量防重冷却（60s）与按池规模自适应上限，连续猛蹬多个快过期账号绝不卡死；
    /// 2. 主动优先消耗（仅在 `resetFirst` / `priorityOrder` 且会话空闲时）：
    ///    - `resetFirst`：当有健康账号（余量 ≥25% 防乒乓）比当前号重置显著更早，空闲自动无感切入优先消耗；
    ///    - `priorityOrder`：当顺位更靠前/星标优先账号健康且余量 ≥25%，空闲自动无感回切；
    ///    主动抢占严格执行 `minCooldownSeconds`（15m）与 `maxRelaysPerHour`（2次/小时），杜绝乒乓震荡与风控异常。
    static func evaluateAutoRelay(
        enabled: Bool,
        accounts: [AccountInfo],
        recentRelayTimestamps: [TimeInterval],
        sessionBusy: Bool,
        now: Date = Date(),
        strategy: AutoRelayStrategy = .resetFirst,
        preferredAccountKey: String? = nil,
        triggerThresholdPercent: Int = 0,
        minBackupPercent: Int = 25,
        minCooldownSeconds: TimeInterval = 15 * 60,
        maxRelaysPerHour: Int = 2,
        exhaustedCooldownSeconds: TimeInterval = 60,
        activeAccountKeyOverride: String? = nil
    ) -> AutoRelayDecision {
        guard enabled else { return .notNeeded }
        let active: AccountInfo? = {
            if let ov = activeAccountKeyOverride,
               let hit = accounts.first(where: { $0.uniqueID == ov || $0.accountKey == ov }) {
                return hit
            }
            return accounts.first(where: \.active)
        }()
        guard let active, !active.needsRelogin else {
            return .notNeeded
        }
        let activeHead = active.headlineRemaining ?? 100
        let exhausted = isAccountExhausted(active) || activeHead <= triggerThresholdPercent

        let nowTs = now.timeIntervalSince1970
        let lastHour = recentRelayTimestamps.filter { nowTs - $0 < 3600 }
        let healthyPoolCount = accounts.filter { isHealthyWithQuota($0, minRemaining: 1) }.count

        func checkGuardrails(isExhausted: Bool) -> AutoRelayDecision? {
            let effectiveCap = isExhausted
                ? max(maxRelaysPerHour, min(12, max(4, healthyPoolCount + 1)))
                : maxRelaysPerHour
            let effectiveCooldown = isExhausted ? exhaustedCooldownSeconds : minCooldownSeconds

            if lastHour.count >= effectiveCap {
                return .blocked(reason: "风控保护：1 小时内自动切号已达上限（\(effectiveCap) 次）")
            }
            if let latest = lastHour.max(), nowTs - latest < effectiveCooldown {
                let waitSecs = Int(ceil(effectiveCooldown - (nowTs - latest)))
                let waitStr = waitSecs >= 60 ? "约 \(max(1, Int(ceil(Double(waitSecs) / 60)))) 分钟" : "\(max(1, waitSecs)) 秒"
                return .blocked(reason: "风控冷却中（还需等待 \(waitStr)）")
            }
            if sessionBusy {
                return .blocked(reason: isExhausted
                    ? "当前账号已耗尽，待输出收尾后自动切号"
                    : "检测到任务仍在运行，待空闲后自动优先消耗")
            }
            return nil
        }

        // 路径 1：当前账号已用完（0%）→ 按策略选择任意可用健康备用号（最低只需 >0% 即可接力，绝不浪费）
        if exhausted {
            let pool = accounts.filter { $0.uniqueID != active.uniqueID && isHealthyWithQuota($0, minRemaining: 1) }
            let ranked = rankCandidates(pool, strategy: strategy, preferredAccountKey: preferredAccountKey, now: now)
            guard let target = ranked.first else {
                return .blocked(reason: "其他账号也暂无可用余量")
            }
            if let blocked = checkGuardrails(isExhausted: true) {
                return blocked
            }
            let reason = "\(active.displayName) 已用完（0%），自动接力"
            return .shouldRelay(target: target, reason: reason)
        }

        // 路径 2：当前账号尚有余量 → 仅在「重置优先」或「顺位优先」策略下检查是否应空闲切换优先消耗
        switch strategy {
        case .depletedOnly:
            return .notNeeded

        case .resetFirst:
            let pool = accounts.filter { $0.uniqueID != active.uniqueID && isHealthyWithQuota($0, minRemaining: minBackupPercent) }
            let ranked = rankCandidates(pool, strategy: .resetFirst, preferredAccountKey: preferredAccountKey, now: now)
            guard let best = ranked.first else { return .notNeeded }
            let activeHas5h = (active.fiveHourRemaining ?? 0) > 0 && (active.weeklyRemaining ?? 100) > 0
            let bestHas5h = (best.fiveHourRemaining ?? 0) > 0 && (best.weeklyRemaining ?? 100) > 0
            let activeReset = effectiveResetTimestamp(for: active, now: now)
            let bestReset = effectiveResetTimestamp(for: best, now: now)
            // 优先消耗判定：目标有 5h 可再生窗口而当前仅周额度，或目标重置早于当前 ≥ 3 小时
            let shouldPreempt = (bestHas5h && !activeHas5h) || (activeReset - bestReset >= 3 * 3600)
            guard shouldPreempt else { return .notNeeded }
            if let blocked = checkGuardrails(isExhausted: false) {
                return blocked
            }
            let reason = bestHas5h && !activeHas5h
                ? "重置优先：先消耗 \(best.displayName) 的 5h 刷新额度"
                : "重置优先：\(best.displayName) 更快重置，优先消耗"
            return .shouldRelay(target: best, reason: reason)

        case .priorityOrder:
            let pool = accounts.filter { $0.uniqueID != active.uniqueID && isHealthyWithQuota($0, minRemaining: minBackupPercent) }
            guard !pool.isEmpty else { return .notNeeded }
            let allHealthy = [active] + pool
            let ranked = rankCandidates(allHealthy, strategy: .priorityOrder, preferredAccountKey: preferredAccountKey, now: now)
            guard let best = ranked.first, best.uniqueID != active.uniqueID else { return .notNeeded }
            if let blocked = checkGuardrails(isExhausted: false) {
                return blocked
            }
            let isPinned = (preferredAccountKey != nil && best.uniqueID == preferredAccountKey)
            let reason = isPinned
                ? "顺位优先：回归主力 \(best.displayName) 优先消耗"
                : "顺位优先：优先消耗顺位靠前的 \(best.displayName)"
            return .shouldRelay(target: best, reason: reason)
        }
    }

    // MARK: - Loopback TCP & HTTP Readiness Helpers

    /// 通过极轻量本地回环 HTTP 请求检查 `http://127.0.0.1:<port>/readyz` 是否真正开始应答，
    /// 确保 WebSocket 服务已完成初始化并可被 Electron 一次连上（兼容无 `/readyz` 的旧版 CLI，任何有效 HTTP 响应头均视为就绪）。
    static func isServerHTTPReady(port: Int) -> Bool {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { close(fd) }

        var tv = timeval(tv_sec: 0, tv_usec: 400_000)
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
        guard res == 0 else { return false }

        let req = "GET /readyz HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\nConnection: close\r\n\r\n"
        let sent = req.withCString { ptr in
            send(fd, ptr, strlen(ptr), 0)
        }
        guard sent > 0 else { return false }

        var buf = [UInt8](repeating: 0, count: 64)
        let n = recv(fd, &buf, buf.count, 0)
        guard n >= 12, let head = String(bytes: buf[0..<n], encoding: .ascii) else { return false }
        return head.hasPrefix("HTTP/1.")
    }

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
