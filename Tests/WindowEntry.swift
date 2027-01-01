import AppKit

/// 独立运行，不创建真实账号模型、联网或写入登录项。
@main
struct WindowEntryTests {
    @MainActor static func main() {
        let app = NSApplication.shared
        precondition(AppDelegate.shouldShowDashboard(arguments: ["CodexSwitch"]))
        precondition(!AppDelegate.shouldShowDashboard(arguments: ["CodexSwitch", "--background"]))
        let delegate = AppDelegate()
        var opened = 0
        delegate.dashboardPresenter = { opened += 1 }
        for visible in [true, false] {
            precondition(!delegate.applicationShouldHandleReopen(app, hasVisibleWindows: visible))
        }
        precondition(opened == 2)
        precondition(!delegate.applicationShouldTerminateAfterLastWindowClosed(app))
        print("主窗口启动、后台启动和 Dock 重开检查通过")
    }
}
