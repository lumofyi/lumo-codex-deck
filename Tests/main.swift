import Foundation

func account(_ key: String?, active: Bool) -> AccountInfo {
    AccountInfo(number: 1, accountKey: key, alias: key, email: "test@example.invalid",
                plan: "plus", active: active, primaryUsedPercent: nil, primaryResetsAt: nil,
                secondaryUsedPercent: nil, secondaryResetsAt: nil, usageUpdatedAt: nil)
}

func waitUntil(_ condition: () -> Bool) {
    let deadline = Date().addingTimeInterval(4)
    while !condition() {
        precondition(Date() < deadline, "Timed out")
        RunLoop.main.run(until: Date().addingTimeInterval(0.01))
    }
}

let target = account("B", active: false)
let old = account("A", active: true)
let current = account("B", active: true)
precondition(!target.isVerifiedActive(in: [old]))
precondition(!target.isVerifiedActive(in: [old, current]))
precondition(!target.isVerifiedActive(in: []))
precondition(account(nil, active: false).isVerifiedActive(in: [current]))
precondition(!account(nil, active: false).isVerifiedActive(in: [old, target]))

let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
defer { try? FileManager.default.removeItem(at: file) }
let model = AppModel(startAutomatically: false, resetStore: ResetStore(fileURL: file))
precondition(model.autoRestart)
model.chatGPTRunning = { true }
var restart: ((Bool, Error?) -> Void)?
model.restartChatGPT = { restart = $0 }
let started = DispatchSemaphore(value: 0)
let release = DispatchSemaphore(value: 0)
let returned = DispatchSemaphore(value: 0)
var firstRead = true
model.fetchAccounts = { api, _ in
    if api && firstRead {
        firstRead = false
        started.signal()
        release.wait()
        returned.signal()
        return [old]
    }
    return [current]
}
var switches = 0
model.performSwitch = { selector, _ in
    precondition(selector == "B")
    switches += 1
    return ""
}
model.refreshAction()
precondition(started.wait(timeout: .now() + 3) == .success)
model.switchAccount(target)
model.switchAccount(target)
waitUntil { restart != nil }
model.beginAddAccount()
model.switchAccount(target)
precondition(model.loginKind == nil && model.isSwitching && switches == 1)
restart?(false, CodexServiceError.commandFailed("退出超时"))
waitUntil { !model.isRefreshing && !model.isSwitching }
precondition(model.lastMessageIsError)
release.signal()
precondition(returned.wait(timeout: .now() + 3) == .success)
RunLoop.main.run(until: Date().addingTimeInterval(0.15))
precondition(model.activeAccount?.accountKey == "B")

model.restartChatGPT = { _ in fatalError("Unexpected restart") }
for scenario in ["mismatch", "read failure", "timeout"] {
    model.performSwitch = { _, _ in
        if scenario == "timeout" { throw CodexServiceError.commandFailed("命令超时") }
        return ""
    }
    model.fetchAccounts = { api, _ in
        if !api && scenario == "read failure" { throw CodexServiceError.parseFailed("模拟错误") }
        return [old]
    }
    model.switchAccount(target)
    waitUntil { !model.isSwitching && !model.isRefreshing }
    precondition(model.lastMessageIsError && model.activeAccount?.accountKey == "A")
}
model.loginKind = .add
model.loginStage = .finishing
model.cancelLogin()
model.switchAccount(target)
precondition(model.loginKind != nil && !model.isSwitching)

// CLI 模式下切号不应触发桌面端 ChatGPT 重启
model.loginKind = nil
model.loginStage = .starting
model.setUsageMode(.cli)
var cliRestartCalled = false
model.restartChatGPT = { _ in cliRestartCalled = true }
model.performSwitch = { _, _ in "" }
model.fetchAccounts = { _, _ in [current] }
model.accounts = [old]
model.switchAccount(target)
waitUntil { !model.isSwitching && !model.isRefreshing }
precondition(!cliRestartCalled, "CLI mode must not restart ChatGPT desktop app")
precondition(model.activeAccount?.accountKey == "B")
model.setUsageMode(.desktop)

// 跨年 7 天内周额度重置文本不应拼出 4 位年份（避免与百分比重叠）
var decComps = DateComponents()
decComps.year = 2026; decComps.month = 12; decComps.day = 27; decComps.hour = 0; decComps.minute = 0
var janComps = DateComponents()
janComps.year = 2027; janComps.month = 1; janComps.day = 2; janComps.hour = 23; janComps.minute = 59
let decDate = Calendar.current.date(from: decComps)!
let janDate = Calendar.current.date(from: janComps)!
let crossYearText = AppFormat.resetText(janDate.timeIntervalSince1970, now: decDate)
precondition(crossYearText == "1月2日 23:59 重置", "Unexpected cross-year text: \(crossYearText ?? "nil")")

// Tibo 中文术语润色与中文判断校验
let polished = TiboService.polishChineseTranslation(
    "主要是传播。第二次重置将于明天下午 4 点（太平洋标准时间）着陆。享受假期。",
    source: "Mostly propagated. Second reset landing tomorrow by 4pm PST. Enjoy the holidays."
)
precondition(polished.contains("大部分账号已同步生效") && polished.contains("第二波全员重置") && polished.contains("到账") && polished.contains("祝假期愉快"))
precondition(TiboService.containsMostlyChinese(polished))
precondition(!TiboService.containsMostlyChinese("Mostly propagated. Second reset landing tomorrow."))

// 每日 Token 统计、去重与 API 费用估算校验
let tokenDir = FileManager.default.temporaryDirectory.appendingPathComponent("token-stats-test-\(UUID().uuidString)", isDirectory: true)
try! FileManager.default.createDirectory(at: tokenDir, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: tokenDir) }
let sampleSession = tokenDir.appendingPathComponent("rollout-test.jsonl")
let sampleCache = tokenDir.appendingPathComponent("cache.json")
let todayISO = ISO8601DateFormatter().string(from: Date())
let jsonlLines = [
    #"{"timestamp":"\#(todayISO)","type":"turn_context","payload":{"model":"gpt-5.4"}}"#,
    #"{"timestamp":"\#(todayISO)","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":1000000,"cached_input_tokens":800000,"output_tokens":100000,"total_tokens":1100000}}}}"#,
    // 连续重复事件必须被去重跳过
    #"{"timestamp":"\#(todayISO)","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":1000000,"cached_input_tokens":800000,"output_tokens":100000,"total_tokens":1100000}}}}"#,
    // 第二轮递增：新增 input 200k (其中 cached 200k), output 50k
    #"{"timestamp":"\#(todayISO)","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":1200000,"cached_input_tokens":1000000,"output_tokens":150000,"total_tokens":1350000}}}}"#
].joined(separator: "\n") + "\n"
try! Data(jsonlLines.utf8).write(to: sampleSession)
let stats1 = TokenStatsService.loadSummary(dayCount: 7, now: Date(), roots: [tokenDir], cacheURL: sampleCache)
precondition(stats1.today.totalTokens == 1_350_000, "Unexpected tokens: \(stats1.today.totalTokens)")
precondition(stats1.today.uncachedInputTokens == 200_000)
precondition(stats1.today.cachedInputTokens == 1_000_000)
precondition(stats1.today.outputTokens == 150_000)
// 预期费用：0.2M * $2.50 + 1.0M * $0.25 + 0.15M * $15.00 = $0.50 + $0.25 + $2.25 = $3.00
precondition(abs(stats1.today.estimatedCostUSD - 3.00) < 0.001, "Unexpected cost: \(stats1.today.estimatedCostUSD)")
// 二次读取命中缓存应结果完全一致
let stats2 = TokenStatsService.loadSummary(dayCount: 7, now: Date(), roots: [tokenDir], cacheURL: sampleCache)
precondition(stats2.today == stats1.today)
// 模拟活跃会话追加新的一轮（fseeko 增量续读，不重复计数历史轮次）
let appendedLine = #"{"timestamp":"\#(todayISO)","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":1400000,"cached_input_tokens":1200000,"output_tokens":200000,"total_tokens":1600000}}}}"# + "\n"
let fh = try! FileHandle(forWritingTo: sampleSession)
fh.seekToEndOfFile()
fh.write(Data(appendedLine.utf8))
try! fh.close()
let stats3 = TokenStatsService.loadSummary(dayCount: 7, now: Date(), roots: [tokenDir], cacheURL: sampleCache)
precondition(stats3.today.totalTokens == 1_600_000, "Incremental resume mismatch: \(stats3.today.totalTokens)")
// 新增：200k cached input ($0.05) + 50k output ($0.75) = +$0.80 -> $3.80
precondition(abs(stats3.today.estimatedCostUSD - 3.80) < 0.001, "Incremental cost mismatch: \(stats3.today.estimatedCostUSD)")
// 0 账号空状态不应卡在加载中，hasLoadedAccountsOnce 必须变为 true
let emptyModel = AppModel(startAutomatically: false, resetStore: ResetStore(fileURL: file))
emptyModel.fetchAccounts = { _, _ in [] }
emptyModel.refreshFromAPI(userInitiated: false)
waitUntil { emptyModel.hasLoadedAccountsOnce && !emptyModel.isRefreshing }
precondition(emptyModel.accounts.isEmpty && emptyModel.refreshError == nil)

// 超过 680pt 时 needsVerticalScroll 必须启用滚动避免裁切底部
emptyModel.rawMeasuredPanelHeight = 760
precondition(emptyModel.needsVerticalScroll)
emptyModel.rawMeasuredPanelHeight = 600
precondition(!emptyModel.needsVerticalScroll)

// 低额度智能推荐切号校验
let lowActive = AccountInfo(number: 1, accountKey: "k1", alias: "account1", email: "a@x.invalid", plan: "plus", active: true,
                            primaryUsedPercent: 95, primaryResetsAt: nil, secondaryUsedPercent: 20, secondaryResetsAt: nil, usageUpdatedAt: nil, resetCredits: 1)
let richBackup = AccountInfo(number: 2, accountKey: "k2", alias: "account2", email: "b@x.invalid", plan: "plus", active: false,
                             primaryUsedPercent: 10, primaryResetsAt: nil, secondaryUsedPercent: 15, secondaryResetsAt: nil, usageUpdatedAt: nil)
emptyModel.accounts = [lowActive, richBackup]
precondition(emptyModel.recommendedSwitchAccount?.accountKey == "k2")
precondition(lowActive.resetCredits == 1)

// Per-model breakdown 校验
precondition(stats3.models7d.first?.model == "gpt-5.4" && stats3.modelsMonth.first?.model == "gpt-5.4")

// 额度历史趋势曲线：通宵下降到 27% + 并发抖动去噪 + 瞬间回满 100% 重置识别 + App 快照持久化
let qNow = Date()
let qEnd = qNow.timeIntervalSince1970
let qSamples: [QuotaSamplePoint] = [
    QuotaSamplePoint(timestamp: qEnd - 12 * 3600, fiveHourRemaining: nil, weeklyRemaining: 95, accountKey: nil),
    QuotaSamplePoint(timestamp: qEnd - 8 * 3600, fiveHourRemaining: nil, weeklyRemaining: 62, accountKey: nil),
    QuotaSamplePoint(timestamp: qEnd - 4 * 3600, fiveHourRemaining: nil, weeklyRemaining: 27, accountKey: nil),
    QuotaSamplePoint(timestamp: qEnd - 3 * 3600 - 300, fiveHourRemaining: nil, weeklyRemaining: 100, accountKey: nil),
    // 并发旧会话滞后 2 分钟汇报旧低值 27%，必须被抗抖动逻辑平滑掉，不误计第 2 次重置
    QuotaSamplePoint(timestamp: qEnd - 3 * 3600 - 180, fiveHourRemaining: nil, weeklyRemaining: 27, accountKey: nil),
    QuotaSamplePoint(timestamp: qEnd - 3 * 3600 - 60, fiveHourRemaining: nil, weeklyRemaining: 100, accountKey: nil),
    QuotaSamplePoint(timestamp: qEnd - 3600, fiveHourRemaining: nil, weeklyRemaining: 84, accountKey: nil)
]
let qSeries = QuotaHistoryService.buildSeries(from: qSamples, range: .hours24, metric: .weekly, now: qNow)
precondition(qSeries.minPoint?.remaining == 27, "Expected min 27, got \(String(describing: qSeries.minPoint?.remaining))")
precondition(qSeries.resets.count == 1, "Expected 1 merged reset jump, got \(qSeries.resets.count)")
precondition(qSeries.resets[0].fromRemaining == 27 && qSeries.resets[0].toRemaining == 100)
precondition(qSeries.latestPoint?.remaining == 84)

// 验证重置回满及长间隔大幅落差必须触发垂直直角阶跃，而正常消耗保持平滑折线
let lowPt = QuotaChartPoint(timestamp: qEnd - 10 * 3600, remaining: 6, isResetPeak: false, isLowest: true)
let resetPt = QuotaChartPoint(timestamp: qEnd - 1000, remaining: 100, isResetPeak: true, isLowest: false)
let normalDropPt = QuotaChartPoint(timestamp: qEnd - 300, remaining: 92, isResetPeak: false, isLowest: false)
let longDropPt = QuotaChartPoint(timestamp: qEnd + 6 * 3600, remaining: 18, isResetPeak: false, isLowest: false)
let q7Series = QuotaHistoryService.buildSeries(from: [
    QuotaSamplePoint(timestamp: qEnd - 30 * 3600, fiveHourRemaining: nil, weeklyRemaining: 6, accountKey: nil),
    QuotaSamplePoint(timestamp: qEnd - 20 * 3600, fiveHourRemaining: nil, weeklyRemaining: 100, accountKey: nil)
], range: .days7, metric: .weekly, now: qNow)
precondition(q7Series.shouldStepBefore(from: lowPt, to: resetPt), "Reset jump must step vertically")
precondition(!q7Series.shouldStepBefore(from: resetPt, to: normalDropPt), "Normal burn should stay diagonal")
precondition(q7Series.shouldStepBefore(from: resetPt, to: longDropPt), "Long silent drop should step vertically")
// 鼠标悬停在水平保持段中间应停留在低点 6%，贴近重置竖线时才吸附到 100%
let midTs = (qEnd - 30 * 3600 + qEnd - 20 * 3600) / 2
precondition(q7Series.nearestPoint(for: midTs, snapTolerance: 600)?.remaining == 6)
precondition(q7Series.nearestPoint(for: qEnd - 20 * 3600 - 120, snapTolerance: 600)?.remaining == 100)

let qHistFile = tokenDir.appendingPathComponent("quota-history.json")
QuotaHistoryService.recordAppSnapshot(accounts: [lowActive], now: qNow, historyURL: qHistFile)
let qMerged = QuotaHistoryService.loadMergedSamples(now: qNow, historyURL: qHistFile, sessionRoots: [], sessionCacheURL: tokenDir.appendingPathComponent("qcache.json"))
precondition(qMerged.count == 1 && qMerged[0].fiveHourRemaining == 5 && qMerged[0].weeklyRemaining == 80)

// 每日定时自动唤醒（WakeUpService）全链路校验
let sampleKey = "user-VTmlKEG3aJSSzKSyxq4Is18j::ac8ea461-bf8a-4856-ab9a-984bf065e75c"
precondition(WakeUpService.authFileName(for: sampleKey) == "dXNlci1WVG1sS0VHM2FKU1N6S1N5eHE0SXMxOGo6OmFjOGVhNDYxLWJmOGEtNDg1Ni1hYjlhLTk4NGJmMDY1ZTc1Yw.auth.json")

let cal = Calendar.current
func makeLocalDate(hour: Int, minute: Int) -> Date {
    var comps = cal.dateComponents([.year, .month, .day], from: Date())
    comps.hour = hour; comps.minute = minute; comps.second = 0
    return cal.date(from: comps)!
}
let t0755 = makeLocalDate(hour: 7, minute: 55)
let t0805 = makeLocalDate(hour: 8, minute: 5)
let t1300 = makeLocalDate(hour: 13, minute: 0)
let todayDayKey = TokenStatsService.dayKey(for: t0805)
precondition(!WakeUpService.shouldTriggerScheduledWakeUp(enabled: true, hour: 8, minute: 0, lastRunDayKey: nil, now: t0755))
precondition(WakeUpService.shouldTriggerScheduledWakeUp(enabled: true, hour: 8, minute: 0, lastRunDayKey: nil, now: t0805))
precondition(!WakeUpService.shouldTriggerScheduledWakeUp(enabled: true, hour: 8, minute: 0, lastRunDayKey: todayDayKey, now: t0805))
precondition(!WakeUpService.shouldTriggerScheduledWakeUp(enabled: true, hour: 8, minute: 0, lastRunDayKey: nil, now: t1300))
precondition(!WakeUpService.shouldTriggerScheduledWakeUp(enabled: false, hour: 8, minute: 0, lastRunDayKey: nil, now: t0805))

// 独立 OAuth 凭据读取 + 智能跳过已激活 5h 窗口 + 全部账号唤醒不切换 auth.json
let fakeCodexHome = tokenDir.appendingPathComponent("fake-codex-home", isDirectory: true)
let fakeAccountsDir = fakeCodexHome.appendingPathComponent("accounts", isDirectory: true)
try FileManager.default.createDirectory(at: fakeAccountsDir, withIntermediateDirectories: true)
let freshAccKey = "user-fresh::acct-fresh"
let activeAccKey = "user-busy::acct-busy"
for (k, tok) in [(freshAccKey, "tok-fresh"), (activeAccKey, "tok-busy")] {
    let authObj: [String: Any] = ["tokens": ["access_token": tok, "account_id": k.components(separatedBy: "::").last!]]
    let data = try JSONSerialization.data(withJSONObject: authObj)
    try data.write(to: fakeAccountsDir.appendingPathComponent(WakeUpService.authFileName(for: k)))
}
let freshAcc = AccountInfo(number: 1, accountKey: freshAccKey, alias: "主力号", email: "a@x.invalid", plan: "plus", active: true,
                           primaryUsedPercent: 0, primaryResetsAt: nil, secondaryUsedPercent: 10, secondaryResetsAt: nil, usageUpdatedAt: nil)
let busyAcc = AccountInfo(number: 2, accountKey: activeAccKey, alias: "备用号", email: "b@x.invalid", plan: "plus", active: false,
                          primaryUsedPercent: 15, primaryResetsAt: nil, secondaryUsedPercent: 20, secondaryResetsAt: nil, usageUpdatedAt: nil)

var pingedTokens: [String] = []
let batchScheduled = WakeUpService.runWakeUpBatch(
    accounts: [freshAcc, busyAcc],
    scope: .allAccounts,
    skipIfAlreadyActive: true,
    codexHome: fakeCodexHome,
    pinger: { creds in
        pingedTokens.append(creds.accessToken)
        return "gpt-6.3-astra"
    }
)
precondition(batchScheduled.succeededCount == 1 && batchScheduled.skippedCount == 1 && batchScheduled.failedCount == 0)
precondition(pingedTokens == ["tok-fresh"])

// 手动立即唤醒不跳过已激活账号，全部触发
pingedTokens.removeAll()
let batchManual = WakeUpService.runWakeUpBatch(
    accounts: [freshAcc, busyAcc],
    scope: .allAccounts,
    skipIfAlreadyActive: false,
    codexHome: fakeCodexHome,
    pinger: { creds in
        pingedTokens.append(creds.accessToken)
        return "gpt-6.3-astra"
    }
)
precondition(batchManual.succeededCount == 2 && batchManual.skippedCount == 0)
precondition(pingedTokens == ["tok-fresh", "tok-busy"])

// 免重启无感切号引擎 & 智能号池调度 + 防封号自动接力护栏校验
let relayNow = Date()
let relayNowTs = relayNow.timeIntervalSince1970
let exhaustedAcc = AccountInfo(number: 1, accountKey: "u1", alias: "主力号", email: "a@x.invalid", plan: "plus", active: true,
                               primaryUsedPercent: 100, primaryResetsAt: relayNowTs + 7200, primaryWindowMinutes: 300,
                               secondaryUsedPercent: 30, secondaryResetsAt: relayNowTs + 5 * 86400, secondaryWindowMinutes: 10080, usageUpdatedAt: relayNowTs)
let healthyBackup = AccountInfo(number: 2, accountKey: "u2", alias: "备用号", email: "b@x.invalid", plan: "plus", active: false,
                                primaryUsedPercent: 10, primaryResetsAt: relayNowTs + 14400, primaryWindowMinutes: 300,
                                secondaryUsedPercent: 15, secondaryResetsAt: relayNowTs + 6 * 86400, secondaryWindowMinutes: 10080, usageUpdatedAt: relayNowTs)

// 1) 未开启时不触发
precondition(SeamlessSwitchEngine.evaluateAutoRelay(enabled: false, accounts: [exhaustedAcc, healthyBackup], recentRelayTimestamps: [], sessionBusy: false, now: relayNow) == .notNeeded)
// 2) 会话忙碌时必须阻断（不拦腰打断运行中的 Agent 任务）
if case .blocked(let msg) = SeamlessSwitchEngine.evaluateAutoRelay(enabled: true, accounts: [exhaustedAcc, healthyBackup], recentRelayTimestamps: [], sessionBusy: true, now: relayNow) {
    precondition(msg.contains("收尾") || msg.contains("空闲"))
} else {
    preconditionFailure("Expected blocked when session is busy")
}
// 3) 真正的 0% 耗尽：60 秒防重冷却内阻断，超过 60 秒可连续切换（适配超多快过期账号猛蹬）
if case .blocked(let msg) = SeamlessSwitchEngine.evaluateAutoRelay(enabled: true, accounts: [exhaustedAcc, healthyBackup], recentRelayTimestamps: [relayNowTs - 20], sessionBusy: false, now: relayNow) {
    precondition(msg.contains("冷却"))
} else {
    preconditionFailure("Expected blocked during 60s exhausted dedup cooldown")
}
// 4) 主动抢占模式（重置优先：Pro Lite 70% + Plus 5h 100%）严格执行 15 分钟冷却与 2 次/小时上限
let proLiteActive = AccountInfo(number: 2, accountKey: "pro2", alias: "account2", email: "p@x.invalid", plan: "prolite", active: true,
                                primaryUsedPercent: 30, primaryResetsAt: relayNowTs + 6 * 86400, primaryWindowMinutes: 10080,
                                secondaryUsedPercent: nil, secondaryResetsAt: nil, usageUpdatedAt: relayNowTs)
let plusFresh = AccountInfo(number: 1, accountKey: "plus1", alias: "account1", email: "a@x.invalid", plan: "plus", active: false,
                            primaryUsedPercent: 0, primaryResetsAt: relayNowTs + 4 * 3600, primaryWindowMinutes: 300,
                            secondaryUsedPercent: 10, secondaryResetsAt: relayNowTs + 5 * 86400, secondaryWindowMinutes: 10080, usageUpdatedAt: relayNowTs)
if case .blocked(let msg) = SeamlessSwitchEngine.evaluateAutoRelay(enabled: true, accounts: [plusFresh, proLiteActive], recentRelayTimestamps: [relayNowTs - 300], sessionBusy: false, now: relayNow, strategy: .resetFirst) {
    precondition(msg.contains("冷却"))
} else {
    preconditionFailure("Expected proactive resetFirst blocked during 15m cooldown")
}
if case .blocked(let msg) = SeamlessSwitchEngine.evaluateAutoRelay(enabled: true, accounts: [plusFresh, proLiteActive], recentRelayTimestamps: [relayNowTs - 3200, relayNowTs - 1200], sessionBusy: false, now: relayNow, strategy: .resetFirst) {
    precondition(msg.contains("上限"))
} else {
    preconditionFailure("Expected proactive resetFirst blocked at hourly cap")
}
// 5) 零阈值用完即切（0% + 空闲）时允许安全接力
if case .shouldRelay(let tgt, _) = SeamlessSwitchEngine.evaluateAutoRelay(enabled: true, accounts: [exhaustedAcc, healthyBackup], recentRelayTimestamps: [], sessionBusy: false, now: relayNow) {
    precondition(tgt.accountKey == "u2")
} else {
    preconditionFailure("Expected shouldRelay when exhausted (0%) and guardrails pass")
}
// 5b) 重置优先：Pro Lite (6天后重置) 使用中 + Plus (5h 可再生) 满血空闲 -> 主动优先消耗 Plus；且即将 2 小时过期的周号比 4 小时 5h 号更优先！
if case .shouldRelay(let tgt, _) = SeamlessSwitchEngine.evaluateAutoRelay(enabled: true, accounts: [plusFresh, proLiteActive], recentRelayTimestamps: [], sessionBusy: false, now: relayNow, strategy: .resetFirst) {
    precondition(tgt.accountKey == "plus1", "Expected resetFirst to prioritize Plus 5h over 6d Pro Lite")
} else {
    preconditionFailure("Expected resetFirst to preempt idle Pro Lite with Plus")
}
let expiringSoon = AccountInfo(number: 3, accountKey: "exp3", alias: "快过期号", email: "e@x.invalid", plan: "prolite", active: false,
                               primaryUsedPercent: 40, primaryResetsAt: relayNowTs + 2 * 3600, primaryWindowMinutes: 10080,
                               secondaryUsedPercent: nil, secondaryResetsAt: nil, usageUpdatedAt: relayNowTs)
if case .shouldRelay(let tgt, _) = SeamlessSwitchEngine.evaluateAutoRelay(enabled: true, accounts: [plusFresh, proLiteActive, expiringSoon], recentRelayTimestamps: [], sessionBusy: false, now: relayNow, strategy: .resetFirst) {
    precondition(tgt.accountKey == "exp3", "Expected 2h-expiring account to beat 4h 5h window, got \(tgt.accountKey ?? "")")
} else {
    preconditionFailure("Expected 2h-expiring account to win resetFirst")
}
// 5c) 顺位优先（星标指定优先号）与用完再切（非 0% 绝不切）
if case .shouldRelay(let tgt, _) = SeamlessSwitchEngine.evaluateAutoRelay(enabled: true, accounts: [plusFresh, proLiteActive], recentRelayTimestamps: [], sessionBusy: false, now: relayNow, strategy: .priorityOrder, preferredAccountKey: "plus1") {
    precondition(tgt.accountKey == "plus1")
} else {
    preconditionFailure("Expected priorityOrder to return to pinned preferred account")
}
precondition(SeamlessSwitchEngine.evaluateAutoRelay(enabled: true, accounts: [plusFresh, proLiteActive], recentRelayTimestamps: [], sessionBusy: false, now: relayNow, strategy: .depletedOnly) == .notNeeded)

// 6) 无感通道激活时切号必须只调用 hotRestartBackend，绝不重启桌面端窗口
let seamlessModel = AppModel(startAutomatically: false, resetStore: ResetStore(fileURL: file))
seamlessModel.setUsageMode(.desktop)
seamlessModel.chatGPTRunning = { true }
seamlessModel.restartChatGPT = { _ in fatalError("Seamless mode must NOT restart desktop ChatGPT window!") }
var hotRestartCalls = 0
seamlessModel.isDesktopAttachedToSeamless = { true }
seamlessModel.hotRestartBackend = { hotRestartCalls += 1 }
seamlessModel.performSwitch = { _, _ in "" }
seamlessModel.fetchAccounts = { _, _ in
    [
        AccountInfo(number: 1, accountKey: "u1", alias: "主力号", email: "a@x.invalid", plan: "plus", active: false,
                    primaryUsedPercent: 97, primaryResetsAt: nil, secondaryUsedPercent: 30, secondaryResetsAt: nil, usageUpdatedAt: relayNowTs),
        AccountInfo(number: 2, accountKey: "u2", alias: "备用号", email: "b@x.invalid", plan: "plus", active: true,
                    primaryUsedPercent: 10, primaryResetsAt: nil, secondaryUsedPercent: 15, secondaryResetsAt: nil, usageUpdatedAt: relayNowTs)
    ]
}
// 直接开启开关不触发 launch（通过内部标记模拟已接入状态）
UserDefaults.standard.set(true, forKey: "seamlessModeEnabled")
let seamlessModel2 = AppModel(startAutomatically: false, resetStore: ResetStore(fileURL: file))
seamlessModel2.setUsageMode(.desktop)
seamlessModel2.chatGPTRunning = { true }
seamlessModel2.restartChatGPT = { _ in fatalError("Seamless mode must NOT restart desktop ChatGPT window!") }
seamlessModel2.isDesktopAttachedToSeamless = { true }
seamlessModel2.hotRestartBackend = { hotRestartCalls += 1 }
seamlessModel2.performSwitch = { _, _ in "" }
seamlessModel2.fetchAccounts = seamlessModel.fetchAccounts
seamlessModel2.switchAccount(healthyBackup)
waitUntil { !seamlessModel2.isSwitching && !seamlessModel2.isRefreshing }
precondition(hotRestartCalls == 1, "Expected exactly 1 backend hot-restart, got \(hotRestartCalls)")
UserDefaults.standard.removeObject(forKey: "seamlessModeEnabled")

// 7) 孤儿后端校验：isManagedCodexProcess 绝不能误判普通 PID（例如当前测试进程自身）
precondition(!SeamlessSwitchEngine.isManagedCodexProcess(pid: ProcessInfo.processInfo.processIdentifier, expectedPort: 18791))
// 持久化状态文件在无连接调用 stopServerIfUnattached 时能安全清理
let fakeStateFile = tokenDir.appendingPathComponent("seamless-server-test.json")
let isolatedEng = SeamlessSwitchEngine(stateFileURL: fakeStateFile)
precondition(!isolatedEng.stopServerIfUnattached())

// 8) 开启无感模式但桌面端处于普通模式时，切号绝不能静默重启 ChatGPT！
UserDefaults.standard.set(true, forKey: "seamlessModeEnabled")
let unattachedModel = AppModel(startAutomatically: false, resetStore: ResetStore(fileURL: file))
unattachedModel.setUsageMode(.desktop)
unattachedModel.chatGPTRunning = { true }
unattachedModel.isDesktopAttachedToSeamless = { false }
unattachedModel.restartChatGPT = { _ in fatalError("Must NEVER silently restart Codex when seamlessModeEnabled is true!") }
unattachedModel.performSwitch = { _, _ in "" }
unattachedModel.fetchAccounts = seamlessModel.fetchAccounts
unattachedModel.switchAccount(healthyBackup, skipBusyConfirmation: true)
waitUntil { !unattachedModel.isSwitching && !unattachedModel.isRefreshing }
precondition(!unattachedModel.lastMessageIsError)
UserDefaults.standard.removeObject(forKey: "seamlessModeEnabled")

// 9) 新开每日定时唤醒开关时不应立刻误触发一次唤醒请求
var unexpectedWakeUpCalls = 0
unattachedModel.wakeUpRunner = { _, _, _ in
    unexpectedWakeUpCalls += 1
    return WakeUpBatchResult(triggeredAt: Date(), outcomes: [])
}
unattachedModel.setDailyWakeUpTime(hour: 0, minute: 0)
unattachedModel.setDailyWakeUpEnabled(true)
RunLoop.main.run(until: Date().addingTimeInterval(0.05))
precondition(unexpectedWakeUpCalls == 0, "Enabling daily wake-up should not fire immediately on past schedule")
unattachedModel.setDailyWakeUpEnabled(false)
UserDefaults.standard.removeObject(forKey: "dailyWakeUpEnabled")
UserDefaults.standard.removeObject(forKey: "dailyWakeUpHour")
UserDefaults.standard.removeObject(forKey: "dailyWakeUpMinute")
UserDefaults.standard.removeObject(forKey: "dailyWakeUpLastDay")

// 10) Tibo 中文术语润色（避免 “Plus reset” 被机翻为“再加上重置”）
let polishedQuote = TiboService.polishChineseTranslation("再加上重置有点卡住（太平洋标准时间），已传播。", source: "Plus reset got a bit stuck (PST), mostly propagated.")
precondition(polishedQuote == "Plus 重置有点卡住（太平洋时间），已同步生效。", "Unexpected polished quote: \(polishedQuote)")

// 11) 无感通道过渡锁与宽限期防误杀校验（根治 ECONNREFUSED 127.0.0.1:18791 竞态）
let guardedEng = SeamlessSwitchEngine(stateFileURL: tokenDir.appendingPathComponent("seamless-guard-test.json"))
precondition(!guardedEng.isTransitioningOrInGracePeriod)
guardedEng.beginTransition(graceSeconds: 30)
precondition(guardedEng.isTransitioningOrInGracePeriod)
precondition(!guardedEng.stopServerIfUnattached(forceWhenNoDesktop: true), "Must never stop server during transition!")
guardedEng.endTransition(extendGraceSeconds: 20)
precondition(guardedEng.isTransitioningOrInGracePeriod, "Grace period must remain active after transition!")
precondition(!guardedEng.stopServerIfUnattached(forceWhenNoDesktop: true), "Must never stop server during grace period!")
guardedEng.endTransition(extendGraceSeconds: 0)
precondition(!guardedEng.isTransitioningOrInGracePeriod)
precondition(!SeamlessSwitchEngine.isServerHTTPReady(port: 19999))

// 12) 电脑休眠/关机期间跨过重置时刻的权威时间校准（Tibo 全员重置 + 官方 resets_at）
let sleepNow = Date()
let sleepEnd = sleepNow.timeIntervalSince1970
// 场景 A：09:19 触底 0% 后合盖，09:37 Tibo 全员重置，10:03 开机观测到 100% -> 必须校准至 09:37 且保留 10:03 平顶
let tPreSleep = sleepEnd - 4 * 3600           // 模拟 09:19
let tTiboReset = sleepEnd - 4 * 3600 + 18*60  // 模拟 09:37（空窗内）
let tWakeObs = sleepEnd - 4 * 3600 + 44*60    // 模拟 10:03（空窗 44 分钟）
let sleepSamplesTibo: [QuotaSamplePoint] = [
    QuotaSamplePoint(timestamp: tPreSleep - 1800, fiveHourRemaining: nil, weeklyRemaining: 5, accountKey: nil, weeklyResetsAt: sleepEnd + 5 * 86400),
    QuotaSamplePoint(timestamp: tPreSleep, fiveHourRemaining: nil, weeklyRemaining: 0, accountKey: nil, weeklyResetsAt: sleepEnd + 5 * 86400),
    QuotaSamplePoint(timestamp: tWakeObs, fiveHourRemaining: nil, weeklyRemaining: 100, accountKey: nil, weeklyResetsAt: sleepEnd + 7 * 86400),
    QuotaSamplePoint(timestamp: tWakeObs + 1800, fiveHourRemaining: nil, weeklyRemaining: 92, accountKey: nil, weeklyResetsAt: sleepEnd + 7 * 86400)
]
let calTiboSer = QuotaHistoryService.buildSeries(from: sleepSamplesTibo, range: .hours24, metric: .weekly, now: sleepNow, knownResetTimestamps: [tTiboReset])
precondition(calTiboSer.resets.count == 1)
precondition(abs(calTiboSer.resets[0].timestamp - tTiboReset) < 2, "Expected Tibo calibrated reset time")
precondition(calTiboSer.resets[0].source == .tiboGlobal && calTiboSer.resets[0].observedAt == tWakeObs)
// 校验 09:37 -> 10:03 间形成完整 100% 平台（包含校准峰值点与唤醒观测点）
precondition(calTiboSer.points.contains(where: { $0.isResetPeak && abs($0.timestamp - tTiboReset) < 2 && $0.remaining == 100 }))
precondition(calTiboSer.points.contains(where: { !$0.isResetPeak && abs($0.timestamp - tWakeObs) < 2 && $0.remaining == 100 }))

// 场景 B：自然周期重置（休眠前官方 resets_at = 03:15，09:30 开机观测到 100%）-> 必须校准至 03:15
let tNatPre = sleepEnd - 9 * 3600
let tNatReset = sleepEnd - 7 * 3600
let tNatWake = sleepEnd - 2 * 3600
let sleepSamplesNat: [QuotaSamplePoint] = [
    QuotaSamplePoint(timestamp: tNatPre, fiveHourRemaining: 12, weeklyRemaining: 50, accountKey: nil, fiveHourResetsAt: tNatReset),
    QuotaSamplePoint(timestamp: tNatWake, fiveHourRemaining: 100, weeklyRemaining: 50, accountKey: nil, fiveHourResetsAt: tNatWake + 5 * 3600)
]
let calNatSer = QuotaHistoryService.buildSeries(from: sleepSamplesNat, range: .hours24, metric: .fiveHour, now: sleepNow)
precondition(calNatSer.resets.count == 1)
precondition(abs(calNatSer.resets[0].timestamp - tNatReset) < 2 && calNatSer.resets[0].source == .scheduledWindow)

// 场景 C：电脑在线实时观测（间隔仅 1 分钟）不应被更晚的 Tibo 时间篡改
let tLivePre = sleepEnd - 3600
let tLiveObs = sleepEnd - 3540
let liveSamples: [QuotaSamplePoint] = [
    QuotaSamplePoint(timestamp: tLivePre, fiveHourRemaining: nil, weeklyRemaining: 10, accountKey: nil),
    QuotaSamplePoint(timestamp: tLiveObs, fiveHourRemaining: nil, weeklyRemaining: 100, accountKey: nil)
]
let liveSer = QuotaHistoryService.buildSeries(from: liveSamples, range: .hours24, metric: .weekly, now: sleepNow, knownResetTimestamps: [tLiveObs + 180])
precondition(liveSer.resets.count == 1 && liveSer.resets[0].source == .observed && abs(liveSer.resets[0].timestamp - tLiveObs) < 2)

// 13) 电量曲线严格按账号隔离：切换账号（账号2 71% -> 账号1 100%）绝不能混入同一曲线或误判为“重置”！
let mixedAccountSamples: [QuotaSamplePoint] = [
    QuotaSamplePoint(timestamp: sleepEnd - 3600, fiveHourRemaining: nil, weeklyRemaining: 76, accountKey: "acct-2"),
    QuotaSamplePoint(timestamp: sleepEnd - 1800, fiveHourRemaining: nil, weeklyRemaining: 71, accountKey: "acct-2"),
    QuotaSamplePoint(timestamp: sleepEnd - 600, fiveHourRemaining: 100, weeklyRemaining: 100, accountKey: "acct-1")
]
let acct2Series = QuotaHistoryService.buildSeries(from: mixedAccountSamples, range: .hours24, metric: .weekly, now: sleepNow, accountKey: "acct-2")
precondition(acct2Series.resets.isEmpty && acct2Series.latestPoint?.remaining == 71, "Account 2 must NOT see Account 1's 100% as a reset!")
let acct1Series = QuotaHistoryService.buildSeries(from: mixedAccountSamples, range: .hours24, metric: .weekly, now: sleepNow, accountKey: "acct-1")
precondition(acct1Series.resets.isEmpty && acct1Series.latestPoint?.remaining == 100, "Account 1 must only see its own samples!")
// 即使未传 accountKey 兜底模式下，跨账号跳变也不得计为重置
let unfiltSeries = QuotaHistoryService.buildSeries(from: mixedAccountSamples, range: .hours24, metric: .weekly, now: sleepNow)
precondition(unfiltSeries.resets.isEmpty, "Cross-account jump must NEVER be counted as a quota reset!")

// 14) 绑定新账号 / 重登非当前账号时，必须自动恢复原活跃账号，绝不默默切走正在使用的账号！
let loginPreserveModel = AppModel(startAutomatically: false, resetStore: ResetStore(fileURL: file))
let origActive2 = AccountInfo(number: 2, accountKey: "acct-2", alias: "account2", email: "b@x.invalid", plan: "prolite", active: true,
                              primaryUsedPercent: 29, primaryResetsAt: nil, primaryWindowMinutes: 10080, secondaryUsedPercent: nil, secondaryResetsAt: nil, usageUpdatedAt: sleepEnd)
let relogged1Active = AccountInfo(number: 1, accountKey: "acct-1", alias: "account1", email: "a@x.invalid", plan: "plus", active: true,
                                  primaryUsedPercent: 0, primaryResetsAt: nil, primaryWindowMinutes: 300, secondaryUsedPercent: 0, secondaryResetsAt: nil, secondaryWindowMinutes: 10080, usageUpdatedAt: sleepEnd)
let origInactive2 = AccountInfo(number: 2, accountKey: "acct-2", alias: "account2", email: "b@x.invalid", plan: "prolite", active: false,
                                primaryUsedPercent: 29, primaryResetsAt: nil, primaryWindowMinutes: 10080, secondaryUsedPercent: nil, secondaryResetsAt: nil, usageUpdatedAt: sleepEnd)
let relogged1Inactive = AccountInfo(number: 1, accountKey: "acct-1", alias: "account1", email: "a@x.invalid", plan: "plus", active: false,
                                    primaryUsedPercent: 0, primaryResetsAt: nil, primaryWindowMinutes: 300, secondaryUsedPercent: 0, secondaryResetsAt: nil, secondaryWindowMinutes: 10080, usageUpdatedAt: sleepEnd)
loginPreserveModel.accounts = [relogged1Inactive, origActive2]
var restoredSwitchKeys: [String] = []
var loginFetchStep = 0
loginPreserveModel.performSwitch = { key, _ in
    restoredSwitchKeys.append(key)
    return ""
}
loginPreserveModel.fetchAccounts = { _, _ in
    loginFetchStep += 1
    // 第 1 次读取是刚登完 acct-1（CLI 把 active 切到了 acct-1），第 2 次读取是自动切回 acct-2 后
    return loginFetchStep == 1 ? [relogged1Active, origInactive2] : [relogged1Inactive, origActive2]
}
loginPreserveModel.restartChatGPT = { _ in fatalError("Restoring previous active account must NOT restart ChatGPT!") }
loginPreserveModel.prepareLoginContext(for: .add)
loginPreserveModel.finishLoginSuccess(kind: .add)
waitUntil { loginPreserveModel.lastMessage != nil && !loginPreserveModel.isRefreshing && !restoredSwitchKeys.isEmpty }
precondition(restoredSwitchKeys == ["account2"], "Expected automatic switch-back to account2, got \(restoredSwitchKeys)")
precondition(loginPreserveModel.activeAccount?.accountKey == "acct-2", "Expected account2 to remain active!")
precondition(loginPreserveModel.lastMessage?.contains("继续保持使用") == true)

// 15) 桌面端实际运行账号感知（当未重启 Codex 导致 auth.json 停留在账号 1，而桌面会话仍在账号 2 写入时精准识别！）
let liveDetectDir = tokenDir.appendingPathComponent("live-detect", isDirectory: true)
try FileManager.default.createDirectory(at: liveDetectDir, withIntermediateDirectories: true)
let fakeAuthFile = liveDetectDir.appendingPathComponent("auth.json")
try Data("{}".utf8).write(to: fakeAuthFile)
let oldAuthDate = Date().addingTimeInterval(-3600)
try FileManager.default.setAttributes([.modificationDate: oldAuthDate], ofItemAtPath: fakeAuthFile.path)
let liveSessFile = liveDetectDir.appendingPathComponent("rollout-live.jsonl")
let liveCreatedIso = ISO8601DateFormatter().string(from: Date())
let liveMetaLine = "{\"timestamp\":\"\(liveCreatedIso)\",\"type\":\"session_meta\",\"payload\":{\"creator_user_id\":\"u-live\",\"creator_account_id\":\"a-live\",\"originator\":\"Codex Desktop\"}}\n"
try Data(liveMetaLine.utf8).write(to: liveSessFile)
let detectedLiveKey = QuotaHistoryService.detectLiveDesktopAccountKey(now: Date(), authFileURL: fakeAuthFile, roots: [liveDetectDir])
precondition(detectedLiveKey == "u-live::a-live", "Expected live desktop account detection, got \(detectedLiveKey ?? "nil")")
// 若 auth.json 比会话更新（已切号并重启），不应误报旧会话账号
try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(30)], ofItemAtPath: fakeAuthFile.path)
let staleDetect = QuotaHistoryService.detectLiveDesktopAccountKey(now: Date(), authFileURL: fakeAuthFile, roots: [liveDetectDir])
precondition(staleDetect == nil, "Must ignore sessions older than auth.json mtime")

// 16) TokenStatsService v4：项目（cwd）/ 账号 / 模型 / 24h 小时分布 / 缓存省下与月度价值预告 + 一键换肤枚举校验
let analyticsDir = tokenDir.appendingPathComponent("analytics-v4", isDirectory: true)
try FileManager.default.createDirectory(at: analyticsDir, withIntermediateDirectories: true)
let analyticsFile = analyticsDir.appendingPathComponent("rollout-v4.jsonl")
let analyticsCache = analyticsDir.appendingPathComponent("cache-v4.json")
let isoNow = ISO8601DateFormatter().string(from: Date())
let v4Lines = [
    "{\"timestamp\":\"\(isoNow)\",\"type\":\"session_meta\",\"payload\":{\"cwd\":\"/Users/dev/my-awesome-app\",\"creator_user_id\":\"u-bill\",\"creator_account_id\":\"a-bill\"}}",
    "{\"timestamp\":\"\(isoNow)\",\"type\":\"turn_context\",\"payload\":{\"model\":\"gpt-5.4\"}}",
    "{\"timestamp\":\"\(isoNow)\",\"type\":\"event_msg\",\"payload\":{\"type\":\"token_count\",\"info\":{\"total_token_usage\":{\"input_tokens\":1000000,\"cached_input_tokens\":900000,\"output_tokens\":100000,\"total_tokens\":1100000}}}}"
].joined(separator: "\n") + "\n"
try Data(v4Lines.utf8).write(to: analyticsFile)
let v4Summary = TokenStatsService.loadSummary(dayCount: 31, now: Date(), roots: [analyticsDir], cacheURL: analyticsCache)
let v4Bd = v4Summary.breakdown(for: .month)
precondition(v4Bd.projects.count == 1 && v4Bd.projects[0].displayName == "my-awesome-app", "Expected project cwd extraction")
precondition(v4Bd.accounts.count == 1 && v4Bd.accounts[0].accountKey == "u-bill::a-bill", "Expected account extraction")
precondition(v4Bd.models.count == 1 && v4Bd.models[0].model == "gpt-5.4", "Expected model extraction")
precondition(v4Bd.hourly.count == 24 && v4Bd.hourly.reduce(Int64(0)) { $0 + $1.totalTokens } == 1_100_000, "Expected 24h hourly totals")
precondition(v4Bd.cacheSavedUSD > 1.5, "Expected prompt cache savings > $1.50, got \(v4Bd.cacheSavedUSD)")
precondition(v4Summary.forecast.monthForecastUSD >= v4Summary.forecast.monthActualUSD, "Forecast must be >= actual")
precondition(AppThemeSkin.allCases.count == 6 && AppAppearanceMode.allCases.count == 3, "Expected 6 skins & 3 appearance modes")
precondition(AppThemeSkin.obsidianGold.forcedAppearance != nil && AppThemeSkin.classic.forcedAppearance == nil)

// 17) 实用工具套件回归校验：空间清理安全白名单、config.toml 外科修改、系统体检与会话效率/技能/MCP 提取
let kitHome = tokenDir.appendingPathComponent("kit-codex-home", isDirectory: true)
try FileManager.default.createDirectory(at: kitHome.appendingPathComponent("visualizations"), withIntermediateDirectories: true)
try FileManager.default.createDirectory(at: kitHome.appendingPathComponent("computer-use/.refresh-abc"), withIntermediateDirectories: true)
try FileManager.default.createDirectory(at: kitHome.appendingPathComponent("computer-use/Codex Computer Use.app"), withIntermediateDirectories: true)
try FileManager.default.createDirectory(at: kitHome.appendingPathComponent("thread-writer-locks"), withIntermediateDirectories: true)
try FileManager.default.createDirectory(at: kitHome.appendingPathComponent("sessions"), withIntermediateDirectories: true)

let oldDate = Date().addingTimeInterval(-20 * 86400)
let oldViz = kitHome.appendingPathComponent("visualizations/old-shot.png")
try Data(repeating: 7, count: 4096).write(to: oldViz)
try FileManager.default.setAttributes([.modificationDate: oldDate], ofItemAtPath: oldViz.path)
let refreshFile = kitHome.appendingPathComponent("computer-use/.refresh-abc/tmp.bin")
try Data(repeating: 3, count: 2048).write(to: refreshFile)
try FileManager.default.setAttributes([.modificationDate: oldDate], ofItemAtPath: kitHome.appendingPathComponent("computer-use/.refresh-abc").path)
let protectedAuth = kitHome.appendingPathComponent("auth.json")
try Data("{\"keep\":true}".utf8).write(to: protectedAuth)
let appBin = kitHome.appendingPathComponent("computer-use/Codex Computer Use.app/bin")
try Data("app".utf8).write(to: appBin)

precondition(!CodexCleanerService.isSafeToClean(path: protectedAuth.path, codexHome: kitHome), "Must NEVER allow cleaning auth.json")
precondition(!CodexCleanerService.isSafeToClean(path: appBin.path, codexHome: kitHome), "Must NEVER allow cleaning .app bundle")
precondition(CodexCleanerService.isSafeToClean(path: oldViz.path, codexHome: kitHome))
let scanRes = CodexCleanerService.scan(retentionDays: 14, now: Date(), codexHome: kitHome)
precondition(scanRes.totalReclaimableBytes >= 6144, "Expected >=6144 reclaimable bytes, got \(scanRes.totalReclaimableBytes)")
let cleanTargets = scanRes.categories.filter { $0.category == .visualizations || $0.category == .computerUseRefresh }
let cleanOut = CodexCleanerService.clean(categories: cleanTargets, codexHome: kitHome)
precondition(cleanOut.removedItems >= 2 && FileManager.default.fileExists(atPath: protectedAuth.path) && FileManager.default.fileExists(atPath: appBin.path))

// Config Center surgical TOML edit + backup
let sampleToml = """
model = "gpt-5.3-codex"
model_reasoning_effort = "medium"

[mcp_servers.node_repl]
command = "/bin/node_repl"

[mcp_servers.node_repl.env]
FOO = "bar"

[mcp_servers.pachat]
url = "https://pachat.ai/mcp"
enabled = false
"""
try sampleToml.write(to: kitHome.appendingPathComponent("config.toml"), atomically: true, encoding: .utf8)
let snap1 = CodexConfigService.loadSnapshot(codexHome: kitHome)
precondition(snap1.model == "gpt-5.3-codex" && snap1.reasoningEffort == "medium")
precondition(snap1.mcpServers.count == 2, "Must ignore .env subtable; got \(snap1.mcpServers.count)")
precondition(snap1.mcpServers[0].name == "node_repl" && snap1.mcpServers[0].enabled == true)
precondition(snap1.mcpServers[1].name == "pachat" && snap1.mcpServers[1].enabled == false && snap1.mcpServers[1].transport == "HTTP")
try CodexConfigService.setMcpEnabled(name: "node_repl", enabled: false, codexHome: kitHome)
try CodexConfigService.setMcpEnabled(name: "pachat", enabled: true, codexHome: kitHome)
try CodexConfigService.updateCoreModelSettings(model: "gpt-6.3-astra", reasoningEffort: "xhigh", codexHome: kitHome)
let snap2 = CodexConfigService.loadSnapshot(codexHome: kitHome)
precondition(snap2.model == "gpt-6.3-astra" && snap2.reasoningEffort == "xhigh")
precondition(snap2.mcpServers.first(where: { $0.name == "node_repl" })?.enabled == false)
precondition(snap2.mcpServers.first(where: { $0.name == "pachat" })?.enabled == true)
let rawAfterToml = try String(contentsOf: kitHome.appendingPathComponent("config.toml"), encoding: .utf8)
precondition(rawAfterToml.contains("FOO = \"bar\""), "Surgical TOML edit must preserve subtable env!")
precondition(FileManager.default.fileExists(atPath: kitHome.appendingPathComponent("config.toml.codexdeck.bak").path))

// Health Check orphan process & stale lock detection
let staleLock = kitHome.appendingPathComponent("thread-writer-locks/dead.lock")
try Data("1".utf8).write(to: staleLock)
try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-5 * 3600)], ofItemAtPath: staleLock.path)
let fakeProcs = [
    CodexHealthService.ProcessEntry(pid: 88888, ppid: 1, command: "/Applications/ChatGPT.app/Contents/Resources/cua_node/bin/node_repl"),
    CodexHealthService.ProcessEntry(pid: 88889, ppid: 1234, command: "/Applications/ChatGPT.app/Contents/Resources/cua_node/bin/node_repl") // active child, must NOT be flagged!
]
let healthRep = CodexHealthService.runDiagnostics(
    isDesktopAuthDesynced: true, liveAccountName: "账号 2", authAccountName: "账号 1",
    managedSeamlessPid: nil, reloginAccountCount: 0, cliInstalled: true,
    codexHome: kitHome, processesOverride: fakeProcs
)
precondition(healthRep.issueCount == 2, "Expected auth desync + 1 ppid=1 orphan, got \(healthRep.issueCount)")
precondition(healthRep.items.contains(where: { $0.id == "stale_locks" && $0.severity == .warning }))

// SessionHistoryService: response time, duration, token speed, skills, MCP & Markdown report
let sessFile = kitHome.appendingPathComponent("sessions/rollout-test-metrics.jsonl")
let sessCache = kitHome.appendingPathComponent("sess-cache.json")
let sessLines = [
    "{\"timestamp\":\"2026-12-30T10:00:00.000Z\",\"type\":\"session_meta\",\"payload\":{\"id\":\"sess-001\",\"cwd\":\"/Users/dev/demo-proj\",\"creator_user_id\":\"u1\",\"creator_account_id\":\"a1\",\"originator\":\"Codex Desktop\"}}",
    "{\"timestamp\":\"2026-12-30T10:00:00.500Z\",\"type\":\"turn_context\",\"payload\":{\"model\":\"gpt-5.4\"}}",
    "{\"timestamp\":\"2026-12-30T10:00:01.000Z\",\"type\":\"event_msg\",\"payload\":{\"type\":\"task_started\"}}",
    "{\"timestamp\":\"2026-12-30T10:00:01.100Z\",\"type\":\"response_item\",\"payload\":{\"type\":\"message\",\"role\":\"user\",\"content\":[{\"type\":\"input_text\",\"text\":\"帮我部署服务并检查浏览器\"}]}}",
    "{\"timestamp\":\"2026-12-30T10:00:03.000Z\",\"type\":\"response_item\",\"payload\":{\"type\":\"function_call\",\"name\":\"js\",\"namespace\":\"mcp__cua_repl\",\"arguments\":\"/Users/dev/.agents/skills/docker-remote-deploy/SKILL.md\"}}",
    "{\"timestamp\":\"2026-12-30T10:00:11.000Z\",\"type\":\"event_msg\",\"payload\":{\"type\":\"token_count\",\"info\":{\"total_token_usage\":{\"input_tokens\":100000,\"cached_input_tokens\":80000,\"output_tokens\":2000,\"total_tokens\":102000}}}}",
    "{\"timestamp\":\"2026-12-30T10:00:12.000Z\",\"type\":\"response_item\",\"payload\":{\"type\":\"message\",\"role\":\"assistant\",\"content\":[{\"type\":\"output_text\",\"text\":\"已完成部署与检查。\"}]}}",
    "{\"timestamp\":\"2026-12-30T10:00:13.000Z\",\"type\":\"event_msg\",\"payload\":{\"type\":\"task_complete\",\"last_agent_message\":\"已完成部署与检查。\"}}"
].joined(separator: "\n") + "\n"
try Data(sessLines.utf8).write(to: sessFile)
let loadedSessions = SessionHistoryService.loadSessions(dayCount: 90, maxSessions: 50, now: Date(), codexHome: kitHome, cacheURL: sessCache)
precondition(loadedSessions.count == 1, "Expected 1 parsed session")
let sRec = loadedSessions[0]
precondition(sRec.title.contains("帮我部署服务"), "Expected cleaned user prompt as title, got \(sRec.title)")
precondition(sRec.projectName == "demo-proj" && sRec.model == "gpt-5.4")
precondition(abs((sRec.avgFirstResponseSeconds ?? 0) - 2.0) < 0.2, "Expected ~2.0s first response, got \(sRec.avgFirstResponseSeconds ?? -1)")
precondition(abs(sRec.activeDurationSeconds - 12.0) < 0.2, "Expected 12s active turn duration, got \(sRec.activeDurationSeconds)")
precondition((sRec.outputTokensPerSecond ?? 0) > 100, "Expected ~200 tok/s output speed, got \(sRec.outputTokensPerSecond ?? -1)")
precondition(sRec.skills["docker-remote-deploy"] == 1, "Expected docker-remote-deploy skill")
precondition(sRec.mcpServers["cua_repl"] == 1, "Expected cua_repl MCP server")
let trMsgs = SessionHistoryService.loadTranscript(filePath: sessFile.path)
precondition(trMsgs.count == 2 && trMsgs[0].role == "user" && trMsgs[1].role == "assistant")
let mdOut = SessionHistoryService.buildMarkdownReport(session: sRec, accountDisplayName: "账号 1", messages: trMsgs)
precondition(mdOut.contains("docker-remote-deploy") && mdOut.contains("cua_repl") && mdOut.contains("tok/s"))

// 18) SkinStoreService: 6 内置 + 8 可下载商店皮肤包、本地保存/加载/导入/卸载校验
let skinDir = tokenDir.appendingPathComponent("skins-store-test", isDirectory: true)
precondition(SkinStoreService.builtInSkins.count == 6 && SkinStoreService.bundledStoreCatalog.count == 8)
let sakuraPack = SkinStoreService.bundledStoreCatalog.first(where: { $0.id == "sakura-breeze" })!
try SkinStoreService.saveInstalledSkin(sakuraPack, directory: skinDir)
let loadedCustom = SkinStoreService.loadInstalledCustomSkins(directory: skinDir)
precondition(loadedCustom.count == 1 && loadedCustom[0].id == "sakura-breeze" && loadedCustom[0].patternStyle == "sakuraGlow")
SkinStoreService.uninstallSkin(id: "sakura-breeze", directory: skinDir)
precondition(SkinStoreService.loadInstalledCustomSkins(directory: skinDir).isEmpty)

// 19) CodexThemeService: 官方 config.toml [desktop] 皮肤写入/读取/恢复 + codex-theme-v1 序列化与口令导入校验
let codexSkinHome = tokenDir.appendingPathComponent("codex-theme-home", isDirectory: true)
try FileManager.default.createDirectory(at: codexSkinHome, withIntermediateDirectories: true)
let baseCfg = """
model = "gpt-6.3-astra"

[desktop]
localeOverride = "zh-CN"
toys-confetti-enabled = true

[tui]
screen_reader_detection_done = true
"""
try baseCfg.write(to: codexSkinHome.appendingPathComponent("config.toml"), atomically: true, encoding: .utf8)
let cyberPack = CodexThemeService.bundledStorePacks.first(where: { $0.id == "codex-cyberpunk" })!
try CodexThemeService.applyToCodexDesktop(cyberPack, codexHome: codexSkinHome)
let readBack = CodexThemeService.readCurrentDesktopTheme(codexHome: codexSkinHome, installedPacks: CodexThemeService.builtInPacks + [cyberPack])
precondition(readBack.appearanceTheme == "dark" && readBack.codeThemeId == "dracula" && readBack.matchedPackId == "codex-cyberpunk", "Unexpected readBack: \(readBack)")
let afterRaw = try String(contentsOf: codexSkinHome.appendingPathComponent("config.toml"), encoding: .utf8)
precondition(afterRaw.contains("localeOverride = \"zh-CN\"") && afterRaw.contains("screen_reader_detection_done = true"), "Must preserve unrelated [desktop] & [tui] keys!")
precondition(afterRaw.contains("[desktop.appearanceDarkChromeTheme]") && afterRaw.contains("[desktop.appearanceDarkChromeTheme.semanticColors]"))
precondition(afterRaw.contains("code = \"\"") && afterRaw.contains("ui = \"\"") && afterRaw.contains("accessibilityHighContrast = false"), "Must write Zod-required fonts.code/ui and disable accessibilityHighContrast so Codex applies custom themes!")
// codex-theme-v1 双向 round-trip
let v1Str = cyberPack.codexThemeV1String
precondition(v1Str.hasPrefix("codex-theme-v1:{"))
let parsedV1 = CodexThemeService.parseCodexThemeV1String(v1Str, customName: "测试赛博")
precondition(parsedV1 != nil && parsedV1?.accent == cyberPack.accent && parsedV1?.surface == cyberPack.surface && parsedV1?.codeThemeId == "dracula")
// 恢复官方默认
try CodexThemeService.resetCodexDesktopToDefault(codexHome: codexSkinHome)
let resetRaw = try String(contentsOf: codexSkinHome.appendingPathComponent("config.toml"), encoding: .utf8)
precondition(!resetRaw.contains("[desktop.appearanceDarkChromeTheme]") && resetRaw.contains("appearanceTheme = \"system\""))

// 20) 自动接力 4 大根因回归：配置自愈 + 实时本地触顶检测 + 撞上限/已完结会话不误判为忙碌
UserDefaults.standard.set(true, forKey: "seamlessModeEnabled")
UserDefaults.standard.removeObject(forKey: "autoRelayEnabled")
let healedModel = AppModel(startAutomatically: false, resetStore: ResetStore(fileURL: file))
precondition(healedModel.seamlessModeEnabled && healedModel.autoRelayEnabled, "seamlessModeEnabled=true MUST self-heal autoRelayEnabled=true!")
UserDefaults.standard.removeObject(forKey: "seamlessModeEnabled")
UserDefaults.standard.removeObject(forKey: "autoRelayEnabled")

let exhaustDir = tokenDir.appendingPathComponent("exhaust-detect", isDirectory: true)
try FileManager.default.createDirectory(at: exhaustDir, withIntermediateDirectories: true)
let nowIso = ISO8601DateFormatter().string(from: Date())
let exhaustedSess = exhaustDir.appendingPathComponent("rollout-hit-limit.jsonl")
let exhaustedLines = [
    "{\"timestamp\":\"\(nowIso)\",\"type\":\"session_meta\",\"payload\":{\"creator_user_id\":\"u-hit\",\"creator_account_id\":\"a-hit\",\"originator\":\"Codex Desktop\"}}",
    "{\"timestamp\":\"\(nowIso)\",\"type\":\"event_msg\",\"payload\":{\"type\":\"token_count\",\"rate_limits\":{\"limit_id\":\"codex\",\"primary\":{\"used_percent\":100.0,\"window_minutes\":10080}}}}",
    "{\"timestamp\":\"\(nowIso)\",\"type\":\"event_msg\",\"payload\":{\"type\":\"task_complete\",\"error\":{\"message\":\"You’ve hit your usage limit. Visit https://chatgpt.com\"}}}"
].joined(separator: "\n") + "\n"
try Data(exhaustedLines.utf8).write(to: exhaustedSess)
let detectedExhaust = SeamlessSwitchEngine.detectRecentExhaustionSignal(withinSeconds: 180, now: Date(), roots: [exhaustDir])
precondition(detectedExhaust != nil && detectedExhaust?.accountKey == "u-hit::a-hit" && detectedExhaust?.hitPrimary == true, "Must detect local 100% usage limit signal")
precondition(!SeamlessSwitchEngine.isAnySessionBusy(quietSeconds: 45, now: Date(), roots: [exhaustDir]), "Exhausted/completed session must NOT be treated as busy!")

// 正在输出中的会话仍应准确识别为 busy
let activeBusyDir = tokenDir.appendingPathComponent("active-busy", isDirectory: true)
try FileManager.default.createDirectory(at: activeBusyDir, withIntermediateDirectories: true)
let busySess = activeBusyDir.appendingPathComponent("rollout-busy.jsonl")
try Data("{\"timestamp\":\"\(nowIso)\",\"type\":\"response_item\",\"payload\":{\"type\":\"custom_tool_call\",\"name\":\"exec\"}}\n".utf8).write(to: busySess)
precondition(SeamlessSwitchEngine.isAnySessionBusy(quietSeconds: 45, now: Date(), roots: [activeBusyDir]), "Actively running session must still be detected as busy!")

// 21) 旧线程换号续写防误报：账号 2 在 10 天前创建的线程，今天切到账号 1（Plus）重启后继续往同一文件追加 Plus 5h+周额度，
//     必须精准识别当前运行的是「账号 1」且将新采样归还给「账号 1」（彻底消除误报「待重启生效」与账号 2 电量图假重置！）
let crossDir = tokenDir.appendingPathComponent("cross-resume", isDirectory: true)
try FileManager.default.createDirectory(at: crossDir, withIntermediateDirectories: true)
let crossAuth = crossDir.appendingPathComponent("auth.json")
try Data("{}".utf8).write(to: crossAuth)
try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-120)], ofItemAtPath: crossAuth.path)
let oldCreatedIso = ISO8601DateFormatter().string(from: Date().addingTimeInterval(-10 * 86400))
let wkReset1 = Date().timeIntervalSince1970 + 6 * 86400
let wkReset2 = Date().timeIntervalSince1970 + 5 * 86400
let accPlus1 = AccountInfo(number: 1, accountKey: "u1::a1", alias: "account1", email: "p1@x.invalid", plan: "plus", active: true,
                           primaryUsedPercent: 56, primaryResetsAt: Date().timeIntervalSince1970 + 3600, primaryWindowMinutes: 300,
                           secondaryUsedPercent: 9, secondaryResetsAt: wkReset1, secondaryWindowMinutes: 10080, usageUpdatedAt: Date().timeIntervalSince1970)
let accPro2 = AccountInfo(number: 2, accountKey: "u2::a2", alias: "account2", email: "p2@x.invalid", plan: "prolite", active: false,
                          primaryUsedPercent: 100, primaryResetsAt: wkReset2, primaryWindowMinutes: 10080,
                          secondaryUsedPercent: nil, secondaryResetsAt: nil, secondaryWindowMinutes: nil, usageUpdatedAt: Date().timeIntervalSince1970)
let resumedFile = crossDir.appendingPathComponent("rollout-old-resumed.jsonl")
let resumedLines = [
    "{\"timestamp\":\"\(oldCreatedIso)\",\"type\":\"session_meta\",\"payload\":{\"creator_user_id\":\"u2\",\"creator_account_id\":\"a2\",\"originator\":\"Codex Desktop\"}}",
    "{\"timestamp\":\"\(nowIso)\",\"type\":\"event_msg\",\"payload\":{\"type\":\"token_count\",\"rate_limits\":{\"limit_id\":\"codex\",\"primary\":{\"used_percent\":56.0,\"window_minutes\":300,\"resets_at\":\(Int(Date().timeIntervalSince1970 + 3600))},\"secondary\":{\"used_percent\":9.0,\"window_minutes\":10080,\"resets_at\":\(Int(wkReset1))}}}}"
].joined(separator: "\n") + "\n"
try Data(resumedLines.utf8).write(to: resumedFile)
let liveResolved = QuotaHistoryService.detectLiveDesktopAccountKey(now: Date(), authFileURL: crossAuth, roots: [crossDir], accounts: [accPlus1, accPro2])
precondition(liveResolved == "u1::a1", "Cross-account resumed thread must identify real running account u1::a1, got \(liveResolved ?? "nil")")
let reassignedKey = QuotaHistoryService.resolveSampleAccountKey(originalAccountKey: "u2::a2", hasFiveHourWindow: true, fiveHourResetsAt: Date().timeIntervalSince1970 + 3600, weeklyResetsAt: wkReset1, accounts: [accPlus1, accPro2])
precondition(reassignedKey == "u1::a1", "Cross-account resumed sample must be reassigned to u1::a1, not pollute u2::a2!")

print("Account regression tests passed")
