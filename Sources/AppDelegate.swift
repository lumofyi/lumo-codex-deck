import AppKit
import SwiftUI
import Combine

final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate, NSWindowDelegate {
    private var statusItem: NSStatusItem!
    private var model: AppModel!
    private var popover: NSPopover!
    private var dashboardWindow: NSWindow?
    private var cancellables = Set<AnyCancellable>()
    private let hotkeyManager = GlobalHotkeyManager()

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)

        let bundleID = Bundle.main.bundleIdentifier ?? "com.zengdada.codexswitch"
        let others = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
            .filter { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }
        if !others.isEmpty {
            NSApp.terminate(nil)
            return
        }

        // 若上次运行已静默下载并校验好新版本，启动时直接自动完成更新并重启。
        if UpdateService.applyPendingUpdateOnLaunchIfNeeded() {
            return
        }

        model = AppModel()
        model.onOpenDashboardWindow = { [weak self] in
            self?.openDashboardWindow()
        }
        model.onAppearanceChanged = { [weak self] in
            self?.applyAppearance()
        }
        setupStatusItem()
        setupPopover()
        applyAppearance()
        observeModel()
        setupGlobalHotkey()
        updateStatusTitle()
    }

    private func applyAppearance() {
        let appearance = model?.resolvedNSAppearance
        NSApp.appearance = appearance
        popover?.appearance = appearance
        dashboardWindow?.appearance = appearance
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            openDashboardWindow()
        }
        return true
    }

    // MARK: - Standalone Desktop Dashboard Window

    func openDashboardWindow() {
        if popover?.isShown == true {
            popover.performClose(nil)
        }
        model.popoverWillShow()
        NSApp.setActivationPolicy(.regular)

        if let existing = dashboardWindow {
            existing.appearance = model.resolvedNSAppearance
            existing.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        let contentView = DashboardWindowView(model: model)
        let hosting = NSHostingController(rootView: contentView)
        let visible = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let winW = min(1360, max(1040, floor(visible.width * 0.88)))
        let winH = min(880, max(700, floor(visible.height * 0.88)))
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: winW, height: winH),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = "Lumo CodexDeck"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isOpaque = false
        window.backgroundColor = .clear
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 1020, height: 680)
        window.contentViewController = hosting
        window.appearance = model.resolvedNSAppearance
        window.delegate = self
        window.center()
        dashboardWindow = window

        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func windowWillClose(_ notification: Notification) {
        guard let win = notification.object as? NSWindow, win === dashboardWindow else { return }
        // 关闭主窗口后恢复纯菜单栏模式，后台继续无感守护
        DispatchQueue.main.async {
            if self.dashboardWindow?.isVisible != true {
                NSApp.setActivationPolicy(.accessory)
            }
        }
    }

    private func setupGlobalHotkey() {
        model.onGlobalHotkeyChanged = { [weak self] enabled in
            self?.applyGlobalHotkey(enabled)
        }
        applyGlobalHotkey(model.globalHotkeyEnabled)
    }

    private func applyGlobalHotkey(_ enabled: Bool) {
        if enabled {
            hotkeyManager.register { [weak self] in
                self?.statusItemClicked(nil)
            }
        } else {
            hotkeyManager.unregister()
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationWillTerminate(_ notification: Notification) {
        hotkeyManager.unregister()
        model?.cleanupBeforeTermination()
    }

    // MARK: - Status item

    private func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        guard let button = statusItem.button else { return }

        if let image = NSImage(named: "MenuBarIcon") {
            image.isTemplate = true
            image.size = NSSize(width: 17, height: 17)
            button.image = image
            button.imagePosition = .imageLeading
            button.imageHugsTitle = true
        } else if let image = NSImage(systemSymbolName: "arrow.left.arrow.right.circle", accessibilityDescription: "Lumo CodexDeck") {
            image.isTemplate = true
            button.image = image
            button.imagePosition = .imageLeading
            button.imageHugsTitle = true
        }
        button.font = NSFont.systemFont(ofSize: 12.5, weight: .semibold)
        button.target = self
        button.action = #selector(statusItemClicked(_:))
        button.toolTip = "Lumo CodexDeck"
    }

    private func setupPopover() {
        let hosting = NSHostingController(rootView: PopoverView(model: model))
        hosting.view.wantsLayer = true
        hosting.view.layer?.backgroundColor = NSColor.clear.cgColor

        let pop = NSPopover()
        pop.contentViewController = hosting
        pop.contentSize = NSSize(width: 368, height: model.desiredPanelHeight)
        pop.behavior = .transient
        pop.animates = true
        pop.delegate = self
        popover = pop
    }

    private func observeModel() {
        model.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.updateStatusTitle()
                self?.syncPopoverSize()
            }
            .store(in: &cancellables)
    }

    private func syncPopoverSize() {
        guard let popover, let model else { return }
        let size = NSSize(width: 368, height: model.desiredPanelHeight)
        if popover.contentSize != size {
            popover.contentSize = size
        }
    }

    private func updatePopoverHeightForLogin() {
        syncPopoverSize()
    }

    @objc private func statusItemClicked(_ sender: Any?) {
        if popover.isShown {
            popover.performClose(sender)
            return
        }
        guard let button = statusItem.button else { return }
        model.popoverWillShow()
        popover.appearance = model.resolvedNSAppearance
        updatePopoverHeightForLogin()
        NSApp.activate(ignoringOtherApps: true)
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        DispatchQueue.main.async { [weak self] in
            self?.popover.contentViewController?.view.window?.makeKey()
        }
    }

    // MARK: - Status bar appearance

    private func updateStatusTitle() {
        guard let button = statusItem?.button, let model else { return }
        let baseFont = NSFont.systemFont(ofSize: 12.5, weight: .semibold)

        // NOTE: keep the status title as ONE run with ONE color and ONE font.
        // The system status bar renders multi-run differently-colored attributed
        // titles with per-run layout when the item is highlighted (the colored
        // percent ended up larger and raised). A single uniform run stays centered.
        var text = ""
        var color: NSColor = .labelColor

        if let transient = model.transientTitle {
            text = transient
            color = (transient.contains("已切到") || transient.contains("已绑定") || transient.contains("已重登"))
                ? .systemGreen : .systemOrange
        } else if model.isSwitching {
            text = "切换中…"
            color = .systemOrange
        } else if let kind = model.loginKind {
            text = kind.isAdd ? "绑定账号…" : "重新登录…"
            color = .systemBlue
        } else if let active = model.effectiveActiveAccount {
            text = active.displayName
            if active.needsRelogin {
                text += " · 需重新登录"
                color = .systemRed
            } else if let remaining = active.headlineRemaining {
                text += "  \(remaining)%"
                if remaining <= 10 {
                    color = .systemRed
                } else if remaining <= 25 {
                    color = .systemOrange
                } else {
                    color = .labelColor
                }
            }
        } else {
            text = model.accounts.isEmpty ? "Codex" : "Codex ?"
            color = .secondaryLabelColor
        }

        let attributes: [NSAttributedString.Key: Any] = [
            .font: baseFont,
            .foregroundColor: color,
            .baselineOffset: 0
        ]
        button.attributedTitle = NSAttributedString(string: text, attributes: attributes)

        if let active = model.effectiveActiveAccount {
            var tip = "\(active.displayName) · \(active.email)"
            if let remaining = active.fiveHourRemaining {
                tip += "\n5 小时剩余 \(remaining)%"
                if let reset = AppFormat.resetText(active.fiveHourResetsAt) { tip += "（\(reset)）" }
            }
            if let remaining = active.weeklyRemaining {
                tip += "\n周额度剩余 \(remaining)%"
                if let reset = AppFormat.resetText(active.weeklyResetsAt) { tip += "（\(reset)）" }
            }
            if active.needsRelogin {
                tip += "\n⚠️ \(active.authIssue ?? "登录已失效")，请打开面板点按卡片重新登录"
            }
            tip += "\n点击打开账号切换面板"
            button.toolTip = tip
        } else {
            button.toolTip = "Lumo CodexDeck"
        }
    }
}
