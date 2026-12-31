import Foundation
import Darwin

/// 单条会话的完整效率、消耗、技能与 MCP 指标快照。
struct SessionRecord: Codable, Identifiable, Equatable {
    let id: String
    let filePath: String
    let fileSizeBytes: Int64
    let title: String
    let firstUserPrompt: String
    let projectPath: String
    let accountKey: String
    let model: String
    let modelsUsed: [String]
    let originator: String
    let isSubagent: Bool

    let startedAt: TimeInterval
    let endedAt: TimeInterval
    let wallDurationSeconds: Double
    let activeDurationSeconds: Double

    let turnCount: Int
    let completedTurnCount: Int
    let avgFirstResponseSeconds: Double?
    let minFirstResponseSeconds: Double?
    let avgTurnDurationSeconds: Double?
    let maxTurnDurationSeconds: Double?

    let inputTokens: Int64
    let cachedInputTokens: Int64
    let outputTokens: Int64
    let totalTokens: Int64
    let estimatedCostUSD: Double
    let cacheSavedUSD: Double

    let activeGenSeconds: Double
    let outputTokensPerSecond: Double?
    let totalTokensPerSecond: Double?

    let skills: [String: Int]
    let mcpServers: [String: Int]
    let mcpTools: [String: Int]
    let toolCalls: [String: Int]
    let totalToolCallCount: Int

    /// 预索引的轻量全文检索文本（标题 + 项目 + 技能 + MCP + 多轮提示词/回复摘要）
    let searchText: String

    var projectName: String {
        guard !projectPath.isEmpty else { return "未归属工作区" }
        let name = URL(fileURLWithPath: projectPath).lastPathComponent
        return name.isEmpty ? projectPath : name
    }

    var cacheHitRate: Int? {
        guard inputTokens > 0 else { return nil }
        return max(0, min(100, Int((Double(cachedInputTokens) / Double(inputTokens) * 100.0).rounded())))
    }

    var sortedSkills: [(name: String, count: Int)] {
        skills.sorted { a, b in a.value != b.value ? a.value > b.value : a.key < b.key }
            .map { ($0.key, $0.value) }
    }

    var sortedMcpServers: [(name: String, count: Int)] {
        mcpServers.sorted { a, b in a.value != b.value ? a.value > b.value : a.key < b.key }
            .map { ($0.key, $0.value) }
    }

    var sortedToolCalls: [(name: String, count: Int)] {
        toolCalls.sorted { a, b in a.value != b.value ? a.value > b.value : a.key < b.key }
            .map { ($0.key, $0.value) }
    }
}

/// 按需读取的会话对话消息（用于预览与 Markdown 导出）。
struct SessionTranscriptMessage: Identifiable, Equatable {
    let id: Int
    let role: String // "user" | "assistant"
    let timestamp: TimeInterval?
    let text: String
}

/// 会话列表排序维度。
enum SessionSortOption: String, CaseIterable {
    case recent = "最近活跃"
    case cost = "费用最高"
    case tokens = "Token 最多"
    case speed = "输出最快"
    case duration = "耗时最长"
}

/// 高性能本地 `~/.codex/sessions` 会话记录、全文检索、效率指标（响应时间/Token速度/持续时间/技能/MCP）与 Markdown 导出引擎：
/// - 沿用 C 级 `fopen` + 256KB `setvbuf` + `getline` + `memmem` + `fseeko` 字节偏移增量缓存，GB 级日志零 OOM；
/// - 自动关联 `session_index.jsonl` 线程标题，识别并支持筛选 Guardian 子审核任务；
/// - 完整统计每个会话的**首响时间、平均单轮响应、持续时间、输出 Token/s、技能调用与 MCP 调用分布**。
final class SessionHistoryService {
    private struct TokenTuple: Codable, Equatable {
        let input: Int64
        let cached: Int64
        let output: Int64
        let total: Int64
    }

    private struct CachedSessionEntry: Codable {
        let inode: UInt64
        var offset: Int64
        var fileSize: Int64
        var sessionId: String
        var titleFromPrompt: String
        var firstUserPrompt: String
        var projectPath: String
        var accountKey: String
        var currentModel: String
        var modelsUsed: [String]
        var originator: String
        var isSubagent: Bool

        var startedAt: TimeInterval
        var endedAt: TimeInterval
        var pendingTurnStart: TimeInterval?
        var awaitingFirstResponse: Bool
        var lastGenTick: TimeInterval?

        var turnCount: Int
        var completedTurnCount: Int
        var activeDurationSeconds: Double
        var maxTurnDurationSeconds: Double
        var firstResponseSum: Double
        var firstResponseCount: Int
        var minFirstResponseSeconds: Double

        var prevTotal: TokenTuple?
        var inputTokens: Int64
        var cachedInputTokens: Int64
        var outputTokens: Int64
        var totalTokens: Int64
        var estimatedCostUSD: Double
        var uncachedListCostUSD: Double
        var activeGenSeconds: Double
        var timedOutputTokens: Int64

        var skills: [String: Int]
        var mcpServers: [String: Int]
        var mcpTools: [String: Int]
        var toolCalls: [String: Int]
        var totalToolCallCount: Int
        var searchSnippets: [String]
    }

    private struct CacheStore: Codable {
        var schemaVersion: Int = 1
        var files: [String: CachedSessionEntry] = [:]
    }

    private static let cacheLock = NSLock()

    static var cacheFileURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/LumoCodexDeck/session-history-cache.json")
    }

    static var defaultCodexHome: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex", isDirectory: true)
    }

    // MARK: - Formatting Helpers

    static func formatDuration(_ seconds: Double) -> String {
        let s = max(0, seconds)
        if s < 1 { return String(format: "%.1fs", s) }
        if s < 60 { return String(format: "%.1fs", s) }
        let total = Int(s.rounded())
        let h = total / 3600
        let m = (total % 3600) / 60
        let rem = total % 60
        if h > 0 { return "\(h)h \(m)m" }
        return rem > 0 ? "\(m)m \(rem)s" : "\(m)m"
    }

    static func formatSpeed(_ tokPerSec: Double?) -> String {
        guard let v = tokPerSec, v > 0 else { return "--" }
        if v >= 1000 { return String(format: "%.1fK tok/s", v / 1000.0) }
        if v >= 100 { return String(format: "%.0f tok/s", v) }
        return String(format: "%.1f tok/s", v)
    }

    // MARK: - Main Loader

    /// 扫描并增量更新最近 `maxSessions` 条会话记录（默认覆盖最近 90 天内最多 300 条会话）。
    static func loadSessions(
        dayCount: Int = 90,
        maxSessions: Int = 300,
        now: Date = Date(),
        roots: [URL]? = nil,
        codexHome: URL? = nil,
        cacheURL: URL? = nil
    ) -> [SessionRecord] {
        let home = codexHome ?? defaultCodexHome
        let searchRoots = roots ?? [
            home.appendingPathComponent("sessions", isDirectory: true),
            home.appendingPathComponent("archived_sessions", isDirectory: true)
        ]
        let resolvedCache = cacheURL ?? cacheFileURL
        let threadNames = loadSessionIndexTitles(codexHome: home)
        let cutoff = Calendar.current.date(byAdding: .day, value: -max(7, dayCount), to: now) ?? now

        struct FileCandidate {
            let path: String
            let mtime: Date
            let inode: UInt64
            let size: Int64
        }

        let fm = FileManager.default
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .contentModificationDateKey, .fileSizeKey]
        var candidates: [FileCandidate] = []

        for root in searchRoots where fm.fileExists(atPath: root.path) {
            guard let en = fm.enumerator(at: root, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles]) else { continue }
            for case let url as URL in en {
                guard url.pathExtension == "jsonl" else { continue }
                guard let rv = try? url.resourceValues(forKeys: keys),
                      rv.isRegularFile == true else { continue }
                let mtime = rv.contentModificationDate ?? .distantPast
                if mtime < cutoff { continue }
                var st = stat()
                guard stat(url.path, &st) == 0 else { continue }
                candidates.append(FileCandidate(path: url.path, mtime: mtime, inode: UInt64(st.st_ino), size: Int64(st.st_size)))
            }
        }

        candidates.sort { $0.mtime > $1.mtime }
        let selected = Array(candidates.prefix(maxSessions))
        let activePaths = Set(selected.map(\.path))

        cacheLock.lock()
        var store = loadCache(from: resolvedCache)
        cacheLock.unlock()

        struct WorkItem {
            let path: String
            let inode: UInt64
            let size: Int64
            let existing: CachedSessionEntry?
        }

        var pending: [WorkItem] = []
        for c in selected {
            if let cached = store.files[c.path], cached.inode == c.inode, cached.offset == c.size {
                continue
            }
            let reusable: CachedSessionEntry? = {
                guard let cached = store.files[c.path],
                      cached.inode == c.inode,
                      cached.offset > 0,
                      cached.offset < c.size else { return nil }
                return cached
            }()
            pending.append(WorkItem(path: c.path, inode: c.inode, size: c.size, existing: reusable))
        }

        var dirty = false
        if !pending.isEmpty {
            dirty = true
            let resultLock = NSLock()
            var updated: [String: CachedSessionEntry] = [:]
            let maxWorkers = min(4, pending.count)
            let queue = DispatchQueue(label: "com.lumofyi.codexdeck.session-scan", attributes: .concurrent)
            let group = DispatchGroup()
            let sem = DispatchSemaphore(value: maxWorkers)

            for item in pending {
                sem.wait()
                group.enter()
                queue.async {
                    let parsed = parseSessionFileIncremental(
                        atPath: item.path,
                        inode: item.inode,
                        fileSize: item.size,
                        existing: item.existing
                    )
                    resultLock.lock()
                    updated[item.path] = parsed
                    resultLock.unlock()
                    sem.signal()
                    group.leave()
                }
            }
            group.wait()
            for (k, v) in updated { store.files[k] = v }
        }

        let stale = store.files.keys.filter { !activePaths.contains($0) }
        if !stale.isEmpty {
            for k in stale { store.files.removeValue(forKey: k) }
            dirty = true
        }

        if dirty {
            cacheLock.lock()
            saveCache(store, to: resolvedCache)
            cacheLock.unlock()
        }

        var records: [SessionRecord] = []
        for c in selected {
            guard let entry = store.files[c.path] else { continue }
            let idxTitle = threadNames[entry.sessionId]
            let rawTitle: String = {
                if let t = idxTitle, !t.isEmpty { return t }
                if !entry.titleFromPrompt.isEmpty { return entry.titleFromPrompt }
                return URL(fileURLWithPath: c.path).deletingPathExtension().lastPathComponent
            }()
            let resolvedTitle = sanitizeDisplayTitle(rawTitle)
            let isSub = entry.isSubagent || resolvedTitle == "Guardian review"
            let startTs = entry.startedAt > 0 ? entry.startedAt : c.mtime.timeIntervalSince1970
            let endTs = entry.endedAt > 0 ? max(entry.endedAt, startTs) : max(c.mtime.timeIntervalSince1970, startTs)
            let wallSec = max(0, endTs - startTs)
            let activeSec = entry.activeDurationSeconds > 0 ? entry.activeDurationSeconds : min(wallSec, entry.activeGenSeconds)
            let avgFirst: Double? = entry.firstResponseCount > 0 ? (entry.firstResponseSum / Double(entry.firstResponseCount)) : nil
            let minFirst: Double? = entry.firstResponseCount > 0 ? entry.minFirstResponseSeconds : nil
            let avgTurn: Double? = entry.completedTurnCount > 0 ? (entry.activeDurationSeconds / Double(entry.completedTurnCount)) : nil
            let maxTurn: Double? = entry.maxTurnDurationSeconds > 0 ? entry.maxTurnDurationSeconds : nil
            let outSpeed: Double? = (entry.activeGenSeconds >= 0.5 && entry.timedOutputTokens > 0)
                ? (Double(entry.timedOutputTokens) / entry.activeGenSeconds)
                : ((activeSec >= 1.0 && entry.outputTokens > 0) ? (Double(entry.outputTokens) / activeSec) : nil)
            let totalSpeed: Double? = (activeSec >= 1.0 && entry.totalTokens > 0)
                ? (Double(entry.totalTokens) / activeSec)
                : nil

            let searchParts = [
                resolvedTitle,
                entry.projectPath,
                entry.currentModel,
                entry.skills.keys.joined(separator: " "),
                entry.mcpServers.keys.joined(separator: " "),
                entry.toolCalls.keys.joined(separator: " "),
                entry.searchSnippets.joined(separator: " ")
            ]
            let searchText = searchParts.joined(separator: " ").lowercased()

            records.append(SessionRecord(
                id: entry.sessionId.isEmpty ? c.path : entry.sessionId,
                filePath: c.path,
                fileSizeBytes: c.size,
                title: resolvedTitle,
                firstUserPrompt: entry.firstUserPrompt,
                projectPath: entry.projectPath,
                accountKey: entry.accountKey,
                model: entry.currentModel,
                modelsUsed: entry.modelsUsed,
                originator: entry.originator,
                isSubagent: isSub,
                startedAt: startTs,
                endedAt: endTs,
                wallDurationSeconds: wallSec,
                activeDurationSeconds: activeSec,
                turnCount: max(entry.turnCount, entry.completedTurnCount),
                completedTurnCount: entry.completedTurnCount,
                avgFirstResponseSeconds: avgFirst,
                minFirstResponseSeconds: minFirst,
                avgTurnDurationSeconds: avgTurn,
                maxTurnDurationSeconds: maxTurn,
                inputTokens: entry.inputTokens,
                cachedInputTokens: entry.cachedInputTokens,
                outputTokens: entry.outputTokens,
                totalTokens: entry.totalTokens,
                estimatedCostUSD: entry.estimatedCostUSD,
                cacheSavedUSD: max(0, entry.uncachedListCostUSD - entry.estimatedCostUSD),
                activeGenSeconds: entry.activeGenSeconds,
                outputTokensPerSecond: outSpeed,
                totalTokensPerSecond: totalSpeed,
                skills: entry.skills,
                mcpServers: entry.mcpServers,
                mcpTools: entry.mcpTools,
                toolCalls: entry.toolCalls,
                totalToolCallCount: entry.totalToolCallCount,
                searchText: searchText
            ))
        }

        return records.sorted { $0.endedAt > $1.endedAt }
    }

    // MARK: - On-Demand Transcript & Markdown Export

    static func loadTranscript(filePath: String, maxMessages: Int = 60) -> [SessionTranscriptMessage] {
        guard let fp = fopen(filePath, "r") else { return [] }
        defer { fclose(fp) }
        let ioBuf = UnsafeMutablePointer<CChar>.allocate(capacity: 256 * 1024)
        defer { ioBuf.deallocate() }
        setvbuf(fp, ioBuf, _IOFBF, 256 * 1024)

        var linePtr: UnsafeMutablePointer<CChar>? = nil
        var lineCap: Int = 0
        defer { if let p = linePtr { free(p) } }

        let msgNeedle: [CChar] = Array("\"message\"".utf8CString)
        let msgNeedleLen = msgNeedle.count - 1

        var messages: [SessionTranscriptMessage] = []
        var nextId = 1

        while messages.count < maxMessages {
            let len = getline(&linePtr, &lineCap, fp)
            if len <= 0 { break }
            guard let ptr = linePtr else { break }
            if len > 120_000 { continue }
            let headLen = min(len, 280)
            guard memmem(ptr, headLen, msgNeedle, msgNeedleLen) != nil else { continue }

            let data = Data(bytesNoCopy: ptr, count: len, deallocator: .none)
            guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  (obj["type"] as? String) == "response_item",
                  let payload = obj["payload"] as? [String: Any],
                  (payload["type"] as? String) == "message",
                  let role = payload["role"] as? String,
                  (role == "user" || role == "assistant") else { continue }

            let text = extractMessageText(from: payload)
            guard !text.isEmpty else { continue }
            if role == "user" && isBoilerplateUserMessage(text) { continue }
            let ts = TiboService.parseDate(obj["timestamp"])?.timeIntervalSince1970
            let trimmed = text.count > 2400 ? String(text.prefix(2400)) + "\n…（已截断）" : text
            messages.append(SessionTranscriptMessage(id: nextId, role: role, timestamp: ts, text: trimmed))
            nextId += 1
        }
        return messages
    }

    static func buildMarkdownReport(
        session: SessionRecord,
        accountDisplayName: String,
        messages: [SessionTranscriptMessage]
    ) -> String {
        var md = "# \(session.title)\n\n"
        md += "## 会话效率与消耗复盘\n\n"
        md += "| 指标 | 数值 |\n| --- | --- |\n"
        md += "| 工作区 | `\(session.projectPath.isEmpty ? "未归属" : session.projectPath)` |\n"
        md += "| 账号 / 模型 | \(accountDisplayName) · `\(session.model)` |\n"
        md += "| 开始 / 结束 | \(AppFormat.longDateTime(Date(timeIntervalSince1970: session.startedAt))) → \(AppFormat.longDateTime(Date(timeIntervalSince1970: session.endedAt))) |\n"
        md += "| 持续时间 | 活跃 \(formatDuration(session.activeDurationSeconds))（总跨度 \(formatDuration(session.wallDurationSeconds))，\(session.turnCount) 轮） |\n"
        md += "| 响应时间 | 平均首响 \(session.avgFirstResponseSeconds.map(formatDuration) ?? "--") · 平均轮耗时 \(session.avgTurnDurationSeconds.map(formatDuration) ?? "--") |\n"
        md += "| Token 速度 | 输出 \(formatSpeed(session.outputTokensPerSecond)) · 吞吐 \(formatSpeed(session.totalTokensPerSecond)) |\n"
        md += "| Token 消耗 | \(TokenStatsService.formatTokens(session.totalTokens))（输出 \(TokenStatsService.formatTokens(session.outputTokens)) · 缓存命中 \(session.cacheHitRate.map { "\($0)%" } ?? "--")） |\n"
        md += "| API 折算价值 | \(TokenStatsService.formatUSD(session.estimatedCostUSD))（\(TokenStatsService.formatCNY(session.estimatedCostUSD)) · 缓存省下 \(TokenStatsService.formatUSD(session.cacheSavedUSD))） |\n"

        if !session.skills.isEmpty {
            let sList = session.sortedSkills.map { "`\($0.name)`×\($0.count)" }.joined(separator: "、")
            md += "| 调用技能 | \(sList) |\n"
        }
        if !session.mcpServers.isEmpty {
            let mList = session.sortedMcpServers.map { "`\($0.name)`×\($0.count)" }.joined(separator: "、")
            md += "| 调用 MCP | \(mList) |\n"
        }
        if !session.toolCalls.isEmpty {
            let tList = session.sortedToolCalls.prefix(8).map { "`\($0.name)`×\($0.count)" }.joined(separator: "、")
            md += "| 高频工具 | \(tList) |\n"
        }

        md += "\n---\n\n## 对话摘录\n\n"
        if messages.isEmpty {
            md += "_暂无可导出的文本对话内容。_\n"
        } else {
            for msg in messages {
                let roleTitle = msg.role == "user" ? "### 👤 用户" : "### 🤖 Codex"
                let timeStr = msg.timestamp.map { " · \(AppFormat.time(Date(timeIntervalSince1970: $0)))" } ?? ""
                md += "\(roleTitle)\(timeStr)\n\n\(msg.text)\n\n"
            }
        }
        md += "\n---\n_由 Lumo CodexDeck 本地生成_\n"
        return md
    }

    // MARK: - Incremental C Streaming Parser

    private static func parseSessionFileIncremental(
        atPath path: String,
        inode: UInt64,
        fileSize: Int64,
        existing: CachedSessionEntry?
    ) -> CachedSessionEntry {
        var entry = existing ?? CachedSessionEntry(
            inode: inode,
            offset: 0,
            fileSize: fileSize,
            sessionId: "",
            titleFromPrompt: "",
            firstUserPrompt: "",
            projectPath: "",
            accountKey: "",
            currentModel: "default",
            modelsUsed: [],
            originator: "",
            isSubagent: false,
            startedAt: 0,
            endedAt: 0,
            pendingTurnStart: nil,
            awaitingFirstResponse: false,
            lastGenTick: nil,
            turnCount: 0,
            completedTurnCount: 0,
            activeDurationSeconds: 0,
            maxTurnDurationSeconds: 0,
            firstResponseSum: 0,
            firstResponseCount: 0,
            minFirstResponseSeconds: 0,
            prevTotal: nil,
            inputTokens: 0,
            cachedInputTokens: 0,
            outputTokens: 0,
            totalTokens: 0,
            estimatedCostUSD: 0,
            uncachedListCostUSD: 0,
            activeGenSeconds: 0,
            timedOutputTokens: 0,
            skills: [:],
            mcpServers: [:],
            mcpTools: [:],
            toolCalls: [:],
            totalToolCallCount: 0,
            searchSnippets: []
        )

        guard let fp = fopen(path, "r") else { return entry }
        defer { fclose(fp) }

        let ioBuf = UnsafeMutablePointer<CChar>.allocate(capacity: 256 * 1024)
        defer { ioBuf.deallocate() }
        setvbuf(fp, ioBuf, _IOFBF, 256 * 1024)

        var linePtr: UnsafeMutablePointer<CChar>? = nil
        var lineCap: Int = 0
        defer { if let p = linePtr { free(p) } }

        var safeOffset = entry.offset
        if safeOffset > 0 {
            if fseeko(fp, off_t(safeOffset), SEEK_SET) != 0 {
                fseeko(fp, 0, SEEK_SET)
                safeOffset = 0
            }
        }

        // 快速头扫描关键字（只看每行前 280 字节，跳过海量工具输出与 world_state）
        let nMeta = Array("\"session_meta\"".utf8CString)
        let nTurnCtx = Array("\"turn_context\"".utf8CString)
        let nToken = Array("\"token_count\"".utf8CString)
        let nTaskStart = Array("\"task_started\"".utf8CString)
        let nTaskDone = Array("\"task_complete\"".utf8CString)
        let nTurnAbort = Array("\"turn_aborted\"".utf8CString)
        let nFnCall = Array("\"function_call\"".utf8CString)
        let nCustomCall = Array("\"custom_tool_call\"".utf8CString)
        let nMcpCall = Array("\"mcp_tool_call\"".utf8CString)
        let nMsg = Array("\"message\"".utf8CString)
        let nSkill = Array("SKILL.md".utf8CString)

        func hasNeedle(_ ptr: UnsafeMutablePointer<CChar>, _ len: Int, _ needle: [CChar]) -> Bool {
            memmem(ptr, len, needle, needle.count - 1) != nil
        }

        while true {
            let len = getline(&linePtr, &lineCap, fp)
            if len <= 0 { break }
            guard let ptr = linePtr else { break }
            if ptr[len - 1] != 10 { break }
            safeOffset += Int64(len)

            let headLen = min(len, 280)
            let isMeta = hasNeedle(ptr, headLen, nMeta)
            let isTurnCtx = !isMeta && hasNeedle(ptr, headLen, nTurnCtx)
            let isToken = !isMeta && !isTurnCtx && hasNeedle(ptr, headLen, nToken)
            let isTaskStart = !isToken && hasNeedle(ptr, headLen, nTaskStart)
            let isTaskDone = !isToken && !isTaskStart && (hasNeedle(ptr, headLen, nTaskDone) || hasNeedle(ptr, headLen, nTurnAbort))
            let isToolCall = !isToken && (hasNeedle(ptr, headLen, nFnCall) || hasNeedle(ptr, headLen, nCustomCall) || hasNeedle(ptr, headLen, nMcpCall))
            let isMsg = !isToken && !isToolCall && len <= 65_536 && hasNeedle(ptr, headLen, nMsg)

            if !isMeta && !isTurnCtx && !isToken && !isTaskStart && !isTaskDone && !isToolCall && !isMsg {
                continue
            }

            // 工具调用行如果含巨大输出，仍可快速提取 SKILL.md 名称，但跳过超长 JSON 解析保护内存
            if isToolCall && len > 180_000 {
                if hasNeedle(ptr, min(len, 65_536), nSkill) {
                    let s = String(decoding: UnsafeBufferPointer(start: UnsafeRawPointer(ptr).assumingMemoryBound(to: UInt8.self), count: min(len, 65_536)), as: UTF8.self)
                    for sk in extractSkillNames(from: s) { entry.skills[sk, default: 0] += 1 }
                }
                entry.totalToolCallCount += 1
                continue
            }

            let data = Data(bytesNoCopy: ptr, count: len, deallocator: .none)
            guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let type = obj["type"] as? String else { continue }

            let ts = TiboService.parseDate(obj["timestamp"])?.timeIntervalSince1970
            if let ts, ts > 0 {
                if entry.startedAt == 0 || ts < entry.startedAt { entry.startedAt = ts }
                if ts > entry.endedAt { entry.endedAt = ts }
            }

            if type == "session_meta", let payload = obj["payload"] as? [String: Any] {
                if let sid = (payload["id"] as? String) ?? (payload["session_id"] as? String), !sid.isEmpty {
                    entry.sessionId = sid
                }
                if let cwd = payload["cwd"] as? String, !cwd.isEmpty { entry.projectPath = cwd }
                if let uid = payload["creator_user_id"] as? String, !uid.isEmpty,
                   let aid = payload["creator_account_id"] as? String, !aid.isEmpty {
                    entry.accountKey = "\(uid)::\(aid)"
                }
                if let orig = payload["originator"] as? String, !orig.isEmpty { entry.originator = orig }
                if let parent = payload["parent_thread_id"] as? String, !parent.isEmpty {
                    entry.isSubagent = true
                }
                continue
            }

            if type == "turn_context", let payload = obj["payload"] as? [String: Any] {
                if let m = payload["model"] as? String, !m.isEmpty {
                    entry.currentModel = m
                    if !entry.modelsUsed.contains(m) { entry.modelsUsed.append(m) }
                }
                if entry.projectPath.isEmpty, let cwd = payload["cwd"] as? String, !cwd.isEmpty {
                    entry.projectPath = cwd
                }
                continue
            }

            if type == "event_msg", let payload = obj["payload"] as? [String: Any],
               let pType = payload["type"] as? String {
                switch pType {
                case "task_started":
                    entry.turnCount += 1
                    if let ts {
                        entry.pendingTurnStart = ts
                        entry.awaitingFirstResponse = true
                        entry.lastGenTick = ts
                    }
                case "task_complete", "turn_aborted":
                    if let ts, let start = entry.pendingTurnStart {
                        let dt = ts - start
                        if dt >= 0.1 && dt <= 7200 {
                            entry.activeDurationSeconds += dt
                            entry.completedTurnCount += 1
                            if dt > entry.maxTurnDurationSeconds { entry.maxTurnDurationSeconds = dt }
                        }
                    }
                    entry.pendingTurnStart = nil
                    entry.awaitingFirstResponse = false
                    if let lastMsg = payload["last_agent_message"] as? String, !lastMsg.isEmpty,
                       entry.searchSnippets.count < 10 {
                        entry.searchSnippets.append(String(lastMsg.prefix(160)))
                    }
                case "token_count":
                    guard let info = payload["info"] as? [String: Any],
                          let totalUsage = info["total_token_usage"] as? [String: Any] else { continue }
                    let cur = TokenTuple(
                        input: int64Value(totalUsage["input_tokens"]),
                        cached: int64Value(totalUsage["cached_input_tokens"]),
                        output: int64Value(totalUsage["output_tokens"]),
                        total: int64Value(totalUsage["total_tokens"])
                    )
                    if let prev = entry.prevTotal, prev == cur { continue }
                    let dIn = max(0, cur.input - (entry.prevTotal?.input ?? 0))
                    let dCache = max(0, cur.cached - (entry.prevTotal?.cached ?? 0))
                    let dOut = max(0, cur.output - (entry.prevTotal?.output ?? 0))
                    let dTot = max(0, cur.total - (entry.prevTotal?.total ?? 0))
                    entry.prevTotal = cur

                    let effTot = max(dTot, dIn + dOut)
                    guard effTot > 0 else { continue }
                    let pricing = ModelPricing.forModel(entry.currentModel)
                    entry.inputTokens += dIn
                    entry.cachedInputTokens += dCache
                    entry.outputTokens += dOut
                    entry.totalTokens += effTot
                    entry.estimatedCostUSD += pricing.costUSD(input: dIn, cachedInput: dCache, output: dOut, totalFallback: effTot)
                    entry.uncachedListCostUSD += pricing.uncachedListCostUSD(input: dIn, output: dOut, totalFallback: effTot)

                    if let ts {
                        recordFirstResponseIfWaiting(&entry, at: ts)
                        if dOut > 0 {
                            if let last = entry.lastGenTick ?? entry.pendingTurnStart {
                                let dt = ts - last
                                if dt >= 0.15 && dt <= 180 {
                                    entry.activeGenSeconds += dt
                                    entry.timedOutputTokens += dOut
                                }
                            }
                            entry.lastGenTick = ts
                        }
                    }
                default:
                    break
                }
                continue
            }

            if type == "response_item", let payload = obj["payload"] as? [String: Any],
               let pType = payload["type"] as? String {
                if pType == "function_call" || pType == "custom_tool_call" || pType == "mcp_tool_call" {
                    if let ts { recordFirstResponseIfWaiting(&entry, at: ts) }
                    entry.totalToolCallCount += 1
                    let rawName = (payload["name"] as? String) ?? (payload["tool"] as? String) ?? pType
                    let rawNS = (payload["namespace"] as? String) ?? (payload["server"] as? String) ?? ""
                    recordToolAndMcp(&entry, rawName: rawName, rawNamespace: rawNS)

                    // 检查工具参数是否读取了某技能的 SKILL.md
                    if hasNeedle(ptr, len, nSkill) {
                        let lineText = String(decoding: data, as: UTF8.self)
                        for sk in extractSkillNames(from: lineText) {
                            entry.skills[sk, default: 0] += 1
                        }
                    }
                } else if pType == "message", let role = payload["role"] as? String {
                    if role == "assistant" {
                        if let ts { recordFirstResponseIfWaiting(&entry, at: ts) }
                        if entry.searchSnippets.count < 10 {
                            let txt = extractMessageText(from: payload)
                            if !txt.isEmpty { entry.searchSnippets.append(String(txt.prefix(150))) }
                        }
                    } else if role == "user" {
                        let txt = extractMessageText(from: payload)
                        if !txt.isEmpty && !isBoilerplateUserMessage(txt) {
                            let clean = txt.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
                            if entry.firstUserPrompt.isEmpty {
                                entry.firstUserPrompt = String(clean.prefix(220))
                                entry.titleFromPrompt = String(clean.prefix(72))
                            }
                            if entry.searchSnippets.count < 10 {
                                entry.searchSnippets.append(String(clean.prefix(200)))
                            }
                            if txt.contains("SKILL.md") {
                                for sk in extractSkillNames(from: txt) {
                                    entry.skills[sk, default: 0] += 1
                                }
                            }
                        }
                    }
                }
            }
        }

        entry.offset = safeOffset
        entry.fileSize = fileSize
        return entry
    }

    private static func recordFirstResponseIfWaiting(_ entry: inout CachedSessionEntry, at ts: TimeInterval) {
        guard entry.awaitingFirstResponse, let start = entry.pendingTurnStart else { return }
        let dt = ts - start
        if dt >= 0.05 && dt <= 300 {
            entry.firstResponseSum += dt
            entry.firstResponseCount += 1
            if entry.firstResponseCount == 1 || dt < entry.minFirstResponseSeconds {
                entry.minFirstResponseSeconds = dt
            }
        }
        entry.awaitingFirstResponse = false
    }

    static func recordToolAndMcp(rawName: String, rawNamespace: String) -> (mcpServer: String?, mcpToolKey: String?, displayTool: String) {
        let ns = rawNamespace.trimmingCharacters(in: .whitespacesAndNewlines)
        let nm = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        if ns.hasPrefix("mcp__") {
            let server = String(ns.dropFirst(5))
            let tool = nm.isEmpty ? "call" : nm
            return (server, "\(server):\(tool)", "\(server):\(tool)")
        }
        if !ns.isEmpty && ns != "collaboration" && ns != "default" && ns != "builtin" {
            let tool = nm.isEmpty ? "call" : nm
            return (ns, "\(ns):\(tool)", "\(ns):\(tool)")
        }
        if nm.hasPrefix("mcp__") {
            let rest = String(nm.dropFirst(5))
            if let sep = rest.range(of: "__") {
                let server = String(rest[..<sep.lowerBound])
                let tool = String(rest[sep.upperBound...])
                return (server, "\(server):\(tool)", "\(server):\(tool)")
            }
            return (rest, rest, rest)
        }
        let disp = ns.isEmpty ? nm : "\(ns):\(nm)"
        return (nil, nil, disp.isEmpty ? "tool" : disp)
    }

    private static func recordToolAndMcp(_ entry: inout CachedSessionEntry, rawName: String, rawNamespace: String) {
        let parsed = recordToolAndMcp(rawName: rawName, rawNamespace: rawNamespace)
        if let srv = parsed.mcpServer, !srv.isEmpty {
            entry.mcpServers[srv, default: 0] += 1
            if let tk = parsed.mcpToolKey { entry.mcpTools[tk, default: 0] += 1 }
        }
        entry.toolCalls[parsed.displayTool, default: 0] += 1
    }

    static func extractSkillNames(from text: String) -> [String] {
        var found: [String] = []
        let pattern = "/skills/([A-Za-z0-9._-]+)/SKILL\\.md"
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let nsStr = text as NSString
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: nsStr.length))
        for m in matches where m.numberOfRanges >= 2 {
            let name = nsStr.substring(with: m.range(at: 1))
            if !name.isEmpty && !found.contains(name) {
                found.append(name)
            }
        }
        return found
    }

    private static func extractMessageText(from payload: [String: Any]) -> String {
        guard let content = payload["content"] as? [[String: Any]] else { return "" }
        var parts: [String] = []
        for item in content {
            if let t = item["text"] as? String, !t.isEmpty {
                parts.append(t)
            }
        }
        return parts.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func isBoilerplateUserMessage(_ text: String) -> Bool {
        let prefixes = [
            "# AGENTS.md instructions",
            "<environment_context>",
            "<INSTRUCTIONS>",
            "<app-context>",
            "<send_user_message_question_reply>",
            "The following is the Codex agent history"
        ]
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return prefixes.contains { trimmed.hasPrefix($0) }
    }

    /// 清洗系统自动唤醒或注入的 XML 标签（如 `<wake reason="mention" current-time="...">`），避免会话标题暴露原始标签。
    static func sanitizeDisplayTitle(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "未命名会话" }
        var cleaned = trimmed
        if cleaned.hasPrefix("<") {
            // 剥离成对或单行开头的系统 XML 标签（<wake ...>、<system_... >、<environment_context> 等）
            let stripped = cleaned.replacingOccurrences(
                of: #"(?s)<(wake|system_[a-z_]+|environment_context|instructions|turn_aborted)\b[^>]*>(?:.*?</\1>)?"#,
                with: " ",
                options: .regularExpression
            )
            .replacingOccurrences(of: #"<[^>]+>"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
            if !stripped.isEmpty {
                cleaned = stripped
            } else if trimmed.lowercased().contains("<wake") {
                return "定时 / 提及自动唤醒会话"
            } else {
                return "自动化系统会话"
            }
        }
        return cleaned
    }

    private static func loadSessionIndexTitles(codexHome: URL) -> [String: String] {
        let url = codexHome.appendingPathComponent("session_index.jsonl")
        guard let raw = try? String(contentsOf: url, encoding: .utf8) else { return [:] }
        var map: [String: String] = [:]
        for line in raw.split(separator: "\n") {
            guard let data = line.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let id = obj["id"] as? String,
                  let name = obj["thread_name"] as? String,
                  !id.isEmpty, !name.isEmpty else { continue }
            map[id] = name
        }
        return map
    }

    private static func int64Value(_ raw: Any?) -> Int64 {
        if let n = raw as? NSNumber { return n.int64Value }
        if let s = raw as? String, let v = Int64(s) { return v }
        return 0
    }

    private static func loadCache(from url: URL) -> CacheStore {
        guard let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode(CacheStore.self, from: data),
              decoded.schemaVersion == 1 else {
            return CacheStore()
        }
        return decoded
    }

    private static func saveCache(_ store: CacheStore, to url: URL) {
        let fm = FileManager.default
        let dir = url.deletingLastPathComponent()
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard let data = try? JSONEncoder().encode(store) else { return }
        try? data.write(to: url, options: .atomic)
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}
