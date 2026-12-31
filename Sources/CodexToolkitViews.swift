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
    @State private var transcript: [SessionTranscriptMessage] = []
    @State private var transcriptLoading = false
    @State private var exportBanner: String?

    private var accent: Color { model.activeSkin.accentColor }
    private var secondAccent: Color { model.activeSkin.secondaryColor }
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
                HStack(alignment: .top, spacing: 16) {
                    sessionListColumn
                        .frame(width: 312)
                    if let cur = selectedSession {
                        sessionDetailColumn(cur)
                            .frame(minWidth: 0, maxWidth: .infinity)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .padding(.horizontal, 18)
        .padding(.top, 6)
        .padding(.bottom, 14)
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
            miniStatTile(icon: "bubble.left.and.text.bubble.right.fill", title: "匹配会话", value: "\(list.count) 条", sub: "共 \(model.sessionRecords.count) 条索引", color: accent, index: 0)
            miniStatTile(icon: "bolt.fill", title: "平均首响", value: avgFirst.map(SessionHistoryService.formatDuration) ?? "--", sub: "任务启动→首个输出/工具", color: Color.green, index: 1)
            miniStatTile(icon: "gauge.with.dots.needle.67percent", title: "平均输出速度", value: SessionHistoryService.formatSpeed(avgSpeed), sub: "按有效生成窗口估算", color: secondAccent, index: 2)
            miniStatTile(icon: "sparkles", title: "技能 / MCP 调用", value: "\(totalSkills) 技能 · \(totalMcp) MCP", sub: "自动识别 SKILL.md 与 mcp__", color: amber, index: 3)
        }
    }

    private func miniStatTile(icon: String, title: String, value: String, sub: String, color: Color, index: Int) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 7) {
                ZStack {
                    RoundedRectangle(cornerRadius: 7.5, style: .continuous)
                        .fill(color.opacity(colorScheme == .dark ? 0.22 : 0.13))
                        .frame(width: 24, height: 24)
                    Image(systemName: icon)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(color)
                }
                Text(title)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Text(value)
                .font(.system(size: 19, weight: .heavy, design: .rounded))
                .monospacedDigit()
                .lumoNumericRoll()
                .foregroundStyle(color)
                .lineLimit(1)
                .minimumScaleFactor(0.76)
            Text(sub)
                .font(.system(size: 10))
                .foregroundStyle(.tertiary)
                .lineLimit(1)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 13)
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
        .surfaceCard(cornerRadius: 15, tint: color)
        .lumoCardHover(cornerRadius: 15, tint: color)
        .lumoStagger(index: index)
    }

    private var filterControlsRow: some View {
        VStack(spacing: 7) {
            // 第一行：弹性搜索框 + 项目筛选 + 审核开关 + 刷新（绝不超宽溢出！）
            HStack(spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                    if snapshotMode {
                        Text("全文检索提示词、项目、技能名或 MCP…")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.tertiary)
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
                                    .foregroundStyle(.tertiary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6.5)
                .frame(minWidth: 140, maxWidth: .infinity)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(colorScheme == .dark ? Color.white.opacity(0.08) : Color.white.opacity(0.84))
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder(Color.primary.opacity(0.09), lineWidth: 0.75)
                        )
                )

                if !snapshotMode {
                    Menu {
                        ForEach(allProjects, id: \.self) { proj in
                            Button(proj) { projectFilter = proj }
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "folder.fill")
                                .font(.system(size: 10))
                                .foregroundStyle(accent)
                            Text(projectFilter)
                                .font(.system(size: 11, weight: .semibold))
                                .lineLimit(1)
                            Image(systemName: "chevron.down")
                                .font(.system(size: 8.5, weight: .semibold))
                                .foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(
                            Capsule()
                                .fill(colorScheme == .dark ? Color.white.opacity(0.08) : Color.white.opacity(0.84))
                                .overlay(Capsule().strokeBorder(Color.primary.opacity(0.09), lineWidth: 0.75))
                        )
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                }

                Button(action: { showSubagents.toggle() }) {
                    HStack(spacing: 4) {
                        Image(systemName: showSubagents ? "eye.fill" : "eye.slash")
                            .font(.system(size: 9.5))
                        Text(showSubagents ? "含子审核" : "隐藏审核")
                            .font(.system(size: 10.5, weight: .semibold))
                            .lineLimit(1)
                    }
                    .foregroundStyle(showSubagents ? accent : .secondary)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 6)
                    .background(
                        Capsule()
                            .fill(showSubagents ? accent.opacity(0.14) : (colorScheme == .dark ? Color.white.opacity(0.08) : Color.white.opacity(0.75)))
                            .overlay(Capsule().strokeBorder((showSubagents ? accent : Color.primary).opacity(showSubagents ? 0.28 : 0.08), lineWidth: 0.7))
                    )
                }
                .buttonStyle(.plain)
                .fixedSize()
                .help("切换是否显示 Guardian 自动审核等子任务线程")

                Button(action: { model.refreshSessionRecords(force: true) }) {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 28, height: 28)
                        .background(
                            Circle()
                                .fill(colorScheme == .dark ? Color.white.opacity(0.08) : Color.white.opacity(0.84))
                                .overlay(Circle().strokeBorder(Color.primary.opacity(0.09), lineWidth: 0.75))
                        )
                }
                .buttonStyle(.plain)
                .help("重新扫描本地会话日志")
            }

            // 第二行：排序分段胶囊 + 实时匹配汇总（永远舒展不拥挤）
            HStack(spacing: 8) {
                HStack(spacing: 2) {
                    ForEach(SessionSortOption.allCases, id: \.self) { opt in
                        let sel = sortOption == opt
                        Button(action: { sortOption = opt }) {
                            Text(opt.rawValue)
                                .font(.system(size: 10.5, weight: sel ? .semibold : .medium))
                                .lineLimit(1)
                                .fixedSize()
                                .foregroundStyle(sel ? (colorScheme == .dark ? Color.white : accent) : Color.secondary)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 4)
                                .background(
                                    Capsule().fill(sel
                                        ? (colorScheme == .dark ? Color.white.opacity(0.16) : Color.white.opacity(0.98))
                                        : Color.clear)
                                    .shadow(color: sel ? accent.opacity(0.12) : .clear, radius: 3, y: 1)
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(2.5)
                .background(
                    Capsule()
                        .fill(colorScheme == .dark ? Color.white.opacity(0.07) : Color.white.opacity(0.58))
                        .overlay(Capsule().strokeBorder(Color.primary.opacity(0.07), lineWidth: 0.7))
                )
                .fixedSize()

                Spacer(minLength: 4)

                Text("显示 \(filteredSessions.count) / \(model.sessionRecords.count) 条")
                    .font(.system(size: 10.5, weight: .medium, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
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
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 5) {
                    Text(s.title)
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Text(TokenStatsService.formatUSD(s.estimatedCostUSD))
                        .font(.system(size: 11, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(isSelected ? accent : Color.primary)
                }

                HStack(spacing: 5) {
                    Text(s.projectName)
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(accent)
                        .padding(.horizontal, 5.5)
                        .padding(.vertical, 1.5)
                        .background(Capsule().fill(accent.opacity(0.12)))
                        .lineLimit(1)
                    Text(s.model)
                        .font(.system(size: 9.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer(minLength: 2)
                    Text(AppFormat.shortResetDate(s.endedAt))
                        .font(.system(size: 9))
                        .monospacedDigit()
                        .foregroundStyle(.tertiary)
                }

                HStack(spacing: 8) {
                    Text("\(TokenStatsService.formatTokens(s.totalTokens))")
                        .font(.system(size: 9.5, weight: .medium, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                    if let fr = s.avgFirstResponseSeconds {
                        Text("首响 \(SessionHistoryService.formatDuration(fr))")
                            .font(.system(size: 9.5, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    if let spd = s.outputTokensPerSecond {
                        Text(SessionHistoryService.formatSpeed(spd))
                            .font(.system(size: 9.5, weight: .medium, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(Color.green)
                    }
                    Spacer(minLength: 2)
                    if !s.skills.isEmpty {
                        Text("技能 \(s.skills.count)")
                            .font(.system(size: 8.5, weight: .semibold))
                            .foregroundStyle(Color.purple)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Capsule().fill(Color.purple.opacity(0.13)))
                    }
                    if !s.mcpServers.isEmpty {
                        Text("MCP \(s.mcpServers.count)")
                            .font(.system(size: 8.5, weight: .semibold))
                            .foregroundStyle(amber)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Capsule().fill(amber.opacity(0.14)))
                    }
                }
            }
            .padding(.leading, isSelected ? 13 : 10)
            .padding(.trailing, 10)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(alignment: .leading) {
                if isSelected {
                    Capsule()
                        .fill(model.activeSkin.swatchGradient)
                        .frame(width: 3.5)
                        .padding(.vertical, 9)
                        .padding(.leading, 4)
                }
            }
            .surfaceCard(cornerRadius: 13, highlighted: isSelected, tint: isSelected ? accent : nil)
            .lumoCardHover(cornerRadius: 13, tint: accent)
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
        VStack(alignment: .leading, spacing: 10) {
            // 标题 + 操作按钮（首行） + 完整元信息胶囊条（次行全宽，彻底杜绝 "📁 } · 账... · gp..." 乱码截断！）
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .center, spacing: 8) {
                    Text(s.title)
                        .font(.system(size: 15, weight: .bold))
                        .lineLimit(2)
                        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)

                    HStack(spacing: 6) {
                        Button(action: { copyMarkdown(for: s, accountName: acctName) }) {
                            Label("复制 MD", systemImage: "doc.on.doc")
                                .font(.system(size: 10.5, weight: .semibold))
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)

                        Button(action: { exportMarkdownFile(for: s, accountName: acctName) }) {
                            Label("导出复盘", systemImage: "square.and.arrow.up")
                                .font(.system(size: 10.5, weight: .semibold))
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(accent)
                        .controlSize(.small)
                    }
                    .fixedSize()
                }

                // 独立全宽元信息标签行：每个字段完整可读
                HStack(spacing: 6) {
                    metaChip(icon: "folder.fill", text: s.projectName, color: accent)
                    metaChip(icon: "person.fill", text: acctName, color: secondAccent)
                    metaChip(icon: "cpu", text: s.model, color: .purple)
                    if !s.originator.isEmpty {
                        metaChip(icon: "desktopcomputer", text: s.originator, color: .secondary)
                    }
                    Spacer(minLength: 0)
                }

                if let banner = exportBanner {
                    Text(banner)
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(Color.green)
                }
            }
            .padding(16)
            .surfaceCard(cornerRadius: 15, highlighted: true, tint: accent)

            // 6 宫格核心效率指标（留白舒展）
            VStack(spacing: 12) {
                HStack(spacing: 12) {
                    detailMetricBox(
                        icon: "bolt.fill", title: "响应时间（首响）",
                        value: s.avgFirstResponseSeconds.map(SessionHistoryService.formatDuration) ?? "--",
                        sub: s.minFirstResponseSeconds.map { "最快 \(SessionHistoryService.formatDuration($0)) · \(s.turnCount) 轮" } ?? "共 \(s.turnCount) 轮交互",
                        color: Color.green
                    )
                    detailMetricBox(
                        icon: "timer", title: "单轮平均耗时",
                        value: s.avgTurnDurationSeconds.map(SessionHistoryService.formatDuration) ?? "--",
                        sub: s.maxTurnDurationSeconds.map { "最长单轮 \(SessionHistoryService.formatDuration($0))" } ?? "含工具调用等待",
                        color: accent
                    )
                    detailMetricBox(
                        icon: "clock.fill", title: "持续时间",
                        value: SessionHistoryService.formatDuration(s.activeDurationSeconds),
                        sub: "总跨度 \(SessionHistoryService.formatDuration(s.wallDurationSeconds))",
                        color: secondAccent
                    )
                }
                HStack(spacing: 12) {
                    detailMetricBox(
                        icon: "gauge.with.dots.needle.67percent", title: "Token 速度",
                        value: SessionHistoryService.formatSpeed(s.outputTokensPerSecond),
                        sub: "总吞吐 \(SessionHistoryService.formatSpeed(s.totalTokensPerSecond))",
                        color: Color.purple
                    )
                    detailMetricBox(
                        icon: "number.square.fill", title: "Token 消耗",
                        value: TokenStatsService.formatTokens(s.totalTokens),
                        sub: "输出 \(TokenStatsService.formatTokens(s.outputTokens)) · 缓存 \(s.cacheHitRate.map { "\($0)%" } ?? "--")",
                        color: accent
                    )
                    detailMetricBox(
                        icon: "dollarsign.circle.fill", title: "API 折算价值",
                        value: "\(TokenStatsService.formatUSD(s.estimatedCostUSD))",
                        sub: "\(TokenStatsService.formatCNY(s.estimatedCostUSD)) · 缓存省 \(TokenStatsService.formatUSD(s.cacheSavedUSD))",
                        color: amber
                    )
                }
            }

            // 调用技能 + MCP + 高频工具
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 7) {
                    HStack(spacing: 5) {
                        Image(systemName: "wand.and.stars")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(Color.purple)
                        Text("调用技能")
                            .font(.system(size: 11.5, weight: .bold))
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        if !s.sortedSkills.isEmpty {
                            Text("\(s.sortedSkills.count) 项")
                                .font(.system(size: 9.5, weight: .bold, design: .rounded))
                                .foregroundStyle(Color.purple)
                                .padding(.horizontal, 6.5)
                                .padding(.vertical, 2)
                                .background(Capsule().fill(Color.purple.opacity(0.13)))
                        }
                    }
                    if s.sortedSkills.isEmpty {
                        Text("本会话未显式加载 SKILL.md")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.tertiary)
                    } else {
                        FlowTagsWrap(items: s.sortedSkills.map { "\($0.name) ×\($0.count)" }, color: .purple)
                    }
                }
                .padding(12)
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                .surfaceCard(cornerRadius: 13, tint: .purple)

                VStack(alignment: .leading, spacing: 7) {
                    HStack(spacing: 5) {
                        Image(systemName: "puzzlepiece.extension.fill")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(amber)
                        Text("MCP 与工具")
                            .font(.system(size: 11.5, weight: .bold))
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        Text("\(s.totalToolCallCount) 次")
                            .font(.system(size: 9.5, weight: .bold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(amber)
                            .padding(.horizontal, 6.5)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(amber.opacity(0.15)))
                    }
                    if !s.sortedMcpServers.isEmpty {
                        FlowTagsWrap(items: s.sortedMcpServers.map { "MCP:\($0.name) ×\($0.count)" }, color: amber)
                    }
                    if s.sortedToolCalls.isEmpty {
                        Text("无工具调用记录")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.tertiary)
                    } else {
                        let toolLabels = s.sortedToolCalls.prefix(8).map { "\($0.name) ×\($0.count)" }
                        FlowTagsWrap(items: toolLabels, color: accent)
                    }
                }
                .padding(12)
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                .surfaceCard(cornerRadius: 13, tint: amber)
            }

            // 对话摘录预览
            VStack(alignment: .leading, spacing: 7) {
                HStack {
                    Text("对话内容预览")
                        .font(.system(size: 11.5, weight: .semibold))
                    Spacer()
                    Text("日志体积 \(CodexCleanerService.formatBytes(s.fileSizeBytes))")
                        .font(.system(size: 10))
                        .foregroundStyle(.tertiary)
                }

                if transcriptLoading {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text("正在流式提取对话内容…")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 6)
                } else if transcript.isEmpty {
                    Text(s.firstUserPrompt.isEmpty ? "暂无可预览的文本对话（可能是纯工具或系统审核线程）" : s.firstUserPrompt)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                } else {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(Array(transcript.prefix(snapshotMode ? 4 : 24))) { msg in
                            let isUser = msg.role == "user"
                            VStack(alignment: .leading, spacing: 2.5) {
                                HStack(spacing: 5) {
                                    Text(isUser ? "用户" : "Codex")
                                        .font(.system(size: 9.5, weight: .bold))
                                        .foregroundStyle(isUser ? accent : Color.green)
                                    if let ts = msg.timestamp {
                                        Text(AppFormat.time(Date(timeIntervalSince1970: ts)))
                                            .font(.system(size: 9))
                                            .foregroundStyle(.tertiary)
                                    }
                                }
                                Text(msg.text)
                                    .font(.system(size: 11))
                                    .foregroundStyle(.primary.opacity(0.9))
                                    .lineLimit(snapshotMode ? 3 : 8)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .padding(8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(
                                isUser ? accent.opacity(colorScheme == .dark ? 0.14 : 0.08) : Color.primary.opacity(0.04)
                            ))
                        }
                    }
                }
            }
            .padding(12)
            .surfaceCard(cornerRadius: 12)
        }
    }

    private func metaChip(icon: String, text: String, color: Color) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon)
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(color)
            Text(text)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(color == .secondary ? Color.secondary : color)
                .lineLimit(1)
        }
        .padding(.horizontal, 7.5)
        .padding(.vertical, 3)
        .background(
            Capsule()
                .fill(color.opacity(colorScheme == .dark ? 0.16 : 0.10))
                .overlay(Capsule().strokeBorder(color.opacity(0.18), lineWidth: 0.6))
        )
    }

    private func detailMetricBox(icon: String, title: String, value: String, sub: String, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 5.5) {
                ZStack {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(color.opacity(colorScheme == .dark ? 0.22 : 0.13))
                        .frame(width: 20, height: 20)
                    Image(systemName: icon)
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(color)
                }
                Text(title)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Text(value)
                .font(.system(size: 16.5, weight: .heavy, design: .rounded))
                .monospacedDigit()
                .lumoNumericRoll()
                .foregroundStyle(.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
            Text(sub)
                .font(.system(size: 9.5))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.78)
        }
        .padding(14)
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
        .surfaceCard(cornerRadius: 14, tint: color)
        .lumoCardHover(cornerRadius: 14, tint: color)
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

    var body: some View {
        let cols = [GridItem(.adaptive(minimum: 86, maximum: 180), spacing: 5, alignment: .leading)]
        LazyVGrid(columns: cols, alignment: .leading, spacing: 5) {
            ForEach(items, id: \.self) { label in
                Text(label)
                    .font(.system(size: 9.5, weight: .medium, design: .rounded))
                    .foregroundStyle(color)
                    .lineLimit(1)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2.5)
                    .background(Capsule().fill(color.opacity(0.12)))
            }
        }
    }
}

// MARK: - 2. 空间清理（磁盘瘦身与安全垃圾清理）

struct DiskCleanerPaneView: View {
    @ObservedObject var model: AppModel
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.lumoSnapshotMode) private var snapshotMode

    @State private var selectedCategories: Set<CodexCleanCategoryID> = Set(
        CodexCleanCategoryID.allCases.filter(\.defaultSelected)
    )

    private var accent: Color { model.activeSkin.accentColor }
    private let amber = Color(red: 0.92, green: 0.58, blue: 0.12)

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
        VStack(alignment: .leading, spacing: 12) {
            // 顶部总览与保留天数控制栏
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("~/.codex 磁盘占用总览")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                    if let scan = model.diskScanSummary {
                        let chosenBytes = scan.categories
                            .filter { selectedCategories.contains($0.category) }
                            .reduce(Int64(0)) { $0 + $1.reclaimableBytes }
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            Text(CodexCleanerService.formatBytes(scan.totalBytes))
                                .font(.system(size: 24, weight: .bold, design: .rounded))
                                .monospacedDigit()
                            Text("已选可释放 \(CodexCleanerService.formatBytes(chosenBytes))")
                                .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                                .monospacedDigit()
                                .foregroundStyle(chosenBytes > 0 ? Color.green : Color.secondary)
                        }
                    } else {
                        Text(model.diskScanning ? "正在扫描 ~/.codex 空间占用…" : "点击右侧开始扫描")
                            .font(.system(size: 14, weight: .semibold))
                    }
                }

                Spacer(minLength: 8)

                VStack(alignment: .trailing, spacing: 7) {
                    HStack(spacing: 2) {
                        ForEach(retentionOptions, id: \.days) { opt in
                            let sel = model.diskRetentionDays == opt.days
                            Button(action: { model.scanDiskSpace(retentionDays: opt.days) }) {
                                Text(opt.label)
                                    .font(.system(size: 10, weight: sel ? .semibold : .regular))
                                    .lineLimit(1)
                                    .fixedSize()
                                    .foregroundStyle(sel ? Color.primary : Color.secondary)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3.5)
                                    .background(Capsule().fill(sel
                                        ? (colorScheme == .dark ? Color.white.opacity(0.16) : Color.white.opacity(0.95))
                                        : Color.clear))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(2)
                    .background(Capsule().fill(Color.primary.opacity(0.06)))

                    HStack(spacing: 7) {
                        Button(action: { model.scanDiskSpace() }) {
                            Label(model.diskScanning ? "扫描中…" : "重新扫描", systemImage: "arrow.clockwise")
                                .font(.system(size: 11, weight: .medium))
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(model.diskScanning || model.diskCleaning)

                        if let scan = model.diskScanSummary {
                            let targets = scan.categories.filter { selectedCategories.contains($0.category) && $0.reclaimableBytes > 0 }
                            let totalSel = targets.reduce(Int64(0)) { $0 + $1.reclaimableBytes }
                            Button(action: { confirmAndClean(targets, totalBytes: totalSel) }) {
                                Label(
                                    model.diskCleaning ? "清理中…" : "一键释放 \(CodexCleanerService.formatBytes(totalSel))",
                                    systemImage: "sparkles"
                                )
                                .font(.system(size: 11, weight: .semibold))
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(accent)
                            .controlSize(.small)
                            .disabled(targets.isEmpty || model.diskCleaning || model.diskScanning)
                        }
                    }
                }
            }
            .padding(14)
            .surfaceCard(cornerRadius: 13)

            if let status = model.diskActionStatus {
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(Color.green)
                    Text(status)
                        .font(.system(size: 11, weight: .medium))
                }
                .padding(.horizontal, 11)
                .padding(.vertical, 7)
                .surfaceCard(cornerRadius: 10, highlighted: true, tint: .green)
            }

            // 分类占用明细表
            if let scan = model.diskScanSummary {
                let maxCat = max(Int64(1), scan.categories.map(\.totalBytes).max() ?? 1)
                VStack(spacing: 8) {
                    ForEach(scan.categories) { item in
                        cleanerCategoryRow(item, maxBytes: maxCat)
                    }
                }
            }

            // 安全白名单声明条
            HStack(spacing: 6) {
                Image(systemName: "lock.shield.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(Color.green)
                Text("绝对保护清单：auth.json、accounts/、config.toml、AGENTS.md、skills/、plugins/、SQLite 数据库与 .app 程序本体永不删除，且自动跳过最近 10 分钟活跃文件。")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .surfaceCard(cornerRadius: 10)
        }
    }

    private func cleanerCategoryRow(_ item: CodexCleanCategory, maxBytes: Int64) -> some View {
        let isSelected = selectedCategories.contains(item.category)
        let ratio = min(1.0, Double(item.totalBytes) / Double(maxBytes))
        let catColor: Color = item.category == .oldSessions ? amber : accent

        return HStack(spacing: 10) {
            Button(action: {
                if isSelected { selectedCategories.remove(item.category) }
                else { selectedCategories.insert(item.category) }
            }) {
                Image(systemName: isSelected ? "checkmark.square.fill" : "square")
                    .font(.system(size: 15))
                    .foregroundStyle(isSelected ? catColor : .secondary)
            }
            .buttonStyle(.plain)

            Image(systemName: item.category.icon)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(catColor)
                .frame(width: 28, height: 28)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(catColor.opacity(0.13)))

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(item.category.title)
                        .font(.system(size: 12, weight: .semibold))
                    Text("\(item.totalItems) 项")
                        .font(.system(size: 9.5))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 5.5)
                        .padding(.vertical, 1)
                        .background(Capsule().fill(Color.primary.opacity(0.06)))
                }
                Text(item.category.subtitle)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.primary.opacity(0.07))
                        Capsule().fill(catColor.opacity(0.8))
                            .frame(width: max(3, geo.size.width * CGFloat(ratio)))
                    }
                }
                .frame(height: 4)
            }

            Spacer(minLength: 8)

            VStack(alignment: .trailing, spacing: 2) {
                Text(CodexCleanerService.formatBytes(item.totalBytes))
                    .font(.system(size: 12.5, weight: .bold, design: .rounded))
                    .monospacedDigit()
                Text(item.reclaimableBytes > 0 ? "可释 \(CodexCleanerService.formatBytes(item.reclaimableBytes))" : "无可清项")
                    .font(.system(size: 10, weight: .medium, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(item.reclaimableBytes > 0 ? Color.green : Color.secondary)
            }
            .frame(width: 96, alignment: .trailing)

            Button("清理") {
                confirmAndClean([item], totalBytes: item.reclaimableBytes)
            }
            .buttonStyle(.bordered)
            .controlSize(.mini)
            .disabled(item.reclaimableBytes <= 0 || model.diskCleaning)
        }
        .padding(11)
        .surfaceCard(cornerRadius: 14)
        .lumoCardHover(cornerRadius: 14, tint: catColor)
    }

    private func confirmAndClean(_ targets: [CodexCleanCategory], totalBytes: Int64) {
        let names = targets.map(\.category.title).joined(separator: "、")
        let alert = NSAlert()
        alert.messageText = "确认释放 \(CodexCleanerService.formatBytes(totalBytes)) 磁盘空间？"
        alert.informativeText = "将清理以下分类中超过保留期的旧缓存与临时文件：\n\(names)\n\n账号令牌（auth.json）、config.toml、AGENTS.md、技能插件与活跃会话均受保护，不会被修改。"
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

    private var accent: Color { model.activeSkin.accentColor }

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
        VStack(alignment: .leading, spacing: 12) {
            if let status = model.configActionStatus {
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(Color.green)
                    Text(status)
                        .font(.system(size: 11, weight: .medium))
                }
                .padding(.horizontal, 11)
                .padding(.vertical, 7)
                .surfaceCard(cornerRadius: 10, highlighted: true, tint: .green)
            }

            // 1. 默认模型与思考深度卡片
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Label("默认模型与思考深度（config.toml）", systemImage: "cpu.fill")
                        .font(.system(size: 12.5, weight: .semibold))
                    Spacer()
                    if let prov = model.configSnapshot?.modelProvider, !prov.isEmpty {
                        Text("Provider: \(prov)")
                            .font(.system(size: 10, weight: .medium, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(Color.primary.opacity(0.06)))
                    }
                    Button("保存配置") {
                        model.saveCoreModelConfig(model: draftModel, reasoningEffort: draftEffort)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(accent)
                    .controlSize(.small)
                }

                HStack(spacing: 8) {
                    Text("默认模型")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 58, alignment: .leading)
                    if snapshotMode {
                        Text(draftModel.isEmpty ? "gpt-6.3-astra" : draftModel)
                            .font(.system(size: 11.5, design: .monospaced))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.06)))
                    } else {
                        TextField("例如 gpt-5.4 / gpt-6.3-astra", text: $draftModel)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 11.5, design: .monospaced))
                            .frame(width: 190)
                    }
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 4) {
                            ForEach(CodexConfigService.commonModels, id: \.self) { m in
                                let sel = draftModel == m
                                Button(m) { draftModel = m }
                                    .buttonStyle(.plain)
                                    .font(.system(size: 10, weight: sel ? .semibold : .regular, design: .monospaced))
                                    .foregroundStyle(sel ? Color.white : Color.secondary)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 3)
                                    .background(Capsule().fill(sel ? accent : Color.primary.opacity(0.06)))
                            }
                        }
                    }
                }

                HStack(spacing: 8) {
                    Text("思考深度")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 58, alignment: .leading)
                    HStack(spacing: 4) {
                        ForEach(CodexConfigService.reasoningEffortOptions, id: \.value) { opt in
                            let sel = draftEffort.lowercased() == opt.value
                            Button(action: { draftEffort = opt.value }) {
                                Text(opt.label)
                                    .font(.system(size: 10.5, weight: sel ? .semibold : .regular))
                                    .foregroundStyle(sel ? Color.primary : Color.secondary)
                                    .padding(.horizontal, 10)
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
                }
            }
            .padding(13)
            .surfaceCard(cornerRadius: 13)

            // 2. MCP 服务器开关中心
            VStack(alignment: .leading, spacing: 9) {
                HStack {
                    Label("MCP 服务器管理（写回自动备份 config.toml）", systemImage: "puzzlepiece.extension.fill")
                        .font(.system(size: 12.5, weight: .semibold))
                    Spacer()
                    let servers = model.configSnapshot?.mcpServers ?? []
                    let enabledCnt = servers.filter(\.enabled).count
                    Text("已启用 \(enabledCnt) / \(servers.count)")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(.secondary)
                }

                let servers = model.configSnapshot?.mcpServers ?? []
                if servers.isEmpty {
                    Text("当前 ~/.codex/config.toml 中未检测到 [mcp_servers.*] 配置项")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 8)
                } else {
                    let cols = [GridItem(.adaptive(minimum: 250, maximum: 390), spacing: 8)]
                    LazyVGrid(columns: cols, spacing: 8) {
                        ForEach(servers) { srv in
                            HStack(spacing: 8) {
                                VStack(alignment: .leading, spacing: 2.5) {
                                    HStack(spacing: 5) {
                                        Text(srv.name)
                                            .font(.system(size: 11.5, weight: .semibold))
                                            .lineLimit(1)
                                        Text(srv.transport)
                                            .font(.system(size: 8.5, weight: .semibold))
                                            .foregroundStyle(srv.transport == "HTTP" ? Color.purple : accent)
                                            .padding(.horizontal, 5)
                                            .padding(.vertical, 1)
                                            .background(Capsule().fill((srv.transport == "HTTP" ? Color.purple : accent).opacity(0.13)))
                                    }
                                    Text(srv.target)
                                        .font(.system(size: 9.5, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                }
                                Spacer(minLength: 4)
                                if snapshotMode {
                                    Text(srv.enabled ? "已开启" : "已停用")
                                        .font(.system(size: 9.5, weight: .semibold))
                                        .foregroundStyle(srv.enabled ? Color.white : Color.secondary)
                                        .padding(.horizontal, 7)
                                        .padding(.vertical, 2.5)
                                        .background(Capsule().fill(srv.enabled ? Color.green : Color.primary.opacity(0.08)))
                                } else {
                                    Toggle("", isOn: Binding(
                                        get: { srv.enabled },
                                        set: { model.setMcpServerEnabled(srv.name, enabled: $0) }
                                    ))
                                    .labelsHidden()
                                    .toggleStyle(.switch)
                                    .controlSize(.mini)
                                }
                            }
                            .padding(10)
                            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.04)))
                            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.primary.opacity(0.07), lineWidth: 0.6))
                        }
                    }
                }
            }
            .padding(13)
            .surfaceCard(cornerRadius: 13)

            // 3. 全局 AGENTS.md 编辑器 + 模板预设
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Label("全局 AGENTS.md 规则", systemImage: "doc.text.fill")
                        .font(.system(size: 12.5, weight: .semibold))
                    Text("\(draftAgents.count) 字符 · ≈\(max(0, draftAgents.count / 3)) tokens")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("保存 AGENTS.md") {
                        model.saveAgentsMarkdown(draftAgents)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(accent)
                    .controlSize(.small)
                }

                HStack(spacing: 6) {
                    Text("一键追加模板:")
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
                        .frame(minHeight: 150, maxHeight: 240)
                        .padding(4)
                        .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.04)))
                        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.6))
                }
            }
            .padding(13)
            .surfaceCard(cornerRadius: 13)
        }
    }
}

// MARK: - 4. 系统体检（进程 / 残留锁 / 账号错位 / Worktree 一键急救）

struct HealthCheckPaneView: View {
    @ObservedObject var model: AppModel
    var onNavigate: (DashboardViewMode) -> Void
    @Environment(\.lumoSnapshotMode) private var snapshotMode

    private var accent: Color { model.activeSkin.accentColor }
    private let amber = Color(red: 0.92, green: 0.58, blue: 0.12)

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

    private var healthContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let rep = model.healthReport {
                let scoreColor: Color = rep.score >= 90 ? .green : (rep.score >= 70 ? amber : .red)
                HStack(spacing: 14) {
                    ZStack {
                        RadarSweepRing(color: scoreColor, size: 70)
                        CockpitEnergyRing(
                            percentage: rep.score,
                            label: "健康分",
                            accent: scoreColor,
                            secondaryAccent: scoreColor.opacity(0.72),
                            size: 56,
                            lineWidth: 5.5
                        )
                    }

                    VStack(alignment: .leading, spacing: 3) {
                        Text(rep.overallStatusText)
                            .font(.system(size: 16, weight: .bold))
                        Text("体检时间：\(AppFormat.time(rep.checkedAt)) · 共检查 \(rep.items.count) 项运行与目录状态")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }

                    Spacer()

                    Button(action: { model.runHealthCheck() }) {
                        Label(model.healthChecking ? "体检中…" : "重新体检", systemImage: "stethoscope")
                            .font(.system(size: 11, weight: .semibold))
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(accent)
                    .controlSize(.small)
                    .disabled(model.healthChecking)
                }
                .padding(15)
                .surfaceCard(cornerRadius: 16, highlighted: rep.issueCount > 0, tint: rep.issueCount > 0 ? .red : accent)
                .lumoStagger(index: 0)

                if let status = model.healthActionStatus {
                    HStack(spacing: 6) {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(Color.green)
                        Text(status)
                            .font(.system(size: 11, weight: .medium))
                    }
                    .padding(.horizontal, 11)
                    .padding(.vertical, 7)
                    .surfaceCard(cornerRadius: 10, highlighted: true, tint: .green)
                }

                VStack(spacing: 8) {
                    ForEach(rep.items) { item in
                        healthItemRow(item)
                    }
                }
            } else {
                VStack(spacing: 10) {
                    ProgressView()
                    Text("正在执行 1 秒全项体检（进程 / 锁文件 / Worktree / 账号同步 / 缓存）…")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 220)
            }
        }
    }

    private func healthItemRow(_ item: HealthCheckItem) -> some View {
        let color: Color = item.severity == .ok ? .green : (item.severity == .warning ? amber : .red)
        let icon: String = item.severity == .ok ? "checkmark.circle.fill"
            : (item.severity == .warning ? "exclamationmark.triangle.fill" : "xmark.octagon.fill")

        return HStack(spacing: 11) {
            Image(systemName: icon)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(color)
                .frame(width: 24)

            VStack(alignment: .leading, spacing: 2.5) {
                Text(item.title)
                    .font(.system(size: 12.5, weight: .semibold))
                Text(item.detail)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 8)

            if let label = item.fixLabel {
                Button(label) {
                    switch item.fixKind {
                    case .jumpToCleaner: onNavigate(.cleaner)
                    case .jumpToAccounts: onNavigate(.poolGrid)
                    default: model.applyHealthFix(item.fixKind)
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(color)
                .controlSize(.small)
                .fixedSize()
            } else {
                Text("正常")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Color.green)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(Color.green.opacity(0.12)))
            }
        }
        .padding(12)
        .surfaceCard(cornerRadius: 14, highlighted: item.severity == .issue, tint: item.severity == .issue ? .red : nil)
        .lumoCardHover(cornerRadius: 14, tint: color)
    }
}

// MARK: - 5. 原生宽屏桌面端偏好设置页面（告别窄弹窗嵌套，铺满主窗口舒展排版）

struct DesktopSettingsPaneView: View {
    @ObservedObject var model: AppModel
    var onOpenSkinStore: (() -> Void)? = nil
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.lumoSnapshotMode) private var snapshotMode

    private var accent: Color { model.activeSkin.accentColor }
    private let amber = Color(red: 0.92, green: 0.58, blue: 0.12)

    var body: some View {
        Group {
            if snapshotMode {
                settingsContent
                    .padding(16)
            } else {
                ScrollView(.vertical, showsIndicators: true) {
                    settingsContent
                        .padding(16)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private var settingsContent: some View {
        VStack(alignment: .leading, spacing: 14) {
            // 1. 外观与一键换肤（6 张主题预览卡片铺满横排）
            appearanceAndSkinCard

            // 2. 双列核心自动化卡片（免重启无感切号 + 每日定时自动唤醒）
            HStack(alignment: .top, spacing: 12) {
                seamlessAutomationCard
                    .frame(maxWidth: .infinity, alignment: .top)
                dailyWakeUpCard
                    .frame(maxWidth: .infinity, alignment: .top)
            }

            // 3. 双列系统集成与提醒更新卡片（全部清晰展开，无需折叠隐藏）
            HStack(alignment: .top, spacing: 12) {
                systemAndCliCard
                    .frame(maxWidth: .infinity, alignment: .top)
                alertsAndUpdateCard
                    .frame(maxWidth: .infinity, alignment: .top)
            }
        }
    }

    // MARK: Section 1 — Appearance & 6-Theme Gallery

    private var appearanceAndSkinCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: "paintpalette.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(accent)
                    .frame(width: 28, height: 28)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(accent.opacity(0.14)))

                VStack(alignment: .leading, spacing: 1.5) {
                    Text("外观与一键换肤")
                        .font(.system(size: 13, weight: .semibold))
                    Text("当前：\(model.activeSkin.name)（\(model.activeSkin.subtitle)）· 菜单栏与主窗口实时同步，零重启生效")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                }

                Spacer(minLength: 8)

                if let onOpenSkinStore {
                    Button(action: onOpenSkinStore) {
                        Label("皮肤商店（+\(model.storeCatalogSkins.count)套）", systemImage: "arrow.down.circle.fill")
                            .font(.system(size: 10.5, weight: .semibold))
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(accent)
                    .controlSize(.small)
                }

                HStack(spacing: 2) {
                    ForEach(AppAppearanceMode.allCases) { mode in
                        let sel = model.appearanceMode == mode
                        Button(action: { model.setAppearanceMode(mode) }) {
                            HStack(spacing: 4) {
                                Image(systemName: mode.icon)
                                    .font(.system(size: 10, weight: sel ? .semibold : .regular))
                                Text(mode.title)
                                    .font(.system(size: 10.5, weight: sel ? .semibold : .regular))
                            }
                            .foregroundStyle(sel ? Color.primary : Color.secondary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4.5)
                            .background(
                                Capsule().fill(sel
                                    ? (colorScheme == .dark ? Color.white.opacity(0.18) : Color.white.opacity(0.95))
                                    : Color.clear)
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(2.5)
                .background(Capsule().fill(Color.primary.opacity(0.06)))
                .fixedSize()
            }

            HStack(spacing: 9) {
                ForEach(model.allInstalledSkins.prefix(6)) { skin in
                    let sel = model.activeSkin.id == skin.id
                    Button(action: {
                        withAnimation(.easeOut(duration: 0.16)) {
                            model.selectSkin(skin)
                        }
                    }) {
                        VStack(alignment: .leading, spacing: 6) {
                            ZStack(alignment: .topTrailing) {
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(skin.swatchGradient)
                                    .frame(height: 30)
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                                            .strokeBorder(Color.white.opacity(0.28), lineWidth: 0.6)
                                    )
                                if sel {
                                    Image(systemName: "checkmark.circle.fill")
                                        .font(.system(size: 12, weight: .bold))
                                        .foregroundStyle(.white)
                                        .shadow(color: Color.black.opacity(0.28), radius: 2, y: 1)
                                        .padding(4)
                                }
                            }
                            VStack(alignment: .leading, spacing: 1) {
                                Text(skin.name)
                                    .font(.system(size: 11, weight: sel ? .bold : .semibold))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                Text(skin.subtitle)
                                    .font(.system(size: 9.5))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            RoundedRectangle(cornerRadius: 11, style: .continuous)
                                .fill(sel
                                    ? skin.accentColor.opacity(colorScheme == .dark ? 0.16 : 0.09)
                                    : Color.primary.opacity(colorScheme == .dark ? 0.045 : 0.03))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 11, style: .continuous)
                                .strokeBorder(sel ? skin.accentColor : Color.primary.opacity(0.08), lineWidth: sel ? 1.5 : 0.6)
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(14)
        .surfaceCard(cornerRadius: 14)
    }

    // MARK: Section 2A — Seamless Hot Switch & Auto Relay

    private var seamlessAutomationCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: "bolt.horizontal.circle.fill")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(model.isSeamlessHotSwitchActive ? Color.green : accent)
                    .frame(width: 28, height: 28)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill((model.isSeamlessHotSwitchActive ? Color.green : accent).opacity(0.14)))

                VStack(alignment: .leading, spacing: 2) {
                    Text("免重启无感切号")
                        .font(.system(size: 13, weight: .semibold))
                    Text("首次开启需重启一次 Codex，接入后零重启切号并支持自动调度")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: 6)
                settingsToggle(isOn: Binding(get: { model.seamlessModeEnabled }, set: { model.setSeamlessModeEnabled($0) }))
            }

            Divider().overlay(Color.primary.opacity(0.06))

            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Text("调度策略")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                    Spacer()
                    HStack(spacing: 3) {
                        ForEach(AutoRelayStrategy.allCases, id: \.self) { strat in
                            let sel = model.autoRelayStrategy == strat
                            Button(action: { model.setAutoRelayStrategy(strat) }) {
                                Text(strat.title)
                                    .font(.system(size: 10.5, weight: sel ? .semibold : .regular))
                                    .foregroundStyle(sel ? Color.white : Color.primary.opacity(0.8))
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 3.5)
                                    .background(Capsule().fill(sel ? Color.green : Color.primary.opacity(0.065)))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                Text(model.autoRelayStrategy.shortHint)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)

                HStack(spacing: 7) {
                    Circle()
                        .fill(model.isSeamlessHotSwitchActive ? Color.green : (model.seamlessModeEnabled ? amber : Color.secondary.opacity(0.4)))
                        .frame(width: 6.5, height: 6.5)
                    Text(model.autoRelayStatusText
                         ?? (model.isSeamlessHotSwitchActive
                             ? "已接入 127.0.0.1:\(model.seamlessEngine.port) · 防风控限频守护中"
                             : (model.seamlessModeEnabled ? "尚未连接桌面端 · 点击右侧接入（会重启一次 Codex）" : "未开启无感通道，当前采用常规切号模式")))
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                    Spacer(minLength: 4)
                    if model.seamlessModeEnabled && !model.isSeamlessHotSwitchActive {
                        Button("立即接入") { model.setSeamlessModeEnabled(true) }
                            .buttonStyle(.borderedProminent)
                            .tint(accent)
                            .controlSize(.small)
                    }
                }
                .padding(9)
                .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.primary.opacity(0.04)))
            }
            .opacity(model.seamlessModeEnabled ? 1.0 : 0.65)
        }
        .padding(14)
        .surfaceCard(cornerRadius: 14)
    }

    // MARK: Section 2B — Daily Scheduled Wake-Up

    private var dailyWakeUpCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: "alarm.fill")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(model.dailyWakeUpEnabled ? amber : .secondary)
                    .frame(width: 28, height: 28)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill((model.dailyWakeUpEnabled ? amber : Color.secondary).opacity(0.14)))

                VStack(alignment: .leading, spacing: 2) {
                    Text("每日定时自动唤醒")
                        .font(.system(size: 13, weight: .semibold))
                    Text(model.dailyWakeUpEnabled
                         ? "每天 \(model.dailyWakeUpTimeFormatted) 轻触额度 · 下次 \(model.nextWakeUpLabel)"
                         : "按设定时刻提前启动 5 小时窗口倒计时并提醒使用")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: 6)
                settingsToggle(isOn: Binding(get: { model.dailyWakeUpEnabled }, set: { model.setDailyWakeUpEnabled($0) }))
            }

            Divider().overlay(Color.primary.opacity(0.06))

            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 5) {
                    Text("唤醒时间")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                    Spacer()
                    let presets: [(id: String, h: Int, m: Int)] = [("07:00", 7, 0), ("08:00", 8, 0), ("09:00", 9, 0)]
                    ForEach(presets, id: \.id) { preset in
                        let sel = model.dailyWakeUpHour == preset.h && model.dailyWakeUpMinute == preset.m
                        Button(action: { model.setDailyWakeUpTime(hour: preset.h, minute: preset.m) }) {
                            Text(preset.id)
                                .font(.system(size: 10.5, weight: sel ? .semibold : .regular, design: .rounded))
                                .monospacedDigit()
                                .foregroundStyle(sel ? Color.white : Color.primary.opacity(0.8))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3.5)
                                .background(Capsule().fill(sel ? amber : Color.primary.opacity(0.065)))
                        }
                        .buttonStyle(.plain)
                    }
                    if snapshotMode {
                        Text(model.dailyWakeUpTimeFormatted)
                            .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                            .monospacedDigit()
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3.5)
                            .background(Capsule().fill(Color.primary.opacity(0.07)))
                    } else {
                        Menu {
                            ForEach(0..<24, id: \.self) { hour in
                                ForEach([0, 30], id: \.self) { minute in
                                    let tLabel = String(format: "%02d:%02d", hour, minute)
                                    Button(action: { model.setDailyWakeUpTime(hour: hour, minute: minute) }) {
                                        Text(model.dailyWakeUpHour == hour && model.dailyWakeUpMinute == minute ? "✓ \(tLabel)" : tLabel)
                                    }
                                }
                            }
                        } label: {
                            HStack(spacing: 3) {
                                Text(model.dailyWakeUpTimeFormatted)
                                    .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                                    .monospacedDigit()
                                Image(systemName: "chevron.up.chevron.down")
                                    .font(.system(size: 8, weight: .semibold))
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3.5)
                            .background(Capsule().fill(Color.primary.opacity(0.07)))
                        }
                        .menuStyle(.borderlessButton)
                        .fixedSize()
                    }
                }

                HStack(spacing: 8) {
                    HStack(spacing: 2) {
                        ForEach(WakeUpTargetScope.allCases, id: \.self) { scope in
                            let sel = model.dailyWakeUpScope == scope
                            Button(action: { model.setDailyWakeUpScope(scope) }) {
                                Text(scope.shortLabel)
                                    .font(.system(size: 10.5, weight: sel ? .semibold : .regular))
                                    .foregroundStyle(sel ? Color.primary : Color.secondary)
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 3.5)
                                    .background(Capsule().fill(sel
                                        ? (colorScheme == .dark ? Color.white.opacity(0.18) : Color.white.opacity(0.95))
                                        : Color.clear))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(2)
                    .background(Capsule().fill(Color.primary.opacity(0.06)))

                    Spacer()

                    Button(action: { model.triggerWakeUpNow() }) {
                        Label(model.isWakingUp ? "唤醒中…" : "立即唤醒", systemImage: "bolt.fill")
                            .font(.system(size: 10.5, weight: .semibold))
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(amber)
                    .controlSize(.small)
                    .disabled(model.isWakingUp || model.accounts.isEmpty)
                }

                HStack(spacing: 7) {
                    Circle()
                        .fill(model.dailyWakeUpEnabled ? amber : Color.secondary.opacity(0.4))
                        .frame(width: 6.5, height: 6.5)
                    Text(model.dailyWakeUpLastStatus.map { "最近记录：\($0)" } ?? "暂未执行唤醒 · 点击上方按钮可随时立即测试")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }
                .padding(9)
                .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.primary.opacity(0.04)))
            }
            .opacity(model.dailyWakeUpEnabled ? 1.0 : 0.65)
        }
        .padding(14)
        .surfaceCard(cornerRadius: 14)
    }

    // MARK: Section 3A — System Integration & CLI

    private var systemAndCliCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "macwindow")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(accent)
                Text("系统集成与终端")
                    .font(.system(size: 12.5, weight: .semibold))
            }
            .padding(.bottom, 8)

            desktopToggleRow(
                icon: "power",
                title: "登录时自动启动",
                subtitle: "开机后静默常驻顶部菜单栏，持续守护号池与定时唤醒",
                isOn: Binding(get: { model.loginItemEnabled }, set: { model.setLoginItem($0) })
            )
            rowDivider
            desktopToggleRow(
                icon: "command",
                title: "全局快捷键 ⌘⇧C",
                subtitle: "在任意应用界面一键呼出或收起账号面板",
                isOn: Binding(get: { model.globalHotkeyEnabled }, set: { model.setGlobalHotkey($0) })
            )
            rowDivider
            desktopToggleRow(
                icon: "arrow.triangle.2.circlepath",
                title: "普通模式切号后自动重启桌面端",
                subtitle: "仅在未开启无感切号通道时生效，确保新凭据立即加载",
                isOn: Binding(get: { model.autoRestart }, set: { model.setAutoRestart($0) })
            )
            rowDivider

            HStack(spacing: 10) {
                Image(systemName: "terminal")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 24, height: 24)
                    .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.primary.opacity(0.06)))
                VStack(alignment: .leading, spacing: 1.5) {
                    Text("Codex CLI 终端环境")
                        .font(.system(size: 12, weight: .medium))
                    Text(model.cliInfo.statusSummary)
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 6)
                Button(model.cliInfo.isInstalled ? "启动终端" : "安装指引") {
                    model.openCodexCLI()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
            .padding(.top, 9)
        }
        .padding(14)
        .surfaceCard(cornerRadius: 14)
    }

    // MARK: Section 3B — Alerts & Software Update

    private var alertsAndUpdateCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "bell.badge.fill")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(amber)
                Text("通知提醒与软件更新")
                    .font(.system(size: 12.5, weight: .semibold))
            }
            .padding(.bottom, 8)

            desktopToggleRow(
                icon: "sparkles",
                title: "Tibo 全员重置提醒",
                subtitle: "官方发布全员回满预告或正式生效时推送系统通知",
                isOn: Binding(get: { model.tiboRemindersEnabled }, set: { model.setTiboReminders($0) })
            )
            rowDivider
            desktopToggleRow(
                icon: "exclamationmark.triangle",
                title: "低额度切号提醒",
                subtitle: "当前账号剩余 ≤ 10% 时发送通知并推荐充裕备用号",
                isOn: Binding(get: { model.lowQuotaAlertsEnabled }, set: { model.setLowQuotaAlerts($0) })
            )
            rowDivider
            desktopToggleRow(
                icon: "arrow.down.circle",
                title: "后台自动检查更新",
                subtitle: "静默拉取并校验签名更新包，点击或下次启动自动升级",
                isOn: Binding(get: { model.autoCheckUpdates }, set: { model.setAutoCheckUpdates($0) })
            )
            rowDivider

            HStack(spacing: 10) {
                Image(systemName: "shippingbox")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(accent)
                    .frame(width: 24, height: 24)
                    .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(accent.opacity(0.12)))
                VStack(alignment: .leading, spacing: 1.5) {
                    Text("软件版本 v\(UpdateService.currentVersion)")
                        .font(.system(size: 12, weight: .semibold))
                    Text(model.updateStatusText ?? (model.readyUpdateVersion.map { "v\($0) 已下载校验完成" } ?? "当前已是最新版本"))
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 6)
                if model.readyUpdateVersion != nil {
                    Button("立即更新") { model.installReadyUpdateIfAvailable() }
                        .buttonStyle(.borderedProminent)
                        .tint(accent)
                        .controlSize(.small)
                } else {
                    Button(model.isCheckingUpdate ? "检查中…" : "检查更新") {
                        model.checkForUpdates(userInitiated: true)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(model.isCheckingUpdate || model.isDownloadingUpdate)
                }
            }
            .padding(.top, 9)
        }
        .padding(14)
        .surfaceCard(cornerRadius: 14)
    }

    // MARK: Shared Row Helpers

    private func desktopToggleRow(icon: String, title: String, subtitle: String, isOn: Binding<Bool>) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 24, height: 24)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.primary.opacity(0.06)))
            VStack(alignment: .leading, spacing: 1.5) {
                Text(title)
                    .font(.system(size: 12, weight: .medium))
                Text(subtitle)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            settingsToggle(isOn: isOn)
        }
        .padding(.vertical, 8)
    }

    @ViewBuilder
    private func settingsToggle(isOn: Binding<Bool>) -> some View {
        if snapshotMode {
            Text(isOn.wrappedValue ? "开" : "关")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(isOn.wrappedValue ? Color.white : Color.secondary)
                .padding(.horizontal, 9)
                .padding(.vertical, 3)
                .background(Capsule().fill(isOn.wrappedValue ? accent : Color.primary.opacity(0.09)))
        } else {
            Toggle("", isOn: isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
        }
    }

    private var rowDivider: some View {
        Divider().overlay(Color.primary.opacity(0.06))
    }
}

// MARK: - 6. 皮肤中心与可下载皮肤商店（内置 6 套 + 云端 8 套免费皮肤包一键下载安装 + 自定义壁纸 + 导入/导出）

struct SkinCenterPaneView: View {
    @ObservedObject var model: AppModel
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.lumoSnapshotMode) private var snapshotMode

    @State private var activeTab: Int = 0 // 0 = GPT Codex 官方皮肤（默认首屏）, 1 = 本工具外观皮肤
    @State private var selectedCategory: String = "全部"
    @State private var showImportV1Sheet: Bool = false
    @State private var importV1Name: String = ""
    @State private var importV1Code: String = ""

    private var accent: Color { model.activeSkin.accentColor }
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
            if snapshotMode {
                VStack(alignment: .leading, spacing: 12) {
                    skinModeSwitcherBar
                    if activeTab == 0 {
                        codexSkinsCenterContent
                    } else {
                        skinCenterContent
                    }
                }
                .padding(16)
            } else {
                ScrollView(.vertical, showsIndicators: true) {
                    VStack(alignment: .leading, spacing: 12) {
                        skinModeSwitcherBar
                        if activeTab == 0 {
                            codexSkinsCenterContent
                        } else {
                            skinCenterContent
                        }
                    }
                    .padding(16)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onAppear {
            if !snapshotMode {
                model.refreshCodexSkinStore()
                model.refreshSkinCatalog()
            }
        }
    }

    private var skinModeSwitcherBar: some View {
        HStack(spacing: 10) {
            HStack(spacing: 3) {
                Button(action: { activeTab = 0 }) {
                    HStack(spacing: 5) {
                        Image(systemName: "sparkles.rectangle.stack.fill")
                            .font(.system(size: 11, weight: .semibold))
                        Text("GPT Codex 官方皮肤")
                            .font(.system(size: 11.5, weight: activeTab == 0 ? .semibold : .medium))
                    }
                    .foregroundStyle(activeTab == 0 ? Color.white : Color.secondary)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Capsule().fill(activeTab == 0 ? accent : Color.clear))
                }
                .buttonStyle(.plain)

                Button(action: { activeTab = 1 }) {
                    HStack(spacing: 5) {
                        Image(systemName: "macwindow")
                            .font(.system(size: 11, weight: .semibold))
                        Text("本工具外观皮肤")
                            .font(.system(size: 11.5, weight: activeTab == 1 ? .semibold : .medium))
                    }
                    .foregroundStyle(activeTab == 1 ? Color.white : Color.secondary)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Capsule().fill(activeTab == 1 ? accent : Color.clear))
                }
                .buttonStyle(.plain)
            }
            .padding(3)
            .background(Capsule().fill(Color.primary.opacity(0.065)))

            Spacer()

            Text(activeTab == 0
                 ? "官方 config.toml [desktop] + codex-theme-v1 协议 · 零改包、零封号风险"
                 : "支持自选毛玻璃壁纸与 .lumoskin.json 皮肤包")
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
    }

    // MARK: - Tab 0: Official GPT Codex Desktop Skins Store

    private var codexSkinsCenterContent: some View {
        VStack(alignment: .leading, spacing: 14) {
            codexCurrentThemeHeroCard

            if showImportV1Sheet {
                codexImportV1Card
            }

            if let status = model.codexSkinStatus {
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color.green)
                    Text(status)
                        .font(.system(size: 11, weight: .medium))
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 11)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .surfaceCard(cornerRadius: 10, highlighted: true, tint: .green)
            }

            // 已安装 Codex 皮肤（内置 6 套 + 已下载/导入）
            VStack(alignment: .leading, spacing: 9) {
                HStack {
                    Label("已安装 Codex 皮肤（\(model.allInstalledCodexPacks.count) 套）", systemImage: "checkmark.seal.fill")
                        .font(.system(size: 13, weight: .semibold))
                    Spacer()
                    Text("点「应用到 Codex」写入官方配置，或点「口令」在 Codex 设置→外观→导入直接粘贴")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                }

                let cols = [GridItem(.adaptive(minimum: 205, maximum: 280), spacing: 10)]
                LazyVGrid(columns: cols, spacing: 10) {
                    ForEach(model.allInstalledCodexPacks) { pack in
                        codexThemePackCard(pack: pack, isStoreCard: false)
                    }
                }
            }

            // 云端精选 Codex 皮肤商店（免费下载安装）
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

                let storeCols = [GridItem(.adaptive(minimum: 205, maximum: 280), spacing: 10)]
                LazyVGrid(columns: storeCols, spacing: 10) {
                    ForEach(filteredCodexStorePacks) { pack in
                        codexThemePackCard(pack: pack, isStoreCard: true)
                    }
                }
            }
        }
    }

    private var codexCurrentThemeHeroCard: some View {
        let cur = model.codexDesktopTheme
        let curPack = cur.matchedPackId.flatMap { id in model.allInstalledCodexPacks.first(where: { $0.id == id }) }
            ?? CodexThemePack(
                id: "current", name: cur.matchedPackName ?? "当前 Codex 外观", subtitle: "",
                category: "", author: "", version: "1.0",
                variant: cur.appearanceTheme == "light" ? "light" : "dark",
                codeThemeId: cur.codeThemeId,
                accent: cur.accent ?? "#339CFF",
                surface: cur.surface ?? (cur.appearanceTheme == "light" ? "#FFFFFF" : "#181818"),
                ink: cur.ink ?? (cur.appearanceTheme == "light" ? "#1A1C1F" : "#FFFFFF"),
                contrast: 58, opaqueWindows: true,
                diffAdded: "#40C977", diffRemoved: "#FA423E", skill: "#AD7BF9",
                badgeText: nil, downloadUrl: nil
            )

        return HStack(spacing: 14) {
            MiniCodexPreview(pack: curPack)
                .frame(width: 152, height: 90)

            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Text(cur.matchedPackName ?? "Codex 官方当前配置")
                        .font(.system(size: 15.5, weight: .bold))
                    Text("代码高亮: \(cur.codeThemeId)")
                        .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(accent)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(accent.opacity(0.14)))
                    Text(cur.appearanceTheme == "light" ? "浅色" : (cur.appearanceTheme == "dark" ? "暗黑" : "跟随系统"))
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(Color.primary.opacity(0.06)))
                }

                Text("直接管理你本机 ChatGPT / Codex 桌面端的官方界面与代码配色（~/.codex/config.toml），写前自动备份。")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)

                HStack(spacing: 8) {
                    Button(action: { model.restartCodexDesktopForSkin() }) {
                        Label("重启 Codex 立即生效", systemImage: "arrow.triangle.2.circlepath")
                            .font(.system(size: 10.5, weight: .semibold))
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(accent)
                    .controlSize(.small)

                    Button(action: { withAnimation(.easeOut(duration: 0.15)) { showImportV1Sheet.toggle() } }) {
                        Label("导入 codex-theme-v1 口令", systemImage: "square.and.arrow.down")
                            .font(.system(size: 10.5, weight: .medium))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    Button("恢复官方默认") { model.resetCodexDesktopThemeToDefault() }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                }
                .padding(.top, 2)
            }

            Spacer(minLength: 0)
        }
        .padding(14)
        .surfaceCard(cornerRadius: 14, highlighted: true, tint: accent)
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

        return VStack(alignment: .leading, spacing: 8) {
            ZStack(alignment: .topTrailing) {
                MiniCodexPreview(pack: pack)
                    .frame(height: 88)
                if isApplied {
                    Label("Codex 已应用", systemImage: "checkmark.circle.fill")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2.5)
                        .background(Capsule().fill(pack.accentColor))
                        .padding(6)
                } else if let badge = pack.badgeText {
                    Text(badge)
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6.5)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(Color.black.opacity(0.50)))
                        .padding(6)
                }
            }

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Text(pack.name)
                        .font(.system(size: 12, weight: .semibold))
                        .lineLimit(1)
                    Spacer(minLength: 2)
                    Text(pack.isDark ? "暗黑" : "浅色")
                        .font(.system(size: 9, weight: .medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Capsule().fill(Color.primary.opacity(0.06)))
                }
                Text(pack.subtitle)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            HStack(spacing: 5) {
                if isInstalled {
                    Button(action: { model.applyCodexDesktopPack(pack) }) {
                        Text(isApplied ? "重新写入 Codex" : "应用到 Codex")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(pack.accentColor)
                    .controlSize(.small)
                } else {
                    Button(action: { model.downloadAndApplyCodexPack(pack, applyNow: true) }) {
                        Label(isDownloading ? "下载中…" : "下载并安装", systemImage: "arrow.down.circle.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(pack.accentColor)
                    .controlSize(.small)
                    .disabled(isDownloading)
                }

                Button(action: { model.copyCodexThemeV1String(pack) }) {
                    Image(systemName: "doc.on.doc")
                        .font(.system(size: 10))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help("复制官方 codex-theme-v1 口令（在 Codex 设置→外观→导入直接粘贴，零重启生效）")

                if !isStoreCard && !pack.isBuiltIn {
                    Button(action: { model.uninstallCodexCustomPack(pack) }) {
                        Image(systemName: "trash")
                            .font(.system(size: 10))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .help("卸载该已下载皮肤包")
                }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .surfaceCard(cornerRadius: 15, highlighted: isApplied, tint: isApplied ? pack.accentColor : nil)
        .lumoCardHover(cornerRadius: 15, tint: pack.accentColor)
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

/// 真实还原 GPT Codex 桌面端效果的迷你预览图（展示 surface 底色、ink 文字色、accent 高亮按钮、diffAdded/diffRemoved 代码差异与 skill 技能标签色）
private struct MiniCodexPreview: View {
    let pack: CodexThemePack

    var body: some View {
        ZStack {
            pack.surfaceColor
            HStack(spacing: 5) {
                // 模拟 Codex 左侧线程列表
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 2.5) {
                        Circle().fill(Color.red.opacity(0.8)).frame(width: 4, height: 4)
                        Circle().fill(Color.yellow.opacity(0.8)).frame(width: 4, height: 4)
                        Circle().fill(Color.green.opacity(0.8)).frame(width: 4, height: 4)
                    }
                    RoundedRectangle(cornerRadius: 2).fill(pack.accentColor.opacity(0.85)).frame(height: 5.5)
                    RoundedRectangle(cornerRadius: 2).fill(pack.inkColor.opacity(0.22)).frame(height: 4)
                    RoundedRectangle(cornerRadius: 2).fill(pack.inkColor.opacity(0.15)).frame(height: 4)
                    Spacer()
                    RoundedRectangle(cornerRadius: 2).fill(pack.skillColor.opacity(0.7)).frame(width: 22, height: 4)
                }
                .padding(5)
                .frame(width: 38)
                .background(pack.inkColor.opacity(pack.isDark ? 0.05 : 0.04))
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))

                // 模拟 Codex 对话 + 代码 Diff + Skill 徽标
                VStack(alignment: .leading, spacing: 4.5) {
                    // 用户气泡与技能标签
                    HStack(spacing: 4) {
                        RoundedRectangle(cornerRadius: 3).fill(pack.inkColor.opacity(0.75)).frame(width: 42, height: 5)
                        RoundedRectangle(cornerRadius: 3).fill(pack.skillColor.opacity(0.85)).frame(width: 24, height: 5)
                        Spacer()
                    }
                    // 代码块 + Diff 绿增红删
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 3) {
                            RoundedRectangle(cornerRadius: 1.5).fill(pack.diffAddedColor).frame(width: 6, height: 4)
                            RoundedRectangle(cornerRadius: 1.5).fill(pack.diffAddedColor.opacity(0.45)).frame(height: 4)
                        }
                        HStack(spacing: 3) {
                            RoundedRectangle(cornerRadius: 1.5).fill(pack.diffRemovedColor).frame(width: 6, height: 4)
                            RoundedRectangle(cornerRadius: 1.5).fill(pack.diffRemovedColor.opacity(0.40)).frame(width: 56, height: 4)
                        }
                        RoundedRectangle(cornerRadius: 1.5).fill(pack.inkColor.opacity(0.24)).frame(width: 68, height: 3.5)
                    }
                    .padding(5)
                    .background(pack.inkColor.opacity(pack.isDark ? 0.06 : 0.045))
                    .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))

                    Spacer(minLength: 0)

                    // 底部输入框与发送高亮按钮
                    HStack(spacing: 4) {
                        RoundedRectangle(cornerRadius: 3).fill(pack.inkColor.opacity(0.10)).frame(height: 11)
                        RoundedRectangle(cornerRadius: 3).fill(pack.accentColor).frame(width: 18, height: 11)
                    }
                }
                .padding(.vertical, 2)
            }
            .padding(6)
        }
        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(pack.accentColor.opacity(0.38), lineWidth: 0.9)
        )
    }
}


