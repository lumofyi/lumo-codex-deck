import AppKit

// Headless self-test helpers (do not open UI or create a status item).
let cliArgs = Array(CommandLine.arguments.dropFirst())
if cliArgs.first == "--print-usage" {
    let offline = cliArgs.contains("--offline")
    do {
        let accounts = try CodexService.fetchAccounts(refreshAPI: !offline, timeout: 30)
        for account in accounts {
            let mark = account.active ? "*" : " "
            let p = account.fiveHourRemaining.map { "\($0)%" } ?? "--"
            let w = account.weeklyRemaining.map { "\($0)%" } ?? "--"
            print("\(mark) \(account.number) \(account.alias ?? "-") \(account.email) \(account.planDisplay) 5h剩余=\(p) 周剩余=\(w)")
        }
        exit(0)
    } catch {
        FileHandle.standardError.write(Data(("ERROR: " + error.localizedDescription + "\n").utf8))
        exit(1)
    }
}

if cliArgs.first == "--print-tibo" {
    do {
        let result = try TiboService.fetchAll()
        let s = result.status
        print("answer=\(s.answer) prob24=\(s.probability24.map { "\($0)%" } ?? "-") prob48=\(s.probability48.map { "\($0)%" } ?? "-") promised=\(s.isPromised) tease=\(s.teaseActive)")
        print("quote=\(TiboService.cleanQuote(s.promiseQuote))")
        print("windowEnd=\(s.windowEnd.map { AppFormat.longDateTime($0) } ?? "-") deadline=\(s.windowEnd.map { TiboService.deadlineDescription($0, now: Date()) } ?? "-")")
        print("lastReset=\(s.lastResetAt.map { AppFormat.longDateTime($0) } ?? "-") id=\(s.lastResetID ?? "-")")
        print("history=\(result.history.prefix(3).map { AppFormat.longDateTime($0.date) }.joined(separator: " | "))")
        if let warning = result.warning { print("warning=\(warning)") }
        exit(0)
    } catch {
        FileHandle.standardError.write(Data(("ERROR: " + error.localizedDescription + "\n").utf8))
        exit(1)
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.run()
