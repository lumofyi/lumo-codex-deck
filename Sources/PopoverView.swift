import SwiftUI
import AppKit

/// 账号视觉色板：遵循 macOS 克制语义色规范，低饱和度，仅作点缀。
struct AccountAccent {
    let light: Color
    let mid: Color
    let deep: Color
    let strong: Color

    static func forAccount(_ account: AccountInfo) -> AccountAccent {
        forNumber(account.number, alias: account.alias)
    }

    static func forNumber(_ number: Int, alias: String?) -> AccountAccent {
        let alias = alias?.lowercased() ?? ""
        if alias == "account1" || (alias.isEmpty && number == 1) {
            return AccountAccent(
                light: Color(red: 0.42, green: 0.62, blue: 1.00),
                mid: Color(red: 0.24, green: 0.48, blue: 0.98),
                deep: Color(red: 0.14, green: 0.34, blue: 0.86),
                strong: Color(red: 0.18, green: 0.42, blue: 0.92)
            )
        }
        if alias == "account2" || (alias.isEmpty && number == 2) {
            return AccountAccent(
                light: Color(red: 0.42, green: 0.86, blue: 0.68),
                mid: Color(red: 0.14, green: 0.70, blue: 0.52),
                deep: Color(red: 0.06, green: 0.50, blue: 0.42),
                strong: Color(red: 0.08, green: 0.58, blue: 0.44)
            )
        }
        return AccountAccent(
            light: Color(red: 0.68, green: 0.62, blue: 1.00),
            mid: Color(red: 0.46, green: 0.42, blue: 0.96),
            deep: Color(red: 0.30, green: 0.26, blue: 0.82),
            strong: Color(red: 0.36, green: 0.32, blue: 0.88)
        )
    }

    var gradient: LinearGradient {
        LinearGradient(colors: [light, mid], startPoint: .topLeading, endPoint: .bottomTrailing)
    }
}

struct PanelHeightPreferenceKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        let next = nextValue()
        if next > 0 { value = next }
    }
}

enum InsightsTab: String, CaseIterable {
    case usage = "用量费用"
    case quota = "电量趋势"

    var icon: String {
        switch self {
        case .usage: return "chart.bar.fill"
        case .quota: return "waveform.path.ecg"
        }
    }
}

struct PopoverView: View {
    @ObservedObject var model: AppModel
    var forceSettingsOnly: Bool = false
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.lumoSnapshotMode) private var snapshotMode
    @Namespace private var modeSwitchNamespace
    @Namespace private var insightsTabNamespace
    @AppStorage("CodexSwitch.InsightsTab") private var insightsTabRaw: String = InsightsTab.usage.rawValue
    @State private var hoveringQuit = false
    @State private var showOriginalTiboQuote = false
    @State private var showTokenDailyDetails = false
    @State private var tokenRange: TokenStatsRange = .today
    @State private var hoveredTokenDayKey: String?
    @State private var quotaRange: QuotaTrendRange = .hours24
    @State private var quotaMetric: QuotaWindowMetric = .weekly
    @State private var hoveredQuotaPoint: QuotaChartPoint?
    @State private var hoveredSection: String?
    @State private var showMoreSettings = false
    @State private var popoverAccountQuery: String = ""
    @State private var popoverOnlyAvailable: Bool = false

    private var insightsTab: InsightsTab {
        InsightsTab(rawValue: insightsTabRaw) ?? .usage
    }

    private func selectInsightsTab(_ tab: InsightsTab) {
        withAnimation(reduceMotion ? .none : .spring(response: 0.24, dampingFraction: 0.84)) {
            insightsTabRaw = tab.rawValue
            hoveredTokenDayKey = nil
            hoveredQuotaPoint = nil
        }
    }

    private let panelWidth: CGFloat = 368
    @State private var tiboExpanded = false
    private var classic: Bool { model.activeSkin.id == "classic" && model.customWallpaperPath == nil }
    private var ink: Color { CodexPalette.primaryInk(colorScheme) }
    private var inverseInk: Color { CodexPalette.onPrimary(colorScheme) }
    private var inset: Color { colorScheme == .dark ? CodexPalette.sidebarBg(colorScheme) : CodexPalette.insetBg(colorScheme) }
    private var brandBlue: Color { model.activeSkin.accentColor }
    private let tiboAmber = Color(red: 0.92, green: 0.58, blue: 0.12)

    var body: some View {
        Group {
            if forceSettingsOnly {
                settingsPage
            } else if let kind = model.loginKind {
                LoginFlowView(model: model, kind: kind)
            } else if model.showingSettings {
                if model.rawMeasuredPanelHeight > 680 {
                    ScrollView(.vertical, showsIndicators: false) {
                        settingsPage
                    }
                    .frame(maxHeight: 680)
                } else {
                    settingsPage
                }
            } else if !model.needsVerticalScroll {
                mainContent
                    .background(heightReader)
            } else {
                ScrollView(.vertical, showsIndicators: false) {
                    mainContent
                        .background(heightReader)
                }
                .frame(maxHeight: 680)
            }
        }
        .frame(width: panelWidth, alignment: .top)
        .onPreferenceChange(PanelHeightPreferenceKey.self) { height in
            guard height > 120, model.loginKind == nil else { return }
            let raw = ceil(height)
            let clamped = min(680, raw)
            if abs((model.measuredPanelHeight ?? 0) - clamped) > 0.5 || abs(model.rawMeasuredPanelHeight - raw) > 0.5 {
                DispatchQueue.main.async {
                    model.rawMeasuredPanelHeight = raw
                    model.measuredPanelHeight = clamped
                }
            }
        }
        .background(
            ZStack {
                VisualEffectBlur(material: .popover, blendingMode: .behindWindow)
                AppThemeBackdropLayer(
                    skin: model.activeSkin,
                    colorScheme: colorScheme,
                    customWallpaperPath: model.customWallpaperPath,
                    wallpaperOpacity: model.wallpaperOpacity
                )
            }
        )
    }

    private var heightReader: some View {
        GeometryReader { geo in
            Color.clear.preference(key: PanelHeightPreferenceKey.self, value: geo.size.height)
        }
    }

    // MARK: - Main panel

    private var mainContent: some View {
        VStack(alignment: .leading, spacing: classic ? 12 : 10) {
            header
                .onHover { updateHoveredSection("header", inside: $0) }
                .zIndex(hoveredSection == "header" ? 500 : 60)
            modePicker
                .onHover { updateHoveredSection("mode", inside: $0) }
                .zIndex(hoveredSection == "mode" ? 500 : 55)
            if model.showsStatusBanner {
                statusBanner
                    .zIndex(30)
            }
            accountsSection
                .zIndex(10)
            insightsCard
                .onHover { updateHoveredSection("insights", inside: $0) }
                .zIndex(hoveredSection == "insights" ? 500 : 42)
            tiboSection
                .onHover { updateHoveredSection("tibo", inside: $0) }
                .zIndex(hoveredSection == "tibo" ? 500 : 45)
            footer
                .onHover { updateHoveredSection("footer", inside: $0) }
                .zIndex(hoveredSection == "footer" ? 500 : 50)
            if model.showsBottomUpdateCard, let version = model.readyUpdateVersion {
                bottomUpdateCard(version: version)
                    .zIndex(20)
            }
            brandCreditFooter
                .onHover { updateHoveredSection("brand", inside: $0) }
                .zIndex(hoveredSection == "brand" ? 500 : 25)
        }
        .padding(classic ? 16 : 14)
        .frame(width: panelWidth, alignment: .top)
        .background(classic ? Color(white: colorScheme == .dark ? 0.11 : 1) : Color.clear)
    }

    private func updateHoveredSection(_ id: String, inside: Bool) {
        if inside {
            hoveredSection = id
        } else if hoveredSection == id {
            hoveredSection = nil
        }
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: 10) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .frame(width: 34, height: 34)
                .shadow(color: Color.black.opacity(colorScheme == .dark ? 0.30 : 0.12), radius: 3, y: 1.5)

            VStack(alignment: .leading, spacing: 1.5) {
                Text("Lumo CodexDeck")
                    .font(.system(size: 14.5, weight: .semibold))
                HStack(spacing: 4) {
                    if model.isRefreshing {
                        ProgressView()
                            .controlSize(.mini)
                            .scaleEffect(0.6)
                            .frame(width: 9, height: 9)
                    }
                    Text(statusText)
                        .font(.system(size: 10.5, weight: .regular))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 4)

            HStack(spacing: classic ? 2 : 5) {
                Button(action: { model.openDashboardWindow() }) {
                    Image(systemName: "macwindow")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.primary.opacity(0.82))
                        .frame(width: classic ? 28 : 26, height: classic ? 28 : 26)
                        .modifier(PanelToolIcon(classic: classic))
                }
                .buttonStyle(.plain)
                .instantTooltip("打开独立主窗口仪表盘", placement: .bottomTrailing)
                .accessibilityLabel("打开独立主窗口")

                Button(action: {
                    withAnimation(.easeOut(duration: 0.18)) {
                        model.showingSettings = true
                    }
                }) {
                    Image(systemName: model.dailyWakeUpEnabled ? "alarm.fill" : "alarm")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(model.dailyWakeUpEnabled ? tiboAmber : .primary.opacity(0.75))
                        .frame(width: classic ? 28 : 26, height: classic ? 28 : 26)
                        .modifier(PanelToolIcon(classic: classic))
                }
                .buttonStyle(.plain)
                .instantTooltip(
                    model.dailyWakeUpEnabled
                        ? "每日自动唤醒已开启（\(model.dailyWakeUpTimeFormatted) · 下次 \(model.nextWakeUpLabel)）\n点击前往设置修改或立即唤醒"
                        : "每日自动唤醒（未开启）\n设定时间自动轻触额度，提前启动刷新倒计时",
                    placement: .bottomTrailing,
                    maxWidth: 230
                )
                .accessibilityLabel("每日自动唤醒")

                Button(action: { model.beginAddAccount() }) {
                    Image(systemName: "plus")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.primary.opacity(0.82))
                        .frame(width: classic ? 28 : 26, height: classic ? 28 : 26)
                        .modifier(PanelToolIcon(classic: classic))
                }
                .buttonStyle(.plain)
                .disabled(model.isSwitching)
                .instantTooltip("绑定新账号", placement: .bottomTrailing)
                .accessibilityLabel("绑定新账号")

                Button(action: {
                    withAnimation(.easeOut(duration: 0.18)) {
                        model.showingSettings = true
                    }
                }) {
                    Image(systemName: "gearshape")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.primary.opacity(0.82))
                        .frame(width: classic ? 28 : 26, height: classic ? 28 : 26)
                        .modifier(PanelToolIcon(classic: classic))
                }
                .buttonStyle(.plain)
                .instantTooltip("设置与更新", placement: .bottomTrailing)
                .accessibilityLabel("设置与自动更新")
            }
        }
        .frame(height: 38)
    }

    // MARK: - Top mode selector (step 1: Desktop App vs CLI)

    private var modePicker: some View {
        HStack(spacing: 4) {
            ForEach(UsageMode.allCases, id: \.self) { mode in
                let selected = model.usageMode == mode
                Button(action: {
                    if reduceMotion {
                        model.setUsageMode(mode)
                    } else {
                        withAnimation(.spring(response: 0.24, dampingFraction: 0.84)) {
                            model.setUsageMode(mode)
                        }
                    }
                }) {
                    HStack(spacing: 5) {
                        Image(systemName: mode.icon)
                            .font(.system(size: 10.5, weight: selected ? .semibold : .medium))
                        Text(classic && mode == .cli ? "CLI 终端" : mode.title)
                            .font(.system(size: 11.5, weight: selected ? .semibold : .medium))
                        if mode == .cli && !model.cliInfo.isInstalled {
                            Text("未安装")
                                .font(.system(size: 9, weight: .medium))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 4.5)
                                .padding(.vertical, 1)
                                .background(Capsule().fill(Color.primary.opacity(0.07)))
                        }
                    }
                    .foregroundStyle(selected ? Color.primary : Color.secondary)
                    .frame(maxWidth: .infinity)
                    .frame(height: 28)
                    .background {
                        if selected {
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(colorScheme == .dark ? Color.white.opacity(0.14) : Color.white.opacity(0.88))
                                .shadow(color: Color.black.opacity(colorScheme == .dark ? 0.24 : 0.07), radius: 3, y: 1)
                                .matchedGeometryEffect(id: "mode-pill", in: modeSwitchNamespace)
                        }
                    }
                    .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
                .buttonStyle(.plain)
                .disabled(model.isSwitching)
                .instantTooltip(
                    mode == .desktop
                        ? "桌面端模式：切号后自动重启 ChatGPT 桌面端生效"
                        : "CLI 模式：仅更新 auth.json 供终端使用，不打断桌面端",
                    placement: mode == .desktop ? .bottomLeading : .bottomTrailing,
                    maxWidth: 215
                )
            }
        }
        .padding(3)
        .background(
            RoundedRectangle(cornerRadius: 10.5, style: .continuous)
                .fill(classic ? inset : (colorScheme == .dark ? Color.white.opacity(0.06) : Color.black.opacity(0.055)))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10.5, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.06), lineWidth: 0.5)
        )
    }

    private var statusText: String {
        if model.isSwitching {
            if let message = model.lastMessage { return message }
            if let alias = model.switchingTarget {
                let name = model.accounts.first(where: { $0.switchKey == alias })?.displayName ?? alias
                return "正在切换到 \(name)…"
            }
            return "正在切换账号…"
        }
        if model.isRefreshing { return "正在刷新额度…" }
        if let date = model.lastRefreshDate {
            if !classic, let pool = model.poolSummaryCompactText {
                return "\(AppFormat.time(date)) · \(pool)"
            }
            return "更新于 \(AppFormat.time(date))"
        }
        return "正在读取本地额度…"
    }

    // MARK: - Transient status banner

    @ViewBuilder
    private var statusBanner: some View {
        if model.isSwitching {
            let target = model.switchingTarget.flatMap { key in
                model.accounts.first(where: { $0.switchKey == key })?.displayName
            } ?? "新账号"
            banner(model.lastMessage ?? "正在切换到 \(target)…", icon: "arrow.left.arrow.right", tint: .orange)
        } else if let error = model.refreshError {
            banner("刷新失败：\(error)", icon: "exclamationmark.triangle.fill", tint: .red)
        } else if model.isDesktopAuthDesynced, let live = model.liveDesktopAccount, let authAcc = model.activeAccount {
            HStack(spacing: 6) {
                Image(systemName: "arrow.triangle.2.circlepath.circle.fill")
                    .font(.system(size: 10.5, weight: .semibold))
                Text("桌面实际用 \(live.displayName)，凭据在 \(authAcc.displayName)")
                    .font(.system(size: 10.5, weight: .medium))
                    .lineLimit(1)
                Spacer(minLength: 4)
                Button("同步凭据") {
                    model.syncAuthToLiveDesktopAccount()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.mini)
                .tint(tiboAmber)
            }
            .foregroundStyle(tiboAmber)
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity)
            .frame(height: 30)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(tiboAmber.opacity(0.11)))
            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(tiboAmber.opacity(0.24), lineWidth: 0.6))
        } else if let invalid = model.accounts.first(where: { $0.needsRelogin }) {
            banner("\(invalid.displayName) 登录已失效 · 点按卡片重登", icon: "exclamationmark.triangle.fill", tint: .red)
        } else if let rec = model.recommendedSwitchAccount {
            HStack(spacing: 6) {
                Image(systemName: "sparkles")
                    .font(.system(size: 10.5, weight: .semibold))
                Text("额度告急 · 推荐切到 \(rec.displayName)（\(rec.headlineRemaining ?? 0)%）")
                    .font(.system(size: 11, weight: .medium))
                    .lineLimit(1)
                Spacer(minLength: 4)
                Button("一键切换") {
                    model.switchAccount(rec)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.mini)
                .tint(tiboAmber)
            }
            .foregroundStyle(tiboAmber)
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity)
            .frame(height: 30)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(tiboAmber.opacity(0.11)))
            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(tiboAmber.opacity(0.24), lineWidth: 0.6))
        } else if let message = model.lastMessage {
            banner(message,
                   icon: model.lastMessageIsError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill",
                   tint: model.lastMessageIsError ? .red : .green)
        }
    }

    private func banner(_ text: String, icon: String, tint: Color) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon)
                .font(.system(size: 10, weight: .semibold))
            Text(text)
                .font(.system(size: 11, weight: .medium))
                .lineLimit(1)
            Spacer(minLength: 0)
        }
        .foregroundStyle(tint)
        .padding(.horizontal, 10)
        .frame(maxWidth: .infinity)
        .frame(height: 30)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(tint.opacity(0.10)))
        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(tint.opacity(0.18), lineWidth: 0.6))
    }

    // MARK: - Accounts

    private var accountsSection: some View {
        VStack(spacing: 8) {
            if model.accounts.isEmpty {
                if model.hasLoadedAccountsOnce {
                    VStack(spacing: 8) {
                        Image(systemName: "person.crop.circle.badge.plus")
                            .font(.system(size: 22, weight: .medium))
                            .foregroundStyle(brandBlue)
                        Text("尚未绑定任何账号")
                            .font(.system(size: 12.5, weight: .semibold))
                        Text("通过官方设备码登录即可切换账号与监控额度")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                        Button("绑定第一个账号") {
                            model.beginAddAccount()
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .tint(brandBlue)
                        .padding(.top, 2)
                    }
                    .padding(16)
                    .frame(maxWidth: .infinity)
                    .surfaceCard(cornerRadius: 14)
                } else {
                    VStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text("正在读取本地账号…")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, minHeight: 110)
                    .surfaceCard(cornerRadius: 14)
                }
            } else {
                if classic {
                    HStack {
                        Text("已绑定账号").font(.system(size: 12, weight: .medium))
                        Spacer()
                        if let pool = model.poolSummaryCompactText {
                            Text(pool).font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary)
                        }
                    }
                }
                if model.accounts.count > 4 {
                    HStack(spacing: 6) {
                        HStack(spacing: 4) {
                            Image(systemName: "magnifyingglass")
                                .font(.system(size: 9.5))
                                .foregroundStyle(.secondary)
                            TextField("搜索账号…", text: $popoverAccountQuery)
                                .textFieldStyle(.plain)
                                .font(.system(size: 10.5))
                            if !popoverAccountQuery.isEmpty {
                                Button(action: { popoverAccountQuery = "" }) {
                                    Image(systemName: "xmark.circle.fill")
                                        .font(.system(size: 9.5))
                                        .foregroundStyle(.tertiary)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.055)))

                        Button(action: { popoverOnlyAvailable.toggle() }) {
                            Text(popoverOnlyAvailable ? "仅可用 ✓" : "仅可用")
                                .font(.system(size: 9.5, weight: popoverOnlyAvailable ? .semibold : .regular))
                                .foregroundStyle(popoverOnlyAvailable ? Color.white : Color.secondary)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 4)
                                .background(Capsule().fill(popoverOnlyAvailable ? Color.green : Color.primary.opacity(0.055)))
                        }
                        .buttonStyle(.plain)

                        Button(action: { model.openDashboardWindow() }) {
                            Text("全览")
                                .font(.system(size: 9.5, weight: .medium))
                                .foregroundStyle(brandBlue)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 4)
                                .background(Capsule().fill(brandBlue.opacity(0.10)))
                        }
                        .buttonStyle(.plain)
                    }
                }

                let shownAccounts = filteredPopoverAccounts
                if shownAccounts.isEmpty {
                    Text("没有匹配的账号")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 16)
                        .surfaceCard(cornerRadius: 14)
                } else {
                    LazyVStack(spacing: 8) {
                        ForEach(shownAccounts, id: \.uniqueID) { account in
                            AccountCardView(account: account, model: model, classicPanel: classic)
                        }
                    }
                }
            }
        }
    }

    private var filteredPopoverAccounts: [AccountInfo] {
        guard model.accounts.count > 4 else { return model.accounts }
        let q = popoverAccountQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return model.accounts.filter { acc in
            if popoverOnlyAvailable && !SeamlessSwitchEngine.isHealthyWithQuota(acc, minRemaining: 1) {
                return false
            }
            if !q.isEmpty {
                let hay = "\(acc.displayName) \(acc.email) \(acc.alias ?? "") \(acc.planDisplay)".lowercased()
                if !hay.contains(q) { return false }
            }
            return true
        }
    }

    // MARK: - Unified Insights Card (Tab: 用量费用 | 电量趋势)

    private var insightsCard: some View {
        let activeAccountKey = model.effectiveActiveAccount?.uniqueID
        let availableMetrics = QuotaHistoryService.availableMetrics(
            in: model.quotaSamples,
            range: quotaRange,
            now: model.now,
            accountKey: activeAccountKey
        )
        let effectiveMetric: QuotaWindowMetric = {
            if availableMetrics.contains(quotaMetric) { return quotaMetric }
            if let active = model.effectiveActiveAccount {
                if active.fiveHourRemaining != nil && availableMetrics.contains(.fiveHour) { return .fiveHour }
                if active.weeklyRemaining != nil && availableMetrics.contains(.weekly) { return .weekly }
            }
            return availableMetrics.first ?? .weekly
        }()
        let quotaSeries = QuotaHistoryService.buildSeries(
            from: model.quotaSamples,
            range: quotaRange,
            metric: effectiveMetric,
            now: model.now,
            knownResetTimestamps: model.knownGlobalResetTimestamps,
            accountKey: activeAccountKey
        )

        return VStack(alignment: .leading, spacing: 8) {
            // 顶部统一 Tab 栏（左：用量费用 | 电量趋势；右：当前 Tab 的周期/窗口小胶囊）
            HStack(spacing: 5) {
                HStack(spacing: 2) {
                    ForEach(InsightsTab.allCases, id: \.self) { tab in
                        let selected = insightsTab == tab
                        let tint: Color = (tab == .usage) ? brandBlue : Color.green
                        Button(action: { selectInsightsTab(tab) }) {
                            HStack(spacing: 3.5) {
                                if !classic {
                                    Image(systemName: tab.icon)
                                        .font(.system(size: 9.5, weight: .semibold))
                                        .foregroundStyle(selected ? tint : .secondary)
                                }
                                Text(tab.rawValue)
                                    .font(.system(size: classic ? 11.5 : 10.5, weight: selected ? .semibold : .medium))
                                    .foregroundStyle(selected ? .primary : .secondary)
                            }
                            .padding(.horizontal, classic ? 9 : 7)
                            .padding(.vertical, classic ? 4 : 3)
                            .background {
                                if selected {
                                    RoundedRectangle(cornerRadius: classic ? 6 : 20)
                                        .fill(colorScheme == .dark ? Color.white.opacity(0.16) : Color.white.opacity(0.95))
                                        .shadow(color: Color.black.opacity(colorScheme == .dark ? 0.22 : 0.06), radius: 2, y: 1)
                                        .matchedGeometryEffect(id: "insightsTabIndicator", in: insightsTabNamespace)
                                }
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(2)
                .background(RoundedRectangle(cornerRadius: classic ? 8 : 20).fill(classic ? inset : Color.primary.opacity(0.055)))

                Spacer(minLength: 4)

                if insightsTab == .usage {
                    if model.tokenStatsLoading {
                        ProgressView()
                            .controlSize(.mini)
                            .scaleEffect(0.6)
                            .frame(width: 10, height: 10)
                    }
                    HStack(spacing: 2) {
                        ForEach(TokenStatsRange.allCases, id: \.self) { r in
                            let selected = tokenRange == r && hoveredTokenDayKey == nil
                            Button(action: {
                                withAnimation(.easeOut(duration: 0.14)) {
                                    tokenRange = r
                                }
                            }) {
                                Text(r.rawValue)
                                    .font(.system(size: classic ? 11 : 9.5, weight: selected ? .semibold : .regular))
                                    .foregroundStyle(selected ? (classic ? inverseInk : Color.primary) : Color.secondary)
                                    .padding(.horizontal, 5.5)
                                    .padding(.vertical, 2)
                                    .background(
                                        RoundedRectangle(cornerRadius: classic ? 6 : 20).fill(selected
                                            ? (classic ? ink : (colorScheme == .dark ? Color.white.opacity(0.16) : Color.white.opacity(0.92)))
                                            : Color.clear)
                                    )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(2)
                    .background(Capsule().fill(classic ? Color.clear : Color.primary.opacity(0.055)))
                } else {
                    if availableMetrics.count > 1 {
                        HStack(spacing: 1.5) {
                            ForEach(availableMetrics, id: \.self) { m in
                                let selected = effectiveMetric == m
                                Button(action: {
                                    withAnimation(.easeOut(duration: 0.14)) {
                                        quotaMetric = m
                                        hoveredQuotaPoint = nil
                                    }
                                }) {
                                    Text(m.rawValue)
                                        .font(.system(size: 9, weight: selected ? .semibold : .regular))
                                        .foregroundStyle(selected ? (classic ? inverseInk : Color.primary) : Color.secondary)
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 2)
                                        .background(
                                            RoundedRectangle(cornerRadius: classic ? 6 : 20).fill(selected
                                                ? (classic ? ink : (colorScheme == .dark ? Color.white.opacity(0.16) : Color.white.opacity(0.92)))
                                                : Color.clear)
                                        )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(1.5)
                        .background(Capsule().fill(classic ? Color.clear : Color.primary.opacity(0.055)))
                    }

                    HStack(spacing: 1.5) {
                        ForEach(QuotaTrendRange.allCases, id: \.self) { r in
                            let selected = quotaRange == r
                            Button(action: {
                                withAnimation(.easeOut(duration: 0.14)) {
                                    quotaRange = r
                                    hoveredQuotaPoint = nil
                                }
                            }) {
                                Text(r.rawValue)
                                    .font(.system(size: classic ? 11 : 9.5, weight: selected ? .semibold : .regular))
                                    .foregroundStyle(selected ? (classic ? inverseInk : Color.primary) : Color.secondary)
                                    .padding(.horizontal, 5.5)
                                    .padding(.vertical, 2)
                                    .background(
                                        RoundedRectangle(cornerRadius: classic ? 6 : 20).fill(selected
                                            ? (classic ? ink : (colorScheme == .dark ? Color.white.opacity(0.16) : Color.white.opacity(0.92)))
                                            : Color.clear)
                                    )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(2)
                    .background(Capsule().fill(classic ? Color.clear : Color.primary.opacity(0.055)))
                }
            }
            .zIndex(5)

            // Tab 内容区（层级高于顶部 Tab 栏，确保内容内悬浮气泡完整覆盖在最前不被裁切或遮挡）
            Group {
                if insightsTab == .usage {
                    tokenUsageTabBody
                } else {
                    quotaTrendTabBody(series: quotaSeries, effectiveMetric: effectiveMetric)
                }
            }
            .zIndex(40)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .surfaceCard(cornerRadius: classic ? 12 : 14)
    }

    // MARK: - Token usage tab body

    @ViewBuilder
    private var tokenUsageTabBody: some View {
        if let summary = model.tokenStats {
            let today = summary.today
            let hoveredDay = hoveredTokenDayKey.flatMap { key in
                summary.days7.first(where: { $0.dayKey == key })
            }
            let isInspectingBar = hoveredDay != nil
            let activeDay = hoveredDay ?? today

            let displayTokens: Int64 = {
                if isInspectingBar { return activeDay.totalTokens }
                switch tokenRange {
                case .today: return today.totalTokens
                case .week: return summary.total7dTokens
                case .month: return summary.totalMonthTokens
                }
            }()

            let displayCostUSD: Double = {
                if isInspectingBar { return activeDay.estimatedCostUSD }
                switch tokenRange {
                case .today: return today.estimatedCostUSD
                case .week: return summary.total7dCostUSD
                case .month: return summary.totalMonthCostUSD
                }
            }()

            let headerTitle: String = {
                if let hoveredDay {
                    let label = TokenStatsService.shortDayLabel(for: hoveredDay.dayKey)
                    if label == "今天" { return "今日用量" }
                    if label == "昨天" { return "昨日用量 · \(hoveredDay.dayKey.suffix(5))" }
                    return "\(label) 用量"
                }
                switch tokenRange {
                case .today: return "今日用量"
                case .week: return "近 7 天用量"
                case .month: return "本月累计"
                }
            }()

            let activeModels: [ModelTokenStat] = {
                switch tokenRange {
                case .today: return []
                case .week: return Array(summary.models7d.prefix(3))
                case .month: return Array(summary.modelsMonth.prefix(3))
                }
            }()

            VStack(alignment: .leading, spacing: 7) {
                if !classic {
                    // 副状态条：当前查看日期/周期 + Prompt Cache 命中率
                    HStack(spacing: 5) {
                        Text(headerTitle)
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(isInspectingBar ? brandBlue : .secondary)
                            .lineLimit(1)

                        if (tokenRange == .today || isInspectingBar),
                           let hitRate = activeDay.cacheHitRate, activeDay.inputTokens > 0 {
                            Text("缓存 \(hitRate)%")
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1.5)
                                .background(Capsule().fill(Color.primary.opacity(0.055)))
                                .instantTooltip("输入 Token 中命中的 Prompt Cache 比例（缓存命中计费约为标准输入的 10%）", placement: .topCenter, maxWidth: 200)
                        }

                        Spacer(minLength: 4)
                    }
                    .zIndex(10)

                    // 核心数值
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        HStack(alignment: .firstTextBaseline, spacing: 4) {
                            Text(TokenStatsService.formatTokens(displayTokens))
                                .font(.system(size: 18, weight: .bold, design: .rounded))
                                .monospacedDigit()
                            Text("Tokens")
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(.secondary)
                        }
                        .instantTooltip(
                            (tokenRange == .today || isInspectingBar)
                                ? tokenDetailTooltip(for: activeDay, label: "\(TokenStatsService.shortDayLabel(for: activeDay.dayKey))明细")
                                : "\(headerTitle)：共 \(TokenStatsService.formatTokens(displayTokens)) Tokens",
                            placement: .topLeading,
                            maxWidth: 220
                        )

                        Spacer(minLength: 4)

                        HStack(alignment: .firstTextBaseline, spacing: 4) {
                            Text("≈ \(TokenStatsService.formatUSD(displayCostUSD))")
                                .font(.system(size: 15, weight: .bold, design: .rounded))
                                .monospacedDigit()
                                .foregroundStyle(brandBlue)
                            Text("(\(TokenStatsService.formatCNY(displayCostUSD)))")
                                .font(.system(size: 10, weight: .medium, design: .rounded))
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                        .instantTooltip("按 OpenAI 官方 API 公开费率估算（非实际扣费，展示订阅回本价值）", placement: .topTrailing, maxWidth: 215)
                    }
                    .zIndex(20)

                    // 近 7 天趋势柱（悬停柱子实时联动上方数值）
                    let chronoDays = Array(summary.days7.reversed())
                    let maxTokens = max(Int64(1), summary.maxDailyTokens7d)
                    HStack(alignment: .bottom, spacing: 4) {
                        ForEach(chronoDays) { day in
                            let isSelected = isInspectingBar ? (day.dayKey == activeDay.dayKey) : (day.dayKey == today.dayKey)
                            let ratio = Double(day.totalTokens) / Double(maxTokens)
                            let barHeight = day.totalTokens > 0 ? max(4.5, CGFloat(sqrt(ratio)) * 24.0) : 2.5
                            let barColor: Color = isSelected
                                ? brandBlue
                                : Color.primary.opacity(day.totalTokens > 0 ? 0.22 : 0.08)
                            VStack(spacing: 3) {
                                RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                                    .fill(barColor)
                                    .frame(height: barHeight)
                                Text(TokenStatsService.shortDayLabel(for: day.dayKey))
                                    .font(.system(size: 8.5, weight: isSelected ? .semibold : .regular))
                                    .foregroundStyle(isSelected ? Color.primary : Color.secondary.opacity(0.75))
                                    .lineLimit(1)
                            }
                            .frame(maxWidth: .infinity, minHeight: 38, alignment: .bottom)
                            .contentShape(Rectangle())
                            .onHover { inside in
                                withAnimation(.easeOut(duration: 0.12)) {
                                    if inside {
                                        hoveredTokenDayKey = day.dayKey
                                    } else if hoveredTokenDayKey == day.dayKey {
                                        hoveredTokenDayKey = nil
                                    }
                                }
                            }
                        }
                    }
                    .zIndex(25)
                } else {
                    PanelCostChart(days: Array(summary.days7.reversed()), cost: displayCostUSD,
                                   tokens: displayTokens, hoveredDay: $hoveredTokenDayKey,
                                   details: tokenRange == .today || isInspectingBar
                                       ? tokenDetailTooltip(for: activeDay, label: headerTitle)
                                       : "\(headerTitle) · \(TokenStatsService.formatTokens(displayTokens)) tokens")
                        .zIndex(25)
                }

                // 7天 / 本月视角下展示按模型消耗 Top 3
                if !activeModels.isEmpty && (!classic || showTokenDailyDetails) {
                    Divider()
                        .overlay(Color.primary.opacity(0.06))
                    VStack(spacing: 4) {
                        let totalForModels = max(Int64(1), activeModels.reduce(0) { $0 + $1.totalTokens })
                        ForEach(activeModels) { mStat in
                            let pct = Int((Double(mStat.totalTokens) / Double(totalForModels) * 100).rounded())
                            HStack(spacing: 6) {
                                Text(mStat.displayName)
                                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                                    .foregroundStyle(.primary.opacity(0.85))
                                    .lineLimit(1)
                                Spacer(minLength: 4)
                                Text("\(pct)%")
                                    .font(.system(size: 9.5, weight: .medium))
                                    .foregroundStyle(.tertiary)
                                    .monospacedDigit()
                                Text(TokenStatsService.formatTokens(mStat.totalTokens))
                                    .font(.system(size: 10, weight: .medium, design: .rounded))
                                    .foregroundStyle(.secondary)
                                    .monospacedDigit()
                                    .frame(width: 44, alignment: .trailing)
                                Text(TokenStatsService.formatUSD(mStat.estimatedCostUSD))
                                    .font(.system(size: 10, weight: .semibold, design: .rounded))
                                    .foregroundStyle(brandBlue)
                                    .monospacedDigit()
                                    .frame(width: 44, alignment: .trailing)
                            }
                        }
                    }
                }

                // 展开/收起 7 天每日明细条
                HStack {
                    Spacer()
                    Button(action: {
                        withAnimation(.easeOut(duration: 0.16)) {
                            showTokenDailyDetails.toggle()
                        }
                    }) {
                        HStack(spacing: 3) {
                            Text(showTokenDailyDetails ? "收起每日明细" : "展开 7 天明细")
                                .font(.system(size: 9.5, weight: .medium))
                            Image(systemName: showTokenDailyDetails ? "chevron.up" : "chevron.down")
                                .font(.system(size: 7.5, weight: .semibold))
                        }
                        .foregroundStyle(.tertiary)
                    }
                    .buttonStyle(.plain)
                }

                if showTokenDailyDetails {
                    Divider()
                        .overlay(Color.primary.opacity(0.06))

                    VStack(spacing: 4.5) {
                        ForEach(summary.days7) { day in
                            let isToday = day.dayKey == today.dayKey
                            let ratio = summary.maxDailyTokens7d > 0
                                ? CGFloat(day.totalTokens) / CGFloat(summary.maxDailyTokens7d)
                                : 0
                            HStack(spacing: 7) {
                                Text(TokenStatsService.shortDayLabel(for: day.dayKey))
                                    .font(.system(size: 10.5, weight: isToday ? .semibold : .regular))
                                    .foregroundStyle(isToday ? .primary : .secondary)
                                    .frame(width: 34, alignment: .leading)

                                GeometryReader { geo in
                                    ZStack(alignment: .leading) {
                                        Capsule().fill(Color.primary.opacity(colorScheme == .dark ? 0.12 : 0.08))
                                        if day.totalTokens > 0 {
                                            Capsule()
                                                .fill(isToday ? brandBlue : Color.primary.opacity(0.32))
                                                .frame(width: max(4, geo.size.width * ratio))
                                        }
                                    }
                                    .frame(height: 4.5)
                                    .frame(maxHeight: .infinity, alignment: .center)
                                }
                                .frame(maxWidth: .infinity)
                                .frame(height: 7)

                                Text(TokenStatsService.formatTokens(day.totalTokens))
                                    .font(.system(size: 10.5, weight: .medium, design: .rounded))
                                    .monospacedDigit()
                                    .foregroundStyle(.primary.opacity(0.85))
                                    .frame(width: 48, alignment: .trailing)

                                Text(TokenStatsService.formatUSD(day.estimatedCostUSD))
                                    .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                                    .monospacedDigit()
                                    .foregroundStyle(isToday ? brandBlue : .secondary)
                                    .frame(width: 48, alignment: .trailing)
                            }
                            .frame(height: 15)
                        }
                    }

                    Divider()
                        .overlay(Color.primary.opacity(0.06))

                    HStack(spacing: 4) {
                        Text("本月累计")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(.secondary)
                        Spacer(minLength: 4)
                        Text("\(TokenStatsService.formatTokens(summary.totalMonthTokens)) Tokens")
                            .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                            .monospacedDigit()
                        Text("·")
                            .foregroundStyle(.tertiary)
                        Text("≈ \(TokenStatsService.formatUSD(summary.totalMonthCostUSD)) (\(TokenStatsService.formatCNY(summary.totalMonthCostUSD)))")
                            .font(.system(size: 10.5, weight: .bold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(brandBlue)
                    }
                }
            }
        } else {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("正在统计今日 Token 与折算费用…")
                    .font(.system(size: 11, weight: .regular))
                    .foregroundStyle(.secondary)
                Spacer()
            }
            .frame(minHeight: 54)
        }
    }

    private func tokenDetailTooltip(for stat: DailyTokenStat, label: String) -> String {
        let uncached = TokenStatsService.formatTokens(stat.uncachedInputTokens)
        let cached = TokenStatsService.formatTokens(stat.cachedInputTokens)
        let output = TokenStatsService.formatTokens(stat.outputTokens)
        let rate = stat.cacheHitRate.map { " · 缓存命中率 \($0)%" } ?? ""
        return "\(label)\(rate)\n未缓存输入 \(uncached) · 缓存命中 \(cached)\n输出 \(output)（含推理）"
    }

    // MARK: - Quota trend tab body (24H / 7D battery-style chart)

    @ViewBuilder
    private func quotaTrendTabBody(series: QuotaTrendSeries, effectiveMetric: QuotaWindowMetric) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            // 副状态条：悬停游标读数，或周期说明 + 最低电量徽标
            HStack(spacing: 5) {
                if let pt = hoveredQuotaPoint {
                    let timeStr = quotaRange == .hours24
                        ? AppFormat.time(Date(timeIntervalSince1970: pt.timestamp))
                        : AppFormat.shortResetDate(pt.timestamp)
                    Text("\(timeStr) · 剩余 \(pt.remaining)%")
                        .font(.system(size: 10.5, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(pt.isResetPeak ? Color.green : (pt.remaining <= 15 ? Color.red : Color.primary))
                        .lineLimit(1)
                } else {
                    if classic, let latest = series.latestPoint {
                        Text("\(latest.remaining)%").font(.system(size: 22, weight: .semibold, design: .monospaced))
                    }
                    let rangeLabel = quotaRange == .hours24 ? "过去 24 小时" : "过去 7 天"
                    let metricLabel = effectiveMetric == .fiveHour ? "5h" : "周额度"
                    let accountPrefix: String = {
                        if model.accounts.count > 1, let active = model.effectiveActiveAccount {
                            return "\(active.displayName) · "
                        }
                        return ""
                    }()
                    Text(classic ? "\(accountPrefix)\(metricLabel)" : "\(rangeLabel) · \(accountPrefix)\(metricLabel)")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)

                    if let minPt = series.minPoint {
                        let minColor: Color = minPt.remaining <= 15 ? .red : (minPt.remaining <= 35 ? tiboAmber : .green)
                        Text("最低 \(minPt.remaining)%")
                            .font(.system(size: 9, weight: .semibold))
                            .monospacedDigit()
                            .foregroundStyle(minColor)
                            .padding(.horizontal, 5.5)
                            .padding(.vertical, 1.5)
                            .background(Capsule().fill(minColor.opacity(0.12)))
                            .instantTooltip(
                                "\(quotaRange.rawValue)内最低剩余 \(minPt.remaining)%（发生于 \(AppFormat.shortResetDate(minPt.timestamp))）",
                                placement: .topCenter,
                                maxWidth: 205
                            )
                    }
                }
                Spacer(minLength: 4)
            }
            .zIndex(20)

            // 曲线主体
            if series.isEmpty {
                HStack(spacing: 6) {
                    Image(systemName: "chart.xyaxis.line")
                        .font(.system(size: 11))
                        .foregroundStyle(.tertiary)
                    Text(model.quotaHistoryLoading ? "正在加载历史电量曲线…" : "正在持续记录额度变化，稍后将生成趋势曲线")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                .frame(height: 60)
            } else {
                QuotaTrendChartView(
                    series: series,
                    hoveredPoint: $hoveredQuotaPoint,
                    lineColor: classic ? CodexPalette.emerald(colorScheme) : Color.green,
                    resetColor: classic ? ink : tiboAmber
                )
                .frame(height: classic ? 96 : 86)

                // 底部精炼通宵复盘摘要
                HStack(spacing: 6) {
                    if let minPt = series.minPoint {
                        let minTime = quotaRange == .hours24
                            ? AppFormat.time(Date(timeIntervalSince1970: minPt.timestamp))
                            : AppFormat.shortResetDate(minPt.timestamp)
                        HStack(spacing: 3) {
                            Circle()
                                .fill(minPt.remaining <= 15 ? Color.red : tiboAmber)
                                .frame(width: 5, height: 5)
                            Text(minPt.remaining == 0 ? "曾触底 0% (\(minTime))" : "最低 \(minPt.remaining)% (\(minTime))")
                                .font(.system(size: 10, weight: .medium))
                                .monospacedDigit()
                                .foregroundStyle(minPt.remaining <= 15 ? Color.red : Color.secondary)
                        }
                    }

                    Spacer(minLength: 4)

                    if let latestReset = series.resets.last {
                        let rTime = quotaRange == .hours24
                            ? AppFormat.time(Date(timeIntervalSince1970: latestReset.timestamp))
                            : AppFormat.shortResetDate(latestReset.timestamp)
                        let resetTip = resetTooltipText(for: latestReset, displayTime: rTime)
                        HStack(spacing: 3) {
                            Image(systemName: "bolt.fill")
                                .font(.system(size: 8.5, weight: .bold))
                                .foregroundStyle(Color.green)
                            Text(series.resets.count > 1
                                 ? "重置 \(series.resets.count) 次（最近 \(rTime)）"
                                 : "\(rTime) 回满 \(latestReset.toRemaining)%")
                                .font(.system(size: 10, weight: .medium))
                                .monospacedDigit()
                                .foregroundStyle(Color.green)
                        }
                        .instantTooltip(resetTip, placement: .topTrailing, maxWidth: 220)
                    } else {
                        Text("\(effectiveMetric == .fiveHour ? "5 小时窗口" : "周额度") · 暂无重置跃升")
                            .font(.system(size: 10))
                            .foregroundStyle(.tertiary)
                    }
                }
            }
        }
    }

    private func resetTooltipText(for jump: QuotaResetJump, displayTime: String) -> String {
        let obsStr: String? = jump.observedAt.map { ts in
            let date = Date(timeIntervalSince1970: ts)
            return quotaRange == .hours24 ? AppFormat.time(date) : AppFormat.shortResetDate(ts)
        }
        switch jump.source {
        case .tiboGlobal:
            if let obsStr {
                return "已按 Tibo 官方全员重置时间（\(displayTime)）校准；电脑唤醒后于 \(obsStr) 首次观测"
            }
            return "已按 Tibo 官方全员重置时间（\(displayTime)）校准"
        case .scheduledWindow:
            if let obsStr {
                return "已按官方周期重置时间（\(displayTime)）校准；电脑唤醒后于 \(obsStr) 首次观测"
            }
            return "已按官方周期重置时间（\(displayTime)）校准"
        case .observed:
            return "实时观测到额度回满 \(jump.toRemaining)%（\(displayTime)）"
        }
    }

    // MARK: - Tibo global reset (compact, no nested boxes)

    @ViewBuilder
    private var tiboSection: some View {
        if classic, let status = model.tibo {
            VStack(spacing: 6) {
                Button { tiboExpanded.toggle() } label: {
                    HStack(spacing: 8) {
                        Circle().fill(status.isPromised ? CodexPalette.emerald(colorScheme) : ink).frame(width: 6, height: 6)
                        Text("Tibo 全员重置").font(.system(size: 12, weight: .medium))
                        Text("下轮同步预测").foregroundStyle(.secondary)
                        Spacer(minLength: 0)
                        if let date = status.windowTargetAt ?? status.windowEnd {
                            Text(PanelCountdown.label(date, now: model.now))
                                .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                        } else if let probability = status.probability24 {
                            Text("24H \(probability)%").monospacedDigit()
                        }
                        Image(systemName: tiboExpanded ? "chevron.up" : "chevron.down").foregroundStyle(.secondary)
                    }
                    .font(.system(size: 11)).lineLimit(1)
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .background(inset, in: RoundedRectangle(cornerRadius: 12))
                }
                .buttonStyle(.plain)
                if tiboExpanded { tiboCard }
            }
        } else {
            tiboCard
        }
    }

    private var tiboCard: some View {
        Group {
            if let status = model.tibo {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 6) {
                        Image(systemName: status.isPromised ? "sparkles" : (status.teaseActive ? "waveform.path.ecg" : "clock.arrow.circlepath"))
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle((status.isPromised || status.teaseActive) ? tiboAmber : .secondary)
                        Text("Tibo 全员重置")
                            .font(.system(size: 11.5, weight: .semibold))
                        Spacer(minLength: 4)
                        if model.tiboRefreshing {
                            ProgressView()
                                .controlSize(.mini)
                                .scaleEffect(0.6)
                                .frame(width: 10, height: 10)
                        }
                        miniProbBadge("24H", status.probability24)
                        miniProbBadge("48H", status.probability48)
                    }
                    .zIndex(10)

                    let rawQuote = TiboService.activeQuote(for: status)
                    let hasTranslatableQuote = !rawQuote.isEmpty && !TiboService.containsMostlyChinese(rawQuote)
                    let displayText = tiboDisplayText(status, rawQuote: rawQuote)

                    VStack(alignment: .leading, spacing: 5) {
                        Text(displayText)
                            .font(.system(size: 11, weight: .regular))
                            .foregroundStyle((status.isPromised || status.teaseActive) ? .primary : .secondary)
                            .lineSpacing(2)
                            .fixedSize(horizontal: false, vertical: true)

                        if hasTranslatableQuote {
                            HStack(spacing: 8) {
                                Button(action: {
                                    withAnimation(.easeOut(duration: 0.15)) {
                                        showOriginalTiboQuote.toggle()
                                    }
                                }) {
                                    HStack(spacing: 3) {
                                        Image(systemName: showOriginalTiboQuote ? "character.bubble" : "doc.plaintext")
                                            .font(.system(size: 9, weight: .medium))
                                        Text(showOriginalTiboQuote ? "显示中文" : "显示原文")
                                            .font(.system(size: 10, weight: .medium))
                                    }
                                    .foregroundStyle(tiboAmber)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Capsule().fill(tiboAmber.opacity(0.11)))
                                }
                                .buttonStyle(.plain)
                                .instantTooltip(showOriginalTiboQuote ? "切换回中文译文" : "展开查看英文原文", placement: .topLeading)

                                if let urlString = TiboService.activeQuoteURL(for: status) {
                                    Button(action: { model.openExternalURL(urlString) }) {
                                        HStack(spacing: 2.5) {
                                            Text("查看原帖")
                                                .font(.system(size: 10, weight: .medium))
                                            Image(systemName: "arrow.up.right")
                                                .font(.system(size: 8, weight: .semibold))
                                        }
                                        .foregroundStyle(.secondary)
                                    }
                                    .buttonStyle(.plain)
                                    .instantTooltip("在浏览器打开 X 原帖", placement: .topCenter)
                                }
                                Spacer(minLength: 0)
                            }
                        }
                    }
                    .zIndex(20)

                    if let deadline = status.windowTargetAt ?? status.windowEnd {
                        HStack(spacing: 4) {
                            Image(systemName: "timer")
                                .font(.system(size: 9.5, weight: .semibold))
                            Text("预计 \(AppFormat.shortResetDate(deadline.timeIntervalSince1970)) 前 · \(TiboService.deadlineDescription(deadline, now: model.now))")
                                .font(.system(size: 10.5, weight: .medium))
                        }
                        .foregroundStyle(tiboAmber)
                    }

                    if !model.tiboHistory.isEmpty {
                        Divider()
                            .overlay(Color.primary.opacity(0.06))
                        VStack(spacing: 4) {
                            ForEach(Array(model.tiboHistory.prefix(2))) { event in
                                Button(action: { model.openExternalURL(event.urlString) }) {
                                    HStack(spacing: 5) {
                                        Circle()
                                            .fill(tiboAmber.opacity(0.85))
                                            .frame(width: 4.5, height: 4.5)
                                        Text(AppFormat.longDateTime(event.date))
                                            .font(.system(size: 10.5, weight: .medium))
                                            .monospacedDigit()
                                            .foregroundStyle(.primary.opacity(0.85))
                                        Text("全员回满")
                                            .font(.system(size: 10, weight: .regular))
                                            .foregroundStyle(.secondary)
                                        Spacer(minLength: 4)
                                        Text(AppFormat.relativeAge(from: event.date, now: model.now))
                                            .font(.system(size: 10, weight: .regular))
                                            .foregroundStyle(.tertiary)
                                        Image(systemName: "arrow.up.right")
                                            .font(.system(size: 8, weight: .semibold))
                                            .foregroundStyle(.tertiary)
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .instantTooltip(event.urlString == nil ? "已确认的全员重置记录" : "点击在浏览器查看该次重置原帖", placement: .topTrailing)
                            }
                        }
                        .zIndex(30)
                    }
                }
            } else if let error = model.tiboError {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(tiboAmber)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("重置预告获取失败")
                            .font(.system(size: 11.5, weight: .semibold))
                        Text(error)
                            .font(.system(size: 10, weight: .regular))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer()
                    Button("重试") { model.refreshTibo(userInitiated: true) }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                }
                .frame(minHeight: 46)
            } else {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("正在获取 Tibo 全员重置预告…")
                        .font(.system(size: 11, weight: .regular))
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                .frame(minHeight: 46)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .surfaceCard(cornerRadius: 14, highlighted: model.tibo?.isPromised == true, tint: model.tibo?.isPromised == true ? tiboAmber : nil)
        .help("数据来源：codex-reset.com / tiboreset.com（概率仅供参考）")
    }

    private func tiboDisplayText(_ status: TiboStatus, rawQuote: String) -> String {
        if status.isPromised {
            if rawQuote.isEmpty {
                return "已预告下一次全员重置，请留意到账时间"
            }
            if showOriginalTiboQuote {
                return rawQuote
            }
            if let translated = model.tiboTranslatedQuote, !translated.isEmpty {
                return translated
            }
            return TiboService.fallbackChineseSummary(for: status, rawQuote: rawQuote)
        }
        if status.teaseActive {
            if rawQuote.isEmpty {
                return "出现疑似重置信号"
            }
            if showOriginalTiboQuote {
                return rawQuote
            }
            if let translated = model.tiboTranslatedQuote, !translated.isEmpty {
                return translated
            }
            return TiboService.fallbackChineseSummary(for: status, rawQuote: rawQuote)
        }
        if status.answer == "yes" {
            return "今日已完成全员重置，符合条件的账号额度已回满"
        }
        return "暂未发布新的全员重置预告"
    }

    private func miniProbBadge(_ label: String, _ value: Int?) -> some View {
        HStack(spacing: 2.5) {
            Text(label)
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(.secondary)
            Text(value.map { "\($0)%" } ?? "--")
                .font(.system(size: 10, weight: .bold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle((value ?? 0) >= 60 ? tiboAmber : .primary.opacity(0.8))
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(Capsule().fill(Color.primary.opacity(0.055)))
        .instantTooltip(
            label == "48H"
                ? "未来 48 小时内发起全员重置的预测概率（第三方预测，仅供参考）"
                : "未来 24 小时内发起全员重置的预测概率（第三方预测，仅供参考）",
            placement: .topTrailing,
            maxWidth: 195
        )
    }

    // MARK: - Footer toolbar

    private var footer: some View {
        HStack(spacing: 8) {
            Button(action: { model.refreshAction() }) {
                HStack(spacing: 5) {
                    if model.isRefreshing {
                        ProgressView()
                            .controlSize(.mini)
                            .scaleEffect(0.62)
                            .frame(width: 11, height: 11)
                    } else {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 10.5, weight: .semibold))
                    }
                    Text(model.isRefreshing ? "刷新中" : "刷新额度")
                        .font(.system(size: 11.5, weight: .semibold))
                }
                .foregroundStyle(.primary)
                .padding(.horizontal, 12)
                .frame(height: 30)
                .modifier(PanelRefreshStyle(classic: classic, tint: brandBlue))
            }
            .buttonStyle(RefreshGlassButtonStyle())
            .disabled(model.isRefreshing || model.isSwitching)
            .keyboardShortcut("r", modifiers: .command)
            .instantTooltip("刷新额度 (⌘R)", placement: .topLeading)

            if model.usageMode == .desktop {
                Button(action: { model.openChatGPT() }) {
                    HStack(spacing: 4.5) {
                        Image(systemName: model.isSeamlessHotSwitchActive ? "bolt.horizontal.fill" : "arrow.up.forward.app")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(classic ? inverseInk : (model.isSeamlessHotSwitchActive ? Color.green : .primary.opacity(0.85)))
                        Text(model.seamlessModeEnabled
                             ? (model.isSeamlessHotSwitchActive
                                ? "无感运行中"
                                : (model.isChatGPTRunning ? "接入无感通道" : "无感启动桌面"))
                             : "打开桌面端")
                            .font(.system(size: 11.5, weight: .medium))
                    }
                    .foregroundStyle(classic ? inverseInk : Color.primary.opacity(0.85))
                    .frame(maxWidth: classic ? .infinity : nil)
                    .padding(.horizontal, 11)
                    .frame(height: 30)
                    .background(Capsule().fill(classic ? ink : (model.isSeamlessHotSwitchActive ? Color.green.opacity(0.11) : Color.primary.opacity(0.06))))
                    .overlay(Capsule().strokeBorder(model.isSeamlessHotSwitchActive ? Color.green.opacity(0.26) : Color.primary.opacity(0.08), lineWidth: 0.6))
                }
                .buttonStyle(.plain)
                .instantTooltip(
                    model.isSeamlessHotSwitchActive
                        ? "已接入官方本地 WebSocket 通道（127.0.0.1:\(model.seamlessEngine.port)）\n点击仅切到窗口，切号零重启不丢界面"
                        : (model.seamlessModeEnabled
                           ? (model.isChatGPTRunning
                              ? "当前 Codex 运行于普通模式\n点击后会先弹窗确认，再决定仅切窗口或重启一次接入无感通道"
                              : "以官方本地 WebSocket 通道冷启动桌面端，之后切号免重启客户端")
                           : "启动或激活 ChatGPT / Codex 桌面端"),
                    placement: .topCenter,
                    maxWidth: 235
                )
            } else {
                Button(action: { model.openCodexCLI() }) {
                    HStack(spacing: 4.5) {
                        Image(systemName: "terminal")
                            .font(.system(size: 10, weight: .medium))
                        Text(model.cliInfo.isInstalled ? "启动 CLI 终端" : "安装 CLI")
                            .font(.system(size: 11.5, weight: .medium))
                    }
                    .foregroundStyle(classic ? inverseInk : Color.primary.opacity(0.85))
                    .frame(maxWidth: classic ? .infinity : nil)
                    .padding(.horizontal, 11)
                    .frame(height: 30)
                    .background(Capsule().fill(classic ? ink : Color.primary.opacity(0.06)))
                    .overlay(Capsule().strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))
                }
                .buttonStyle(.plain)
                .instantTooltip(
                    model.cliInfo.isInstalled
                        ? "打开终端并自动进入 \(model.cliInfo.hasCodext ? "codext" : "codex")"
                        : "本机未检测到 Codex CLI，点击查看安装指引",
                    placement: .topCenter,
                    maxWidth: 205
                )
            }

            if !classic {
                Spacer(minLength: 0)
            }

            Button(action: { model.quit() }) {
                if !classic {
                    Image(systemName: "power")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(hoveringQuit ? Color.red : Color.secondary)
                        .frame(width: 30, height: 30)
                        .background(Circle().fill(hoveringQuit ? Color.red.opacity(0.12) : Color.primary.opacity(0.055)))
                        .overlay(Circle().strokeBorder(hoveringQuit ? Color.red.opacity(0.24) : Color.primary.opacity(0.07), lineWidth: 0.5))
                } else {
                    Label("退出", systemImage: "power")
                        .font(.system(size: 12)).foregroundStyle(hoveringQuit ? Color.red : Color.secondary)
                        .padding(.horizontal, 11).frame(height: 30)
                        .overlay(Capsule().strokeBorder(CodexPalette.border(colorScheme)))
                }
            }
            .buttonStyle(.plain)
            .onHover { hoveringQuit = $0 }
            .animation(.easeOut(duration: 0.14), value: hoveringQuit)
            .instantTooltip("退出 Lumo CodexDeck", placement: .topTrailing, tint: .red)
            .accessibilityLabel("退出 Lumo CodexDeck")
        }
        .frame(height: 32)
    }

    @ViewBuilder
    private var brandCreditFooter: some View {
        if !classic {
            Button(action: { model.openExternalURL("https://lumofyi.com") }) {
                HStack(spacing: 3.5) {
                    Text("简光")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.secondary)
                    Text("lumofyi.com")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(brandBlue)
                    Text("出品")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 2)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .frame(maxWidth: .infinity, alignment: .center)
            .instantTooltip("访问简光导航（https://lumofyi.com）", placement: .topCenter, maxWidth: 210)
        } else {
            HStack(spacing: 5) {
                Button("简光 lumofyi.com") { model.openExternalURL("https://lumofyi.com") }
                Text("·")
                Button("GitHub") { model.openExternalURL("https://github.com/lumofyi/lumo-codex-deck") }
                Spacer()
                Text("v\(UpdateService.currentVersion)").monospacedDigit()
            }
            .font(.system(size: 11)).buttonStyle(.plain).foregroundStyle(.secondary)
        }
    }

    // MARK: - Bottom update card (with release notes & prominent button)

    private func bottomUpdateCard(version: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "arrow.down.circle.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(brandBlue)
                Text("发现新版本 v\(version)")
                    .font(.system(size: 12.5, weight: .semibold))
                Spacer(minLength: 4)
                Text("已下载就绪")
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(brandBlue)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(brandBlue.opacity(0.12)))
            }

            if let notes = model.readyUpdateNotes, !notes.isEmpty {
                Text(notes)
                    .font(.system(size: 11, weight: .regular))
                    .foregroundStyle(.secondary)
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text("更新包已在后台校验完成，点击立即更新或下次打开时自动升级。")
                    .font(.system(size: 11, weight: .regular))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 8) {
                Button("稍后") {
                    withAnimation(.easeOut(duration: 0.16)) {
                        model.dismissUpdateBanner()
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.regular)

                Button(action: { model.installReadyUpdateIfAvailable() }) {
                    HStack(spacing: 5) {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 11, weight: .semibold))
                        Text("立即更新")
                            .font(.system(size: 12.5, weight: .semibold))
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.regular)
                .tint(brandBlue)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .surfaceCard(cornerRadius: 14, highlighted: true, tint: brandBlue)
    }

    // MARK: - Settings page (progressive disclosure)

    private var settingsPage: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Button(action: {
                    withAnimation(.easeOut(duration: 0.18)) {
                        model.showingSettings = false
                    }
                }) {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.primary.opacity(0.85))
                        .frame(width: 26, height: 26)
                        .appleGlassCircle()
                }
                .buttonStyle(.plain)
                .instantTooltip("返回主面板", placement: .bottomLeading)
                .accessibilityLabel("返回主面板")

                Text("设置")
                    .font(.system(size: 14.5, weight: .semibold))

                Spacer()

                Text("v\(UpdateService.currentVersion)")
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(Color.primary.opacity(0.06)))
            }
            .frame(height: 32)
            .zIndex(50)

            VStack(spacing: 0) {
                // 1. 顶部一键总开关：免重启无感切号 + 自动安全接力（开启即生效，首次接入会提前弹窗确认重启一次）
                seamlessHotSwitchSection
                rowDivider
                // 2. 每日定时自动唤醒
                dailyWakeUpSection
                rowDivider
                // 3. 一键换肤与明暗外观
                appearanceSkinSection
                rowDivider
                // 4. 登录时自动启动
                nativeSettingRow(
                    icon: "power",
                    title: "登录时自动启动",
                    subtitle: "常驻于系统菜单栏",
                    isOn: Binding(get: { model.loginItemEnabled }, set: { model.setLoginItem($0) })
                )
                rowDivider
                // 4. 软件更新
                updateActionRow
                rowDivider
                // 5. 折叠抽屉：更多设置（其余低频选项默认收起，保持界面极简）
                Button(action: {
                    withAnimation(.easeOut(duration: 0.16)) {
                        showMoreSettings.toggle()
                    }
                }) {
                    HStack(spacing: 10) {
                        Image(systemName: "slider.horizontal.3")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.secondary)
                            .frame(width: 24, height: 24)
                            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.primary.opacity(0.06)))
                        VStack(alignment: .leading, spacing: 1) {
                            Text("更多设置与提醒")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(.primary)
                            Text("CLI、通知提醒、⌘⇧C 快捷键与重启偏好")
                                .font(.system(size: 10))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 6)
                        Image(systemName: showMoreSettings ? "chevron.up" : "chevron.down")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.tertiary)
                    }
                    .frame(height: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                if showMoreSettings {
                    rowDivider
                    nativeSettingRow(
                        icon: "bell.badge",
                        title: "Tibo 全员重置提醒",
                        subtitle: "预告与生效时发送系统通知",
                        isOn: Binding(get: { model.tiboRemindersEnabled }, set: { model.setTiboReminders($0) })
                    )
                    rowDivider
                    nativeSettingRow(
                        icon: "exclamationmark.triangle",
                        title: "低额度切号提醒",
                        subtitle: "剩余 ≤10% 时通知并推荐备用账号",
                        isOn: Binding(get: { model.lowQuotaAlertsEnabled }, set: { model.setLowQuotaAlerts($0) })
                    )
                    rowDivider
                    nativeSettingRow(
                        icon: "command",
                        title: "全局快捷键 ⌘⇧C",
                        subtitle: "任意界面快速呼出或收起面板",
                        isOn: Binding(get: { model.globalHotkeyEnabled }, set: { model.setGlobalHotkey($0) })
                    )
                    rowDivider
                    nativeSettingRow(
                        icon: "arrow.triangle.2.circlepath",
                        title: "普通模式切号后自动重启",
                        subtitle: "仅在未开启无感切号时生效",
                        isOn: Binding(get: { model.autoRestart }, set: { model.setAutoRestart($0) })
                    )
                    rowDivider
                    cliStatusRow
                    rowDivider
                    nativeSettingRow(
                        icon: "arrow.down.circle",
                        title: "自动检查更新",
                        subtitle: "启动时静默检查新版本",
                        isOn: Binding(get: { model.autoCheckUpdates }, set: { model.setAutoCheckUpdates($0) })
                    )
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 4)
            .surfaceCard(cornerRadius: 14)

            HStack(spacing: 5) {
                Image(systemName: "lock.fill")
                    .font(.system(size: 9))
                Text("令牌仅存本机 ·")
                    .font(.system(size: 10))
                Button(action: { model.openExternalURL("https://lumofyi.com") }) {
                    HStack(spacing: 2.5) {
                        Text("简光")
                            .foregroundStyle(.secondary)
                        Text("lumofyi.com")
                            .foregroundStyle(brandBlue)
                        Text("出品")
                            .foregroundStyle(.secondary)
                    }
                    .font(.system(size: 10, weight: .medium))
                }
                .buttonStyle(.plain)
                .help("访问简光导航（lumofyi.com）")
                Text("·")
                    .font(.system(size: 10))
                Button("GitHub 开源") {
                    model.openExternalURL("https://github.com/lumofyi/lumo-codex-deck")
                }
                .buttonStyle(.plain)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(brandBlue)
                .help("打开开源仓库 github.com/lumofyi/lumo-codex-deck")
            }
            .foregroundStyle(.tertiary)
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(.top, 2)
        }
        .padding(14)
        .frame(width: panelWidth, alignment: .top)
        .background(heightReader)
    }

    private var appearanceSkinSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Image(systemName: "paintpalette.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(brandBlue)
                    .frame(width: 24, height: 24)
                    .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(brandBlue.opacity(0.14)))
                VStack(alignment: .leading, spacing: 1) {
                    Text("一键换肤")
                        .font(.system(size: 12, weight: .medium))
                    Text("\(model.activeSkin.name) · \(model.activeSkin.subtitle)")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                HStack(spacing: 2) {
                    ForEach(AppAppearanceMode.allCases) { mode in
                        let sel = model.appearanceMode == mode
                        Button(action: { model.setAppearanceMode(mode) }) {
                            Image(systemName: mode.icon)
                                .font(.system(size: 9.5, weight: sel ? .semibold : .regular))
                                .foregroundStyle(sel ? Color.primary : Color.secondary)
                                .frame(width: 22, height: 20)
                                .background(
                                    Capsule().fill(sel
                                        ? (colorScheme == .dark ? Color.white.opacity(0.18) : Color.white.opacity(0.95))
                                        : Color.clear)
                                )
                        }
                        .buttonStyle(.plain)
                        .help("外观模式：\(mode.title)")
                    }
                }
                .padding(2)
                .background(Capsule().fill(Color.primary.opacity(0.06)))
            }
            .padding(.top, 8)

            HStack(spacing: 8) {
                ForEach(model.allInstalledSkins.prefix(7)) { skin in
                    let sel = model.activeSkin.id == skin.id
                    Button(action: {
                        withAnimation(.easeOut(duration: 0.16)) {
                            model.selectSkin(skin)
                        }
                    }) {
                        ZStack {
                            Circle()
                                .fill(skin.swatchGradient)
                                .frame(width: 24, height: 24)
                                .overlay(
                                    Circle()
                                        .strokeBorder(Color.white.opacity(sel ? 0.9 : 0.25), lineWidth: sel ? 2 : 0.8)
                                )
                                .shadow(color: skin.accentColor.opacity(sel ? 0.45 : 0.12), radius: sel ? 4 : 1.5, y: 1)
                            if sel {
                                Image(systemName: "checkmark")
                                    .font(.system(size: 10, weight: .bold))
                                    .foregroundStyle(.white)
                            }
                        }
                        .frame(width: 28, height: 28)
                        .overlay(
                            Circle()
                                .strokeBorder(sel ? skin.accentColor : Color.clear, lineWidth: 1.5)
                        )
                    }
                    .buttonStyle(.plain)
                    .help("\(skin.name) · \(skin.subtitle)")
                }
                Spacer(minLength: 0)
            }
            .padding(.leading, 34)
            .padding(.bottom, 8)
        }
    }

    private var seamlessHotSwitchSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            nativeSettingRow(
                icon: "bolt.horizontal.circle",
                title: "免重启无感切号",
                subtitle: model.isSeamlessHotSwitchActive
                    ? model.autoRelayStrategy.shortHint
                    : "首次开启将重启一次 Codex，之后零重启并自动调度",
                isOn: Binding(get: { model.seamlessModeEnabled }, set: { model.setSeamlessModeEnabled($0) })
            )

            if model.seamlessModeEnabled {
                VStack(alignment: .leading, spacing: 6) {
                    // 智能调度策略（零阈值，用完即切）
                    HStack(spacing: 4) {
                        Text("调度策略")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(.secondary)
                            .fixedSize()
                        Spacer(minLength: 4)
                        ForEach(AutoRelayStrategy.allCases, id: \.self) { strat in
                            let selected = model.autoRelayStrategy == strat
                            Button(action: { model.setAutoRelayStrategy(strat) }) {
                                Text(strat.title)
                                    .font(.system(size: 9.5, weight: selected ? .semibold : .regular))
                                    .lineLimit(1)
                                    .fixedSize()
                                    .foregroundStyle(selected ? Color.white : Color.primary.opacity(0.8))
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2.5)
                                    .background(Capsule().fill(selected ? Color.green : Color.primary.opacity(0.06)))
                            }
                            .buttonStyle(.plain)
                            .help(strat.shortHint)
                        }
                    }

                    HStack(spacing: 6) {
                        Circle()
                            .fill(model.isSeamlessHotSwitchActive ? Color.green : tiboAmber)
                            .frame(width: 5.5, height: 5.5)
                        Text(model.autoRelayStatusText
                             ?? (model.isSeamlessHotSwitchActive
                                 ? "已接入 127.0.0.1:\(model.seamlessEngine.port) · 防风控限频守护中"
                                 : "未连接桌面端 · 点击右侧接入（会重启一次 Codex）"))
                            .font(.system(size: 9.5, weight: .medium))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        if !model.isSeamlessHotSwitchActive {
                            Button("立即接入") {
                                model.setSeamlessModeEnabled(true)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                        }
                    }
                }
                .padding(.leading, 34)
                .padding(.bottom, 7)
            }
        }
    }

    private var dailyWakeUpSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            nativeSettingRow(
                icon: "alarm",
                title: "每日定时自动唤醒",
                subtitle: model.dailyWakeUpEnabled
                    ? "每天 \(model.dailyWakeUpTimeFormatted) · 下次 \(model.nextWakeUpLabel)"
                    : "定时提前启动 5h 刷新倒计时并通知提醒",
                isOn: Binding(get: { model.dailyWakeUpEnabled }, set: { model.setDailyWakeUpEnabled($0) })
            )

            if model.dailyWakeUpEnabled {
                VStack(alignment: .leading, spacing: 7) {
                    // 快捷时间预设 + 自定义时间选择菜单（单行严格不换行）
                    HStack(spacing: 4) {
                        Text("唤醒时间")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(.secondary)
                            .fixedSize()
                        Spacer(minLength: 4)
                        let presets: [(id: String, h: Int, m: Int)] = [
                            ("07:00", 7, 0), ("08:00", 8, 0), ("09:00", 9, 0)
                        ]
                        ForEach(presets, id: \.id) { preset in
                            let isSelected = model.dailyWakeUpHour == preset.h && model.dailyWakeUpMinute == preset.m
                            Button(action: { model.setDailyWakeUpTime(hour: preset.h, minute: preset.m) }) {
                                Text(preset.id)
                                    .font(.system(size: 9.5, weight: isSelected ? .semibold : .regular, design: .rounded))
                                    .monospacedDigit()
                                    .lineLimit(1)
                                    .fixedSize()
                                    .foregroundStyle(isSelected ? Color.white : Color.primary.opacity(0.8))
                                    .padding(.horizontal, 6.5)
                                    .padding(.vertical, 2.5)
                                    .background(Capsule().fill(isSelected ? tiboAmber : Color.primary.opacity(0.06)))
                            }
                            .buttonStyle(.plain)
                        }
                        // 自定义时间微调菜单（覆盖 00:00 - 23:30 每 30 分钟；截图模式下使用普通文本胶囊）
                        if snapshotMode {
                            HStack(spacing: 2.5) {
                                Text(model.dailyWakeUpTimeFormatted)
                                    .font(.system(size: 9.5, weight: .semibold, design: .rounded))
                                    .monospacedDigit()
                                    .lineLimit(1)
                                    .fixedSize()
                                Image(systemName: "chevron.up.chevron.down")
                                    .font(.system(size: 7.5, weight: .semibold))
                            }
                            .foregroundStyle(.primary.opacity(0.85))
                            .padding(.horizontal, 6.5)
                            .padding(.vertical, 2.5)
                            .background(Capsule().fill(Color.primary.opacity(0.07)))
                            .fixedSize()
                        } else {
                            Menu {
                                ForEach(0..<24, id: \.self) { hour in
                                    ForEach([0, 30], id: \.self) { minute in
                                        let tLabel = String(format: "%02d:%02d", hour, minute)
                                        Button(action: { model.setDailyWakeUpTime(hour: hour, minute: minute) }) {
                                            if model.dailyWakeUpHour == hour && model.dailyWakeUpMinute == minute {
                                                Text("✓ \(tLabel)")
                                            } else {
                                                Text(tLabel)
                                            }
                                        }
                                    }
                                }
                            } label: {
                                HStack(spacing: 2.5) {
                                    Text(model.dailyWakeUpTimeFormatted)
                                        .font(.system(size: 9.5, weight: .semibold, design: .rounded))
                                        .monospacedDigit()
                                        .lineLimit(1)
                                        .fixedSize()
                                    Image(systemName: "chevron.up.chevron.down")
                                        .font(.system(size: 7.5, weight: .semibold))
                                }
                                .foregroundStyle(.primary.opacity(0.85))
                                .padding(.horizontal, 6.5)
                                .padding(.vertical, 2.5)
                                .background(Capsule().fill(Color.primary.opacity(0.07)))
                            }
                            .menuStyle(.borderlessButton)
                            .fixedSize()
                        }
                    }

                    // 目标范围 + 立即测试唤醒按钮
                    HStack(spacing: 6) {
                        HStack(spacing: 2) {
                            ForEach(WakeUpTargetScope.allCases, id: \.self) { scope in
                                let selected = model.dailyWakeUpScope == scope
                                Button(action: { model.setDailyWakeUpScope(scope) }) {
                                    Text(scope.shortLabel)
                                        .font(.system(size: 9.5, weight: selected ? .semibold : .regular))
                                        .foregroundStyle(selected ? .primary : .secondary)
                                        .padding(.horizontal, 6)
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

                        Spacer(minLength: 4)

                        Button(action: { model.triggerWakeUpNow() }) {
                            HStack(spacing: 3.5) {
                                if model.isWakingUp {
                                    ProgressView()
                                        .controlSize(.mini)
                                        .scaleEffect(0.6)
                                        .frame(width: 9, height: 9)
                                } else {
                                    Image(systemName: "bolt.fill")
                                        .font(.system(size: 8.5, weight: .bold))
                                }
                                Text(model.isWakingUp ? "唤醒中…" : "立即唤醒")
                                    .font(.system(size: 10, weight: .semibold))
                            }
                            .foregroundStyle(tiboAmber)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3.5)
                            .background(Capsule().fill(tiboAmber.opacity(0.12)))
                        }
                        .buttonStyle(.plain)
                        .disabled(model.isWakingUp || model.accounts.isEmpty)
                    }

                    if let status = model.dailyWakeUpLastStatus, !status.isEmpty {
                        Text("最近记录：\(status)")
                            .font(.system(size: 9.5))
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                    }
                }
                .padding(.leading, 34)
                .padding(.bottom, 8)
            }
        }
    }

    private var cliStatusRow: some View {
        HStack(spacing: 10) {
            Image(systemName: "terminal")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(model.cliInfo.isInstalled ? .green : .secondary)
                .frame(width: 24, height: 24)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill((model.cliInfo.isInstalled ? Color.green : Color.primary).opacity(0.08))
                )
            VStack(alignment: .leading, spacing: 1) {
                Text("Codex CLI")
                    .font(.system(size: 12, weight: .medium))
                Text(model.cliInfo.statusSummary)
                    .font(.system(size: 10, weight: .regular))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 6)
            Button(model.cliInfo.isInstalled ? "打开终端" : "安装指引") {
                model.openCodexCLI()
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .frame(height: 44)
    }

    private var updateActionRow: some View {
        HStack(spacing: 10) {
            Image(systemName: model.availableUpdateVersion != nil ? "sparkles" : "arrow.clockwise.circle")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(model.availableUpdateVersion != nil ? brandBlue : .secondary)
                .frame(width: 24, height: 24)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill((model.availableUpdateVersion != nil ? brandBlue : Color.primary).opacity(0.07))
                )

            VStack(alignment: .leading, spacing: 1) {
                Text(model.readyUpdateVersion != nil
                     ? "v\(model.readyUpdateVersion!) 已下载就绪"
                     : (model.availableUpdateVersion != nil ? "发现新版本 v\(model.availableUpdateVersion!)" : "软件更新"))
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle((model.readyUpdateVersion != nil || model.availableUpdateVersion != nil) ? brandBlue : .primary)
                Text(model.updateStatusText ?? "当前版本 v\(UpdateService.currentVersion)")
                    .font(.system(size: 10, weight: .regular))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 6)

            if model.isCheckingUpdate || model.isDownloadingUpdate || model.isInstallingUpdate {
                HStack(spacing: 5) {
                    ProgressView()
                        .controlSize(.small)
                        .scaleEffect(0.75)
                    Text(model.isInstallingUpdate ? "更新中" : (model.isDownloadingUpdate ? "下载中" : "检查中"))
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 8)
                .frame(height: 26)
            } else if model.readyUpdateVersion != nil {
                Button("重启更新") {
                    model.installReadyUpdateIfAvailable()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .tint(brandBlue)
            } else if model.availableUpdateVersion != nil {
                Button("立即更新") {
                    model.checkForUpdates(userInitiated: true)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .tint(brandBlue)
            } else {
                Button("检查更新") {
                    model.checkForUpdates(userInitiated: true)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
        .frame(height: 44)
    }

    private var rowDivider: some View {
        Divider()
            .overlay(Color.primary.opacity(0.06))
            .padding(.leading, 34)
    }

    private func nativeSettingRow(icon: String, title: String, subtitle: String, isOn: Binding<Bool>) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 24, height: 24)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.primary.opacity(0.06)))
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.system(size: 12, weight: .medium))
                Text(subtitle)
                    .font(.system(size: 10, weight: .regular))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 6)
            Toggle("", isOn: isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.mini)
                .accessibilityLabel(Text(title))
        }
        .frame(height: 44)
    }
}

// MARK: - Button Style

struct RefreshGlassButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.96 : 1.0)
            .opacity(configuration.isPressed ? 0.82 : 1.0)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

// MARK: - Account card

struct AccountCardView: View {
    let account: AccountInfo
    @ObservedObject var model: AppModel
    var classicPanel = false
    private var recovery: String? {
        guard classicPanel, !isVisuallyActive, !isPendingRestartAuthAccount, !invalid,
              account.resetCredits == 0, model.preferredAccountKey != account.uniqueID else { return nil }
        let exhausted = [(account.fiveHourRemaining, account.fiveHourResetsAt),
                         (account.weeklyRemaining, account.weeklyResetsAt)].filter { $0.0 == 0 }
        let dates = exhausted.compactMap { $0.1 }
        guard dates.count == exhausted.count, let last = dates.max(), last > model.now.timeIntervalSince1970 else { return nil }
        return AppFormat.resetText(last, now: model.now)?.replacingOccurrences(of: "重置", with: "恢复")
    }
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.lumoSnapshotMode) private var snapshotMode

    private var hovering: Bool { model.hoveredAccountKey == account.uniqueID }
    private var accent: AccountAccent { AccountAccent.forAccount(account) }
    private var switching: Bool { model.isSwitching && model.switchingTarget == account.switchKey }
    private var invalid: Bool { account.needsRelogin }

    private var isLiveDesktopRunningAccount: Bool {
        model.isDesktopAuthDesynced && model.liveDesktopAccount?.uniqueID == account.uniqueID
    }
    private var isPendingRestartAuthAccount: Bool {
        model.isDesktopAuthDesynced && account.active
    }
    private var isVisuallyActive: Bool {
        model.isDesktopAuthDesynced ? isLiveDesktopRunningAccount : account.active
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            topRow
            if recovery == nil {
                VStack(spacing: 6) {
                    if account.hasFiveHourWindow || !account.hasWeeklyWindow {
                        usageRow(label: "5 小时", remaining: account.fiveHourRemaining, resetsAt: account.fiveHourResetsAt)
                    }
                    if account.hasWeeklyWindow {
                        usageRow(label: "周额度", remaining: account.weeklyRemaining, resetsAt: account.weeklyResetsAt)
                    }
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, recovery == nil ? 12 : 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .surfaceCard(
            cornerRadius: classicPanel ? 12 : 14,
            highlighted: (isVisuallyActive && !classicPanel) || isPendingRestartAuthAccount || hovering || invalid,
            tint: invalid ? .red : (isVisuallyActive && !classicPanel ? Color.green : (isPendingRestartAuthAccount ? Color(red: 0.92, green: 0.58, blue: 0.12) : nil))
        )
        .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .onTapGesture {
            if isLiveDesktopRunningAccount {
                model.syncAuthToLiveDesktopAccount()
            } else {
                model.switchAccount(account)
            }
        }
        .contextMenu {
            accountMenuItems
        }
        .allowsHitTesting(!model.isSwitching)
        .help(invalid
            ? "登录已失效，点按重新登录 \(account.displayName)"
            : (isPendingRestartAuthAccount
                ? "本地凭据已指向 \(account.displayName)，重启桌面端即可生效（右键可管理）"
                : (isLiveDesktopRunningAccount
                    ? "桌面端实际正在使用 \(account.displayName)，点按可静默对齐本地凭据（右键可管理）"
                    : (account.active
                        ? "当前正在使用 \(account.displayName)（右键可管理）"
                        : "点按切换到 \(account.displayName)（右键可管理）"))))
        .onHover { inside in
            let interactive = !account.active || account.needsRelogin
            model.setHover(account.uniqueID, inside: inside && interactive && !model.isSwitching)
        }
        .animation(.easeOut(duration: 0.14), value: hovering)
    }

    @ViewBuilder
    private var accountMenuItems: some View {
        let isPreferred = model.preferredAccountKey == account.uniqueID
        Button(isPreferred ? "取消优先消耗" : "★ 设为优先消耗") {
            model.togglePreferredAccount(account)
        }
        Button("重命名备注…") {
            model.promptRenameAccount(account)
        }
        if account.resetCredits > 0 {
            Button("使用重置卡回满（剩余 \(account.resetCredits) 张）") {
                model.promptRedeemResetCredit(account)
            }
        }
        Button("重新登录此账号") {
            model.beginRelogin(account)
        }
        Divider()
        Button("移除账号", role: .destructive) {
            model.promptRemoveAccount(account)
        }
    }

    private var topRow: some View {
        HStack(spacing: 9) {
            if !classicPanel {
                ZStack {
                    Circle()
                        .fill(isVisuallyActive ? Color.green.opacity(0.16) : Color.primary.opacity(0.065))
                    Text("\(account.number)")
                        .font(.system(size: 13, weight: .bold, design: .rounded))
                        .foregroundStyle(isVisuallyActive ? Color.green : Color.primary.opacity(0.75))
                }
                .frame(width: 28, height: 28)
            } else {
                if recovery != nil {
                    Circle().fill(CodexPalette.crimson(colorScheme)).frame(width: 6, height: 6)
                }
            }

            VStack(alignment: .leading, spacing: 1.5) {
                HStack(spacing: 5) {
                    Text(account.displayName).help(account.email)
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                    if !classicPanel {
                        Text(account.planDisplay)
                            .font(.system(size: 9, weight: .semibold))
                            .lineLimit(1)
                            .fixedSize()
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background(Capsule().fill(Color.primary.opacity(0.06)))
                    } else {
                        Text(account.planDisplay)
                            .font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary).lineLimit(1)
                    }
                    if model.preferredAccountKey == account.uniqueID {
                        Text("★ 优先")
                            .font(.system(size: 9, weight: .semibold))
                            .lineLimit(1)
                            .fixedSize()
                            .foregroundStyle(Color(red: 0.90, green: 0.54, blue: 0.10))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background(Capsule().fill(Color.orange.opacity(0.14)))
                    }
                    if account.resetCredits > 0 {
                        Button(action: { model.promptRedeemResetCredit(account) }) {
                            HStack(spacing: 2) {
                                Image(systemName: "bolt.circle.fill")
                                    .font(.system(size: 8.5))
                                Text("重置卡×\(account.resetCredits)")
                                    .font(.system(size: 9, weight: .semibold))
                                    .lineLimit(1)
                                    .fixedSize()
                            }
                            .foregroundStyle(Color(red: 0.90, green: 0.54, blue: 0.10))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background(Capsule().fill(Color.orange.opacity(0.14)))
                        }
                        .buttonStyle(.plain)
                        .fixedSize()
                        .help("点击使用重置卡立即回满额度")
                    }
                }
                if !classicPanel || invalid {
                    Text(account.email)
                        .font(.system(size: 10.5, weight: .regular))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                if invalid {
                    Text("登录已失效 · 点按重新登录")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.red)
                }
            }

            Spacer(minLength: 4)

            HStack(spacing: 4) {
                if let recovery {
                    Text(recovery).font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(CodexPalette.crimson(colorScheme)).fixedSize()
                }
                trailingBadge
                if snapshotMode {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 20, height: 22)
                } else {
                    Menu {
                        accountMenuItems
                    } label: {
                        Image(systemName: "ellipsis")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 20, height: 22)
                            .contentShape(Rectangle())
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .help("管理此账号（重命名 / 重登 / 移除）")
                }
            }
        }
    }

    @ViewBuilder
    private var trailingBadge: some View {
        if switching {
            HStack(spacing: 4) {
                ProgressView()
                    .controlSize(.mini)
                    .scaleEffect(0.58)
                Text("切换中")
                    .font(.system(size: 10.5, weight: .medium))
            }
            .foregroundStyle(.orange)
            .padding(.horizontal, 8)
            .padding(.vertical, 3.5)
            .background(Capsule().fill(Color.orange.opacity(0.12)))
        } else if invalid {
            Text("重登")
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(.red)
                .padding(.horizontal, 9)
                .padding(.vertical, 3.5)
                .background(Capsule().fill(Color.red.opacity(hovering ? 0.20 : 0.12)))
        } else if isLiveDesktopRunningAccount {
            HStack(spacing: 4.5) {
                PulsingDot(color: .green)
                Text("桌面运行中")
                    .font(.system(size: 10.5, weight: .semibold))
                    .lineLimit(1)
                    .fixedSize()
            }
            .foregroundStyle(.green)
            .padding(.horizontal, 8)
            .padding(.vertical, 3.5)
            .background(Capsule().fill(Color.green.opacity(0.12)))
            .help("Codex 桌面端实际正在使用此账号；点击可将本地凭据同步对齐回此账号")
        } else if isPendingRestartAuthAccount {
            Text("待重启生效")
                .font(.system(size: 10, weight: .semibold))
                .lineLimit(1)
                .fixedSize()
                .foregroundStyle(Color(red: 0.90, green: 0.54, blue: 0.10))
                .padding(.horizontal, 7.5)
                .padding(.vertical, 3.5)
                .background(Capsule().fill(Color.orange.opacity(0.13)))
                .help("本地 auth.json 指向此账号，但当前运行的 Codex 桌面端尚未重启生效")
        } else if classicPanel && account.active {
            HStack(spacing: 5) {
                Circle().fill(CodexPalette.emerald(colorScheme)).frame(width: 6, height: 6)
                Text("当前").font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Color(lumoHex: colorScheme == .dark ? "72E09D" : "006B2A") ?? .green)
            }
        } else if account.active {
            HStack(spacing: 4.5) {
                PulsingDot(color: .green)
                Text(model.usageMode == .cli ? "CLI 当前" : (model.isChatGPTRunning ? "使用中" : "当前"))
                    .font(.system(size: 10.5, weight: .semibold))
            }
            .foregroundStyle(.green)
            .padding(.horizontal, 8)
            .padding(.vertical, 3.5)
            .background(Capsule().fill(Color.green.opacity(0.12)))
        } else {
            Text("切换")
                .font(.system(size: classicPanel ? 11 : 10.5, weight: .medium))
                .foregroundStyle(hovering ? .primary : .secondary)
                .padding(.horizontal, classicPanel ? 2 : 10)
                .padding(.vertical, 3.5)
                .background(Capsule().fill(Color.primary.opacity(classicPanel ? 0 : (hovering ? 0.12 : 0.06))))
        }
    }

    @ViewBuilder
    private func usageRow(label: String, remaining: Int?, resetsAt: TimeInterval?) -> some View {
        let color = usageColor(remaining)
        let reset = remaining == nil ? "—" : (AppFormat.resetText(resetsAt) ?? "—")
        if !classicPanel {
            HStack(spacing: 7) {
                Text(label)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 36, alignment: .leading)

                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.primary.opacity(colorScheme == .dark ? 0.13 : 0.09))
                        if let remaining, remaining > 0 {
                            Capsule()
                                .fill(color)
                                .frame(width: max(4, geo.size.width * CGFloat(min(100, remaining)) / 100.0))
                        }
                    }
                    .frame(height: 5)
                    .frame(maxHeight: .infinity, alignment: .center)
                }
                .frame(minWidth: 52, maxWidth: .infinity)
                .frame(height: 7)

                Text(remaining.map { "\($0)%" } ?? "--")
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(remaining == nil ? Color.secondary : color)
                    .frame(width: 34, alignment: .trailing)
                    .layoutPriority(2)

                Text(reset)
                    .font(.system(size: 10, weight: .regular))
                    .monospacedDigit()
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                    .frame(minWidth: 88, alignment: .trailing)
                    .layoutPriority(1)
            }
            .frame(height: 16)
        } else {
            PanelQuotaRow(label: label, remaining: remaining, reset: reset)
        }
    }

    private func usageColor(_ remaining: Int?) -> Color {
        guard let remaining else { return .secondary }
        if remaining <= 10 { return .red }
        if remaining <= 25 { return .orange }
        return account.active ? .green : accent.strong
    }
}

// MARK: - Quota trend area chart (Apple Battery style)

struct QuotaTrendChartView: View {
    let series: QuotaTrendSeries
    @Binding var hoveredPoint: QuotaChartPoint?
    let lineColor: Color
    let resetColor: Color
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(spacing: 4) {
            GeometryReader { geo in
                let labelWidth: CGFloat = 24
                let plotW = max(10, geo.size.width - labelWidth - 4)
                let plotH = max(10, geo.size.height - 6)
                let topPad: CGFloat = 4
                let span = max(1, series.endAt - series.startAt)

                let xFor: (TimeInterval) -> CGFloat = { ts in
                    let frac = max(0, min(1, (ts - series.startAt) / span))
                    return CGFloat(frac) * plotW
                }
                let yFor: (Int) -> CGFloat = { rem in
                    let frac = max(0, min(1, CGFloat(rem) / 100.0))
                    return topPad + (1.0 - frac) * plotH
                }

                ZStack(alignment: .topLeading) {
                    // 水平虚线网格（100% / 50% / 0%）与右侧刻度
                    ForEach([100, 50, 0], id: \.self) { level in
                        let y = yFor(level)
                        Path { p in
                            p.move(to: CGPoint(x: 0, y: y))
                            p.addLine(to: CGPoint(x: plotW, y: y))
                        }
                        .stroke(
                            Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.075),
                            style: StrokeStyle(lineWidth: 0.6, dash: level == 0 ? [] : [2.5, 2.5])
                        )

                        Text("\(level)%")
                            .font(.system(size: 8, weight: .regular))
                            .monospacedDigit()
                            .foregroundStyle(.tertiary)
                            .frame(width: labelWidth, alignment: .trailing)
                            .position(x: plotW + 4 + labelWidth / 2, y: y)
                    }

                    // 重置回满节点垂直指示线（置于曲线下方，与垂直拉满折线对齐）
                    ForEach(series.resets) { jump in
                        let rx = xFor(jump.timestamp)
                        Path { p in
                            p.move(to: CGPoint(x: rx, y: yFor(100)))
                            p.addLine(to: CGPoint(x: rx, y: yFor(0)))
                        }
                        .stroke(lineColor.opacity(0.32), style: StrokeStyle(lineWidth: 0.9, dash: [2, 2]))
                    }

                    // 面积填充与折线（重置回满与静默跳变采用“先水平保持、再垂直拉满”直角阶跃，杜绝虚假斜坡）
                    if series.points.count >= 2 {
                        let polylineCoords: [CGPoint] = {
                            var coords: [CGPoint] = []
                            coords.reserveCapacity(series.points.count * 2)
                            for (i, pt) in series.points.enumerated() {
                                let cur = CGPoint(x: xFor(pt.timestamp), y: yFor(pt.remaining))
                                if i > 0 {
                                    let prev = series.points[i - 1]
                                    if series.shouldStepBefore(from: prev, to: pt) {
                                        coords.append(CGPoint(x: cur.x, y: yFor(prev.remaining)))
                                    }
                                }
                                coords.append(cur)
                            }
                            return coords
                        }()

                        Path { path in
                            if let first = polylineCoords.first, let last = polylineCoords.last {
                                path.move(to: CGPoint(x: first.x, y: yFor(0)))
                                for p in polylineCoords {
                                    path.addLine(to: p)
                                }
                                path.addLine(to: CGPoint(x: last.x, y: yFor(0)))
                                path.closeSubpath()
                            }
                        }
                        .fill(
                            LinearGradient(
                                colors: [
                                    lineColor.opacity(colorScheme == .dark ? 0.28 : 0.22),
                                    lineColor.opacity(0.02)
                                ],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )

                        Path { path in
                            for (i, p) in polylineCoords.enumerated() {
                                if i == 0 { path.move(to: p) } else { path.addLine(to: p) }
                            }
                        }
                        .stroke(lineColor, style: StrokeStyle(lineWidth: 1.75, lineCap: .round, lineJoin: .round))
                    } else if let only = series.points.first {
                        Circle()
                            .fill(lineColor)
                            .frame(width: 5, height: 5)
                            .position(x: xFor(only.timestamp), y: yFor(only.remaining))
                    }

                    // 重置回满节点顶峰圆点（置于曲线之上）
                    ForEach(series.resets) { jump in
                        let rx = xFor(jump.timestamp)
                        Circle()
                            .fill(lineColor)
                            .frame(width: 5.5, height: 5.5)
                            .overlay(Circle().strokeBorder(Color.white.opacity(0.9), lineWidth: 1))
                            .position(x: rx, y: yFor(jump.toRemaining))
                    }

                    // 最低点标记
                    if let minPt = series.minPoint {
                        let mx = xFor(minPt.timestamp)
                        let my = yFor(minPt.remaining)
                        let minTint: Color = minPt.remaining <= 15 ? .red : resetColor
                        Circle()
                            .fill(minTint)
                            .frame(width: 5.5, height: 5.5)
                            .overlay(Circle().strokeBorder(Color.white.opacity(0.9), lineWidth: 1))
                            .position(x: mx, y: my)
                    }

                    // 交互式鼠标游标
                    if let active = hoveredPoint {
                        let hx = xFor(active.timestamp)
                        let hy = yFor(active.remaining)
                        Path { p in
                            p.move(to: CGPoint(x: hx, y: topPad))
                            p.addLine(to: CGPoint(x: hx, y: topPad + plotH))
                        }
                        .stroke(Color.primary.opacity(0.28), lineWidth: 0.9)

                        Circle()
                            .fill(active.remaining <= 15 ? Color.red : lineColor)
                            .frame(width: 7, height: 7)
                            .overlay(Circle().strokeBorder(Color.white, lineWidth: 1.5))
                            .position(x: hx, y: hy)
                    }

                    // 透明交互层（macOS 13+ 兼容 onContinuousHover）
                    Color.clear
                        .contentShape(Rectangle())
                        .onContinuousHover { phase in
                            switch phase {
                            case .active(let loc):
                                guard !series.points.isEmpty else { return }
                                let clampedX = max(0, min(plotW, loc.x))
                                let targetTs = series.startAt + Double(clampedX / plotW) * span
                                let snapTolerance = Double(10.0 / plotW) * span
                                let nearest = series.nearestPoint(for: targetTs, snapTolerance: snapTolerance)
                                if hoveredPoint != nearest {
                                    hoveredPoint = nearest
                                }
                            case .ended:
                                hoveredPoint = nil
                            }
                        }
                }
            }

            // X 轴 3 个简洁时间刻度
            HStack {
                Text(axisLabel(series.startAt))
                Spacer()
                Text(axisLabel((series.startAt + series.endAt) / 2))
                Spacer()
                Text(series.range == .hours24 ? "现在" : "今天")
            }
            .font(.system(size: 8.5, weight: .regular))
            .monospacedDigit()
            .foregroundStyle(.tertiary)
            .padding(.trailing, 28)
        }
    }

    private func axisLabel(_ ts: TimeInterval) -> String {
        let d = Date(timeIntervalSince1970: ts)
        if series.range == .hours24 {
            return AppFormat.time(d)
        }
        return TokenStatsService.shortDayLabel(for: TokenStatsService.dayKey(for: d))
    }
}

// MARK: - Pulsing live dot

struct PulsingDot: View {
    let color: Color
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if reduceMotion {
            Circle()
                .fill(color)
                .frame(width: 5.5, height: 5.5)
                .frame(width: 9, height: 9)
                .allowsHitTesting(false)
        } else {
            TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { context in
                let phase = (sin(context.date.timeIntervalSinceReferenceDate * 3.8) + 1.0) / 2.0
                ZStack {
                    Circle()
                        .fill(color.opacity(0.32 * (1.0 - phase)))
                        .frame(width: 5.5, height: 5.5)
                        .scaleEffect(1.0 + 0.9 * phase)
                    Circle()
                        .fill(color)
                        .frame(width: 5.5, height: 5.5)
                }
                .frame(width: 9, height: 9)
            }
            .allowsHitTesting(false)
        }
    }
}

// MARK: - Pill button (used by LoginFlowView)

struct PillButtonStyle: ButtonStyle {
    let tint: Color
    let emphasized: Bool
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 11.5, weight: .semibold))
            .foregroundStyle(emphasized ? Color.white : tint)
            .padding(.horizontal, 11)
            .padding(.vertical, 6)
            .background(
                Capsule().fill(emphasized
                    ? tint.opacity(configuration.isPressed ? 0.75 : 0.92)
                    : tint.opacity(configuration.isPressed ? 0.16 : 0.08))
            )
            .overlay(
                Capsule().strokeBorder(emphasized ? Color.white.opacity(0.18) : tint.opacity(0.14), lineWidth: 0.7)
            )
            .opacity(isEnabled ? 1.0 : 0.5)
    }
}

// MARK: - 菜单栏经典皮肤

private struct PanelToolIcon: ViewModifier {
    let classic: Bool
    @State private var hovered = false

    func body(content: Content) -> some View {
        if classic {
            content.contentShape(Rectangle())
                .background(Color.primary.opacity(hovered ? 0.07 : 0), in: RoundedRectangle(cornerRadius: 8))
                .onHover { hovered = $0 }
        } else {
            content.appleGlassCircle()
        }
    }
}

private struct PanelRefreshStyle: ViewModifier {
    let classic: Bool
    let tint: Color
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        if classic {
            content.overlay(Capsule().strokeBorder(CodexPalette.border(scheme)))
        } else {
            content.appleGlassCapsule(tint: tint, interactive: true)
        }
    }
}

private enum PanelCountdown {
    static func label(_ date: Date, now: Date) -> String {
        let seconds = Int(date.timeIntervalSince(now))
        guard seconds > 0 else { return "等待生效" }
        if seconds >= 86400 { return String(format: "T-%dd %02dh", seconds / 86400, seconds / 3600 % 24) }
        return String(format: "T-%02dh %02dm", seconds / 3600, seconds / 60 % 60)
    }
}

private struct PanelQuotaRow: View {
    let label: String
    let remaining: Int?
    let reset: String
    @Environment(\.colorScheme) private var scheme

    private var tint: Color {
        guard let remaining else { return .secondary }
        if remaining <= 10 { return CodexPalette.crimson(scheme) }
        if remaining <= 25 { return .orange }
        return remaining == 100 ? CodexPalette.emerald(scheme) : CodexPalette.primaryInk(scheme)
    }

    var body: some View {
        VStack(spacing: 4) {
            HStack(spacing: 4) {
                Text(label)
                Spacer()
                Text(remaining.map { "\($0)%" } ?? "—").fontWeight(.semibold)
                    .foregroundStyle(remaining == 100 && scheme == .light ? (Color(lumoHex: "006B2A") ?? tint) : tint)
                Text("· \(reset)")
            }
            .font(.system(size: 11.5)).monospacedDigit().foregroundStyle(CodexPalette.mutedText(scheme))
            GeometryReader { geometry in
                Capsule().fill(Color.primary.opacity(0.07))
                    .overlay(alignment: .leading) {
                        Capsule().fill(tint).frame(width: geometry.size.width * CGFloat(max(0, min(100, remaining ?? 0))) / 100)
                    }
            }
            .frame(height: 6)
        }
    }
}

private struct PanelCostChart: View {
    let days: [DailyTokenStat]
    let cost: Double
    let tokens: Int64
    @Binding var hoveredDay: String?
    let details: String
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let peak = days.max { $0.estimatedCostUSD < $1.estimatedCostUSD }
        let maximum = peak?.estimatedCostUSD ?? 0
        let ink = CodexPalette.primaryInk(scheme)
        VStack(spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(TokenStatsService.formatUSD(cost))
                    .font(.system(size: 22, weight: .semibold, design: .monospaced))
                    .instantTooltip("按 OpenAI 官方 API 公开费率估算，非实际扣费", placement: .topLeading)
                Spacer(minLength: 4)
                Text("≈ \(TokenStatsService.formatCNY(cost)) · \(TokenStatsService.formatTokens(tokens)) tokens")
                    .font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary)
                    .instantTooltip(details, placement: .topTrailing, maxWidth: 220)
            }
            .lineLimit(1).minimumScaleFactor(0.8).zIndex(1)
            HStack(alignment: .bottom, spacing: 2) {
                ForEach(days) { day in
                    let selected = day.dayKey == (hoveredDay ?? peak?.dayKey) && maximum > 0
                    let ratio = maximum > 0 ? day.estimatedCostUSD / maximum : 0
                    VStack(spacing: 4) {
                        if selected {
                            Text(TokenStatsService.formatUSD(day.estimatedCostUSD))
                                .font(.system(size: 10, weight: .medium, design: .monospaced))
                                .lineLimit(1).minimumScaleFactor(0.7)
                                .padding(.horizontal, 3).padding(.vertical, 2)
                                .foregroundStyle(CodexPalette.onPrimary(scheme)).background(ink, in: Capsule())
                        }
                        RoundedRectangle(cornerRadius: 3)
                            .fill(selected ? ink : Color(white: scheme == .dark ? 0.24 : 0.89))
                            .frame(width: 16, height: max(2, CGFloat(ratio) * 58))
                        Text(TokenStatsService.shortDayLabel(for: day.dayKey))
                            .font(.system(size: 10, weight: selected ? .semibold : .regular))
                            .foregroundStyle(selected ? Color.primary : Color.secondary)
                    }
                    .frame(maxWidth: .infinity, minHeight: 96, alignment: .bottom)
                    .contentShape(Rectangle())
                    .onHover { inside in
                        if inside { hoveredDay = day.dayKey }
                        else if hoveredDay == day.dayKey { hoveredDay = nil }
                    }
                    .accessibilityLabel("\(day.dayKey) 估算费用 \(TokenStatsService.formatUSD(day.estimatedCostUSD))")
                }
            }
            .help("近 7 天折算 API 费用，悬停查看每日用量")
        }
    }
}
