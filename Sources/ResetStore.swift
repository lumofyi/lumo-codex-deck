import Foundation

struct ResetEvent: Codable, Identifiable, Equatable {
    let id: String
    let accountEmail: String
    let accountNumber: Int
    let accountName: String
    let window: String
    let windowLabel: String
    let resetAt: TimeInterval
    let detectedAt: TimeInterval
    let remainingBefore: Int?
    let remainingAfter: Int?
}

struct WindowSnapshot: Codable {
    var resetAt: TimeInterval
    var remaining: Int?
}

struct ResetTrackerState: Codable {
    var events: [ResetEvent] = []
    var snapshots: [String: WindowSnapshot] = [:]
    var observedSince: TimeInterval?
}

/// Persists observed quota-reset events and the latest per-window snapshots so
/// resets that happen while the app is closed are still recorded on next launch.
final class ResetStore {
    let fileURL: URL
    private(set) var state: ResetTrackerState

    init(fileURL: URL? = nil) {
        if let fileURL {
            self.fileURL = fileURL
        } else {
            let support = FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Application Support/CodexSwitch", isDirectory: true)
            self.fileURL = support.appendingPathComponent("reset-history.json")
        }
        if let data = try? Data(contentsOf: self.fileURL),
           let decoded = try? JSONDecoder().decode(ResetTrackerState.self, from: data) {
            state = decoded
        } else {
            state = ResetTrackerState()
        }
    }

    var eventsNewestFirst: [ResetEvent] {
        state.events.sorted { $0.resetAt > $1.resetAt }
    }

    /// Returns true when persisted state changed.
    @discardableResult
    func process(accounts: [AccountInfo], now: Date) -> Bool {
        var changed = false
        let nowTs = now.timeIntervalSince1970

        if state.observedSince == nil {
            state.observedSince = nowTs
            changed = true
        }

        for account in accounts {
            let windows: [(key: String, label: String, resetsAt: TimeInterval?, remaining: Int?)] = [
                ("primary", "5 小时", account.fiveHourResetsAt, account.fiveHourRemaining),
                ("secondary", "周额度", account.weeklyResetsAt, account.weeklyRemaining)
            ]

            for window in windows {
                guard let resetsAt = window.resetsAt, resetsAt > 0 else { continue }
                let key = "\(account.email)|\(window.key)"
                let previous = state.snapshots[key]
                let mergedRemaining = window.remaining ?? previous?.remaining

                if let previous, resetsAt > previous.resetAt + 60 {
                    let id = "\(account.email)|\(window.key)|\(Int(previous.resetAt))"
                    if !state.events.contains(where: { $0.id == id }) {
                        let event = ResetEvent(id: id,
                                               accountEmail: account.email,
                                               accountNumber: account.number,
                                               accountName: account.displayName,
                                               window: window.key,
                                               windowLabel: window.label,
                                               resetAt: previous.resetAt,
                                               detectedAt: nowTs,
                                               remainingBefore: previous.remaining,
                                               remainingAfter: window.remaining)
                        state.events.append(event)
                        changed = true
                    }
                }

                let newSnapshot = WindowSnapshot(resetAt: resetsAt, remaining: mergedRemaining)
                if previous?.resetAt != newSnapshot.resetAt || previous?.remaining != newSnapshot.remaining {
                    state.snapshots[key] = newSnapshot
                    changed = true
                }
            }
        }

        if state.events.count > 40 {
            state.events = Array(state.events.suffix(40))
            changed = true
        }

        if changed { save() }
        return changed
    }

    private func save() {
        let fm = FileManager.default
        let dir = fileURL.deletingLastPathComponent()
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true,
                                attributes: [.posixPermissions: 0o700])
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(state) else { return }
        try? data.write(to: fileURL, options: .atomic)
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
    }
}
