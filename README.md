# CodexDeck

面向 **macOS** 与 **Windows** 的 Codex / ChatGPT 多账号切换与额度看板工具。

- **macOS**：纯原生 Swift + AppKit + SwiftUI，采用 **Apple Liquid Glass（液态玻璃）** 材质（macOS 26+ 原生 `.glassEffect`，macOS 13–25 自动优雅降级为 `.ultraThinMaterial`）。
- **Windows**：基于 **.NET 8 + WinUI 3（Fluent 2 Design System）**，原生 **Mica / Acrylic** 材质、系统托盘与深浅色自适应。
- **自动更新**：统一使用 `latest.json` 清单协议（默认对接 GitHub Releases，也可随时切换至自建 HTTPS 服务器/CDN），支持 SHA-256 完整性校验。

---

## 核心功能

- 一键切换多个 ChatGPT / Codex 账号，可选切换后自动重启桌面端
- 实时区分 **5 小时额度** 与 **周额度**（正确适配 Pro Lite 等仅有周额度的套餐）
- 通过官方设备码流程绑定新账号 / 重新登录失效凭据
- 追踪 Tibo（`@thsottiaux`）全员重置预告、24H/48H 概率与系统通知提醒
- 本地重置历史快照（`reset-history.json`，权限 `0600`）
- 开机/登录自动启动
- **服务器 / GitHub Releases 自动检查更新与校验安装**

---

## 前置依赖

两端的账号列表与切换均复用官方 CLI 工具 [`@loongphy/codex-auth`](https://www.npmjs.com/package/@loongphy/codex-auth)：

```bash
npm install -g @loongphy/codex-auth
```

---

## 从源码构建

### macOS

要求：macOS 13+，Xcode Command Line Tools（推荐 macOS 26+ SDK 以体验完整 Liquid Glass）。

```bash
swiftc -O -swift-version 5 Sources/*.swift \
  -framework AppKit -framework SwiftUI -framework Combine -framework UserNotifications \
  -o build/CodexSwitch
```

### Windows

要求：Windows 10 (19041+) / Windows 11，.NET 8 SDK，Windows App SDK 工作负载。

```powershell
cd windows
dotnet restore
dotnet build -c Release
```

---

## 自动更新配置

更新清单默认读取：

- **macOS**：`Info.plist` 中的 `CodexDeckUpdateFeedURL`，或环境变量 `CODEXDECK_UPDATE_URL`
- **Windows**：`appsettings.json` 中的 `UpdateFeedUrl`，或环境变量 `CODEXDECK_UPDATE_URL`

清单格式（`latest.json`）：

```json
{
  "version": "1.1.0",
  "releaseNotes": "更新说明",
  "publishedAt": "2026-12-21T00:00:00Z",
  "platforms": {
    "darwin-arm64": {
      "url": "https://github.com/zxj199618-lgtm/codex-deck/releases/download/v1.1.0/CodexDeck-1.1.0-macOS-arm64.zip",
      "sha256": "<sha256>"
    },
    "win-x64": {
      "url": "https://github.com/zxj199618-lgtm/codex-deck/releases/download/v1.1.0/CodexDeck-1.1.0-win-x64.zip",
      "sha256": "<sha256>"
    }
  }
}
```

推到 GitHub 后，只需打标签（如 `git tag v1.1.0 && git push origin v1.1.0`），`.github/workflows/release.yml` 会自动构建双端产物、计算 SHA-256、生成 `latest.json` 并发布到 GitHub Releases。

---

## 隐私与安全说明

- 所有账号凭据均由本地 `codex-auth` 管理，CodexDeck **不会**将任何令牌、Cookie 或邮箱上传至任何第三方服务器。
- 本地重置记录文件权限限制为 `0600`（仅当前用户可读写）。
- 自动更新包下载后强制进行 SHA-256 完整性校验，校验失败立即中止安装。

---

## 开源协议

基于 [MIT License](./LICENSE) 开源。
