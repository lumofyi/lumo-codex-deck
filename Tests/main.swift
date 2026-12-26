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
print("Account regression tests passed")
