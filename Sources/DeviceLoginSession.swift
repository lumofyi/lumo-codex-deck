import Foundation
import Darwin

enum DeviceLoginOutcome {
    case success(String)
    case cancelled
    case failure(String)
}

/// Runs the official `codex-auth login --device-auth` flow, parses the one-time
/// device code from its output, and can cancel the whole child process tree.
final class DeviceLoginSession {
    static let deviceURL = "https://auth.openai.com/codex/device"

    private let process = Process()
    private let outPipe = Pipe()
    private let errPipe = Pipe()
    private let parseQueue = DispatchQueue(label: "com.zengdada.codexswitch.device-login")
    private let stateLock = NSLock()

    private var rawBuffer = Data()
    private var codeReported = false
    private var cancelled = false
    private var finished = false
    private var started = false
    private var killWorkItem: DispatchWorkItem?

    var onCode: ((String, String) -> Void)?
    var onFinished: ((DeviceLoginOutcome) -> Void)?

    func start() {
        stateLock.lock()
        guard !started else {
            stateLock.unlock()
            return
        }
        started = true
        stateLock.unlock()

        process.executableURL = URL(fileURLWithPath: CodexService.authPath)
        process.arguments = ["login", "--device-auth"]
        process.environment = CodexService.environment()
        process.standardOutput = outPipe
        process.standardError = errPipe

        outPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil; return }
            self?.consume(data)
        }
        errPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil; return }
            self?.consume(data)
        }

        process.terminationHandler = { [weak self] proc in
            guard let self else { return }
            self.cancelPendingKill()
            let status = proc.terminationStatus
            self.parseQueue.asyncAfter(deadline: .now() + 0.15) { [weak self] in
                guard let self else { return }
                let clean = self.cleanText(self.decodeBuffer())
                let outcome: DeviceLoginOutcome
                if self.isCancelled() {
                    outcome = .cancelled
                } else if status == 0 {
                    outcome = .success(clean)
                } else {
                    outcome = .failure(self.extractFailure(clean, status: status))
                }
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.markFinishedIfNeeded() else { return }
                    self.onFinished?(outcome)
                }
            }
        }

        do {
            try process.run()
        } catch {
            let outcome = DeviceLoginOutcome.failure("无法启动 codex-auth：\(error.localizedDescription)")
            DispatchQueue.main.async { [weak self] in
                guard let self, self.markFinishedIfNeeded() else { return }
                self.onFinished?(outcome)
            }
        }
    }

    func cancel() {
        stateLock.lock()
        let alreadyCancelled = cancelled
        cancelled = true
        stateLock.unlock()
        if !alreadyCancelled && process.isRunning {
            terminateProcessTree(rootPid: process.processIdentifier)
        }
    }

    private func isCancelled() -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return cancelled
    }

    private func markFinishedIfNeeded() -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        guard !finished else { return false }
        finished = true
        return true
    }

    private func cancelPendingKill() {
        stateLock.lock()
        let work = killWorkItem
        killWorkItem = nil
        stateLock.unlock()
        work?.cancel()
    }

    private func decodeBuffer() -> String {
        String(decoding: rawBuffer, as: UTF8.self)
    }

    private func consume(_ data: Data) {
        guard !data.isEmpty else { return }
        parseQueue.async { [weak self] in
            guard let self else { return }
            self.rawBuffer.append(data)
            if self.rawBuffer.count > 60_000 {
                self.rawBuffer = Data(self.rawBuffer.suffix(40_000))
            }
            if !self.codeReported, let code = self.parseCode(from: self.decodeBuffer()) {
                self.codeReported = true
                DispatchQueue.main.async { [weak self] in
                    guard let self, !self.isCancelled() else { return }
                    self.onCode?(code, Self.deviceURL)
                }
            }
        }
    }

    private func cleanText(_ text: String) -> String {
        let ansiPattern = "\\x1B\\[[0-9;?]*[ -/]*[@-~]"
        let stripped = text.replacingOccurrences(of: ansiPattern, with: "", options: .regularExpression)
        return stripped.replacingOccurrences(of: "\r", with: "")
    }

    private func parseCode(from text: String) -> String? {
        let cleaned = cleanText(text)
        let lines = cleaned.components(separatedBy: "\n")
        for (index, line) in lines.enumerated() where line.contains("Enter this one-time code") {
            let end = min(lines.count - 1, index + 4)
            for candidate in lines[index...end] {
                if let match = firstCode(in: candidate) { return match }
            }
        }
        if cleaned.contains("device code authorization") || cleaned.contains("one-time code") {
            return firstCode(in: cleaned)
        }
        return nil
    }

    private func firstCode(in text: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: "\\b[A-Z0-9]{4}-[A-Z0-9]{4,6}\\b") else { return nil }
        let range = NSRange(text.startIndex..., in: text)
        guard let match = regex.firstMatch(in: text, range: range), let swiftRange = Range(match.range, in: text) else {
            return nil
        }
        return String(text[swiftRange])
    }

    private func extractFailure(_ text: String, status: Int32) -> String {
        let interesting = text
            .components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { line in
                let lower = line.lowercased()
                return lower.contains("error") || lower.contains("failed") || lower.contains("denied")
                    || lower.contains("invalid") || lower.contains("expired") || lower.contains("timed out")
            }
        if let line = interesting.last, !line.isEmpty {
            return line.count > 220 ? String(line.prefix(220)) + "…" : line
        }
        return "登录未完成（codex-auth 退出码 \(status)）"
    }

    // MARK: - Process tree cancellation

    private func terminateProcessTree(rootPid: pid_t) {
        var pids = Set<pid_t>()
        collectDescendants(of: rootPid, into: &pids)
        pids.insert(rootPid)
        for pid in pids { kill(pid, SIGTERM) }
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.process.isRunning else { return }
            // 重新收集仍存活的当前子进程，降低 PID 复用误杀风险。
            var alive = Set<pid_t>()
            self.collectDescendants(of: rootPid, into: &alive)
            alive.insert(rootPid)
            for pid in alive where pids.contains(pid) && kill(pid, 0) == 0 {
                kill(pid, SIGKILL)
            }
        }
        stateLock.lock()
        killWorkItem?.cancel()
        killWorkItem = work
        stateLock.unlock()
        DispatchQueue.global().asyncAfter(deadline: .now() + 1.2, execute: work)
    }

    private func collectDescendants(of pid: pid_t, into pids: inout Set<pid_t>) {
        let pgrep = Process()
        pgrep.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
        pgrep.arguments = ["-P", "\(pid)"]
        let pipe = Pipe()
        pgrep.standardOutput = pipe
        pgrep.standardError = FileHandle.nullDevice
        do {
            try pgrep.run()
            pgrep.waitUntilExit()
        } catch {
            return
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        guard let text = String(data: data, encoding: .utf8) else { return }
        for line in text.split(separator: "\n") {
            if let child = pid_t(line.trimmingCharacters(in: .whitespaces)), child > 0, !pids.contains(child) {
                pids.insert(child)
                collectDescendants(of: child, into: &pids)
            }
        }
    }
}
