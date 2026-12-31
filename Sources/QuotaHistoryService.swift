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
    /// 采样当下官方返回的 5 小时窗口预计重置时间（Unix 秒），用于电脑休眠跨过重置时还原精准时刻
    let fiveHourResetsAt: TimeInterval?
    /// 采样当下官方返回的周额度预计重置时间（Unix 秒），用于电脑休眠跨过重置时还原精准时刻
    let weeklyResetsAt: TimeInterval?

    init(
        timestamp: TimeInterval,
        fiveHourRemaining: Int?,
        weeklyRemaining: Int?,
        accountKey: String?,
        fiveHourResetsAt: TimeInterval? = nil,
        weeklyResetsAt: TimeInterval? = nil
    ) {
        self.timestamp = timestamp
        self.fiveHourRemaining = fiveHourRemaining
        self.weeklyRemaining = weeklyRemaining
        self.accountKey = accountKey
        self.fiveHourResetsAt = fiveHourResetsAt
        self.weeklyResetsAt = weeklyResetsAt
    }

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

/// 重置时刻的来源标注。
enum QuotaResetSource: String, Equatable {
    case observed        // 电脑开机实时观测
    case scheduledWindow // 按休眠前官方 resets_at 周期时间校准
    case tiboGlobal      // 按 Tibo 官方全员重置时间校准
}

/// 识别出的额度瞬间回满（重置）事件。
struct QuotaResetJump: Equatable, Identifiable {
    let timestamp: TimeInterval
    let fromRemaining: Int
    let toRemaining: Int
    let source: QuotaResetSource
    /// 若经过休眠校准，保留电脑唤醒后首次观测到的本地时间（便于 tooltip 展示）
    let observedAt: TimeInterval?

    init(
        timestamp: TimeInterval,
        fromRemaining: Int,
        toRemaining: Int,
        source: QuotaResetSource = .observed,
        observedAt: TimeInterval? = nil
    ) {
        self.timestamp = timestamp
        self.fromRemaining = fromRemaining
        self.toRemaining = toRemaining
        self.source = source
        self.observedAt = observedAt
    }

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
        /// 会话文件 `session_meta` 解析出的归属账号标识（`creator_user_id::creator_account_id`）
        let accountKey: String?
        /// 压缩后的稀疏采样点（变化时或每 >=5 分钟保留一个点，控制缓存极小）
        let samples: [QuotaSamplePoint]
    }

    private struct SessionRateCacheStore: Codable {
        var schemaVersion: Int = 3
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

    /// 记录一次 App 主动/定时刷新得到的全部健康账号额度快照（按账号各自独立归档，绝不混线）。
    static func recordAppSnapshot(
        accounts: [AccountInfo],
        now: Date = Date(),
        historyURL: URL? = nil
    ) {
        let eligible = accounts.filter { !$0.needsRelogin && ($0.fiveHourRemaining != nil || $0.weeklyRemaining != nil) }
        guard !eligible.isEmpty else { return }
        let ts = now.timeIntervalSince1970
        let targetURL = historyURL ?? historyFileURL

        storeLock.lock()
        defer { storeLock.unlock() }
        var persisted = loadPersisted(from: targetURL)
        let cutoff = ts - retentionSeconds
        persisted.samples.removeAll { $0.timestamp < cutoff }

        var changed = false
        for acc in eligible {
            let sample = QuotaSamplePoint(
                timestamp: ts,
                fiveHourRemaining: acc.fiveHourRemaining,
                weeklyRemaining: acc.weeklyRemaining,
                accountKey: acc.uniqueID,
                fiveHourResetsAt: acc.fiveHourResetsAt,
                weeklyResetsAt: acc.weeklyResetsAt
            )
            // 按各自账号独立去重：同账号值完全一致且间隔 < 4 分钟跳过；数值变化或首次补齐 resetsAt 立刻记录
            if let last = persisted.samples.last(where: { $0.accountKey == sample.accountKey }),
               last.fiveHourRemaining == sample.fiveHourRemaining,
               last.weeklyRemaining == sample.weeklyRemaining,
               (last.fiveHourResetsAt != nil || sample.fiveHourResetsAt == nil),
               (last.weeklyResetsAt != nil || sample.weeklyResetsAt == nil),
               abs(sample.timestamp - last.timestamp) < 240 {
                continue
            }
            persisted.samples.append(sample)
            changed = true
        }

        guard changed else { return }
        if persisted.samples.count > 25_000 {
            persisted.samples = Array(persisted.samples.suffix(25_000))
        }
        saveJSON(persisted, to: targetURL)
    }

    /// 融合「App 持久化采样」与「本地 `~/.codex/sessions` 历史 `rate_limits`」，返回全部按时间排序的原始点（近 7 天）。
    /// 当提供 `accounts` 时，自动按 `resets_at` 与窗口结构指纹纠正“在旧账号创建的老线程中切号续写”导致的跨号采样污染。
    static func loadMergedSamples(
        now: Date = Date(),
        historyURL: URL? = nil,
        sessionRoots: [URL]? = nil,
        sessionCacheURL: URL? = nil,
        accounts: [AccountInfo] = []
    ) -> [QuotaSamplePoint] {
        let nowTs = now.timeIntervalSince1970
        let cutoffTs = nowTs - 7.5 * 86400

        storeLock.lock()
        let appSamples = loadPersisted(from: historyURL ?? self.historyFileURL)
            .samples
            .filter { $0.timestamp >= cutoffTs && $0.timestamp <= nowTs + 60 }
        storeLock.unlock()

        let rawSessionSamples = loadSessionRateLimits(
            cutoffDate: Date(timeIntervalSince1970: cutoffTs),
            roots: sessionRoots ?? TokenStatsService.defaultSessionRoots,
            cacheURL: sessionCacheURL ?? self.sessionCacheURL
        ).filter { $0.timestamp >= cutoffTs && $0.timestamp <= nowTs + 60 }

        let sessionSamples: [QuotaSamplePoint] = accounts.isEmpty ? rawSessionSamples : rawSessionSamples.map { s in
            let resolvedKey = resolveSampleAccountKey(
                originalAccountKey: s.accountKey,
                hasFiveHourWindow: s.fiveHourRemaining != nil,
                fiveHourResetsAt: s.fiveHourResetsAt,
                weeklyResetsAt: s.weeklyResetsAt,
                accounts: accounts
            )
            if resolvedKey == s.accountKey { return s }
            return QuotaSamplePoint(
                timestamp: s.timestamp,
                fiveHourRemaining: s.fiveHourRemaining,
                weeklyRemaining: s.weeklyRemaining,
                accountKey: resolvedKey,
                fiveHourResetsAt: s.fiveHourResetsAt,
                weeklyResetsAt: s.weeklyResetsAt
            )
        }

        var all = appSamples + sessionSamples
        all.sort { $0.timestamp < $1.timestamp }
        return all
    }

    /// 通过 `weeklyResetsAt` / `fiveHourResetsAt` 周期指纹与窗口结构（是否含 5h 窗口），
    /// 精准纠正「在旧账号创建的对话线程中切到新账号续写」引起的跨号归属错误。
    static func resolveSampleAccountKey(
        originalAccountKey: String?,
        hasFiveHourWindow: Bool,
        fiveHourResetsAt: TimeInterval?,
        weeklyResetsAt: TimeInterval?,
        accounts: [AccountInfo]
    ) -> String? {
        guard !accounts.isEmpty else { return originalAccountKey }
        let matched = matchAccountKeyByRateLimitFingerprint(
            hasFiveHourWindow: hasFiveHourWindow,
            fiveHourResetsAt: fiveHourResetsAt,
            weeklyResetsAt: weeklyResetsAt,
            accounts: accounts
        )
        if let matched { return matched }

        // 若未唯一命中 resets_at，但原归属账号明确不含 5h 窗口（如 Pro Lite）而该采样点带 5h 窗口，绝不能污染原账号
        if hasFiveHourWindow,
           let origKey = originalAccountKey,
           let origAcc = accounts.first(where: { $0.uniqueID == origKey || $0.accountKey == origKey }),
           origAcc.fiveHourRemaining == nil && origAcc.weeklyRemaining != nil {
            let plusLike = accounts.filter { $0.fiveHourRemaining != nil }
            if plusLike.count == 1 { return plusLike[0].uniqueID }
            return nil
        }
        return originalAccountKey
    }

    /// 根据 `rate_limits` 中的 `weeklyResetsAt` / `fiveHourResetsAt` 精确匹配所属账号（容差 ±3 分钟，兼容 7 天周期同余）。
    static func matchAccountKeyByRateLimitFingerprint(
        hasFiveHourWindow: Bool,
        fiveHourResetsAt: TimeInterval?,
        weeklyResetsAt: TimeInterval?,
        accounts: [AccountInfo]
    ) -> String? {
        guard !accounts.isEmpty else { return nil }
        let tolerance: TimeInterval = 180
        let weekPeriod: TimeInterval = 7 * 86400

        if let sWk = weeklyResetsAt, sWk > 0 {
            let exactMatches = accounts.filter { acc in
                guard let aWk = acc.weeklyResetsAt, aWk > 0 else { return false }
                let diff = abs(sWk - aWk)
                if diff <= tolerance { return true }
                // 兼容前一周/后一周整 7 天同余相位（如 7 天窗口自然跨周）
                let mod = diff.truncatingRemainder(dividingBy: weekPeriod)
                return min(mod, weekPeriod - mod) <= tolerance
            }
            if exactMatches.count == 1 { return exactMatches[0].uniqueID }
            if exactMatches.count > 1 {
                let winFiltered = exactMatches.filter { ($0.fiveHourRemaining != nil) == hasFiveHourWindow }
                if winFiltered.count == 1 { return winFiltered[0].uniqueID }
            }
        }

        if let s5h = fiveHourResetsAt, s5h > 0 {
            let exact5h = accounts.filter { acc in
                guard let a5h = acc.fiveHourResetsAt, a5h > 0 else { return false }
                return abs(s5h - a5h) <= tolerance
            }
            if exact5h.count == 1 { return exact5h[0].uniqueID }
        }

        // 若采样带 5h 窗口且号池中只有 1 个账号含 5h 窗口，或采样不含 5h 窗口且只有 1 个纯周额度账号
        let windowMatches = accounts.filter { ($0.fiveHourRemaining != nil) == hasFiveHourWindow }
        if windowMatches.count == 1 {
            return windowMatches[0].uniqueID
        }
        return nil
    }

    private struct RawQuotaPoint {
        let ts: TimeInterval
        let rem: Int
        let resetsAt: TimeInterval?
        let accountKey: String?
    }

    private struct CalibratedReset {
        let ts: TimeInterval
        let peakRem: Int
        let source: QuotaResetSource
        let observedAt: TimeInterval?
    }

    /// 当电脑休眠/关机跨过重置（空窗 >= 3 分钟）时，按「休眠前官方 resets_at」与「Tibo 官方全员重置时间」还原真实回满时刻。
    private static func calibrateJump(
        prevPointTs: TimeInterval,
        observedItem: RawQuotaPoint,
        raw: [RawQuotaPoint],
        metric: QuotaWindowMetric,
        sortedKnownResets: [TimeInterval],
        startAt: TimeInterval
    ) -> CalibratedReset {
        let observedTs = observedItem.ts
        let highRem = observedItem.rem
        guard highRem >= 85 else {
            return CalibratedReset(ts: observedTs, peakRem: highRem, source: .observed, observedAt: nil)
        }

        // 找到跳变前最后一次真实低值采样，精确界定休眠/离线空窗 [gapStart, observedTs]
        let preLow = raw.last(where: { $0.ts < observedTs && $0.rem <= highRem - 20 })
        let gapStart = max(prevPointTs, preLow?.ts ?? prevPointTs)
        let gapSeconds = observedTs - gapStart
        guard gapSeconds >= 3 * 60 else {
            return CalibratedReset(ts: observedTs, peakRem: highRem, source: .observed, observedAt: nil)
        }

        let windowLow = gapStart - 120
        let windowHigh = observedTs - 60
        guard windowHigh > windowLow else {
            return CalibratedReset(ts: observedTs, peakRem: highRem, source: .observed, observedAt: nil)
        }

        var candidates: [(ts: TimeInterval, source: QuotaResetSource)] = []

        // 源 1：休眠前官方返回的周期重置时间 resets_at（自然 5h / 周重置，精确到秒）
        let lowerBound = gapStart - 6 * 3600
        for item in raw.reversed() {
            if item.ts >= observedTs { continue }
            if item.ts < lowerBound { break }
            if item.rem <= highRem - 20, let scheduled = item.resetsAt {
                if scheduled > windowLow && scheduled < windowHigh {
                    candidates.append((scheduled, .scheduledWindow))
                }
                break
            }
        }

        // 源 2：Tibo 官方确认的全员重置时间线（全员回满，精确到秒）
        for tiboTs in sortedKnownResets {
            if tiboTs > windowLow && tiboTs < windowHigh {
                candidates.append((tiboTs, .tiboGlobal))
            }
        }

        // 源 3（兜底）：若在另一台设备已率先消耗部分新额度（rem < 100），新周期起点 = newResetsAt - windowDuration
        if candidates.isEmpty, highRem < 100, let nextReset = observedItem.resetsAt {
            let winSec: TimeInterval = (metric == .fiveHour) ? 5 * 3600 : 7 * 86400
            let inferredStart = nextReset - winSec
            if inferredStart > windowLow && inferredStart < windowHigh {
                candidates.append((inferredStart, .scheduledWindow))
            }
        }

        guard let earliest = candidates.min(by: { $0.ts < $1.ts }) else {
            return CalibratedReset(ts: observedTs, peakRem: highRem, source: .observed, observedAt: nil)
        }

        let minAllowed = max(startAt, prevPointTs + 1)
        let clamped = max(minAllowed, min(earliest.ts, observedTs - 1))
        guard clamped < observedTs else {
            return CalibratedReset(ts: observedTs, peakRem: highRem, source: .observed, observedAt: nil)
        }
        return CalibratedReset(ts: clamped, peakRem: max(highRem, 100), source: earliest.source, observedAt: observedTs)
    }

    /// 将原始采样点构建为干净的趋势曲线（按账号严格隔离、抗并行抖动、保留最低点与重置跃升点，
    /// 并在电脑休眠/关机跨过重置时，自动结合官方 `resets_at` 与 Tibo 全员重置时间线还原真实重置时刻）。
    static func buildSeries(
        from samples: [QuotaSamplePoint],
        range: QuotaTrendRange,
        metric: QuotaWindowMetric,
        now: Date = Date(),
        knownResetTimestamps: [TimeInterval] = [],
        accountKey: String? = nil
    ) -> QuotaTrendSeries {
        let endAt = now.timeIntervalSince1970
        let startAt = endAt - range.duration

        // 1. 提取该时间段内对应账号及指标的有效点（携带官方 resets_at 供休眠空窗校准）
        let raw: [RawQuotaPoint] = samples.compactMap { s in
            guard s.timestamp >= startAt && s.timestamp <= endAt + 60 else { return nil }
            if let filterKey = accountKey, !filterKey.isEmpty {
                guard s.accountKey == filterKey else { return nil }
            }
            let val: Int? = (metric == .fiveHour) ? s.fiveHourRemaining : s.weeklyRemaining
            let rAt: TimeInterval? = (metric == .fiveHour) ? s.fiveHourResetsAt : s.weeklyResetsAt
            guard let v = val else { return nil }
            return RawQuotaPoint(ts: min(s.timestamp, endAt), rem: max(0, min(100, v)), resetsAt: rAt, accountKey: s.accountKey)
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

        let sortedKnownResets = knownResetTimestamps.sorted()

        // 2. 按时间桶归并，避免并发会话导致同一时刻在 27% 和 100% 间来回画锯齿
        let bucketWidth = range.bucketSeconds
        var grouped: [Int: [RawQuotaPoint]] = [:]
        for item in raw {
            let idx = Int(floor((item.ts - startAt) / bucketWidth))
            grouped[idx, default: []].append(item)
        }

        let sortedIndices = grouped.keys.sorted()
        var cleanPoints: [(ts: TimeInterval, rem: Int, isResetPeak: Bool, accountKey: String?)] = []
        var resets: [QuotaResetJump] = []
        var lastResetObservedTs: TimeInterval = -.infinity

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
               lastItem.ts - lastResetObservedTs < 35 * 60,
               maxVal >= floorVal - 12,
               minVal < floorVal - 25 {
                let freshVals = items.filter { $0.rem >= floorVal - 15 }
                if let pick = freshVals.last {
                    cleanPoints.append((pick.ts, pick.rem, false, pick.accountKey))
                    continue
                }
            } else if lastItem.ts - lastResetObservedTs >= 35 * 60 {
                recentResetFloor = nil
            }

            // 桶内出现大幅正向跃升（例如 06:24 是 27%，06:32 突然变成 100%；或 7 天桶内跨过休眠重置）
            let minPos = items.firstIndex(where: { $0.rem == minVal }) ?? 0
            let maxPos = items.lastIndex(where: { $0.rem == maxVal }) ?? (items.count - 1)
            if maxVal - minVal >= 20 && maxPos > minPos {
                // 先保留低谷，再定位最后一个低值之后首次稳定达到峰值的精准重置时间
                let lowItem = items[minPos]
                let lastLowPos = items.lastIndex(where: { $0.rem <= minVal + 2 && $0.rem < maxVal - 15 }) ?? minPos
                let stableHighPos = items[lastLowPos...].firstIndex(where: { $0.rem == maxVal }) ?? maxPos
                let highItem = items[stableHighPos]
                let prevVal = cleanPoints.last?.rem ?? lowItem.rem
                if cleanPoints.last?.rem != lowItem.rem {
                    cleanPoints.append((lowItem.ts, lowItem.rem, false, lowItem.accountKey))
                }
                let anchorPrevTs = cleanPoints.last?.ts ?? items[lastLowPos].ts
                let isCrossAccount = (lowItem.accountKey != nil && highItem.accountKey != nil && lowItem.accountKey != highItem.accountKey)
                let isNewReset = !isCrossAccount && (highItem.ts - lastResetObservedTs) > 45 * 60
                if isNewReset {
                    let cal = calibrateJump(
                        prevPointTs: anchorPrevTs,
                        observedItem: highItem,
                        raw: raw,
                        metric: metric,
                        sortedKnownResets: sortedKnownResets,
                        startAt: startAt
                    )
                    cleanPoints.append((cal.ts, cal.peakRem, true, highItem.accountKey))
                    if let obsTs = cal.observedAt, obsTs - cal.ts >= 60 {
                        cleanPoints.append((obsTs, highItem.rem, false, highItem.accountKey))
                    }
                    resets.append(QuotaResetJump(
                        timestamp: cal.ts,
                        fromRemaining: min(prevVal, lowItem.rem),
                        toRemaining: cal.peakRem,
                        source: cal.source,
                        observedAt: cal.observedAt
                    ))
                    lastResetObservedTs = highItem.ts
                    recentResetFloor = cal.peakRem
                } else {
                    cleanPoints.append((highItem.ts, highItem.rem, false, highItem.accountKey))
                }
                continue
            }

            // 跨桶检测重置跃升（上一桶 0% / 27%，休眠后这一桶直接到了 100%）
            if let prev = cleanPoints.last, maxVal - prev.rem >= 20 {
                let highItem = items.first(where: { $0.rem == maxVal }) ?? firstItem
                let isCrossAccount = (prev.accountKey != nil && highItem.accountKey != nil && prev.accountKey != highItem.accountKey)
                let isNewReset = !isCrossAccount && (highItem.ts - lastResetObservedTs) > 45 * 60
                if isNewReset {
                    let cal = calibrateJump(
                        prevPointTs: prev.ts,
                        observedItem: highItem,
                        raw: raw,
                        metric: metric,
                        sortedKnownResets: sortedKnownResets,
                        startAt: startAt
                    )
                    cleanPoints.append((cal.ts, cal.peakRem, true, highItem.accountKey))
                    if let obsTs = cal.observedAt, obsTs - cal.ts >= 60 {
                        cleanPoints.append((obsTs, highItem.rem, false, highItem.accountKey))
                    }
                    resets.append(QuotaResetJump(
                        timestamp: cal.ts,
                        fromRemaining: prev.rem,
                        toRemaining: cal.peakRem,
                        source: cal.source,
                        observedAt: cal.observedAt
                    ))
                    lastResetObservedTs = highItem.ts
                    recentResetFloor = cal.peakRem
                } else {
                    cleanPoints.append((highItem.ts, highItem.rem, false, highItem.accountKey))
                }
                continue
            }

            // 常规消耗桶：如果下降明显取本桶最新（最低）值，准确体现最低消耗
            let chosen = items.last(where: { $0.rem == minVal }) ?? lastItem
            cleanPoints.append((chosen.ts, chosen.rem, false, chosen.accountKey))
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

    /// 检查给定采样集中（按账号隔离）是否包含 5h 或周额度数据，帮助 UI 自动选择默认指标。
    static func availableMetrics(
        in samples: [QuotaSamplePoint],
        range: QuotaTrendRange,
        now: Date = Date(),
        accountKey: String? = nil
    ) -> [QuotaWindowMetric] {
        let startAt = now.timeIntervalSince1970 - range.duration
        var has5h = false
        var hasWeek = false
        for s in samples where s.timestamp >= startAt {
            if let filterKey = accountKey, !filterKey.isEmpty, s.accountKey != filterKey { continue }
            if s.fiveHourRemaining != nil { has5h = true }
            if s.weeklyRemaining != nil { hasWeek = true }
            if has5h && hasWeek { break }
        }
        var list: [QuotaWindowMetric] = []
        if has5h { list.append(.fiveHour) }
        if hasWeek { list.append(.weekly) }
        return list
    }

    /// 极速探测当前桌面端 Codex 实际正在运行的账号标识（`creator_user_id::creator_account_id`）。
    /// 彻底解决“在旧账号创建的老线程里切到新账号续写”引起的误报：
    /// 1. 优先读取活跃会话尾部最新 `codex` `rate_limits`（`resets_at` 与窗口结构指纹）精准匹配当前真实账号；
    /// 2. 仅当该会话本身是晚于 `auth.json` 修改时间**新创建**的线程时，才使用首行 `session_meta.creator_account_id` 兜底；
    ///    绝不拿数天前老账号创建的旧线程首行去否定今天新切的账号！
    static func detectLiveDesktopAccountKey(
        now: Date = Date(),
        authFileURL: URL? = nil,
        roots: [URL]? = nil,
        maxSessionAgeSeconds: TimeInterval = 6 * 3600,
        accounts: [AccountInfo] = []
    ) -> String? {
        let fm = FileManager.default
        let authURL = authFileURL ?? fm.homeDirectoryForCurrentUser.appendingPathComponent(".codex/auth.json")
        let authMtime: Date = (try? fm.attributesOfItem(atPath: authURL.path)[.modificationDate] as? Date) ?? .distantPast
        let cutoff = max(now.addingTimeInterval(-maxSessionAgeSeconds), authMtime.addingTimeInterval(15))

        let scanRoots = roots ?? TokenStatsService.defaultSessionRoots
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .contentModificationDateKey]
        var recentFiles: [(url: URL, mtime: Date)] = []

        for root in scanRoots where fm.fileExists(atPath: root.path) {
            guard let enumerator = fm.enumerator(
                at: root,
                includingPropertiesForKeys: Array(keys),
                options: [.skipsHiddenFiles]
            ) else { continue }
            for case let fileURL as URL in enumerator {
                guard fileURL.pathExtension == "jsonl" else { continue }
                guard let vals = try? fileURL.resourceValues(forKeys: keys),
                      vals.isRegularFile == true,
                      let mtime = vals.contentModificationDate,
                      mtime > cutoff else { continue }
                recentFiles.append((fileURL, mtime))
            }
        }
        guard !recentFiles.isEmpty else { return nil }
        recentFiles.sort { $0.mtime > $1.mtime }

        for item in recentFiles.prefix(8) {
            guard let fp = fopen(item.url.path, "r") else { continue }
            defer { fclose(fp) }
            var linePtr: UnsafeMutablePointer<CChar>? = nil
            var lineCap: Int = 0
            defer { if let p = linePtr { free(p) } }
            let len = getline(&linePtr, &lineCap, fp)
            guard len > 0, let ptr = linePtr else { continue }
            let data = Data(bytesNoCopy: ptr, count: len, deallocator: .none)
            guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let payload = obj["payload"] as? [String: Any],
                  let uid = payload["creator_user_id"] as? String, !uid.isEmpty,
                  let aid = payload["creator_account_id"] as? String, !aid.isEmpty else { continue }
            let originator = (payload["originator"] as? String) ?? ""
            guard originator.isEmpty || originator.localizedCaseInsensitiveContains("desktop") else { continue }

            // 1. 若有已绑定账号列表，优先用尾部最新 `codex` `rate_limits` 指纹识别真正正在消耗的账号（跨号续写老线程同样 100% 精准！）
            if !accounts.isEmpty, let tailRL = readLatestTailRateLimit(fileURL: item.url) {
                if let matched = matchAccountKeyByRateLimitFingerprint(
                    hasFiveHourWindow: tailRL.has5h,
                    fiveHourResetsAt: tailRL.fiveHourResetsAt,
                    weeklyResetsAt: tailRL.weeklyResetsAt,
                    accounts: accounts
                ) {
                    return matched
                }
            }

            // 2. 兜底采用首行 `creator_account_id` 前，必须验证该线程确实是晚于 `auth.json` 之后创建的（防止老线程的创建者误导！）
            let createdAt = TiboService.parseDate(obj["timestamp"]) ?? TiboService.parseDate(payload["timestamp"])
            if authMtime != .distantPast, let createdAt, createdAt < authMtime.addingTimeInterval(-30) {
                continue
            }
            return "\(uid)::\(aid)"
        }
        return nil
    }

    private static func readLatestTailRateLimit(fileURL: URL) -> (has5h: Bool, fiveHourResetsAt: TimeInterval?, weeklyResetsAt: TimeInterval?)? {
        guard let fh = try? FileHandle(forReadingFrom: fileURL) else { return nil }
        defer { try? fh.close() }
        let fileSize = (try? fh.seekToEnd()) ?? 0
        guard fileSize > 0 else { return nil }
        let maxRead: UInt64 = 32_768
        let start = fileSize > maxRead ? fileSize - maxRead : 0
        try? fh.seek(toOffset: start)
        guard let data = try? fh.readToEnd(),
              let text = String(data: data, encoding: .utf8) else { return nil }
        var lines = text.components(separatedBy: "\n")
        if start > 0 && !lines.isEmpty { lines.removeFirst() }

        for line in lines.reversed() {
            guard line.contains("\"token_count\""), line.contains("\"rate_limits\"") else { continue }
            guard let ld = line.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: ld) as? [String: Any],
                  (obj["type"] as? String) == "event_msg",
                  let payload = obj["payload"] as? [String: Any],
                  (payload["type"] as? String) == "token_count",
                  let rl = payload["rate_limits"] as? [String: Any],
                  (rl["limit_id"] as? String ?? "codex") == "codex" else { continue }
            let primary = rl["primary"] as? [String: Any]
            let secondary = rl["secondary"] as? [String: Any]
            let pWin = (primary?["window_minutes"] as? NSNumber)?.intValue
            let sWin = (secondary?["window_minutes"] as? NSNumber)?.intValue
            let pReset = (primary?["resets_at"] as? NSNumber)?.doubleValue
            let sReset = (secondary?["resets_at"] as? NSNumber)?.doubleValue

            let isPrimary5h = primary != nil && ((pWin ?? 300) <= 600)
            let isPrimaryWeek = primary != nil && ((pWin ?? 0) >= 1440)
            let isSecondaryWeek = secondary != nil && ((sWin ?? 10080) >= 1440)
            let r5h = isPrimary5h ? pReset : nil
            let rWk = isSecondaryWeek ? sReset : (isPrimaryWeek ? pReset : nil)
            if isPrimary5h || rWk != nil {
                return (isPrimary5h, r5h, rWk)
            }
        }
        return nil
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
        var sessionAccountKey = existing?.accountKey

        guard let fp = fopen(path, "r") else {
            return existing ?? SessionRateCacheRecord(inode: inode, offset: 0, accountKey: sessionAccountKey, samples: [])
        }
        defer { fclose(fp) }

        let ioBufSize = 256 * 1024
        let ioBuf = UnsafeMutablePointer<CChar>.allocate(capacity: ioBufSize)
        defer { ioBuf.deallocate() }
        setvbuf(fp, ioBuf, _IOFBF, ioBufSize)

        var linePtr: UnsafeMutablePointer<CChar>? = nil
        var lineCap: Int = 0
        defer { if let p = linePtr { free(p) } }

        // 首次解析（或旧缓存缺失 accountKey）时先读取首行 `session_meta` 提取 `creator_user_id::creator_account_id`
        if safeOffset == 0 || sessionAccountKey == nil {
            fseeko(fp, 0, SEEK_SET)
            let firstLen = getline(&linePtr, &lineCap, fp)
            if firstLen > 0, let ptr = linePtr, ptr[firstLen - 1] == 10 {
                let firstData = Data(bytesNoCopy: ptr, count: firstLen, deallocator: .none)
                if let obj = try? JSONSerialization.jsonObject(with: firstData) as? [String: Any],
                   let payload = obj["payload"] as? [String: Any],
                   let uid = payload["creator_user_id"] as? String, !uid.isEmpty,
                   let aid = payload["creator_account_id"] as? String, !aid.isEmpty {
                    sessionAccountKey = "\(uid)::\(aid)"
                }
            }
            if safeOffset > 0 {
                if fseeko(fp, off_t(safeOffset), SEEK_SET) != 0 {
                    fseeko(fp, 0, SEEK_SET)
                    safeOffset = 0
                    samples = []
                }
            } else {
                fseeko(fp, 0, SEEK_SET)
            }
        } else {
            if fseeko(fp, off_t(safeOffset), SEEK_SET) != 0 {
                fseeko(fp, 0, SEEK_SET)
                safeOffset = 0
                samples = []
            }
        }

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
            var fiveHResets: TimeInterval? = nil
            var weeklyResets: TimeInterval? = nil
            for key in ["primary", "secondary"] {
                guard let win = rl[key] as? [String: Any],
                      let used = (win["used_percent"] as? NSNumber)?.doubleValue else { continue }
                let rem = max(0, min(100, Int((100.0 - used).rounded())))
                let mins = (win["window_minutes"] as? NSNumber)?.intValue ?? (key == "secondary" ? 10080 : 300)
                let resetVal = (win["resets_at"] as? NSNumber)?.doubleValue
                if mins >= 1440 {
                    weekly = rem
                    if let resetVal, resetVal > 0 { weeklyResets = resetVal }
                } else {
                    fiveH = rem
                    if let resetVal, resetVal > 0 { fiveHResets = resetVal }
                }
            }
            guard fiveH != nil || weekly != nil else { continue }

            let ts = tsDate.timeIntervalSince1970
            // 稀疏化存储：仅当百分比变化或距上一点 >= 5 分钟才追加，极大压缩缓存体积
            if let last = samples.last,
               last.fiveHourRemaining == fiveH,
               last.weeklyRemaining == weekly,
               (last.fiveHourResetsAt != nil || fiveHResets == nil),
               (last.weeklyResetsAt != nil || weeklyResets == nil),
               abs(ts - last.timestamp) < 300 {
                continue
            }
            samples.append(QuotaSamplePoint(
                timestamp: ts,
                fiveHourRemaining: fiveH,
                weeklyRemaining: weekly,
                accountKey: sessionAccountKey,
                fiveHourResetsAt: fiveHResets,
                weeklyResetsAt: weeklyResets
            ))
        }

        return SessionRateCacheRecord(inode: inode, offset: safeOffset, accountKey: sessionAccountKey, samples: samples)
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
              decoded.schemaVersion == 3 else {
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
