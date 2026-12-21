# 参与贡献

感谢你对 **CodexDeck** 的关注与贡献！

## 开发流程

1. Fork 本仓库并从 `main` 创建特性分支（`feat/xxx` 或 `fix/xxx`）。
2. macOS 修改请在提交前通过严格编译检查：
   ```bash
   swiftc -typecheck -warnings-as-errors -swift-version 5 Sources/*.swift \
     -framework AppKit -framework SwiftUI -framework Combine -framework UserNotifications
   ```
3. Windows 修改请确保在 `.NET 8` + WinUI 3 下编译通过。
4. 提交 Pull Request 前请确保不包含个人真实账号邮箱、令牌、截图隐私数据或 `build/` 产物。

## 报告问题

请使用 GitHub Issue 模板并附上系统版本、应用版本及复现步骤。
