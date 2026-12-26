import Foundation
import Darwin

/// 单日 Token 与 API 折算费用统计。
struct DailyTokenStat: Codable, Identifiable, Equatable {
    /// 本地日历日期字符串，格式 `yyyy-MM-dd`
    let dayKey: String
    var inputTokens: Int64
    var cachedInputTokens: Int64
    var outputTokens: Int64
    var totalTokens: Int64
    var estimatedCostUSD: Double

    var id: String { dayKey }

    var uncachedInputTokens: Int64 {
        max(0, inputTokens - cachedInputTokens)
    }

    var cacheHitRate: Int? {
        guard inputTokens > 0 else { return nil }
        return max(0, min(100, Int((Double(cachedInputTokens) / Double(inputTokens) * 100.0).rounded())))
    }

    static func empty(dayKey: String) -> DailyTokenStat {
        DailyTokenStat(dayKey: dayKey, inputTokens: 0, cachedInputTokens: 0, outputTokens: 0, totalTokens: 0, estimatedCostUSD: 0)
    }
}

/// 按模型聚合的 Token 与费用统计。
struct ModelTokenStat: Codable, Identifiable, Equatable {
    let model: String
    var totalTokens: Int64
    var estimatedCostUSD: Double

    var id: String { model }

    var displayName: String {
        model == "default" ? "默认模型" : model
    }
}

/// 近 30 天（含今日、近 7 天、本月累计与模型拆分）的聚合统计快照。
struct TokenUsageSummary: Equatable {
    /// 按日期从新到旧排序（`days.first` 即为今天，默认覆盖最近 30 天）
    let days: [DailyTokenStat]
    let models7d: [ModelTokenStat]
    let modelsMonth: [ModelTokenStat]
    let updatedAt: Date

    var today: DailyTokenStat {
        days.first ?? DailyTokenStat.empty(dayKey: TokenStatsService.dayKey(for: Date()))
    }

    var days7: [DailyTokenStat] {
        Array(days.prefix(7))
    }

    var monthDays: [DailyTokenStat] {
        let prefix = String(today.dayKey.prefix(7)) // yyyy-MM
        return days.filter { $0.dayKey.hasPrefix(prefix) }
    }

    var total7dTokens: Int64 {
        days7.reduce(0) { $0 + $1.totalTokens }
    }

    var total7dCostUSD: Double {
        days7.reduce(0.0) { $0 + $1.estimatedCostUSD }
    }

    var totalMonthTokens: Int64 {
        monthDays.reduce(0) { $0 + $1.totalTokens }
    }

    var totalMonthCostUSD: Double {
        monthDays.reduce(0.0) { $0 + $1.estimatedCostUSD }
    }

    var total30dTokens: Int64 {
        days.reduce(0) { $0 + $1.totalTokens }
    }

    var total30dCostUSD: Double {
        days.reduce(0.0) { $0 + $1.estimatedCostUSD }
    }

    var maxDailyTokens7d: Int64 {
        days7.map(\.totalTokens).max() ?? 0
    }

    /// 兼容旧字段名
    var maxDailyTokens: Int64 { maxDailyTokens7d }
}

/// 模型每百万 Token 官方 API 公开参考费率（美元 / 1M tokens）。
struct ModelPricing {
    let inputPerMillion: Double
    let cachedInputPerMillion: Double
    let outputPerMillion: Double

    static func forModel(_ rawModel: String) -> ModelPricing {
        let m = rawModel.lowercased()
        if m.contains("mini") {
            if m.contains("o4") {
                return ModelPricing(inputPerMillion: 1.10, cachedInputPerMillion: 0.275, outputPerMillion: 4.40)
            }
            return ModelPricing(inputPerMillion: 0.25, cachedInputPerMillion: 0.025, outputPerMillion: 2.00)
        }
        if m.hasPrefix("o3") {
            return ModelPricing(inputPerMillion: 2.00, cachedInputPerMillion: 0.50, outputPerMillion: 8.00)
        }
        if m.contains("gpt-5.2") || m.contains("gpt-5.3") || m.contains("auto-review") {
            return ModelPricing(inputPerMillion: 1.75, cachedInputPerMillion: 0.175, outputPerMillion: 14.00)
        }
        if m.hasPrefix("gpt-5-codex") || m == "gpt-5" || m.hasPrefix("gpt-5.1") {
            return ModelPricing(inputPerMillion: 1.25, cachedInputPerMillion: 0.125, outputPerMillion: 10.00)
        }
        // GPT-5.4 / GPT-6 等最新旗舰模型默认费率
        return ModelPricing(inputPerMillion: 2.50, cachedInputPerMillion: 0.25, outputPerMillion: 15.00)
    }

    func costUSD(input: Int64, cachedInput: Int64, output: Int64, totalFallback: Int64) -> Double {
        if input == 0 && output == 0 && totalFallback > 0 {
            return Double(totalFallback) / 1_000_000.0 * cachedInputPerMillion
        }
        let uncached = max(0, input - cachedInput)
        let cached = min(input, max(0, cachedInput))
        return (Double(uncached) * inputPerMillion
                + Double(cached) * cachedInputPerMillion
                + Double(max(0, output)) * outputPerMillion) / 1_000_000.0
    }
}

/// 高性能本地 `~/.codex/sessions` Token 用量扫描器（支持 30 天/本月聚合与按模型拆分）：
/// - 仅扫描每行前 256 字节定位 `token_count` / `turn_context`，O(1) 跳过数十 MB 的截图/工具输出行；
/// - 文件级字节偏移（`fseeko`）+ `inode` 增量续读，活跃中的数百 MB 会话文件每次增量刷新仅耗时数毫秒；
/// - 首次冷扫描自动 4 线程并行解析。
final class TokenStatsService {
    private struct TokenTuple: Codable, Equatable {
        let input: Int64
        let cached: Int64
        let output: Int64
        let total: Int64
    }

    private struct CachedFileRecord: Codable {
        let inode: UInt64
        let offset: Int64
        let lastModel: String
        let prevTotal: TokenTuple?
        let daily: [String: DailyTokenStat]
        /// key: dayKey -> (model -> ModelTokenStat)
        let modelsByDay: [String: [String: ModelTokenStat]]
    }

    private struct CacheStore: Codable {
        var schemaVersion: Int = 3
        var files: [String: CachedFileRecord] = [:]
    }

    private static let cacheLock = NSLock()
    private static let dayFormatterLock = NSLock()
    private static let dayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = .current
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    static let usdToCnyRate: Double = 7.25

    static var cacheFileURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/LumoCodexDeck/token-stats-cache.json")
    }

    static var defaultSessionRoots: [URL] {
        let codex = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex", isDirectory: true)
        return [
            codex.appendingPathComponent("sessions", isDirectory: true),
            codex.appendingPathComponent("archived_sessions", isDirectory: true)
        ]
    }

    static func dayKey(for date: Date) -> String {
        dayFormatterLock.lock()
        defer { dayFormatterLock.unlock() }
        dayFormatter.timeZone = .current
        return dayFormatter.string(from: date)
    }

    static func shortDayLabel(for dayKey: String, now: Date = Date()) -> String {
        let todayKey = self.dayKey(for: now)
        if dayKey == todayKey { return "今天" }
        if let yesterday = Calendar.current.date(byAdding: .day, value: -1, to: now),
           dayKey == self.dayKey(for: yesterday) {
            return "昨天"
        }
        let parts = dayKey.split(separator: "-")
        if parts.count == 3, let m = Int(parts[1]), let d = Int(parts[2]) {
            return "\(m)/\(d)"
        }
        return dayKey
    }

    static func formatTokens(_ count: Int64) -> String {
        let v = Double(max(0, count))
        if v >= 1_000_000_000 {
            return String(format: "%.2fB", v / 1_000_000_000.0)
        }
        if v >= 1_000_000 {
            let m = v / 1_000_000.0
            return m >= 100 ? String(format: "%.0fM", m) : String(format: "%.1fM", m)
        }
        if v >= 1_000 {
            let k = v / 1_000.0
            return k >= 100 ? String(format: "%.0fK", k) : String(format: "%.1fK", k)
        }
        return "\(count)"
    }

    static func formatUSD(_ usd: Double) -> String {
        if usd <= 0 { return "$0.00" }
        if usd < 0.01 { return "<$0.01" }
        if usd >= 1000 { return String(format: "$%.0f", usd) }
        if usd >= 100 { return String(format: "$%.1f", usd) }
        return String(format: "$%.2f", usd)
    }

    static func formatCNY(_ usd: Double) -> String {
        let cny = max(0, usd * usdToCnyRate)
        if cny < 0.1 { return "¥0" }
        if cny >= 100 { return String(format: "¥%.0f", cny) }
        return String(format: "¥%.1f", cny)
    }

    private struct WorkItem {
        let path: String
        let inode: UInt64
        let size: Int64
        let existing: CachedFileRecord?
    }

    /// 扫描最近 `dayCount` 天（默认 31 天以完整覆盖本月 + 近 7 天）的本地会话日志并返回按日与按模型汇总。
    static func loadSummary(
        dayCount: Int = 31,
        now: Date = Date(),
        roots: [URL]? = nil,
        cacheURL: URL? = nil
    ) -> TokenUsageSummary {
        let cal = Calendar.current
        let count = max(7, dayCount)
        var targetKeys: [String] = []
        for offset in 0..<count {
            if let date = cal.date(byAdding: .day, value: -offset, to: now) {
                targetKeys.append(dayKey(for: date))
            }
        }
        let targetKeySet = Set(targetKeys)
        let keys7Set = Set(targetKeys.prefix(7))
        let monthPrefix = String((targetKeys.first ?? dayKey(for: now)).prefix(7))
        let cutoffDate = cal.date(byAdding: .day, value: -(count + 1), to: now) ?? now

        let searchRoots = roots ?? defaultSessionRoots
        let resolvedCacheURL = cacheURL ?? cacheFileURL

        cacheLock.lock()
        var store = loadCache(from: resolvedCacheURL)
        cacheLock.unlock()

        var cacheDirty = false
        var activePaths = Set<String>()
        var pendingItems: [WorkItem] = []

        let fm = FileManager.default
        let resourceKeys: Set<URLResourceKey> = [.isRegularFileKey, .contentModificationDateKey, .fileSizeKey]

        for root in searchRoots where fm.fileExists(atPath: root.path) {
            guard let enumerator = fm.enumerator(
                at: root,
                includingPropertiesForKeys: Array(resourceKeys),
                options: [.skipsHiddenFiles]
            ) else { continue }

            for case let fileURL as URL in enumerator {
                guard fileURL.pathExtension == "jsonl" else { continue }
                guard let values = try? fileURL.resourceValues(forKeys: resourceKeys),
                      values.isRegularFile == true else { continue }
                let mtime = values.contentModificationDate ?? .distantPast
                if mtime < cutoffDate { continue }

                let path = fileURL.path
                var st = stat()
                guard stat(path, &st) == 0 else { continue }
                let inode = UInt64(st.st_ino)
                let fileSize = Int64(st.st_size)
                activePaths.insert(path)

                if let cached = store.files[path],
                   cached.inode == inode,
                   cached.offset == fileSize {
                    continue
                }
                let reusable: CachedFileRecord? = {
                    guard let cached = store.files[path],
                          cached.inode == inode,
                          cached.offset > 0,
                          cached.offset < fileSize else { return nil }
                    return cached
                }()
                pendingItems.append(WorkItem(path: path, inode: inode, size: fileSize, existing: reusable))
            }
        }

        if !pendingItems.isEmpty {
            cacheDirty = true
            let resultLock = NSLock()
            var updatedRecords: [String: CachedFileRecord] = [:]

            if pendingItems.count == 1 {
                let item = pendingItems[0]
                updatedRecords[item.path] = parseSessionFileIncremental(
                    atPath: item.path,
                    inode: item.inode,
                    existing: item.existing
                )
            } else {
                let items = pendingItems
                let maxWorkers = min(4, items.count)
                let queue = DispatchQueue(label: "com.lumofyi.codexdeck.token-scan", attributes: .concurrent)
                let group = DispatchGroup()
                let sem = DispatchSemaphore(value: maxWorkers)

                for item in items {
                    sem.wait()
                    group.enter()
                    queue.async {
                        let rec = parseSessionFileIncremental(
                            atPath: item.path,
                            inode: item.inode,
                            existing: item.existing
                        )
                        resultLock.lock()
                        updatedRecords[item.path] = rec
                        resultLock.unlock()
                        sem.signal()
                        group.leave()
                    }
                }
                group.wait()
            }

            for (path, rec) in updatedRecords {
                store.files[path] = rec
            }
        }

        let staleKeys = store.files.keys.filter { !activePaths.contains($0) }
        if !staleKeys.isEmpty {
            for k in staleKeys { store.files.removeValue(forKey: k) }
            cacheDirty = true
        }

        if cacheDirty {
            cacheLock.lock()
            saveCache(store, to: resolvedCacheURL)
            cacheLock.unlock()
        }

        var mergedByDay: [String: DailyTokenStat] = [:]
        for key in targetKeys {
            mergedByDay[key] = DailyTokenStat.empty(dayKey: key)
        }
        var models7dMap: [String: ModelTokenStat] = [:]
        var modelsMonthMap: [String: ModelTokenStat] = [:]

        for path in activePaths {
            guard let record = store.files[path] else { continue }
            for (day, stat) in record.daily where targetKeySet.contains(day) {
                var bucket = mergedByDay[day] ?? DailyTokenStat.empty(dayKey: day)
                bucket.inputTokens += stat.inputTokens
                bucket.cachedInputTokens += stat.cachedInputTokens
                bucket.outputTokens += stat.outputTokens
                bucket.totalTokens += stat.totalTokens
                bucket.estimatedCostUSD += stat.estimatedCostUSD
                mergedByDay[day] = bucket
            }
            for (day, dayModels) in record.modelsByDay where targetKeySet.contains(day) {
                let in7d = keys7Set.contains(day)
                let inMonth = day.hasPrefix(monthPrefix)
                guard in7d || inMonth else { continue }
                for (modelName, mStat) in dayModels {
                    if in7d {
                        var cur = models7dMap[modelName] ?? ModelTokenStat(model: modelName, totalTokens: 0, estimatedCostUSD: 0)
                        cur.totalTokens += mStat.totalTokens
                        cur.estimatedCostUSD += mStat.estimatedCostUSD
                        models7dMap[modelName] = cur
                    }
                    if inMonth {
                        var cur = modelsMonthMap[modelName] ?? ModelTokenStat(model: modelName, totalTokens: 0, estimatedCostUSD: 0)
                        cur.totalTokens += mStat.totalTokens
                        cur.estimatedCostUSD += mStat.estimatedCostUSD
                        modelsMonthMap[modelName] = cur
                    }
                }
            }
        }

        let orderedDays = targetKeys.map { mergedByDay[$0] ?? DailyTokenStat.empty(dayKey: $0) }
        let sortedModels7d = models7dMap.values.sorted { $0.estimatedCostUSD > $1.estimatedCostUSD }
        let sortedModelsMonth = modelsMonthMap.values.sorted { $0.estimatedCostUSD > $1.estimatedCostUSD }
        return TokenUsageSummary(days: orderedDays, models7d: sortedModels7d, modelsMonth: sortedModelsMonth, updatedAt: now)
    }

    private static func parseSessionFileIncremental(
        atPath path: String,
        inode: UInt64,
        existing: CachedFileRecord?
    ) -> CachedFileRecord {
        var currentModel = existing?.lastModel ?? "default"
        var prevTotal = existing?.prevTotal
        var buckets = existing?.daily ?? [:]
        var modelsByDay = existing?.modelsByDay ?? [:]
        var safeOffset = existing?.offset ?? 0

        guard let fp = fopen(path, "r") else {
            return existing ?? CachedFileRecord(inode: inode, offset: 0, lastModel: currentModel, prevTotal: prevTotal, daily: buckets, modelsByDay: modelsByDay)
        }
        defer { fclose(fp) }

        let ioBufSize = 256 * 1024
        let ioBuf = UnsafeMutablePointer<CChar>.allocate(capacity: ioBufSize)
        defer { ioBuf.deallocate() }
        setvbuf(fp, ioBuf, _IOFBF, ioBufSize)

        if safeOffset > 0 {
            if fseeko(fp, off_t(safeOffset), SEEK_SET) != 0 {
                fseeko(fp, 0, SEEK_SET)
                safeOffset = 0
                currentModel = "default"
                prevTotal = nil
                buckets = [:]
                modelsByDay = [:]
            }
        }

        var linePtr: UnsafeMutablePointer<CChar>? = nil
        var lineCap: Int = 0
        defer { if let p = linePtr { free(p) } }

        let tokenNeedle: [CChar] = Array("\"token_count\"".utf8CString)
        let tokenNeedleLen = tokenNeedle.count - 1
        let contextNeedle: [CChar] = Array("\"turn_context\"".utf8CString)
        let contextNeedleLen = contextNeedle.count - 1

        while true {
            let len = getline(&linePtr, &lineCap, fp)
            if len <= 0 { break }
            guard let ptr = linePtr else { break }

            if ptr[len - 1] != 10 { break }
            safeOffset += Int64(len)

            let headLen = min(len, 256)
            let hasToken = memmem(ptr, headLen, tokenNeedle, tokenNeedleLen) != nil
            let hasContext = !hasToken && (memmem(ptr, headLen, contextNeedle, contextNeedleLen) != nil)
            if !hasToken && !hasContext { continue }

            let data = Data(bytesNoCopy: ptr, count: len, deallocator: .none)
            guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let type = obj["type"] as? String else { continue }

            if type == "turn_context" {
                if let payload = obj["payload"] as? [String: Any],
                   let model = payload["model"] as? String,
                   !model.isEmpty {
                    currentModel = model
                }
                continue
            }

            guard type == "event_msg",
                  let payload = obj["payload"] as? [String: Any],
                  (payload["type"] as? String) == "token_count",
                  let info = payload["info"] as? [String: Any],
                  let totalUsage = info["total_token_usage"] as? [String: Any] else { continue }

            let curTuple = TokenTuple(
                input: int64Value(totalUsage["input_tokens"]),
                cached: int64Value(totalUsage["cached_input_tokens"]),
                output: int64Value(totalUsage["output_tokens"]),
                total: int64Value(totalUsage["total_tokens"])
            )

            if let prev = prevTotal, prev == curTuple {
                continue
            }

            let dInput: Int64
            let dCached: Int64
            let dOutput: Int64
            let dTotal: Int64
            if let prev = prevTotal {
                dInput = max(0, curTuple.input - prev.input)
                dCached = max(0, curTuple.cached - prev.cached)
                dOutput = max(0, curTuple.output - prev.output)
                dTotal = max(0, curTuple.total - prev.total)
            } else {
                dInput = max(0, curTuple.input)
                dCached = max(0, curTuple.cached)
                dOutput = max(0, curTuple.output)
                dTotal = max(0, curTuple.total)
            }
            prevTotal = curTuple

            let effectiveTotal = max(dTotal, dInput + dOutput)
            guard effectiveTotal > 0 else { continue }

            guard let tsDate = TiboService.parseDate(obj["timestamp"]) else { continue }
            let day = dayKey(for: tsDate)

            let pricing = ModelPricing.forModel(currentModel)
            let cost = pricing.costUSD(input: dInput, cachedInput: dCached, output: dOutput, totalFallback: effectiveTotal)

            var bucket = buckets[day] ?? DailyTokenStat.empty(dayKey: day)
            bucket.inputTokens += dInput
            bucket.cachedInputTokens += dCached
            bucket.outputTokens += dOutput
            bucket.totalTokens += effectiveTotal
            bucket.estimatedCostUSD += cost
            buckets[day] = bucket

            var dayModels = modelsByDay[day] ?? [:]
            var mBucket = dayModels[currentModel] ?? ModelTokenStat(model: currentModel, totalTokens: 0, estimatedCostUSD: 0)
            mBucket.totalTokens += effectiveTotal
            mBucket.estimatedCostUSD += cost
            dayModels[currentModel] = mBucket
            modelsByDay[day] = dayModels
        }

        return CachedFileRecord(
            inode: inode,
            offset: safeOffset,
            lastModel: currentModel,
            prevTotal: prevTotal,
            daily: buckets,
            modelsByDay: modelsByDay
        )
    }

    private static func int64Value(_ raw: Any?) -> Int64 {
        if let n = raw as? NSNumber { return n.int64Value }
        if let s = raw as? String, let v = Int64(s) { return v }
        return 0
    }

    private static func loadCache(from url: URL) -> CacheStore {
        guard let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode(CacheStore.self, from: data),
              decoded.schemaVersion == 3 else {
            return CacheStore()
        }
        return decoded
    }

    private static func saveCache(_ store: CacheStore, to url: URL) {
        let fm = FileManager.default
        let dir = url.deletingLastPathComponent()
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true,
                                attributes: [.posixPermissions: 0o700])
        guard let data = try? JSONEncoder().encode(store) else { return }
        try? data.write(to: url, options: .atomic)
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}
