import Foundation
import Darwin

/// 单个时间点的剩余额度采样记录（0–100）。
struct QuotaSamplePoint: Codable, Equatable, Identifiable {
    let timestamp: TimeInterval
    /// 5 小时窗口剩余百分比（若该套餐无独立 5h 窗口则为 nil）
    let fiveHourRemaining: Int?
    /// 周额度窗口剩余百分比
    let weeklyRemaining: Int?
    /// 关联的账号标识（来自 App 定时采样时写入；来自本地会话日志时可能为 nil）
    let accountKey: String?

    var id: TimeInterval { timestamp }
}

/// 渲染给趋势图的规整曲线点（已按时间分桶降采样、抗并行会话抖动）。
struct QuotaChartPoint: Equatable, Identifiable {
    let timestamp: TimeInterval
    let remaining: Int
    let isResetPeak: Bool
    let isLowest: Bool

    var id: String { "\(Int(timestamp))|\(remaining)|\(isResetPeak)" }
}

/// 识别出的额度瞬间回满（重置）事件。
struct QuotaResetJump: Equatable, Identifiable {
    let timestamp: TimeInterval
    let fromRemaining: Int
    let toRemaining: Int

    var id: TimeInterval { timestamp }
}

enum QuotaWindowMetric: String, CaseIterable {
    case fiveHour = "5h"
    case weekly = "周"
}

enum QuotaTrendRange: String, CaseIterable {
    case hours24 = "24H"
    case days7 = "7天"

    var duration: TimeInterval {
        switch self {
        case .hours24: return 24 * 3600
        case .days7: return 7 * 86400
        }
    }

    var bucketSeconds: TimeInterval {
        switch self {
        case .hours24: return 10 * 60      // 10 分钟一桶，共 144 桶，细致还原通宵跌落与瞬间重置
        case .days7: return 90 * 60        // 1.5 小时一桶，共 112 桶，清晰展现整周周期波动
        }
    }
}

/// 单一时间范围与指标下的完整趋势图数据快照。
struct QuotaTrendSeries: Equatable {
    let range: QuotaTrendRange
    let metric: QuotaWindowMetric
    let startAt: TimeInterval
    let endAt: TimeInterval
    let points: [QuotaChartPoint]
    let resets: [QuotaResetJump]
    let minPoint: QuotaChartPoint?
    let latestPoint: QuotaChartPoint?

    var isEmpty: Bool { points.isEmpty }

    /// 判断从上一数据点到当前数据点是否应绘制“先水平保持、再垂直拉满/落差”的直角阶跃：
    /// 1. 任何向上跃升（重置回满或切到高额度账号）：额度不会缓慢斜坡上升，必须水平保持后垂直拉满；
    /// 2. 长时间静默后突然大幅跌落（如切换回低额度账号）：同样水平保持再垂直落差，避免画出虚假斜坡。
    func shouldStepBefore(from prev: QuotaChartPoint, to next: QuotaChartPoint) -> Bool {
        if next.isResetPeak || next.remaining > prev.remaining {
            return true
        }
        let gap = next.timestamp - prev.timestamp
        if gap >= range.bucketSeconds * 2.5 && prev.remaining - next.remaining >= 35 {
            return true
        }
        return false
    }

    /// 鼠标游标按视觉曲线拾取最近真实数据点（在直角阶跃前的水平段内优先停留在左侧真实状态，靠近竖线时吸附到峰值）。
    func nearestPoint(for targetTs: TimeInterval, snapTolerance: TimeInterval) -> QuotaChartPoint? {
        guard !points.isEmpty else { return nil }
        if let nextIdx = points.firstIndex(where: { $0.timestamp >= targetTs }), nextIdx > 0 {
            let prev = points[nextIdx - 1]
            let next = points[nextIdx]
            if shouldStepBefore(from: prev, to: next) {
                return (next.timestamp - targetTs) <= snapTolerance ? next : prev
            }
        }
        return points.min(by: { abs($0.timestamp - targetTs) < abs($1.timestamp - targetTs) })
    }
}

/// 高性能额度历史持久化与趋势曲线服务：
/// 1. 持久化保存 App 定时采集的额度点（`quota-history.json`，保留 14 天，权限 `0600`）；
/// 2. 增量扫描 `~/.codex/sessions` 中的 `rate_limits`（行首快速过滤 + `fseeko` 字节偏移缓存，18GB 目录热刷新 ~15ms），
///    让用户首次打开即可立即回看昨晚及过去 7 天的真实电量/额度变化曲线；
/// 3. 内置抗并行会话抖动合并与重置跃升点自动识别。
final class QuotaHistoryService {
    private struct PersistedHistory: Codable {
        var schemaVersion: Int = 1
        var samples: [QuotaSamplePoint] = []
    }

    private struct SessionRateCacheRecord: Codable {
        let inode: UInt64
        let offset: Int64
        /// 压缩后的稀疏采样点（变化时或每 >=5 分钟保留一个点，控制缓存极小）
        let samples: [QuotaSamplePoint]
    }

    private struct SessionRateCacheStore: Codable {
        var schemaVersion: Int = 1
        var files: [String: SessionRateCacheRecord] = [:]
    }

    private static let storeLock = NSLock()
    private static let retentionSeconds: TimeInterval = 14 * 86400

    static var historyFileURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/LumoCodexDeck/quota-history.json")
    }

    static var sessionCacheURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/LumoCodexDeck/quota-session-cache.json")
    }

    /// 记录一次 App 主动/定时刷新得到的当前活跃账号额度快照。
    static func recordAppSnapshot(
        accounts: [AccountInfo],
        now: Date = Date(),
        historyURL: URL? = nil
    ) {
        guard let active = accounts.first(where: { $0.active }),
              active.fiveHourRemaining != nil || active.weeklyRemaining != nil else { return }
        let ts = now.timeIntervalSince1970
        let sample = QuotaSamplePoint(
            timestamp: ts,
            fiveHourRemaining: active.fiveHourRemaining,
            weeklyRemaining: active.weeklyRemaining,
            accountKey: active.uniqueID
        )
        let targetURL = historyURL ?? historyFileURL

        storeLock.lock()
        defer { storeLock.unlock() }
        var persisted = loadPersisted(from: targetURL)
        let cutoff = ts - retentionSeconds
        persisted.samples.removeAll { $0.timestamp < cutoff }

        // 若与最后一点同账号、值完全一致且间隔 < 4 分钟，跳过冗余写入；若发生数值变化则立刻记录
        if let last = persisted.samples.last,
           last.accountKey == sample.accountKey,
           last.fiveHourRemaining == sample.fiveHourRemaining,
           last.weeklyRemaining == sample.weeklyRemaining,
           abs(sample.timestamp - last.timestamp) < 240 {
            return
        }
        persisted.samples.append(sample)
        if persisted.samples.count > 6000 {
            persisted.samples = Array(persisted.samples.suffix(6000))
        }
        saveJSON(persisted, to: targetURL)
    }

    /// 融合「App 持久化采样」与「本地 `~/.codex/sessions` 历史 `rate_limits`」，返回全部按时间排序的原始点（近 7 天）。
    static func loadMergedSamples(
        now: Date = Date(),
        historyURL: URL? = nil,
        sessionRoots: [URL]? = nil,
        sessionCacheURL: URL? = nil
    ) -> [QuotaSamplePoint] {
        let nowTs = now.timeIntervalSince1970
        let cutoffTs = nowTs - 7.5 * 86400

        storeLock.lock()
        let appSamples = loadPersisted(from: historyURL ?? self.historyFileURL)
            .samples
            .filter { $0.timestamp >= cutoffTs && $0.timestamp <= nowTs + 60 }
        storeLock.unlock()

        let sessionSamples = loadSessionRateLimits(
            cutoffDate: Date(timeIntervalSince1970: cutoffTs),
            roots: sessionRoots ?? TokenStatsService.defaultSessionRoots,
            cacheURL: sessionCacheURL ?? self.sessionCacheURL
        ).filter { $0.timestamp >= cutoffTs && $0.timestamp <= nowTs + 60 }

        var all = appSamples + sessionSamples
        all.sort { $0.timestamp < $1.timestamp }
        return all
    }

    /// 将原始采样点构建为干净的趋势曲线（抗并行抖动、保留最低点与重置跃升点）。
    static func buildSeries(
        from samples: [QuotaSamplePoint],
        range: QuotaTrendRange,
        metric: QuotaWindowMetric,
        now: Date = Date()
    ) -> QuotaTrendSeries {
        let endAt = now.timeIntervalSince1970
        let startAt = endAt - range.duration

        // 1. 提取该时间段内对应指标的有效点
        let raw: [(ts: TimeInterval, rem: Int)] = samples.compactMap { s in
            guard s.timestamp >= startAt && s.timestamp <= endAt + 60 else { return nil }
            let val: Int? = (metric == .fiveHour) ? s.fiveHourRemaining : s.weeklyRemaining
            guard let v = val else { return nil }
            return (min(s.timestamp, endAt), max(0, min(100, v)))
        }.sorted { $0.ts < $1.ts }

        guard !raw.isEmpty else {
            return QuotaTrendSeries(
                range: range,
                metric: metric,
                startAt: startAt,
                endAt: endAt,
                points: [],
                resets: [],
                minPoint: nil,
                latestPoint: nil
            )
        }

        // 2. 按时间桶归并，避免并发会话导致同一时刻在 27% 和 100% 间来回画锯齿
        let bucketWidth = range.bucketSeconds
        var grouped: [Int: [(ts: TimeInterval, rem: Int)]] = [:]
        for item in raw {
            let idx = Int(floor((item.ts - startAt) / bucketWidth))
            grouped[idx, default: []].append(item)
        }

        let sortedIndices = grouped.keys.sorted()
        var cleanPoints: [(ts: TimeInterval, rem: Int, isResetPeak: Bool)] = []
        var resets: [QuotaResetJump] = []
        var lastResetTs: TimeInterval = -.infinity

        // 记录当前处于“重置刚发生后的稳定期”（解决并发旧会话滞后 10 分钟仍汇报旧低值的锯齿问题）
        var recentResetFloor: Int? = nil

        for idx in sortedIndices {
            guard let items = grouped[idx], !items.isEmpty else { continue }
            let vals = items.map(\.rem)
            guard let minVal = vals.min(), let maxVal = vals.max() else { continue }
            let firstItem = items.first!
            let lastItem = items.last!

            // 若刚经历过重置（30 分钟内），忽略并发旧会话残留的滞后低值，只保留新峰值段数据
            if let floorVal = recentResetFloor,
               lastItem.ts - lastResetTs < 35 * 60,
               maxVal >= floorVal - 12,
               minVal < floorVal - 25 {
                let freshVals = items.filter { $0.rem >= floorVal - 15 }
                if let pick = freshVals.last {
                    cleanPoints.append((pick.ts, pick.rem, false))
                    continue
                }
            } else if lastItem.ts - lastResetTs >= 35 * 60 {
                recentResetFloor = nil
            }

            // 桶内出现大幅正向跃升（例如 06:24 是 27%，06:32 突然变成 100%）
            let minPos = items.firstIndex(where: { $0.rem == minVal }) ?? 0
            let maxPos = items.lastIndex(where: { $0.rem == maxVal }) ?? (items.count - 1)
            if maxVal - minVal >= 20 && maxPos > minPos {
                // 先保留低谷，再定位最后一个低值之后首次稳定达到峰值的精准重置时间（避免 7 天大桶漂移到后续满额时间）
                let lowItem = items[minPos]
                let lastLowPos = items.lastIndex(where: { $0.rem <= minVal + 2 && $0.rem < maxVal - 15 }) ?? minPos
                let stableHighPos = items[lastLowPos...].firstIndex(where: { $0.rem == maxVal }) ?? maxPos
                let highItem = items[stableHighPos]
                let prevVal = cleanPoints.last?.rem ?? lowItem.rem
                if cleanPoints.last?.rem != lowItem.rem {
                    cleanPoints.append((lowItem.ts, lowItem.rem, false))
                }
                let isNewReset = (highItem.ts - lastResetTs) > 45 * 60
                cleanPoints.append((highItem.ts, highItem.rem, isNewReset))
                if isNewReset {
                    resets.append(QuotaResetJump(timestamp: highItem.ts, fromRemaining: min(prevVal, lowItem.rem), toRemaining: highItem.rem))
                    lastResetTs = highItem.ts
                    recentResetFloor = highItem.rem
                }
                continue
            }

            // 跨桶检测重置跃升（上一桶 27%，这一桶直接到了 100%）
            if let prev = cleanPoints.last, maxVal - prev.rem >= 20 {
                let highItem = items.first(where: { $0.rem == maxVal }) ?? firstItem
                let isNewReset = (highItem.ts - lastResetTs) > 45 * 60
                if isNewReset {
                    resets.append(QuotaResetJump(timestamp: highItem.ts, fromRemaining: prev.rem, toRemaining: highItem.rem))
                    lastResetTs = highItem.ts
                    recentResetFloor = highItem.rem
                }
                cleanPoints.append((highItem.ts, highItem.rem, isNewReset))
                continue
            }

            // 常规消耗桶：如果下降明显取本桶最新（最低）值，准确体现最低消耗
            let chosen = items.last(where: { $0.rem == minVal }) ?? lastItem
            cleanPoints.append((chosen.ts, chosen.rem, false))
        }

        // 3. 标记全局最低点（取最早触达最低值的点，便于复盘通宵几点触底）
        let globalMinVal = cleanPoints.map(\.rem).min()
        var markedLowest = false
        let chartPoints: [QuotaChartPoint] = cleanPoints.map { p in
            let isLow: Bool
            if !markedLowest, let gMin = globalMinVal, p.rem == gMin {
                markedLowest = true
                isLow = true
            } else {
                isLow = false
            }
            return QuotaChartPoint(timestamp: p.ts, remaining: p.rem, isResetPeak: p.isResetPeak, isLowest: isLow)
        }

        let minPoint = chartPoints.first(where: \.isLowest)
        let latestPoint = chartPoints.last
        return QuotaTrendSeries(
            range: range,
            metric: metric,
            startAt: startAt,
            endAt: endAt,
            points: chartPoints,
            resets: resets,
            minPoint: minPoint,
            latestPoint: latestPoint
        )
    }

    /// 检查给定采样集中是否包含 5h 或周额度数据，帮助 UI 自动选择默认指标。
    static func availableMetrics(in samples: [QuotaSamplePoint], range: QuotaTrendRange, now: Date = Date()) -> [QuotaWindowMetric] {
        let startAt = now.timeIntervalSince1970 - range.duration
        var has5h = false
        var hasWeek = false
        for s in samples where s.timestamp >= startAt {
            if s.fiveHourRemaining != nil { has5h = true }
            if s.weeklyRemaining != nil { hasWeek = true }
            if has5h && hasWeek { break }
        }
        var list: [QuotaWindowMetric] = []
        if has5h { list.append(.fiveHour) }
        if hasWeek { list.append(.weekly) }
        return list
    }

    // MARK: - Fast incremental session rate_limits scanner

    private struct ScanWorkItem {
        let path: String
        let inode: UInt64
        let existing: SessionRateCacheRecord?
    }

    private static func loadSessionRateLimits(
        cutoffDate: Date,
        roots: [URL],
        cacheURL: URL
    ) -> [QuotaSamplePoint] {
        storeLock.lock()
        var store = loadSessionCache(from: cacheURL)
        storeLock.unlock()

        let fm = FileManager.default
        let resourceKeys: Set<URLResourceKey> = [.isRegularFileKey, .contentModificationDateKey]
        var activePaths = Set<String>()
        var pending: [ScanWorkItem] = []

        for root in roots where fm.fileExists(atPath: root.path) {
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
                let size = Int64(st.st_size)
                activePaths.insert(path)

                if let cached = store.files[path], cached.inode == inode, cached.offset == size {
                    continue
                }
                let reusable = (store.files[path]?.inode == inode
                                && (store.files[path]?.offset ?? 0) > 0
                                && (store.files[path]?.offset ?? 0) < size)
                    ? store.files[path] : nil
                pending.append(ScanWorkItem(path: path, inode: inode, existing: reusable))
            }
        }

        var cacheDirty = false
        if !pending.isEmpty {
            cacheDirty = true
            let lock = NSLock()
            var updated: [String: SessionRateCacheRecord] = [:]
            if pending.count == 1 {
                let item = pending[0]
                updated[item.path] = parseSessionRatesIncremental(atPath: item.path, inode: item.inode, existing: item.existing)
            } else {
                let queue = DispatchQueue(label: "com.lumofyi.codexdeck.quota-scan", attributes: .concurrent)
                let group = DispatchGroup()
                let sem = DispatchSemaphore(value: min(4, pending.count))
                for item in pending {
                    sem.wait()
                    group.enter()
                    queue.async {
                        let rec = parseSessionRatesIncremental(atPath: item.path, inode: item.inode, existing: item.existing)
                        lock.lock()
                        updated[item.path] = rec
                        lock.unlock()
                        sem.signal()
                        group.leave()
                    }
                }
                group.wait()
            }
            for (path, rec) in updated {
                store.files[path] = rec
            }
        }

        let stale = store.files.keys.filter { !activePaths.contains($0) }
        if !stale.isEmpty {
            for k in stale { store.files.removeValue(forKey: k) }
            cacheDirty = true
        }

        if cacheDirty {
            storeLock.lock()
            saveJSON(store, to: cacheURL)
            storeLock.unlock()
        }

        var out: [QuotaSamplePoint] = []
        for path in activePaths {
            if let rec = store.files[path] {
                out.append(contentsOf: rec.samples)
            }
        }
        return out
    }

    private static func parseSessionRatesIncremental(
        atPath path: String,
        inode: UInt64,
        existing: SessionRateCacheRecord?
    ) -> SessionRateCacheRecord {
        var samples = existing?.samples ?? []
        var safeOffset = existing?.offset ?? 0

        guard let fp = fopen(path, "r") else {
            return existing ?? SessionRateCacheRecord(inode: inode, offset: 0, samples: [])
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
                samples = []
            }
        }

        var linePtr: UnsafeMutablePointer<CChar>? = nil
        var lineCap: Int = 0
        defer { if let p = linePtr { free(p) } }

        let tokenNeedle: [CChar] = Array("\"token_count\"".utf8CString)
        let tokenNeedleLen = tokenNeedle.count - 1
        let rateNeedle: [CChar] = Array("\"rate_limits\"".utf8CString)
        let rateNeedleLen = rateNeedle.count - 1
        let nullNeedle1: [CChar] = Array("\"rate_limits\":null".utf8CString)
        let nullNeedle1Len = nullNeedle1.count - 1
        let nullNeedle2: [CChar] = Array("\"rate_limits\": null".utf8CString)
        let nullNeedle2Len = nullNeedle2.count - 1

        while true {
            let len = getline(&linePtr, &lineCap, fp)
            if len <= 0 { break }
            guard let ptr = linePtr else { break }
            if ptr[len - 1] != 10 { break }
            safeOffset += Int64(len)

            // 行首 256 字节必含 "token_count"（单行长度 < 8KB），直接跳过巨型行
            if len > 16_384 { continue }
            let headLen = min(len, 256)
            guard memmem(ptr, headLen, tokenNeedle, tokenNeedleLen) != nil else { continue }
            guard memmem(ptr, len, rateNeedle, rateNeedleLen) != nil else { continue }
            if memmem(ptr, len, nullNeedle1, nullNeedle1Len) != nil
                || memmem(ptr, len, nullNeedle2, nullNeedle2Len) != nil {
                continue
            }

            let data = Data(bytesNoCopy: ptr, count: len, deallocator: .none)
            guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let payload = obj["payload"] as? [String: Any],
                  let rl = payload["rate_limits"] as? [String: Any],
                  let tsDate = TiboService.parseDate(obj["timestamp"]) else { continue }

            var fiveH: Int? = nil
            var weekly: Int? = nil
            for key in ["primary", "secondary"] {
                guard let win = rl[key] as? [String: Any],
                      let used = (win["used_percent"] as? NSNumber)?.doubleValue else { continue }
                let rem = max(0, min(100, Int((100.0 - used).rounded())))
                let mins = (win["window_minutes"] as? NSNumber)?.intValue ?? (key == "secondary" ? 10080 : 300)
                if mins >= 1440 {
                    weekly = rem
                } else {
                    fiveH = rem
                }
            }
            guard fiveH != nil || weekly != nil else { continue }

            let ts = tsDate.timeIntervalSince1970
            // 稀疏化存储：仅当百分比变化或距上一点 >= 5 分钟才追加，极大压缩缓存体积
            if let last = samples.last,
               last.fiveHourRemaining == fiveH,
               last.weeklyRemaining == weekly,
               abs(ts - last.timestamp) < 300 {
                continue
            }
            samples.append(QuotaSamplePoint(timestamp: ts, fiveHourRemaining: fiveH, weeklyRemaining: weekly, accountKey: nil))
        }

        return SessionRateCacheRecord(inode: inode, offset: safeOffset, samples: samples)
    }

    // MARK: - Persistence helpers

    private static func loadPersisted(from url: URL) -> PersistedHistory {
        guard let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode(PersistedHistory.self, from: data),
              decoded.schemaVersion == 1 else {
            return PersistedHistory()
        }
        return decoded
    }

    private static func loadSessionCache(from url: URL) -> SessionRateCacheStore {
        guard let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode(SessionRateCacheStore.self, from: data),
              decoded.schemaVersion == 1 else {
            return SessionRateCacheStore()
        }
        return decoded
    }

    private static func saveJSON<T: Encodable>(_ value: T, to url: URL) {
        let fm = FileManager.default
        let dir = url.deletingLastPathComponent()
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true,
                                attributes: [.posixPermissions: 0o700])
        guard let data = try? JSONEncoder().encode(value) else { return }
        try? data.write(to: url, options: .atomic)
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}
