import SwiftUI
import AppKit
import UniformTypeIdentifiers

// MARK: - 1. 会话记录、效率洞察（响应时间 / Token 速度 / 持续时间 / 技能 / MCP）、全文检索 & Markdown 导出

struct SessionExplorerPaneView: View {
    @ObservedObject var model: AppModel
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.lumoSnapshotMode) private var snapshotMode

    @State private var searchText: String = ""
    @State private var projectFilter: String = "全部项目"
    @State private var sortOption: SessionSortOption = .recent
    @State private var showSubagents: Bool = false
    @State private var selectedSessionId: String?
    @State private var detailToolTab: Int = 0 // 0 = 调用技能, 1 = MCP 与工具
    @State private var transcript: [SessionTranscriptMessage] = []
    @State private var transcriptLoading = false
    @State private var exportBanner: String?

    private var isCodexNative: Bool { model.activeSkin.id == "classic" }
    private var accent: Color { isCodexNative ? CodexPalette.primaryInk(colorScheme) : model.activeSkin.accentColor }
    private var onAccent: Color { isCodexNative ? CodexPalette.onPrimary(colorScheme) : Color.white }
    private var secondAccent: Color { isCodexNative ? CodexPalette.mutedText(colorScheme) : model.activeSkin.secondaryColor }
    private let amber = Color(red: 0.92, green: 0.58, blue: 0.12)

    private var allProjects: [String] {
        var counts: [String: Int] = [:]
        for s in model.sessionRecords where showSubagents || !s.isSubagent {
            counts[s.projectName, default: 0] += 1
        }
        return ["全部项目"] + counts.sorted { $0.value > $1.value }.map(\.key).prefix(12)
    }

    private var filteredSessions: [SessionRecord] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let base = model.sessionRecords.filter { s in
            if !showSubagents && s.isSubagent { return false }
            if projectFilter != "全部项目" && s.projectName != projectFilter { return false }
            if !q.isEmpty && !s.searchText.contains(q) { return false }
            return true
        }
        switch sortOption {
        case .recent: return base.sorted { $0.endedAt > $1.endedAt }
        case .cost: return base.sorted { $0.estimatedCostUSD > $1.estimatedCostUSD }
        case .tokens: return base.sorted { $0.totalTokens > $1.totalTokens }
        case .speed: return base.sorted { ($0.outputTokensPerSecond ?? 0) > ($1.outputTokensPerSecond ?? 0) }
        case .duration: return base.sorted { $0.activeDurationSeconds > $1.activeDurationSeconds }
        }
    }

    private var selectedSession: SessionRecord? {
        let list = filteredSessions
        if let sid = selectedSessionId, let hit = list.first(where: { $0.id == sid }) {
            return hit
        }
        return list.first
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            summaryHeaderRow
            filterControlsRow

            if model.sessionsLoading && model.sessionRecords.isEmpty {
                VStack(spacing: 10) {
                    ProgressView()
                    Text("正在流式索引本地 Codex 会话（响应时间 / Token 速度 / 技能 / MCP）…")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if filteredSessions.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "text.bubble")
                        .font(.system(size: 28, weight: .light))
                        .foregroundStyle(.tertiary)
                    Text(searchText.isEmpty ? "暂无可展示的会话记录" : "未搜索到包含「\(searchText)」的会话")
                        .font(.system(size: 13, weight: .semibold))
                    if !searchText.isEmpty || projectFilter != "全部项目" {
                        Button("重置筛选") { searchText = ""; projectFilter = "全部项目" }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                HStack(alignment: .top, spacing: 18) {
                    sessionListColumn
                        .frame(width: 326)
                    if let cur = selectedSession {
                        sessionDetailColumn(cur)
                            .frame(minWidth: 0, maxWidth: .infinity)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .padding(.horizontal, 26)
        .padding(.top, 16)
        .padding(.bottom, 16)
        .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onAppear {
            model.refreshSessionRecords()
            if let cur = selectedSession { loadTranscriptFor(cur) }
        }
    }

    private var summaryHeaderRow: some View {
        let list = filteredSessions
        let firstResponses = list.compactMap(\.avgFirstResponseSeconds)
        let avgFirst = firstResponses.isEmpty ? nil : (firstResponses.reduce(0, +) / Double(firstResponses.count))
        let speeds = list.compactMap(\.outputTokensPerSecond)
        let avgSpeed = speeds.isEmpty ? nil : (speeds.reduce(0, +) / Double(speeds.count))
        let totalSkills = list.reduce(0) { $0 + $1.skills.values.reduce(0, +) }
        let totalMcp = list.reduce(0) { $0 + $1.mcpServers.values.reduce(0, +) }

        return HStack(spacing: 14) {
            miniStatTile(title: "匹配会话", value: "\(list.count) 条", index: 0)
            miniStatTile(title: "平均首响", value: avgFirst.map(SessionHistoryService.formatDuration) ?? "--", index: 1)
            miniStatTile(title: "平均输出速度", value: SessionHistoryService.formatSpeed(avgSpeed), index: 2)
            miniStatTile(title: "技能 / MCP 调用", value: "\(totalSkills) 技能 · \(totalMcp) MCP", index: 3)
        }
    }

    private func miniStatTile(title: String, value: String, index: Int) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(CodexPalette.mutedText(colorScheme))
                .lineLimit(1)
            Text(value)
                .font(.system(size: 20, weight: .bold, design: .monospaced))
                .monospacedDigit()
                .lumoNumericRoll()
                .foregroundStyle(CodexPalette.primaryInk(colorScheme))
                .lineLimit(1)
                .minimumScaleFactor(0.76)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
        .surfaceCard(cornerRadius: 14)
        .lumoStagger(index: index)
    }

    private var filterControlsRow: some View {
        HStack(spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(CodexPalette.mutedText(colorScheme))
                if snapshotMode {
                    Text("全文检索提示词、项目、技能名或 MCP…")
                        .font(.system(size: 11.5))
                        .foregroundStyle(CodexPalette.subtleText(colorScheme))
                        .lineLimit(1)
                    Spacer(minLength: 0)
                } else {
                    TextField("全文检索提示词、项目、技能名或 MCP…", text: $searchText)
                        .textFieldStyle(.plain)
                        .font(.system(size: 11.5))
                    if !searchText.isEmpty {
                        Button(action: { searchText = "" }) {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 11))
                                .foregroundStyle(CodexPalette.subtleText(colorScheme))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .frame(minWidth: 160, maxWidth: .infinity)
            .background(
                Capsule()
                    .fill(CodexPalette.insetBg(colorScheme))
                    .overlay(Capsule().strokeBorder(CodexPalette.border(colorScheme), lineWidth: 0.75))
            )

            if !snapshotMode {
                Menu {
                    ForEach(allProjects, id: \.self) { proj in
                        Button(proj) { projectFilter = proj }
                    }
                } label: {
                    HStack(spacing: 5) {
                        Text(projectFilter)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(CodexPalette.primaryInk(colorScheme))
                            .lineLimit(1)
                        Image(systemName: "chevron.down")
                            .font(.system(size: 8.5, weight: .semibold))
                            .foregroundStyle(CodexPalette.mutedText(colorScheme))
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6.5)
                    .background(
                        Capsule()
                            .fill(CodexPalette.cardBg(colorScheme))
                            .overlay(Capsule().strokeBorder(CodexPalette.border(colorScheme), lineWidth: 0.85))
                    )
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
            }

            Button(action: { showSubagents.toggle() }) {
                HStack(spacing: 5) {
                    Circle()
                        .fill(showSubagents ? CodexPalette.emerald(colorScheme) : CodexPalette.subtleText(colorScheme))
                        .frame(width: 6, height: 6)
                    Text(showSubagents ? "含子审核" : "隐藏审核")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(CodexPalette.primaryInk(colorScheme))
                        .lineLimit(1)
                }
                .padding(.horizontal, 11)
                .padding(.vertical, 6.5)
                .background(
                    Capsule()
                        .fill(CodexPalette.cardBg(colorScheme))
                        .overlay(Capsule().strokeBorder(CodexPalette.border(colorScheme), lineWidth: 0.85))
                )
            }
            .buttonStyle(.plain)
            .fixedSize()
            .help("切换是否显示 Guardian 自动审核等子任务线程")

            HStack(spacing: 2) {
                ForEach(SessionSortOption.allCases, id: \.self) { opt in
                    let sel = sortOption == opt
                    Button(action: { sortOption = opt }) {
                        Text(opt.rawValue)
                            .font(.system(size: 10.5, weight: sel ? .semibold : .medium))
                            .lineLimit(1)
                            .fixedSize()
                            .foregroundStyle(sel ? onAccent : CodexPalette.mutedText(colorScheme))
                            .padding(.horizontal, 9.5)
                            .padding(.vertical, 4.5)
                            .background(Capsule().fill(sel ? accent : Color.clear))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(2.5)
            .background(Capsule().fill(CodexPalette.insetBg(colorScheme)))
            .fixedSize()
        }
    }

    private var sessionListColumn: some View {
        let items = Array(filteredSessions.prefix(snapshotMode ? 6 : 120))
        return Group {
            if snapshotMode {
                VStack(spacing: 7) {
                    ForEach(items) { s in sessionListRow(s) }
                }
                .frame(maxHeight: .infinity, alignment: .top)
            } else {
                ScrollView(.vertical, showsIndicators: true) {
                    LazyVStack(spacing: 7) {
                        ForEach(items) { s in sessionListRow(s) }
                    }
                    .padding(.trailing, 4)
                }
            }
        }
    }

    private func sessionListRow(_ s: SessionRecord) -> some View {
        let isSelected = selectedSession?.id == s.id
        return Button(action: {
            selectedSessionId = s.id
            loadTranscriptFor(s)
        }) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Text(s.title)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(CodexPalette.primaryInk(colorScheme))
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Text(TokenStatsService.formatUSD(s.estimatedCostUSD))
                        .font(.system(size: 12.5, weight: .bold, design: .monospaced))
                        .monospacedDigit()
                        .foregroundStyle(CodexPalette.primaryInk(colorScheme))
                }

                HStack(spacing: 6) {
                    Text(s.projectName)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(CodexPalette.primaryInk(colorScheme))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(CodexPalette.insetBg(colorScheme)))
                        .lineLimit(1)
                    Text(s.model)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(CodexPalette.mutedText(colorScheme))
                        .lineLimit(1)
                    Spacer(minLength: 2)
                    if !s.skills.isEmpty || !s.mcpServers.isEmpty {
                        Text("技能 \(s.skills.count) · MCP \(s.mcpServers.count)")
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(CodexPalette.mutedText(colorScheme))
                            .lineLimit(1)
                    }
                }

                Divider().overlay(CodexPalette.border(colorScheme))

                HStack(spacing: 6) {
                    Text(TokenStatsService.formatTokens(s.totalTokens))
                        .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                        .monospacedDigit()
                        .foregroundStyle(CodexPalette.mutedText(colorScheme))
                    if let fr = s.avgFirstResponseSeconds {
                        Text("· 首响 \(SessionHistoryService.formatDuration(fr))")
                            .font(.system(size: 10.5, design: .monospaced))
                            .monospacedDigit()
                            .foregroundStyle(CodexPalette.mutedText(colorScheme))
                    }
                    if let spd = s.outputTokensPerSecond {
                        Text("· \(SessionHistoryService.formatSpeed(spd))")
                            .font(.system(size: 10.5, design: .monospaced))
                            .monospacedDigit()
                            .foregroundStyle(CodexPalette.mutedText(colorScheme))
                    }
                    Spacer(minLength: 0)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .surfaceCard(cornerRadius: 14, highlighted: isSelected)
        }
        .buttonStyle(.plain)
    }

    private func sessionDetailColumn(_ s: SessionRecord) -> some View {
        let acct = model.accountDisplayInfo(for: s.accountKey)
        return Group {
            if snapshotMode {
                sessionDetailInner(s, acctName: acct.name)
            } else {
                ScrollView(.vertical, showsIndicators: true) {
                    sessionDetailInner(s, acctName: acct.name)
                        .padding(.trailing, 4)
                }
            }
        }
    }

    private func sessionDetailInner(_ s: SessionRecord, acctName: String) -> some View {
        // 单张完整统一的纯白/炭黑发丝线详情主卡（内部子格全部无框浅灰，彻底告别“框套框”拥挤感！）
        VStack(alignment: .leading, spacing: 18) {
            // 顶部标题 + 胶囊导出按钮 + 全宽元信息胶囊
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .center, spacing: 10) {
                    Text(s.title)
                        .font(.system(size: 17, weight: .bold))
                        .foregroundStyle(CodexPalette.primaryInk(colorScheme))
                        .lineLimit(2)
                        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)

                    HStack(spacing: 8) {
                        Button(action: { copyMarkdown(for: s, accountName: acctName) }) {
                            Text("复制 MD")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(CodexPalette.primaryInk(colorScheme))
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .background(
                                    Capsule()
                                        .fill(CodexPalette.cardBg(colorScheme))
                                        .overlay(Capsule().strokeBorder(CodexPalette.border(colorScheme), lineWidth: 0.9))
                                )
                        }
                        .buttonStyle(.plain)

                        Button(action: { exportMarkdownFile(for: s, accountName: acctName) }) {
                            Text("导出复盘")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(onAccent)
                                .padding(.horizontal, 13)
                                .padding(.vertical, 6)
                                .background(Capsule().fill(accent))
                        }
                        .buttonStyle(.plain)
                    }
                    .fixedSize()
                }

                HStack(spacing: 6) {
                    Text(s.projectName)
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(onAccent)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 3.5)
                        .background(Capsule().fill(accent))
                        .lineLimit(1)
                    metaNeutralChip(acctName)
                    metaNeutralChip(s.model, mono: true)
                    if !s.originator.isEmpty {
                        metaNeutralChip(s.originator)
                    }
                    Spacer(minLength: 0)
                }

                if let banner = exportBanner {
                    Text(banner)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(CodexPalette.emerald(colorScheme))
                }
            }

            // 6 枚无框浅灰子格（3×2 网格，零多余描边）
            VStack(spacing: 10) {
                HStack(spacing: 10) {
                    detailMetricBox(
                        title: "响应时间",
                        value: s.avgFirstResponseSeconds.map(SessionHistoryService.formatDuration) ?? "--",
                        sub: s.minFirstResponseSeconds.map { "最快 \(SessionHistoryService.formatDuration($0)) · \(s.turnCount) 轮" } ?? "共 \(s.turnCount) 轮"
                    )
                    detailMetricBox(
                        title: "单轮平均耗时",
                        value: s.avgTurnDurationSeconds.map(SessionHistoryService.formatDuration) ?? "--",
                        sub: s.maxTurnDurationSeconds.map { "最长 \(SessionHistoryService.formatDuration($0))" } ?? "含工具等待"
                    )
                    detailMetricBox(
                        title: "持续时间",
                        value: SessionHistoryService.formatDuration(s.activeDurationSeconds),
                        sub: "总跨度 \(SessionHistoryService.formatDuration(s.wallDurationSeconds))"
                    )
                }
                HStack(spacing: 10) {
                    detailMetricBox(
                        title: "Token 速度",
                        value: SessionHistoryService.formatSpeed(s.outputTokensPerSecond),
                        sub: "吞吐 \(SessionHistoryService.formatSpeed(s.totalTokensPerSecond))"
                    )
                    detailMetricBox(
                        title: "Token 消耗",
                        value: TokenStatsService.formatTokens(s.totalTokens),
                        sub: "输出 \(TokenStatsService.formatTokens(s.outputTokens)) · 缓存 \(s.cacheHitRate.map { "\($0)%" } ?? "--")"
                    )
                    detailMetricBox(
                        title: "API 折算价值",
                        value: TokenStatsService.formatUSD(s.estimatedCostUSD),
                        sub: "\(TokenStatsService.formatCNY(s.estimatedCostUSD)) · 省 \(TokenStatsService.formatUSD(s.cacheSavedUSD))"
                    )
                }
            }

            // 合并式「调用技能 / MCP 与工具」分段 Tab（官方 Codex 技能紫克制微点缀）
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 2) {
                    Button(action: { detailToolTab = 0 }) {
                        Text("调用技能 (\(s.sortedSkills.count))")
                            .font(.system(size: 11, weight: detailToolTab == 0 ? .semibold : .medium))
                            .foregroundStyle(detailToolTab == 0 ? onAccent : CodexPalette.mutedText(colorScheme))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 5)
                            .background(Capsule().fill(detailToolTab == 0 ? accent : Color.clear))
                    }
                    .buttonStyle(.plain)

                    Button(action: { detailToolTab = 1 }) {
                        Text("MCP 与工具 (\(s.totalToolCallCount))")
                            .font(.system(size: 11, weight: detailToolTab == 1 ? .semibold : .medium))
                            .foregroundStyle(detailToolTab == 1 ? onAccent : CodexPalette.mutedText(colorScheme))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 5)
                            .background(Capsule().fill(detailToolTab == 1 ? accent : Color.clear))
                    }
                    .buttonStyle(.plain)
                }
                .padding(3)
                .background(Capsule().fill(CodexPalette.insetBg(colorScheme)))

                if detailToolTab == 0 {
                    if s.sortedSkills.isEmpty {
                        Text("本会话未显式加载 SKILL.md")
                            .font(.system(size: 11))
                            .foregroundStyle(CodexPalette.subtleText(colorScheme))
                    } else {
                        FlowTagsWrap(
                            items: s.sortedSkills.map { "• \($0.name) ×\($0.count)" },
                            color: CodexPalette.skillViolet(colorScheme),
                            bgColor: CodexPalette.skillVioletBg(colorScheme)
                        )
                    }
                } else {
                    if s.sortedMcpServers.isEmpty && s.sortedToolCalls.isEmpty {
                        Text("无 MCP 与工具调用记录")
                            .font(.system(size: 11))
                            .foregroundStyle(CodexPalette.subtleText(colorScheme))
                    } else {
                        let mcpItems = s.sortedMcpServers.map { "MCP:\($0.name) ×\($0.count)" }
                        let toolItems = s.sortedToolCalls.prefix(10).map { "\($0.name) ×\($0.count)" }
                        FlowTagsWrap(
                            items: mcpItems + toolItems,
                            color: CodexPalette.primaryInk(colorScheme),
                            bgColor: CodexPalette.insetBg(colorScheme)
                        )
                    }
                }
            }

            // 对话内容预览（极简浅灰内嵌框）
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("对话内容预览")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(CodexPalette.primaryInk(colorScheme))
                    Spacer()
                    Text("日志体积 \(CodexCleanerService.formatBytes(s.fileSizeBytes))")
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(CodexPalette.subtleText(colorScheme))
                }

                VStack(alignment: .leading, spacing: 10) {
                    if transcriptLoading {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.small)
                            Text("正在流式提取对话内容…")
                                .font(.system(size: 11))
                                .foregroundStyle(CodexPalette.mutedText(colorScheme))
                        }
                    } else if transcript.isEmpty {
                        Text(s.firstUserPrompt.isEmpty ? "暂无可预览的文本对话（可能是纯工具或系统审核线程）" : s.firstUserPrompt)
                            .font(.system(size: 11.5))
                            .foregroundStyle(CodexPalette.mutedText(colorScheme))
                    } else {
                        ForEach(Array(transcript.prefix(snapshotMode ? 4 : 20))) { msg in
                            let isUser = msg.role == "user"
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 6) {
                                    Text(isUser ? "开发者指令" : "Codex 响应摘要")
                                        .font(.system(size: 10.5, weight: .semibold))
                                        .foregroundStyle(isUser ? CodexPalette.primaryInk(colorScheme) : CodexPalette.mutedText(colorScheme))
                                    if let ts = msg.timestamp {
                                        Text(AppFormat.time(Date(timeIntervalSince1970: ts)))
                                            .font(.system(size: 9.5, design: .monospaced))
                                            .foregroundStyle(CodexPalette.subtleText(colorScheme))
                                    }
                                }
                                Text(msg.text)
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(CodexPalette.primaryInk(colorScheme).opacity(0.88))
                                    .lineLimit(snapshotMode ? 3 : 8)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            if msg.id != transcript.prefix(snapshotMode ? 4 : 20).last?.id {
                                Divider().overlay(CodexPalette.border(colorScheme))
                            }
                        }
                    }
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(CodexPalette.insetBg(colorScheme))
                )
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .surfaceCard(cornerRadius: 16)
    }

    private func metaNeutralChip(_ text: String, mono: Bool = false) -> some View {
        Text(text)
            .font(.system(size: 10.5, weight: .medium, design: mono ? .monospaced : .default))
            .foregroundStyle(CodexPalette.mutedText(colorScheme))
            .lineLimit(1)
            .padding(.horizontal, 9)
            .padding(.vertical, 3.5)
            .background(Capsule().fill(CodexPalette.insetBg(colorScheme)))
    }

    private func detailMetricBox(title: String, value: String, sub: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(CodexPalette.mutedText(colorScheme))
                .lineLimit(1)
            Text(value)
                .font(.system(size: 18, weight: .bold, design: .monospaced))
                .monospacedDigit()
                .lumoNumericRoll()
                .foregroundStyle(CodexPalette.primaryInk(colorScheme))
                .lineLimit(1)
                .minimumScaleFactor(0.75)
            Text(sub)
                .font(.system(size: 9.5, design: .monospaced))
                .foregroundStyle(CodexPalette.subtleText(colorScheme))
                .lineLimit(1)
                .minimumScaleFactor(0.78)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(CodexPalette.insetBg(colorScheme))
        )
    }

    private func loadTranscriptFor(_ s: SessionRecord) {
        exportBanner = nil
        if snapshotMode {
            transcript = SessionHistoryService.loadTranscript(filePath: s.filePath, maxMessages: 6)
            return
        }
        transcriptLoading = true
        let fp = s.filePath
        DispatchQueue.global(qos: .userInitiated).async {
            let msgs = SessionHistoryService.loadTranscript(filePath: fp, maxMessages: 50)
            DispatchQueue.main.async {
                if selectedSession?.filePath == fp {
                    transcript = msgs
                    transcriptLoading = false
                }
            }
        }
    }

    private func copyMarkdown(for s: SessionRecord, accountName: String) {
        let msgs = transcript.isEmpty ? SessionHistoryService.loadTranscript(filePath: s.filePath, maxMessages: 80) : transcript
        let md = SessionHistoryService.buildMarkdownReport(session: s, accountDisplayName: accountName, messages: msgs)
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(md, forType: .string)
        exportBanner = "已复制完整 Markdown 复盘文档到剪贴板"
    }

    private func exportMarkdownFile(for s: SessionRecord, accountName: String) {
        let msgs = transcript.isEmpty ? SessionHistoryService.loadTranscript(filePath: s.filePath, maxMessages: 100) : transcript
        let md = SessionHistoryService.buildMarkdownReport(session: s, accountDisplayName: accountName, messages: msgs)
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.plainText]
        let safeName = s.title.replacingOccurrences(of: "/", with: "-").prefix(40)
        panel.nameFieldStringValue = "codex-session-\(safeName).md"
        if panel.runModal() == .OK, let url = panel.url {
            do {
                try md.write(to: url, atomically: true, encoding: .utf8)
                exportBanner = "已导出复盘文档至 \(url.lastPathComponent)"
            } catch {
                exportBanner = "导出失败：\(error.localizedDescription)"
            }
        }
    }
}

/// 轻量换行标签容器（兼容 macOS 13+，无外部依赖）
private struct FlowTagsWrap: View {
    let items: [String]
    let color: Color
    var bgColor: Color? = nil

    var body: some View {
        let cols = [GridItem(.adaptive(minimum: 110, maximum: 220), spacing: 6, alignment: .leading)]
        LazyVGrid(columns: cols, alignment: .leading, spacing: 6) {
            ForEach(items, id: \.self) { label in
                Text(label)
                    .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(color)
                    .lineLimit(1)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(Capsule().fill(bgColor ?? color.opacity(0.12)))
            }
        }
    }
}

// MARK: - 2. 空间清理（磁盘瘦身与安全垃圾清理）

private struct ToolkitTheme {
    let skin: SkinPackage
    let scheme: ColorScheme
    var native: Bool { skin.id == "classic" }
    var ink: Color { native ? CodexPalette.primaryInk(scheme) : .primary }
    var muted: Color { native ? CodexPalette.mutedText(scheme) : .secondary }
    var accent: Color { native ? ink : skin.accentColor }
    var onAccent: Color { native ? CodexPalette.onPrimary(scheme) : .white }
    var inset: Color { native ? CodexPalette.insetBg(scheme) : Color.primary.opacity(0.055) }
    var border: Color { native ? CodexPalette.border(scheme) : Color.primary.opacity(0.12) }
}

private extension View {
    @ViewBuilder func toolkitCard(_ theme: ToolkitTheme, selected: Bool = false, inset: Bool = false) -> some View {
        if theme.native {
            let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
            self.foregroundStyle(theme.ink)
                .background(inset ? theme.inset : CodexPalette.cardBg(theme.scheme), in: shape)
                .overlay(shape.strokeBorder(selected ? theme.ink.opacity(0.4) : theme.border))
        } else {
            self.surfaceCard(cornerRadius: 16, highlighted: selected, tint: theme.accent)
        }
    }
}

private struct ToolkitButton: ButtonStyle {
    let theme: ToolkitTheme
    var filled = false
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(filled ? theme.onAccent : theme.ink)
            .padding(.horizontal, 13).frame(minHeight: 30)
            .background(filled ? theme.accent : Color.clear, in: Capsule())
            .overlay(Capsule().strokeBorder(filled ? Color.clear : theme.border))
            .contentShape(Capsule())
            .opacity(enabled ? (configuration.isPressed ? 0.65 : 1) : 0.45)
    }
}

struct DiskCleanerPaneView: View {
    @ObservedObject var model: AppModel
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.lumoSnapshotMode) private var snapshotMode

    @State private var selectedCategories: Set<CodexCleanCategoryID> = Set(
        CodexCleanCategoryID.allCases.filter(\.defaultSelected)
    )

    private var theme: ToolkitTheme { ToolkitTheme(skin: model.activeSkin, scheme: colorScheme) }
    private let retentionOptions: [(days: Int, label: String)] = [
        (7, "7 天前"),
        (14, "14 天前"),
        (30, "30 天前"),
        (0, "全部可清")
    ]

    var body: some View {
        Group {
            if snapshotMode {
                cleanerContent.padding(16)
            } else {
                ScrollView(.vertical, showsIndicators: true) {
                    cleanerContent.padding(16)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onAppear {
            if model.diskScanSummary == nil { model.scanDiskSpace() }
        }
    }

    private var cleanerContent: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 16) {
                overview
                protection
            }
            if let status = model.diskActionStatus { Text(status).foregroundStyle(theme.muted) }
            if let scan = model.diskScanSummary {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 14), count: 4), spacing: 14) {
                    ForEach(scan.categories) { item in
                        cleanerCategoryRow(item, total: scan.totalReclaimableBytes)
                    }
                }
            }
        }
    }

    private var overview: some View {
        let scan = model.diskScanSummary
        let categories: [CodexCleanCategory] = scan?.categories ?? []
        let targets = categories.filter { selectedCategories.contains($0.category) && $0.reclaimableBytes > 0 }
        let total = targets.reduce(Int64(0)) { $0 + $1.reclaimableBytes }
        return HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 7) {
                Text("可安全释放空间").foregroundStyle(theme.muted)
                Text(scan.map { CodexCleanerService.formatBytes($0.totalReclaimableBytes) } ?? "—")
                    .font(.system(size: 30, weight: .semibold)).monospacedDigit()
                Text("已选 \(targets.count) 类 · 约释放 \(CodexCleanerService.formatBytes(total))")
                Text("清理将永久删除所选文件，无法撤回。")
                    .foregroundStyle(theme.muted).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            VStack(spacing: 8) {
                Button(model.diskCleaning ? "清理中…" : "一键安全清理") {
                    confirmAndClean(targets, totalBytes: total)
                }
                .buttonStyle(ToolkitButton(theme: theme, filled: true))
                .disabled(targets.isEmpty)
                Button(model.diskScanning ? "扫描中…" : "重新扫描") { model.scanDiskSpace() }
                    .buttonStyle(ToolkitButton(theme: theme))
                Menu(retentionOptions.first { $0.days == model.diskRetentionDays }?.label ?? "保留期") {
                    ForEach(retentionOptions, id: \.days) { option in
                        Button(option.label) { model.scanDiskSpace(retentionDays: option.days) }
                    }
                }.frame(width: 100).help("选择清理范围并重新扫描")
            }.fixedSize().disabled(model.diskScanning || model.diskCleaning)
        }
        .font(.system(size: 12))
        .padding(16).frame(maxWidth: .infinity, minHeight: 154)
        .toolkitCard(theme)
    }

    private var protection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("清理保护清单", systemImage: "lock.shield").font(.headline)
            Text("保留以下凭据、配置和应用，跳过最近 10 分钟活跃的文件。")
                .font(.system(size: 12)).foregroundStyle(theme.muted)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 4), spacing: 6) {
                ForEach(["auth.json", "accounts/", "config.toml", "AGENTS.md", "skills/", "plugins/", "*.sqlite", "*.app"], id: \.self) { name in
                    Text(name).font(.system(size: 11, design: .monospaced)).lineLimit(1).minimumScaleFactor(0.8)
                        .padding(.vertical, 4).frame(maxWidth: .infinity)
                        .background(CodexPalette.cardBg(colorScheme).opacity(0.82), in: Capsule())
                }
            }
        }
        .padding(16).frame(maxWidth: .infinity, minHeight: 154, alignment: .leading)
        .toolkitCard(theme, inset: true)
    }

    private func cleanerCategoryRow(_ item: CodexCleanCategory, total: Int64) -> some View {
        let selected = selectedCategories.contains(item.category)
        let ratio = Double(item.reclaimableBytes) / Double(max(1, total))
        return VStack(alignment: .leading, spacing: 10) {
            Button {
                if selected { selectedCategories.remove(item.category) }
                else { selectedCategories.insert(item.category) }
            } label: {
                HStack(alignment: .top, spacing: 4) {
                    Text(item.category.title).font(.system(size: 13, weight: .semibold))
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Image(systemName: selected ? "checkmark.square.fill" : "square")
                        .font(.system(size: 16)).foregroundStyle(selected ? theme.accent : theme.muted)
                }.frame(minHeight: 32, alignment: .top).contentShape(Rectangle())
            }
            .buttonStyle(.plain).accessibilityValue(selected ? "已选择" : "未选择")
            .disabled(model.diskCleaning || model.diskScanning)
            HStack {
                Text(CodexCleanerService.formatBytes(item.reclaimableBytes)).bold()
                Spacer(minLength: 2)
                Text(ratio, format: .percent.precision(.fractionLength(1))).foregroundStyle(theme.muted)
            }.font(.system(size: 12, design: .monospaced)).lineLimit(1).minimumScaleFactor(0.8)
            GeometryReader { geo in
                Capsule().fill(theme.inset)
                    .overlay(alignment: .leading) { Capsule().fill(theme.accent).frame(width: geo.size.width * ratio) }
            }.frame(height: 5)
            Text(item.category.subtitle).foregroundStyle(theme.muted)
                .fixedSize(horizontal: false, vertical: true).frame(minHeight: 44, alignment: .topLeading)
            Spacer(minLength: 0)
            Divider()
            HStack {
                Text("\(item.reclaimableItems) 项").foregroundStyle(theme.muted)
                Spacer(minLength: 2)
                if let path = item.reclaimablePaths.first {
                    Button("Finder 查看") {
                        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
                    }.buttonStyle(.link).tint(theme.accent).help("定位首个可清理项目：\(path)")
                }
            }
        }
        .font(.system(size: 11.5)).padding(14)
        .frame(maxWidth: .infinity, minHeight: 192, alignment: .topLeading)
        .toolkitCard(theme, selected: selected)
        .help("总占用 \(CodexCleanerService.formatBytes(item.totalBytes)) · 共 \(item.totalItems) 项")
    }

    private func confirmAndClean(_ targets: [CodexCleanCategory], totalBytes: Int64) {
        let names = targets.map(\.category.title).joined(separator: "、")
        let alert = NSAlert()
        alert.messageText = "确认释放 \(CodexCleanerService.formatBytes(totalBytes)) 磁盘空间？"
        alert.informativeText = "将永久删除以下分类中超过保留期的文件，无法撤回：\n\(names)\n\n账号令牌（auth.json）、config.toml、AGENTS.md、技能插件与活跃会话均受保护，不会被修改。"
        alert.alertStyle = .warning
        alert.addButton(withTitle: "确认清理")
        alert.addButton(withTitle: "取消")
        if alert.runModal() == .alertFirstButtonReturn {
            model.cleanDiskCategories(targets)
        }
    }
}

// MARK: - 3. 配置中心（MCP 开关 / 默认模型与思考深度 / AGENTS.md 编辑器）

struct ConfigCenterPaneView: View {
    @ObservedObject var model: AppModel
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.lumoSnapshotMode) private var snapshotMode

    @State private var draftModel: String = ""
    @State private var draftEffort: String = "high"
    @State private var draftAgents: String = ""
    @State private var didSyncDraft = false

    private var theme: ToolkitTheme { ToolkitTheme(skin: model.activeSkin, scheme: colorScheme) }
    @State private var editingAgents = false

    var body: some View {
        Group {
            if snapshotMode {
                configContent.padding(16)
            } else {
                ScrollView(.vertical, showsIndicators: true) {
                    configContent.padding(16)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onAppear {
            let snap = model.configSnapshot ?? CodexConfigService.loadSnapshot()
            model.configSnapshot = snap
            if !didSyncDraft {
                draftModel = snap.model
                draftEffort = snap.reasoningEffort.isEmpty ? "high" : snap.reasoningEffort
                draftAgents = snap.agentsContent
                didSyncDraft = true
            }
        }
    }

    private var configContent: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 8) {
                Button("config.toml 常用配置") { editingAgents = false }
                    .buttonStyle(ToolkitButton(theme: theme, filled: !editingAgents))
                Button("AGENTS.md 全局指令") { editingAgents = true }
                    .buttonStyle(ToolkitButton(theme: theme, filled: editingAgents))
                Spacer(minLength: 4)
                Text("自动备份 .codexdeck.bak").font(.system(size: 11)).foregroundStyle(theme.muted)
                Button("撤销修改") {
                    guard let snap = model.configSnapshot else { return }
                    if editingAgents { draftAgents = snap.agentsContent }
                    else {
                        draftModel = snap.model
                        draftEffort = snap.reasoningEffort.isEmpty ? "high" : snap.reasoningEffort
                    }
                }.buttonStyle(ToolkitButton(theme: theme)).disabled(model.configSnapshot == nil)
                Button("保存修改") {
                    if editingAgents { model.saveAgentsMarkdown(draftAgents) }
                    else { model.saveCoreModelConfig(model: draftModel, reasoningEffort: draftEffort) }
                }.buttonStyle(ToolkitButton(theme: theme, filled: true))
            }
            if let status = model.configActionStatus { Text(status).foregroundStyle(theme.muted) }
            if editingAgents { agentsEditor }
            else {
                HStack(alignment: .top, spacing: 18) {
                    coreSettings
                    serversPanel
                }
            }
        }
    }

    private var coreSettings: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("核心运行参数").font(.system(size: 16, weight: .semibold))
                Spacer()
                Text("TOML").font(.system(size: 11, design: .monospaced)).foregroundStyle(theme.muted)
            }
            Text("修改后同步作用于 Codex Desktop 与 CLI").foregroundStyle(theme.muted)
            Divider()
            parameterLabel("默认模型", key: "model")
            if snapshotMode {
                Text(draftModel.isEmpty ? model.configSnapshot?.model ?? "—" : draftModel)
            } else {
                TextField("输入模型名称", text: $draftModel).textFieldStyle(.plain)
                    .font(.system(size: 13, design: .monospaced)).padding(10)
                    .background(theme.inset, in: RoundedRectangle(cornerRadius: 9))
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 110), spacing: 6)], spacing: 6) {
                ForEach(CodexConfigService.commonModels, id: \.self) { value in
                    Button { draftModel = value } label: {
                        Text(value).lineLimit(1).minimumScaleFactor(0.8).frame(maxWidth: .infinity)
                    }.buttonStyle(ToolkitButton(theme: theme, filled: draftModel == value))
                }
            }
            Divider()
            parameterLabel("推理深度", key: "model_reasoning_effort")
            HStack(spacing: 3) {
                ForEach(CodexConfigService.reasoningEffortOptions, id: \.value) { opt in
                    Button { draftEffort = opt.value } label: {
                        Text(opt.value).lineLimit(1).minimumScaleFactor(0.8).frame(maxWidth: .infinity)
                    }.buttonStyle(ToolkitButton(theme: theme, filled: draftEffort.lowercased() == opt.value))
                        .help(opt.label)
                }
            }
            if let provider = model.configSnapshot?.modelProvider, !provider.isEmpty {
                Divider()
                parameterLabel("模型提供方", key: provider)
            }
            Spacer(minLength: 0)
        }
        .font(.system(size: 12)).padding(20)
        .frame(maxWidth: .infinity, minHeight: 430, alignment: .topLeading).toolkitCard(theme)
    }

    private func parameterLabel(_ title: String, key: String) -> some View {
        HStack {
            Text(title).font(.system(size: 13, weight: .medium))
            Spacer()
            Text(key).font(.system(size: 11, design: .monospaced)).foregroundStyle(theme.muted)
        }
    }

    private var serversPanel: some View {
        let servers = model.configSnapshot?.mcpServers ?? []
        return VStack(alignment: .leading, spacing: 16) {
            Text("MCP 服务器管理").font(.system(size: 16, weight: .semibold))
            Text("共 \(servers.count) 个服务 · \(servers.filter(\.enabled).count) 个已启用").foregroundStyle(theme.muted)
            Divider()
            if servers.isEmpty { Text("未检测到 MCP 服务器配置").foregroundStyle(theme.muted) }
            ForEach(servers) { srv in
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(srv.name).font(.system(size: 13, weight: .medium)).lineLimit(1)
                            Text(srv.transport).font(.system(size: 10, design: .monospaced))
                                .padding(.horizontal, 7).padding(.vertical, 3).background(theme.inset, in: Capsule())
                        }
                        Text(srv.target).font(.system(size: 11, design: .monospaced)).foregroundStyle(theme.muted)
                            .lineLimit(1).truncationMode(.middle)
                    }
                    Spacer(minLength: 0)
                    if snapshotMode {
                        Capsule().fill(srv.enabled ? theme.accent : theme.inset).frame(width: 32, height: 18)
                            .overlay(alignment: srv.enabled ? .trailing : .leading) {
                                Circle().fill(srv.enabled ? theme.onAccent : theme.muted).padding(2)
                            }
                    } else {
                        Toggle(srv.name, isOn: Binding(
                            get: { srv.enabled }, set: { model.setMcpServerEnabled(srv.name, enabled: $0) }
                        )).labelsHidden().toggleStyle(.switch).tint(theme.accent).controlSize(.small)
                    }
                }
                Divider()
            }
            Spacer(minLength: 0)
            Text("开关即时保存至 config.toml · [mcp_servers]").foregroundStyle(theme.muted)
        }
        .font(.system(size: 12)).padding(20)
        .frame(maxWidth: .infinity, minHeight: 430, alignment: .topLeading).toolkitCard(theme)
    }

    private var agentsEditor: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("全局 AGENTS.md 规则 · \(draftAgents.count) 字符 · 约 \(draftAgents.count / 3) tokens").font(.headline)
            HStack(spacing: 6) {
                Text("追加模板")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.secondary)
                ForEach(CodexConfigService.agentsPresets) { preset in
                    Button("+ \(preset.title)") {
                        if !draftAgents.contains(preset.snippet.trimmingCharacters(in: .whitespacesAndNewlines)) {
                            draftAgents += preset.snippet
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    .help(preset.subtitle)
                }
            }

            if snapshotMode {
                Text(draftAgents.isEmpty ? "（当前全局 AGENTS.md 为空）" : String(draftAgents.prefix(420)))
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(.primary.opacity(0.85))
                    .padding(9)
                    .frame(maxWidth: .infinity, minHeight: 90, alignment: .topLeading)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.04)))
            } else {
                TextEditor(text: $draftAgents)
                    .font(.system(size: 11.5, design: .monospaced))
                    .frame(minHeight: 350)
                    .padding(4)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.04)))
                    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.6))
            }
        }
        .padding(20).toolkitCard(theme)
    }
}

// MARK: - 4. 系统体检（进程 / 残留锁 / 账号错位 / Worktree 一键急救）

struct HealthCheckPaneView: View {
    @ObservedObject var model: AppModel
    @Environment(\.colorScheme) private var colorScheme
    var onNavigate: (DashboardViewMode) -> Void
    @Environment(\.lumoSnapshotMode) private var snapshotMode

    private var theme: ToolkitTheme { ToolkitTheme(skin: model.activeSkin, scheme: colorScheme) }
    var body: some View {
        Group {
            if snapshotMode {
                healthContent.padding(16)
            } else {
                ScrollView(.vertical, showsIndicators: true) {
                    healthContent.padding(16)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onAppear {
            if model.healthReport == nil { model.runHealthCheck() }
        }
    }

    @State private var exportError: String?

    private var healthContent: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let report = model.healthReport {
                healthOverview(report)
                if let status = model.healthActionStatus { Text(status).foregroundStyle(theme.muted) }
                if let exportError { Text(exportError).foregroundStyle(CodexPalette.crimson(colorScheme)) }
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 16), count: 3), spacing: 16) {
                    ForEach(report.items) { item in healthItemRow(item) }
                }
            } else {
                ProgressView("正在检查本地运行环境…").frame(maxWidth: .infinity, minHeight: 220)
            }
        }
    }

    private func healthOverview(_ report: CodexHealthReport) -> some View {
        HStack(spacing: 18) {
            ZStack {
                Circle().stroke(theme.inset, lineWidth: 6)
                Circle().trim(from: 0, to: CGFloat(report.score) / 100)
                    .stroke(theme.accent, style: StrokeStyle(lineWidth: 6, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                Text("\(report.score)").font(.system(size: 22, weight: .semibold))
            }.frame(width: 66, height: 66)
            VStack(alignment: .leading, spacing: 9) {
                Text("\(report.score) 分 · \(report.overallStatusText)").font(.system(size: 19, weight: .semibold))
                Text("已检查 \(report.items.count) 项 · \(report.warningCount) 项可优化 · \(report.issueCount) 项待处理 · 上次检测 \(AppFormat.time(report.checkedAt))")
                    .font(.system(size: 12)).foregroundStyle(theme.muted)
            }
            Spacer(minLength: 0)
            Button("导出诊断报告") { exportReport(report) }.buttonStyle(ToolkitButton(theme: theme))
            Button(model.healthChecking ? "体检中…" : "一键全面体检") { model.runHealthCheck() }
                .buttonStyle(ToolkitButton(theme: theme, filled: true)).disabled(model.healthChecking)
        }
        .padding(20).toolkitCard(theme)
    }

    private func exportReport(_ report: CodexHealthReport) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.plainText]
        panel.nameFieldStringValue = "Codex 诊断报告.txt"
        panel.message = "报告包含本地账号与运行环境信息，请妥善保管。"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        exportError = nil
        let summary = "Codex 系统体检 · \(report.checkedAt.formatted()) · \(report.score) 分"
        let lines = report.items.map { "[\(statusText($0.severity))] \($0.title)\n\($0.detail)" }
        do { try ([summary] + lines).joined(separator: "\n\n").write(to: url, atomically: true, encoding: .utf8) }
        catch { exportError = "导出失败：\(error.localizedDescription)" }
    }

    private func statusText(_ severity: HealthSeverity) -> String {
        switch severity {
        case .ok: return "正常"
        case .warning: return "可优化"
        case .issue: return "待处理"
        }
    }

    private func healthItemRow(_ item: HealthCheckItem) -> some View {
        let color = item.severity == .ok ? CodexPalette.emerald(colorScheme)
            : (item.severity == .issue ? CodexPalette.crimson(colorScheme) : theme.ink)
        return VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 8) {
                Text(item.title).font(.system(size: 14, weight: .semibold)).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Text(statusText(item.severity)).font(.system(size: 11, weight: .medium))
                    .foregroundStyle(color).padding(.horizontal, 8).padding(.vertical, 4)
                    .background(color.opacity(0.1), in: Capsule()).fixedSize()
            }
            Text(item.detail).font(.system(size: 12)).foregroundStyle(theme.muted)
                .lineSpacing(3).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Divider()
            HStack {
                Label(item.severity == .ok ? "检查通过" : "建议处理", systemImage: item.severity == .ok ? "checkmark.circle" : "exclamationmark.circle")
                    .font(.system(size: 11)).foregroundStyle(theme.muted)
                Spacer(minLength: 0)
                if let label = item.fixLabel {
                    Button(label) {
                        switch item.fixKind {
                        case .jumpToCleaner: onNavigate(.cleaner)
                        case .jumpToAccounts: onNavigate(.poolGrid)
                        default: model.applyHealthFix(item.fixKind)
                        }
                    }.buttonStyle(ToolkitButton(theme: theme, filled: true)).disabled(model.healthChecking)
                }
            }.frame(minHeight: 30)
        }
        .padding(18).frame(maxWidth: .infinity, minHeight: 186, alignment: .topLeading)
        .toolkitCard(theme, selected: item.severity != .ok)
    }
}

// MARK: - 5. 原生宽屏桌面端偏好设置页面（告别窄弹窗嵌套，铺满主窗口舒展排版）

struct DesktopSettingsPaneView: View {
    @ObservedObject var model: AppModel
    var onOpenSkinStore: (() -> Void)? = nil
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.lumoSnapshotMode) private var snapshotMode

    private var accent: Color { model.activeSkin.id == "classic" ? CodexPalette.primaryInk(colorScheme) : model.activeSkin.accentColor }
    private var muted: Color { CodexPalette.mutedText(colorScheme) }

    var body: some View {
        Group {
            if snapshotMode { settingsContent } else { ScrollView { settingsContent } }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private var settingsContent: some View {
        HStack(alignment: .top, spacing: 20) {
            VStack(spacing: 20) {
                section("常规与交互") {
                    setting("开机自动启动", "登录后自动启动并驻留菜单栏", model.loginItemEnabled, model.setLoginItem)
                    setting("全局唤起快捷键 ⌘⇧C", "在任意应用中呼出或收起账号面板", model.globalHotkeyEnabled, model.setGlobalHotkey)
                    setting("自动检查客户端更新", "在后台下载并校验更新包", model.autoCheckUpdates, model.setAutoCheckUpdates)
                    row("Codex CLI 终端环境", model.cliInfo.statusSummary) {
                        Button(model.cliInfo.isInstalled ? "启动终端" : "安装指引") { model.openCodexCLI() }
                    }
                }
                appearance
                section("通知与普通切号") {
                    setting("Tibo 全员重置提醒", "接收全员额度回满预告和生效通知", model.tiboRemindersEnabled, model.setTiboReminders)
                    setting("低额度切号提醒", "当前账号剩余不超过 10% 时通知", model.lowQuotaAlertsEnabled, model.setLowQuotaAlerts)
                    setting("普通模式切号后自动重启桌面端", "仅在未启用无感通道时生效", model.autoRestart, model.setAutoRestart)
                }
            }
            .frame(maxWidth: .infinity)
            VStack(spacing: 20) {
                automation
                about
            }
            .frame(maxWidth: .infinity)
        }
        .font(.system(size: 12))
        .foregroundStyle(CodexPalette.primaryInk(colorScheme))
        .buttonStyle(PreferencePill())
        .padding(.horizontal, 28).padding(.vertical, 20)
    }

    private var appearance: some View {
        section("外观与主题") {
            HStack {
                Text("客户端外观模式").fontWeight(.medium)
                Spacer()
                segments(AppAppearanceMode.allCases, model.appearanceMode, title: { $0.title }, select: model.setAppearanceMode)
            }
            let current = model.codexDesktopTheme
            row("Codex 桌面端当前皮肤", "\(current.matchedPackName ?? current.codeThemeId)（\(current.appearanceTheme)）") {
                if let onOpenSkinStore { Button("前往皮肤中心 →", action: onOpenSkinStore) }
            }
            HStack {
                Text("客户端皮肤 · \(model.activeSkin.name)")
                Spacer()
                ForEach(model.allInstalledSkins.prefix(6)) { skin in
                    Button { model.selectSkin(skin) } label: {
                        Circle().fill(skin.swatchGradient).frame(width: 21, height: 21)
                            .overlay {
                                if model.activeSkin.id == skin.id {
                                    Image(systemName: "checkmark").font(.system(size: 11, weight: .bold)).foregroundStyle(.white).shadow(radius: 2)
                                }
                            }
                    }
                    .buttonStyle(.plain).help(skin.name).accessibilityLabel(skin.name)
                }
            }
        }
    }

    private var automation: some View {
        section("无感切号与自动接力") {
            setting("启用免重启无感通道", "首次接入需重启一次 Codex 桌面端", model.seamlessModeEnabled) { model.setSeamlessModeEnabled($0) }
            if model.seamlessModeEnabled {
                HStack {
                    Text(model.autoRelayStatusText ?? (model.isSeamlessHotSwitchActive ? "已接入 127.0.0.1:\(model.seamlessEngine.port)" : "尚未连接桌面端"))
                        .font(.caption).foregroundStyle(muted)
                    Spacer()
                    if !model.isSeamlessHotSwitchActive { Button("立即接入") { model.setSeamlessModeEnabled(true) } }
                }
            }
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("默认接力策略").fontWeight(.medium)
                    Spacer()
                    segments(AutoRelayStrategy.allCases, model.autoRelayStrategy, title: { $0.title }, select: model.setAutoRelayStrategy)
                }
                Text(model.autoRelayStrategy.shortHint).font(.caption).foregroundStyle(muted)
            }
            row("每日定时自动唤醒", model.dailyWakeUpEnabled ? "下次唤醒 · \(model.nextWakeUpLabel)" : "提前启动 5 小时额度窗口") {
                if snapshotMode { Text(model.dailyWakeUpTimeFormatted) } else {
                    Menu(model.dailyWakeUpTimeFormatted) {
                        ForEach(0..<24, id: \.self) { hour in
                            ForEach([0, 30], id: \.self) { minute in
                                Button(String(format: "%02d:%02d", hour, minute)) { model.setDailyWakeUpTime(hour: hour, minute: minute) }
                            }
                        }
                    }.frame(width: 76).accessibilityLabel("唤醒时间")
                }
                toggle("每日定时自动唤醒", model.dailyWakeUpEnabled, model.setDailyWakeUpEnabled)
            }
            HStack {
                segments(WakeUpTargetScope.allCases, model.dailyWakeUpScope, title: { $0.shortLabel }, select: model.setDailyWakeUpScope)
                Spacer()
                Button(model.isWakingUp ? "唤醒中…" : "立即唤醒") { model.triggerWakeUpNow() }
                    .disabled(model.isWakingUp || model.accounts.isEmpty)
            }
            if let status = model.dailyWakeUpLastStatus { Text(status).foregroundStyle(muted).font(.caption) }
        }
    }

    private var about: some View {
        section("关于 Lumo CodexDeck") {
            row("Lumo CodexDeck · v\(UpdateService.currentVersion)", model.updateStatusText ?? model.readyUpdateVersion.map { "v\($0) 已下载校验完成" } ?? "简光 lumofyi.com 出品") {
                if model.readyUpdateVersion != nil {
                    Button("立即更新") { model.installReadyUpdateIfAvailable() }
                } else {
                    Button(model.isCheckingUpdate ? "检查中…" : "检查更新") { model.checkForUpdates(userInitiated: true) }
                        .disabled(model.isCheckingUpdate || model.isDownloadingUpdate)
                }
            }
            Label("登录令牌、账单统计与会话索引保存在本机。", systemImage: "lock.shield")
                .foregroundStyle(muted).padding(10).frame(maxWidth: .infinity, alignment: .leading)
                .background(CodexPalette.insetBg(colorScheme), in: RoundedRectangle(cornerRadius: 10))
            HStack {
                Text("macOS · SwiftUI").foregroundStyle(muted)
                Spacer()
                Button("官方网站") { model.openExternalURL("https://lumofyi.com") }
                Button("GitHub 开源仓库") { model.openExternalURL("https://github.com/lumofyi/lumo-codex-deck") }
            }.buttonStyle(.plain)
        }
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 15) {
            Text(title).font(.system(size: 16, weight: .semibold))
            Rectangle().fill(CodexPalette.border(colorScheme)).frame(height: 1)
            content()
        }.padding(20).frame(maxWidth: .infinity, alignment: .leading).surfaceCard(cornerRadius: 16)
    }

    private func row<Content: View>(_ title: String, _ detail: String, @ViewBuilder control: () -> Content) -> some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.system(size: 13, weight: .medium))
                Text(detail).font(.system(size: 11)).foregroundStyle(muted).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            control()
        }
    }

    private func setting(_ title: String, _ detail: String, _ value: Bool, _ set: @escaping (Bool) -> Void) -> some View {
        row(title, detail) { toggle(title, value, set) }
    }

    @ViewBuilder private func toggle(_ title: String, _ value: Bool, _ set: @escaping (Bool) -> Void) -> some View {
        if snapshotMode {
            Capsule().fill(value ? accent : CodexPalette.sidebarSelectedBg(colorScheme)).frame(width: 34, height: 20)
                .overlay(alignment: value ? .trailing : .leading) { Circle().fill(value ? CodexPalette.onPrimary(colorScheme) : .white).padding(2) }
        } else {
            Toggle(title, isOn: Binding(get: { value }, set: set)).labelsHidden().toggleStyle(.switch).controlSize(.small).tint(accent)
        }
    }

    private func segments<T: Hashable>(_ items: [T], _ selected: T, title: @escaping (T) -> String, select: @escaping (T) -> Void) -> some View {
        HStack(spacing: 2) {
            ForEach(items, id: \.self) { item in
                Button(title(item)) { select(item) }
                    .buttonStyle(PreferencePill(selected: selected == item, segment: true))
                    .accessibilityAddTraits(item == selected ? .isSelected : [])
            }
        }.padding(3).background(CodexPalette.insetBg(colorScheme), in: Capsule())
    }
}

private struct PreferencePill: ButtonStyle {
    var selected = false
    var segment = false
    @Environment(\.colorScheme) private var scheme
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: segment ? 11 : 12, weight: .medium))
            .lineLimit(1).fixedSize()
            .foregroundStyle(selected ? CodexPalette.onPrimary(scheme) : CodexPalette.primaryInk(scheme))
            .padding(.horizontal, segment ? 9 : 13).padding(.vertical, 6)
            .background(selected ? CodexPalette.primaryInk(scheme) : .clear, in: Capsule())
            .overlay(Capsule().strokeBorder(segment || selected ? .clear : CodexPalette.border(scheme)))
            .contentShape(Capsule())
            .opacity(!enabled ? 0.45 : configuration.isPressed ? 0.65 : 1)
    }
}

// MARK: - 皮肤中心

struct SkinCenterPaneView: View {
    @ObservedObject var model: AppModel
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.lumoSnapshotMode) private var snapshotMode

    @State private var activeTab: Int = 0 // 0 = GPT Codex 官方皮肤（默认首屏）, 1 = 本工具外观皮肤
    @State private var selectedCategory: String = "全部"
    @State private var showImportV1Sheet: Bool = false
    @State private var importV1Name: String = ""
    @State private var importV1Code: String = ""

    private var accent: Color { model.activeSkin.id == "classic" ? CodexPalette.primaryInk(colorScheme) : model.activeSkin.accentColor }
    private let categories = ["全部", "极客暗黑", "治愈浅色", "国风雅韵"]

    private var filteredStoreSkins: [SkinPackage] {
        model.storeCatalogSkins.filter { s in
            selectedCategory == "全部" || s.category == selectedCategory
        }
    }

    private var filteredCodexStorePacks: [CodexThemePack] {
        model.storeCodexPacks.filter { p in
            selectedCategory == "全部" || p.category == selectedCategory
        }
    }

    var body: some View {
        Group {
            if snapshotMode { content } else { ScrollView { content } }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onAppear {
            if !snapshotMode {
                model.refreshCodexSkinStore()
                model.refreshSkinCatalog()
            }
        }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                HStack(spacing: 2) {
                    Button("GPT Codex 桌面皮肤") { activeTab = 0 }
                        .buttonStyle(PreferencePill(selected: activeTab == 0, segment: true))
                        .accessibilityAddTraits(activeTab == 0 ? .isSelected : [])
                    Button("本客户端皮肤") { activeTab = 1 }
                        .buttonStyle(PreferencePill(selected: activeTab == 1, segment: true))
                        .accessibilityAddTraits(activeTab == 1 ? .isSelected : [])
                }.padding(3).background(CodexPalette.insetBg(colorScheme), in: Capsule())
                Spacer(minLength: 0)
                if activeTab == 0 {
                    Button("导入 codex-theme-v1 口令") { showImportV1Sheet.toggle() }
                    Button("恢复官方默认") { model.resetCodexDesktopThemeToDefault() }
                    Button("重启 Codex 生效") { model.restartCodexDesktopForSkin() }
                        .buttonStyle(PreferencePill(selected: true))
                }
            }.buttonStyle(PreferencePill())
            if activeTab == 0 { codexSkinsCenterContent } else { skinCenterContent }
        }
        .padding(.horizontal, 28).padding(.vertical, 16)
    }

    private let themeColumns = Array(repeating: GridItem(.flexible(), spacing: 16), count: 3)

    private var codexSkinsCenterContent: some View {
        VStack(alignment: .leading, spacing: 14) {
            codexCurrentThemeHeroCard

            if showImportV1Sheet {
                codexImportV1Card
            }

            if let status = model.codexSkinStatus {
                Text(status).font(.callout).foregroundStyle(CodexPalette.mutedText(colorScheme))
            }
            LazyVGrid(columns: themeColumns, spacing: 16) {
                ForEach(model.allInstalledCodexPacks) { pack in
                    codexThemePackCard(pack: pack, isStoreCard: false)
                }
            }

            VStack(alignment: .leading, spacing: 9) {
                HStack(spacing: 8) {
                    Label("GPT Codex 精选皮肤商店（免费下载安装）", systemImage: "bag.fill")
                        .font(.system(size: 13, weight: .semibold))

                    HStack(spacing: 2) {
                        ForEach(categories, id: \.self) { cat in
                            let sel = selectedCategory == cat
                            Button(action: { selectedCategory = cat }) {
                                Text(cat)
                                    .font(.system(size: 10, weight: sel ? .semibold : .regular))
                                    .foregroundStyle(sel ? Color.primary : Color.secondary)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3)
                                    .background(Capsule().fill(sel
                                        ? (colorScheme == .dark ? Color.white.opacity(0.18) : Color.white.opacity(0.95))
                                        : Color.clear))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(2)
                    .background(Capsule().fill(Color.primary.opacity(0.06)))

                    Spacer(minLength: 4)

                    Button(action: { model.refreshCodexSkinStore() }) {
                        Label(model.codexSkinCatalogLoading ? "同步中…" : "同步云端商店", systemImage: "arrow.clockwise")
                            .font(.system(size: 10.5, weight: .medium))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(model.codexSkinCatalogLoading)
                }

                LazyVGrid(columns: themeColumns, spacing: 16) {
                    ForEach(filteredCodexStorePacks) { pack in
                        codexThemePackCard(pack: pack, isStoreCard: true)
                    }
                }
            }
        }
    }

    private var codexCurrentThemeHeroCard: some View {
        let current = model.codexDesktopTheme
        return HStack(spacing: 10) {
            Circle().fill(CodexPalette.emerald(colorScheme)).frame(width: 8, height: 8)
            Text("当前 Codex 桌面端：\(current.matchedPackName ?? current.codeThemeId)")
                .font(.system(size: 13, weight: .medium)).lineLimit(1)
                .help("代码高亮：\(current.codeThemeId)")
            Text(current.appearanceTheme).font(.system(size: 11, design: .monospaced))
                .padding(.horizontal, 8).padding(.vertical, 3)
                .background(CodexPalette.cardBg(colorScheme), in: Capsule())
            Spacer()
            Label("写入前备份已有配置 · config.toml.codexdeck.bak", systemImage: "shield")
                .font(.system(size: 11)).foregroundStyle(CodexPalette.mutedText(colorScheme))
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
        .background(CodexPalette.insetBg(colorScheme), in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(CodexPalette.border(colorScheme)))
    }

    private var codexImportV1Card: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("粘贴官方 codex-theme-v1 主题口令", systemImage: "doc.on.clipboard")
                    .font(.system(size: 12, weight: .semibold))
                Spacer()
                Button("关闭") { showImportV1Sheet = false }
                    .buttonStyle(.plain)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
            }
            HStack(spacing: 8) {
                TextField("自定义名称（可选，如 赛博蓝）", text: $importV1Name)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 11))
                    .frame(width: 210)
                TextField("粘贴 codex-theme-v1:{\"codeThemeId\":...}", text: $importV1Code)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 11, design: .monospaced))
                Button("安装并应用") {
                    model.importCodexThemeV1String(importV1Code, customName: importV1Name)
                    importV1Code = ""
                    importV1Name = ""
                    showImportV1Sheet = false
                }
                .buttonStyle(.borderedProminent)
                .tint(accent)
                .controlSize(.small)
                .disabled(importV1Code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(12)
        .surfaceCard(cornerRadius: 12)
    }

    private func codexThemePackCard(pack: CodexThemePack, isStoreCard: Bool) -> some View {
        let isApplied = model.codexDesktopTheme.matchedPackId == pack.id
        let isInstalled = model.isCodexPackInstalled(pack.id)
        let isDownloading = model.downloadingCodexPackId == pack.id

        return VStack(alignment: .leading, spacing: 12) {
            MiniCodexPreview(pack: pack).frame(height: 118).accessibilityHidden(true)
            HStack(spacing: 5) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(pack.name).font(.system(size: 15, weight: .semibold)).lineLimit(1).help(pack.subtitle)
                    Text("\(pack.surface) · \(pack.ink) · \(pack.accent)")
                        .font(.system(size: 11, design: .monospaced)).lineLimit(1).minimumScaleFactor(0.75)
                        .foregroundStyle(CodexPalette.mutedText(colorScheme))
                }
                Spacer(minLength: 0)
                Text(isApplied ? "当前使用中" : pack.variant)
                    .font(.system(size: 10, weight: .medium)).fixedSize()
                    .foregroundStyle(isApplied ? CodexPalette.emerald(colorScheme) : CodexPalette.mutedText(colorScheme))
                    .padding(.horizontal, 6).padding(.vertical, 4)
                    .background(isApplied ? CodexPalette.emeraldBg(colorScheme) : CodexPalette.insetBg(colorScheme), in: Capsule())
            }
            Rectangle().fill(CodexPalette.border(colorScheme)).frame(height: 1)
            HStack(spacing: 8) {
                Button("导出主题口令") { model.copyCodexThemeV1String(pack) }
                    .buttonStyle(.plain).font(.system(size: 11)).help("复制 codex-theme-v1 口令到剪贴板")
                Spacer(minLength: 0)
                if !isStoreCard && !pack.isBuiltIn {
                    Button { model.uninstallCodexCustomPack(pack) } label: { Image(systemName: "trash") }
                        .buttonStyle(.plain).help("卸载皮肤包").accessibilityLabel("卸载皮肤包")
                }
                if isInstalled {
                    Button(isApplied ? "已应用" : "应用") { model.applyCodexDesktopPack(pack) }
                        .buttonStyle(PreferencePill(selected: !isApplied)).help(isApplied ? "重新写入 Codex" : "应用到 Codex")
                } else {
                    Button(isDownloading ? "下载中…" : "下载安装") { model.downloadAndApplyCodexPack(pack, applyNow: true) }
                        .buttonStyle(PreferencePill(selected: true)).disabled(isDownloading)
                }
            }.lineLimit(1)
        }
        .padding(16).frame(maxWidth: .infinity, alignment: .leading)
        .surfaceCard(cornerRadius: 16, highlighted: isApplied)
    }

    private var skinCenterContent: some View {
        VStack(alignment: .leading, spacing: 14) {
            // 1. 当前装扮 Hero 卡片 + 自定义毛玻璃壁纸 + 导入导出
            currentSkinHeroCard

            if let status = model.skinActionStatus {
                HStack(spacing: 6) {
                    Image(systemName: "sparkles")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(accent)
                    Text(status)
                        .font(.system(size: 11, weight: .medium))
                }
                .padding(.horizontal, 11)
                .padding(.vertical, 7)
                .surfaceCard(cornerRadius: 10, highlighted: true, tint: accent)
            }

            // 2. 已安装皮肤（内置 6 套 + 已下载/导入的皮肤包）
            VStack(alignment: .leading, spacing: 9) {
                HStack {
                    Label("我的皮肤（已安装 \(model.allInstalledSkins.count) 套）", systemImage: "checkmark.seal.fill")
                        .font(.system(size: 13, weight: .semibold))
                    Spacer()
                    Text("点击任意卡片即可零重启秒换皮肤")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                }

                let installedCols = [GridItem(.adaptive(minimum: 190, maximum: 260), spacing: 10)]
                LazyVGrid(columns: installedCols, spacing: 10) {
                    ForEach(model.allInstalledSkins) { skin in
                        skinGalleryCard(skin: skin, isStoreCard: false)
                    }
                }
            }

            // 3. 精选皮肤商店（免费下载安装 .lumoskin.json 皮肤包，云端可扩展）
            VStack(alignment: .leading, spacing: 9) {
                HStack(spacing: 8) {
                    Label("精选皮肤商店（免费下载安装）", systemImage: "bag.fill")
                        .font(.system(size: 13, weight: .semibold))

                    HStack(spacing: 2) {
                        ForEach(categories, id: \.self) { cat in
                            let sel = selectedCategory == cat
                            Button(action: { selectedCategory = cat }) {
                                Text(cat)
                                    .font(.system(size: 10, weight: sel ? .semibold : .regular))
                                    .foregroundStyle(sel ? Color.primary : Color.secondary)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3)
                                    .background(Capsule().fill(sel
                                        ? (colorScheme == .dark ? Color.white.opacity(0.18) : Color.white.opacity(0.95))
                                        : Color.clear))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(2)
                    .background(Capsule().fill(Color.primary.opacity(0.06)))

                    Spacer(minLength: 4)

                    Button(action: { model.refreshSkinCatalog() }) {
                        Label(model.skinCatalogLoading ? "同步中…" : "同步云端目录", systemImage: "arrow.clockwise")
                            .font(.system(size: 10.5, weight: .medium))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(model.skinCatalogLoading)
                }

                let storeCols = [GridItem(.adaptive(minimum: 195, maximum: 265), spacing: 10)]
                LazyVGrid(columns: storeCols, spacing: 10) {
                    ForEach(filteredStoreSkins) { skin in
                        skinGalleryCard(skin: skin, isStoreCard: true)
                    }
                }
            }
        }
    }

    private var currentSkinHeroCard: some View {
        let cur = model.activeSkin
        return HStack(spacing: 14) {
            // 迷你实时预览窗
            MiniWindowPreview(skin: cur)
                .frame(width: 144, height: 86)

            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Text(cur.name)
                        .font(.system(size: 16, weight: .bold))
                    Text(cur.isBuiltIn ? "内置皮肤" : "已安装皮肤包")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(accent)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(accent.opacity(0.14)))
                    if let badge = cur.badgeText {
                        Text(badge)
                            .font(.system(size: 9.5, weight: .medium))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(Color.primary.opacity(0.06)))
                    }
                }
                Text("\(cur.subtitle) · 作者：\(cur.author) · v\(cur.version)")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)

                HStack(spacing: 8) {
                    Button(action: pickWallpaperFile) {
                        Label(model.customWallpaperPath == nil ? "自选本地壁纸" : "更换壁纸", systemImage: "photo.on.rectangle")
                            .font(.system(size: 10.5, weight: .medium))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    if model.customWallpaperPath != nil {
                        Button("清除壁纸") { model.setCustomWallpaper(path: nil) }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                    }

                    Button(action: importSkinPanel) {
                        Label("导入皮肤包", systemImage: "square.and.arrow.down")
                            .font(.system(size: 10.5, weight: .medium))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    Button(action: { exportSkinPanel(cur) }) {
                        Label("导出分享", systemImage: "square.and.arrow.up")
                            .font(.system(size: 10.5, weight: .medium))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                .padding(.top, 2)
            }

            Spacer(minLength: 6)

            // 明暗模式 + 壁纸透明度
            VStack(alignment: .trailing, spacing: 8) {
                HStack(spacing: 2) {
                    ForEach(AppAppearanceMode.allCases) { mode in
                        let sel = model.appearanceMode == mode
                        Button(action: { model.setAppearanceMode(mode) }) {
                            HStack(spacing: 3) {
                                Image(systemName: mode.icon)
                                    .font(.system(size: 9.5))
                                Text(mode.title)
                                    .font(.system(size: 10, weight: sel ? .semibold : .regular))
                            }
                            .foregroundStyle(sel ? Color.primary : Color.secondary)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Capsule().fill(sel
                                ? (colorScheme == .dark ? Color.white.opacity(0.18) : Color.white.opacity(0.95))
                                : Color.clear))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(2)
                .background(Capsule().fill(Color.primary.opacity(0.06)))

                if model.customWallpaperPath != nil && !snapshotMode {
                    HStack(spacing: 6) {
                        Text("壁纸浓度 \(Int((model.wallpaperOpacity * 100).rounded()))%")
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                        Slider(
                            value: Binding(get: { model.wallpaperOpacity }, set: { model.setWallpaperOpacity($0) }),
                            in: 0.10...0.55
                        )
                        .frame(width: 105)
                    }
                }
            }
        }
        .padding(14)
        .surfaceCard(cornerRadius: 14, highlighted: true, tint: accent)
    }

    private func skinGalleryCard(skin: SkinPackage, isStoreCard: Bool) -> some View {
        let isActive = model.activeSkin.id == skin.id
        let isInstalled = model.isSkinInstalled(skin.id)
        let isDownloading = model.downloadingSkinId == skin.id

        return VStack(alignment: .leading, spacing: 8) {
            ZStack(alignment: .topTrailing) {
                MiniWindowPreview(skin: skin)
                    .frame(height: 82)
                if isActive {
                    Label("使用中", systemImage: "checkmark.circle.fill")
                        .font(.system(size: 9.5, weight: .bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2.5)
                        .background(Capsule().fill(skin.accentColor))
                        .padding(6)
                } else if let badge = skin.badgeText {
                    Text(badge)
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6.5)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(Color.black.opacity(0.45)))
                        .padding(6)
                }
            }

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Text(skin.name)
                        .font(.system(size: 12, weight: .semibold))
                        .lineLimit(1)
                    Spacer(minLength: 2)
                    Text(skin.appearance == "dark" ? "暗黑" : (skin.appearance == "light" ? "浅色" : "自适应"))
                        .font(.system(size: 9, weight: .medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Capsule().fill(Color.primary.opacity(0.06)))
                }
                Text(skin.subtitle)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            HStack(spacing: 6) {
                if isActive {
                    Button("当前使用中") {}
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(true)
                        .frame(maxWidth: .infinity)
                } else if isInstalled {
                    Button(action: {
                        withAnimation(.easeOut(duration: 0.16)) { model.selectSkin(skin) }
                    }) {
                        Text("立即换肤")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(skin.accentColor)
                    .controlSize(.small)
                } else {
                    Button(action: {
                        model.downloadAndInstallSkin(skin, autoApply: true)
                    }) {
                        Label(isDownloading ? "下载中…" : "下载安装", systemImage: "arrow.down.circle.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(skin.accentColor)
                    .controlSize(.small)
                    .disabled(isDownloading)
                }

                if !isStoreCard && !skin.isBuiltIn {
                    Button(action: { model.uninstallCustomSkin(skin) }) {
                        Image(systemName: "trash")
                            .font(.system(size: 10.5))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .help("卸载该已下载皮肤包")
                }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .surfaceCard(cornerRadius: 15, highlighted: isActive, tint: isActive ? skin.accentColor : nil)
        .lumoCardHover(cornerRadius: 15, tint: skin.accentColor)
    }

    private func pickWallpaperFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.title = "选择自定义背景壁纸（JPG / PNG）"
        if panel.runModal() == .OK, let url = panel.url {
            model.setCustomWallpaper(path: url.path)
        }
    }

    private func importSkinPanel() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.title = "导入 .lumoskin.json 皮肤包"
        if panel.runModal() == .OK, let url = panel.url {
            model.importSkinPackage(from: url)
        }
    }

    private func exportSkinPanel(_ skin: SkinPackage) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "\(SkinStoreService.sanitizeId(skin.id)).lumoskin.json"
        if panel.runModal() == .OK, let url = panel.url {
            let enc = JSONEncoder()
            enc.outputFormatting = [.prettyPrinted, .sortedKeys]
            if let data = try? enc.encode(skin) {
                try? data.write(to: url, options: .atomic)
                model.skinActionStatus = "已导出皮肤包「\(skin.name)」至 \(url.lastPathComponent)"
            }
        }
    }
}

/// 皮肤卡片内的迷你应用窗口实时预览图（完整呈现底色渐变 + 侧栏 + 卡片 + 主强调色，一眼看穿换肤效果）
private struct MiniWindowPreview: View {
    let skin: SkinPackage

    var body: some View {
        let isDark = skin.appearance == "dark"
        ZStack {
            skin.previewBackdropGradient
            if skin.patternStyle != "none" {
                AppThemeBackdropLayer(skin: skin, colorScheme: isDark ? .dark : .light)
            }
            HStack(spacing: 5) {
                // 模拟侧栏
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 2.5) {
                        Circle().fill(Color.red.opacity(0.8)).frame(width: 4.5, height: 4.5)
                        Circle().fill(Color.yellow.opacity(0.8)).frame(width: 4.5, height: 4.5)
                        Circle().fill(Color.green.opacity(0.8)).frame(width: 4.5, height: 4.5)
                    }
                    RoundedRectangle(cornerRadius: 2.5).fill(skin.accentColor).frame(height: 6)
                    RoundedRectangle(cornerRadius: 2).fill((isDark ? Color.white : Color.black).opacity(0.18)).frame(height: 4.5)
                    RoundedRectangle(cornerRadius: 2).fill((isDark ? Color.white : Color.black).opacity(0.14)).frame(height: 4.5)
                    Spacer()
                }
                .padding(5)
                .frame(width: 36)
                .background((isDark ? Color.white : Color.black).opacity(isDark ? 0.08 : 0.05))
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))

                // 模拟右侧双卡片 + 主色进度条
                VStack(spacing: 5) {
                    HStack(spacing: 4) {
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .fill((isDark ? Color.white : Color.white).opacity(isDark ? 0.11 : 0.78))
                            .overlay(
                                VStack(alignment: .leading, spacing: 3) {
                                    RoundedRectangle(cornerRadius: 1.5).fill(skin.accentColor).frame(width: 24, height: 4)
                                    RoundedRectangle(cornerRadius: 1.5).fill(skin.swatchGradient).frame(height: 4)
                                }
                                .padding(5)
                            )
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .fill((isDark ? Color.white : Color.white).opacity(isDark ? 0.11 : 0.78))
                            .overlay(
                                VStack(alignment: .leading, spacing: 3) {
                                    RoundedRectangle(cornerRadius: 1.5).fill(skin.secondaryColor).frame(width: 20, height: 4)
                                    RoundedRectangle(cornerRadius: 1.5).fill((isDark ? Color.white : Color.black).opacity(0.15)).frame(height: 4)
                                }
                                .padding(5)
                            )
                    }
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill((isDark ? Color.white : Color.white).opacity(isDark ? 0.10 : 0.78))
                        .overlay(
                            HStack(spacing: 4) {
                                RoundedRectangle(cornerRadius: 2).fill(skin.swatchGradient).frame(width: 28, height: 8)
                                RoundedRectangle(cornerRadius: 2).fill((isDark ? Color.white : Color.black).opacity(0.12)).frame(height: 6)
                            }
                            .padding(.horizontal, 6)
                        )
                }
            }
            .padding(6)
        }
        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(skin.cardBorderColor.opacity(0.35), lineWidth: 0.8)
        )
    }
}

/// 用主题包实际配色绘制侧栏和输入框，预览不受客户端当前外观影响。
private struct MiniCodexPreview: View {
    let pack: CodexThemePack

    var body: some View {
        let line = pack.inkColor.opacity(0.10)
        let accent = pack.id.hasPrefix("codex-default-") ? pack.inkColor : pack.accentColor
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 4) {
                    ForEach(0..<3) { _ in Circle().fill(pack.inkColor.opacity(0.18)).frame(width: 6, height: 6) }
                }
                RoundedRectangle(cornerRadius: 4).fill(line).frame(height: 10)
                RoundedRectangle(cornerRadius: 4).fill(line).frame(width: 38, height: 8)
                RoundedRectangle(cornerRadius: 4).fill(line).frame(width: 32, height: 8)
                Spacer()
            }
            .padding(8).frame(width: 62).background(pack.inkColor.opacity(0.035))
            Rectangle().fill(line).frame(width: 1)
            VStack(alignment: .leading, spacing: 6) {
                RoundedRectangle(cornerRadius: 4).fill(accent).frame(maxWidth: 96).frame(height: 10)
                RoundedRectangle(cornerRadius: 4).fill(line).frame(maxWidth: 144).frame(height: 8)
                Spacer()
                HStack(spacing: 3) {
                    Text(">_ Ask Codex…").font(.system(size: 10, design: .monospaced)).lineLimit(1)
                        .foregroundStyle(pack.inkColor.opacity(0.65))
                    Spacer(minLength: 0)
                    Circle().fill(accent).frame(width: 16, height: 16)
                }
                .padding(8).background(pack.inkColor.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(line))
            }.padding(10)
        }
        .background(pack.surfaceColor).clipShape(RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(line))
    }
}
