# 更新日志

## v1.6.1 (2026-12-24)

- macOS 防止旧额度刷新覆盖新账号，切换后核对当前账号，登录保存及重启期间避免重复操作。
- macOS 等待 ChatGPT 正常退出，超时提示手动重启，取消强制退出。
- Windows 增加账号切换按钮与结果核对，切换后请手动重启已打开的桌面端。应用版本随发布标签同步。

## v1.6.0 (2026-12-23)

### 调整
- **移除实验性「无重启切换」功能**：因桌面端实测无效，移除 `experimentalHotSwitch` 开关与 `codex-auth app` 注入逻辑，默认回归稳定的「切换后自动重启 ChatGPT」方案。保留 Codex CLI 快捷入口与状态检测。

## v1.5.5 (2026-12-21)

### 优化
- **贴身悬浮气泡提示**：悬停提示改为直接显示在对应按钮旁边（零延迟深色圆角胶囊气泡，退出按钮使用醒目红色气泡），视线无需再跳到顶部。

## v1.5.4 (2026-12-21)

### 优化
- **零延迟悬停提示**：解决 macOS 菜单栏弹窗中原生 `.help` tooltip 经常不触发的问题。鼠标移入任意按钮、概率徽标或账号卡片时，顶部副标题**立即显示**对应操作说明（悬停退出按钮时文字同步变红）。

## v1.5.3 (2026-12-21)

### 优化
- **完善全界面悬浮提示文案**：补齐顶部按钮、账号卡片、概率徽标、底部操作栏与退出按钮的 `.help` 文案。
- **退出按钮悬停反馈**：右下角退出按钮鼠标悬停时柔和变红，直观区分退出操作。

## v1.5.2 (2026-12-21)

### 优化
- **底部更新卡片全新升级**：更新提示移至面板最底部，放大「立即更新」按钮并新增「稍后」按钮，完整展示该版本的更新日志（`releaseNotes`）。
- **CI 自动提取更新日志**：发布时自动从 `CHANGELOG.md` 提取对应版本的更新说明写入 `latest.json`。

## v1.5.0 (2026-12-21)

### 新增
- **提供标准 `.dmg` 与 `.exe` 安装包**：GitHub Releases 同时发布 `Lumo-CodexDeck-macOS-arm64.dmg`（拖拽安装）与 `Lumo-CodexDeck-win-x64-Setup.exe`（Inno Setup 标准安装向导），并在 `README.md` 顶部提供永久有效的最新版一键下载直链。
- 同步保留 `.zip` 产物供内置全自动更新器使用。

## v1.4.2 (2026-12-21)

### 新增
- **Codex CLI 未安装提醒与引导**：点击「CLI」或设置页「安装指引」时，若本地未检测到 `codex` / `codext`，弹出清晰提示支持一键复制安装命令或在终端打开安装指引。

## v1.4.1 (2026-12-21)

### 修复
- 修复点击 **「CLI」** 按钮时因 macOS Automation 权限限制导致 Terminal 未自动执行 `codex` / `codext` 的问题，改用免权限 `.command` 可执行脚本拉起，100% 自动进入 CLI。

## v1.4.0 (2026-12-21)

### 新增
- **全自动静默更新闭环**：发现新版本后后台自动预下载并校验 SHA-256；下载就绪后主面板顶部直接展示「立即更新」按钮，若用户未点击，**下次打开应用时也会自动完成升级并重启**。
- **定期后台检查**：除启动时自动检查外，每 6 小时静默复查一次更新源。

## v1.3.0 (2026-12-21)

### 新增
- **Codex CLI 支持**：自动检测本机 `codex` 与增强版 `codext`，设置页展示当前状态，主面板底部新增「CLI」一键拉起终端按钮（优先启动支持免重启切换的 `codext`）。
- **实验性：桌面端无重启切换**：设置页新增默认关闭的「实验性：无重启切换」开关，开启后通过 `codex-auth app` 注入托管 `codext` CLI 启动桌面端，切换账号跳过重启。

## v1.2.0 (2026-12-21)

### 新增
- **内置 `codex-auth` 原生二进制（零依赖）**：macOS 与 Windows 发布包自动内置 [`@loongphy/codex-auth`](https://github.com/Loongphy/codex-auth) 独立可执行文件，下载打开即可使用，无需用户安装 Node.js 或全局 CLI。
- **合规许可文件**：新增 `THIRD_PARTY_NOTICES.md`，完整保留 `@loongphy/codex-auth` 的 MIT 版权声明。

## v1.1.0 (2026-12-21)

### 新增
- **Apple Liquid Glass 玻璃材质**：macOS 26+ 原生启用 `.glassEffect`，macOS 13–25 自动优雅降级为 `.ultraThinMaterial` 与高光描边。
- **跨平台自动更新**：新增基于统一 `latest.json` 清单的自动检查更新、SHA-256 校验与重启替换（支持 GitHub Releases 与自建服务器）。
- **Windows 端工程骨架**：新增 `.NET 8 + WinUI 3（Fluent 2 / Mica）` 工程、系统托盘与更新服务。
- **开源规范文件**：新增 `LICENSE`、`README.md`、`CONTRIBUTING.md`、`SECURITY.md`、`.gitignore` 与 GitHub Actions 双端 CI/CD 流水线。

### 修复
- 修复 `window_minutes` 忽略导致的 Pro Lite 周额度错标为 5 小时额度问题。
- 修复 `CodexService.run()` 大输出管道死锁风险与离线缓存误判过期问题。
- 修复 `DeviceLoginSession` UTF-8 分块解码丢字、`#ImplicitStrongCapture` 及取消后 PID 复用风险。
- 修复 `AccountInfo.displayName` 对 `account` / `accounting` 等别名的错误解析。
- 修复 `TiboService` 超时 `URLSession` 泄漏并改为并行请求。
