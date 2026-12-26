<div align="center">
  <a href="https://lumofyi.com">
    <img src="./assets/lumo-brand.png" width="76" alt="简光导航 Lumo Logo" style="border-radius: 16px;" />
  </a>

  # Lumo CodexDeck

  **由 [简光导航 · lumofyi.com](https://lumofyi.com) 出品**

  面向 **macOS** 与 **Windows** 的 Codex / ChatGPT 多账号切换与额度看板工具

  [![Website](https://img.shields.io/badge/简光导航-lumofyi.com-B13621?style=flat-square)](https://lumofyi.com)
  [![License](https://img.shields.io/badge/License-MIT-blue?style=flat-square)](./LICENSE)
  [![macOS](https://img.shields.io/badge/macOS-Liquid%20Glass-black?style=flat-square)](#macos)
  [![Windows](https://img.shields.io/badge/Windows-Fluent%202%20%2F%20Mica-0078D4?style=flat-square)](#windows)

  ### 立即下载（开箱即用 · 零依赖）

  | 平台 | 一键下载 | 格式说明 |
  | --- | --- | --- |
  | **macOS（Apple Silicon）** | [下载 macOS 安装包（.dmg）](https://github.com/lumofyi/lumo-codex-deck/releases/latest/download/Lumo-CodexDeck-macOS-arm64.dmg) | 拖入「应用程序」即可使用，已内置 `codex-auth` |
  | **Windows（x64）** | [下载 Windows 安装包（.exe）](https://github.com/lumofyi/lumo-codex-deck/releases/latest/download/Lumo-CodexDeck-win-x64-Setup.exe) | 标准安装向导，已内置 `codex-auth.exe` |

  [查看所有版本与更新日志 →](https://github.com/lumofyi/lumo-codex-deck/releases)
</div>

---

## 关于简光导航（Lumo）

> **[简光导航（lumofyi.com）](https://lumofyi.com)** 是一个专注、简洁、好用的 AI 工具与效率资源导航站。  
> 收录精选 AI 产品、场景化工作流、最新行业动态与实用小工具，帮你少折腾、多产出。  
> **Lumo CodexDeck** 是简光导航推出的首个开源桌面效率工具，欢迎访问 [lumofyi.com](https://lumofyi.com) 发现更多好工具！

---

## 核心特性

- **macOS 原生体验**：纯 Swift + AppKit + SwiftUI，采用 **Apple Liquid Glass（液态玻璃）** 材质（macOS 26+ 原生 `.glassEffect`，macOS 13–25 自动优雅降级为 `.ultraThinMaterial`）。
- **Windows 原生体验**：基于 **.NET 8 + WinUI 3（Fluent 2 Design System）**，原生 **Mica Alt** 材质、系统托盘右键菜单、开机自启，完整同步桌面端/CLI 分流、今日与 7 天 Token/费用看板、Tibo 中文预告与后台自动更新。
- **一键切换账号**：两端切换后均核对当前账号。macOS 可自动重启 ChatGPT，退出超时请手动重启。Windows 请手动重启已打开的桌面端。
- **顶部「桌面端 / CLI 模式」分流**：顶部一键选择当前工作方式——**桌面端模式**切号自动重启 ChatGPT，**CLI 模式**仅更新本地凭据不打断桌面端，底部操作栏随模式自动适配。
- **精准额度窗口**：正确解析 `window_minutes`，自动区分 **5 小时额度** 与 **周额度**（完整适配 Pro Lite 等仅有周额度的套餐）。
- **每日 Token 与 API 折算费用看板**：高速扫描本地 `~/.codex/sessions` 日志（增量缓存、去重计数），展示今日与近 7 天 Token 消耗、缓存命中率与折合 API 费用（美元 / 人民币）。
- **官方设备码登录（macOS）**：内置绑定新账号与失效凭据重登流程。
- **全员重置预告**：追踪 Tibo（`@thsottiaux`）重置预告、24H / 48H 概率与系统通知提醒。
- **自动更新**：统一使用 `latest.json` 清单协议（默认对接 GitHub Releases，也可随时切换至自建 HTTPS 服务器/CDN），强制 **SHA-256** 完整性校验。

---

## 开箱即用（零依赖）

**下载安装即可直接使用，无需单独安装 Node.js 或任何命令行工具。**

发布包已合规内置 [`@loongphy/codex-auth`](https://github.com/Loongphy/codex-auth)（MIT 协议，详见 [THIRD_PARTY_NOTICES.md](./THIRD_PARTY_NOTICES.md)）对应平台的原生独立二进制文件（仅约 1.2 MB）。运行时优先调用内置版本，若找不到则自动回退到系统已安装的 `codex-auth`。

> **提示**：如遇首次打开安全提示，macOS 可在「系统设置 → 隐私与安全性」点击「仍要打开」（或执行 `xattr -cr "/Applications/Lumo CodexDeck.app"`）；Windows SmartScreen 弹窗点击「更多信息 → 仍要运行」即可。

---

## 从源码构建

### macOS

要求：macOS 13+，Xcode Command Line Tools（推荐 macOS 26+ SDK 以体验完整 Liquid Glass）。

```bash
swiftc -O -swift-version 5 Sources/*.swift \
  -framework AppKit -framework SwiftUI -framework Combine -framework UserNotifications -framework CryptoKit \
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

默认更新源：

```text
https://github.com/lumofyi/lumo-codex-deck/releases/latest/download/latest.json
```

清单格式（`latest.json`）：

```json
{
  "version": "1.6.2",
  "releaseNotes": "更新说明",
  "publishedAt": "2026-12-27T00:00:00Z",
  "platforms": {
    "darwin-arm64": {
      "url": "https://github.com/lumofyi/lumo-codex-deck/releases/download/v1.6.2/Lumo-CodexDeck-1.6.2-macOS-arm64.zip",
      "sha256": "<sha256>"
    },
    "win-x64": {
      "url": "https://github.com/lumofyi/lumo-codex-deck/releases/download/v1.6.2/Lumo-CodexDeck-1.6.2-win-x64.zip",
      "sha256": "<sha256>"
    }
  }
}
```

每次发版只需打标签（如 `git tag v1.1.1 && git push origin v1.1.1`），`.github/workflows/release.yml` 会自动构建双端产物、计算 SHA-256、生成 `latest.json` 并发布到 GitHub Releases。

---

## 隐私与安全说明

- 所有账号凭据均由本地 `codex-auth` 管理，Lumo CodexDeck **不会**将任何令牌、Cookie 或邮箱上传至任何第三方服务器。
- 本地重置记录文件权限限制为 `0600`（仅当前用户可读写）。
- 自动更新包下载后强制进行 SHA-256 完整性校验，校验失败立即中止安装。

---

## 支持与交流

- **官方网站 / AI 工具导航**：[https://lumofyi.com](https://lumofyi.com)（简光导航 · Lumo）
- **反馈问题与建议**：[GitHub Issues](https://github.com/lumofyi/lumo-codex-deck/issues)
- **开源协议**：[MIT License](./LICENSE)

如果这个工具对你有帮助，欢迎点一个 ⭐ Star，并把 **[简光导航（lumofyi.com）](https://lumofyi.com)** 加入书签！
