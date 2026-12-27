import Foundation
import AppKit

struct AccountInfo {
    let number: Int
    let accountKey: String?
    let alias: String?
    let email: String
    let plan: String
    let active: Bool
    let primaryUsedPercent: Double?
    let primaryResetsAt: TimeInterval?
    let primaryWindowMinutes: Int?
    let secondaryUsedPercent: Double?
    let secondaryResetsAt: TimeInterval?
    let secondaryWindowMinutes: Int?
    let usageUpdatedAt: TimeInterval?
    let resetCredits: Int
    let needsRelogin: Bool
    let authIssue: String?

    init(number: Int,
         accountKey: String? = nil,
         alias: String?,
         email: String,
         plan: String,
         active: Bool,
         primaryUsedPercent: Double?,
         primaryResetsAt: TimeInterval?,
         primaryWindowMinutes: Int? = nil,
         secondaryUsedPercent: Double?,
         secondaryResetsAt: TimeInterval?,
         secondaryWindowMinutes: Int? = nil,
         usageUpdatedAt: TimeInterval?,
         resetCredits: Int = 0,
         needsRelogin: Bool = false,
         authIssue: String? = nil) {
        self.number = number
        self.accountKey = accountKey
        self.alias = alias
        self.email = email
        self.plan = plan
        self.active = active
        self.primaryUsedPercent = primaryUsedPercent
        self.primaryResetsAt = primaryResetsAt
        self.primaryWindowMinutes = primaryWindowMinutes
        self.secondaryUsedPercent = secondaryUsedPercent
        self.secondaryResetsAt = secondaryResetsAt
        self.secondaryWindowMinutes = secondaryWindowMinutes
        self.usageUpdatedAt = usageUpdatedAt
        self.resetCredits = resetCredits
        self.needsRelogin = needsRelogin
        self.authIssue = authIssue
    }

    var uniqueID: String {
        if let accountKey, !accountKey.isEmpty { return accountKey }
        if let alias, !alias.isEmpty { return "\(alias)|\(number)" }
        return "\(email)|\(number)"
    }

    var switchKey: String { alias.flatMap { $0.isEmpty ? nil : $0 } ?? email }

    func isVerifiedActive(in accounts: [AccountInfo]) -> Bool {
        let active = accounts.filter(\.active)
        guard active.count == 1, let current = active.first else { return false }
        if let key = accountKey, !key.isEmpty { return current.accountKey == key }
        let matches = accounts.filter { $0.email.caseInsensitiveCompare(email) == .orderedSame }
        return matches.count == 1 && matches[0].active
    }

    var displayName: String {
        if let alias, alias.lowercased().hasPrefix("account") {
            let suffix = String(alias.dropFirst("account".count))
            if !suffix.isEmpty, suffix.allSatisfy({ $0.isASCII && $0.isNumber }) {
                return "账号 " + suffix
            }
        }
        if let alias, !alias.isEmpty { return alias }
        return email
    }

    var planDisplay: String {
        switch plan.lowercased() {
        case "plus": return "Plus"
        case "pro": return "Pro"
        case "prolite": return "Pro Lite"
        case "team": return "Team"
        case "business": return "Business"
        case "enterprise": return "Enterprise"
        case "edu": return "Edu"
        case "free": return "Free"
        default: return plan.isEmpty ? "-" : plan.capitalized
        }
    }

    private var primaryIsWeekly: Bool {
        guard let minutes = primaryWindowMinutes else { return false }
        return minutes >= 1440
    }

    private var secondaryIsFiveHour: Bool {
        guard let minutes = secondaryWindowMinutes else { return false }
        return minutes > 0 && minutes < 1440
    }

    var hasFiveHourWindow: Bool {
        fiveHourUsedPercent != nil || (!primaryIsWeekly && primaryUsedPercent != nil) || secondaryIsFiveHour
    }

    var hasWeeklyWindow: Bool {
        weeklyUsedPercent != nil || primaryIsWeekly || (!secondaryIsFiveHour && secondaryUsedPercent != nil)
    }

    var fiveHourUsedPercent: Double? {
        if primaryIsWeekly {
            return secondaryIsFiveHour ? secondaryUsedPercent : nil
        }
        return primaryUsedPercent
    }

    var fiveHourResetsAt: TimeInterval? {
        if primaryIsWeekly {
            return secondaryIsFiveHour ? secondaryResetsAt : nil
        }
        return primaryResetsAt
    }

    var weeklyUsedPercent: Double? {
        if primaryIsWeekly {
            return primaryUsedPercent
        }
        return secondaryIsFiveHour ? nil : secondaryUsedPercent
    }

    var weeklyResetsAt: TimeInterval? {
        if primaryIsWeekly {
            return primaryResetsAt
        }
        return secondaryIsFiveHour ? nil : secondaryResetsAt
    }

    var fiveHourRemaining: Int? { Self.remaining(from: fiveHourUsedPercent) }
    var weeklyRemaining: Int? { Self.remaining(from: weeklyUsedPercent) }

    /// 菜单栏与简洁展示优先使用 5 小时剩余额度，若该套餐仅有周额度（如 Pro Lite）则回退为周额度。
    var headlineRemaining: Int? { fiveHourRemaining ?? weeklyRemaining }
    var headlineIsWeekly: Bool { fiveHourRemaining == nil && weeklyRemaining != nil }

    var primaryRemaining: Int? { Self.remaining(from: primaryUsedPercent) }
    var secondaryRemaining: Int? { Self.remaining(from: secondaryUsedPercent) }

    private static func remaining(from used: Double?) -> Int? {
        guard let used else { return nil }
        return max(0, min(100, Int((100.0 - used).rounded())))
    }
}

enum CodexServiceError: LocalizedError {
    case launchFailed(String)
    case commandFailed(String)
    case parseFailed(String)

    var errorDescription: String? {
        switch self {
        case .launchFailed(let msg): return "无法启动 codex-auth：\(msg)"
        case .commandFailed(let msg): return msg
        case .parseFailed(let msg): return "解析用量数据失败：\(msg)"
        }
    }
}

final class CodexService {
    /// 优先使用应用内置的独立原生 `codex-auth` 二进制，无需用户安装 Node.js 或全局 CLI。
    static var authPath: String {
        let fm = FileManager.default
        let bundleURL = Bundle.main.bundleURL
        let candidates: [String] = [
            bundleURL.appendingPathComponent("Contents/Helpers/codex-auth").path,
            Bundle.main.resourceURL?.appendingPathComponent("codex-auth").path,
            bundleURL.appendingPathComponent("Contents/MacOS/codex-auth").path,
            fm.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin/codex-auth").path,
            "/opt/homebrew/bin/codex-auth",
            "/usr/local/bin/codex-auth"
        ].compactMap { $0 }

        for path in candidates where fm.isExecutableFile(atPath: path) {
            return path
        }
        return candidates.first ?? "/usr/local/bin/codex-auth"
    }
    /// 动态定位官方 Codex / ChatGPT 桌面端（同时兼容新版 `/Applications/Codex.app` 与 `/Applications/ChatGPT.app`）。
    static var chatGPTAppURL: URL {
        let fm = FileManager.default
        // 优先匹配已运行的官方客户端实例
        if let runningURL = runningChatGPTApps().first?.bundleURL {
            return runningURL
        }
        let candidates = [
            "/Applications/ChatGPT.app",
            "/Applications/Codex.app"
        ]
        for path in candidates where fm.fileExists(atPath: path) {
            return URL(fileURLWithPath: path)
        }
        if let located = NSWorkspace.shared.urlForApplication(withBundleIdentifier: chatGPTBundleID) {
            return located
        }
        return URL(fileURLWithPath: "/Applications/ChatGPT.app")
    }
    static let chatGPTBundleID = "com.openai.codex"

    static func environment() -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        env["PATH"] = "\(home)/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        env["NO_COLOR"] = "1"
        env.removeValue(forKey: "CODEX_API_KEY")
        return env
    }

    private final class DataBox: @unchecked Sendable {
        var data = Data()
    }

    private static func run(_ arguments: [String], timeout: TimeInterval) -> (status: Int32, stdout: String, stderr: String, launched: Bool) {
        guard FileManager.default.isExecutableFile(atPath: authPath) else {
            return (127, "", "未找到可执行的 codex-auth（\(authPath)）", false)
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: authPath)
        process.arguments = arguments
        process.environment = environment()

        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe

        do {
            try process.run()
        } catch {
            return (127, "", error.localizedDescription, false)
        }

        // 并发读取 stdout/stderr，避免子进程输出超过 pipe 缓冲区时产生死锁。
        let outBox = DataBox()
        let errBox = DataBox()
        let readGroup = DispatchGroup()

        readGroup.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            outBox.data = outPipe.fileHandleForReading.readDataToEndOfFile()
            readGroup.leave()
        }
        readGroup.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            errBox.data = errPipe.fileHandleForReading.readDataToEndOfFile()
            readGroup.leave()
        }

        let semaphore = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .userInitiated).async {
            process.waitUntilExit()
            semaphore.signal()
        }

        if semaphore.wait(timeout: .now() + timeout) == .timedOut {
            process.terminate()
            if semaphore.wait(timeout: .now() + 2) == .timedOut {
                kill(process.processIdentifier, SIGKILL)
                _ = semaphore.wait(timeout: .now() + 1)
            }
            _ = readGroup.wait(timeout: .now() + 1)
            try? outPipe.fileHandleForReading.close()
            try? errPipe.fileHandleForReading.close()
            return (-1, "", "命令超时（\(Int(timeout)) 秒）", true)
        }

        _ = readGroup.wait(timeout: .now() + 2)
        return (process.terminationStatus,
                String(data: outBox.data, encoding: .utf8) ?? "",
                String(data: errBox.data, encoding: .utf8) ?? "",
                true)
    }

    static func fetchAccounts(refreshAPI: Bool, timeout: TimeInterval = 30) throws -> [AccountInfo] {
        var arguments = ["list", "--json"]
        if !refreshAPI { arguments.append("--skip-api") }
        let result = run(arguments, timeout: timeout)
        guard result.launched else {
            throw CodexServiceError.launchFailed(result.stderr)
        }
        guard result.status == 0 else {
            let message = [result.stderr, result.stdout]
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .first { !$0.isEmpty } ?? "codex-auth 返回错误码 \(result.status)"
            throw CodexServiceError.commandFailed(message)
        }
        guard let data = result.stdout.data(using: .utf8),
              let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rawAccounts = root["accounts"] as? [[String: Any]] else {
            throw CodexServiceError.parseFailed("返回内容不是预期的 JSON")
        }

        var accounts: [AccountInfo] = []
        for raw in rawAccounts {
            guard let email = raw["email"] as? String else { continue }
            let number = (raw["number"] as? NSNumber)?.intValue ?? (accounts.count + 1)
            let accountKey = raw["account_key"] as? String
            let alias = raw["alias"] as? String
            let plan = raw["plan"] as? String ?? ""
            let active = (raw["active"] as? Bool) ?? false
            let usage = raw["usage"] as? [String: Any]
            let primary = usage?["primary"] as? [String: Any]
            let secondary = usage?["secondary"] as? [String: Any]
            let primaryUsed = (primary?["used_percent"] as? NSNumber)?.doubleValue
            let primaryReset = (primary?["resets_at"] as? NSNumber)?.doubleValue
            let primaryWindowMinutes = (primary?["window_minutes"] as? NSNumber)?.intValue
            let secondaryUsed = (secondary?["used_percent"] as? NSNumber)?.doubleValue
            let secondaryReset = (secondary?["resets_at"] as? NSNumber)?.doubleValue
            let secondaryWindowMinutes = (secondary?["window_minutes"] as? NSNumber)?.intValue
            let updatedAt = (usage?["updated_at"] as? NSNumber)?.doubleValue
            let resetCredits = max(0, (usage?["reset_credits"] as? NSNumber)?.intValue ?? 0)
            let accessTokenExpiry = (raw["access_token_expires_at"] as? NSNumber)?.doubleValue

            let refresh = usage?["refresh"] as? [String: Any]
            let refreshStatus = refresh?["status"] as? String
            let httpStatus = (refresh?["http_status"] as? NSNumber)?.intValue
            let errorCode = ((refresh?["error_code"] as? String) ?? "").lowercased()

            var needsRelogin = false
            var authIssue: String?
            if refreshStatus == "missing_auth" {
                needsRelogin = true
                authIssue = "登录凭据缺失"
            } else if (refreshStatus == "http_error" || refreshStatus == "error"),
                      let httpStatus, httpStatus == 401 || httpStatus == 403 {
                needsRelogin = true
                authIssue = "授权已失效（HTTP \(httpStatus)）"
            } else if !errorCode.isEmpty,
                      ["unauthorized", "invalid_grant", "invalid_token", "missing_auth", "token_expired", "auth_error"]
                        .contains(where: { errorCode.contains($0) }) {
                needsRelogin = true
                authIssue = "授权已失效（\(errorCode)）"
            } else if let accessTokenExpiry, accessTokenExpiry <= Date().timeIntervalSince1970,
                      refreshAPI,
                      refreshStatus != "ok",
                      refreshStatus != "not_requested" {
                // 仅在联网刷新且确实未能续期时判定过期，避免离线缓存误报。
                needsRelogin = true
                authIssue = "访问令牌已过期"
            }

            accounts.append(AccountInfo(number: number,
                                        accountKey: accountKey,
                                        alias: alias,
                                        email: email,
                                        plan: plan,
                                        active: active,
                                        primaryUsedPercent: primaryUsed,
                                        primaryResetsAt: primaryReset,
                                        primaryWindowMinutes: primaryWindowMinutes,
                                        secondaryUsedPercent: secondaryUsed,
                                        secondaryResetsAt: secondaryReset,
                                        secondaryWindowMinutes: secondaryWindowMinutes,
                                        usageUpdatedAt: updatedAt,
                                        resetCredits: resetCredits,
                                        needsRelogin: needsRelogin,
                                        authIssue: authIssue))
        }
        return accounts.sorted { $0.number < $1.number }
    }

    static func switchAccount(to alias: String, timeout: TimeInterval = 130) throws -> String {
        let result = run(["switch", alias], timeout: timeout)
        guard result.launched else {
            throw CodexServiceError.launchFailed(result.stderr)
        }
        guard result.status == 0 else {
            let message = [result.stderr, result.stdout]
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
                .joined(separator: "\n")
            throw CodexServiceError.commandFailed(message.isEmpty ? "codex-auth 返回错误码 \(result.status)" : message)
        }
        return result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// All running Codex/ChatGPT desktop app instances that could show a stale account,
    /// including the old dual-profile clone (`com.openai.codex.lumo-…`).
    static func setAlias(_ alias: String, for selector: String) throws -> String {
        let trimmed = alias.trimmingCharacters(in: .whitespacesAndNewlines)
        let args = trimmed.isEmpty ? ["alias", "clear", selector] : ["alias", "set", selector, trimmed]
        let result = run(args, timeout: 15)
        guard result.launched else {
            throw CodexServiceError.launchFailed(result.stderr)
        }
        guard result.status == 0 else {
            let message = [result.stderr, result.stdout]
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
                .joined(separator: "\n")
            throw CodexServiceError.commandFailed(message.isEmpty ? "设置别名失败（\(result.status)）" : message)
        }
        return result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func removeAccount(selector: String) throws -> String {
        let result = run(["remove", selector], timeout: 20)
        guard result.launched else {
            throw CodexServiceError.launchFailed(result.stderr)
        }
        guard result.status == 0 else {
            let message = [result.stderr, result.stdout]
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
                .joined(separator: "\n")
            throw CodexServiceError.commandFailed(message.isEmpty ? "移除账号失败（\(result.status)）" : message)
        }
        return result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func redeemResetCredit(for selector: String) throws -> String {
        let result = run(["reset", selector], timeout: 30)
        guard result.launched else {
            throw CodexServiceError.launchFailed(result.stderr)
        }
        guard result.status == 0 else {
            let message = [result.stderr, result.stdout]
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
                .joined(separator: "\n")
            throw CodexServiceError.commandFailed(message.isEmpty ? "激活重置卡失败（\(result.status)）" : message)
        }
        return result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func runningChatGPTApps() -> [NSRunningApplication] {
        NSWorkspace.shared.runningApplications.filter { app in
            guard !app.isTerminated, let bundleID = app.bundleIdentifier else { return false }
            guard bundleID == chatGPTBundleID || bundleID.hasPrefix(chatGPTBundleID + ".") else { return false }
            let name = app.bundleURL?.lastPathComponent ?? ""
            return name == "ChatGPT.app" || name == "Codex.app"
        }
    }

    static func legacyChatGPTAppsRunning() -> Bool {
        runningChatGPTApps().contains { ($0.bundleIdentifier ?? "") != chatGPTBundleID }
    }

    static func activateChatGPT() {
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        NSWorkspace.shared.openApplication(at: chatGPTAppURL, configuration: config) { _, _ in }
    }

    // MARK: - Codex CLI

    struct CLIInfo: Equatable {
        let codexPath: String?
        let codextPath: String?

        var isInstalled: Bool { codexPath != nil || codextPath != nil }
        var hasCodext: Bool { codextPath != nil }

        var preferredExecutable: String? { codextPath ?? codexPath }

        var statusSummary: String {
            if codextPath != nil, codexPath != nil {
                return "已检测到 codext（免重启）与 codex"
            }
            if codextPath != nil {
                return "已检测到 codext（免重启切换）"
            }
            if codexPath != nil {
                return "已检测到 codex（重开终端生效）"
            }
            return "未检测到 Codex CLI"
        }
    }

    static func detectCodexCLI() -> CLIInfo {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser.path
        let searchDirs = [
            "\(home)/.local/bin",
            "/opt/homebrew/bin",
            "/usr/local/bin",
            "\(home)/.bun/bin"
        ]
        func findBinary(_ name: String) -> String? {
            for dir in searchDirs {
                let candidate = "\(dir)/\(name)"
                if fm.isExecutableFile(atPath: candidate) { return candidate }
            }
            return nil
        }
        return CLIInfo(codexPath: findBinary("codex"), codextPath: findBinary("codext"))
    }

    /// 打开系统终端并直接启动 `codext`（优先，支持无重启热切号）或 `codex`。
    /// 使用临时 `.command` 可执行脚本而非 `NSAppleScript`，彻底避免 macOS Automation 权限拦截导致未自动执行命令。
    @discardableResult
    static func openTerminalWithCLI(preferCodext: Bool = true) -> Bool {
        let info = detectCodexCLI()
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let targetPath: String?
        if preferCodext, let path = info.codextPath {
            targetPath = path
        } else if let path = info.codexPath {
            targetPath = path
        } else {
            targetPath = info.codextPath
        }

        let scriptBody: String
        if let path = targetPath {
            let escapedPath = shellEscape(path)
            let name = URL(fileURLWithPath: path).lastPathComponent
            scriptBody = """
            #!/bin/zsh -l
            cd \(shellEscape(home))
            clear
            echo "正在启动 \(name)…"
            exec \(escapedPath)
            """
        } else {
            scriptBody = """
            #!/bin/zsh -l
            cd \(shellEscape(home))
            echo "未检测到 codex 或 codext，可运行以下命令安装："
            echo "  npm install -g @loongphy/codext   # 推荐：支持免重启热切号"
            echo "  npm install -g @openai/codex      # 官方原版 Codex CLI"
            exec /bin/zsh -l
            """
        }

        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("LumoCodexDeck-CLI", isDirectory: true)
        do {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true,
                                   attributes: [.posixPermissions: 0o700])
            let scriptURL = dir.appendingPathComponent("launch-codex-cli.command")
            try Data(scriptBody.utf8).write(to: scriptURL, options: .atomic)
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptURL.path)

            let terminalURL = URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app")
            let config = NSWorkspace.OpenConfiguration()
            config.activates = true
            if fm.fileExists(atPath: terminalURL.path) {
                NSWorkspace.shared.open([scriptURL], withApplicationAt: terminalURL, configuration: config, completionHandler: nil)
            } else {
                NSWorkspace.shared.open(scriptURL)
            }
            return true
        } catch {
            return false
        }
    }

    private static func shellEscape(_ path: String) -> String {
        "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// Restarts the running ChatGPT/Codex desktop app so it picks up the new auth.json.
    /// Calls completion on the main queue with (wasRunning, error).
    static func restartChatGPTIfRunning(completion: @escaping (Bool, Error?) -> Void) {
        let apps = runningChatGPTApps()
        guard !apps.isEmpty else {
            completion(false, nil)
            return
        }
        for app in apps { app.terminate() }
        waitForQuit(apps, deadline: Date().addingTimeInterval(5)) { stillAlive in
            guard stillAlive.isEmpty else {
                completion(false, CodexServiceError.commandFailed("ChatGPT 未在 5 秒内退出。请保存工作后手动重启 ChatGPT。"))
                return
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                let config = NSWorkspace.OpenConfiguration()
                config.activates = true
                NSWorkspace.shared.openApplication(at: chatGPTAppURL, configuration: config) { _, error in
                    DispatchQueue.main.async { completion(true, error) }
                }
            }
        }
    }

    private static func waitForQuit(_ apps: [NSRunningApplication], deadline: Date, completion: @escaping ([NSRunningApplication]) -> Void) {
        let alive = apps.filter { !$0.isTerminated }
        if alive.isEmpty || Date() >= deadline {
            completion(alive)
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            waitForQuit(alive, deadline: deadline, completion: completion)
        }
    }
}
