import Foundation

/// 每日自动唤醒的目标账号策略。
enum WakeUpTargetScope: String, CaseIterable, Codable {
    case activeOnly = "active"
    case allAccounts = "all"

    var title: String {
        switch self {
        case .activeOnly: return "当前使用账号"
        case .allAccounts: return "全部已绑定账号"
        }
    }

    var shortLabel: String {
        switch self {
        case .activeOnly: return "当前账号"
        case .allAccounts: return "全部账号"
        }
    }
}

/// 单个账号的唤醒执行结果。
struct AccountWakeUpOutcome: Equatable {
    let accountName: String
    let accountKey: String?
    let succeeded: Bool
    let skippedReason: String?
    let modelUsed: String?
    let errorMessage: String?

    var wasSkipped: Bool { skippedReason != nil }
}

/// 一次唤醒批次的汇总结果。
struct WakeUpBatchResult: Equatable {
    let triggeredAt: Date
    let outcomes: [AccountWakeUpOutcome]

    var succeededCount: Int { outcomes.filter { $0.succeeded && !$0.wasSkipped }.count }
    var skippedCount: Int { outcomes.filter(\.wasSkipped).count }
    var failedCount: Int { outcomes.filter { !$0.succeeded && !$0.wasSkipped }.count }

    var shortSummary: String {
        if outcomes.isEmpty { return "暂无可唤醒账号" }
        var parts: [String] = []
        if succeededCount > 0 { parts.append("已唤醒 \(succeededCount) 个") }
        if skippedCount > 0 { parts.append("跳过 \(skippedCount) 个") }
        if failedCount > 0 { parts.append("失败 \(failedCount) 个") }
        return parts.joined(separator: " · ")
    }
}

/// 每日定时自动唤醒服务：
/// - 在设定时间自动对目标账号发送一条极简零存储对话（`store: false`, `reasoning.effort: low`, 仅消耗极少 Token），
///   提前启动 Codex 5 小时 / 周窗口重置倒计时，让你在开始工作前先跑一轮窗口，避免额度闲置浪费；
/// - 优先从 `~/.codex/accounts/<base64url(account_key)>.auth.json` 读取各账号独立 OAuth 凭据，
///   无需切换 `~/.codex/auth.json`，也绝不打断正在使用的桌面端或 CLI 会话。
final class WakeUpService {
    struct Credentials: Equatable {
        let accessToken: String
        let accountID: String?
    }

    /// 将 `account_key` 映射为 `codex-auth` 使用的 URL-Safe Base64（无填充）文件名。
    static func authFileName(for accountKey: String) -> String {
        let b64 = Data(accountKey.utf8).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        return "\(b64).auth.json"
    }

    /// 读取指定账号的独立 OAuth 凭据（当前活跃账号可兜底读取 `~/.codex/auth.json`）。
    static func loadCredentials(
        for account: AccountInfo,
        codexHome: URL? = nil
    ) -> Credentials? {
        let home = codexHome ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex")
        var candidates: [URL] = []
        if let key = account.accountKey, !key.isEmpty {
            candidates.append(home.appendingPathComponent("accounts").appendingPathComponent(authFileName(for: key)))
        }
        if account.active {
            candidates.append(home.appendingPathComponent("auth.json"))
        }

        for url in candidates {
            guard let data = try? Data(contentsOf: url),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let tokens = obj["tokens"] as? [String: Any],
                  let accessToken = tokens["access_token"] as? String,
                  !accessToken.isEmpty else { continue }
            let acctId = (tokens["account_id"] as? String)
                ?? account.accountKey?.components(separatedBy: "::").last
            return Credentials(accessToken: accessToken, accountID: acctId)
        }
        return nil
    }

    /// 判断当前时刻是否到达今日定时唤醒触发点：
    /// - 每天仅自动触发一次（以本地日历 `yyyy-MM-dd` 判重）；
    /// - 到达或刚过设定时间（0 分钟 ~ 4 小时宽容窗口内，应对电脑休眠晚起）即触发；
    /// - 若用户今天刚开启开关时距离设定时间已超过 4 小时，则顺延至明天触发，避免下午打开开关立刻误触发。
    static func shouldTriggerScheduledWakeUp(
        enabled: Bool,
        hour: Int,
        minute: Int,
        lastRunDayKey: String?,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> Bool {
        guard enabled else { return false }
        let todayKey = TokenStatsService.dayKey(for: now)
        if lastRunDayKey == todayKey { return false }

        var comps = calendar.dateComponents([.year, .month, .day], from: now)
        comps.hour = max(0, min(23, hour))
        comps.minute = max(0, min(59, minute))
        comps.second = 0
        guard let scheduled = calendar.date(from: comps) else { return false }

        let elapsed = now.timeIntervalSince(scheduled)
        // 到达设定时刻后 4 小时内均可自动补唤醒（兼容 Mac 睡眠后开盖唤醒）
        return elapsed >= 0 && elapsed <= 4 * 3600
    }

    /// 计算下一次预计自动唤醒的可读描述（如「今天 08:30」或「明天 08:30」）。
    static func nextScheduleLabel(
        hour: Int,
        minute: Int,
        lastRunDayKey: String?,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> String {
        let hhmm = String(format: "%02d:%02d", max(0, min(23, hour)), max(0, min(59, minute)))
        let todayKey = TokenStatsService.dayKey(for: now)
        if lastRunDayKey == todayKey {
            return "明天 \(hhmm)"
        }
        var comps = calendar.dateComponents([.year, .month, .day], from: now)
        comps.hour = max(0, min(23, hour))
        comps.minute = max(0, min(59, minute))
        comps.second = 0
        if let scheduled = calendar.date(from: comps), now < scheduled {
            return "今天 \(hhmm)"
        }
        if let scheduled = calendar.date(from: comps), now.timeIntervalSince(scheduled) <= 4 * 3600 {
            return "即将唤醒 (\(hhmm))"
        }
        return "明天 \(hhmm)"
    }

    /// 过滤本次需要唤醒的账号列表（支持只唤醒当前账号或全部账号，且支持跳过已经在活跃消耗中的账号）。
    static func selectTargets(
        accounts: [AccountInfo],
        scope: WakeUpTargetScope
    ) -> [AccountInfo] {
        switch scope {
        case .activeOnly:
            if let active = accounts.first(where: \.active) { return [active] }
            return accounts.first.map { [$0] } ?? []
        case .allAccounts:
            return accounts
        }
    }

    /// 判断某账号在定时唤醒时是否已有明显活跃消耗（已启动倒计时，无需重复发请求浪费额度）。
    /// 手动点「立即唤醒」时 `skipIfAlreadyActive = false` 始终执行。
    static func skipReasonIfAlreadyActive(_ account: AccountInfo) -> String? {
        if account.needsRelogin { return "需重新登录" }
        // 若存在 5 小时窗口且已消耗 >= 2%（说明本轮 5h 窗口已在倒计时），跳过省额度
        if let fh = account.fiveHourRemaining, fh <= 98 {
            return "5h 窗口已激活"
        }
        // 若仅周额度（Pro Lite 等）且当前剩余 <= 0%，跳过
        if let wk = account.weeklyRemaining, wk == 0 {
            return "周额度已耗尽"
        }
        return nil
    }

    /// 批量执行唤醒（后台线程同步执行，带严格超时控制）。
    static func runWakeUpBatch(
        accounts: [AccountInfo],
        scope: WakeUpTargetScope,
        skipIfAlreadyActive: Bool,
        codexHome: URL? = nil,
        pinger: ((Credentials) throws -> String)? = nil
    ) -> WakeUpBatchResult {
        let targets = selectTargets(accounts: accounts, scope: scope)
        let executePing = pinger ?? sendLightweightPing
        var outcomes: [AccountWakeUpOutcome] = []

        for acc in targets {
            if acc.needsRelogin {
                outcomes.append(AccountWakeUpOutcome(
                    accountName: acc.displayName,
                    accountKey: acc.accountKey,
                    succeeded: false,
                    skippedReason: "需重新登录",
                    modelUsed: nil,
                    errorMessage: nil
                ))
                continue
            }
            if skipIfAlreadyActive, let reason = skipReasonIfAlreadyActive(acc) {
                outcomes.append(AccountWakeUpOutcome(
                    accountName: acc.displayName,
                    accountKey: acc.accountKey,
                    succeeded: true,
                    skippedReason: reason,
                    modelUsed: nil,
                    errorMessage: nil
                ))
                continue
            }
            guard let creds = loadCredentials(for: acc, codexHome: codexHome) else {
                outcomes.append(AccountWakeUpOutcome(
                    accountName: acc.displayName,
                    accountKey: acc.accountKey,
                    succeeded: false,
                    skippedReason: nil,
                    modelUsed: nil,
                    errorMessage: "未找到本地登录令牌"
                ))
                continue
            }
            do {
                let modelSlug = try executePing(creds)
                outcomes.append(AccountWakeUpOutcome(
                    accountName: acc.displayName,
                    accountKey: acc.accountKey,
                    succeeded: true,
                    skippedReason: nil,
                    modelUsed: modelSlug,
                    errorMessage: nil
                ))
            } catch {
                outcomes.append(AccountWakeUpOutcome(
                    accountName: acc.displayName,
                    accountKey: acc.accountKey,
                    succeeded: false,
                    skippedReason: nil,
                    modelUsed: nil,
                    errorMessage: AppFormat.shortMessage(error.localizedDescription)
                ))
            }
        }
        return WakeUpBatchResult(triggeredAt: Date(), outcomes: outcomes)
    }

    // MARK: - Lightweight OAuth Responses Ping

    private static func makeSession() -> URLSession {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 18
        cfg.timeoutIntervalForResource = 24
        return URLSession(configuration: cfg)
    }

    /// 拉取当前账号可用模型列表并挑选最轻量/默认模型，随后发送 1 条极简 `store: false` 请求触发窗口计时。
    static func sendLightweightPing(credentials: Credentials) throws -> String {
        let session = makeSession()
        defer { session.invalidateAndCancel() }

        let modelSlug = fetchLightestModel(session: session, credentials: credentials) ?? "gpt-5.4"
        guard let url = URL(string: "https://chatgpt.com/backend-api/codex/responses") else {
            throw CodexServiceError.commandFailed("无效的唤醒接口地址")
        }

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("Bearer \(credentials.accessToken)", forHTTPHeaderField: "Authorization")
        if let acctId = credentials.accountID, !acctId.isEmpty {
            req.setValue(acctId, forHTTPHeaderField: "ChatGPT-Account-Id")
        }
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        req.setValue("codex_cli_rs", forHTTPHeaderField: "originator")
        req.setValue("codex-cli/0.180.0", forHTTPHeaderField: "User-Agent")

        let body: [String: Any] = [
            "model": modelSlug,
            "instructions": "Reply with OK.",
            "input": [[
                "role": "user",
                "content": [["type": "input_text", "text": "hi"]]
            ]],
            "reasoning": ["effort": "low"],
            "store": false,
            "stream": true
        ]
        req.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, response, error) = syncRequest(session: session, request: req)
        if let error {
            throw CodexServiceError.commandFailed("网络请求失败：\(error.localizedDescription)")
        }
        guard let http = response as? HTTPURLResponse else {
            throw CodexServiceError.commandFailed("唤醒接口未返回有效响应")
        }
        guard (200...299).contains(http.statusCode) else {
            if http.statusCode == 401 || http.statusCode == 403 {
                throw CodexServiceError.commandFailed("登录令牌已过期（HTTP \(http.statusCode)），请重新登录")
            }
            let detail = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
            throw CodexServiceError.commandFailed("唤醒失败（HTTP \(http.statusCode)）\(detail.isEmpty ? "" : "：\(AppFormat.shortMessage(detail))")")
        }
        return modelSlug
    }

    private static func fetchLightestModel(session: URLSession, credentials: Credentials) -> String? {
        guard let url = URL(string: "https://chatgpt.com/backend-api/codex/models?client_version=0.180.0") else {
            return nil
        }
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.setValue("Bearer \(credentials.accessToken)", forHTTPHeaderField: "Authorization")
        if let acctId = credentials.accountID, !acctId.isEmpty {
            req.setValue(acctId, forHTTPHeaderField: "ChatGPT-Account-Id")
        }
        req.setValue("codex_cli_rs", forHTTPHeaderField: "originator")
        req.setValue("codex-cli/0.180.0", forHTTPHeaderField: "User-Agent")

        let (data, response, _) = syncRequest(session: session, request: req)
        guard let http = response as? HTTPURLResponse,
              (200...299).contains(http.statusCode),
              let data,
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let models = obj["models"] as? [[String: Any]] else { return nil }
        let slugs = models.compactMap { $0["slug"] as? String }.filter { !$0.isEmpty }
        if let light = slugs.first(where: { $0.localizedCaseInsensitiveContains("mini") || $0.localizedCaseInsensitiveContains("spark") }) {
            return light
        }
        return slugs.first
    }

    private static func syncRequest(session: URLSession, request: URLRequest) -> (Data?, URLResponse?, Error?) {
        let sem = DispatchSemaphore(value: 0)
        var outData: Data?
        var outResp: URLResponse?
        var outErr: Error?
        let task = session.dataTask(with: request) { d, r, e in
            outData = d
            outResp = r
            outErr = e
            sem.signal()
        }
        task.resume()
        if sem.wait(timeout: .now() + 25) == .timedOut {
            task.cancel()
            return (nil, nil, CodexServiceError.commandFailed("唤醒请求超时"))
        }
        return (outData, outResp, outErr)
    }
}
