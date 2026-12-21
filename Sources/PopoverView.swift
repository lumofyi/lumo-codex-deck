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

struct PopoverView: View {
    @ObservedObject var model: AppModel
    @Environment(\.colorScheme) private var colorScheme
    @State private var hoveringQuit = false
    @State private var hoverHint: String?

    private let panelWidth: CGFloat = 368
    private let brandBlue = Color.accentColor
    private let tiboAmber = Color(red: 0.92, green: 0.58, blue: 0.12)

    var body: some View {
        Group {
            if let kind = model.loginKind {
                LoginFlowView(model: model, kind: kind)
            } else if model.showingSettings {
                settingsPage
            } else if model.accounts.count <= 3 {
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
            let clamped = min(680, ceil(height))
            if abs((model.measuredPanelHeight ?? 0) - clamped) > 0.5 {
                DispatchQueue.main.async {
                    model.measuredPanelHeight = clamped
                }
            }
        }
        .background(VisualEffectBlur(material: .popover, blendingMode: .behindWindow))
    }

    private var heightReader: some View {
        GeometryReader { geo in
            Color.clear.preference(key: PanelHeightPreferenceKey.self, value: geo.size.height)
        }
    }

    // MARK: - Main panel

    private var mainContent: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            if model.showsStatusBanner {
                statusBanner
            }
            accountsSection
            tiboCard
            footer
            if model.showsBottomUpdateCard, let version = model.readyUpdateVersion {
                bottomUpdateCard(version: version)
            }
        }
        .padding(14)
        .frame(width: panelWidth, alignment: .top)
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
                    if model.isRefreshing && hoverHint == nil {
                        ProgressView()
                            .controlSize(.mini)
                            .scaleEffect(0.6)
                            .frame(width: 9, height: 9)
                    }
                    Text(hoverHint ?? statusText)
                        .font(.system(size: 11, weight: hoverHint != nil ? .medium : .regular))
                        .foregroundStyle(hoveringQuit ? Color.red : (hoverHint != nil ? Color.primary.opacity(0.82) : Color.secondary))
                        .lineLimit(1)
                        .animation(.easeOut(duration: 0.12), value: hoverHint)
                }
            }

            Spacer(minLength: 4)

            HStack(spacing: 6) {
                Button(action: { model.beginAddAccount() }) {
                    Image(systemName: "plus")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.primary.opacity(0.82))
                        .frame(width: 26, height: 26)
                        .appleGlassCircle()
                }
                .buttonStyle(.plain)
                .disabled(model.isSwitching)
                .onHover { setHoverHint($0 ? "绑定新账号（官方设备码登录）" : nil) }
                .help("绑定新账号")
                .accessibilityLabel("绑定新账号")

                Button(action: {
                    withAnimation(.easeOut(duration: 0.18)) {
                        hoverHint = nil
                        model.showingSettings = true
                    }
                }) {
                    Image(systemName: "gearshape")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.primary.opacity(0.82))
                        .frame(width: 26, height: 26)
                        .appleGlassCircle()
                }
                .buttonStyle(.plain)
                .onHover { setHoverHint($0 ? "设置与自动更新" : nil) }
                .help("设置与自动更新")
                .accessibilityLabel("设置与自动更新")
            }
        }
        .frame(height: 38)
    }

    private var statusText: String {
        if model.isSwitching {
            if let alias = model.switchingTarget {
                let name = model.accounts.first(where: { $0.switchKey == alias })?.displayName ?? alias
                return "正在切换到 \(name)…"
            }
            return "正在切换账号…"
        }
        if model.isRefreshing { return "正在刷新额度…" }
        if let date = model.lastRefreshDate {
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
            banner("正在切换到 \(target)…", icon: "arrow.left.arrow.right", tint: .orange)
        } else if let error = model.refreshError {
            banner("刷新失败：\(error)", icon: "exclamationmark.triangle.fill", tint: .red)
        } else if let invalid = model.accounts.first(where: { $0.needsRelogin }) {
            banner("\(invalid.displayName) 登录已失效 · 点按卡片重登", icon: "exclamationmark.triangle.fill", tint: .red)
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
                VStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("正在读取本地账号…")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 110)
                .surfaceCard(cornerRadius: 14)
            } else {
                ForEach(model.accounts, id: \.uniqueID) { account in
                    AccountCardView(account: account, model: model, onHoverHint: setHoverHint)
                }
            }
        }
    }

    // MARK: - Tibo global reset (compact, no nested boxes)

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

                    Text(tiboSummaryLine(status))
                        .font(.system(size: 11, weight: .regular))
                        .foregroundStyle((status.isPromised || status.teaseActive) ? .primary : .secondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)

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
                                .help(event.urlString == nil ? "全员重置记录" : "查看原帖")
                            }
                        }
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

    private func tiboSummaryLine(_ status: TiboStatus) -> String {
        if status.isPromised {
            let quote = TiboService.cleanQuote(status.promiseQuote)
            return quote.isEmpty ? "已预告下一次全员重置，请留意到账时间" : quote
        }
        if status.teaseActive {
            let quote = TiboService.cleanQuote(status.teaseQuote)
            return quote.isEmpty ? "出现疑似重置信号" : quote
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
        .onHover { setHoverHint($0 ? (label == "48H" ? "未来 48 小时全员重置预测概率" : "未来 24 小时全员重置预测概率") : nil) }
        .help(label == "48H" ? "未来 48 小时全员重置预测概率（仅供参考）" : "未来 24 小时全员重置预测概率（仅供参考）")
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
                .appleGlassCapsule(tint: brandBlue, interactive: true)
            }
            .buttonStyle(RefreshGlassButtonStyle())
            .disabled(model.isRefreshing || model.isSwitching)
            .keyboardShortcut("r", modifiers: .command)
            .onHover { setHoverHint($0 ? "立即刷新所有账号额度（⌘R）" : nil) }
            .help("刷新账号额度（⌘R）")

            Button(action: { model.openChatGPT() }) {
                HStack(spacing: 4.5) {
                    Image(systemName: model.experimentalHotSwitch ? "bolt.fill" : "arrow.up.forward.app")
                        .font(.system(size: 10, weight: .medium))
                    Text("ChatGPT")
                        .font(.system(size: 11.5, weight: .medium))
                }
                .foregroundStyle(.primary.opacity(0.85))
                .padding(.horizontal, 10)
                .frame(height: 30)
                .background(Capsule().fill(Color.primary.opacity(0.06)))
                .overlay(Capsule().strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))
            }
            .buttonStyle(.plain)
            .onHover {
                setHoverHint($0 ? (model.experimentalHotSwitch ? "以无重启模式启动 ChatGPT" : "打开或激活 ChatGPT 桌面端") : nil)
            }
            .help(model.experimentalHotSwitch ? "通过 codex-auth app 以无重启模式启动 ChatGPT" : "打开或激活 ChatGPT 桌面端")

            Button(action: { model.openCodexCLI() }) {
                HStack(spacing: 4) {
                    Image(systemName: "terminal")
                        .font(.system(size: 10, weight: .medium))
                    Text("CLI")
                        .font(.system(size: 11.5, weight: .medium))
                }
                .foregroundStyle(.primary.opacity(0.85))
                .padding(.horizontal, 9)
                .frame(height: 30)
                .background(Capsule().fill(Color.primary.opacity(0.06)))
                .overlay(Capsule().strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))
            }
            .buttonStyle(.plain)
            .onHover {
                setHoverHint($0 ? (model.cliInfo.isInstalled ? "打开终端并自动启动 Codex CLI" : "未检测到 CLI，点击查看安装指引") : nil)
            }
            .help(model.cliInfo.statusSummary)

            Spacer(minLength: 0)

            Button(action: { model.quit() }) {
                Image(systemName: "power")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(hoveringQuit ? Color.red : Color.secondary)
                    .frame(width: 30, height: 30)
                    .background(Circle().fill(hoveringQuit ? Color.red.opacity(0.12) : Color.primary.opacity(0.055)))
                    .overlay(Circle().strokeBorder(hoveringQuit ? Color.red.opacity(0.24) : Color.primary.opacity(0.07), lineWidth: 0.5))
            }
            .buttonStyle(.plain)
            .onHover { inside in
                hoveringQuit = inside
                setHoverHint(inside ? "退出 Lumo CodexDeck" : nil)
            }
            .animation(.easeOut(duration: 0.14), value: hoveringQuit)
            .help("退出 Lumo CodexDeck")
            .accessibilityLabel("退出 Lumo CodexDeck")
        }
        .frame(height: 32)
    }

    private func setHoverHint(_ text: String?) {
        hoverHint = text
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
                .help("返回主面板")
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

            VStack(spacing: 0) {
                nativeSettingRow(
                    icon: "arrow.triangle.2.circlepath",
                    title: "切换后自动重启 ChatGPT",
                    subtitle: model.experimentalHotSwitch ? "已由无重启模式接管" : "让桌面端立即加载新凭据",
                    isOn: Binding(get: { model.autoRestart }, set: { model.setAutoRestart($0) })
                )
                .disabled(model.experimentalHotSwitch)
                .opacity(model.experimentalHotSwitch ? 0.5 : 1.0)
                rowDivider
                nativeSettingRow(
                    icon: "bolt.horizontal.circle",
                    title: "实验性：无重启切换",
                    subtitle: "通过 codex-auth app 注入，切换免重启",
                    isOn: Binding(get: { model.experimentalHotSwitch }, set: { model.setExperimentalHotSwitch($0) })
                )
                rowDivider
                cliStatusRow
                rowDivider
                nativeSettingRow(
                    icon: "power",
                    title: "登录时自动启动",
                    subtitle: "常驻于系统菜单栏",
                    isOn: Binding(get: { model.loginItemEnabled }, set: { model.setLoginItem($0) })
                )
                rowDivider
                nativeSettingRow(
                    icon: "bell.badge",
                    title: "Tibo 全员重置提醒",
                    subtitle: "预告与生效时发送系统通知",
                    isOn: Binding(get: { model.tiboRemindersEnabled }, set: { model.setTiboReminders($0) })
                )
                rowDivider
                nativeSettingRow(
                    icon: "arrow.down.circle",
                    title: "自动检查更新",
                    subtitle: "启动时静默检查新版本",
                    isOn: Binding(get: { model.autoCheckUpdates }, set: { model.setAutoCheckUpdates($0) })
                )
                rowDivider
                updateActionRow
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 4)
            .surfaceCard(cornerRadius: 14)

            HStack(spacing: 5) {
                Image(systemName: "lock.fill")
                    .font(.system(size: 9))
                Text("令牌仅存本机 ·")
                    .font(.system(size: 10))
                Button("简光导航 lumofyi.com") {
                    model.openExternalURL("https://lumofyi.com")
                }
                .buttonStyle(.plain)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(brandBlue)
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
    var onHoverHint: ((String?) -> Void)? = nil
    @Environment(\.colorScheme) private var colorScheme

    private var hovering: Bool { model.hoveredAccountKey == account.uniqueID }
    private var accent: AccountAccent { AccountAccent.forAccount(account) }
    private var switching: Bool { model.isSwitching && model.switchingTarget == account.switchKey }
    private var invalid: Bool { account.needsRelogin }

    var body: some View {
        Button(action: { model.switchAccount(account) }) {
            VStack(alignment: .leading, spacing: 9) {
                topRow
                VStack(spacing: 6) {
                    if account.hasFiveHourWindow || !account.hasWeeklyWindow {
                        usageRow(label: "5 小时", remaining: account.fiveHourRemaining, resetsAt: account.fiveHourResetsAt)
                    }
                    if account.hasWeeklyWindow {
                        usageRow(label: "周额度", remaining: account.weeklyRemaining, resetsAt: account.weeklyResetsAt)
                    }
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .surfaceCard(
                cornerRadius: 14,
                highlighted: account.active || hovering || invalid,
                tint: invalid ? .red : (account.active ? Color.green : nil)
            )
            .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.plain)
        .allowsHitTesting(!model.isSwitching)
        .help(invalid ? "登录已失效，点按重新登录 \(account.displayName)" : (account.active ? "当前正在使用 \(account.displayName)" : "点按切换到 \(account.displayName)"))
        .onHover { inside in
            let interactive = !account.active || account.needsRelogin
            model.setHover(account.uniqueID, inside: inside && interactive && !model.isSwitching)
            if inside {
                if invalid {
                    onHoverHint?("登录已失效，点按重新登录 \(account.displayName)")
                } else if account.active {
                    onHoverHint?("当前正在使用 \(account.displayName)")
                } else {
                    onHoverHint?("点按切换到 \(account.displayName)")
                }
            } else {
                onHoverHint?(nil)
            }
        }
        .animation(.easeOut(duration: 0.14), value: hovering)
    }

    private var topRow: some View {
        HStack(spacing: 9) {
            ZStack {
                Circle()
                    .fill(account.active ? Color.green.opacity(0.16) : Color.primary.opacity(0.065))
                Text("\(account.number)")
                    .font(.system(size: 13, weight: .bold, design: .rounded))
                    .foregroundStyle(account.active ? Color.green : Color.primary.opacity(0.75))
            }
            .frame(width: 28, height: 28)

            VStack(alignment: .leading, spacing: 1.5) {
                HStack(spacing: 5) {
                    Text(account.displayName)
                        .font(.system(size: 13, weight: .semibold))
                    Text(account.planDisplay)
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1.5)
                        .background(Capsule().fill(Color.primary.opacity(0.06)))
                }
                Text(account.email)
                    .font(.system(size: 10.5, weight: .regular))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                if invalid {
                    Text("登录已失效 · 点按重新登录")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.red)
                }
            }

            Spacer(minLength: 4)

            trailingBadge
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
        } else if account.active {
            HStack(spacing: 4.5) {
                PulsingDot(color: .green)
                Text(model.isChatGPTRunning ? "使用中" : "当前")
                    .font(.system(size: 10.5, weight: .semibold))
            }
            .foregroundStyle(.green)
            .padding(.horizontal, 8)
            .padding(.vertical, 3.5)
            .background(Capsule().fill(Color.green.opacity(0.12)))
        } else {
            Text("切换")
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(hovering ? .primary : .secondary)
                .padding(.horizontal, 10)
                .padding(.vertical, 3.5)
                .background(Capsule().fill(Color.primary.opacity(hovering ? 0.12 : 0.06)))
        }
    }

    private func usageRow(label: String, remaining: Int?, resetsAt: TimeInterval?) -> some View {
        let color = usageColor(remaining)
        let reset = remaining == nil ? "—" : (AppFormat.resetText(resetsAt) ?? "—")
        return HStack(spacing: 8) {
            Text(label)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 38, alignment: .leading)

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
            .frame(maxWidth: .infinity)
            .frame(height: 7)

            Text(remaining.map { "\($0)%" } ?? "--")
                .font(.system(size: 11, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(remaining == nil ? Color.secondary : color)
                .frame(width: 34, alignment: .trailing)

            Text(reset)
                .font(.system(size: 10, weight: .regular))
                .monospacedDigit()
                .foregroundStyle(.tertiary)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .frame(minWidth: 96, alignment: .trailing)
        }
        .frame(height: 16)
    }

    private func usageColor(_ remaining: Int?) -> Color {
        guard let remaining else { return .secondary }
        if remaining <= 10 { return .red }
        if remaining <= 25 { return .orange }
        return account.active ? .green : accent.strong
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
