import Foundation

struct TiboResetEvent: Identifiable {
    let id: String
    let date: Date
    let urlString: String?
    let summary: String
}

struct TiboStatus {
    let answer: String
    let probability24: Int?
    let probability48: Int?
    let promiseActive: Bool
    let promiseQuote: String?
    let promiseURL: String?
    let teaseActive: Bool
    let teaseQuote: String?
    let teaseURL: String?
    let lastResetID: String?
    let lastResetAt: Date?
    let lastResetText: String?
    let lastResetURL: String?
    let forecastUpdatedAt: Date?
    let updatedAt: Date?
    let windowLabel: String?
    let windowStart: Date?
    let windowEnd: Date?
    let windowTargetAt: Date?

    var isPromised: Bool { promiseActive || answer == "promised" }
}

struct TiboFetchResult {
    let status: TiboStatus
    let history: [TiboResetEvent]
    let warning: String?
}

enum TiboServiceError: LocalizedError {
    case requestFailed(String)
    case badResponse(String)

    var errorDescription: String? {
        switch self {
        case .requestFailed(let msg): return msg
        case .badResponse(let msg): return msg
        }
    }
}

enum TiboService {
    static let notifyURL = URL(string: "https://tiboreset.com/wp-content/uploads/tiboreset/v1/notify.json")!
    static let forecastURL = URL(string: "https://codex-reset.com/api/forecast")!
    static let timelineURL = URL(string: "https://codex-reset.com/api/timeline")!

    private static let dateLock = NSLock()
    private static let fractionalFormatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    private static let plainFormatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    static func parseDate(_ value: Any?) -> Date? {
        guard let string = value as? String, !string.isEmpty else { return nil }
        dateLock.lock()
        defer { dateLock.unlock() }
        return fractionalFormatter.date(from: string) ?? plainFormatter.date(from: string)
    }

    static func cleanQuote(_ text: String?) -> String {
        guard let text else { return "" }
        let withoutLinks = text.replacingOccurrences(of: "https?://\\S+", with: "", options: .regularExpression)
        return withoutLinks
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func deadlineDescription(_ date: Date, now: Date) -> String {
        if date.timeIntervalSince(now) <= 0 { return "已到预告窗口，等待生效" }
        return "\(AppFormat.countdown(until: date.timeIntervalSince1970, now: now))到点"
    }

    private final class HTTPBox: @unchecked Sendable {
        var data: Data?
        var error: Error?
        var statusCode: Int = 0
    }

    private final class ResultBox<T>: @unchecked Sendable {
        var value: T?
    }

    static func fetchAll() throws -> TiboFetchResult {
        let notify = try fetchJSON(url: notifyURL)
        let promiseActive = notify["promise_active"] as? Bool ?? false
        let answer = notify["answer"] as? String ?? "no"
        let teaseActive = notify["tease_active"] as? Bool ?? false
        let needsWindow = promiseActive || answer == "promised" || teaseActive

        // 并行请求 timeline 与（需要时的）forecast，避免三段串行阻塞。
        let group = DispatchGroup()
        let timelineBox = ResultBox<Result<[String: Any], Error>>()
        let windowBox = ResultBox<(label: String?, start: Date?, end: Date?, target: Date?)?>()

        group.enter()
        DispatchQueue.global(qos: .utility).async {
            timelineBox.value = Result { try fetchJSON(url: timelineURL) }
            group.leave()
        }
        if needsWindow {
            group.enter()
            DispatchQueue.global(qos: .utility).async {
                windowBox.value = try? fetchForecastWindow()
                group.leave()
            }
        }
        group.wait()

        let window = windowBox.value ?? nil
        let status = parseStatus(notify: notify, window: window)
        var history: [TiboResetEvent] = []
        var warning: String?
        if let timelineResult = timelineBox.value {
            switch timelineResult {
            case .success(let timeline):
                history = parseHistory(timeline: timeline)
            case .failure(let error):
                warning = "历史记录获取失败：\(AppFormat.shortMessage(error.localizedDescription))"
            }
        }
        return TiboFetchResult(status: status, history: history, warning: warning)
    }

    static func fetchForecastWindow() throws -> (label: String?, start: Date?, end: Date?, target: Date?)? {
        let forecast = try fetchJSON(url: forecastURL)
        return parseWindow(forecast: forecast)
    }

    private static func fetchJSON(url: URL) throws -> [String: Any] {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 10
        config.timeoutIntervalForResource = 18
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }

        var request = URLRequest(url: url)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("CodexSwitch/1.0 (macOS)", forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        let semaphore = DispatchSemaphore(value: 0)
        let box = HTTPBox()
        let task = session.dataTask(with: request) { data, response, error in
            box.data = data
            box.error = error
            box.statusCode = (response as? HTTPURLResponse)?.statusCode ?? 0
            semaphore.signal()
        }
        task.resume()
        if semaphore.wait(timeout: .now() + 20) == .timedOut {
            task.cancel()
            throw TiboServiceError.requestFailed("请求超时：\(url.host ?? "network")")
        }
        if let resultError = box.error {
            throw TiboServiceError.requestFailed(resultError.localizedDescription)
        }
        guard box.statusCode == 200 else {
            throw TiboServiceError.badResponse("HTTP \(box.statusCode)：\(url.host ?? "network")")
        }
        guard let resultData = box.data,
              let object = try JSONSerialization.jsonObject(with: resultData) as? [String: Any] else {
            throw TiboServiceError.badResponse("返回内容不是 JSON 对象")
        }
        return object
    }

    private static func intValue(_ value: Any?) -> Int? {
        if let n = value as? NSNumber { return n.intValue }
        if let s = value as? String { return Int(s) }
        return nil
    }

    private static func parseStatus(notify: [String: Any],
                                    window: (label: String?, start: Date?, end: Date?, target: Date?)?) -> TiboStatus {
        let answer = notify["answer"] as? String ?? "no"
        let promiseActive = notify["promise_active"] as? Bool ?? false
        let teaseActive = notify["tease_active"] as? Bool ?? false
        let lastAt = parseDate(notify["last_reset_at"])

        return TiboStatus(answer: answer,
                          probability24: intValue(notify["prob_24"]),
                          probability48: intValue(notify["prob_48"]),
                          promiseActive: promiseActive,
                          promiseQuote: notify["promise_quote"] as? String,
                          promiseURL: notify["promise_url"] as? String,
                          teaseActive: teaseActive,
                          teaseQuote: notify["tease_quote"] as? String,
                          teaseURL: notify["tease_url"] as? String,
                          lastResetID: notify["last_reset_id"] as? String,
                          lastResetAt: lastAt,
                          lastResetText: notify["last_reset_text"] as? String,
                          lastResetURL: notify["last_reset_url"] as? String,
                          forecastUpdatedAt: parseDate(notify["forecast_updated_at"]),
                          updatedAt: parseDate(notify["updated_at"]),
                          windowLabel: window?.label,
                          windowStart: window?.start,
                          windowEnd: window?.end,
                          windowTargetAt: window?.target)
    }

    private static func parseWindow(forecast: [String: Any]) -> (label: String?, start: Date?, end: Date?, target: Date?)? {
        guard let signal = forecast["official_signal"] as? [String: Any],
              let window = signal["window"] as? [String: Any] else { return nil }
        let label = window["label"] as? String
        let start = parseDate(window["start_at"])
        let end = parseDate(window["end_at"])
        let target = parseDate(window["target_at"])
        guard label != nil || start != nil || end != nil || target != nil else { return nil }
        return (label, start, end, target)
    }

    private static func parseHistory(timeline: [String: Any]) -> [TiboResetEvent] {
        guard let rawEvents = timeline["events"] as? [[String: Any]] else { return [] }
        var events: [TiboResetEvent] = []
        var seenIDs = Set<String>()
        for raw in rawEvents {
            guard (raw["type"] as? String) == "reset",
                  (raw["confirmed"] as? Bool) == true,
                  (raw["scope"] as? String) == "global" else { continue }
            guard let id = raw["id"] as? String, !seenIDs.contains(id) else { continue }
            guard let date = parseDate(raw["announced_at"]) ?? parseDate(raw["observed_at"]) else { continue }
            seenIDs.insert(id)
            let summary = cleanQuote(raw["summary"] as? String)
            events.append(TiboResetEvent(id: id,
                                         date: date,
                                         urlString: raw["url"] as? String,
                                         summary: summary))
        }
        events.sort { $0.date > $1.date }
        return Array(events.prefix(6))
    }
}
