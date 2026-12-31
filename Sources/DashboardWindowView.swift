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
/// - 关闭窗口后自动退回顶部菜单栏常驻，绝不退出后台监控与自动调度。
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

    private var brandBlue: Color { model.activeSkin.accentColor }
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
            VisualEffectBlur(material: .underWindowBackground, blendingMode: .behindWindow)
                .ignoresSafeArea()

            // 方案 A 3.0 液态氛围画布底衬：告别死板浅灰底，让悬浮毛玻璃侧栏与折光卡片瞬间立体浮起
            luminousCanvasBackdrop
                .ignoresSafeArea()

            // 方案 A：柔和液态氛围双光晕底衬（保持文字高对比度，给液态浮岛提供深度背景）
            ambientLiquidOrbs
                .ignoresSafeArea()

            AppThemeBackdropLayer(
                skin: model.activeSkin,
                colorScheme: colorScheme,
                customWallpaperPath: model.customWallpaperPath,
                wallpaperOpacity: model.wallpaperOpacity
            )
            .ignoresSafeArea()

            HStack(spacing: 18) {
                leftSidebar
                mainContentPane
                    .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
                    .clipped()
            }
            .padding(16)
            .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
        }
        .frame(minWidth: 1020, minHeight: 680)
    }

    private var luminousCanvasBackdrop: some View {
        LinearGradient(
            colors: colorScheme == .dark
                ? [
                    Color(red: 0.045, green: 0.062, blue: 0.115).opacity(0.88),
                    Color(red: 0.065, green: 0.088, blue: 0.155).opacity(0.84),
                    Color(red: 0.048, green: 0.066, blue: 0.122).opacity(0.88)
                ]
                : [
                    Color(red: 0.905, green: 0.935, blue: 0.985).opacity(0.84),
                    Color(red: 0.955, green: 0.972, blue: 0.996).opacity(0.82),
                    Color(red: 0.895, green: 0.928, blue: 0.978).opacity(0.84)
                ],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
        .allowsHitTesting(false)
    }

    private var ambientLiquidOrbs: some View {
        GeometryReader { geo in
            ZStack {
                Circle()
                    .fill(
                        RadialGradient(
                            colors: [brandBlue.opacity(colorScheme == .dark ? 0.28 : 0.20), Color.clear],
                            center: .center, startRadius: 10, endRadius: 300
                        )
                    )
                    .frame(width: 600, height: 600)
                    .position(x: geo.size.width * 0.86, y: geo.size.height * 0.05)

                Circle()
                    .fill(
                        RadialGradient(
                            colors: [model.activeSkin.secondaryColor.opacity(colorScheme == .dark ? 0.22 : 0.16), Color.clear],
                            center: .center, startRadius: 10, endRadius: 270
                        )
                    )
                    .frame(width: 540, height: 540)
                    .position(x: geo.size.width * 0.24, y: geo.size.height * 0.96)
            }
            .allowsHitTesting(false)
        }
    }

    // MARK: - Floating Inset Liquid Glass Sidebar (Plan A)

    private var leftSidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            // 顶部留出 macOS 红黄绿窗口按钮安全区
            Color.clear.frame(height: 22)

            // 品牌标识（极简图标 + 名称与版本号，零冗余口号）
            HStack(spacing: 11) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 36, height: 36)
                    .shadow(color: Color.black.opacity(colorScheme == .dark ? 0.42 : 0.16), radius: 6, y: 2.5)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Lumo CodexDeck")
                        .font(.system(size: 14, weight: .bold))
                        .lineLimit(1)
                    Text("v\(UpdateService.currentVersion)")
                        .font(.system(size: 10, weight: .semibold, design: .rounded))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 18)

            // 导航菜单项（核心运营 + 实用工具分组，留白舒展）
            VStack(alignment: .leading, spacing: 4) {
                Text("核心运营")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.tertiary)
                    .padding(.horizontal, 11)
                    .padding(.bottom, 3)

                sidebarNavItem(.workbench, badge: nil)
                sidebarNavItem(.poolGrid, badge: "\(model.accounts.count)")
                sidebarNavItem(.analytics, badge: nil)
                sidebarNavItem(.sessions, badge: model.sessionRecords.isEmpty ? nil : "\(model.sessionRecords.count)")

                Text("实用工具")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.tertiary)
                    .padding(.horizontal, 11)
                    .padding(.top, 14)
                    .padding(.bottom, 3)

                sidebarNavItem(.skins, badge: "\(model.allInstalledCodexPacks.count)")
                sidebarNavItem(.cleaner, badge: nil)
                sidebarNavItem(.config, badge: nil)
                sidebarNavItem(.health, badge: (model.healthReport?.issueCount ?? 0) > 0 ? "\(model.healthReport?.issueCount ?? 0)" : nil)
                sidebarNavItem(.settings, badge: model.readyUpdateVersion != nil ? "新" : nil)
            }
            .padding(.horizontal, 10)

            Spacer(minLength: 8)

            // 左侧底部精简能量状态胶囊（无感呼吸脉冲 + 号池余量 + 简光署名）
            VStack(alignment: .leading, spacing: 8) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 5) {
                        PulseStatusDot(
                            color: model.isSeamlessHotSwitchActive ? Color.green : (model.seamlessModeEnabled ? tiboAmber : Color.secondary.opacity(0.45)),
                            size: 6.5,
                            animated: model.isSeamlessHotSwitchActive
                        )
                        Text(model.isSeamlessHotSwitchActive ? "无感通道守护中" : (model.seamlessModeEnabled ? "无感待接入" : "常规模式"))
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(model.isSeamlessHotSwitchActive ? Color.green : Color.secondary)
                            .lineLimit(1)
                        Spacer(minLength: 2)
                        Button(action: { model.cycleAppearanceMode() }) {
                            Image(systemName: model.appearanceMode.icon)
                                .font(.system(size: 9.5, weight: .semibold))
                                .foregroundStyle(.secondary)
                                .frame(width: 22, height: 20)
                                .background(Capsule().fill(Color.primary.opacity(0.07)))
                        }
                        .buttonStyle(.plain)
                        .help("切换外观：\(model.appearanceMode.title)")
                    }

                    if let poolText = model.poolSummaryCompactText {
                        Text(poolText)
                            .font(.system(size: 11, weight: .bold, design: .rounded))
                            .monospacedDigit()
                            .lumoNumericRoll()
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    } else {
                        Text("已绑定 \(model.accounts.count) 个账号")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(colorScheme == .dark ? Color.white.opacity(0.055) : Color.white.opacity(0.75))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(
                            (model.isSeamlessHotSwitchActive ? Color.green : brandBlue).opacity(model.isSeamlessHotSwitchActive ? 0.32 : 0.14),
                            lineWidth: 0.8
                        )
                )

                HStack(spacing: 4) {
                    Button(action: { model.openExternalURL("https://lumofyi.com") }) {
                        HStack(spacing: 2.5) {
                            Text("简光").foregroundStyle(.secondary)
                            Text("lumofyi.com").foregroundStyle(brandBlue).fontWeight(.semibold)
                        }
                        .font(.system(size: 10, weight: .medium))
                    }
                    .buttonStyle(.plain)
                    Spacer()
                    Button("GitHub") {
                        model.openExternalURL("https://github.com/lumofyi/lumo-codex-deck")
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 4)
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 12)
        }
        .frame(width: 220)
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
            HStack(spacing: 8.5) {
                ZStack {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(
                            selected
                            ? AnyShapeStyle(model.activeSkin.swatchGradient)
                            : AnyShapeStyle(Color.primary.opacity(hovered ? 0.08 : 0.05))
                        )
                        .frame(width: 23, height: 23)
                        .shadow(color: selected ? brandBlue.opacity(0.32) : .clear, radius: 5, y: 1.5)
                    Image(systemName: item.icon)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(selected ? Color.white : Color.secondary)
                }

                Text(item.rawValue)
                    .font(.system(size: 12.5, weight: selected ? .bold : .medium))
                    .foregroundStyle(selected ? (colorScheme == .dark ? Color.white : brandBlue) : Color.primary.opacity(hovered ? 0.96 : 0.80))
                    .lineLimit(1)
                Spacer(minLength: 4)
                if let badge {
                    Text(badge)
                        .font(.system(size: 9.5, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(selected ? Color.white : Color.secondary)
                        .padding(.horizontal, 6.5)
                        .padding(.vertical, 1.5)
                        .background(
                            Capsule().fill(
                                selected
                                ? AnyShapeStyle(model.activeSkin.swatchGradient)
                                : AnyShapeStyle(Color.primary.opacity(0.065))
                            )
                        )
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                if selected {
                    ZStack(alignment: .leading) {
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .fill(
                                LinearGradient(
                                    colors: [
                                        brandBlue.opacity(colorScheme == .dark ? 0.28 : 0.14),
                                        model.activeSkin.secondaryColor.opacity(colorScheme == .dark ? 0.12 : 0.06)
                                    ],
                                    startPoint: .leading,
                                    endPoint: .trailing
                                )
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 11, style: .continuous)
                                    .strokeBorder(brandBlue.opacity(colorScheme == .dark ? 0.42 : 0.26), lineWidth: 0.9)
                            )
                            .shadow(color: brandBlue.opacity(colorScheme == .dark ? 0.22 : 0.10), radius: 8, y: 2.5)
                        Capsule()
                            .fill(model.activeSkin.swatchGradient)
                            .frame(width: 3, height: 18)
                            .padding(.leading, 2)
                    }
                    .matchedGeometryEffect(id: "sidebarActivePill", in: sidebarNavNS)
                } else if hovered {
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .fill(Color.primary.opacity(colorScheme == .dark ? 0.06 : 0.045))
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
                    .padding(.horizontal, 18)
                    .padding(.vertical, 10)
            } else {
                ScrollView(.vertical, showsIndicators: false) {
                    workbenchStageContent
                        .padding(.horizontal, 18)
                        .padding(.vertical, 10)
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
                    .frame(width: snapshotMode ? 360 : 380, alignment: .top)
                rightColumn
                    .frame(minWidth: 0, maxWidth: .infinity, alignment: .top)
            }
        }
        .padding(.bottom, 12)
    }

    // MARK: - Plan A Signature Hero: Liquid Energy Cockpit

    private var cockpitHeroCard: some View {
        let active = model.effectiveActiveAccount
        let headlinePct = active?.headlineRemaining ?? 0
        let gaugeLabel = active?.fiveHourRemaining != nil ? "5h 余量" : "周余量"
        let monthForecast = model.tokenStats?.forecast.monthForecastUSD ?? 0

        return HStack(spacing: 16) {
            // 左侧：带柔和光晕底衬的动态能量弧形环
            ZStack {
                Circle()
                    .fill(
                        RadialGradient(
                            colors: [brandBlue.opacity(colorScheme == .dark ? 0.30 : 0.16), Color.clear],
                            center: .center, startRadius: 8, endRadius: 56
                        )
                    )
                    .frame(width: 108, height: 108)
                CockpitEnergyRing(
                    percentage: headlinePct,
                    label: active == nil ? "未绑定" : gaugeLabel,
                    accent: brandBlue,
                    secondaryAccent: model.activeSkin.secondaryColor,
                    size: 92,
                    lineWidth: 8,
                    pulseToken: active?.uniqueID ?? ""
                )
            }

            // 中部：活跃账号焦点信息与关键读数
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 7) {
                    HStack(spacing: 4.5) {
                        PulseStatusDot(
                            color: active?.needsRelogin == true ? .red : (active != nil ? .green : .secondary),
                            size: 6,
                            animated: active != nil && active?.needsRelogin == false
                        )
                        Text(active == nil ? "尚未绑定账号" : (model.isDesktopAuthDesynced ? "桌面实际运行中" : "当前运行中"))
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(active?.needsRelogin == true ? Color.red : brandBlue)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(brandBlue.opacity(0.12)))

                    if let plan = active?.planDisplay {
                        Text(plan)
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(Capsule().fill(Color.primary.opacity(0.06)))
                    }

                    if monthForecast > 0 {
                        Text("本月预告 \(TokenStatsService.formatUSD(monthForecast)) · ≈Plus \(String(format: "%.0f", max(0, monthForecast / 20.0)))×")
                            .font(.system(size: 10, weight: .semibold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(tiboAmber)
                            .padding(.horizontal, 7.5)
                            .padding(.vertical, 3)
                            .background(Capsule().fill(tiboAmber.opacity(0.13)))
                    }
                }

                Text(active?.displayName ?? "点击右上角绑定首个 Codex 账号")
                    .font(.system(size: 20, weight: .bold))
                    .lineLimit(1)

                HStack(spacing: 10) {
                    if let r5 = active?.fiveHourRemaining {
                        Text("5h \(r5)%")
                            .font(.system(size: 11, weight: .semibold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(.primary)
                        if let t5 = AppFormat.resetText(active?.fiveHourResetsAt, now: model.now) {
                            Text(t5)
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                        }
                        Text("·").foregroundStyle(.tertiary)
                    }
                    if let rw = active?.weeklyRemaining {
                        Text("周额度 \(rw)%")
                            .font(.system(size: 11, weight: .semibold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(.primary)
                        if let tw = AppFormat.resetText(active?.weeklyResetsAt, now: model.now) {
                            Text(tw)
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                        }
                    } else if active != nil {
                        Text(active?.email ?? "")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                }
                .lineLimit(1)
            }

            Spacer(minLength: 8)

            // 右侧：整合无感切号 + 智能接力策略 + 每日唤醒（彻底消灭原本割裂的中间横条！）
            VStack(alignment: .trailing, spacing: 8) {
                HStack(spacing: 8) {
                    HStack(spacing: 5) {
                        Text("无感切号")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.secondary)
                        if snapshotMode {
                            Text(model.seamlessModeEnabled ? "开" : "关")
                                .font(.system(size: 9.5, weight: .semibold))
                                .foregroundStyle(model.seamlessModeEnabled ? Color.white : Color.secondary)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 2.5)
                                .background(Capsule().fill(model.seamlessModeEnabled ? Color.green : Color.primary.opacity(0.08)))
                        } else {
                            Toggle("", isOn: Binding(get: { model.seamlessModeEnabled }, set: { model.setSeamlessModeEnabled($0) }))
                                .labelsHidden()
                                .toggleStyle(.switch)
                                .controlSize(.mini)
                        }
                    }

                    if model.seamlessModeEnabled && !model.isSeamlessHotSwitchActive && model.usageMode == .desktop {
                        Button(model.isChatGPTRunning ? "接入通道" : "无感启动") {
                            model.openChatGPT()
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(brandBlue)
                        .controlSize(.mini)
                    }
                }

                // 弹簧策略分段器
                HStack(spacing: 2) {
                    ForEach(AutoRelayStrategy.allCases, id: \.self) { strat in
                        let selected = model.autoRelayStrategy == strat
                        Button(action: {
                            withAnimation(reduceMotion ? .none : LumoSpring.nav) {
                                model.setAutoRelayStrategy(strat)
                            }
                        }) {
                            Text(strat.title)
                                .font(.system(size: 10.5, weight: selected ? .semibold : .regular))
                                .lineLimit(1)
                                .fixedSize()
                                .foregroundStyle(selected ? Color.primary : Color.secondary)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 4)
                                .background {
                                    if selected {
                                        Capsule()
                                            .fill(colorScheme == .dark ? Color.white.opacity(0.18) : Color.white.opacity(0.96))
                                            .shadow(color: Color.black.opacity(0.06), radius: 3, y: 1)
                                            .matchedGeometryEffect(id: "relayStratPill", in: relayStratNS)
                                    }
                                }
                        }
                        .buttonStyle(.plain)
                        .help(strat.shortHint)
                    }
                }
                .padding(2.5)
                .background(Capsule().fill(Color.primary.opacity(0.06)))

                HStack(spacing: 6) {
                    Image(systemName: model.dailyWakeUpEnabled ? "alarm.fill" : "alarm")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(model.dailyWakeUpEnabled ? tiboAmber : .secondary)
                    Text(model.dailyWakeUpEnabled ? "每日 \(model.dailyWakeUpTimeFormatted)" : "自动唤醒未开")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(.secondary)
                    Button(model.isWakingUp ? "唤醒中…" : "立即唤醒") {
                        model.triggerWakeUpNow()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    .disabled(model.isWakingUp || model.accounts.isEmpty)
                }
            }
            .fixedSize()
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 18)
        .surfaceCard(cornerRadius: 18, highlighted: true, tint: brandBlue)
    }

    // MARK: - Top Toolbar (Editorial 3.0 Liquid Glass Header)

    private var topToolbar: some View {
        HStack(spacing: 10) {
            HStack(spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: [
                                    brandBlue.opacity(colorScheme == .dark ? 0.28 : 0.15),
                                    model.activeSkin.secondaryColor.opacity(colorScheme == .dark ? 0.14 : 0.08)
                                ],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder(brandBlue.opacity(colorScheme == .dark ? 0.36 : 0.22), lineWidth: 0.8)
                        )
                        .frame(width: 34, height: 34)
                    Image(systemName: viewMode.icon)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(brandBlue)
                }

                VStack(alignment: .leading, spacing: 1.5) {
                    Text(viewMode.rawValue)
                        .font(.system(size: 18, weight: .bold))
                        .lineLimit(1)
                    if let date = model.lastRefreshDate {
                        Text("更新于 \(AppFormat.time(date)) · 共 \(model.accounts.count) 个账号（\(availableAccountCount) 个可用）")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
            }
            .layoutPriority(1)

            Spacer(minLength: 8)

            // 桌面端 / CLI 模式弹簧分段器
            HStack(spacing: 2) {
                ForEach(UsageMode.allCases, id: \.self) { mode in
                    let selected = model.usageMode == mode
                    Button(action: {
                        withAnimation(reduceMotion ? .none : LumoSpring.nav) {
                            model.setUsageMode(mode)
                        }
                    }) {
                        HStack(spacing: 4) {
                            Image(systemName: mode.icon)
                                .font(.system(size: 10, weight: .semibold))
                            Text(mode == .cli ? "CLI" : mode.title)
                                .font(.system(size: 11, weight: selected ? .semibold : .medium))
                                .lineLimit(1)
                                .fixedSize()
                        }
                        .foregroundStyle(selected ? (colorScheme == .dark ? Color.white : brandBlue) : Color.secondary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background {
                            if selected {
                                Capsule()
                                    .fill(colorScheme == .dark ? Color.white.opacity(0.18) : Color.white.opacity(0.98))
                                    .shadow(color: brandBlue.opacity(0.12), radius: 4, y: 1.5)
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
                    .fill(colorScheme == .dark ? Color.white.opacity(0.08) : Color.white.opacity(0.62))
                    .overlay(Capsule().strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.7))
            )
            .fixedSize()

            // 主强调渐变刷新按钮 + 轻量绑定按钮
            HStack(spacing: 6) {
                Button(action: { model.refreshAction() }) {
                    HStack(spacing: 4.5) {
                        if model.isRefreshing {
                            ProgressView().controlSize(.mini).scaleEffect(0.6).frame(width: 10, height: 10)
                        } else {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 10.5, weight: .bold))
                        }
                        Text("刷新")
                            .font(.system(size: 11.5, weight: .semibold))
                            .lineLimit(1)
                            .fixedSize()
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .frame(height: 29)
                    .background(Capsule().fill(model.activeSkin.swatchGradient))
                    .overlay(Capsule().strokeBorder(Color.white.opacity(0.28), lineWidth: 0.7))
                    .shadow(color: brandBlue.opacity(0.32), radius: 7, y: 2.5)
                }
                .buttonStyle(.plain)
                .disabled(model.isRefreshing || model.isSwitching)
                .fixedSize()

                Button(action: {
                    withAnimation(reduceMotion ? .none : LumoSpring.nav) { viewMode = .workbench }
                    model.beginAddAccount()
                }) {
                    HStack(spacing: 3.5) {
                        Image(systemName: "plus")
                            .font(.system(size: 10.5, weight: .semibold))
                        Text("绑定")
                            .font(.system(size: 11.5, weight: .semibold))
                            .lineLimit(1)
                            .fixedSize()
                    }
                    .foregroundStyle(.primary)
                    .padding(.horizontal, 11)
                    .frame(height: 29)
                    .background(
                        Capsule()
                            .fill(colorScheme == .dark ? Color.white.opacity(0.11) : Color.white.opacity(0.86))
                            .overlay(Capsule().strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.75))
                    )
                    .shadow(color: Color.black.opacity(colorScheme == .dark ? 0.22 : 0.05), radius: 4, y: 1.5)
                }
                .buttonStyle(.plain)
                .disabled(model.isSwitching)
                .fixedSize()
            }
            .fixedSize()
        }
        .padding(.horizontal, 18)
        .padding(.top, 6)
        .padding(.bottom, 12)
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

                HStack {
                    Text("已绑定账号（\(availableAccountCount)/\(model.accounts.count) 可用）")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    if model.accounts.count > 3 {
                        Button("号池全览 ↗") { viewMode = .poolGrid }
                            .buttonStyle(.plain)
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(brandBlue)
                    }
                }
                .padding(.horizontal, 2)

                if model.accounts.count > 3 {
                    compactAccountFilterBar
                }

                if model.accounts.isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: "person.crop.circle.badge.plus")
                            .font(.system(size: 30, weight: .light))
                            .foregroundStyle(brandBlue)
                        Text("尚未绑定任何账号")
                            .font(.system(size: 13, weight: .semibold))
                        Text("点击下方按钮通过官方设备码安全绑定账号")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                        Button("绑定第一个账号") { model.beginAddAccount() }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 28)
                    .surfaceCard(cornerRadius: 14)
                } else {
                    let list = model.accounts.count > 3 ? filteredAccounts : model.accounts
                    if list.isEmpty {
                        Text("没有符合当前筛选条件的账号")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 24)
                            .surfaceCard(cornerRadius: 14)
                    } else {
                        LazyVStack(spacing: 9) {
                            ForEach(list, id: \.uniqueID) { account in
                                AccountCardView(account: account, model: model)
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: - Pool Grid View (10–50+ accounts)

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
                .frame(width: 200)
                .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.primary.opacity(0.055)))

                HStack(spacing: 3) {
                    filterPill(.all, count: model.accounts.count)
                    filterPill(.available, count: availableAccountCount)
                    filterPill(.exhausted, count: exhaustedAccountCount)
                    if reloginAccountCount > 0 {
                        filterPill(.relogin, count: reloginAccountCount)
                    }
                }
                .padding(2)
                .background(Capsule().fill(Color.primary.opacity(0.055)))

                Spacer(minLength: 6)

                HStack(spacing: 4) {
                    Text("排序")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                    HStack(spacing: 2) {
                        ForEach(AccountSortOption.allCases, id: \.self) { opt in
                            let sel = sortOption == opt
                            Button(action: { sortOption = opt }) {
                                Text(opt.rawValue)
                                    .font(.system(size: 10, weight: sel ? .semibold : .regular))
                                    .lineLimit(1)
                                    .fixedSize()
                                    .foregroundStyle(sel ? .primary : .secondary)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 3)
                                    .background(Capsule().fill(sel
                                        ? (colorScheme == .dark ? Color.white.opacity(0.16) : Color.white.opacity(0.95))
                                        : Color.clear))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(2)
                    .background(Capsule().fill(Color.primary.opacity(0.055)))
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
                    columns: [GridItem(.adaptive(minimum: 268, maximum: 360), spacing: 11, alignment: .top)],
                    spacing: 11
                ) {
                    ForEach(items, id: \.uniqueID) { account in
                        AccountCardView(account: account, model: model)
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
                            columns: [GridItem(.adaptive(minimum: 268, maximum: 360), spacing: 11, alignment: .top)],
                            spacing: 11
                        ) {
                            ForEach(items, id: \.uniqueID) { account in
                                AccountCardView(account: account, model: model)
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
                .font(.system(size: 10.5, weight: sel ? .semibold : .regular))
                .monospacedDigit()
                .lineLimit(1)
                .fixedSize()
                .foregroundStyle(sel ? .primary : .secondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Capsule().fill(sel
                    ? (colorScheme == .dark ? Color.white.opacity(0.16) : Color.white.opacity(0.95))
                    : Color.clear))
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

    // MARK: - Right Column: Usage + Wide Quota Trend + Tibo

    private var rightColumn: some View {
        VStack(alignment: .leading, spacing: 12) {
            usageStatsCard
                .lumoStagger(index: 1)
                .lumoCardHover(cornerRadius: 16, tint: brandBlue)
            quotaTrendWideCard
                .lumoStagger(index: 2)
                .lumoCardHover(cornerRadius: 16, tint: .green)
            tiboWideCard
                .lumoStagger(index: 3)
                .lumoCardHover(cornerRadius: 16, tint: tiboAmber)
        }
    }

    private var usageStatsCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                HStack(spacing: 5) {
                    Image(systemName: "chart.bar.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(brandBlue)
                    Text("用量与折算 API 费用")
                        .font(.system(size: 12.5, weight: .semibold))
                }
                Spacer()
                HStack(spacing: 2) {
                    ForEach(TokenStatsRange.allCases, id: \.self) { r in
                        let selected = tokenRange == r && hoveredTokenDayKey == nil
                        Button(action: { tokenRange = r }) {
                            Text(r.rawValue)
                                .font(.system(size: 10, weight: selected ? .semibold : .regular))
                                .foregroundStyle(selected ? .primary : .secondary)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2.5)
                                .background(
                                    Capsule().fill(selected
                                        ? (colorScheme == .dark ? Color.white.opacity(0.16) : Color.white.opacity(0.95))
                                        : Color.clear)
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(2)
                .background(Capsule().fill(Color.primary.opacity(0.055)))
            }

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

                HStack(alignment: .firstTextBaseline) {
                    HStack(alignment: .firstTextBaseline, spacing: 5) {
                        Text(TokenStatsService.formatTokens(displayTokens))
                            .font(.system(size: 26, weight: .heavy, design: .rounded))
                            .monospacedDigit()
                            .lumoNumericRoll()
                        Text("tokens")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    HStack(alignment: .firstTextBaseline, spacing: 5) {
                        Text("≈ \(TokenStatsService.formatUSD(displayCost))")
                            .font(.system(size: 21, weight: .heavy, design: .rounded))
                            .monospacedDigit()
                            .lumoNumericRoll()
                            .foregroundStyle(brandBlue)
                        Text("(\(TokenStatsService.formatCNY(displayCost)))")
                            .font(.system(size: 11, weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                }

                let chronoDays = Array(summary.days7.reversed())
                let maxTok = max(Int64(1), summary.maxDailyTokens7d)
                HStack(alignment: .bottom, spacing: 6) {
                    ForEach(chronoDays) { day in
                        let selected = isInspecting ? (day.dayKey == activeDay.dayKey) : (day.dayKey == today.dayKey)
                        let ratio = Double(day.totalTokens) / Double(maxTok)
                        let barH = day.totalTokens > 0 ? max(5, CGFloat(sqrt(ratio)) * 36.0) : 3
                        VStack(spacing: 3) {
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .fill(selected
                                    ? AnyShapeStyle(model.activeSkin.swatchGradient)
                                    : AnyShapeStyle(Color.primary.opacity(day.totalTokens > 0 ? 0.20 : 0.08)))
                                .frame(height: barH)
                                .animation(reduceMotion ? .none : LumoSpring.card, value: selected)
                            Text(TokenStatsService.shortDayLabel(for: day.dayKey))
                                .font(.system(size: 9.5, weight: selected ? .semibold : .regular))
                                .foregroundStyle(selected ? .primary : .secondary)
                        }
                        .frame(maxWidth: .infinity, minHeight: 50, alignment: .bottom)
                        .contentShape(Rectangle())
                        .onHover { inside in
                            if inside { hoveredTokenDayKey = day.dayKey }
                            else if hoveredTokenDayKey == day.dayKey { hoveredTokenDayKey = nil }
                        }
                    }
                }
            } else {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("正在统计本地 Codex 会话 Token 费用…")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                .frame(height: 54)
            }
        }
        .padding(14)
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

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "waveform.path.ecg")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Color.green)
                if let pt = hoveredQuotaPoint {
                    let tStr = quotaRange == .hours24 ? AppFormat.time(Date(timeIntervalSince1970: pt.timestamp)) : AppFormat.shortResetDate(pt.timestamp)
                    Text("\(tStr) · 剩余 \(pt.remaining)%")
                        .font(.system(size: 12, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(pt.isResetPeak ? Color.green : (pt.remaining <= 15 ? Color.red : Color.primary))
                } else {
                    let acctName = model.effectiveActiveAccount.map { "\($0.displayName) · " } ?? ""
                    Text("电量趋势 · \(acctName)\(effectiveMetric == .fiveHour ? "5h 窗口" : "周额度")")
                        .font(.system(size: 12.5, weight: .semibold))
                }

                if let minPt = series.minPoint {
                    let c: Color = minPt.remaining <= 15 ? .red : (minPt.remaining <= 35 ? tiboAmber : .green)
                    Text("最低 \(minPt.remaining)%")
                        .font(.system(size: 9.5, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(c)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(c.opacity(0.12)))
                }

                Spacer()

                if available.count > 1 {
                    HStack(spacing: 2) {
                        ForEach(available, id: \.self) { m in
                            let sel = effectiveMetric == m
                            Button(action: { quotaMetric = m; hoveredQuotaPoint = nil }) {
                                Text(m.rawValue)
                                    .font(.system(size: 9.5, weight: sel ? .semibold : .regular))
                                    .foregroundStyle(sel ? .primary : .secondary)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2.5)
                                    .background(Capsule().fill(sel ? (colorScheme == .dark ? Color.white.opacity(0.16) : Color.white.opacity(0.95)) : Color.clear))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(2)
                    .background(Capsule().fill(Color.primary.opacity(0.055)))
                }

                HStack(spacing: 2) {
                    ForEach(QuotaTrendRange.allCases, id: \.self) { r in
                        let sel = quotaRange == r
                        Button(action: { quotaRange = r; hoveredQuotaPoint = nil }) {
                            Text(r.rawValue)
                                .font(.system(size: 10, weight: sel ? .semibold : .regular))
                                .foregroundStyle(sel ? .primary : .secondary)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2.5)
                                .background(Capsule().fill(sel ? (colorScheme == .dark ? Color.white.opacity(0.16) : Color.white.opacity(0.95)) : Color.clear))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(2)
                .background(Capsule().fill(Color.primary.opacity(0.055)))
            }

            if series.isEmpty {
                Text("正在持续记录该账号的额度变化，稍后生成趋势曲线")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .frame(height: 82)
            } else {
                QuotaTrendChartView(
                    series: series,
                    hoveredPoint: $hoveredQuotaPoint,
                    lineColor: Color.green,
                    resetColor: tiboAmber
                )
                .frame(height: 112)

                HStack {
                    if let minPt = series.minPoint {
                        let mt = quotaRange == .hours24 ? AppFormat.time(Date(timeIntervalSince1970: minPt.timestamp)) : AppFormat.shortResetDate(minPt.timestamp)
                        Text(minPt.remaining == 0 ? "● 曾触底 0% (\(mt))" : "● 最低 \(minPt.remaining)% (\(mt))")
                            .font(.system(size: 10.5, weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(minPt.remaining <= 15 ? Color.red : Color.secondary)
                    }
                    Spacer()
                    if let latestReset = series.resets.last {
                        let rt = quotaRange == .hours24 ? AppFormat.time(Date(timeIntervalSince1970: latestReset.timestamp)) : AppFormat.shortResetDate(latestReset.timestamp)
                        Text(series.resets.count > 1 ? "⚡ 重置 \(series.resets.count) 次（最近 \(rt)）" : "⚡ \(rt) 回满 \(latestReset.toRemaining)%")
                            .font(.system(size: 10.5, weight: .semibold))
                            .monospacedDigit()
                            .foregroundStyle(Color.green)
                    } else {
                        Text("\(effectiveMetric == .fiveHour ? "5 小时窗口" : "周额度") · 暂无重置跃升")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.tertiary)
                    }
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .surfaceCard(cornerRadius: 14)
    }

    private var tiboWideCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: model.tibo?.isPromised == true ? "sparkles" : "clock.arrow.circlepath")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(model.tibo?.isPromised == true ? tiboAmber : .secondary)
                Text("Tibo 全员重置")
                    .font(.system(size: 12.5, weight: .semibold))
                Spacer()
                if let p24 = model.tibo?.probability24 {
                    Text("24H \(p24)%")
                        .font(.system(size: 10, weight: .bold, design: .rounded))
                        .foregroundStyle(p24 >= 60 ? tiboAmber : .secondary)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(Color.primary.opacity(0.055)))
                }
                if let p48 = model.tibo?.probability48 {
                    Text("48H \(p48)%")
                        .font(.system(size: 10, weight: .bold, design: .rounded))
                        .foregroundStyle(p48 >= 60 ? tiboAmber : .secondary)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(Color.primary.opacity(0.055)))
                }
            }

            if let status = model.tibo {
                let rawQuote = TiboService.activeQuote(for: status)
                let text: String = {
                    if status.isPromised || status.teaseActive {
                        if rawQuote.isEmpty { return "已发布全员重置信号，请留意到账时间" }
                        if showOriginalTiboQuote { return rawQuote }
                        return model.tiboTranslatedQuote ?? TiboService.fallbackChineseSummary(for: status, rawQuote: rawQuote)
                    }
                    return status.answer == "yes" ? "今日已完成全员重置，符合条件的账号额度已回满" : "暂未发布新的全员重置预告"
                }()

                Text(text)
                    .font(.system(size: 11.5))
                    .foregroundStyle((status.isPromised || status.teaseActive) ? .primary : .secondary)
                    .fixedSize(horizontal: false, vertical: true)

                if !rawQuote.isEmpty && !TiboService.containsMostlyChinese(rawQuote) {
                    HStack(spacing: 10) {
                        Button(showOriginalTiboQuote ? "显示中文" : "显示原文") {
                            showOriginalTiboQuote.toggle()
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(tiboAmber)
                        if let url = TiboService.activeQuoteURL(for: status) {
                            Button("查看原帖 ↗") { model.openExternalURL(url) }
                                .buttonStyle(.plain)
                                .font(.system(size: 10.5))
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                if !model.tiboHistory.isEmpty {
                    Divider().overlay(Color.primary.opacity(0.06))
                    VStack(spacing: 4) {
                        ForEach(Array(model.tiboHistory.prefix(3))) { ev in
                            HStack(spacing: 6) {
                                Circle().fill(tiboAmber).frame(width: 5, height: 5)
                                Text(AppFormat.longDateTime(ev.date))
                                    .font(.system(size: 11, weight: .medium))
                                    .monospacedDigit()
                                Text("全员回满")
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Text(AppFormat.relativeAge(from: ev.date, now: model.now))
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(.tertiary)
                            }
                        }
                    }
                }
            } else {
                Text("正在获取 Tibo 全员重置预告…")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .surfaceCard(cornerRadius: 14, highlighted: model.tibo?.isPromised == true, tint: model.tibo?.isPromised == true ? tiboAmber : nil)
    }

    // MARK: - Billing & Cost Analytics Pane (Spacious Editorial Layout)

    private var analyticsPaneBody: some View {
        VStack(alignment: .leading, spacing: 14) {
            // 固定在滚动区上方的时间范围切换条（永不被裁切，也不与顶部标题重复）
            analyticsRangeStrip
                .padding(.horizontal, 18)

            if snapshotMode {
                analyticsContent
                    .padding(.horizontal, 18)
                    .padding(.bottom, 16)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            } else {
                ScrollView(.vertical, showsIndicators: true) {
                    analyticsContent
                        .padding(.horizontal, 18)
                        .padding(.bottom, 20)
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
                            .foregroundStyle(sel ? (colorScheme == .dark ? Color.white : brandBlue) : Color.secondary)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 5.5)
                            .background(Capsule().fill(sel
                                ? (colorScheme == .dark ? Color.white.opacity(0.16) : Color.white.opacity(0.98))
                                : Color.clear))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(3)
            .background(
                Capsule()
                    .fill(colorScheme == .dark ? Color.white.opacity(0.07) : Color.white.opacity(0.62))
                    .overlay(Capsule().strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.7))
            )
            .fixedSize()

            Text("按官方 API 公开费率估算实际价值（仅供参考）")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .lineLimit(1)

            Spacer(minLength: 0)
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
                        .lumoCardHover(cornerRadius: 16, tint: brandBlue)
                    analyticsHourlyCard(hourly: bd.hourly)
                        .frame(minWidth: 0, maxWidth: .infinity)
                        .lumoCardHover(cornerRadius: 16, tint: model.activeSkin.secondaryColor)
                }
                .lumoStagger(index: 1)
                HStack(alignment: .top, spacing: 18) {
                    analyticsProjectCard(projects: bd.projects, totalCost: bd.estimatedCostUSD)
                        .frame(minWidth: 0, maxWidth: .infinity)
                        .lumoCardHover(cornerRadius: 16, tint: brandBlue)
                    analyticsAccountCard(accounts: bd.accounts, totalCost: bd.estimatedCostUSD)
                        .frame(minWidth: 0, maxWidth: .infinity)
                        .lumoCardHover(cornerRadius: 16, tint: .green)
                }
                .lumoStagger(index: 2)
                analyticsModelCard(models: bd.models, totalCost: bd.estimatedCostUSD)
                    .lumoStagger(index: 3)
                    .lumoCardHover(cornerRadius: 16, tint: tiboAmber)
            }
        } else {
            VStack(spacing: 12) {
                ProgressView()
                Text("正在分析本地会话的多维账单与价值预告…")
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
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
                subtitle: "缓存省下 \(TokenStatsService.formatUSD(bd.cacheSavedUSD))",
                accent: brandBlue,
                highlighted: false
            )
            analyticsKpiCard(
                title: "本月预计价值",
                value: TokenStatsService.formatUSD(forecast.monthForecastUSD),
                badge: "≈ Plus \(String(format: "%.0f", max(0, forecast.plusValueMultiple)))×",
                subtitle: "日均 \(TokenStatsService.formatUSD(forecast.recentDailyAvgUSD)) · 周预告 \(TokenStatsService.formatUSD(forecast.weekForecastUSD))",
                accent: tiboAmber,
                highlighted: true
            )
            analyticsKpiCard(
                title: "累计 Token",
                value: TokenStatsService.formatTokens(bd.totalTokens),
                badge: bd.cacheHitRate.map { "缓存 \($0)%" } ?? "无缓存",
                subtitle: "输出 \(TokenStatsService.formatTokens(bd.outputTokens)) · 净输入 \(TokenStatsService.formatTokens(max(0, bd.inputTokens - bd.cachedInputTokens)))",
                accent: Color.green,
                highlighted: false
            )
            analyticsKpiCard(
                title: "活跃项目",
                value: "\(bd.projects.count) 个项目",
                badge: "\(bd.sessionCount) 会话",
                subtitle: "\(peakText) · \(bd.accounts.count) 个账号参与",
                accent: Color.purple,
                highlighted: false
            )
        }
    }

    private func analyticsKpiCard(
        title: String,
        value: String,
        badge: String,
        subtitle: String,
        accent: Color,
        highlighted: Bool
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text(title)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Text(badge)
                    .font(.system(size: 10, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(accent)
                    .padding(.horizontal, 7.5)
                    .padding(.vertical, 2.5)
                    .background(Capsule().fill(accent.opacity(0.13)))
                    .lineLimit(1)
                    .fixedSize()
            }
            Text(value)
                .font(.system(size: 25, weight: .heavy, design: .rounded))
                .monospacedDigit()
                .lumoNumericRoll()
                .foregroundStyle(highlighted ? accent : Color.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.78)
            Text(subtitle)
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.84)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 16)
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
        .surfaceCard(cornerRadius: 16, highlighted: highlighted, tint: highlighted ? accent : nil)
        .lumoCardHover(cornerRadius: 16, tint: accent)
    }

    private func analyticsDailyTrendCard(summary: TokenUsageSummary) -> some View {
        let slice = Array(summary.days.prefix(analyticsDailyWindow).reversed())
        let maxCost = max(0.01, slice.map(\.estimatedCostUSD).max() ?? 0.01)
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
                Image(systemName: "calendar")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(brandBlue)
                if let d = inspected {
                    Text("\(TokenStatsService.shortDayLabel(for: d.dayKey)) · \(TokenStatsService.formatUSD(d.estimatedCostUSD)) (\(TokenStatsService.formatCNY(d.estimatedCostUSD)))")
                        .font(.system(size: 12.5, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(brandBlue)
                } else {
                    Text("每日价值趋势")
                        .font(.system(size: 13.5, weight: .semibold))
                }
                Spacer()
                HStack(spacing: 2) {
                    ForEach([7, 30], id: \.self) { w in
                        let sel = analyticsDailyWindow == w
                        Button(action: { analyticsDailyWindow = w; hoveredAnalyticsDayKey = nil }) {
                            Text("\(w)天")
                                .font(.system(size: 10, weight: sel ? .semibold : .medium))
                                .foregroundStyle(sel ? Color.primary : Color.secondary)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(Capsule().fill(sel ? (colorScheme == .dark ? Color.white.opacity(0.16) : Color.white.opacity(0.95)) : Color.clear))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(2.5)
                .background(Capsule().fill(Color.primary.opacity(0.055)))
            }

            // 严格等宽柱体（与底部刻度行完全解耦，彻底消灭部分日期柱子异常变粗的 bug）
            VStack(spacing: 8) {
                ZStack(alignment: .bottom) {
                    VStack {
                        Divider().overlay(Color.primary.opacity(0.05))
                        Spacer()
                        Divider().overlay(Color.primary.opacity(0.05))
                        Spacer()
                        Divider().overlay(Color.primary.opacity(0.07))
                    }
                    .frame(height: 102)

                    HStack(alignment: .bottom, spacing: analyticsDailyWindow <= 7 ? 14 : 5) {
                        ForEach(slice, id: \.dayKey) { day in
                            let sel = inspected?.dayKey == day.dayKey || (inspected == nil && day.dayKey == summary.today.dayKey)
                            let ratio = day.estimatedCostUSD / maxCost
                            let barH: CGFloat = day.totalTokens > 0 ? max(7, CGFloat(sqrt(ratio)) * 96.0) : 3
                            VStack {
                                Spacer(minLength: 0)
                                RoundedRectangle(cornerRadius: analyticsDailyWindow <= 7 ? 6 : 3.5, style: .continuous)
                                    .fill(sel
                                        ? AnyShapeStyle(model.activeSkin.swatchGradient)
                                        : AnyShapeStyle(brandBlue.opacity(day.totalTokens > 0 ? (colorScheme == .dark ? 0.34 : 0.24) : 0.09)))
                                    .frame(maxWidth: analyticsDailyWindow <= 7 ? 26 : 8, minHeight: barH, maxHeight: barH)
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

                // 独立日期刻度行（舒展无重叠）
                HStack {
                    ForEach(Array(tickIndices.enumerated()), id: \.offset) { pos, idx in
                        if pos > 0 { Spacer(minLength: 4) }
                        let day = slice[idx]
                        let isToday = day.dayKey == summary.today.dayKey
                        Text(analyticsDailyWindow <= 7 ? TokenStatsService.shortDayLabel(for: day.dayKey) : String(day.dayKey.suffix(5)))
                            .font(.system(size: 9.5, weight: isToday ? .semibold : .regular, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(isToday ? brandBlue : Color.secondary)
                            .lineLimit(1)
                    }
                }
            }
        }
        .padding(18)
        .surfaceCard(cornerRadius: 16)
    }

    private func analyticsHourlyCard(hourly: [HourlyTokenStat]) -> some View {
        let maxTok = max(Int64(1), hourly.map(\.totalTokens).max() ?? 1)
        let peakHour = hourly.max(by: { $0.totalTokens < $1.totalTokens })?.hour
        let inspected = hoveredAnalyticsHour.flatMap { h in hourly.first(where: { $0.hour == h }) }

        return VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Image(systemName: "clock.fill")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(model.activeSkin.secondaryColor)
                if let h = inspected {
                    Text(String(format: "%02d:00–%02d:59 · %@ · %@", h.hour, h.hour, TokenStatsService.formatTokens(h.totalTokens), TokenStatsService.formatUSD(h.estimatedCostUSD)))
                        .font(.system(size: 12.5, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(model.activeSkin.secondaryColor)
                } else {
                    Text("24 小时活跃热力")
                        .font(.system(size: 13.5, weight: .semibold))
                }
                Spacer()
                if let pk = peakHour, (hourly.first(where: { $0.hour == pk })?.totalTokens ?? 0) > 0 {
                    Text(String(format: "峰值 %02d时", pk))
                        .font(.system(size: 10, weight: .semibold, design: .rounded))
                        .foregroundStyle(model.activeSkin.secondaryColor)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Capsule().fill(model.activeSkin.secondaryColor.opacity(0.14)))
                }
            }

            // 纤细舒展的 24 小时柱图 + 独立横轴刻度
            VStack(spacing: 8) {
                ZStack(alignment: .bottom) {
                    VStack {
                        Divider().overlay(Color.primary.opacity(0.05))
                        Spacer()
                        Divider().overlay(Color.primary.opacity(0.05))
                        Spacer()
                        Divider().overlay(Color.primary.opacity(0.07))
                    }
                    .frame(height: 102)

                    HStack(alignment: .bottom, spacing: 6) {
                        ForEach(hourly) { h in
                            let isPeak = h.hour == peakHour && h.totalTokens > 0
                            let sel = inspected?.hour == h.hour
                            let ratio = Double(h.totalTokens) / Double(maxTok)
                            let barH: CGFloat = h.totalTokens > 0 ? max(7, CGFloat(sqrt(ratio)) * 96.0) : 3
                            VStack {
                                Spacer(minLength: 0)
                                RoundedRectangle(cornerRadius: 4, style: .continuous)
                                    .fill(sel
                                        ? AnyShapeStyle(model.activeSkin.swatchGradient)
                                        : AnyShapeStyle(isPeak
                                            ? model.activeSkin.secondaryColor
                                            : model.activeSkin.secondaryColor.opacity(h.totalTokens > 0 ? (colorScheme == .dark ? 0.34 : 0.25) : 0.08)))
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
                        Text(String(format: "%02d:00", hr))
                            .font(.system(size: 9.5, weight: hr == peakHour ? .semibold : .regular, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(hr == peakHour ? model.activeSkin.secondaryColor : Color.secondary)
                    }
                }
            }
        }
        .padding(18)
        .surfaceCard(cornerRadius: 16)
    }

    private func analyticsProjectCard(projects: [ProjectTokenStat], totalCost: Double) -> some View {
        let limit = (snapshotMode || !showAllAnalyticsProjects) ? 5 : 12
        let top = Array(projects.prefix(limit))
        let denom = max(0.0001, totalCost)
        return VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 6) {
                Image(systemName: "folder.fill")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(brandBlue)
                Text("项目分布")
                    .font(.system(size: 13.5, weight: .semibold))
                Spacer()
                if !snapshotMode && projects.count > 5 {
                    Button(showAllAnalyticsProjects ? "收起" : "展开全部 \(projects.count) 个") {
                        withAnimation(reduceMotion ? .none : LumoSpring.card) {
                            showAllAnalyticsProjects.toggle()
                        }
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(brandBlue)
                } else {
                    Text("共 \(projects.count) 个")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                }
            }
            if top.isEmpty {
                Text("该周期内暂无项目消耗记录")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 14)
            } else {
                VStack(spacing: 13) {
                    ForEach(top) { proj in
                        let share = min(1.0, proj.estimatedCostUSD / denom)
                        analyticsRankRow(
                            title: proj.displayName,
                            tag: "\(proj.sessionCount) 会话",
                            tokens: proj.totalTokens,
                            costUSD: proj.estimatedCostUSD,
                            share: share,
                            color: brandBlue,
                            helpText: proj.projectPath.isEmpty ? nil : proj.projectPath
                        )
                    }
                }
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .surfaceCard(cornerRadius: 16)
    }

    private func analyticsAccountCard(accounts: [AccountTokenStat], totalCost: Double) -> some View {
        let denom = max(0.0001, totalCost)
        return VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 6) {
                Image(systemName: "person.2.fill")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(Color.green)
                Text("账号分布")
                    .font(.system(size: 13.5, weight: .semibold))
                Spacer()
                Text("共 \(accounts.count) 个")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
            }
            if accounts.isEmpty {
                Text("该周期内暂无账号消耗记录")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 14)
            } else {
                VStack(spacing: 13) {
                    ForEach(accounts) { stat in
                        let info = model.accountDisplayInfo(for: stat.accountKey)
                        let share = min(1.0, stat.estimatedCostUSD / denom)
                        let rowColor: Color = info.number == 2 ? Color.green : (info.number == 1 ? brandBlue : Color.purple)
                        analyticsRankRow(
                            title: info.name,
                            tag: info.plan ?? "\(stat.sessionCount) 会话",
                            tokens: stat.totalTokens,
                            costUSD: stat.estimatedCostUSD,
                            share: share,
                            color: rowColor,
                            helpText: info.subtitle
                        )
                    }
                }
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .surfaceCard(cornerRadius: 16)
    }

    private func analyticsModelCard(models: [ModelTokenStat], totalCost: Double) -> some View {
        let denom = max(0.0001, totalCost)
        return VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 6) {
                Image(systemName: "cpu.fill")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(tiboAmber)
                Text("模型分布")
                    .font(.system(size: 13.5, weight: .semibold))
                Spacer()
                Text("共 \(models.count) 种")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
            }
            if models.isEmpty {
                Text("该周期内暂无模型消耗记录")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 12)
            } else {
                VStack(spacing: 13) {
                    ForEach(models.prefix(snapshotMode ? 4 : 6)) { m in
                        let share = min(1.0, m.estimatedCostUSD / denom)
                        analyticsRankRow(
                            title: m.displayName,
                            tag: "\(Int((share * 100).rounded()))%",
                            tokens: m.totalTokens,
                            costUSD: m.estimatedCostUSD,
                            share: share,
                            color: tiboAmber,
                            helpText: nil
                        )
                    }
                }
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .surfaceCard(cornerRadius: 16)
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
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(tag)
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6.5)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(Color.primary.opacity(0.055)))
                    .lineLimit(1)
                    .fixedSize()
                Spacer(minLength: 8)
                Text(TokenStatsService.formatTokens(tokens))
                    .font(.system(size: 11, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                Text("\(TokenStatsService.formatUSD(costUSD))")
                    .font(.system(size: 12, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(color)
                    .frame(width: 60, alignment: .trailing)
                Text(TokenStatsService.formatCNY(costUSD))
                    .font(.system(size: 10.5, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.tertiary)
                    .frame(width: 56, alignment: .trailing)
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.primary.opacity(0.065))
                    Capsule()
                        .fill(color.opacity(0.82))
                        .frame(width: max(4, geo.size.width * CGFloat(share)))
                }
            }
            .frame(height: 4)
        }
        .help(helpText ?? title)
    }

    // MARK: - Bottom Bar & Embedded Settings Pane

    private var bottomBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "lock.fill")
                .font(.system(size: 9))
                .foregroundStyle(.tertiary)
            Text("令牌仅存本机 · 100% 官方原版无感通道 · 关闭窗口后仍在菜单栏后台守护")
                .font(.system(size: 10))
                .foregroundStyle(.tertiary)
            Spacer()
            if let readyVer = model.readyUpdateVersion {
                Button("⚡ 立即更新至 v\(readyVer)") {
                    model.installReadyUpdateIfAvailable()
                }
                .buttonStyle(.borderedProminent)
                .tint(brandBlue)
                .controlSize(.mini)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
    }

    private var settingsPaneBody: some View {
        DesktopSettingsPaneView(model: model) {
            withAnimation(.easeOut(duration: 0.14)) { viewMode = .skins }
        }
    }
}
