import SwiftUI
import AppKit

enum DashboardViewMode: String, CaseIterable, Identifiable {
    case workbench = "工作台"
    case poolGrid = "号池管理"
    case analytics = "账单分析"
    case sessions = "会话记录"
    case cleaner = "空间清理"
    case config = "配置中心"
    case health = "系统体检"
    case skins = "皮肤中心"
    case settings = "偏好设置"

    var id: String { rawValue }

    var icon: String {
        switch self {
        case .workbench: return "bolt.circle.fill"
        case .poolGrid: return "square.grid.3x2.fill"
        case .analytics: return "chart.pie.fill"
        case .sessions: return "text.bubble.fill"
        case .cleaner: return "internaldrive.fill"
        case .config: return "wrench.and.screwdriver.fill"
        case .health: return "stethoscope"
        case .skins: return "paintpalette.fill"
        case .settings: return "gearshape.fill"
        }
    }
}

enum AccountFilterTab: String, CaseIterable {
    case all = "全部"
    case available = "可用"
    case exhausted = "已耗尽"
    case relogin = "需重登"
}

enum AccountSortOption: String, CaseIterable {
    case resetSoonest = "最快重置"
    case numberOrder = "默认顺位"
    case highestQuota = "余量最多"
}

/// macOS 独立主窗口仪表盘（原生 Apple Liquid Glass 左侧导航栏 + 工作台/号池/设置三视图）：
/// - 左侧导航栏：工作台、号池管理（带账号数量角标）、偏好设置，底部常驻账号池总余量与简光署名；
/// - 工作台：左账号列表 + 右用量/电量趋势/Tibo 双栏同屏；
/// - 号池管理：3 列自适应高密度卡片，配备搜索、状态筛选与最快重置排序，流畅承载 10–50+ 账号；
/// - 关窗后保留 Dock 和菜单栏入口，后台监控与自动调度继续运行。
struct DashboardWindowView: View {
    @ObservedObject var model: AppModel
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.lumoSnapshotMode) private var snapshotMode
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @Namespace private var sidebarNavNS
    @Namespace private var modePillNS
    @Namespace private var relayStratNS

    @State private var viewMode: DashboardViewMode
    @State private var hoveredNavItem: DashboardViewMode?
    @State private var searchText: String = ""
    @State private var filterTab: AccountFilterTab = .all
    @State private var sortOption: AccountSortOption = .resetSoonest
    @State private var tokenRange: TokenStatsRange = .today
    @State private var hoveredTokenDayKey: String?
    @State private var quotaRange: QuotaTrendRange = .hours24
    @State private var quotaMetric: QuotaWindowMetric = .weekly
    @State private var hoveredQuotaPoint: QuotaChartPoint?
    @State private var showOriginalTiboQuote = false
    @State private var analyticsRange: TokenStatsRange = .month
    @State private var analyticsDailyWindow: Int = 30
    @State private var hoveredAnalyticsDayKey: String?
    @State private var hoveredAnalyticsHour: Int?
    @State private var showAllAnalyticsProjects = false

    private var isCodexNativeSkin: Bool { model.activeSkin.id == "classic" }
    private var primaryInk: Color { isCodexNativeSkin ? CodexPalette.primaryInk(colorScheme) : model.activeSkin.accentColor }
    private var onPrimaryInk: Color { isCodexNativeSkin ? CodexPalette.onPrimary(colorScheme) : Color.white }
    private var brandBlue: Color { isCodexNativeSkin ? CodexPalette.primaryInk(colorScheme) : model.activeSkin.accentColor }
    private var emerald: Color { CodexPalette.emerald(colorScheme) }
    private var crimson: Color { CodexPalette.crimson(colorScheme) }
    private let tiboAmber = Color(red: 0.92, green: 0.58, blue: 0.12)

    init(model: AppModel, initialViewMode: DashboardViewMode = .workbench) {
        self.model = model
        _viewMode = State(initialValue: initialViewMode)
    }

    private var filteredAccounts: [AccountInfo] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let filtered = model.accounts.filter { acc in
            switch filterTab {
            case .all: break
            case .available:
                if !SeamlessSwitchEngine.isHealthyWithQuota(acc, minRemaining: 1) { return false }
            case .exhausted:
                if acc.needsRelogin || !SeamlessSwitchEngine.isAccountExhausted(acc) { return false }
            case .relogin:
                if !acc.needsRelogin { return false }
            }
            if !q.isEmpty {
                let hay = "\(acc.displayName) \(acc.email) \(acc.alias ?? "") \(acc.planDisplay)".lowercased()
                if !hay.contains(q) { return false }
            }
            return true
        }
        let now = model.now
        switch sortOption {
        case .resetSoonest:
            return filtered.sorted { a, b in
                let aOk = SeamlessSwitchEngine.isHealthyWithQuota(a, minRemaining: 1)
                let bOk = SeamlessSwitchEngine.isHealthyWithQuota(b, minRemaining: 1)
                if aOk != bOk { return aOk }
                let ra = SeamlessSwitchEngine.effectiveResetTimestamp(for: a, now: now)
                let rb = SeamlessSwitchEngine.effectiveResetTimestamp(for: b, now: now)
                if abs(ra - rb) >= 60 { return ra < rb }
                return (a.headlineRemaining ?? 0) > (b.headlineRemaining ?? 0)
            }
        case .numberOrder:
            return filtered.sorted { $0.number < $1.number }
        case .highestQuota:
            return filtered.sorted { a, b in
                if a.needsRelogin != b.needsRelogin { return !a.needsRelogin }
                return (a.headlineRemaining ?? -1) > (b.headlineRemaining ?? -1)
            }
        }
    }

    private var availableAccountCount: Int {
        model.accounts.filter { SeamlessSwitchEngine.isHealthyWithQuota($0, minRemaining: 1) }.count
    }

    private var exhaustedAccountCount: Int {
        model.accounts.filter { !$0.needsRelogin && SeamlessSwitchEngine.isAccountExhausted($0) }.count
    }

    private var reloginAccountCount: Int {
        model.accounts.filter(\.needsRelogin).count
    }

    var body: some View {
        ZStack {
            // Codex 原生同源纯中性画布底（浅色纯净画廊白 #FFFFFF，深色纯中性丝绒炭黑 #181818）
            CodexPalette.canvasBg(colorScheme)
                .ignoresSafeArea()

            if !isCodexNativeSkin || !(model.customWallpaperPath?.isEmpty ?? true) {
                AppThemeBackdropLayer(
                    skin: model.activeSkin,
                    colorScheme: colorScheme,
                    customWallpaperPath: model.customWallpaperPath,
                    wallpaperOpacity: model.wallpaperOpacity
                )
                .ignoresSafeArea()
            }

            HStack(spacing: 0) {
                leftSidebar
                mainContentPane
                    .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
                    .clipped()
            }
            .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
        }
        .frame(minWidth: 1020, minHeight: 680)
    }

    // MARK: - Codex Native Minimal Monochrome Sidebar (236pt)

    private var leftSidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            // 顶部留出 macOS 红黄绿窗口按钮安全区
            Color.clear.frame(height: 36)

            // 品牌标识（极简图标 + 名称与版本号，零冗余口号）
            HStack(spacing: 11) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 32, height: 32)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Lumo CodexDeck")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(CodexPalette.primaryInk(colorScheme))
                        .lineLimit(1)
                    Text("v\(UpdateService.currentVersion)")
                        .font(.system(size: 10, weight: .medium, design: .monospaced))
                        .foregroundStyle(CodexPalette.mutedText(colorScheme))
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, 18)
            .padding(.bottom, 22)

            // 导航菜单项（核心运营 + 实用工具分组，极简无色块高留白）
            VStack(alignment: .leading, spacing: 3) {
                Text("核心运营")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(CodexPalette.subtleText(colorScheme))
                    .padding(.horizontal, 12)
                    .padding(.bottom, 4)

                sidebarNavItem(.workbench, badge: nil)
                sidebarNavItem(.poolGrid, badge: "\(model.accounts.count)")
                sidebarNavItem(.analytics, badge: nil)
                sidebarNavItem(.sessions, badge: model.sessionRecords.isEmpty ? nil : "\(model.sessionRecords.count)")

                Text("实用工具")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(CodexPalette.subtleText(colorScheme))
                    .padding(.horizontal, 12)
                    .padding(.top, 18)
                    .padding(.bottom, 4)

                sidebarNavItem(.skins, badge: "\(model.allInstalledCodexPacks.count)")
                sidebarNavItem(.cleaner, badge: nil)
                sidebarNavItem(.config, badge: nil)
                sidebarNavItem(.health, badge: (model.healthReport?.issueCount ?? 0) > 0 ? "\(model.healthReport?.issueCount ?? 0)" : nil)
                sidebarNavItem(.settings, badge: model.readyUpdateVersion != nil ? "新" : nil)
            }
            .padding(.horizontal, 12)

            Spacer(minLength: 10)

            // 左侧底部精简守护状态卡（Codex 极简白/炭黑发丝线卡）
            VStack(alignment: .leading, spacing: 10) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 6) {
                        PulseStatusDot(
                            color: model.isSeamlessHotSwitchActive ? emerald : (model.seamlessModeEnabled ? tiboAmber : CodexPalette.subtleText(colorScheme)),
                            size: 6.5,
                            animated: model.isSeamlessHotSwitchActive
                        )
                        Text(model.isSeamlessHotSwitchActive ? "无感通道守护中" : (model.seamlessModeEnabled ? "无感待接入" : "常规模式"))
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(CodexPalette.primaryInk(colorScheme))
                            .lineLimit(1)
                        Spacer(minLength: 2)
                        Button(action: { model.cycleAppearanceMode() }) {
                            Image(systemName: model.appearanceMode.icon)
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(CodexPalette.mutedText(colorScheme))
                                .frame(width: 24, height: 22)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help("切换外观：\(model.appearanceMode.title)")
                    }

                    Divider().overlay(CodexPalette.border(colorScheme))

                    if let poolText = model.poolSummaryCompactText {
                        Text(poolText)
                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                            .monospacedDigit()
                            .lumoNumericRoll()
                            .foregroundStyle(CodexPalette.mutedText(colorScheme))
                            .lineLimit(1)
                            .minimumScaleFactor(0.82)
                    } else {
                        Text("已绑定 \(model.accounts.count) 个账号")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(CodexPalette.mutedText(colorScheme))
                    }
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .surfaceCard(cornerRadius: 12)

                HStack(spacing: 4) {
                    Button(action: { model.openExternalURL("https://lumofyi.com") }) {
                        Text("简光 lumofyi.com")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(CodexPalette.mutedText(colorScheme))
                    }
                    .buttonStyle(.plain)
                    Spacer()
                    Button("GitHub") {
                        model.openExternalURL("https://github.com/lumofyi/lumo-codex-deck")
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(CodexPalette.mutedText(colorScheme))
                }
                .padding(.horizontal, 4)
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 14)
        }
        .frame(width: 236)
        .lumoInsetSidebar(skin: model.activeSkin)
    }

    private func sidebarNavItem(_ item: DashboardViewMode, badge: String?) -> some View {
        let selected = viewMode == item
        let hovered = hoveredNavItem == item && !selected
        return Button(action: {
            withAnimation(reduceMotion ? .none : LumoSpring.nav) {
                viewMode = item
            }
        }) {
            HStack(spacing: 10) {
                Image(systemName: item.icon)
                    .font(.system(size: 13, weight: selected ? .semibold : .regular))
                    .foregroundStyle(selected ? CodexPalette.primaryInk(colorScheme) : CodexPalette.mutedText(colorScheme))
                    .frame(width: 18)

                Text(item.rawValue)
                    .font(.system(size: 13, weight: selected ? .semibold : .regular))
                    .foregroundStyle(selected ? CodexPalette.primaryInk(colorScheme) : CodexPalette.mutedText(colorScheme))
                    .lineLimit(1)
                Spacer(minLength: 4)
                if let badge {
                    Text(badge)
                        .font(.system(size: 10, weight: .medium, design: .monospaced))
                        .monospacedDigit()
                        .foregroundStyle(selected ? CodexPalette.primaryInk(colorScheme) : CodexPalette.mutedText(colorScheme))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(
                            Capsule().fill(
                                selected
                                ? (colorScheme == .dark ? Color.white.opacity(0.10) : Color.black.opacity(0.07))
                                : (colorScheme == .dark ? Color.white.opacity(0.06) : Color.black.opacity(0.045))
                            )
                        )
                }
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 7.5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                if selected {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(CodexPalette.sidebarSelectedBg(colorScheme))
                        .matchedGeometryEffect(id: "sidebarActivePill", in: sidebarNavNS)
                } else if hovered {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(colorScheme == .dark ? Color.white.opacity(0.04) : Color.black.opacity(0.035))
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { inside in
            if inside { hoveredNavItem = item }
            else if hoveredNavItem == item { hoveredNavItem = nil }
        }
    }

    // MARK: - Main Right Pane (Single-Line Header + Clean Stage)

    private var mainContentPane: some View {
        VStack(spacing: 0) {
            topToolbar

            if viewMode == .poolGrid {
                poolControlStrip
                    .padding(.horizontal, 8)
                    .padding(.bottom, 6)
            }

            // 内容区（各页按 ID 触发克制切换过渡；顶部对齐确保任何情况下顶条都不会被向上裁切）
            ZStack(alignment: .top) {
                switch viewMode {
                case .settings:
                    settingsPaneBody
                case .analytics:
                    analyticsPaneBody
                case .sessions:
                    SessionExplorerPaneView(model: model)
                case .cleaner:
                    DiskCleanerPaneView(model: model)
                case .config:
                    ConfigCenterPaneView(model: model)
                case .health:
                    HealthCheckPaneView(model: model) { dest in
                        withAnimation(reduceMotion ? .none : LumoSpring.nav) { viewMode = dest }
                    }
                case .skins:
                    SkinCenterPaneView(model: model)
                case .poolGrid:
                    if model.loginKind != nil {
                        workbenchBody
                    } else {
                        poolGridBody
                    }
                case .workbench:
                    workbenchBody
                }
            }
            .id(viewMode)
            .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
            .clipped()
            .transition(reduceMotion ? .identity : .opacity.combined(with: .offset(y: 5)))
            .animation(reduceMotion ? .none : .easeOut(duration: 0.2), value: viewMode)

            bottomBar
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var workbenchBody: some View {
        Group {
            if snapshotMode {
                workbenchStageContent
                    .padding(.horizontal, 26)
                    .padding(.vertical, 18)
            } else {
                ScrollView(.vertical, showsIndicators: false) {
                    workbenchStageContent
                        .padding(.horizontal, 26)
                        .padding(.vertical, 18)
                }
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private var workbenchStageContent: some View {
        VStack(alignment: .leading, spacing: 18) {
            if model.loginKind == nil {
                cockpitHeroCard
                    .lumoStagger(index: 0)
            }

            HStack(alignment: .top, spacing: 18) {
                leftColumn
                    .frame(width: snapshotMode ? 330 : 346, alignment: .top)
                rightColumn
                    .frame(minWidth: 0, maxWidth: .infinity, alignment: .top)
            }

            if model.loginKind == nil {
                tiboHorizontalBar
                    .lumoStagger(index: 3)
            }
        }
        .padding(.bottom, 12)
    }

    // MARK: - Codex Native Unified Hero Card (Left Active Quota Tiles + Right 3-Row Precision Control Rail)

    private var cockpitHeroCard: some View {
        let active = model.effectiveActiveAccount
        return HStack(alignment: .center, spacing: 22) {
            // 左侧：当前运行账号 + 双无框浅石色额度子块
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 8) {
                    Text(active?.displayName ?? "尚未绑定账号")
                        .font(.system(size: 19, weight: .bold))
                        .foregroundStyle(CodexPalette.primaryInk(colorScheme))
                        .lineLimit(1)

                    if let plan = active?.planDisplay {
                        Text(plan)
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(CodexPalette.mutedText(colorScheme))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Capsule().fill(CodexPalette.insetBg(colorScheme)))
                    }

                    HStack(spacing: 4.5) {
                        PulseStatusDot(
                            color: active?.needsRelogin == true ? crimson : (active != nil ? emerald : CodexPalette.subtleText(colorScheme)),
                            size: 6,
                            animated: active != nil && active?.needsRelogin == false
                        )
                        Text(active == nil ? "待绑定" : (model.isDesktopAuthDesynced ? "桌面运行中" : "当前运行中"))
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(active?.needsRelogin == true ? crimson : emerald)
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(active?.needsRelogin == true ? CodexPalette.crimsonBg(colorScheme) : CodexPalette.emeraldBg(colorScheme)))

                    Spacer(minLength: 8)

                    if let email = active?.email, !email.isEmpty {
                        Text(email)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(CodexPalette.subtleText(colorScheme))
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }

                // 两个无框浅灰子卡：5h 余量 + 周额度
                HStack(spacing: 12) {
                    if let r5 = active?.fiveHourRemaining {
                        heroQuotaInsetTile(
                            label: "5h 余量",
                            percent: r5,
                            resetText: AppFormat.resetText(active?.fiveHourResetsAt, now: model.now) ?? "实时监控中",
                            barColor: r5 <= 10 ? crimson : emerald
                        )
                    }
                    if let rw = active?.weeklyRemaining {
                        heroQuotaInsetTile(
                            label: "周额度",
                            percent: rw,
                            resetText: AppFormat.resetText(active?.weeklyResetsAt, now: model.now) ?? "实时监控中",
                            barColor: rw <= 10 ? crimson : primaryInk
                        )
                    }
                    if active == nil {
                        heroQuotaInsetTile(
                            label: "尚未绑定账号",
                            percent: 0,
                            resetText: "点击右上角「+ 绑定」通过官方设备码登录",
                            barColor: CodexPalette.subtleText(colorScheme)
                        )
                    }
                }
            }
            .frame(minWidth: 0, maxWidth: .infinity)

            Rectangle()
                .fill(CodexPalette.border(colorScheme))
                .frame(width: 1)
                .padding(.vertical, 2)

            // 右侧：三行发丝线分隔的精密硬件控制条（彻底替代杂乱表单）
            VStack(alignment: .leading, spacing: 0) {
                // Row 1: 无感切号开关
                HStack(spacing: 8) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text("无感切号")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(CodexPalette.primaryInk(colorScheme))
                        Text("额度触底自动平滑接力")
                            .font(.system(size: 10.5))
                            .foregroundStyle(CodexPalette.mutedText(colorScheme))
                            .lineLimit(1)
                    }
                    Spacer(minLength: 6)
                    if model.seamlessModeEnabled && !model.isSeamlessHotSwitchActive && model.usageMode == .desktop {
                        Button(model.isChatGPTRunning ? "接入通道" : "无感启动") {
                            model.openChatGPT()
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(onPrimaryInk)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(Capsule().fill(primaryInk))
                    }
                    if snapshotMode {
                        Capsule()
                            .fill(model.seamlessModeEnabled ? primaryInk : CodexPalette.insetBg(colorScheme))
                            .frame(width: 32, height: 18)
                            .overlay(alignment: model.seamlessModeEnabled ? .trailing : .leading) {
                                Circle().fill(onPrimaryInk).frame(width: 14, height: 14).padding(2)
                            }
                    } else {
                        Toggle("", isOn: Binding(get: { model.seamlessModeEnabled }, set: { model.setSeamlessModeEnabled($0) }))
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .controlSize(.mini)
                    }
                }
                .padding(.bottom, 12)

                Divider().overlay(CodexPalette.border(colorScheme))

                // Row 2: 接力策略
                HStack(spacing: 8) {
                    Text("接力策略")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(CodexPalette.mutedText(colorScheme))
                    Spacer(minLength: 6)
                    HStack(spacing: 2) {
                        ForEach(AutoRelayStrategy.allCases, id: \.self) { strat in
                            let selected = model.autoRelayStrategy == strat
                            Button(action: {
                                withAnimation(reduceMotion ? .none : LumoSpring.nav) {
                                    model.setAutoRelayStrategy(strat)
                                }
                            }) {
                                Text(strat.title)
                                    .font(.system(size: 11, weight: selected ? .semibold : .medium))
                                    .lineLimit(1)
                                    .fixedSize()
                                    .foregroundStyle(selected ? onPrimaryInk : CodexPalette.mutedText(colorScheme))
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 4.5)
                                    .background {
                                        if selected {
                                            Capsule()
                                                .fill(primaryInk)
                                                .matchedGeometryEffect(id: "relayStratPill", in: relayStratNS)
                                        }
                                    }
                            }
                            .buttonStyle(.plain)
                            .help(strat.shortHint)
                        }
                    }
                    .padding(2.5)
                    .background(Capsule().fill(CodexPalette.insetBg(colorScheme)))
                }
                .padding(.vertical, 11)

                Divider().overlay(CodexPalette.border(colorScheme))

                // Row 3: 每日自动唤醒 + 立即唤醒
                HStack(spacing: 8) {
                    Text(model.dailyWakeUpEnabled ? "每日 \(model.dailyWakeUpTimeFormatted) 唤醒" : "每日自动唤醒")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(CodexPalette.primaryInk(colorScheme))
                    if snapshotMode {
                        Capsule()
                            .fill(model.dailyWakeUpEnabled ? primaryInk : CodexPalette.insetBg(colorScheme))
                            .frame(width: 30, height: 17)
                            .overlay(alignment: model.dailyWakeUpEnabled ? .trailing : .leading) {
                                Circle().fill(onPrimaryInk).frame(width: 13, height: 13).padding(2)
                            }
                    } else {
                        Toggle("", isOn: Binding(get: { model.dailyWakeUpEnabled }, set: { model.setDailyWakeUpEnabled($0) }))
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .controlSize(.mini)
                    }
                    Spacer(minLength: 6)
                    Button(action: { model.triggerWakeUpNow() }) {
                        HStack(spacing: 4) {
                            Image(systemName: "bolt")
                                .font(.system(size: 10, weight: .semibold))
                            Text(model.isWakingUp ? "唤醒中…" : "立即唤醒")
                                .font(.system(size: 11, weight: .medium))
                        }
                        .foregroundStyle(CodexPalette.primaryInk(colorScheme))
                        .padding(.horizontal, 11)
                        .padding(.vertical, 5)
                        .background(
                            Capsule()
                                .fill(CodexPalette.cardBg(colorScheme))
                                .overlay(Capsule().strokeBorder(CodexPalette.border(colorScheme), lineWidth: 1))
                        )
                    }
                    .buttonStyle(.plain)
                    .disabled(model.isWakingUp || model.accounts.isEmpty)
                }
                .padding(.top, 12)
            }
            .frame(width: 356)
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 20)
        .surfaceCard(cornerRadius: 16)
    }

    private func heroQuotaInsetTile(label: String, percent: Int, resetText: String, barColor: Color) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .firstTextBaseline) {
                Text(label)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(CodexPalette.mutedText(colorScheme))
                Spacer()
                Text("\(percent)%")
                    .font(.system(size: 22, weight: .bold, design: .monospaced))
                    .monospacedDigit()
                    .lumoNumericRoll()
                    .foregroundStyle(CodexPalette.primaryInk(colorScheme))
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(colorScheme == .dark ? Color.white.opacity(0.09) : Color.black.opacity(0.08))
                    Capsule()
                        .fill(barColor)
                        .frame(width: max(percent > 0 ? 6 : 0, geo.size.width * CGFloat(max(0, min(100, percent))) / 100.0))
                }
            }
            .frame(height: 5)
            Text(resetText)
                .font(.system(size: 10.5, design: .monospaced))
                .foregroundStyle(CodexPalette.mutedText(colorScheme))
                .lineLimit(1)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 13)
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(CodexPalette.insetBg(colorScheme))
        )
    }

    // MARK: - Top Toolbar (Codex Native Minimal Header + Bottom Hairline)

    private var topToolbar: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2.5) {
                    Text(viewMode.rawValue)
                        .font(.system(size: 20, weight: .bold))
                        .foregroundStyle(CodexPalette.primaryInk(colorScheme))
                        .lineLimit(1)
                    if let date = model.lastRefreshDate {
                        Text("更新于 \(AppFormat.time(date)) · 共 \(model.accounts.count) 个账号（\(availableAccountCount) 个可用）")
                            .font(.system(size: 11.5))
                            .foregroundStyle(CodexPalette.mutedText(colorScheme))
                            .lineLimit(1)
                    }
                }
                .layoutPriority(1)

                Spacer(minLength: 10)

                // 桌面端 / CLI 模式分段胶囊（极简黑白描边）
                HStack(spacing: 2) {
                    ForEach(UsageMode.allCases, id: \.self) { mode in
                        let selected = model.usageMode == mode
                        Button(action: {
                            withAnimation(reduceMotion ? .none : LumoSpring.nav) {
                                model.setUsageMode(mode)
                            }
                        }) {
                            HStack(spacing: 4.5) {
                                Image(systemName: mode.icon)
                                    .font(.system(size: 10.5, weight: .medium))
                                Text(mode == .cli ? "CLI" : mode.title)
                                    .font(.system(size: 11.5, weight: selected ? .semibold : .regular))
                                    .lineLimit(1)
                                    .fixedSize()
                            }
                            .foregroundStyle(selected ? CodexPalette.primaryInk(colorScheme) : CodexPalette.mutedText(colorScheme))
                            .padding(.horizontal, 11)
                            .padding(.vertical, 5.5)
                            .background {
                                if selected {
                                    Capsule()
                                        .fill(CodexPalette.cardBg(colorScheme))
                                        .overlay(Capsule().strokeBorder(CodexPalette.border(colorScheme), lineWidth: 0.75))
                                        .matchedGeometryEffect(id: "modeTopPill", in: modePillNS)
                                }
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(2.5)
                .background(
                    Capsule()
                        .fill(CodexPalette.insetBg(colorScheme))
                        .overlay(Capsule().strokeBorder(CodexPalette.border(colorScheme), lineWidth: 0.75))
                )
                .fixedSize()

                // 刷新（轻量描边胶囊）+ 绑定（Codex 标志性纯黑/纯白主胶囊）
                HStack(spacing: 8) {
                    Button(action: { model.refreshAction() }) {
                        HStack(spacing: 5) {
                            if model.isRefreshing {
                                ProgressView().controlSize(.mini).scaleEffect(0.6).frame(width: 10, height: 10)
                            } else {
                                Image(systemName: "arrow.clockwise")
                                    .font(.system(size: 10.5, weight: .medium))
                            }
                            Text("刷新")
                                .font(.system(size: 12, weight: .medium))
                                .lineLimit(1)
                                .fixedSize()
                        }
                        .foregroundStyle(CodexPalette.primaryInk(colorScheme))
                        .padding(.horizontal, 13)
                        .frame(height: 31)
                        .background(
                            Capsule()
                                .fill(CodexPalette.cardBg(colorScheme))
                                .overlay(Capsule().strokeBorder(CodexPalette.border(colorScheme), lineWidth: 0.9))
                        )
                    }
                    .buttonStyle(.plain)
                    .disabled(model.isRefreshing || model.isSwitching)
                    .fixedSize()

                    Button(action: {
                        withAnimation(reduceMotion ? .none : LumoSpring.nav) { viewMode = .workbench }
                        model.beginAddAccount()
                    }) {
                        HStack(spacing: 4) {
                            Image(systemName: "plus")
                                .font(.system(size: 10.5, weight: .semibold))
                            Text("绑定")
                                .font(.system(size: 12, weight: .semibold))
                                .lineLimit(1)
                                .fixedSize()
                        }
                        .foregroundStyle(onPrimaryInk)
                        .padding(.horizontal, 14)
                        .frame(height: 31)
                        .background(Capsule().fill(primaryInk))
                    }
                    .buttonStyle(.plain)
                    .disabled(model.isSwitching)
                    .fixedSize()
                }
                .fixedSize()
            }
            .padding(.horizontal, 26)
            .padding(.top, 16)
            .padding(.bottom, 14)

            Rectangle()
                .fill(CodexPalette.border(colorScheme))
                .frame(height: 1)
        }
    }

    // MARK: - Pool Control Strip (Seamless + Smart Strategy + WakeUp)

    private var poolControlStrip: some View {
        HStack(spacing: 10) {
            // 免重启无感通道开关与状态
            HStack(spacing: 5) {
                Circle()
                    .fill(model.isSeamlessHotSwitchActive ? Color.green : (model.seamlessModeEnabled ? tiboAmber : Color.secondary.opacity(0.35)))
                    .frame(width: 6, height: 6)
                Text("无感切号")
                    .font(.system(size: 11, weight: .semibold))
                    .lineLimit(1)
                    .fixedSize()
                if snapshotMode {
                    Text(model.seamlessModeEnabled ? "开" : "关")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(model.seamlessModeEnabled ? Color.white : Color.secondary)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(model.seamlessModeEnabled ? Color.green : Color.primary.opacity(0.08)))
                } else {
                    Toggle("", isOn: Binding(get: { model.seamlessModeEnabled }, set: { model.setSeamlessModeEnabled($0) }))
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.mini)
                }

                if model.seamlessModeEnabled && !model.isSeamlessHotSwitchActive && model.usageMode == .desktop {
                    Button(model.isChatGPTRunning ? "接入通道" : "无感启动") {
                        model.openChatGPT()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                }
            }
            .fixedSize()

            Divider().frame(height: 15)

            // 智能号池调度策略（零阈值，用完即切）
            HStack(spacing: 5) {
                Text("策略")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .fixedSize()
                HStack(spacing: 2) {
                    ForEach(AutoRelayStrategy.allCases, id: \.self) { strat in
                        let selected = model.autoRelayStrategy == strat
                        Button(action: { model.setAutoRelayStrategy(strat) }) {
                            Text(strat.title)
                                .font(.system(size: 10.5, weight: selected ? .semibold : .regular))
                                .lineLimit(1)
                                .fixedSize()
                                .foregroundStyle(selected ? .primary : .secondary)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(
                                    Capsule().fill(selected
                                        ? (colorScheme == .dark ? Color.white.opacity(0.16) : Color.white.opacity(0.95))
                                        : Color.clear)
                                )
                        }
                        .buttonStyle(.plain)
                        .help(strat.shortHint)
                    }
                }
                .padding(2)
                .background(Capsule().fill(Color.primary.opacity(0.055)))
            }
            .fixedSize()

            Spacer(minLength: 6)

            // 每日自动唤醒快捷操作
            HStack(spacing: 6) {
                Image(systemName: model.dailyWakeUpEnabled ? "alarm.fill" : "alarm")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(model.dailyWakeUpEnabled ? tiboAmber : .secondary)
                Text(model.dailyWakeUpEnabled ? "每日 \(model.dailyWakeUpTimeFormatted)" : "自动唤醒未开")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .fixedSize()
                Button(model.isWakingUp ? "唤醒中…" : "⚡ 立即唤醒") {
                    model.triggerWakeUpNow()
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
                .disabled(model.isWakingUp || model.accounts.isEmpty)
            }
            .fixedSize()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(Color.primary.opacity(colorScheme == .dark ? 0.03 : 0.02))
    }

    // MARK: - Left Column: Accounts / Login Flow

    private var leftColumn: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let kind = model.loginKind {
                LoginFlowView(model: model, kind: kind)
                    .surfaceCard(cornerRadius: 14)
            } else {
                if let message = model.lastMessage {
                    HStack(spacing: 6) {
                        Image(systemName: model.lastMessageIsError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(model.lastMessageIsError ? Color.orange : Color.green)
                        Text(message)
                            .font(.system(size: 11, weight: .medium))
                            .lineLimit(2)
                        Spacer(minLength: 2)
                    }
                    .padding(.horizontal, 11)
                    .padding(.vertical, 8)
                    .surfaceCard(cornerRadius: 12, highlighted: true, tint: model.lastMessageIsError ? .orange : .green)
                }

                if model.isDesktopAuthDesynced, let live = model.liveDesktopAccount, let authAcc = model.activeAccount {
                    HStack(spacing: 8) {
                        Image(systemName: "arrow.triangle.2.circlepath.circle.fill")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(tiboAmber)
                        Text("桌面实际用 \(live.displayName)，凭据在 \(authAcc.displayName)")
                            .font(.system(size: 11, weight: .medium))
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        Button("同步凭据") { model.syncAuthToLiveDesktopAccount() }
                            .buttonStyle(.borderedProminent)
                            .tint(tiboAmber)
                            .controlSize(.mini)
                    }
                    .padding(.horizontal, 11)
                    .padding(.vertical, 8)
                    .surfaceCard(cornerRadius: 12, highlighted: true, tint: tiboAmber)
                }

                if let recommended = model.recommendedSwitchAccount {
                    HStack(spacing: 8) {
                        Image(systemName: "sparkles")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(tiboAmber)
                        Text("额度告急 · 建议切到 \(recommended.displayName)（\(recommended.headlineRemaining ?? 0)%）")
                            .font(.system(size: 11, weight: .medium))
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        Button("一键切换") { model.switchAccount(recommended) }
                            .buttonStyle(.borderedProminent)
                            .tint(tiboAmber)
                            .controlSize(.mini)
                    }
                    .padding(.horizontal, 11)
                    .padding(.vertical, 8)
                    .surfaceCard(cornerRadius: 12, highlighted: true, tint: tiboAmber)
                }

                // Codex 原生「已绑定账号」极简统一卡片
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text("已绑定账号")
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundStyle(CodexPalette.primaryInk(colorScheme))
                        Spacer()
                        if model.accounts.count > 3 {
                            Button("号池全览 ↗") { viewMode = .poolGrid }
                                .buttonStyle(.plain)
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(CodexPalette.skyLink)
                        } else {
                            Text("\(model.accounts.count) 个账号")
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(CodexPalette.mutedText(colorScheme))
                        }
                    }

                    if model.accounts.count > 3 {
                        compactAccountFilterBar
                    }

                    if model.accounts.isEmpty {
                        VStack(spacing: 10) {
                            Image(systemName: "person.crop.circle.badge.plus")
                                .font(.system(size: 28, weight: .light))
                                .foregroundStyle(CodexPalette.mutedText(colorScheme))
                            Text("尚未绑定任何账号")
                                .font(.system(size: 13, weight: .semibold))
                            Text("点击右上角「+ 绑定」通过官方设备码安全绑定")
                                .font(.system(size: 11))
                                .foregroundStyle(CodexPalette.mutedText(colorScheme))
                            Button("绑定第一个账号") { model.beginAddAccount() }
                                .buttonStyle(.plain)
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(onPrimaryInk)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 6)
                                .background(Capsule().fill(primaryInk))
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 24)
                    } else {
                        let list = model.accounts.count > 3 ? filteredAccounts : model.accounts
                        if list.isEmpty {
                            Text("没有符合当前筛选条件的账号")
                                .font(.system(size: 11.5))
                                .foregroundStyle(CodexPalette.mutedText(colorScheme))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 20)
                        } else {
                            LazyVStack(spacing: 10) {
                                ForEach(list, id: \.uniqueID) { account in
                                    codexWorkbenchAccountRow(account)
                                }
                            }
                        }
                    }

                    Spacer(minLength: 8)

                    Divider().overlay(CodexPalette.border(colorScheme))

                    HStack {
                        Text("自动巡检间隔")
                            .font(.system(size: 11))
                            .foregroundStyle(CodexPalette.subtleText(colorScheme))
                        Spacer()
                        Text("60s")
                            .font(.system(size: 11, weight: .medium, design: .monospaced))
                            .foregroundStyle(CodexPalette.mutedText(colorScheme))
                    }
                }
                .padding(18)
                .frame(maxWidth: .infinity, minHeight: 290, alignment: .topLeading)
                .surfaceCard(cornerRadius: 16)
            }
        }
    }

    private func codexWorkbenchAccountRow(_ account: AccountInfo) -> some View {
        let isEffectiveActive = model.effectiveActiveAccount?.uniqueID == account.uniqueID
        let isPendingRestart = model.isDesktopAuthDesynced && account.isVerifiedActive(in: model.accounts) && !isEffectiveActive
        let isExhausted = !account.needsRelogin && SeamlessSwitchEngine.isAccountExhausted(account)
        let isPreferred = model.preferredAccountKey == account.uniqueID
        let quotaLine: String = {
            var parts: [String] = []
            if let r5 = account.fiveHourRemaining { parts.append("5h \(r5)%") }
            if let rw = account.weeklyRemaining { parts.append("周 \(rw)%") }
            return parts.isEmpty ? account.email : parts.joined(separator: " / ")
        }()

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 7) {
                Text(account.displayName)
                    .font(.system(size: 13.5, weight: .bold))
                    .foregroundStyle(CodexPalette.primaryInk(colorScheme))
                    .lineLimit(1)
                Text(account.planDisplay)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(CodexPalette.mutedText(colorScheme))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(CodexPalette.insetBg(colorScheme)))
                if isPreferred {
                    Text("★ 优先")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(CodexPalette.primaryInk(colorScheme))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(CodexPalette.insetBg(colorScheme)))
                }
                Spacer(minLength: 4)
                if account.needsRelogin {
                    Button("重登") { model.beginRelogin(account) }
                        .buttonStyle(.plain)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(crimson)
                } else if isEffectiveActive {
                    Text("当前")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(CodexPalette.primaryInk(colorScheme))
                } else if isPendingRestart {
                    Text("待重启")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(tiboAmber)
                } else {
                    Button("切换") { model.switchAccount(account) }
                        .buttonStyle(.plain)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(CodexPalette.mutedText(colorScheme))
                }

                if !snapshotMode {
                    Menu {
                        if !isEffectiveActive && !account.needsRelogin {
                            Button("切换到此账号") { model.switchAccount(account) }
                        }
                        Button(isPreferred ? "取消优先消耗" : "设为优先消耗") {
                            model.togglePreferredAccount(account)
                        }
                        Button("重命名备注") { model.promptRenameAccount(account) }
                        Button("重新登录") { model.beginRelogin(account) }
                        Divider()
                        Button("移除账号", role: .destructive) { model.promptRemoveAccount(account) }
                    } label: {
                        Image(systemName: "ellipsis")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(CodexPalette.subtleText(colorScheme))
                            .frame(width: 20, height: 18)
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                }
            }

            HStack(spacing: 6) {
                Text(quotaLine)
                    .font(.system(size: 11.5, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(CodexPalette.mutedText(colorScheme))
                    .lineLimit(1)
                Spacer(minLength: 4)
                if account.needsRelogin {
                    Text("需重登")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(crimson)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(CodexPalette.crimsonBg(colorScheme)))
                } else if isExhausted {
                    Text("冷却中")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(crimson)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(CodexPalette.crimsonBg(colorScheme)))
                } else if isEffectiveActive {
                    Circle()
                        .fill(emerald)
                        .frame(width: 7, height: 7)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .surfaceCard(cornerRadius: 12, highlighted: isEffectiveActive)
        .contentShape(Rectangle())
        .onTapGesture {
            if account.needsRelogin {
                model.beginRelogin(account)
            } else if !isEffectiveActive {
                model.switchAccount(account)
            }
        }
    }

    // MARK: - Pool Grid View (10–50+ accounts)

    @ViewBuilder
    private func poolCard(_ account: AccountInfo) -> some View {
        if isCodexNativeSkin {
            PoolAccountCard(account: account, model: model)
        } else {
            AccountCardView(account: account, model: model)
        }
    }

    private var poolGridBody: some View {
        VStack(spacing: 12) {
            HStack(spacing: 10) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    if snapshotMode {
                        Text("搜索邮箱、备注或套餐…")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.tertiary)
                        Spacer()
                    } else {
                        TextField("搜索邮箱、备注或套餐…", text: $searchText)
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
                .padding(.vertical, 6)
                .frame(minWidth: 130, idealWidth: 220, maxWidth: 280)
                .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.primary.opacity(0.055)))

                HStack(spacing: 3) {
                    filterPill(.all, count: model.accounts.count)
                    filterPill(.available, count: availableAccountCount)
                    filterPill(.exhausted, count: exhaustedAccountCount)
                    if reloginAccountCount > 0 || filterTab == .relogin {
                        filterPill(.relogin, count: reloginAccountCount)
                    }
                }
                .padding(2)
                .background(Capsule().fill(Color.primary.opacity(0.055)))

                Spacer(minLength: 6)

                if snapshotMode {
                    Text(sortOption.rawValue).font(.system(size: 12, weight: .medium))
                } else {
                    Picker("排序", selection: $sortOption) {
                        ForEach(AccountSortOption.allCases, id: \.self) { option in
                            Text(option.rawValue).tag(option)
                        }
                    }
                    .pickerStyle(.menu)
                    .frame(width: 146)
                }
            }

            if model.isDesktopAuthDesynced, let live = model.liveDesktopAccount, let authAcc = model.activeAccount {
                HStack(spacing: 8) {
                    Image(systemName: "arrow.triangle.2.circlepath.circle.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(tiboAmber)
                    Text("桌面端实际运行 \(live.displayName)，本地凭据停在 \(authAcc.displayName)")
                        .font(.system(size: 11, weight: .medium))
                        .lineLimit(1)
                    Spacer()
                    Button("同步凭据") { model.syncAuthToLiveDesktopAccount() }
                        .buttonStyle(.borderedProminent)
                        .tint(tiboAmber)
                        .controlSize(.mini)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .surfaceCard(cornerRadius: 11, highlighted: true, tint: tiboAmber)
            } else if let message = model.lastMessage {
                HStack(spacing: 6) {
                    Image(systemName: model.lastMessageIsError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(model.lastMessageIsError ? Color.orange : Color.green)
                    Text(message)
                        .font(.system(size: 11, weight: .medium))
                        .lineLimit(1)
                    Spacer()
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .surfaceCard(cornerRadius: 11, highlighted: true, tint: model.lastMessageIsError ? .orange : .green)
            }

            let items = filteredAccounts
            if snapshotMode {
                LazyVGrid(
                    columns: [GridItem(.adaptive(minimum: 285), spacing: 16, alignment: .top)],
                    spacing: 16
                ) {
                    ForEach(items, id: \.uniqueID) { account in
                        poolCard(account)
                    }
                }
                .frame(maxHeight: .infinity, alignment: .top)
                .clipped()
            } else {
                ScrollView(.vertical, showsIndicators: true) {
                    if items.isEmpty {
                        VStack(spacing: 8) {
                            Text("暂无匹配的账号")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(.secondary)
                            if !searchText.isEmpty || filterTab != .all {
                                Button("重置筛选") { searchText = ""; filterTab = .all }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                            }
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 44)
                    } else {
                        LazyVGrid(
                            columns: [GridItem(.adaptive(minimum: 285), spacing: 16, alignment: .top)],
                            spacing: 16
                        ) {
                            ForEach(items, id: \.uniqueID) { account in
                                poolCard(account)
                            }
                        }
                        .padding(.bottom, 8)
                    }
                }
            }
        }
        .padding(16)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private func filterPill(_ tab: AccountFilterTab, count: Int) -> some View {
        let sel = filterTab == tab
        return Button(action: { filterTab = tab }) {
            Text("\(tab.rawValue) \(count)")
                .font(.system(size: 11.5, weight: sel ? .semibold : .regular))
                .monospacedDigit()
                .lineLimit(1)
                .fixedSize()
                .foregroundStyle(sel ? onPrimaryInk : CodexPalette.mutedText(colorScheme))
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .background(Capsule().fill(sel ? primaryInk : Color.clear))
        }
        .buttonStyle(.plain)
    }

    private var compactAccountFilterBar: some View {
        VStack(spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                TextField("筛选邮箱或备注…", text: $searchText)
                    .textFieldStyle(.plain)
                    .font(.system(size: 11))
                if !searchText.isEmpty {
                    Button(action: { searchText = "" }) {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 10))
                            .foregroundStyle(.tertiary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.055)))

            HStack(spacing: 3) {
                filterPill(.all, count: model.accounts.count)
                filterPill(.available, count: availableAccountCount)
                filterPill(.exhausted, count: exhaustedAccountCount)
                Spacer(minLength: 2)
                Button(sortOption.rawValue) {
                    let all = AccountSortOption.allCases
                    if let idx = all.firstIndex(of: sortOption) {
                        sortOption = all[(idx + 1) % all.count]
                    }
                }
                .buttonStyle(.plain)
                .font(.system(size: 9.5, weight: .medium))
                .foregroundStyle(brandBlue)
                .padding(.horizontal, 6)
                .padding(.vertical, 2.5)
                .background(Capsule().fill(brandBlue.opacity(0.10)))
                .help("点击切换排序方式（最快重置 / 默认顺位 / 余量最多）")
            }
        }
    }

    // MARK: - Right Column: Codex Native Usage Chart + Step-Area Quota Trend

    private var rightColumn: some View {
        VStack(alignment: .leading, spacing: 16) {
            usageStatsCard
                .lumoStagger(index: 1)
            quotaTrendWideCard
                .lumoStagger(index: 2)
        }
    }

    private var usageStatsCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("用量与折算 API 费用")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(CodexPalette.mutedText(colorScheme))

                    if let summary = model.tokenStats {
                        let today = summary.today
                        let hoveredDay = hoveredTokenDayKey.flatMap { key in summary.days7.first(where: { $0.dayKey == key }) }
                        let activeDay = hoveredDay ?? today
                        let isInspecting = hoveredDay != nil
                        let displayTokens: Int64 = isInspecting ? activeDay.totalTokens : {
                            switch tokenRange {
                            case .today: return today.totalTokens
                            case .week: return summary.total7dTokens
                            case .month: return summary.totalMonthTokens
                            }
                        }()
                        let displayCost: Double = isInspecting ? activeDay.estimatedCostUSD : {
                            switch tokenRange {
                            case .today: return today.estimatedCostUSD
                            case .week: return summary.total7dCostUSD
                            case .month: return summary.totalMonthCostUSD
                            }
                        }()

                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            Text(TokenStatsService.formatUSD(displayCost))
                                .font(.system(size: 26, weight: .bold, design: .monospaced))
                                .monospacedDigit()
                                .lumoNumericRoll()
                                .foregroundStyle(CodexPalette.primaryInk(colorScheme))
                            Text("≈ \(TokenStatsService.formatCNY(displayCost))")
                                .font(.system(size: 12.5, weight: .medium, design: .monospaced))
                                .monospacedDigit()
                                .foregroundStyle(CodexPalette.mutedText(colorScheme))
                            Text("·")
                                .foregroundStyle(CodexPalette.subtleText(colorScheme))
                            Text("\(TokenStatsService.formatTokens(displayTokens)) tokens")
                                .font(.system(size: 12, weight: .medium, design: .monospaced))
                                .monospacedDigit()
                                .foregroundStyle(CodexPalette.mutedText(colorScheme))
                        }
                    }
                }

                Spacer()

                HStack(spacing: 2) {
                    ForEach(TokenStatsRange.allCases, id: \.self) { r in
                        let selected = tokenRange == r && hoveredTokenDayKey == nil
                        Button(action: { tokenRange = r }) {
                            Text(r.rawValue)
                                .font(.system(size: 10.5, weight: selected ? .semibold : .medium))
                                .foregroundStyle(selected ? onPrimaryInk : CodexPalette.mutedText(colorScheme))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 4)
                                .background(Capsule().fill(selected ? primaryInk : Color.clear))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(2.5)
                .background(Capsule().fill(CodexPalette.insetBg(colorScheme)))
            }

            if let summary = model.tokenStats {
                let today = summary.today
                let chronoDays = Array(summary.days7.reversed())
                let maxCost = max(1.0, chronoDays.map(\.estimatedCostUSD).max() ?? 1.0)
                let peakDayKey = chronoDays.max(by: { $0.estimatedCostUSD < $1.estimatedCostUSD })?.dayKey
                let activeKey = hoveredTokenDayKey ?? peakDayKey

                HStack(alignment: .bottom, spacing: 10) {
                    // 纵轴费用刻度
                    VStack(alignment: .trailing) {
                        Text(TokenStatsService.formatUSD(maxCost))
                        Spacer()
                        Text(TokenStatsService.formatUSD(maxCost * 0.5))
                        Spacer()
                        Text("$0")
                    }
                    .font(.system(size: 9.5, design: .monospaced))
                    .foregroundStyle(CodexPalette.subtleText(colorScheme))
                    .frame(width: 44, height: 84)
                    .padding(.bottom, 18)

                    ZStack(alignment: .bottom) {
                        VStack {
                            Divider().overlay(CodexPalette.border(colorScheme))
                            Spacer()
                            Divider().overlay(CodexPalette.border(colorScheme))
                            Spacer()
                            Divider().overlay(CodexPalette.border(colorScheme))
                        }
                        .frame(height: 84)
                        .padding(.bottom, 18)

                        HStack(alignment: .bottom, spacing: 10) {
                            ForEach(chronoDays) { day in
                                let isPeakOrHovered = (day.dayKey == activeKey) && day.estimatedCostUSD > 0
                                let isToday = day.dayKey == today.dayKey
                                let ratio = day.estimatedCostUSD / maxCost
                                let barH = day.totalTokens > 0 ? max(8, CGFloat(sqrt(ratio)) * 68.0) : 4
                                VStack(spacing: 4) {
                                    Spacer(minLength: 0)
                                    if isPeakOrHovered {
                                        Text(TokenStatsService.formatUSD(day.estimatedCostUSD))
                                            .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                                            .monospacedDigit()
                                            .foregroundStyle(onPrimaryInk)
                                            .padding(.horizontal, 6.5)
                                            .padding(.vertical, 2)
                                            .background(Capsule().fill(primaryInk))
                                            .fixedSize()
                                    } else if isToday && day.estimatedCostUSD > 0 {
                                        Text(TokenStatsService.formatUSD(day.estimatedCostUSD))
                                            .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                                            .monospacedDigit()
                                            .foregroundStyle(CodexPalette.mutedText(colorScheme))
                                            .fixedSize()
                                    }
                                    RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                                        .fill(
                                            isPeakOrHovered
                                            ? primaryInk
                                            : (isToday
                                                ? CodexPalette.primaryInk(colorScheme).opacity(colorScheme == .dark ? 0.65 : 0.72)
                                                : (colorScheme == .dark ? Color.white.opacity(day.totalTokens > 0 ? 0.16 : 0.06) : Color.black.opacity(day.totalTokens > 0 ? 0.12 : 0.05)))
                                        )
                                        .frame(maxWidth: 20, minHeight: barH, maxHeight: barH)
                                        .animation(reduceMotion ? .none : LumoSpring.card, value: isPeakOrHovered)
                                    Text(TokenStatsService.shortDayLabel(for: day.dayKey))
                                        .font(.system(size: 10, weight: (isPeakOrHovered || isToday) ? .semibold : .regular, design: .monospaced))
                                        .foregroundStyle((isPeakOrHovered || isToday) ? CodexPalette.primaryInk(colorScheme) : CodexPalette.mutedText(colorScheme))
                                        .lineLimit(1)
                                }
                                .frame(maxWidth: .infinity, minHeight: 112, maxHeight: 112, alignment: .bottom)
                                .contentShape(Rectangle())
                                .onHover { inside in
                                    if inside { hoveredTokenDayKey = day.dayKey }
                                    else if hoveredTokenDayKey == day.dayKey { hoveredTokenDayKey = nil }
                                }
                            }
                        }
                    }
                }
            } else {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("正在统计本地 Codex 会话 Token 费用…")
                        .font(.system(size: 11.5))
                        .foregroundStyle(CodexPalette.mutedText(colorScheme))
                }
                .frame(height: 84)
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .surfaceCard(cornerRadius: 16)
    }

    private var quotaTrendWideCard: some View {
        let activeKey = model.effectiveActiveAccount?.uniqueID
        let available = QuotaHistoryService.availableMetrics(in: model.quotaSamples, range: quotaRange, now: model.now, accountKey: activeKey)
        let effectiveMetric: QuotaWindowMetric = {
            if available.contains(quotaMetric) { return quotaMetric }
            if let active = model.effectiveActiveAccount {
                if active.fiveHourRemaining != nil && available.contains(.fiveHour) { return .fiveHour }
                if active.weeklyRemaining != nil && available.contains(.weekly) { return .weekly }
            }
            return available.first ?? .weekly
        }()
        let series = QuotaHistoryService.buildSeries(
            from: model.quotaSamples,
            range: quotaRange,
            metric: effectiveMetric,
            now: model.now,
            knownResetTimestamps: model.knownGlobalResetTimestamps,
            accountKey: activeKey
        )

        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                if let pt = hoveredQuotaPoint {
                    let tStr = quotaRange == .hours24 ? AppFormat.time(Date(timeIntervalSince1970: pt.timestamp)) : AppFormat.shortResetDate(pt.timestamp)
                    Text("\(tStr) · 剩余 \(pt.remaining)%")
                        .font(.system(size: 13, weight: .semibold, design: .monospaced))
                        .monospacedDigit()
                        .foregroundStyle(pt.isResetPeak ? emerald : (pt.remaining <= 15 ? crimson : CodexPalette.primaryInk(colorScheme)))
                } else {
                    let acctName = model.effectiveActiveAccount.map { "\($0.displayName) · " } ?? ""
                    Text("电量趋势 · \(acctName)\(effectiveMetric == .fiveHour ? "5h 窗口" : "周额度")")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(CodexPalette.primaryInk(colorScheme))
                }

                if let latest = series.latestPoint {
                    HStack(spacing: 4) {
                        Circle().fill(emerald).frame(width: 5.5, height: 5.5)
                        Text(series.resets.isEmpty ? "当前 \(latest.remaining)%" : "回满跃升 100% · 当前 \(latest.remaining)%")
                            .font(.system(size: 10, weight: .medium, design: .monospaced))
                            .monospacedDigit()
                            .foregroundStyle(CodexPalette.mutedText(colorScheme))
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(CodexPalette.insetBg(colorScheme)))
                }

                Spacer()

                if available.count > 1 {
                    HStack(spacing: 2) {
                        ForEach(available, id: \.self) { m in
                            let sel = effectiveMetric == m
                            Button(action: { quotaMetric = m; hoveredQuotaPoint = nil }) {
                                Text(m.rawValue)
                                    .font(.system(size: 10, weight: sel ? .semibold : .medium))
                                    .foregroundStyle(sel ? onPrimaryInk : CodexPalette.mutedText(colorScheme))
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3.5)
                                    .background(Capsule().fill(sel ? primaryInk : Color.clear))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(2)
                    .background(Capsule().fill(CodexPalette.insetBg(colorScheme)))
                }

                HStack(spacing: 2) {
                    ForEach(QuotaTrendRange.allCases, id: \.self) { r in
                        let sel = quotaRange == r
                        Button(action: { quotaRange = r; hoveredQuotaPoint = nil }) {
                            Text(r.rawValue)
                                .font(.system(size: 10.5, weight: sel ? .semibold : .medium))
                                .foregroundStyle(sel ? onPrimaryInk : CodexPalette.mutedText(colorScheme))
                                .padding(.horizontal, 9)
                                .padding(.vertical, 3.5)
                                .background(Capsule().fill(sel ? primaryInk : Color.clear))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(2)
                .background(Capsule().fill(CodexPalette.insetBg(colorScheme)))
            }

            if series.isEmpty {
                Text("正在持续记录该账号的额度变化，稍后生成趋势曲线")
                    .font(.system(size: 11.5))
                    .foregroundStyle(CodexPalette.mutedText(colorScheme))
                    .frame(height: 92)
            } else {
                QuotaTrendChartView(
                    series: series,
                    hoveredPoint: $hoveredQuotaPoint,
                    lineColor: primaryInk,
                    resetColor: emerald
                )
                .frame(height: 112)

                HStack {
                    if let minPt = series.minPoint {
                        let mt = quotaRange == .hours24 ? AppFormat.time(Date(timeIntervalSince1970: minPt.timestamp)) : AppFormat.shortResetDate(minPt.timestamp)
                        Text(minPt.remaining == 0 ? "● 曾触底 0% (\(mt))" : "● 最低 \(minPt.remaining)% (\(mt))")
                            .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                            .monospacedDigit()
                            .foregroundStyle(minPt.remaining <= 15 ? crimson : CodexPalette.mutedText(colorScheme))
                    }
                    Spacer()
                    if let latestReset = series.resets.last {
                        let rt = quotaRange == .hours24 ? AppFormat.time(Date(timeIntervalSince1970: latestReset.timestamp)) : AppFormat.shortResetDate(latestReset.timestamp)
                        Text(series.resets.count > 1 ? "⚡ 重置 \(series.resets.count) 次（最近 \(rt)）" : "⚡ \(rt) 回满 \(latestReset.toRemaining)%")
                            .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                            .monospacedDigit()
                            .foregroundStyle(emerald)
                    } else {
                        Text("\(effectiveMetric == .fiveHour ? "5 小时窗口" : "周额度") · 暂无重置跃升")
                            .font(.system(size: 10.5))
                            .foregroundStyle(CodexPalette.subtleText(colorScheme))
                    }
                }
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .surfaceCard(cornerRadius: 16)
    }

    // 底部通栏 Tibo 全员重置调度预告条（彻底告别窄竖框孤字折行！）
    private var tiboHorizontalBar: some View {
        let status = model.tibo
        let summaryText: String = {
            guard let status else { return "正在获取 Tibo 全员重置预告…" }
            let rawQuote = TiboService.activeQuote(for: status)
            if status.isPromised || status.teaseActive {
                if rawQuote.isEmpty { return "已发布全员重置信号，请留意到账时间" }
                if showOriginalTiboQuote { return rawQuote }
                return model.tiboTranslatedQuote ?? TiboService.fallbackChineseSummary(for: status, rawQuote: rawQuote)
            }
            return status.answer == "yes" ? "今日已完成全员重置，符合条件的账号额度已回满" : "暂未发布新的全员重置预告，号池按设定策略自动守护"
        }()

        return HStack(spacing: 10) {
            Text("调度预告")
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(CodexPalette.mutedText(colorScheme))
                .padding(.horizontal, 8.5)
                .padding(.vertical, 3.5)
                .background(Capsule().fill(CodexPalette.insetBg(colorScheme)))
                .fixedSize()

            Text("Tibo 全员重置")
                .font(.system(size: 12.5, weight: .bold))
                .foregroundStyle(CodexPalette.primaryInk(colorScheme))
                .fixedSize()

            Text("·")
                .foregroundStyle(CodexPalette.subtleText(colorScheme))

            Text(summaryText)
                .font(.system(size: 12))
                .foregroundStyle(CodexPalette.mutedText(colorScheme))
                .lineLimit(1)
                .truncationMode(.tail)

            Spacer(minLength: 8)

            if let status, !TiboService.activeQuote(for: status).isEmpty, !TiboService.containsMostlyChinese(TiboService.activeQuote(for: status)) {
                Button(showOriginalTiboQuote ? "中文" : "原文") {
                    showOriginalTiboQuote.toggle()
                }
                .buttonStyle(.plain)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(CodexPalette.skyLink)
                .fixedSize()
            }

            if exhaustedAccountCount > 0 {
                Text("待恢复账号 \(exhaustedAccountCount) 个")
                    .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(CodexPalette.primaryInk(colorScheme))
                    .fixedSize()
            }

            if let p24 = status?.probability24 {
                Text("24H \(p24)%")
                    .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(onPrimaryInk)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(Capsule().fill(primaryInk))
                    .fixedSize()
            } else if let nextReset = model.accounts.compactMap(\.weeklyResetsAt).filter({ $0 > model.now.timeIntervalSince1970 }).min() {
                Text(AppFormat.countdown(until: nextReset, now: model.now))
                    .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(onPrimaryInk)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(Capsule().fill(primaryInk))
                    .fixedSize()
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 13)
        .frame(maxWidth: .infinity)
        .surfaceCard(cornerRadius: 14)
    }

    // MARK: - Billing & Cost Analytics Pane (Codex Native Monochrome Editorial)

    private var analyticsPaneBody: some View {
        VStack(alignment: .leading, spacing: 16) {
            analyticsRangeStrip
                .padding(.horizontal, 26)
                .padding(.top, 16)

            if snapshotMode {
                analyticsContent
                    .padding(.horizontal, 26)
                    .padding(.bottom, 18)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            } else {
                ScrollView(.vertical, showsIndicators: true) {
                    analyticsContent
                        .padding(.horizontal, 26)
                        .padding(.bottom, 22)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private var analyticsRangeStrip: some View {
        HStack(spacing: 12) {
            HStack(spacing: 2) {
                ForEach(TokenStatsRange.allCases, id: \.self) { r in
                    let sel = analyticsRange == r
                    Button(action: {
                        analyticsRange = r
                        hoveredAnalyticsHour = nil
                    }) {
                        Text(r.rawValue)
                            .font(.system(size: 11.5, weight: sel ? .semibold : .medium))
                            .lineLimit(1)
                            .fixedSize()
                            .foregroundStyle(sel ? onPrimaryInk : CodexPalette.mutedText(colorScheme))
                            .padding(.horizontal, 14)
                            .padding(.vertical, 5.5)
                            .background(Capsule().fill(sel ? primaryInk : Color.clear))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(3)
            .background(Capsule().fill(CodexPalette.insetBg(colorScheme)))
            .fixedSize()

            Spacer(minLength: 8)

            Text("按官方 API 公开费率估算实际价值（仅供参考）")
                .font(.system(size: 11))
                .foregroundStyle(CodexPalette.subtleText(colorScheme))
                .lineLimit(1)
        }
    }

    @ViewBuilder
    private var analyticsContent: some View {
        if let summary = model.tokenStats {
            let bd = summary.breakdown(for: analyticsRange)
            let fc = summary.forecast
            VStack(alignment: .leading, spacing: 18) {
                analyticsKpiRow(bd: bd, forecast: fc)
                    .lumoStagger(index: 0)
                HStack(alignment: .top, spacing: 18) {
                    analyticsDailyTrendCard(summary: summary)
                        .frame(minWidth: 0, maxWidth: .infinity)
                    analyticsHourlyCard(hourly: bd.hourly)
                        .frame(minWidth: 0, maxWidth: .infinity)
                }
                .lumoStagger(index: 1)
                HStack(alignment: .top, spacing: 18) {
                    analyticsProjectCard(projects: bd.projects, totalCost: bd.estimatedCostUSD)
                        .frame(minWidth: 0, maxWidth: .infinity)
                    VStack(spacing: 18) {
                        analyticsAccountCard(accounts: bd.accounts, totalCost: bd.estimatedCostUSD)
                        analyticsModelCard(models: bd.models, totalCost: bd.estimatedCostUSD)
                    }
                    .frame(minWidth: 0, maxWidth: .infinity)
                }
                .lumoStagger(index: 2)
            }
        } else {
            VStack(spacing: 12) {
                ProgressView()
                Text("正在分析本地会话的多维账单与价值预告…")
                    .font(.system(size: 12.5))
                    .foregroundStyle(CodexPalette.mutedText(colorScheme))
            }
            .frame(maxWidth: .infinity, minHeight: 260)
        }
    }

    private func analyticsKpiRow(bd: TokenPeriodBreakdown, forecast: TokenCostForecast) -> some View {
        let peakHour = bd.hourly.max(by: { $0.estimatedCostUSD < $1.estimatedCostUSD })
        let peakText = (peakHour?.totalTokens ?? 0) > 0
            ? String(format: "高峰 %02d:00", peakHour?.hour ?? 0)
            : "暂无活跃时段"

        return HStack(spacing: 16) {
            analyticsKpiCard(
                title: "\(analyticsRange.rawValue)折算价值",
                value: TokenStatsService.formatUSD(bd.estimatedCostUSD),
                badge: TokenStatsService.formatCNY(bd.estimatedCostUSD),
                badgeTint: nil,
                subtitle: "缓存省下 \(TokenStatsService.formatUSD(bd.cacheSavedUSD))",
                subtitleColor: emerald
            )
            analyticsKpiCard(
                title: "本月预计价值",
                value: TokenStatsService.formatUSD(forecast.monthForecastUSD),
                badge: "≈ Plus \(String(format: "%.0f", max(0, forecast.plusValueMultiple)))×",
                badgeTint: nil,
                subtitle: "日均 \(TokenStatsService.formatUSD(forecast.recentDailyAvgUSD)) · 周预告 \(TokenStatsService.formatUSD(forecast.weekForecastUSD))",
                subtitleColor: CodexPalette.mutedText(colorScheme)
            )
            analyticsKpiCard(
                title: "累计 Token",
                value: TokenStatsService.formatTokens(bd.totalTokens),
                badge: bd.cacheHitRate.map { "缓存 \($0)%" } ?? "无缓存",
                badgeTint: emerald,
                subtitle: "输出 \(TokenStatsService.formatTokens(bd.outputTokens)) · 净输入 \(TokenStatsService.formatTokens(max(0, bd.inputTokens - bd.cachedInputTokens)))",
                subtitleColor: CodexPalette.mutedText(colorScheme)
            )
            analyticsKpiCard(
                title: "活跃项目",
                value: "\(bd.projects.count) 个项目",
                badge: "\(bd.sessionCount) 会话",
                badgeTint: nil,
                subtitle: "\(peakText) · \(bd.accounts.count) 个账号参与",
                subtitleColor: CodexPalette.mutedText(colorScheme)
            )
        }
    }

    private func analyticsKpiCard(
        title: String,
        value: String,
        badge: String,
        badgeTint: Color?,
        subtitle: String,
        subtitleColor: Color
    ) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 6) {
                Text(title)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(CodexPalette.mutedText(colorScheme))
                    .lineLimit(1)
                Spacer(minLength: 4)
                Text(badge)
                    .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(badgeTint ?? CodexPalette.mutedText(colorScheme))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(badgeTint != nil ? CodexPalette.emeraldBg(colorScheme) : CodexPalette.insetBg(colorScheme)))
                    .lineLimit(1)
                    .fixedSize()
            }
            Text(value)
                .font(.system(size: 27, weight: .bold, design: .monospaced))
                .monospacedDigit()
                .lumoNumericRoll()
                .foregroundStyle(CodexPalette.primaryInk(colorScheme))
                .lineLimit(1)
                .minimumScaleFactor(0.76)
            Text(subtitle)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(subtitleColor)
                .lineLimit(1)
                .minimumScaleFactor(0.82)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 18)
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
        .surfaceCard(cornerRadius: 14)
    }

    private func analyticsDailyTrendCard(summary: TokenUsageSummary) -> some View {
        let slice = Array(summary.days.prefix(analyticsDailyWindow).reversed())
        let maxCost = max(0.01, slice.map(\.estimatedCostUSD).max() ?? 0.01)
        let peakDayKey = slice.max(by: { $0.estimatedCostUSD < $1.estimatedCostUSD })?.dayKey
        let inspected = hoveredAnalyticsDayKey.flatMap { k in slice.first(where: { $0.dayKey == k }) }
        let tickIndices: [Int] = {
            if slice.isEmpty { return [] }
            if analyticsDailyWindow <= 7 { return Array(slice.indices) }
            let step = max(1, (slice.count - 1) / 4)
            var out = Array(stride(from: 0, to: slice.count - 1, by: step))
            if out.last != slice.count - 1 { out.append(slice.count - 1) }
            return out
        }()

        return VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                if let d = inspected {
                    Text("\(TokenStatsService.shortDayLabel(for: d.dayKey)) · \(TokenStatsService.formatUSD(d.estimatedCostUSD)) (\(TokenStatsService.formatCNY(d.estimatedCostUSD)))")
                        .font(.system(size: 13, weight: .semibold, design: .monospaced))
                        .monospacedDigit()
                        .foregroundStyle(CodexPalette.primaryInk(colorScheme))
                } else {
                    Text("每日价值趋势")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(CodexPalette.primaryInk(colorScheme))
                }
                Spacer()
                HStack(spacing: 2) {
                    ForEach([7, 30], id: \.self) { w in
                        let sel = analyticsDailyWindow == w
                        Button(action: { analyticsDailyWindow = w; hoveredAnalyticsDayKey = nil }) {
                            Text("\(w)天")
                                .font(.system(size: 10.5, weight: sel ? .semibold : .medium))
                                .foregroundStyle(sel ? onPrimaryInk : CodexPalette.mutedText(colorScheme))
                                .padding(.horizontal, 9)
                                .padding(.vertical, 3.5)
                                .background(Capsule().fill(sel ? primaryInk : Color.clear))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(2.5)
                .background(Capsule().fill(CodexPalette.insetBg(colorScheme)))
            }

            VStack(spacing: 8) {
                ZStack(alignment: .bottom) {
                    VStack {
                        Divider().overlay(CodexPalette.border(colorScheme))
                        Spacer()
                        Divider().overlay(CodexPalette.border(colorScheme))
                        Spacer()
                        Divider().overlay(CodexPalette.border(colorScheme))
                    }
                    .frame(height: 102)

                    HStack(alignment: .bottom, spacing: analyticsDailyWindow <= 7 ? 16 : 5) {
                        ForEach(slice, id: \.dayKey) { day in
                            let isPeak = day.dayKey == peakDayKey && day.totalTokens > 0
                            let isToday = day.dayKey == summary.today.dayKey
                            let sel = inspected?.dayKey == day.dayKey || (inspected == nil && isPeak)
                            let ratio = day.estimatedCostUSD / maxCost
                            let barH: CGFloat = day.totalTokens > 0 ? max(7, CGFloat(sqrt(ratio)) * 96.0) : 3
                            VStack {
                                Spacer(minLength: 0)
                                RoundedRectangle(cornerRadius: analyticsDailyWindow <= 7 ? 5 : 3, style: .continuous)
                                    .fill(
                                        sel
                                        ? primaryInk
                                        : (isToday
                                            ? primaryInk.opacity(0.68)
                                            : (colorScheme == .dark ? Color.white.opacity(day.totalTokens > 0 ? 0.18 : 0.06) : Color.black.opacity(day.totalTokens > 0 ? 0.13 : 0.05)))
                                    )
                                    .frame(maxWidth: analyticsDailyWindow <= 7 ? 20 : 8, minHeight: barH, maxHeight: barH)
                                    .animation(reduceMotion ? .none : LumoSpring.card, value: barH)
                            }
                            .frame(maxWidth: .infinity, minHeight: 102, maxHeight: 102, alignment: .bottom)
                            .contentShape(Rectangle())
                            .onHover { inside in
                                if inside { hoveredAnalyticsDayKey = day.dayKey }
                                else if hoveredAnalyticsDayKey == day.dayKey { hoveredAnalyticsDayKey = nil }
                            }
                        }
                    }
                }

                HStack {
                    ForEach(Array(tickIndices.enumerated()), id: \.offset) { pos, idx in
                        if pos > 0 { Spacer(minLength: 4) }
                        let day = slice[idx]
                        let isEmphasis = day.dayKey == summary.today.dayKey || day.dayKey == peakDayKey
                        Text(analyticsDailyWindow <= 7 ? TokenStatsService.shortDayLabel(for: day.dayKey) : String(day.dayKey.suffix(5)))
                            .font(.system(size: 10, weight: isEmphasis ? .semibold : .regular, design: .monospaced))
                            .monospacedDigit()
                            .foregroundStyle(isEmphasis ? CodexPalette.primaryInk(colorScheme) : CodexPalette.mutedText(colorScheme))
                            .lineLimit(1)
                    }
                }
            }
        }
        .padding(20)
        .surfaceCard(cornerRadius: 14)
    }

    private func analyticsHourlyCard(hourly: [HourlyTokenStat]) -> some View {
        let maxTok = max(Int64(1), hourly.map(\.totalTokens).max() ?? 1)
        let peakHour = hourly.max(by: { $0.totalTokens < $1.totalTokens })?.hour
        let inspected = hoveredAnalyticsHour.flatMap { h in hourly.first(where: { $0.hour == h }) }

        return VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                if let h = inspected {
                    Text(String(format: "%02d:00–%02d:59 · %@ · %@", h.hour, h.hour, TokenStatsService.formatTokens(h.totalTokens), TokenStatsService.formatUSD(h.estimatedCostUSD)))
                        .font(.system(size: 13, weight: .semibold, design: .monospaced))
                        .monospacedDigit()
                        .foregroundStyle(CodexPalette.primaryInk(colorScheme))
                } else {
                    Text("24 小时活跃热力")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(CodexPalette.primaryInk(colorScheme))
                }
                Spacer()
                if let pk = peakHour, (hourly.first(where: { $0.hour == pk })?.totalTokens ?? 0) > 0 {
                    Text(String(format: "峰值 %02d 时", pk))
                        .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(onPrimaryInk)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 3.5)
                        .background(Capsule().fill(primaryInk))
                }
            }

            VStack(spacing: 8) {
                ZStack(alignment: .bottom) {
                    VStack {
                        Divider().overlay(CodexPalette.border(colorScheme))
                        Spacer()
                        Divider().overlay(CodexPalette.border(colorScheme))
                        Spacer()
                        Divider().overlay(CodexPalette.border(colorScheme))
                    }
                    .frame(height: 102)

                    HStack(alignment: .bottom, spacing: 5) {
                        ForEach(hourly) { h in
                            let isPeak = h.hour == peakHour && h.totalTokens > 0
                            let sel = inspected?.hour == h.hour
                            let ratio = Double(h.totalTokens) / Double(maxTok)
                            let barH: CGFloat = h.totalTokens > 0 ? max(7, CGFloat(sqrt(ratio)) * 96.0) : 3
                            let intensity = max(0.14, min(0.88, ratio))
                            VStack {
                                Spacer(minLength: 0)
                                RoundedRectangle(cornerRadius: 3.5, style: .continuous)
                                    .fill(
                                        (sel || isPeak)
                                        ? primaryInk
                                        : primaryInk.opacity(h.totalTokens > 0 ? intensity * 0.72 : 0.06)
                                    )
                                    .frame(maxWidth: 9, minHeight: barH, maxHeight: barH)
                                    .animation(reduceMotion ? .none : LumoSpring.card, value: barH)
                            }
                            .frame(maxWidth: .infinity, minHeight: 102, maxHeight: 102, alignment: .bottom)
                            .contentShape(Rectangle())
                            .onHover { inside in
                                if inside { hoveredAnalyticsHour = h.hour }
                                else if hoveredAnalyticsHour == h.hour { hoveredAnalyticsHour = nil }
                            }
                        }
                    }
                }

                HStack {
                    ForEach([0, 6, 12, 18, 23], id: \.self) { hr in
                        if hr > 0 { Spacer(minLength: 4) }
                        Text(String(format: "%02d", hr))
                            .font(.system(size: 10, weight: hr == peakHour ? .semibold : .regular, design: .monospaced))
                            .monospacedDigit()
                            .foregroundStyle(hr == peakHour ? CodexPalette.primaryInk(colorScheme) : CodexPalette.mutedText(colorScheme))
                    }
                }
            }
        }
        .padding(20)
        .surfaceCard(cornerRadius: 14)
    }

    private func analyticsProjectCard(projects: [ProjectTokenStat], totalCost: Double) -> some View {
        let limit = (snapshotMode || !showAllAnalyticsProjects) ? 5 : 12
        let top = Array(projects.prefix(limit))
        let denom = max(0.0001, totalCost)
        return VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 6) {
                Text("项目分布")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(CodexPalette.primaryInk(colorScheme))
                Spacer()
                if !snapshotMode && projects.count > 5 {
                    Button(showAllAnalyticsProjects ? "收起" : "展开全部 \(projects.count) 个") {
                        withAnimation(reduceMotion ? .none : LumoSpring.card) {
                            showAllAnalyticsProjects.toggle()
                        }
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(CodexPalette.skyLink)
                } else {
                    Text("共 \(projects.count) 个")
                        .font(.system(size: 11))
                        .foregroundStyle(CodexPalette.mutedText(colorScheme))
                }
            }
            if top.isEmpty {
                Text("该周期内暂无项目消耗记录")
                    .font(.system(size: 11.5))
                    .foregroundStyle(CodexPalette.mutedText(colorScheme))
                    .padding(.vertical, 14)
            } else {
                VStack(spacing: 14) {
                    ForEach(Array(top.enumerated()), id: \.element.id) { idx, proj in
                        let share = min(1.0, proj.estimatedCostUSD / denom)
                        analyticsRankRow(
                            title: proj.displayName,
                            tag: "\(proj.sessionCount) 会话",
                            tokens: proj.totalTokens,
                            costUSD: proj.estimatedCostUSD,
                            share: share,
                            color: idx == 0 ? primaryInk : primaryInk.opacity(max(0.28, 0.78 - Double(idx) * 0.14)),
                            helpText: proj.projectPath.isEmpty ? nil : proj.projectPath
                        )
                    }
                }
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .surfaceCard(cornerRadius: 14)
    }

    private func analyticsAccountCard(accounts: [AccountTokenStat], totalCost: Double) -> some View {
        let denom = max(0.0001, totalCost)
        return VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 6) {
                Text("账号分布")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(CodexPalette.primaryInk(colorScheme))
                Spacer()
                Text("共 \(accounts.count) 个")
                    .font(.system(size: 11))
                    .foregroundStyle(CodexPalette.mutedText(colorScheme))
            }
            if accounts.isEmpty {
                Text("该周期内暂无账号消耗记录")
                    .font(.system(size: 11.5))
                    .foregroundStyle(CodexPalette.mutedText(colorScheme))
                    .padding(.vertical, 10)
            } else {
                VStack(spacing: 12) {
                    ForEach(Array(accounts.enumerated()), id: \.element.id) { idx, stat in
                        let info = model.accountDisplayInfo(for: stat.accountKey)
                        let share = min(1.0, stat.estimatedCostUSD / denom)
                        analyticsRankRow(
                            title: info.name,
                            tag: info.plan ?? "\(stat.sessionCount) 会话",
                            tokens: stat.totalTokens,
                            costUSD: stat.estimatedCostUSD,
                            share: share,
                            color: idx == 0 ? primaryInk : primaryInk.opacity(0.45),
                            helpText: info.subtitle
                        )
                    }
                }
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .surfaceCard(cornerRadius: 14)
    }

    // 极简单条堆叠式「模型分布」卡片（完全还原 Stitch 设计稿）
    private func analyticsModelCard(models: [ModelTokenStat], totalCost: Double) -> some View {
        let denom = max(0.0001, totalCost)
        let topModels = Array(models.prefix(4))
        let shades: [Double] = [1.0, 0.35, 0.20, 0.12]

        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("模型分布")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(CodexPalette.primaryInk(colorScheme))
                Spacer()
                Text("共 \(models.count) 种")
                    .font(.system(size: 11))
                    .foregroundStyle(CodexPalette.mutedText(colorScheme))
            }
            if topModels.isEmpty {
                Text("该周期内暂无模型消耗记录")
                    .font(.system(size: 11.5))
                    .foregroundStyle(CodexPalette.mutedText(colorScheme))
            } else {
                GeometryReader { geo in
                    HStack(spacing: 2) {
                        ForEach(Array(topModels.enumerated()), id: \.element.id) { idx, m in
                            let share = max(0.02, min(1.0, m.estimatedCostUSD / denom))
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .fill(primaryInk.opacity(shades[min(idx, shades.count - 1)]))
                                .frame(width: max(6, (geo.size.width - CGFloat(max(0, topModels.count - 1)) * 2) * CGFloat(share)))
                        }
                    }
                }
                .frame(height: 8)

                HStack(spacing: 14) {
                    ForEach(Array(topModels.prefix(3).enumerated()), id: \.element.id) { idx, m in
                        let pct = Int(((m.estimatedCostUSD / denom) * 100).rounded())
                        HStack(spacing: 5) {
                            Circle()
                                .fill(primaryInk.opacity(shades[min(idx, shades.count - 1)]))
                                .frame(width: 6.5, height: 6.5)
                            Text("\(m.displayName) · \(pct)%")
                                .font(.system(size: 11, weight: idx == 0 ? .semibold : .regular, design: .monospaced))
                                .foregroundStyle(idx == 0 ? CodexPalette.primaryInk(colorScheme) : CodexPalette.mutedText(colorScheme))
                                .lineLimit(1)
                        }
                    }
                    Spacer(minLength: 0)
                }
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .surfaceCard(cornerRadius: 14)
    }

    private func analyticsRankRow(
        title: String,
        tag: String,
        tokens: Int64,
        costUSD: Double,
        share: Double,
        color: Color,
        helpText: String?
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(title)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(CodexPalette.primaryInk(colorScheme))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(tag)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(CodexPalette.mutedText(colorScheme))
                    .padding(.horizontal, 6.5)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(CodexPalette.insetBg(colorScheme)))
                    .lineLimit(1)
                    .fixedSize()
                Spacer(minLength: 8)
                Text(TokenStatsService.formatTokens(tokens))
                    .font(.system(size: 11, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(CodexPalette.subtleText(colorScheme))
                Text(TokenStatsService.formatUSD(costUSD))
                    .font(.system(size: 12.5, weight: .bold, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(CodexPalette.primaryInk(colorScheme))
                    .frame(width: 64, alignment: .trailing)
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(CodexPalette.insetBg(colorScheme))
                    Capsule()
                        .fill(color)
                        .frame(width: max(4, geo.size.width * CGFloat(share)))
                }
            }
            .frame(height: 5)
        }
        .help(helpText ?? title)
    }

    // MARK: - Bottom Bar & Embedded Settings Pane

    private var bottomBar: some View {
        VStack(spacing: 0) {
            Rectangle()
                .fill(CodexPalette.border(colorScheme))
                .frame(height: 1)
            HStack(spacing: 8) {
                Spacer()
                Text("令牌仅存本机 · 100% 官方原版无感通道 · 关闭窗口后仍在菜单栏后台守护")
                    .font(.system(size: 10.5))
                    .foregroundStyle(CodexPalette.subtleText(colorScheme))
                Spacer()
                if let readyVer = model.readyUpdateVersion {
                    Button("⚡ 立即更新至 v\(readyVer)") {
                        model.installReadyUpdateIfAvailable()
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(onPrimaryInk)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 3.5)
                    .background(Capsule().fill(primaryInk))
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 9)
        }
    }

    private var settingsPaneBody: some View {
        DesktopSettingsPaneView(model: model) {
            withAnimation(.easeOut(duration: 0.14)) { viewMode = .skins }
        }
    }
}

/// 号池卡片只展示当前账号自己的额度与时间，不为单窗口套餐补造另一项额度。
private struct PoolAccountCard: View {
    let account: AccountInfo
    @ObservedObject var model: AppModel
    @Environment(\.colorScheme) private var scheme
    @Environment(\.lumoSnapshotMode) private var snapshot
    private var current: Bool { model.effectiveActiveAccount?.uniqueID == account.uniqueID }
    private var preferred: Bool { model.preferredAccountKey == account.uniqueID }
    private var exhausted: Bool { SeamlessSwitchEngine.isAccountExhausted(account) }
    private var pending: Bool { model.isDesktopAuthDesynced && !current && account.isVerifiedActive(in: model.accounts) }
    private var ink: Color { CodexPalette.primaryInk(scheme) }
    private var muted: Color { CodexPalette.mutedText(scheme) }
    private var status: String {
        if account.needsRelogin { return "需重登" }
        if pending { return "待重启" }
        if exhausted { return current ? "当前 · 已耗尽" : "冷却中" }
        if current { return "当前" }
        return account.headlineRemaining == nil ? "待刷新" : "可用"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 6) {
                Text(account.displayName).font(.system(size: 15, weight: .semibold)).lineLimit(1).help(account.displayName)
                Text(account.planDisplay).font(.system(size: 11, weight: .medium))
                    .padding(.horizontal, 7).padding(.vertical, 3).background(CodexPalette.insetBg(scheme), in: Capsule()).lineLimit(1)
                if preferred { Image(systemName: "star.fill").font(.caption).accessibilityLabel("优先消耗") }
                Spacer(minLength: 0)
                Text(status).font(.system(size: 12, weight: .medium)).fixedSize()
                    .foregroundStyle(account.needsRelogin ? CodexPalette.crimson(scheme) : (current && !exhausted ? CodexPalette.emerald(scheme) : muted))
            }
            Text(account.email).font(.system(size: 12)).foregroundStyle(muted).lineLimit(1).truncationMode(.middle).help(account.email).padding(.top, -9)
            VStack(alignment: .leading, spacing: 12) {
                if account.needsRelogin {
                    Label("登录已失效", systemImage: "exclamationmark.circle").foregroundStyle(CodexPalette.crimson(scheme))
                    Text("重新登录后可刷新额度并恢复调度。").foregroundStyle(muted)
                } else {
                    if account.fiveHourRemaining != nil || !account.headlineIsWeekly {
                        quota("5 小时额度", account.fiveHourRemaining, account.fiveHourResetsAt, CodexPalette.emerald(scheme))
                    }
                    if account.weeklyRemaining != nil || account.weeklyResetsAt != nil {
                        quota("周额度", account.weeklyRemaining, account.weeklyResetsAt, ink)
                    }
                }
            }.font(.system(size: 12)).frame(maxWidth: .infinity, minHeight: 78, alignment: .leading)
            Divider()
            HStack(spacing: 10) {
                if account.needsRelogin {
                    Button("重新登录") { model.beginRelogin(account) }
                } else if current && model.isDesktopAuthDesynced {
                    Button("同步凭据") { model.syncAuthToLiveDesktopAccount() }
                } else if exhausted || account.headlineRemaining == nil {
                    Button(exhausted ? "检测恢复" : "刷新额度") { model.refreshAction() }.disabled(model.isRefreshing)
                } else if current || pending {
                    Text(pending ? "待重启" : (model.usageMode == .desktop ? "桌面端使用中" : "CLI 使用中")).foregroundStyle(muted)
                } else {
                    Button { model.switchAccount(account) } label: {
                        Text("切至此号").padding(.horizontal, 12).padding(.vertical, 6)
                            .foregroundStyle(CodexPalette.onPrimary(scheme)).background(ink, in: Capsule())
                            .contentShape(Capsule())
                    }
                }
                Spacer(minLength: 0)
                if !account.needsRelogin {
                    Button(preferred ? "取消优先" : "设为优先") { model.togglePreferredAccount(account) }
                }
                if !snapshot {
                    Menu("更多") { actions }.menuStyle(.borderlessButton).fixedSize()
                }
            }.buttonStyle(.plain).font(.system(size: 12, weight: .medium)).lineLimit(1).frame(height: 30)
        }
        .padding(16).background(CodexPalette.cardBg(scheme), in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(current ? ink : CodexPalette.border(scheme), lineWidth: current ? 1.5 : 1))
        .contextMenu { actions }.disabled(model.isSwitching)
    }

    @ViewBuilder private var actions: some View {
        if !current && !account.needsRelogin { Button("切换到此账号") { model.switchAccount(account) } }
        Button("重命名备注…") { model.promptRenameAccount(account) }
        if account.resetCredits > 0 {
            Button("使用重置卡（剩余 \(account.resetCredits) 张）") { model.promptRedeemResetCredit(account) }
        }
        Button("重新登录") { model.beginRelogin(account) }
        Divider()
        Button("移除账号", role: .destructive) { model.promptRemoveAccount(account) }
    }

    private func quota(_ label: String, _ value: Int?, _ reset: TimeInterval?, _ color: Color) -> some View {
        VStack(spacing: 6) {
            HStack(spacing: 5) {
                Text(label).foregroundStyle(muted)
                Spacer(minLength: 0)
                Text(value.map { "\($0)%" } ?? "—").fontWeight(.semibold)
                if let text = AppFormat.resetText(reset) { Text("· \(text)").foregroundStyle(muted).font(.system(size: 11)) }
            }.monospacedDigit().lineLimit(1).minimumScaleFactor(0.85)
            GeometryReader { proxy in
                Capsule().fill(CodexPalette.insetBg(scheme)).overlay(alignment: .leading) {
                    Capsule().fill(color).frame(width: proxy.size.width * CGFloat(value ?? 0) / 100)
                }
            }.frame(height: 5)
        }
    }
}
