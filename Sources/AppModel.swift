import Foundation
import AppKit
import Combine
import UserNotifications

enum AppFormat {
    private static let lock = NSLock()

    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "HH:mm"
        return f
    }()

    private static let shortDateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "M/d HH:mm"
        return f
    }()

    static func time(_ date: Date) -> String {
        lock.lock()
        defer { lock.unlock() }
        return timeFormatter.string(from: date)
    }

    static func shortResetDate(_ timestamp: TimeInterval) -> String {
        lock.lock()
        defer { lock.unlock() }
        return shortDateFormatter.string(from: Date(timeIntervalSince1970: timestamp))
    }

    private static let longDateTimeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "M月d日 HH:mm"
        return f
    }()

    static func longDateTime(_ date: Date) -> String {
        lock.lock()
        defer { lock.unlock() }
        return longDateTimeFormatter.string(from: date)
    }

    static func relativeAge(from date: Date, now: Date) -> String {
        let seconds = max(0, now.timeIntervalSince(date))
        if seconds < 60 { return "刚刚" }
        if seconds < 3600 { return "\(Int(seconds / 60)) 分钟前" }
        if seconds < 86400 { return "\(Int(seconds / 3600)) 小时前" }
        return "\(Int(seconds / 86400)) 天前"
    }

    static func countdown(until timestamp: TimeInterval, now: Date = Date()) -> String {
        let seconds = Int(timestamp - now.timeIntervalSince1970)
        if seconds <= 0 { return "即将重置" }
        let days = seconds / 86400
        let hours = (seconds % 86400) / 3600
        let minutes = (seconds % 3600) / 60
        if days > 0 {
            return hours > 0 ? "\(days) 天 \(hours) 小时后" : "\(days) 天后"
        }
        if hours > 0 {
            return minutes > 0 ? "\(hours) 小时 \(minutes) 分后" : "\(hours) 小时后"
        }
        return "\(max(1, minutes)) 分钟后"
    }

    static func resetText(_ timestamp: TimeInterval?, now: Date = Date()) -> String? {
        guard let timestamp, timestamp > 0 else { return nil }
        let date = Date(timeIntervalSince1970: timestamp)
        guard date.timeIntervalSince(now) > 0 else { return "待刷新" }
        let cal = Calendar.current
        let time = self.time(date)
        if cal.isDate(date, inSameDayAs: now) {
            return "\(time) 重置"
        }
        let comps = cal.dateComponents([.year, .month, .day], from: date)
        let nowYear = cal.component(.year, from: now)
        // 5 小时 / 周额度跨年也在近 7 天内，未来 180 天内省略 4 位年份，避免跨年日期过长挤占进度条与百分比。
        if comps.year == nowYear || date.timeIntervalSince(now) < 180 * 86400 {
            return "\(comps.month ?? 0)月\(comps.day ?? 0)日 \(time) 重置"
        }
        return "\(comps.year ?? 0)年\(comps.month ?? 0)月\(comps.day ?? 0)日 \(time) 重置"
    }

    static func shortMessage(_ text: String) -> String {
        let firstLine = text.split(separator: "\n").map(String.init).first ?? text
        return firstLine.count > 90 ? String(firstLine.prefix(90)) + "…" : firstLine
    }
}

enum LoginKind: Equatable {
    case add
    case relogin(email: String, displayName: String, alias: String?, number: Int)

    var isAdd: Bool {
        if case .add = self { return true }
        return false
    }

    var accentNumber: Int {
        switch self {
        case .add: return 0
        case .relogin(_, _, _, let number): return number
        }
    }

    var accentAlias: String? {
        switch self {
        case .add: return nil
        case .relogin(_, _, let alias, _): return alias
        }
    }

    var title: String {
        switch self {
        case .add: return "绑定新账号"
        case .relogin(_, let displayName, _, _): return "重新登录 \(displayName)"
        }
    }

    var subtitle: String {
        switch self {
        case .add: return "通过官方设备码登录并保存为本地档案"
        case .relogin(let email, _, _, _): return email
        }
    }

    var badgeText: String {
        switch self {
        case .add: return "+"
        case .relogin(_, _, _, let number): return "\(number)"
        }
    }
}

enum UsageMode: String, CaseIterable, Equatable {
    case desktop
    case cli

    var title: String {
        switch self {
        case .desktop: return "桌面端"
        case .cli: return "CLI 模式"
        }
    }

    var icon: String {
        switch self {
        case .desktop: return "macwindow"
        case .cli: return "terminal"
        }
    }
}

enum LoginStage: Equatable {
    case starting
    case waitingApproval
    case finishing
    case failed
}

final class AppModel: ObservableObject {
    @Published var accounts: [AccountInfo] = []
    @Published private(set) var hasLoadedAccountsOnce = false
    @Published private(set) var isRefreshing = false
    @Published private(set) var isSwitching = false
    @Published private(set) var switchingTarget: String?
    @Published var lastRefreshDate: Date?
    @Published var refreshError: String?
    @Published var lastMessage: String?
    @Published var lastMessageIsError = false
    @Published var transientTitle: String?
    @Published var hoveredAccountKey: String?
    @Published private(set) var autoRestart: Bool
    @Published private(set) var usageMode: UsageMode
    @Published private(set) var loginItemEnabled: Bool
    @Published private(set) var tiboRemindersEnabled: Bool
    @Published private(set) var lowQuotaAlertsEnabled: Bool
    @Published private(set) var globalHotkeyEnabled: Bool
    @Published private(set) var autoCheckUpdates: Bool
    @Published private(set) var dailyWakeUpEnabled: Bool
    @Published private(set) var dailyWakeUpHour: Int
    @Published private(set) var dailyWakeUpMinute: Int
    @Published private(set) var dailyWakeUpScope: WakeUpTargetScope
    @Published private(set) var dailyWakeUpLastDayKey: String?
    @Published private(set) var dailyWakeUpLastStatus: String?
    @Published private(set) var isWakingUp = false
    @Published private(set) var seamlessModeEnabled: Bool
    @Published private(set) var autoRelayEnabled: Bool
    @Published private(set) var autoRelayStrategy: AutoRelayStrategy
    @Published private(set) var preferredAccountKey: String?
    @Published private(set) var themeSkin: AppThemeSkin
    @Published private(set) var activeSkin: SkinPackage
    @Published private(set) var installedCustomSkins: [SkinPackage] = []
    @Published private(set) var storeCatalogSkins: [SkinPackage] = SkinStoreService.bundledStoreCatalog
    @Published private(set) var downloadingSkinId: String?
    @Published private(set) var skinCatalogLoading = false
    @Published var skinActionStatus: String?
    @Published private(set) var customWallpaperPath: String?
    @Published private(set) var wallpaperOpacity: Double
    @Published private(set) var appearanceMode: AppAppearanceMode

    // GPT Codex 官方桌面端皮肤商店状态
    @Published private(set) var codexDesktopTheme: CurrentCodexDesktopTheme = CodexThemeService.readCurrentDesktopTheme()
    @Published private(set) var installedCodexPacks: [CodexThemePack] = []
    @Published private(set) var storeCodexPacks: [CodexThemePack] = CodexThemeService.bundledStorePacks
    @Published private(set) var downloadingCodexPackId: String?
    @Published private(set) var codexSkinCatalogLoading = false
    @Published var codexSkinStatus: String?
    @Published private(set) var seamlessEngineState: SeamlessEngineState = .inactive
    @Published private(set) var autoRelayStatusText: String?
    @Published private(set) var cliInfo = CodexService.detectCodexCLI()
    @Published private(set) var isCheckingUpdate = false
    @Published private(set) var isDownloadingUpdate = false
    @Published private(set) var isInstallingUpdate = false
    @Published private(set) var availableUpdateVersion: String?
    @Published private(set) var readyUpdateVersion: String?
    @Published private(set) var readyUpdateNotes: String?
    @Published private(set) var updateBannerDismissed = false
    @Published private(set) var updateStatusText: String?
    @Published private(set) var now = Date()
    @Published var isChatGPTRunning = false
    /// 桌面端实际正在运行的账号标识（由近期活跃桌面会话检测，避免未重启时 `auth.json` 与桌面端实际运行账号错位）
    @Published private(set) var liveDesktopAccountKey: String?
    @Published var tibo: TiboStatus?
    @Published var tiboTranslatedQuote: String?
    @Published var tiboHistory: [TiboResetEvent] = []
    @Published var tiboError: String?
    @Published var tiboRefreshing = false
    @Published var tiboUpdatedAt: Date?
    @Published var tokenStats: TokenUsageSummary?
    @Published var tokenStatsLoading = false
    @Published var quotaSamples: [QuotaSamplePoint] = []
    @Published var quotaHistoryLoading = false

    // 实用工具套件状态（会话记录 / 空间清理 / 配置中心 / 系统体检）
    @Published var sessionRecords: [SessionRecord] = []
    @Published var sessionsLoading = false
    @Published var diskScanSummary: CodexDiskScanSummary?
    @Published var diskScanning = false
    @Published var diskCleaning = false
    @Published var diskRetentionDays: Int = 14
    @Published var diskActionStatus: String?
    @Published var configSnapshot: CodexConfigSnapshot?
    @Published var configActionStatus: String?
    @Published var healthReport: CodexHealthReport?
    @Published var healthChecking = false
    @Published var healthActionStatus: String?

    @Published var loginKind: LoginKind?
    @Published var loginCode: String?
    @Published var loginStage: LoginStage = .starting
    @Published var loginError: String?
    @Published var loginCopied = false
    @Published var showingSettings = false
    /// 由 SwiftUI GeometryReader 实时测得的真实内容高度，避免手工估算导致底部留白或截断。
    @Published var measuredPanelHeight: CGFloat?
    /// 未截断的真实内容高度，用于在内容超过最大面板高度时自动启用滚动。
    @Published var rawMeasuredPanelHeight: CGFloat = 0

    var needsVerticalScroll: Bool {
        accounts.count > 3 || rawMeasuredPanelHeight > 680
    }

    private let defaults = UserDefaults.standard
    private let autoRestartKey = "autoRestartChatGPT"
    private let usageModeKey = "usageMode"
    private let tiboRemindersKey = "tiboRemindersEnabled"
    private let lowQuotaAlertsKey = "lowQuotaAlertsEnabled"
    private let globalHotkeyKey = "globalHotkeyEnabled"
    private let dailyWakeUpEnabledKey = "dailyWakeUpEnabled"
    private let dailyWakeUpHourKey = "dailyWakeUpHour"
    private let dailyWakeUpMinuteKey = "dailyWakeUpMinute"
    private let dailyWakeUpScopeKey = "dailyWakeUpScope"
    private let dailyWakeUpLastDayDefaultsKey = "dailyWakeUpLastDay"
    private let dailyWakeUpLastStatusKey = "dailyWakeUpLastStatus"
    private let seamlessModeEnabledKey = "seamlessModeEnabled"
    private let autoRelayEnabledKey = "autoRelayEnabled"
    private let autoRelayStrategyKey = "autoRelayStrategy"
    private let preferredAccountKeyDefaultsKey = "preferredAccountKey"
    private let themeSkinKey = "themeSkin"
    private let appearanceModeKey = "appearanceMode"
    private let customWallpaperPathKey = "customWallpaperPath"
    private let wallpaperOpacityKey = "wallpaperOpacity"
    private let autoRelayTimestampsKey = "autoRelayTimestamps"
    private let notifiedLowQuotaKeysKey = "notifiedLowQuotaKeys"
    private let autoCheckUpdatesKey = "autoCheckUpdates"
    private let notifiedTiboKeysKey = "tiboNotifiedKeys"
    private let tiboLastResetIDKey = "tiboLastResetID"
    private let agentLabel = "com.zengdada.codexswitch"
    private var pendingUpdateAsset: UpdateManifest.PlatformAsset?
    private var refreshTimer: Timer?
    private var clockTimer: Timer?
    private var localWatchTimer: Timer?
    private var lastHandledExhaustionKey: String?
    private var lastLocalExhaustionAPISync: Date = .distantPast
    private var transientWork: DispatchWorkItem?
    private var loginCopiedWork: DispatchWorkItem?
    private var loginSession: DeviceLoginSession?
    private var loginWasChatGPTRunning = false
    private var loginGeneration = 0
    /// 记录登录/重登前的原活跃账号，避免新增备用号或重登非当前号时默默抢占正在使用的账号。
    private var loginPreviousActiveSwitchKey: String?
    private var loginPreviousActiveAccountKey: String?
    private var loginPreviousActiveDisplayName: String?
    private var loginTargetWasActive = false
    private var notificationAuthorized = false
    private var notifiedTiboKeys: [String] = []
    private var notifiedLowQuotaKeys: [String] = []
    var onGlobalHotkeyChanged: ((Bool) -> Void)?
    var onOpenDashboardWindow: (() -> Void)?
    var onAppearanceChanged: (() -> Void)?
    private var lastTiboFetch: Date?
    private var lastTokenStatsFetch: Date?
    private var lastQuotaHistoryFetch: Date?
    private var lastUpdateCheck: Date?
    private let resetStore: ResetStore
    private let persistQuotaSnapshots: Bool
    private var accountGeneration = 0
    var fetchAccounts = CodexService.fetchAccounts
    var performSwitch = CodexService.switchAccount
    var restartChatGPT = CodexService.restartChatGPTIfRunning
    var chatGPTRunning = { !CodexService.runningChatGPTApps().isEmpty }
    var wakeUpRunner: ([AccountInfo], WakeUpTargetScope, Bool) -> WakeUpBatchResult = { accounts, scope, skip in
        WakeUpService.runWakeUpBatch(accounts: accounts, scope: scope, skipIfAlreadyActive: skip)
    }
    let seamlessEngine = SeamlessSwitchEngine()
    var sessionBusyChecker: () -> Bool = { SeamlessSwitchEngine.isAnySessionBusy() }
    var hotRestartBackend: () throws -> Void = { }
    var isDesktopAttachedToSeamless: () -> Bool = { false }
    private var autoRelayTimestamps: [TimeInterval] = []
    private var desktopTerminateObserver: NSObjectProtocol?
    private var cachedSeamlessAttached = false
    private var isPresentingModalAlert = false
    private var pendingUpdateInfo: PendingUpdateInfo?

    private var agentPlistURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents/\(agentLabel).plist")
    }

    var activeAccount: AccountInfo? {
        accounts.first(where: { $0.active })
    }

    /// 当桌面端正在运行且检测到真实运行账号与 `auth.json` 不一致（例如普通模式切号或旧版重登后未重启 Codex）时返回桌面端实际运行的账号。
    var liveDesktopAccount: AccountInfo? {
        guard usageMode == .desktop, isChatGPTRunning, let key = liveDesktopAccountKey else { return nil }
        return accounts.first(where: { $0.uniqueID == key })
    }

    /// `true` 表示桌面端实际运行的账号与本地 `auth.json` 当前记录的账号不一致。
    var isDesktopAuthDesynced: Bool {
        guard let live = liveDesktopAccount, let authActive = activeAccount else { return false }
        return live.uniqueID != authActive.uniqueID
    }

    /// 面板、菜单栏与电量趋势图应展示的“当前真实生效账号”（桌面端优先取真实运行账号，避免把未重启生效的 `auth.json` 误标成“使用中”）。
    var effectiveActiveAccount: AccountInfo? {
        liveDesktopAccount ?? activeAccount
    }

    /// 一键将本地 `auth.json` 静默对齐回桌面端当前正在运行的账号（绝不重启或打断 Codex）。
    func syncAuthToLiveDesktopAccount() {
        guard let live = liveDesktopAccount, !isSwitching, loginKind == nil else { return }
        let targetKey = live.switchKey
        let targetName = live.displayName
        invalidateAccountReads()
        isSwitching = true
        switchingTarget = targetKey
        lastMessage = "正在将本地凭据对齐为 \(targetName)（不重启 Codex）…"
        lastMessageIsError = false
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            let result = Result {
                _ = try self.performSwitch(targetKey, 30)
                return try self.fetchAccounts(false, 10)
            }
            DispatchQueue.main.async {
                switch result {
                case .success(let fresh):
                    self.applyAccounts(fresh, fromLiveAPI: false)
                    self.liveDesktopAccountKey = live.uniqueID
                    self.lastMessage = "已将本地凭据与当前运行的 \(targetName) 对齐（未重启桌面端）"
                    self.lastMessageIsError = false
                    self.showTransientTitle("已对齐 \(targetName)")
                case .failure(let err):
                    self.lastMessage = "对齐凭据失败：\(AppFormat.shortMessage(err.localizedDescription))"
                    self.lastMessageIsError = true
                }
                self.finishAccountOperation()
            }
        }
    }

    /// 账号池总余量聚合（多账号时展示类似 `5h 100% · 周 171%`）
    var poolQuotaTotals: (fiveHourSum: Int, fiveHourCount: Int, weeklySum: Int, weeklyCount: Int) {
        let healthy = accounts.filter { !$0.needsRelogin }
        var sum5h = 0, cnt5h = 0, sumWk = 0, cntWk = 0
        for acc in healthy {
            if let r5 = acc.fiveHourRemaining { sum5h += r5; cnt5h += 1 }
            if let rw = acc.weeklyRemaining { sumWk += rw; cntWk += 1 }
        }
        return (sum5h, cnt5h, sumWk, cntWk)
    }

    var poolSummaryCompactText: String? {
        guard accounts.count > 1 else { return nil }
        let t = poolQuotaTotals
        if t.fiveHourCount > 0 && t.weeklyCount > 0 {
            return "池 5h \(t.fiveHourSum)% · 周 \(t.weeklySum)%"
        }
        if t.weeklyCount > 0 {
            return "池周 \(t.weeklySum)%"
        }
        if t.fiveHourCount > 0 {
            return "池 5h \(t.fiveHourSum)%"
        }
        return nil
    }

    func openDashboardWindow() {
        onOpenDashboardWindow?()
    }

    var resolvedNSAppearance: NSAppearance? {
        activeSkin.forcedNSAppearance ?? appearanceMode.nsAppearance
    }

    var allInstalledSkins: [SkinPackage] {
        SkinStoreService.builtInSkins + installedCustomSkins
    }

    func isSkinInstalled(_ id: String) -> Bool {
        SkinStoreService.builtInIds.contains(id) || installedCustomSkins.contains(where: { $0.id == id })
    }

    func setThemeSkin(_ skin: AppThemeSkin) {
        selectSkin(skin.package)
    }

    func selectSkin(_ skin: SkinPackage) {
        activeSkin = skin
        themeSkin = AppThemeSkin(rawValue: skin.id) ?? .classic
        defaults.set(skin.id, forKey: themeSkinKey)
        onAppearanceChanged?()
    }

    func refreshSkinCatalog() {
        if skinCatalogLoading { return }
        skinCatalogLoading = true
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let res = SkinStoreService.fetchMergedCatalog()
            let installed = SkinStoreService.loadInstalledCustomSkins()
            DispatchQueue.main.async {
                guard let self else { return }
                self.storeCatalogSkins = res.skins
                self.installedCustomSkins = installed
                self.skinCatalogLoading = false
                self.skinActionStatus = res.fromCloud
                    ? "已同步云端最新皮肤商店（共 \(res.skins.count) 套精选皮肤包）"
                    : "已加载本地内置皮肤商店（共 \(res.skins.count) 套精选皮肤包）"
            }
        }
    }

    func downloadAndInstallSkin(_ item: SkinPackage, autoApply: Bool = true) {
        guard downloadingSkinId == nil else { return }
        downloadingSkinId = item.id
        skinActionStatus = "正在下载安装「\(item.name)」…"
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = SkinStoreService.downloadAndInstallSkin(item)
            let updatedInstalled = SkinStoreService.loadInstalledCustomSkins()
            DispatchQueue.main.async {
                guard let self else { return }
                self.downloadingSkinId = nil
                self.installedCustomSkins = updatedInstalled
                if autoApply {
                    self.selectSkin(result.skin)
                }
                self.skinActionStatus = result.downloadedFromCloud
                    ? "已从云端下载并启用皮肤「\(result.skin.name)」"
                    : "已离线安装并启用皮肤「\(result.skin.name)」"
            }
        }
    }

    func uninstallCustomSkin(_ skin: SkinPackage) {
        guard !skin.isBuiltIn else { return }
        SkinStoreService.uninstallSkin(id: skin.id)
        installedCustomSkins = SkinStoreService.loadInstalledCustomSkins()
        if activeSkin.id == skin.id {
            selectSkin(SkinStoreService.builtInSkins[0])
        }
        skinActionStatus = "已卸载皮肤「\(skin.name)」"
    }

    func importSkinPackage(from url: URL) {
        do {
            let imported = try SkinStoreService.importSkinFile(from: url)
            installedCustomSkins = SkinStoreService.loadInstalledCustomSkins()
            selectSkin(imported)
            skinActionStatus = "已导入并启用皮肤包「\(imported.name)」"
        } catch {
            skinActionStatus = "导入皮肤包失败：\(AppFormat.shortMessage(error.localizedDescription))"
        }
    }

    func setCustomWallpaper(path: String?) {
        let trimmed = path?.trimmingCharacters(in: .whitespacesAndNewlines)
        customWallpaperPath = (trimmed?.isEmpty == false) ? trimmed : nil
        if let p = customWallpaperPath {
            defaults.set(p, forKey: customWallpaperPathKey)
            skinActionStatus = "已应用自定义毛玻璃壁纸：\(URL(fileURLWithPath: p).lastPathComponent)"
        } else {
            defaults.removeObject(forKey: customWallpaperPathKey)
            skinActionStatus = "已清除自定义壁纸，恢复纯皮肤质感"
        }
    }

    func setWallpaperOpacity(_ opacity: Double) {
        let clamped = max(0.08, min(0.60, opacity))
        wallpaperOpacity = clamped
        defaults.set(clamped, forKey: wallpaperOpacityKey)
    }

    // MARK: - Official GPT Codex Desktop Skin Store & Applier

    var allInstalledCodexPacks: [CodexThemePack] {
        CodexThemeService.builtInPacks + installedCodexPacks
    }

    func isCodexPackInstalled(_ id: String) -> Bool {
        CodexThemeService.builtInIds.contains(id) || installedCodexPacks.contains(where: { $0.id == id })
    }

    func refreshCodexSkinStore() {
        if codexSkinCatalogLoading { return }
        codexSkinCatalogLoading = true
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let installed = CodexThemeService.loadInstalledCustomPacks()
            let res = CodexThemeService.fetchMergedCatalog()
            let cur = CodexThemeService.readCurrentDesktopTheme(installedPacks: CodexThemeService.builtInPacks + installed)
            DispatchQueue.main.async {
                guard let self else { return }
                self.installedCodexPacks = installed
                self.storeCodexPacks = res.packs
                self.codexDesktopTheme = cur
                self.codexSkinCatalogLoading = false
            }
        }
    }

    func downloadAndApplyCodexPack(_ pack: CodexThemePack, applyNow: Bool = true) {
        guard downloadingCodexPackId == nil else { return }
        downloadingCodexPackId = pack.id
        codexSkinStatus = "正在下载安装 Codex 皮肤「\(pack.name)」…"
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = CodexThemeService.downloadAndInstallPack(pack)
            let updatedInstalled = CodexThemeService.loadInstalledCustomPacks()
            DispatchQueue.main.async {
                guard let self else { return }
                self.downloadingCodexPackId = nil
                self.installedCodexPacks = updatedInstalled
                if applyNow {
                    self.applyCodexDesktopPack(result.pack, fromCloudDownload: result.fromCloud)
                } else {
                    self.codexSkinStatus = "已下载安装 Codex 皮肤「\(result.pack.name)」"
                }
            }
        }
    }

    func applyCodexDesktopPack(_ pack: CodexThemePack, fromCloudDownload: Bool? = nil) {
        do {
            try CodexThemeService.applyToCodexDesktop(pack)
            codexDesktopTheme = CodexThemeService.readCurrentDesktopTheme(installedPacks: allInstalledCodexPacks)
            // 同时把官方 codex-theme-v1 导入口令放入剪贴板，方便用户不重启 Codex 时直接粘贴零重启生效
            let pb = NSPasteboard.general
            pb.clearContents()
            pb.setString(pack.codexThemeV1String, forType: .string)
            let prefix = fromCloudDownload == true ? "已从云端下载并写入" : "已写入"
            codexSkinStatus = "\(prefix) Codex 官方配置「\(pack.name)」（已备份 config.toml.codexdeck.bak）。重启 Codex 生效，或直接去 Codex「设置 → 外观 → 导入」粘贴口令零重启生效！"
        } catch {
            codexSkinStatus = "写入 Codex 皮肤失败：\(AppFormat.shortMessage(error.localizedDescription))"
        }
    }

    func copyCodexThemeV1String(_ pack: CodexThemePack) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(pack.codexThemeV1String, forType: .string)
        codexSkinStatus = "已复制「\(pack.name)」官方主题口令（codex-theme-v1），在 Codex「设置 → 外观 → 导入」粘贴即可零重启换肤！"
    }

    func importCodexThemeV1String(_ raw: String, customName: String? = nil) {
        guard let pack = CodexThemeService.parseCodexThemeV1String(raw, customName: customName) else {
            codexSkinStatus = "无效的口令格式，请粘贴以 codex-theme-v1: 开头的完整官方主题字符串"
            return
        }
        do {
            try CodexThemeService.saveInstalledPack(pack)
            installedCodexPacks = CodexThemeService.loadInstalledCustomPacks()
            applyCodexDesktopPack(pack)
        } catch {
            codexSkinStatus = "保存导入皮肤失败：\(AppFormat.shortMessage(error.localizedDescription))"
        }
    }

    func uninstallCodexCustomPack(_ pack: CodexThemePack) {
        guard !pack.isBuiltIn else { return }
        CodexThemeService.uninstallPack(id: pack.id)
        installedCodexPacks = CodexThemeService.loadInstalledCustomPacks()
        codexSkinStatus = "已卸载 Codex 皮肤「\(pack.name)」"
    }

    func resetCodexDesktopThemeToDefault() {
        do {
            try CodexThemeService.resetCodexDesktopToDefault()
            codexDesktopTheme = CodexThemeService.readCurrentDesktopTheme(installedPacks: allInstalledCodexPacks)
            codexSkinStatus = "已恢复 Codex 桌面端为官方原生默认外观（重启 Codex 后生效）"
        } catch {
            codexSkinStatus = "恢复失败：\(AppFormat.shortMessage(error.localizedDescription))"
        }
    }

    func restartCodexDesktopForSkin() {
        if seamlessModeEnabled && isSeamlessHotSwitchActive {
            // 无感模式下通过重启桌面端并自动连回无感通道，不丢本地配置
            activateSeamlessDesktopChannel(restartIfAlreadyRunning: true)
            codexSkinStatus = "正在重启 Codex 桌面端并重连无感通道，新皮肤马上生效…"
            return
        }
        codexSkinStatus = "正在重启 ChatGPT / Codex 桌面端以加载新皮肤…"
        restartChatGPT { [weak self] ok, err in
            DispatchQueue.main.async {
                if ok {
                    self?.codexSkinStatus = "Codex 桌面端已重启，新皮肤已正式生效！"
                } else {
                    self?.codexSkinStatus = "重启提示：\(err?.localizedDescription ?? "请手动重启 ChatGPT / Codex 应用")"
                }
            }
        }
    }

    func setAppearanceMode(_ mode: AppAppearanceMode) {
        guard appearanceMode != mode else { return }
        appearanceMode = mode
        defaults.set(mode.rawValue, forKey: appearanceModeKey)
        onAppearanceChanged?()
    }

    func cycleAppearanceMode() {
        let all = AppAppearanceMode.allCases
        if let idx = all.firstIndex(of: appearanceMode) {
            setAppearanceMode(all[(idx + 1) % all.count])
        }
    }

    /// 将统计中的 `creator_user_id::creator_account_id` 解析为友好的已绑定账号名称与套餐。
    func accountDisplayInfo(for rawKey: String) -> (name: String, subtitle: String?, plan: String?, number: Int) {
        if rawKey.isEmpty || rawKey == "unknown" || rawKey == "_unknown" {
            return ("未归属会话", "旧版或未携带账号标记的会话", nil, 0)
        }
        if let matched = accounts.first(where: { $0.uniqueID == rawKey || $0.accountKey == rawKey }) {
            return (matched.displayName, matched.email, matched.planDisplay, matched.number)
        }
        let suffix = String(rawKey.split(separator: ":").last?.prefix(8) ?? rawKey.prefix(8))
        return ("历史账号 · \(suffix)", "未在当前号池中绑定", nil, 0)
    }

    func setAutoRelayStrategy(_ strategy: AutoRelayStrategy) {
        autoRelayStrategy = strategy
        defaults.set(strategy.rawValue, forKey: autoRelayStrategyKey)
        if seamlessModeEnabled && !autoRelayEnabled {
            autoRelayEnabled = true
            defaults.set(true, forKey: autoRelayEnabledKey)
        }
        autoRelayStatusText = nil
        lastMessage = "调度策略已设为「\(strategy.title)」（\(strategy.shortHint)）"
        lastMessageIsError = false
        checkAutoRelayIfNeeded(now: Date())
    }

    func togglePreferredAccount(_ account: AccountInfo) {
        if preferredAccountKey == account.uniqueID {
            preferredAccountKey = nil
            defaults.removeObject(forKey: preferredAccountKeyDefaultsKey)
            lastMessage = "已取消 \(account.displayName) 的优先消耗标记"
            lastMessageIsError = false
        } else {
            preferredAccountKey = account.uniqueID
            defaults.set(account.uniqueID, forKey: preferredAccountKeyDefaultsKey)
            if autoRelayStrategy != .priorityOrder {
                autoRelayStrategy = .priorityOrder
                defaults.set(AutoRelayStrategy.priorityOrder.rawValue, forKey: autoRelayStrategyKey)
            }
            lastMessage = "已设 \(account.displayName) 为优先消耗（顺位优先）"
            lastMessageIsError = false
            checkAutoRelayIfNeeded(now: Date())
        }
    }

    /// 汇总 Tibo 官方确认的全员重置时间戳，用于校准电脑休眠/关机期间错过的真实回满时刻。
    var knownGlobalResetTimestamps: [TimeInterval] {
        var result: [TimeInterval] = tiboHistory.map { $0.date.timeIntervalSince1970 }
        if let last = tibo?.lastResetAt?.timeIntervalSince1970,
           !result.contains(where: { abs($0 - last) < 60 }) {
            result.append(last)
        }
        return result.sorted()
    }

    /// 当当前账号剩余额度 ≤ 10%（或 5h/周额度归零）时，智能推荐剩余额度最高且充裕（≥ 20%）的备用账号。
    var recommendedSwitchAccount: AccountInfo? {
        guard let active = activeAccount, !active.needsRelogin else { return nil }
        let activeHead = active.headlineRemaining ?? 100
        let isLow = activeHead <= 10 || active.fiveHourRemaining == 0 || active.weeklyRemaining == 0
        guard isLow else { return nil }
        return accounts
            .filter { !$0.active && !$0.needsRelogin }
            .compactMap { acc -> (AccountInfo, Int)? in
                guard let rem = acc.headlineRemaining, rem >= 20, rem > activeHead else { return nil }
                return (acc, rem)
            }
            .max(by: { $0.1 < $1.1 })?.0
    }

    var desiredPanelHeight: CGFloat {
        if loginKind != nil { return 446 }
        if let measured = measuredPanelHeight, measured > 120 {
            return min(680, ceil(measured))
        }
        if showingSettings { return 438 }
        return 390
    }

    var showsStatusBanner: Bool {
        if isSwitching { return true }
        if refreshError != nil { return true }
        if isDesktopAuthDesynced { return true }
        if accounts.contains(where: { $0.needsRelogin }) { return true }
        if recommendedSwitchAccount != nil { return true }
        if lastMessage != nil { return true }
        return false
    }

    var showsBottomUpdateCard: Bool {
        readyUpdateVersion != nil && !updateBannerDismissed
    }

    init(startAutomatically: Bool = true, resetStore: ResetStore = ResetStore()) {
        self.resetStore = resetStore
        self.persistQuotaSnapshots = startAutomatically
        defaults.register(defaults: [
            autoRestartKey: true,
            usageModeKey: UsageMode.desktop.rawValue,
            tiboRemindersKey: true,
            lowQuotaAlertsKey: true,
            globalHotkeyKey: true,
            autoCheckUpdatesKey: true,
            dailyWakeUpEnabledKey: false,
            dailyWakeUpHourKey: 8,
            dailyWakeUpMinuteKey: 0,
            dailyWakeUpScopeKey: WakeUpTargetScope.activeOnly.rawValue,
            seamlessModeEnabledKey: false,
            autoRelayEnabledKey: false,
            autoRelayStrategyKey: AutoRelayStrategy.resetFirst.rawValue,
            themeSkinKey: AppThemeSkin.classic.rawValue,
            appearanceModeKey: AppAppearanceMode.system.rawValue,
            wallpaperOpacityKey: 0.28
        ])
        autoRestart = defaults.bool(forKey: autoRestartKey)
        usageMode = UsageMode(rawValue: defaults.string(forKey: usageModeKey) ?? "") ?? .desktop
        tiboRemindersEnabled = defaults.bool(forKey: tiboRemindersKey)
        lowQuotaAlertsEnabled = defaults.bool(forKey: lowQuotaAlertsKey)
        globalHotkeyEnabled = defaults.bool(forKey: globalHotkeyKey)
        autoCheckUpdates = defaults.bool(forKey: autoCheckUpdatesKey)
        dailyWakeUpEnabled = defaults.bool(forKey: dailyWakeUpEnabledKey)
        dailyWakeUpHour = max(0, min(23, defaults.integer(forKey: dailyWakeUpHourKey)))
        dailyWakeUpMinute = max(0, min(59, defaults.integer(forKey: dailyWakeUpMinuteKey)))
        dailyWakeUpScope = WakeUpTargetScope(rawValue: defaults.string(forKey: dailyWakeUpScopeKey) ?? "") ?? .activeOnly
        dailyWakeUpLastDayKey = defaults.string(forKey: dailyWakeUpLastDayDefaultsKey)
        dailyWakeUpLastStatus = defaults.string(forKey: dailyWakeUpLastStatusKey)
        let storedSeamless = defaults.bool(forKey: seamlessModeEnabledKey)
        seamlessModeEnabled = storedSeamless
        // 配置自愈：凡已开启「免重启无感切号」，自动接力开关必须联动开启（修复旧版升级后 seamlessModeEnabled=1 但 autoRelayEnabled 缺失/false 导致永不自动切号的 Bug）
        let storedAutoRelay = defaults.bool(forKey: autoRelayEnabledKey)
        if storedSeamless && !storedAutoRelay {
            autoRelayEnabled = true
            defaults.set(true, forKey: autoRelayEnabledKey)
        } else {
            autoRelayEnabled = storedAutoRelay
        }
        autoRelayStrategy = AutoRelayStrategy(rawValue: defaults.string(forKey: autoRelayStrategyKey) ?? "") ?? .resetFirst
        preferredAccountKey = defaults.string(forKey: preferredAccountKeyDefaultsKey)
        let savedCustomSkins = SkinStoreService.loadInstalledCustomSkins()
        installedCustomSkins = savedCustomSkins
        let savedSkinId = defaults.string(forKey: themeSkinKey) ?? AppThemeSkin.classic.rawValue
        let resolvedSkin = (SkinStoreService.builtInSkins + savedCustomSkins).first(where: { $0.id == savedSkinId }) ?? SkinStoreService.builtInSkins[0]
        activeSkin = resolvedSkin
        themeSkin = AppThemeSkin(rawValue: resolvedSkin.id) ?? .classic
        customWallpaperPath = defaults.string(forKey: customWallpaperPathKey)
        let rawWpOp = defaults.double(forKey: wallpaperOpacityKey)
        wallpaperOpacity = rawWpOp > 0.05 ? min(0.60, rawWpOp) : 0.28
        let savedCodexPacks = CodexThemeService.loadInstalledCustomPacks()
        installedCodexPacks = savedCodexPacks
        codexDesktopTheme = CodexThemeService.readCurrentDesktopTheme(installedPacks: CodexThemeService.builtInPacks + savedCodexPacks)
        appearanceMode = AppAppearanceMode(rawValue: defaults.string(forKey: appearanceModeKey) ?? "") ?? .system
        autoRelayTimestamps = (defaults.array(forKey: autoRelayTimestampsKey) as? [TimeInterval]) ?? []
        let initialPlist = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents/com.zengdada.codexswitch.plist")
        loginItemEnabled = FileManager.default.fileExists(atPath: initialPlist.path)
        notifiedTiboKeys = defaults.stringArray(forKey: notifiedTiboKeysKey) ?? []
        notifiedLowQuotaKeys = defaults.stringArray(forKey: notifiedLowQuotaKeysKey) ?? []
        let engine = seamlessEngine
        hotRestartBackend = { try engine.hotRestartBackend() }
        isDesktopAttachedToSeamless = { [weak self] in
            guard let self else { return false }
            return self.cachedSeamlessAttached && engine.isServerProcessAlive() && !CodexService.runningChatGPTApps().isEmpty
        }
        if startAutomatically {
            // 仅为本应用原先创建、未带自定义参数的登录项补上后台标记。
            if loginItemEnabled, let executable = Bundle.main.executableURL?.path,
               let data = try? Data(contentsOf: initialPlist),
               var item = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
               item["Label"] as? String == agentLabel,
               item["ProgramArguments"] as? [String] == [executable] {
                item["ProgramArguments"] = [executable, "--background"]
                if let updated = try? PropertyListSerialization.data(fromPropertyList: item, format: .xml, options: 0) {
                    try? updated.write(to: initialPlist, options: .atomic)
                }
            }
            reconcileSeamlessOnStartup()
            observeDesktopTermination()
            refreshRuntimeState()
            loadInitialState()
            startTimer()
            refreshTibo(userInitiated: false)
            refreshTokenStats()
            refreshQuotaHistory()
            prepareNotifications()
            if autoCheckUpdates {
                checkForUpdates(userInitiated: false)
            }
        }
    }

    deinit {
        refreshTimer?.invalidate()
        clockTimer?.invalidate()
        localWatchTimer?.invalidate()
        transientWork?.cancel()
        loginCopiedWork?.cancel()
        loginSession?.cancel()
        if let obs = desktopTerminateObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(obs)
        }
        _ = seamlessEngine.stopServerIfUnattached(forceWhenNoDesktop: true)
    }

    /// App 启动时自动对账：若上次托管的本地 WebSocket 后端仍在服务已打开的 ChatGPT，无损接管；
    /// 否则立即彻底清理所有无连接的孤儿后端与子进程树，彻底释放会话锁（杜绝“已在另一个应用中打开”）。
    private func reconcileSeamlessOnStartup() {
        let engine = seamlessEngine
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let adopted = engine.reconcileExistingServersOnStartup()
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.cachedSeamlessAttached = adopted
                if adopted {
                    self.seamlessEngineState = .ready(port: engine.port)
                }
                self.refreshRuntimeState()
            }
        }
    }

    /// 监听 ChatGPT / Codex 桌面端退出事件：桌面端一关闭立刻回收本地托管后端并释放会话独占锁。
    /// 注意：若正处于本工具主动重启接入无感通道或热切宽限期，绝不触发清理（根治 ECONNREFUSED 竞态）！
    private func observeDesktopTermination() {
        desktopTerminateObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let self else { return }
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            let bid = app?.bundleIdentifier ?? ""
            guard bid == CodexService.chatGPTBundleID || bid.hasPrefix(CodexService.chatGPTBundleID + ".") else { return }
            let engine = self.seamlessEngine
            guard !engine.isTransitioningOrInGracePeriod else { return }
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 1.0) { [weak self] in
                guard !engine.isTransitioningOrInGracePeriod else { return }
                let stopped = engine.stopServerIfUnattached(forceWhenNoDesktop: true)
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    guard !engine.isTransitioningOrInGracePeriod else { return }
                    if stopped || CodexService.runningChatGPTApps().isEmpty {
                        self.cachedSeamlessAttached = false
                        self.seamlessEngineState = .inactive
                        self.refreshRuntimeState()
                    }
                }
            }
        }
    }

    /// 退出 Lumo CodexDeck 前调用：若已无桌面端连接则立刻停止托管后端；若桌面端仍活跃连接则保留持久化状态供更新重启后无损接管。
    func cleanupBeforeTermination() {
        _ = seamlessEngine.stopServerIfUnattached(forceWhenNoDesktop: true)
    }

    private func startTimer() {
        if refreshTimer == nil {
            let timer = Timer(timeInterval: 300, repeats: true) { [weak self] _ in
                self?.refreshFromAPI(userInitiated: false)
            }
            refreshTimer = timer
            RunLoop.main.add(timer, forMode: .common)
        }
        if clockTimer == nil {
            let timer = Timer(timeInterval: 20, repeats: true) { [weak self] _ in
                self?.tick()
            }
            clockTimer = timer
            RunLoop.main.add(timer, forMode: .common)
        }
        // 每 5 秒纯本地只读监听最近会话尾部是否撞上 100% / usage limit（0 网络请求、0 封号风险、告别 5 分钟盲区）
        if localWatchTimer == nil {
            let timer = Timer(timeInterval: 5, repeats: true) { [weak self] _ in
                self?.pollLocalExhaustionSignal()
            }
            localWatchTimer = timer
            RunLoop.main.add(timer, forMode: .common)
        }
    }

    private func pollLocalExhaustionSignal() {
        guard (autoRelayEnabled || seamlessModeEnabled),
              hasLoadedAccountsOnce,
              !isSwitching,
              !isWakingUp,
              loginKind == nil else { return }
        let currentAccounts = accounts
        DispatchQueue.global(qos: .utility).async { [weak self] in
            guard let self else { return }
            let now = Date()
            guard let signal = SeamlessSwitchEngine.detectRecentExhaustionSignal(withinSeconds: 180, now: now, accounts: currentAccounts) else {
                return
            }
            DispatchQueue.main.async {
                guard self.lastHandledExhaustionKey != signal.dedupKey else { return }
                // 定位刚撞上限的账号（优先匹配会话自带 accountKey，否则匹配当前活跃账号）
                let targetIdx: Int? = {
                    if let key = signal.accountKey,
                       let idx = self.accounts.firstIndex(where: { $0.uniqueID == key || $0.accountKey == key }) {
                        return idx
                    }
                    if let eff = self.effectiveActiveAccount,
                       let idx = self.accounts.firstIndex(where: { $0.uniqueID == eff.uniqueID }) {
                        return idx
                    }
                    return self.accounts.firstIndex(where: \.active)
                }()
                guard let idx = targetIdx else { return }
                // 仅当触发耗尽的正是当前正在使用的账号时，立即同步内存中该账号为 0% 并秒级触发自动接力
                let currentEffId = self.effectiveActiveAccount?.uniqueID
                guard self.accounts[idx].uniqueID == currentEffId || self.accounts[idx].active else { return }

                self.lastHandledExhaustionKey = signal.dedupKey
                let old = self.accounts[idx]
                let newPrimary: Double? = signal.hitPrimary ? 100.0 : old.primaryUsedPercent
                let newSecondary: Double? = signal.hitSecondary ? 100.0 : old.secondaryUsedPercent
                self.accounts[idx] = AccountInfo(
                    number: old.number,
                    accountKey: old.accountKey,
                    alias: old.alias,
                    email: old.email,
                    plan: old.plan,
                    active: old.active,
                    primaryUsedPercent: newPrimary ?? 100.0,
                    primaryResetsAt: old.primaryResetsAt,
                    primaryWindowMinutes: old.primaryWindowMinutes,
                    secondaryUsedPercent: newSecondary,
                    secondaryResetsAt: old.secondaryResetsAt,
                    secondaryWindowMinutes: old.secondaryWindowMinutes,
                    usageUpdatedAt: now.timeIntervalSince1970,
                    resetCredits: old.resetCredits,
                    needsRelogin: old.needsRelogin,
                    authIssue: old.authIssue
                )
                self.checkAutoRelayIfNeeded(now: now)

                // 若当前无法自动切号（如未接入无感通道），顺手拉一次 API 同步最新余量
                if !self.isSwitching && now.timeIntervalSince(self.lastLocalExhaustionAPISync) > 60 {
                    self.lastLocalExhaustionAPISync = now
                    self.refreshFromAPI(userInitiated: false)
                }
            }
        }
    }

    private func tick() {
        now = Date()
        refreshRuntimeState()
        if Date().timeIntervalSince(lastTiboFetch ?? .distantPast) > 150 {
            refreshTibo(userInitiated: false)
        }
        // 每 6 小时后台静默检查并预下载一次更新。
        if autoCheckUpdates, Date().timeIntervalSince(lastUpdateCheck ?? .distantPast) > 6 * 3600 {
            checkForUpdates(userInitiated: false)
        }
        checkScheduledWakeUp(now: now)
        checkAutoRelayIfNeeded(now: now)
        // 后台兜底巡检：若本地托管后端已无桌面端连接，立刻回收释放会话锁（过渡/宽限期内跳过）
        if seamlessEngine.currentPid != nil && !seamlessEngine.isTransitioningOrInGracePeriod {
            let engine = seamlessEngine
            DispatchQueue.global(qos: .utility).async { [weak self] in
                guard !engine.isTransitioningOrInGracePeriod else { return }
                let stopped = engine.stopServerIfUnattached(forceWhenNoDesktop: true)
                let attached = !stopped && engine.isDesktopAttachedToSeamless()
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    if self.cachedSeamlessAttached != attached {
                        self.cachedSeamlessAttached = attached
                        self.refreshRuntimeState()
                    }
                }
            }
        }
    }

    private func refreshRuntimeState() {
        let running = chatGPTRunning()
        if running != isChatGPTRunning { isChatGPTRunning = running }
        let detected = CodexService.detectCodexCLI()
        if detected != cliInfo { cliInfo = detected }
        if seamlessModeEnabled {
            if isDesktopAttachedToSeamless() {
                seamlessEngineState = .ready(port: seamlessEngine.port)
            } else if seamlessEngine.isServerProcessAlive() {
                seamlessEngineState = .ready(port: seamlessEngine.port)
            } else if case .starting = seamlessEngineState {
                // keep starting
            } else if case .switching = seamlessEngineState {
                // keep switching
            } else {
                seamlessEngineState = .inactive
            }
        } else if seamlessEngineState != .inactive {
            seamlessEngineState = .inactive
        }
        if !running {
            if liveDesktopAccountKey != nil { liveDesktopAccountKey = nil }
        } else if usageMode == .desktop {
            refreshLiveDesktopAccountAsync()
        }
    }

    private func refreshLiveDesktopAccountAsync() {
        guard persistQuotaSnapshots else { return }
        // 已接入无感通道时，桌面端直连托管热重载后端，切号后立即加载最新 auth.json，不存在“待重启生效”错位
        if isSeamlessHotSwitchActive {
            if liveDesktopAccountKey != nil { liveDesktopAccountKey = nil }
            return
        }
        let currentAccounts = accounts
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let detected = QuotaHistoryService.detectLiveDesktopAccountKey(accounts: currentAccounts)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                let resolved = self.isSeamlessHotSwitchActive ? nil : detected
                if self.liveDesktopAccountKey != resolved {
                    self.liveDesktopAccountKey = resolved
                }
            }
        }
    }

    // MARK: - Loading

    private func invalidateAccountReads() {
        accountGeneration += 1
        isRefreshing = false
    }

    private func loadInitialState() {
        let generation = accountGeneration
        DispatchQueue.global(qos: .userInitiated).async {
            let cached = try? self.fetchAccounts(false, 10)
            DispatchQueue.main.async {
                guard generation == self.accountGeneration else { return }
                if let cached { self.applyAccounts(cached) }
                self.refreshFromAPI(userInitiated: false)
            }
        }
    }

    func refreshAction() {
        refreshFromAPI(userInitiated: true)
        refreshTokenStats(force: true)
        refreshQuotaHistory(force: true)
    }

    func refreshFromAPI(userInitiated: Bool) {
        guard !isRefreshing, !isSwitching, loginKind == nil else { return }
        accountGeneration += 1
        let generation = accountGeneration
        isRefreshing = true
        DispatchQueue.global(qos: .utility).async {
            let result = Result { try self.fetchAccounts(true, 30) }
            DispatchQueue.main.async {
                guard generation == self.accountGeneration else { return }
                self.isRefreshing = false
                switch result {
                case .success(let fresh):
                    self.lastRefreshDate = Date()
                    self.applyAccounts(fresh, fromLiveAPI: true)
                    self.refreshError = nil
                case .failure(let error):
                    self.hasLoadedAccountsOnce = true
                    self.refreshError = AppFormat.shortMessage(error.localizedDescription)
                    if userInitiated {
                        self.showAlert(title: "刷新额度失败", message: error.localizedDescription)
                    }
                }
            }
        }
    }

    /// `fromLiveAPI`: 仅当数据来自真实联网 API 刷新（非 `--skip-api` 本地缓存）时才写入电量趋势历史，
    /// 彻底杜绝切号瞬间 `--skip-api` 把上一账号的本地会话缓存串写到新账号历史中。
    private func applyAccounts(_ fresh: [AccountInfo], fromLiveAPI: Bool = false) {
        accounts = fresh
        hasLoadedAccountsOnce = true
        resetStore.process(accounts: fresh, now: Date())
        refreshRuntimeState()
        checkLowQuotaNotification()
        if persistQuotaSnapshots && fromLiveAPI {
            let snapshotAccounts = fresh
            DispatchQueue.global(qos: .utility).async { [weak self] in
                QuotaHistoryService.recordAppSnapshot(accounts: snapshotAccounts)
                DispatchQueue.main.async { [weak self] in
                    self?.refreshQuotaHistory(force: false)
                }
            }
        }
        checkScheduledWakeUp(now: Date())
        checkAutoRelayIfNeeded(now: Date())
    }

    func popoverWillShow() {
        if !isRefreshing, Date().timeIntervalSince(lastRefreshDate ?? .distantPast) > 60 {
            refreshFromAPI(userInitiated: false)
        }
        if tibo == nil || Date().timeIntervalSince(lastTiboFetch ?? .distantPast) > 45 {
            refreshTibo(userInitiated: false)
        }
        if tokenStats == nil || Date().timeIntervalSince(lastTokenStatsFetch ?? .distantPast) > 25 {
            refreshTokenStats()
        }
        if quotaSamples.isEmpty || Date().timeIntervalSince(lastQuotaHistoryFetch ?? .distantPast) > 30 {
            refreshQuotaHistory()
        }
    }

    // MARK: - Local quota trend history (24H / 7D)

    func refreshQuotaHistory(force: Bool = false) {
        guard !quotaHistoryLoading else { return }
        if !force, let last = lastQuotaHistoryFetch, Date().timeIntervalSince(last) < 20 { return }
        quotaHistoryLoading = true
        lastQuotaHistoryFetch = Date()
        let currentAccounts = accounts
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let samples = QuotaHistoryService.loadMergedSamples(accounts: currentAccounts)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.quotaHistoryLoading = false
                self.quotaSamples = samples
            }
        }
    }

    // MARK: - Local daily token & API cost stats

    func refreshTokenStats(force: Bool = false) {
        guard !tokenStatsLoading else { return }
        if !force, let last = lastTokenStatsFetch, Date().timeIntervalSince(last) < 15 { return }
        tokenStatsLoading = true
        lastTokenStatsFetch = Date()
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let summary = TokenStatsService.loadSummary(dayCount: 31)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.tokenStatsLoading = false
                self.tokenStats = summary
            }
        }
    }

    // MARK: - Tibo global reset tracker

    func refreshTibo(userInitiated: Bool) {
        guard !tiboRefreshing else { return }
        tiboRefreshing = true
        lastTiboFetch = Date()
        DispatchQueue.global(qos: .utility).async {
            let result = Result { try TiboService.fetchAll() }
            DispatchQueue.main.async {
                self.tiboRefreshing = false
                switch result {
                case .success(let fetched):
                    let previous = self.tibo
                    var events = fetched.history
                    if events.isEmpty, let last = fetched.status.lastResetAt {
                        events = [TiboResetEvent(id: fetched.status.lastResetID ?? "last-reset",
                                                 date: last,
                                                 urlString: fetched.status.lastResetURL,
                                                 summary: TiboService.cleanQuote(fetched.status.lastResetText))]
                    }
                    self.tibo = fetched.status
                    self.tiboHistory = events
                    self.tiboUpdatedAt = Date()
                    self.tiboError = fetched.warning
                    self.refreshTiboTranslation(for: fetched.status)
                    self.processTiboNotifications(previous: previous, current: fetched.status)
                case .failure(let error):
                    self.tiboError = AppFormat.shortMessage(error.localizedDescription)
                    // 失败时允许稍后更早重试，而不是等待完整的 150 秒周期。
                    self.lastTiboFetch = Date().addingTimeInterval(-105)
                    if userInitiated {
                        self.showAlert(title: "获取 Tibo 重置预告失败", message: error.localizedDescription)
                    }
                }
            }
        }
    }

    private func refreshTiboTranslation(for status: TiboStatus) {
        let rawQuote = TiboService.activeQuote(for: status)
        guard !rawQuote.isEmpty else {
            tiboTranslatedQuote = nil
            return
        }
        if let cached = TiboService.cachedTranslation(for: rawQuote) {
            tiboTranslatedQuote = cached
            return
        }
        // 先尝试即时规则译文避免短暂闪烁英文，再后台拉取更完整的中文翻译。
        tiboTranslatedQuote = TiboService.fallbackChineseSummary(for: status, rawQuote: rawQuote)
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let translated = TiboService.translateToChinese(rawQuote)
            DispatchQueue.main.async { [weak self] in
                guard let self,
                      let current = self.tibo,
                      TiboService.activeQuote(for: current) == rawQuote else { return }
                if let translated, !translated.isEmpty {
                    self.tiboTranslatedQuote = translated
                }
            }
        }
    }

    private func prepareNotifications() {
        guard tiboRemindersEnabled || lowQuotaAlertsEnabled || dailyWakeUpEnabled || autoRelayEnabled else { return }
        guard Bundle.main.bundleURL.pathExtension == "app" else { return }
        let center = UNUserNotificationCenter.current()
        center.getNotificationSettings { [weak self] settings in
            guard let self else { return }
            if settings.authorizationStatus == .notDetermined {
                center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
                    DispatchQueue.main.async {
                        self.notificationAuthorized = granted
                        if granted {
                            self.processTiboNotifications(previous: nil, current: self.tibo)
                        } else if self.tiboRemindersEnabled {
                            self.lastMessage = "系统通知未授权：请在 系统设置 → 通知 中允许“Lumo CodexDeck”"
                            self.lastMessageIsError = true
                        }
                    }
                }
            } else {
                DispatchQueue.main.async {
                    self.notificationAuthorized = settings.authorizationStatus == .authorized
                        || settings.authorizationStatus == .provisional
                    if self.notificationAuthorized {
                        self.processTiboNotifications(previous: nil, current: self.tibo)
                    } else if self.tiboRemindersEnabled {
                        self.lastMessage = "系统通知未授权：请在 系统设置 → 通知 中允许“Lumo CodexDeck”"
                        self.lastMessageIsError = true
                    }
                }
            }
        }
    }

    func setTiboReminders(_ enabled: Bool) {
        tiboRemindersEnabled = enabled
        defaults.set(enabled, forKey: tiboRemindersKey)
        if enabled {
            lastMessage = "已开启 Tibo 重置提醒"
            lastMessageIsError = false
            prepareNotifications()
        } else {
            lastMessage = "已关闭 Tibo 重置提醒"
            lastMessageIsError = false
        }
    }

    func setLowQuotaAlerts(_ enabled: Bool) {
        lowQuotaAlertsEnabled = enabled
        defaults.set(enabled, forKey: lowQuotaAlertsKey)
        if enabled {
            prepareNotifications()
        }
    }

    func setGlobalHotkey(_ enabled: Bool) {
        globalHotkeyEnabled = enabled
        defaults.set(enabled, forKey: globalHotkeyKey)
        onGlobalHotkeyChanged?(enabled)
    }

    private func checkLowQuotaNotification() {
        guard lowQuotaAlertsEnabled, notificationAuthorized, let active = activeAccount, !active.needsRelogin else { return }
        let rem = active.headlineRemaining ?? 100
        guard rem <= 10 || active.fiveHourRemaining == 0 || active.weeklyRemaining == 0 else { return }
        let resetAnchor = Int(active.fiveHourResetsAt ?? active.weeklyResetsAt ?? 0)
        let key = "low|\(active.uniqueID)|\(resetAnchor)"
        guard !notifiedLowQuotaKeys.contains(key) else { return }

        let content = UNMutableNotificationContent()
        content.title = "\(active.displayName) 额度告急（剩余 \(rem)%）"
        if let rec = recommendedSwitchAccount, let recRem = rec.headlineRemaining {
            content.body = "推荐切换到 \(rec.displayName)（剩余 \(recRem)%），打开 Lumo CodexDeck 可一键切换"
        } else {
            content.body = "当前账号即将耗尽额度，请留意重置时间"
        }
        content.sound = .default
        addTiboNotification(id: key, content: content)
        notifiedLowQuotaKeys.removeAll { $0 == key }
        notifiedLowQuotaKeys.append(key)
        if notifiedLowQuotaKeys.count > 30 {
            notifiedLowQuotaKeys = Array(notifiedLowQuotaKeys.suffix(30))
        }
        defaults.set(notifiedLowQuotaKeys, forKey: notifiedLowQuotaKeysKey)
    }

    private func processTiboNotifications(previous: TiboStatus?, current: TiboStatus?) {
        guard tiboRemindersEnabled, notificationAuthorized, let current else { return }

        // A newly confirmed global reset (persisted across launches via tiboLastResetID).
        let storedResetID = defaults.string(forKey: tiboLastResetIDKey)
        let previousResetID = (previous?.lastResetID?.isEmpty == false) ? previous?.lastResetID : storedResetID
        if let currentResetID = current.lastResetID, !currentResetID.isEmpty {
            if let previousResetID, !previousResetID.isEmpty, previousResetID != currentResetID {
                let key = "reset|\(currentResetID)"
                if !notifiedTiboKeys.contains(key) {
                    let content = UNMutableNotificationContent()
                    content.title = "Tibo 全员重置已生效"
                    var body = "所有符合条件的 Codex / ChatGPT 额度已回满"
                    if let at = current.lastResetAt {
                        body += " · \(AppFormat.longDateTime(at))"
                    }
                    content.body = body
                    content.sound = .default
                    addTiboNotification(id: key, content: content)
                    markTiboNotified(key)
                }
            }
            defaults.set(currentResetID, forKey: tiboLastResetIDKey)
        }

        // A fresh Tibo promise for the next global reset.
        if current.isPromised {
            let identity = current.promiseURL ?? current.promiseQuote ?? "promise"
            let key = "promise|\(identity)"
            if !notifiedTiboKeys.contains(key) {
                let content = UNMutableNotificationContent()
                content.title = "Tibo 已预告全员重置"
                var body = TiboService.cleanQuote(current.promiseQuote)
                if let deadline = current.windowTargetAt ?? current.windowEnd {
                    let when = AppFormat.longDateTime(deadline)
                    body += (body.isEmpty ? "" : "\n") + "预计 \(when) 前到账（\(TiboService.deadlineDescription(deadline, now: Date()))）"
                } else if let p = current.probability24 {
                    body += (body.isEmpty ? "" : "\n") + "未来 24 小时重置概率 \(p)%"
                }
                content.body = body
                content.sound = .default
                addTiboNotification(id: key, content: content)
                markTiboNotified(key)
            }
        } else if current.teaseActive, let quote = current.teaseQuote, !TiboService.cleanQuote(quote).isEmpty {
            let identity = current.teaseURL ?? quote
            let key = "tease|\(identity)"
            if !notifiedTiboKeys.contains(key) {
                let content = UNMutableNotificationContent()
                content.title = "Tibo 有动静：疑似重置信号"
                content.body = TiboService.cleanQuote(quote)
                content.sound = .default
                addTiboNotification(id: key, content: content)
                markTiboNotified(key)
            }
        }
    }

    private func addTiboNotification(id: String, content: UNMutableNotificationContent) {
        let request = UNNotificationRequest(identifier: id, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }

    private func markTiboNotified(_ key: String) {
        notifiedTiboKeys.removeAll { $0 == key }
        notifiedTiboKeys.append(key)
        if notifiedTiboKeys.count > 40 {
            notifiedTiboKeys = Array(notifiedTiboKeys.suffix(40))
        }
        defaults.set(notifiedTiboKeys, forKey: notifiedTiboKeysKey)
    }

    func openExternalURL(_ string: String?) {
        guard let string, let url = URL(string: string) else { return }
        NSWorkspace.shared.open(url)
    }

    // MARK: - Switching

    func switchAccount(_ account: AccountInfo, skipBusyConfirmation: Bool = false) {
        guard !isSwitching, loginKind == nil else { return }
        if account.needsRelogin {
            beginRelogin(account)
            return
        }
        guard !account.active else { return }

        // 防误打断守卫：桌面端正在流式执行任务（近 8 秒内会话文件仍在写入）时，先弹窗确认避免误砍进行中的 Agent 任务
        if !skipBusyConfirmation,
           usageMode == .desktop,
           chatGPTRunning(),
           NSApp != nil,
           SeamlessSwitchEngine.isAnySessionBusy(quietSeconds: 8) {
            guard !isPresentingModalAlert else { return }
            isPresentingModalAlert = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                defer { self.isPresentingModalAlert = false }
                let alert = NSAlert()
                alert.messageText = "检测到 Codex 正在执行任务"
                alert.informativeText = self.isSeamlessHotSwitchActive
                    ? "当前有对话/任务正在运行，现在热切到 \(account.displayName) 会中断正在生成的这一轮，确定立即切换吗？"
                    : "当前有对话/任务正在运行，现在切到 \(account.displayName) 可能会打断当前任务，确定立即切换吗？"
                alert.alertStyle = .warning
                alert.addButton(withTitle: "暂不切换")
                alert.addButton(withTitle: "仍要立即切换")
                NSApp.activate(ignoringOtherApps: true)
                if alert.runModal() == .alertSecondButtonReturn {
                    self.switchAccount(account, skipBusyConfirmation: true)
                }
            }
            return
        }

        let target = account.switchKey
        let targetName = account.displayName
        let wasRunning = chatGPTRunning()
        refreshRuntimeState()

        invalidateAccountReads()
        isSwitching = true
        switchingTarget = target
        clearTransientTitle()
        lastMessage = nil
        lastMessageIsError = false
        refreshError = nil

        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result {
                _ = try self.performSwitch(target, 130)
                return Result { try self.fetchAccounts(false, 10) }
            }
            DispatchQueue.main.async {
                let message: String
                switch result {
                case .failure(let error):
                    message = error.localizedDescription
                case .success(.failure(let error)):
                    message = "切换命令已执行，无法核实当前账号：\(error.localizedDescription)"
                case .success(.success(let fresh)):
                    self.applyAccounts(fresh)
                    if account.isVerifiedActive(in: fresh) {
                        self.finishSwitchSuccess(targetName: targetName, wasRunning: wasRunning)
                        return
                    }
                    message = "当前账号与目标账号不一致，请刷新后核对。"
                }
                self.lastMessage = "切换未确认：\(AppFormat.shortMessage(message))"
                self.lastMessageIsError = true
                self.finishAccountOperation()
                self.showAlert(title: "未能确认账号切换", message: message)
            }
        }
    }

    private func finishAccountOperation() {
        switchingTarget = nil
        isSwitching = false
        refreshFromAPI(userInitiated: false)
    }

    private func finishSwitchSuccess(targetName: String, wasRunning: Bool) {
        lastMessageIsError = false
        if usageMode == .cli {
            lastMessage = cliInfo.hasCodext
                ? "已切到 \(targetName)（CLI 已同步，codext 直接生效）"
                : "已切到 \(targetName)（CLI 已同步，新开终端会话生效）"
            showTransientTitle("CLI 已切到 \(targetName)")
            finishAccountOperation()
            return
        }

        // 无感免重启通道：当桌面端已连入本机官方 WebSocket app-server 时，仅静默热重启后台服务（~2 秒），
        // 客户端窗口完全不关闭、不闪烁，自动重连新后端立即切换账号与额度！
        if seamlessModeEnabled && isDesktopAttachedToSeamless() {
            seamlessEngineState = .switching
            lastMessage = "已切到 \(targetName)，正在无感热重载后端（不重启窗口）…"
            showTransientTitle("⚡ 无感切号中…")
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                guard let self else { return }
                let res = Result { try self.hotRestartBackend() }
                DispatchQueue.main.async {
                    switch res {
                    case .success:
                        self.seamlessEngineState = .ready(port: self.seamlessEngine.port)
                        self.lastMessage = "⚡ 已无感切到 \(targetName)（窗口未重启，自动重连生效）"
                        self.lastMessageIsError = false
                        self.showTransientTitle("⚡ 已无感切到 \(targetName)")
                    case .failure(let error):
                        self.seamlessEngineState = .failed(AppFormat.shortMessage(error.localizedDescription))
                        self.lastMessage = "已切到 \(targetName)，热重载失败：\(AppFormat.shortMessage(error.localizedDescription))"
                        self.lastMessageIsError = true
                    }
                    self.finishAccountOperation()
                }
            }
            return
        }

        // 已开启「免重启无感切号」，但当前 Codex 窗口是用户从 Dock 以普通模式打开的（未连入无感通道）：
        // 绝不静默强杀用户窗口！改为清晰弹窗让用户决定「不重启」还是「重启一次并接入无感通道」。
        if seamlessModeEnabled && !isDesktopAttachedToSeamless() && wasRunning {
            if NSApp != nil, !isPresentingModalAlert {
                isPresentingModalAlert = true
                lastMessage = "已切到 \(targetName)（当前 Codex 处于普通模式，待确认是否重启接入无感）"
                showTransientTitle("已切到 \(targetName)")
                finishAccountOperation()
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    defer { self.isPresentingModalAlert = false }
                    let alert = NSAlert()
                    alert.messageText = "已切到 \(targetName)，需要重启一次生效"
                    alert.informativeText = "你当前打开的 Codex 是普通模式（未连入无感通道），为避免打断进行中的任务已暂未自动重启。\n\n选择「重启一次并接入无感」后，今后每次切号将不再重启客户端。"
                    alert.alertStyle = .informational
                    alert.addButton(withTitle: "稍后手动处理")
                    alert.addButton(withTitle: "重启一次并接入无感")
                    NSApp.activate(ignoringOtherApps: true)
                    if alert.runModal() == .alertSecondButtonReturn {
                        self.activateSeamlessDesktopChannel(restartIfAlreadyRunning: true)
                    }
                }
            } else {
                lastMessage = "已切换到 \(targetName)（当前 Codex 处于普通模式，未自动重启）"
                showTransientTitle("已切到 \(targetName)")
                finishAccountOperation()
            }
            return
        }

        let shouldRestart = autoRestart && wasRunning

        if shouldRestart {
            lastMessage = "已切换到 \(targetName)，正在重启 ChatGPT…"
            showTransientTitle("重启 ChatGPT…")
            restartChatGPT { [weak self] didRestart, error in
                guard let self else { return }
                if let error {
                    self.lastMessage = "已切换到 \(targetName)，但重启 ChatGPT 失败"
                    self.lastMessageIsError = true
                    self.showTransientTitle("已切到 \(targetName)")
                    self.showAlert(title: "账号已切换，但重启 ChatGPT 失败", message: error.localizedDescription)
                } else if didRestart {
                    self.lastMessage = "已切换到 \(targetName)，ChatGPT 已自动重启"
                    self.showTransientTitle("已切到 \(targetName)")
                } else {
                    self.lastMessage = "已切换到 \(targetName)"
                    self.showTransientTitle("已切到 \(targetName)")
                }
                self.finishAccountOperation()
            }
        } else {
            lastMessage = wasRunning ? "已切换到 \(targetName)（未自动重启 ChatGPT）" : "已切换到 \(targetName)"
            showTransientTitle("已切到 \(targetName)")
            finishAccountOperation()
        }
    }

    // MARK: - Seamless No-Restart Mode & Safe Auto-Relay (Anti-Ban Guardrails)

    var isSeamlessHotSwitchActive: Bool {
        seamlessModeEnabled && isDesktopAttachedToSeamless()
    }

    /// 一键开关「免重启无感切号 + 额度耗尽自动安全接力」：
    /// - 开启时若检测到 ChatGPT/Codex 桌面端已在运行，先弹出清晰提示征求确认（提前告知仅这一次会重启客户端接入通道，避免正在运行的任务被打断）；
    /// - 确认接入后同时激活无感通道 + 安全自动接力（≤5% 且任务空闲 + 冷却限频防风控），无需再配第二个开关。
    func setSeamlessModeEnabled(_ enabled: Bool, skipConfirmation: Bool = false) {
        if !enabled {
            seamlessModeEnabled = false
            autoRelayEnabled = false
            cachedSeamlessAttached = false
            defaults.set(false, forKey: seamlessModeEnabledKey)
            defaults.set(false, forKey: autoRelayEnabledKey)
            autoRelayStatusText = nil
            seamlessEngine.stopServer()
            seamlessEngineState = .inactive
            lastMessage = "已关闭免重启无感切号与自动接力"
            lastMessageIsError = false
            return
        }

        let desktopRunning = chatGPTRunning()
        if desktopRunning && !isDesktopAttachedToSeamless() && !skipConfirmation && NSApp != nil {
            guard !isPresentingModalAlert else { return }
            isPresentingModalAlert = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                defer { self.isPresentingModalAlert = false }
                let alert = NSAlert()
                alert.messageText = "开启免重启无感切号需要重启一次 Codex"
                alert.informativeText = """
                首次接入本地无感通道会重启一次当前运行中的 ChatGPT / Codex 桌面端（如有正在生成的任务请先保存或等其完成）。

                接入完成后：
                • 以后每次切换账号都将零重启客户端、不关窗口直接生效
                • 额度 ≤5% 且任务空闲时自动安全接力切号（内置冷却限频防风控）
                """
                alert.alertStyle = .informational
                alert.addButton(withTitle: "立即重启并接入")
                alert.addButton(withTitle: "暂不开启")

                NSApp.activate(ignoringOtherApps: true)
                let resp = alert.runModal()
                if resp == .alertFirstButtonReturn {
                    self.commitEnableSeamlessAndRelay()
                }
            }
            return
        }

        commitEnableSeamlessAndRelay()
    }

    private func commitEnableSeamlessAndRelay() {
        seamlessModeEnabled = true
        autoRelayEnabled = true
        defaults.set(true, forKey: seamlessModeEnabledKey)
        defaults.set(true, forKey: autoRelayEnabledKey)
        prepareNotifications()
        activateSeamlessDesktopChannel(restartIfAlreadyRunning: true)
    }

    func setAutoRelayEnabled(_ enabled: Bool) {
        autoRelayEnabled = enabled
        defaults.set(enabled, forKey: autoRelayEnabledKey)
        if enabled {
            prepareNotifications()
            lastMessage = "已开启安全自动接力（剩余 ≤5% 且任务空闲时自动切换，限频防风控）"
            lastMessageIsError = false
            checkAutoRelayIfNeeded(now: Date())
        } else {
            autoRelayStatusText = nil
            lastMessage = "已关闭额度耗尽自动接力"
            lastMessageIsError = false
        }
    }

    func activateSeamlessDesktopChannel(restartIfAlreadyRunning: Bool = true) {
        guard seamlessModeEnabled else {
            openChatGPT()
            return
        }
        seamlessEngineState = .starting
        lastMessage = "正在启动官方本地 WebSocket 通道并连接桌面端…"
        lastMessageIsError = false
        seamlessEngine.launchDesktopWithSeamlessChannel(restartIfAlreadyRunning: restartIfAlreadyRunning) { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let port):
                self.cachedSeamlessAttached = true
                self.seamlessEngineState = .ready(port: port)
                self.isChatGPTRunning = true
                self.lastMessage = "⚡ 无感切号与安全自动接力已开启（以后切号不再重启客户端）"
                self.lastMessageIsError = false
                self.showTransientTitle("⚡ 无感切号已就绪", seconds: 2.6)
                self.checkAutoRelayIfNeeded(now: Date())
            case .failure(let error):
                self.seamlessEngineState = .failed(AppFormat.shortMessage(error.localizedDescription))
                self.lastMessage = "启动无感通道失败：\(AppFormat.shortMessage(error.localizedDescription))"
                self.lastMessageIsError = true
            }
        }
    }

    func checkAutoRelayIfNeeded(now: Date = Date()) {
        let relayActive = autoRelayEnabled || seamlessModeEnabled
        guard relayActive, hasLoadedAccountsOnce, !isSwitching, !isRefreshing, !isWakingUp, loginKind == nil else {
            return
        }
        // 仅在无感通道就绪或 CLI 模式下执行自动接力，绝不粗暴强杀用户正在操作的桌面端窗口
        let canSwitchWithoutDisruptingWindow = (usageMode == .cli) || isSeamlessHotSwitchActive
        guard canSwitchWithoutDisruptingWindow else {
            if let active = effectiveActiveAccount, (active.headlineRemaining ?? 100) <= 5 {
                autoRelayStatusText = "当前账号已耗尽，请点「接入通道」开启免重启无感切号，或手动切换备用号"
            }
            return
        }

        let busy = sessionBusyChecker()
        let decision = SeamlessSwitchEngine.evaluateAutoRelay(
            enabled: relayActive,
            accounts: accounts,
            recentRelayTimestamps: autoRelayTimestamps,
            sessionBusy: busy,
            now: now,
            strategy: autoRelayStrategy,
            preferredAccountKey: preferredAccountKey,
            activeAccountKeyOverride: effectiveActiveAccount?.uniqueID
        )
        switch decision {
        case .notNeeded:
            autoRelayStatusText = nil
        case .blocked(let reason):
            autoRelayStatusText = reason
        case .shouldRelay(let target, let reason):
            let nowTs = now.timeIntervalSince1970
            autoRelayTimestamps.append(nowTs)
            autoRelayTimestamps = autoRelayTimestamps.filter { nowTs - $0 < 24 * 3600 }
            defaults.set(autoRelayTimestamps, forKey: autoRelayTimestampsKey)
            autoRelayStatusText = "\(AppFormat.time(now)) 已自动安全接力 → \(target.displayName)"

            if notificationAuthorized {
                let content = UNMutableNotificationContent()
                content.title = "⚡ 额度用完，已自动切到 \(target.displayName)"
                content.body = "\(reason) · 备用号剩余 \(target.headlineRemaining ?? 0)%，回到 Codex 点重试或继续对话即可无缝接续"
                content.sound = .default
                addTiboNotification(id: "autorelay|\(Int(nowTs))", content: content)
            }
            switchAccount(target, skipBusyConfirmation: true)
        }
    }

    // MARK: - Device login (bind new / re-login expired)

    func beginAddAccount() {
        guard loginKind == nil, !isSwitching else { return }
        startLogin(.add)
    }

    func beginRelogin(_ account: AccountInfo) {
        guard loginKind == nil, !isSwitching else { return }
        startLogin(.relogin(email: account.email,
                            displayName: account.displayName,
                            alias: account.alias,
                            number: account.number))
    }

    func retryLogin() {
        guard let kind = loginKind, loginStage == .failed, !isSwitching else { return }
        startLogin(kind, preservePrevious: true)
    }

    func cancelLogin() {
        guard loginKind != nil, loginStage != .finishing else { return }
        loginGeneration += 1
        loginSession?.cancel()
        loginSession = nil
        loginKind = nil
        loginCode = nil
        loginError = nil
        loginStage = .starting
        loginCopied = false
        loginWasChatGPTRunning = false
        loginPreviousActiveSwitchKey = nil
        loginPreviousActiveAccountKey = nil
        loginPreviousActiveDisplayName = nil
        loginTargetWasActive = false
        loginCopiedWork?.cancel()
        finishAccountOperation()
        lastMessage = "已取消登录"
        lastMessageIsError = false
    }

    func openLoginPage() {
        if let url = URL(string: DeviceLoginSession.deviceURL) {
            NSWorkspace.shared.open(url)
        }
    }

    func copyLoginCode() {
        guard let code = loginCode else { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(code, forType: .string)
        loginCopied = true
        loginCopiedWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.loginCopied = false }
        loginCopiedWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.8, execute: work)
    }

    /// 记录登录前的原活跃账号上下文（不启动外部进程），便于登录后恢复原账号及单元测试。
    func prepareLoginContext(for kind: LoginKind) {
        let prev = activeAccount
        loginPreviousActiveSwitchKey = prev?.switchKey
        loginPreviousActiveAccountKey = prev?.accountKey
        loginPreviousActiveDisplayName = prev?.displayName
        switch kind {
        case .add:
            loginTargetWasActive = false
        case .relogin(let email, _, _, _):
            loginTargetWasActive = prev.map { $0.email.caseInsensitiveCompare(email) == .orderedSame } ?? false
        }
    }

    private func startLogin(_ kind: LoginKind, preservePrevious: Bool = false) {
        invalidateAccountReads()
        loginGeneration += 1
        loginSession?.cancel()
        if !preservePrevious {
            prepareLoginContext(for: kind)
        }
        loginKind = kind
        loginStage = .starting
        loginCode = nil
        loginError = nil
        loginCopied = false
        loginCopiedWork?.cancel()
        clearTransientTitle()
        lastMessage = nil
        lastMessageIsError = false
        refreshError = nil
        loginWasChatGPTRunning = !CodexService.runningChatGPTApps().isEmpty
        refreshRuntimeState()

        let session = DeviceLoginSession()
        loginSession = session
        session.onCode = { [weak self, weak session] code, urlString in
            guard let self, let session, self.loginSession === session else { return }
            self.loginCode = code
            self.loginStage = .waitingApproval
            self.loginError = nil
            if let url = URL(string: urlString) {
                NSWorkspace.shared.open(url)
            }
        }
        session.onFinished = { [weak self, weak session] outcome in
            guard let self, let session, self.loginSession === session else { return }
            self.handleLoginOutcome(outcome, kind: kind)
        }
        session.start()
    }

    private func handleLoginOutcome(_ outcome: DeviceLoginOutcome, kind: LoginKind) {
        loginSession = nil
        switch outcome {
        case .cancelled:
            loginKind = nil
            loginCode = nil
            loginError = nil
            loginStage = .starting
            loginCopied = false
            loginPreviousActiveSwitchKey = nil
            loginPreviousActiveAccountKey = nil
            loginPreviousActiveDisplayName = nil
            loginTargetWasActive = false
            finishAccountOperation()
        case .failure(let message):
            loginStage = .failed
            loginError = AppFormat.shortMessage(message)
            loginCopied = false

        case .success:
            loginStage = .finishing
            loginError = nil
            finishLoginSuccess(kind: kind)
        }
    }

    /// 供登录流程与单元测试调用：绑定/重登完成后，若此前已有其他使用中的活跃账号，自动恢复保持原账号不默默切走。
    func finishLoginSuccess(kind: LoginKind) {
        let wasRunning = loginWasChatGPTRunning
        let generation = loginGeneration
        let prevSwitchKey = loginPreviousActiveSwitchKey
        let prevAccountKey = loginPreviousActiveAccountKey
        let prevDisplayName = loginPreviousActiveDisplayName
        let targetWasActive = loginTargetWasActive

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            var fetched = (try? self.fetchAccounts(false, 10)) ?? []
            if let active = fetched.first(where: { $0.active }),
               active.alias == nil || active.alias?.isEmpty == true {
                let existingAliases = Set(fetched.compactMap { $0.alias?.lowercased() })
                var candidate = active.number
                while existingAliases.contains("account\(candidate)") {
                    candidate += 1
                }
                let alias = "account\(candidate)"
                let selector = active.accountKey ?? active.email
                _ = try? CodexService.setAlias(alias, for: selector)
                if let refreshed = try? self.fetchAccounts(false, 10) {
                    fetched = refreshed
                }
            }

            let loggedInAccount = fetched.first(where: { $0.active })
            var restoredPrevious = false
            if let loggedIn = loggedInAccount,
               !targetWasActive,
               let restoreKey = prevSwitchKey, !restoreKey.isEmpty {
                let isSameAccount: Bool = {
                    if let pk = prevAccountKey, !pk.isEmpty, let lk = loggedIn.accountKey, !lk.isEmpty {
                        return pk == lk
                    }
                    return restoreKey.caseInsensitiveCompare(loggedIn.switchKey) == .orderedSame
                }()
                let previousStillExists = fetched.contains { acc in
                    if let pk = prevAccountKey, !pk.isEmpty { return acc.accountKey == pk }
                    return acc.switchKey.caseInsensitiveCompare(restoreKey) == .orderedSame
                }
                if !isSameAccount && previousStillExists {
                    if (try? self.performSwitch(restoreKey, 30)) != nil {
                        if let restored = try? self.fetchAccounts(false, 10), !restored.isEmpty {
                            fetched = restored
                        }
                        restoredPrevious = true
                    }
                }
            }

            DispatchQueue.main.async { [weak self] in
                guard let self, self.loginGeneration == generation else { return }
                self.loginKind = nil
                self.loginCode = nil
                self.loginStage = .starting
                self.loginError = nil
                self.loginCopied = false
                self.loginWasChatGPTRunning = false
                self.loginPreviousActiveSwitchKey = nil
                self.loginPreviousActiveAccountKey = nil
                self.loginPreviousActiveDisplayName = nil
                self.loginTargetWasActive = false
                self.loginCopiedWork?.cancel()
                if !fetched.isEmpty {
                    self.applyAccounts(fetched)
                }

                guard let loggedIn = loggedInAccount else {
                    self.lastMessage = "登录成功，但未能读取账号"
                    self.lastMessageIsError = true
                    self.finishAccountOperation()
                    return
                }

                var message: String
                var isError = false
                switch kind {
                case .add:
                    message = "已绑定 \(loggedIn.displayName)（\(loggedIn.email)）"
                    self.showTransientTitle("已绑定 \(loggedIn.displayName)")
                case .relogin(let email, let displayName, _, _):
                    if loggedIn.email.caseInsensitiveCompare(email) == .orderedSame {
                        message = "\(displayName) 已重新登录"
                        self.showTransientTitle("\(displayName) 已重登")
                    } else {
                        message = "登录的是 \(loggedIn.email)，与 \(email) 不一致，已存为 \(loggedIn.displayName)"
                        isError = true
                        self.showTransientTitle("已绑定 \(loggedIn.displayName)")
                    }
                }

                // 若新增/重登的是非当前账号并已自动恢复原活跃账号：绝不打断/重启正在运行的 Codex！
                if restoredPrevious {
                    let keptName = prevDisplayName ?? (fetched.first(where: { $0.active })?.displayName ?? "原账号")
                    self.lastMessage = message + "（继续保持使用 \(keptName)，如需使用请点切换）"
                    self.lastMessageIsError = isError
                    self.finishAccountOperation()
                    return
                }

                self.lastMessage = message
                self.lastMessageIsError = isError

                if !isError && self.usageMode == .desktop && wasRunning {
                    if self.seamlessModeEnabled && self.isDesktopAttachedToSeamless() {
                        // 无感通道已激活：绑定/重登完成后仅热重载后端，绝不重启桌面窗口
                        self.isSwitching = true
                        self.seamlessEngineState = .switching
                        self.lastMessage = message + "，正在无感热重载后端…"
                        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                            guard let self else { return }
                            let res = Result { try self.hotRestartBackend() }
                            DispatchQueue.main.async {
                                switch res {
                                case .success:
                                    self.seamlessEngineState = .ready(port: self.seamlessEngine.port)
                                    self.lastMessage = "⚡ " + message + "（窗口未重启，已自动生效）"
                                    self.lastMessageIsError = false
                                case .failure(let error):
                                    self.seamlessEngineState = .failed(AppFormat.shortMessage(error.localizedDescription))
                                    self.lastMessage = message + "，热重载失败：\(AppFormat.shortMessage(error.localizedDescription))"
                                    self.lastMessageIsError = true
                                }
                                self.finishAccountOperation()
                            }
                        }
                    } else if self.seamlessModeEnabled {
                        // 无感模式已开但桌面端是普通模式打开的：绝不静默强杀窗口
                        self.lastMessage = message + "（当前 Codex 为普通模式，未自动重启）"
                        self.finishAccountOperation()
                    } else if self.autoRestart {
                        self.isSwitching = true
                        self.lastMessage = message + "，正在重启 ChatGPT…"
                        self.restartChatGPT { [weak self] didRestart, error in
                            guard let self else { return }
                            if let error {
                                self.lastMessage = message + "，但重启 ChatGPT 失败"
                                self.lastMessageIsError = true
                                self.showAlert(title: "登录已保存，但重启 ChatGPT 失败", message: error.localizedDescription)
                            } else if didRestart {
                                self.lastMessage = message + "，ChatGPT 已自动重启"
                            } else {
                                self.lastMessage = message
                            }
                            self.finishAccountOperation()
                        }
                    } else {
                        self.finishAccountOperation()
                    }
                } else {
                    self.finishAccountOperation()
                }
            }
        }
    }

    // MARK: - Settings & actions

    func setAutoRestart(_ enabled: Bool) {
        autoRestart = enabled
        defaults.set(enabled, forKey: autoRestartKey)
    }

    func setUsageMode(_ mode: UsageMode) {
        guard usageMode != mode else { return }
        usageMode = mode
        defaults.set(mode.rawValue, forKey: usageModeKey)
        refreshRuntimeState()
        lastMessage = nil
        lastMessageIsError = false
    }

    // MARK: - Account management (rename / remove / reset credit)

    func promptRenameAccount(_ account: AccountInfo) {
        guard !isSwitching, loginKind == nil, NSApp != nil else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            let alert = NSAlert()
            alert.messageText = "重命名账号备注"
            alert.informativeText = "为 \(account.email) 设置便于识别的别名（留空则清除别名）："
            alert.addButton(withTitle: "保存")
            alert.addButton(withTitle: "取消")

            let input = NSTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
            input.stringValue = account.alias ?? ""
            input.placeholderString = "例如：主力号、工作号"
            alert.accessoryView = input
            NSApp.activate(ignoringOtherApps: true)
            alert.window.initialFirstResponder = input

            if alert.runModal() == .alertFirstButtonReturn {
                let newAlias = input.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
                let selector = account.accountKey ?? account.switchKey
                self.invalidateAccountReads()
                DispatchQueue.global(qos: .userInitiated).async {
                    let result = Result {
                        _ = try CodexService.setAlias(newAlias, for: selector)
                        return try self.fetchAccounts(false, 10)
                    }
                    DispatchQueue.main.async {
                        switch result {
                        case .success(let fresh):
                            self.applyAccounts(fresh)
                            self.lastMessage = newAlias.isEmpty ? "已清除 \(account.email) 的别名" : "已将备注修改为「\(newAlias)」"
                            self.lastMessageIsError = false
                        case .failure(let error):
                            self.lastMessage = "修改备注失败：\(AppFormat.shortMessage(error.localizedDescription))"
                            self.lastMessageIsError = true
                            self.showAlert(title: "修改备注失败", message: error.localizedDescription)
                        }
                    }
                }
            }
        }
    }

    func promptRemoveAccount(_ account: AccountInfo) {
        guard !isSwitching, loginKind == nil, NSApp != nil else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            let alert = NSAlert()
            alert.messageText = "确认移除账号 \(account.displayName)？"
            alert.informativeText = "将从本地档案中移除 \(account.email)（不会注销网页端，可随时重新绑定）。"
            alert.alertStyle = .warning
            alert.addButton(withTitle: "移除")
            alert.addButton(withTitle: "取消")
            NSApp.activate(ignoringOtherApps: true)

            if alert.runModal() == .alertFirstButtonReturn {
                let selector = account.accountKey ?? account.switchKey
                self.invalidateAccountReads()
                DispatchQueue.global(qos: .userInitiated).async {
                    let result = Result {
                        _ = try CodexService.removeAccount(selector: selector)
                        return try self.fetchAccounts(false, 10)
                    }
                    DispatchQueue.main.async {
                        switch result {
                        case .success(let fresh):
                            self.applyAccounts(fresh)
                            self.lastMessage = "已移除 \(account.displayName)"
                            self.lastMessageIsError = false
                        case .failure(let error):
                            self.lastMessage = "移除失败：\(AppFormat.shortMessage(error.localizedDescription))"
                            self.lastMessageIsError = true
                            self.showAlert(title: "移除账号失败", message: error.localizedDescription)
                        }
                    }
                }
            }
        }
    }

    func promptRedeemResetCredit(_ account: AccountInfo) {
        guard !isSwitching, loginKind == nil, account.resetCredits > 0, NSApp != nil else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            let alert = NSAlert()
            alert.messageText = "使用重置卡回满 \(account.displayName)？"
            alert.informativeText = "当前可用重置卡 \(account.resetCredits) 张，将消耗最早过期的一张立即恢复额度。"
            alert.alertStyle = .informational
            alert.addButton(withTitle: "立即激活")
            alert.addButton(withTitle: "取消")
            NSApp.activate(ignoringOtherApps: true)

            if alert.runModal() == .alertFirstButtonReturn {
                let selector = account.accountKey ?? account.switchKey
                self.invalidateAccountReads()
                self.lastMessage = "正在激活 \(account.displayName) 的重置卡…"
                self.lastMessageIsError = false
                DispatchQueue.global(qos: .userInitiated).async {
                    let result = Result { try CodexService.redeemResetCredit(for: selector) }
                    DispatchQueue.main.async {
                        switch result {
                        case .success:
                            self.lastMessage = "\(account.displayName) 重置卡已激活，正在刷新额度…"
                            self.lastMessageIsError = false
                            self.refreshFromAPI(userInitiated: false)
                        case .failure(let error):
                            self.lastMessage = "激活失败：\(AppFormat.shortMessage(error.localizedDescription))"
                            self.lastMessageIsError = true
                            self.showAlert(title: "激活重置卡失败", message: error.localizedDescription)
                        }
                    }
                }
            }
        }
    }

    func openCodexCLI() {
        refreshRuntimeState()
        guard cliInfo.isInstalled else {
            showMissingCLIAlert()
            return
        }
        _ = CodexService.openTerminalWithCLI(preferCodext: true)
    }

    private func showMissingCLIAlert() {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            let installCmd = "npm install -g @loongphy/codext"
            let alert = NSAlert()
            alert.messageText = "未检测到 Codex CLI"
            alert.informativeText = """
            当前未在本机找到 codex 或 codext。
            推荐安装支持免重启热切号的 codext：
            \(installCmd)

            （如需官方原版：npm install -g @openai/codex）
            """
            alert.alertStyle = .informational
            alert.addButton(withTitle: "在终端中打开安装指引")
            alert.addButton(withTitle: "复制安装命令")
            alert.addButton(withTitle: "取消")

            let handleResponse: (NSApplication.ModalResponse) -> Void = { response in
                if response == .alertFirstButtonReturn {
                    _ = CodexService.openTerminalWithCLI(preferCodext: true)
                } else if response == .alertSecondButtonReturn {
                    let pb = NSPasteboard.general
                    pb.clearContents()
                    pb.setString(installCmd, forType: .string)
                    self.lastMessage = "已复制安装命令：\(installCmd)"
                    self.lastMessageIsError = false
                }
            }

            NSApp.activate(ignoringOtherApps: true)
            handleResponse(alert.runModal())
        }
    }

    func setAutoCheckUpdates(_ enabled: Bool) {
        autoCheckUpdates = enabled
        defaults.set(enabled, forKey: autoCheckUpdatesKey)
        if enabled {
            checkForUpdates(userInitiated: false)
        }
    }

    // MARK: - Daily Scheduled Auto Wake-Up

    var dailyWakeUpTimeFormatted: String {
        String(format: "%02d:%02d", dailyWakeUpHour, dailyWakeUpMinute)
    }

    var nextWakeUpLabel: String {
        WakeUpService.nextScheduleLabel(
            hour: dailyWakeUpHour,
            minute: dailyWakeUpMinute,
            lastRunDayKey: dailyWakeUpLastDayKey,
            now: now
        )
    }

    func setDailyWakeUpEnabled(_ enabled: Bool) {
        dailyWakeUpEnabled = enabled
        defaults.set(enabled, forKey: dailyWakeUpEnabledKey)
        if enabled {
            prepareNotifications()
            // 刚打开开关时，如果今天设定时刻已经过去，先记为今日跳过（让用户从容调时间，明早准时触发，或随时手点「立即唤醒」），
            // 避免用户在上午打开开关打算改时间时瞬间意外触发一次唤醒。
            let currentNow = Date()
            var comps = Calendar.current.dateComponents([.year, .month, .day], from: currentNow)
            comps.hour = dailyWakeUpHour
            comps.minute = dailyWakeUpMinute
            comps.second = 0
            if let scheduled = Calendar.current.date(from: comps), currentNow >= scheduled {
                let todayKey = TokenStatsService.dayKey(for: currentNow)
                dailyWakeUpLastDayKey = todayKey
                defaults.set(todayKey, forKey: dailyWakeUpLastDayDefaultsKey)
            }
            lastMessage = "已开启每日 \(dailyWakeUpTimeFormatted) 自动唤醒（下次 \(nextWakeUpLabel)）"
            lastMessageIsError = false
        } else {
            lastMessage = "已关闭每日自动唤醒"
            lastMessageIsError = false
        }
    }

    func setDailyWakeUpTime(hour: Int, minute: Int) {
        let clampedH = max(0, min(23, hour))
        let clampedM = max(0, min(59, minute))
        dailyWakeUpHour = clampedH
        dailyWakeUpMinute = clampedM
        defaults.set(clampedH, forKey: dailyWakeUpHourKey)
        defaults.set(clampedM, forKey: dailyWakeUpMinuteKey)
        // 若用户把今天的时间改到未来时刻，清除今日已运行标记，使新时间今天仍能生效
        let currentNow = Date()
        var comps = Calendar.current.dateComponents([.year, .month, .day], from: currentNow)
        comps.hour = clampedH
        comps.minute = clampedM
        comps.second = 0
        if let scheduled = Calendar.current.date(from: comps), scheduled > currentNow,
           dailyWakeUpLastDayKey == TokenStatsService.dayKey(for: currentNow) {
            dailyWakeUpLastDayKey = nil
            defaults.removeObject(forKey: dailyWakeUpLastDayDefaultsKey)
        }
    }

    func setDailyWakeUpScope(_ scope: WakeUpTargetScope) {
        dailyWakeUpScope = scope
        defaults.set(scope.rawValue, forKey: dailyWakeUpScopeKey)
    }

    func checkScheduledWakeUp(now: Date = Date()) {
        guard hasLoadedAccountsOnce, !accounts.isEmpty, !isWakingUp, !isSwitching, loginKind == nil else { return }
        guard WakeUpService.shouldTriggerScheduledWakeUp(
            enabled: dailyWakeUpEnabled,
            hour: dailyWakeUpHour,
            minute: dailyWakeUpMinute,
            lastRunDayKey: dailyWakeUpLastDayKey,
            now: now
        ) else { return }
        triggerWakeUp(userInitiated: false, now: now)
    }

    func triggerWakeUpNow() {
        triggerWakeUp(userInitiated: true, now: Date())
    }

    func triggerWakeUp(userInitiated: Bool, now: Date = Date()) {
        guard !isWakingUp else { return }
        guard !accounts.isEmpty else {
            if userInitiated {
                lastMessage = "尚未绑定账号，无法执行唤醒"
                lastMessageIsError = true
            }
            return
        }
        isWakingUp = true
        let todayKey = TokenStatsService.dayKey(for: now)
        if !userInitiated {
            // 立即写入今日标记，防止 20 秒 tick 重入重复触发
            dailyWakeUpLastDayKey = todayKey
            defaults.set(todayKey, forKey: dailyWakeUpLastDayDefaultsKey)
        }
        let targetAccounts = accounts
        let scope = dailyWakeUpScope
        let skipActive = !userInitiated
        let runner = wakeUpRunner

        DispatchQueue.global(qos: .utility).async { [weak self] in
            let result = runner(targetAccounts, scope, skipActive)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.isWakingUp = false
                let timeStr = AppFormat.time(result.triggeredAt)
                let summary = "\(timeStr) \(result.shortSummary)"
                self.dailyWakeUpLastStatus = summary
                self.defaults.set(summary, forKey: self.dailyWakeUpLastStatusKey)

                if result.failedCount > 0 && result.succeededCount == 0 && result.skippedCount == 0 {
                    let firstErr = result.outcomes.first(where: { $0.errorMessage != nil })?.errorMessage ?? "唤醒失败"
                    self.lastMessage = "自动唤醒失败：\(firstErr)"
                    self.lastMessageIsError = true
                } else {
                    let prefix = userInitiated ? "已手动唤醒" : "今日自动唤醒完成"
                    self.lastMessage = "\(prefix)：\(result.shortSummary)"
                    self.lastMessageIsError = false
                    self.showTransientTitle("⚡ 额度已唤醒", seconds: 2.6)
                }

                // 定时唤醒完成后推送系统通知提醒今天额度已激活、可放心用掉
                if !userInitiated && self.notificationAuthorized {
                    let content = UNMutableNotificationContent()
                    content.title = "Codex 额度已自动唤醒"
                    if result.succeededCount > 0 {
                        let names = result.outcomes.filter { $0.succeeded && !$0.wasSkipped }.map(\.accountName).joined(separator: "、")
                        content.body = "已启动 \(names) 的 5 小时刷新倒计时，记得优先把本轮额度用掉"
                    } else if result.skippedCount > 0 {
                        content.body = "今日窗口已在倒计时中（\(result.shortSummary)），额度可随时使用"
                    } else {
                        content.body = "自动唤醒未成功（\(result.shortSummary)），可打开面板检查账号状态"
                    }
                    content.sound = .default
                    self.addTiboNotification(id: "wakeup|\(todayKey)", content: content)
                }

                // 唤醒成功后刷新一次真实 API 额度，让面板立即展示最新 5 小时倒计时
                if result.succeededCount > 0 {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
                        self?.refreshFromAPI(userInitiated: false)
                    }
                }
            }
        }
    }

    func checkForUpdates(userInitiated: Bool) {
        guard !isCheckingUpdate, !isDownloadingUpdate, !isInstallingUpdate else { return }

        // 若新版本已经静默下载校验完毕，用户点击即刻重启安装。
        if userInitiated, let info = pendingUpdateInfo {
            applyReadyUpdate(info)
            return
        }
        if userInitiated, let asset = pendingUpdateAsset, let version = availableUpdateVersion {
            downloadUpdate(version: version, asset: asset, applyImmediately: true)
            return
        }

        isCheckingUpdate = true
        lastUpdateCheck = Date()
        if userInitiated {
            updateStatusText = "正在检查更新…"
        }
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let result = Result { try UpdateService.checkForUpdates() }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.isCheckingUpdate = false
                switch result {
                case .success(let outcome):
                    switch outcome {
                    case .notConfigured:
                        self.availableUpdateVersion = nil
                        self.pendingUpdateAsset = nil
                        self.updateStatusText = userInitiated ? "暂未配置更新源" : nil
                    case .upToDate(let current):
                        self.availableUpdateVersion = nil
                        self.readyUpdateVersion = nil
                        self.readyUpdateNotes = nil
                        self.updateBannerDismissed = false
                        self.pendingUpdateAsset = nil
                        self.pendingUpdateInfo = nil
                        self.updateStatusText = userInitiated ? "已是最新版 v\(current)" : nil
                    case .available(_, let manifest, let asset):
                        self.availableUpdateVersion = manifest.version
                        self.pendingUpdateAsset = asset
                        // 发现新版本后自动在后台静默下载并校验，准备好随时点击更新或下次启动自动更新。
                        self.downloadUpdate(version: manifest.version,
                                            asset: asset,
                                            releaseNotes: manifest.releaseNotes,
                                            applyImmediately: false)
                    }
                case .failure(let error):
                    self.updateStatusText = userInitiated ? "检查失败" : nil
                    if userInitiated {
                        self.showAlert(title: "检查更新失败", message: error.localizedDescription)
                    }
                }
            }
        }
    }

    private func downloadUpdate(version: String,
                                asset: UpdateManifest.PlatformAsset,
                                releaseNotes: String? = nil,
                                applyImmediately: Bool) {
        guard !isDownloadingUpdate else { return }
        isDownloadingUpdate = true
        updateStatusText = "正在自动下载 v\(version)…"
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let result = Result {
                try UpdateService.stageUpdate(version: version, asset: asset, releaseNotes: releaseNotes)
            }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.isDownloadingUpdate = false
                switch result {
                case .success(let info):
                    self.pendingUpdateInfo = info
                    self.readyUpdateVersion = info.version
                    self.readyUpdateNotes = info.releaseNotes?.trimmingCharacters(in: .whitespacesAndNewlines)
                    self.updateBannerDismissed = false
                    self.updateStatusText = "v\(info.version) 已下载就绪，重启即更新"
                    if applyImmediately {
                        self.applyReadyUpdate(info)
                    }
                case .failure(let error):
                    self.updateStatusText = "下载失败：\(AppFormat.shortMessage(error.localizedDescription))"
                    if applyImmediately {
                        self.showAlert(title: "下载更新失败", message: error.localizedDescription)
                    }
                }
            }
        }
    }

    func dismissUpdateBanner() {
        updateBannerDismissed = true
    }

    func installReadyUpdateIfAvailable() {
        guard let info = pendingUpdateInfo else { return }
        applyReadyUpdate(info)
    }

    private func applyReadyUpdate(_ info: PendingUpdateInfo) {
        guard !isInstallingUpdate else { return }
        isInstallingUpdate = true
        updateStatusText = "正在应用 v\(info.version) 并重启…"
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = Result { try UpdateService.applyPendingUpdate(info, terminateApp: true) }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                if case .failure(let error) = result {
                    self.isInstallingUpdate = false
                    self.updateStatusText = "更新失败"
                    self.lastMessage = "更新失败：\(AppFormat.shortMessage(error.localizedDescription))"
                    self.lastMessageIsError = true
                    self.showAlert(title: "自动更新失败", message: error.localizedDescription)
                }
            }
        }
    }

    func setHover(_ key: String, inside: Bool) {
        if inside {
            if hoveredAccountKey != key { hoveredAccountKey = key }
        } else if hoveredAccountKey == key {
            hoveredAccountKey = nil
        }
    }

    func setLoginItem(_ enabled: Bool) {
        let fm = FileManager.default
        do {
            if enabled {
                try fm.createDirectory(at: agentPlistURL.deletingLastPathComponent(),
                                       withIntermediateDirectories: true)
                let executablePath = Bundle.main.executableURL?.path ?? CommandLine.arguments[0]
                let plist: [String: Any] = [
                    "Label": agentLabel,
                    "ProgramArguments": [executablePath, "--background"],
                    "RunAtLoad": true,
                    "ProcessType": "Interactive",
                    "LimitLoadToSessionType": "Aqua"
                ]
                let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
                try data.write(to: agentPlistURL, options: .atomic)
                lastMessage = "已开启登录时自动启动"
            } else if fm.fileExists(atPath: agentPlistURL.path) {
                try fm.removeItem(at: agentPlistURL)
                lastMessage = "已关闭登录时自动启动"
            }
            lastMessageIsError = false
        } catch {
            lastMessage = "修改登录启动失败：\(AppFormat.shortMessage(error.localizedDescription))"
            lastMessageIsError = true
            showAlert(title: "修改登录启动失败", message: error.localizedDescription)
        }
        loginItemEnabled = fm.fileExists(atPath: agentPlistURL.path)
    }

    func openChatGPT() {
        guard seamlessModeEnabled else {
            CodexService.activateChatGPT()
            return
        }
        if !chatGPTRunning() {
            // 桌面端未启动：直接通过无感通道冷启动，无需确认
            activateSeamlessDesktopChannel(restartIfAlreadyRunning: false)
            return
        }
        if isDesktopAttachedToSeamless() {
            // 已连入无感通道：仅切到前景窗口，绝不重启
            CodexService.activateChatGPT()
            return
        }
        // 桌面端已在普通模式下运行：绝不静默强杀，弹窗让用户选择仅切到窗口或重启接入
        guard NSApp != nil, !isPresentingModalAlert else {
            CodexService.activateChatGPT()
            return
        }
        isPresentingModalAlert = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            defer { self.isPresentingModalAlert = false }
            let alert = NSAlert()
            alert.messageText = "当前 Codex 正在普通模式下运行"
            alert.informativeText = "如需接入「免重启无感切号」，需要重启一次当前的 Codex 桌面端（如有运行中的任务建议先选择“仅切到窗口”）。"
            alert.alertStyle = .informational
            alert.addButton(withTitle: "仅切到窗口")
            alert.addButton(withTitle: "重启一次并接入")
            NSApp.activate(ignoringOtherApps: true)
            let resp = alert.runModal()
            if resp == .alertSecondButtonReturn {
                self.activateSeamlessDesktopChannel(restartIfAlreadyRunning: true)
            } else {
                CodexService.activateChatGPT()
            }
        }
    }

    func quit() {
        cleanupBeforeTermination()
        NSApp.terminate(nil)
    }

    // MARK: - Codex Companion Toolkit (Sessions / Disk Cleaner / Config / Health)

    func refreshSessionRecords(force: Bool = false) {
        if sessionsLoading { return }
        if !force && !sessionRecords.isEmpty { return }
        sessionsLoading = true
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let list = SessionHistoryService.loadSessions(dayCount: 90, maxSessions: 300)
            DispatchQueue.main.async {
                guard let self else { return }
                self.sessionRecords = list
                self.sessionsLoading = false
            }
        }
    }

    func scanDiskSpace(retentionDays: Int? = nil) {
        let days = retentionDays ?? diskRetentionDays
        diskRetentionDays = days
        if diskScanning { return }
        diskScanning = true
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let summary = CodexCleanerService.scan(retentionDays: days)
            DispatchQueue.main.async {
                guard let self else { return }
                self.diskScanSummary = summary
                self.diskScanning = false
            }
        }
    }

    func cleanDiskCategories(_ categories: [CodexCleanCategory]) {
        guard !diskCleaning, !categories.isEmpty else { return }
        diskCleaning = true
        diskActionStatus = "正在安全释放磁盘空间…"
        let days = diskRetentionDays
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = CodexCleanerService.clean(categories: categories)
            let updated = CodexCleanerService.scan(retentionDays: days)
            DispatchQueue.main.async {
                guard let self else { return }
                self.diskCleaning = false
                self.diskScanSummary = updated
                if result.removedItems > 0 {
                    self.diskActionStatus = "已释放 \(CodexCleanerService.formatBytes(result.freedBytes))（清理 \(result.removedItems) 项\(result.skippedItems > 0 ? "，跳过 \(result.skippedItems) 项受保护/占用文件" : "")）"
                } else {
                    self.diskActionStatus = "没有可释放的过期项目"
                }
            }
        }
    }

    func refreshConfigCenter() {
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let snap = CodexConfigService.loadSnapshot()
            DispatchQueue.main.async {
                self?.configSnapshot = snap
            }
        }
    }

    func setMcpServerEnabled(_ name: String, enabled: Bool) {
        do {
            try CodexConfigService.setMcpEnabled(name: name, enabled: enabled)
            configSnapshot = CodexConfigService.loadSnapshot()
            configActionStatus = "已\(enabled ? "启用" : "停用") MCP「\(name)」（已自动备份 config.toml.codexdeck.bak，重开会话或重启 Codex 生效）"
        } catch {
            configActionStatus = "更新 MCP 失败：\(AppFormat.shortMessage(error.localizedDescription))"
        }
    }

    func setPluginEnabled(_ name: String, enabled: Bool) {
        do {
            try CodexConfigService.setPluginEnabled(name: name, enabled: enabled)
            configSnapshot = CodexConfigService.loadSnapshot()
            configActionStatus = "已\(enabled ? "启用" : "停用")插件「\(name)」"
        } catch {
            configActionStatus = "更新插件失败：\(AppFormat.shortMessage(error.localizedDescription))"
        }
    }

    func saveCoreModelConfig(model: String, reasoningEffort: String) {
        do {
            try CodexConfigService.updateCoreModelSettings(model: model, reasoningEffort: reasoningEffort)
            configSnapshot = CodexConfigService.loadSnapshot()
            configActionStatus = "已保存默认模型「\(model)」与思考深度「\(reasoningEffort)」（自动备份已留存）"
        } catch {
            configActionStatus = "保存模型配置失败：\(AppFormat.shortMessage(error.localizedDescription))"
        }
    }

    func saveAgentsMarkdown(_ content: String) {
        do {
            try CodexConfigService.saveAgentsMarkdown(content)
            configSnapshot = CodexConfigService.loadSnapshot()
            configActionStatus = "已保存全局 AGENTS.md（自动备份 AGENTS.md.codexdeck.bak 已更新）"
        } catch {
            configActionStatus = "保存 AGENTS.md 失败：\(AppFormat.shortMessage(error.localizedDescription))"
        }
    }

    func runHealthCheck() {
        if healthChecking { return }
        healthChecking = true
        let desync = isDesktopAuthDesynced
        let liveName = liveDesktopAccount?.displayName
        let authName = activeAccount?.displayName
        let managedPid = seamlessEngine.currentPid
        let reloginCnt = accounts.filter(\.needsRelogin).count
        let cliOk = cliInfo.isInstalled
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let report = CodexHealthService.runDiagnostics(
                isDesktopAuthDesynced: desync,
                liveAccountName: liveName,
                authAccountName: authName,
                managedSeamlessPid: managedPid,
                reloginAccountCount: reloginCnt,
                cliInstalled: cliOk
            )
            DispatchQueue.main.async {
                guard let self else { return }
                self.healthReport = report
                self.healthChecking = false
            }
        }
    }

    func applyHealthFix(_ fix: HealthFixKind) {
        switch fix {
        case .none, .jumpToCleaner, .jumpToAccounts:
            break
        case .syncDesktopAuth:
            syncAuthToLiveDesktopAccount()
            healthActionStatus = "已发起凭据静默对齐"
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
                self?.runHealthCheck()
            }
        case .killOrphanProcesses(let pids):
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                let count = CodexHealthService.terminateOrphanProcesses(pids)
                DispatchQueue.main.async {
                    self?.healthActionStatus = "已安全结束 \(count) 个孤儿进程"
                    self?.runHealthCheck()
                }
            }
        case .cleanStaleLocks(let paths):
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                let count = CodexHealthService.removeSafePaths(paths)
                DispatchQueue.main.async {
                    self?.healthActionStatus = "已安全清理 \(count) 个陈旧锁与临时文件"
                    self?.runHealthCheck()
                }
            }
        case .cleanStaleWorktrees(let paths):
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                let count = CodexHealthService.removeSafePaths(paths)
                DispatchQueue.main.async {
                    self?.healthActionStatus = "已安全清理 \(count) 个久置 Worktree"
                    self?.runHealthCheck()
                }
            }
        }
    }

    // MARK: - Helpers

    private func showTransientTitle(_ text: String, seconds: TimeInterval = 2.4) {
        transientWork?.cancel()
        transientTitle = text
        let work = DispatchWorkItem { [weak self] in
            self?.transientTitle = nil
            self?.transientWork = nil
        }
        transientWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    private func clearTransientTitle() {
        transientWork?.cancel()
        transientWork = nil
        transientTitle = nil
    }

    private func showAlert(title: String, message: String) {
        guard NSApp != nil else { return }
        // 异步以居中独立模态对话框显示警告，避免在 368pt 菜单栏临时弹窗上挂载 Sheet 导致裁切或误消。
        DispatchQueue.main.async {
            let alert = NSAlert()
            alert.messageText = title
            alert.informativeText = message
            alert.alertStyle = .warning
            alert.addButton(withTitle: "好")
            NSApp.activate(ignoringOtherApps: true)
            alert.runModal()
        }
    }
}
