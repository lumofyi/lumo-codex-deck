<div align="center">
  <a href="https://lumofyi.com">
    <img src="./assets/lumo-brand.png" width="76" alt="简光导航 Lumo Logo" style="border-radius: 16px;" />
  </a>

  # Lumo CodexDeck

  **简体中文** · [English](./README.en.md)

  **由 [简光导航 · lumofyi.com](https://lumofyi.com) 出品**

  面向 **macOS（Apple Silicon & Intel）** 与 **Windows** 的 Codex / ChatGPT 多账号切换、每日 Token 费用看板与全员重置追踪工具

  [![Website](https://img.shields.io/badge/简光导航-lumofyi.com-B13621?style=flat-square)](https://lumofyi.com)
  [![License](https://img.shields.io/badge/License-MIT-blue?style=flat-square)](./LICENSE)
  [![macOS](https://img.shields.io/badge/macOS-Liquid%20Glass%20(arm64%20%2B%20x64)-black?style=flat-square)](#macos)
  [![Windows](https://img.shields.io/badge/Windows-Fluent%202%20%2F%20Mica-0078D4?style=flat-square)](#windows)

  <br />

  <table>
    <tr>
      <td align="center"><img src="./docs/images/preview-light.png" width="320" alt="Lumo CodexDeck 浅色模式预览" /><br /><sub>macOS 浅色模式（Liquid Glass）</sub></td>
      <td align="center"><img src="./docs/images/preview-dark.png" width="320" alt="Lumo CodexDeck 深色模式预览" /><br /><sub>macOS 深色模式（Liquid Glass）</sub></td>
    </tr>
  </table>

  macOS 点击 Dock 图标打开或恢复主窗口。点击顶部菜单栏图标可快速查看额度和切换账号。关闭主窗口后应用继续运行，按 ⌘Q 退出。

  ### 立即下载（开箱即用 · 零依赖）

  | 平台 | 一键下载 | 格式说明 |
  | --- | --- | --- |
  | **macOS（Apple Silicon M1–M5）** | [下载 macOS 安装包（arm64 .dmg）](https://github.com/lumofyi/lumo-codex-deck/releases/latest/download/Lumo-CodexDeck-macOS-arm64.dmg) | 拖入「应用程序」即可使用，已内置 `codex-auth` |
  | **macOS（Intel）** | [下载 macOS 安装包（x64 .dmg）](https://github.com/lumofyi/lumo-codex-deck/releases/latest/download/Lumo-CodexDeck-macOS-x64.dmg) | Intel Mac 原生编译，已内置 `codex-auth` |
  | **Windows（x64）** | [下载 Windows 安装包（Setup .exe）](https://github.com/lumofyi/lumo-codex-deck/releases/latest/download/Lumo-CodexDeck-win-x64-Setup.exe) | 标准安装向导，已内置 `codex-auth.exe` |

  > **Homebrew Cask**：仓库内已提供 [packaging/homebrew/lumo-codex-deck.rb](./packaging/homebrew/lumo-codex-deck.rb)，支持 Apple Silicon 与 Intel 双架构自动匹配。

  [查看所有版本与更新日志 →](https://github.com/lumofyi/lumo-codex-deck/releases)
</div>

---

## 关于简光导航（Lumo）

> **[简光导航（lumofyi.com）](https://lumofyi.com)** 是一个专注、简洁、好用的 AI 工具与效率资源导航站。  
> 收录精选 AI 产品、场景化工作流、最新行业动态与实用小工具，帮你少折腾、多产出。  
> **Lumo CodexDeck** 是简光导航推出的首个开源桌面效率工具，欢迎访问 [lumofyi.com](https://lumofyi.com) 发现更多好工具！

---

## 核心特性

- **macOS 原生 Liquid Glass 体验**：纯 Swift + AppKit + SwiftUI，支持 macOS 26+ 原生 `.glassEffect`（macOS 13–25 自动优雅降级），同时提供 **Apple Silicon（arm64）** 与 **Intel（x64）** 双架构安装包，支持 **`⌘⇧C` 全局快捷键**随时呼出。
- **Windows 原生 Fluent 2 体验**：基于 **.NET 8 + WinUI 3**，原生 **Mica Alt** 材质、系统托盘右键菜单与开机自启，功能与 macOS 端全面同步。
- **顶部「桌面端 / CLI 模式」分流**：顶部一键选择当前工作方式——**桌面端模式**切号自动重启 ChatGPT，**CLI 模式**仅更新本地凭据不打断桌面端，底部启动键随模式自动适配。
- **完整账号管理闭环**：一键切号与结果核验、官方设备码绑定/重登、**自定义重命名备注**、**解绑移除账号**、**官方重置卡（`reset_credits`）检测与一键激活**。
- **低额度提醒 & 智能切号推荐**：当前账号剩余 ≤ 10% 或归零时推送系统通知，并在面板顶部智能推荐余量最充裕的备用账号，支持**一键切换**。
- **今日 / 近 7 天 / 本月 Token 与折算 API 费用看板**：
  - 高速扫描本地 `~/.codex/sessions` 日志（行首 256 字节过滤 + 字节偏移增量续读 + 去重 + 持久化缓存，18 GB 日志热刷新仅 ~15 ms）。
  - 展示 **今日 / 7天 / 本月累计 Token 消耗、缓存命中率、折合美元 & 人民币 API 估值**、**按模型消耗拆分 Top 3** 与 Apple 屏幕时间式 7 天交互柱状图。
- **电量 / 额度变化趋势图（24H / 7天，与用量看板合一 Tab）**：与 Token 费用整合为同一张 Tab 卡片，一屏完整呈现无需滚动；融合本地持久化采样与历史 `rate_limits` 日志，还原通宵挂机期间的真实消耗曲线，**自动标注最低余量点与直角垂直重置回满节点**，支持鼠标滑动十字游标精确读数。
- **免重启无感切号通道 + 防封号自动接力（独家）**：通过官方原生 `CODEX_APP_SERVER_WS_URL` 本地回环 WebSocket 通道接入桌面端，**不改官方客户端、不注入内存、不碰内部私有接口**；一次接入后切号仅静默热重载后台 `app-server`（~2 秒），**桌面窗口完全不关闭自动重连生效**；可选开启「额度耗尽自动安全接力」（内置触底阈值、任务空闲守卫、15 分钟冷却与每小时上限 2 次共 5 道风控护栏）。
- **每日定时自动唤醒（提前启动 5 小时刷新倒计时）**：每天在设定时间（如 `08:00`）自动发送极简无存储请求（`store: false`、不留聊天记录、不打断正在使用的桌面端或 CLI 会话），支持唤醒当前账号或全部已绑定账号，提前开启 5h 窗口倒计时并推送系统通知，提醒把本轮额度尽早用掉；支持「⚡ 立即唤醒」手动测试。
- **Tibo 全员重置预告（中文优先）**：追踪 Tibo（`@thsottiaux`）全员重置预告、24H / 48H 概率与系统通知，英文推文自动翻译润色为中文，支持一键切换「显示原文 / 显示中文」与直达 X 原帖。
- **全自动静默更新**：统一 `latest.json` 清单协议（支持 GitHub Releases 与自建 HTTPS 服务器），后台自动预下载并强制 **SHA-256** 校验，底部展示真实更新日志，点击即更或下次启动自动升级。

---

## 开箱即用（零依赖）

**下载安装即可直接使用，无需单独安装 Node.js 或任何命令行工具。**

发布包已合规内置 [`@loongphy/codex-auth`](https://github.com/Loongphy/codex-auth)（MIT 协议，详见 [THIRD_PARTY_NOTICES.md](./THIRD_PARTY_NOTICES.md)）对应平台的原生独立二进制文件（仅约 1.2 MB）。运行时优先调用内置版本，若找不到则自动回退到系统已安装的 `codex-auth`。

> **官方签名与公证**：macOS 双架构（Apple Silicon + Intel）安装包已通过 **Apple Developer ID Application** 官方签名、**Hardened Runtime** 加固与 **Apple 官方公证（Notarized）**，下载拖入「应用程序」即可直接双击打开，**零安全拦截弹窗**；Windows SmartScreen 弹窗点击「更多信息 → 仍要运行」即可。

---

## 从源码构建

### macOS

要求：macOS 13+，Xcode Command Line Tools（推荐 macOS 26+ SDK 以体验完整 Liquid Glass）。

```bash
swiftc -O -swift-version 5 Sources/*.swift \
  -framework AppKit -framework SwiftUI -framework Combine -framework UserNotifications -framework CryptoKit -framework Carbon \
  -o build/CodexSwitch

# 运行自动化回归测试
bash Tests/run.sh
```

### Windows

要求：Windows 10 (19041+) / Windows 11，.NET 8 SDK，Windows App SDK 工作负载。

```powershell
cd windows
dotnet restore CodexDeck.csproj
dotnet build CodexDeck.csproj -c Release -p:Platform=x64

# 运行 Windows 单元测试
dotnet run --project CodexDeck.Tests/CodexDeck.Tests.csproj -c Release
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
  "version": "2.0.0",
  "releaseNotes": "更新说明",
  "publishedAt": "2026-12-27T00:00:00Z",
  "platforms": {
    "darwin-arm64": {
      "url": "https://github.com/lumofyi/lumo-codex-deck/releases/download/v2.0.0/Lumo-CodexDeck-2.0.0-macOS-arm64.zip",
      "sha256": "<sha256>"
    },
    "darwin-x64": {
      "url": "https://github.com/lumofyi/lumo-codex-deck/releases/download/v2.0.0/Lumo-CodexDeck-2.0.0-macOS-x64.zip",
      "sha256": "<sha256>"
    },
    "win-x64": {
      "url": "https://github.com/lumofyi/lumo-codex-deck/releases/download/v2.0.0/Lumo-CodexDeck-2.0.0-win-x64.zip",
      "sha256": "<sha256>"
    }
  }
}
```

每次发版只需打标签（如 `git tag v2.0.1 && git push origin v2.0.1`），`.github/workflows/release.yml` 会自动构建三平台产物、计算 SHA-256、从 `CHANGELOG.md` 提取更新日志生成 `latest.json` 并发布到 GitHub Releases。

---

## 隐私与安全说明

- 所有账号凭据均由本地 `codex-auth` 管理，Lumo CodexDeck **不会**将任何令牌、Cookie 或邮箱上传至任何第三方服务器。
- 本地缓存与重置记录文件权限限制为 `0600`（仅当前用户可读写）。
- 自动更新包强制走 HTTPS 且下载后执行 **SHA-256** 完整性校验，校验失败立即中止安装。

---

## 支持与交流

- **官方网站 / AI 工具导航**：[https://lumofyi.com](https://lumofyi.com)（简光导航 · Lumo）
- **反馈问题与建议**：[GitHub Issues](https://github.com/lumofyi/lumo-codex-deck/issues)
- **开源协议**：[MIT License](./LICENSE)

如果这个工具对你有帮助，欢迎点一个 ⭐ Star，并把 **[简光导航（lumofyi.com）](https://lumofyi.com)** 加入书签！
