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
print("Account regression tests passed")
