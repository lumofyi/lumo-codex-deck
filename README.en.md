<div align="center">
  <a href="https://lumofyi.com">
    <img src="./assets/lumo-brand.png" width="76" alt="Lumo Logo" style="border-radius: 16px;" />
  </a>

  # Lumo CodexDeck

  [简体中文](./README.md) · **English**

  **Crafted by [Lumo AI Directory · lumofyi.com](https://lumofyi.com)**

  A native **macOS (Apple Silicon & Intel)** & **Windows** multi-account switcher, daily token & API-cost dashboard, and global quota reset tracker for Codex / ChatGPT.

  [![Website](https://img.shields.io/badge/Lumo-lumofyi.com-B13621?style=flat-square)](https://lumofyi.com)
  [![License](https://img.shields.io/badge/License-MIT-blue?style=flat-square)](./LICENSE)
  [![macOS](https://img.shields.io/badge/macOS-Liquid%20Glass%20(arm64%20%2B%20x64)-black?style=flat-square)](#download)
  [![Windows](https://img.shields.io/badge/Windows-Fluent%202%20%2F%20Mica-0078D4?style=flat-square)](#download)

  <br />

  <table>
    <tr>
      <td align="center"><img src="./docs/images/preview-light.png" width="320" alt="Lumo CodexDeck Light Mode" /><br /><sub>macOS Light Mode (Liquid Glass)</sub></td>
      <td align="center"><img src="./docs/images/preview-dark.png" width="320" alt="Lumo CodexDeck Dark Mode" /><br /><sub>macOS Dark Mode (Liquid Glass)</sub></td>
    </tr>
  </table>

  <a name="download"></a>
  ### Download (Zero Dependencies · Ready Out of the Box)

  | Platform | Direct Download | Notes |
  | --- | --- | --- |
  | **macOS (Apple Silicon)** | [Download macOS arm64 (.dmg)](https://github.com/lumofyi/lumo-codex-deck/releases/latest/download/Lumo-CodexDeck-macOS-arm64.dmg) | Drag to Applications; `codex-auth` bundled |
  | **macOS (Intel)** | [Download macOS x64 (.dmg)](https://github.com/lumofyi/lumo-codex-deck/releases/latest/download/Lumo-CodexDeck-macOS-x64.dmg) | Native x86_64 build; `codex-auth` bundled |
  | **Windows (x64)** | [Download Windows Setup (.exe)](https://github.com/lumofyi/lumo-codex-deck/releases/latest/download/Lumo-CodexDeck-win-x64-Setup.exe) | Standard installer; `codex-auth.exe` bundled |

  [All Releases & Changelog →](https://github.com/lumofyi/lumo-codex-deck/releases)
</div>

---

## Highlights

- **Native macOS Liquid Glass UI**: Pure Swift + AppKit + SwiftUI with native `.glassEffect` on macOS 26+ (graceful fallback on macOS 13–25), supporting both **Apple Silicon (`arm64`)** and **Intel (`x64`)**, plus a permission-free global hotkey **`⌘⇧C`** to toggle the popover anywhere.
- **Native Windows 11 Fluent 2 UI**: Built with **.NET 8 + WinUI 3**, **Mica Alt** backdrop, system tray context menu, launch-at-startup, and full feature parity with macOS.
- **Desktop App / CLI Mode Switcher**: Pick your workflow at the top — **Desktop Mode** automatically restarts ChatGPT after switching; **CLI Mode** updates local `~/.codex/auth.json` without interrupting your desktop app and launches `codext` / `codex` in your terminal.
- **Complete Account Management**: Verified account switching, official device-code login, custom alias renaming, account removal, and **reset credit (`reset_credits`) detection & one-click redemption**.
- **Low-Quota Alerts & Smart Switch Recommendation**: Automatically alerts you when your active account drops to ≤ 10% and suggests the healthiest backup account with a one-click switch button.
- **Daily / 7-Day / Monthly Token & Estimated API Cost Dashboard**:
  - Ultra-fast local scanner for `~/.codex/sessions` (256-byte header filter + byte-offset incremental seek + deduplication + persistent cache — refreshes an 18 GB session folder in ~15 ms).
  - Displays **Today / 7-Day / Month-to-Date tokens, Prompt Cache hit rate, estimated OpenAI API value (USD & CNY)**, **Top-3 per-model breakdown**, and an interactive 7-day bar chart.
- **24H / 7D Quota Trend Chart (Unified Tab with Usage)**: Combined with the Token/Cost card into a compact single-screen tabbed panel; persists snapshots locally and merges historical `rate_limits` from `~/.codex/sessions`, highlighting overnight lows and sharp vertical reset jumps back to `100%` with interactive hover scrubbing.
- **Zero-Restart Seamless Switch Channel & Anti-Ban Auto-Relay**: Connects the desktop app via the official `CODEX_APP_SERVER_WS_URL` loopback WebSocket transport (zero binary patching, zero injection, 100% official OAuth & TLS). After launching once in seamless mode, switching accounts hot-reloads only the background `codex app-server` (~2s) while your desktop window stays open and reconnects automatically. Optional safe auto-relay includes 5 anti-ban guardrails (≤5% trigger, ≥25% healthy backup, 45s session-idle check, 15-min cooldown, and max 2 relays/hour).
- **Daily Scheduled Auto Wake-Up**: Automatically sends an ultra-light, non-persistent (`store: false`) wake-up ping at your chosen time (e.g. `08:00`) for your active account or all bound accounts without switching `~/.codex/auth.json` or interrupting open sessions, starting the 5-hour quota refresh clock early and notifying you so quota never goes to waste.
- **Global Reset Tracker (Tibo)**: Live 24H / 48H reset probabilities, ETA countdown, confirmed reset history, and bilingual Chinese/original quote toggle.
- **Silent Background Auto-Update**: Checks `latest.json`, downloads & verifies **SHA-256** in the background, displays real release notes, and upgrades on click or next launch.

---

## Zero Dependencies

No Node.js or global CLI setup required. Release artifacts bundle the standalone native binary from [`@loongphy/codex-auth`](https://github.com/Loongphy/codex-auth) under the MIT license (see [THIRD_PARTY_NOTICES.md](./THIRD_PARTY_NOTICES.md)).

> **Signed & Notarized**: macOS releases (Apple Silicon & Intel) are officially signed with an **Apple Developer ID Application** certificate (**Hardened Runtime** + secure timestamp) and **Apple Notarized** with stapled tickets — drag to Applications and launch directly with zero Gatekeeper warnings. On Windows SmartScreen, choose *More info → Run anyway*.

---

## Build From Source

### macOS

```bash
swiftc -O -swift-version 5 Sources/*.swift \
  -framework AppKit -framework SwiftUI -framework Combine -framework UserNotifications -framework CryptoKit -framework Carbon \
  -o build/CodexSwitch

bash Tests/run.sh
```

### Windows

```powershell
cd windows
dotnet restore CodexDeck.csproj
dotnet build CodexDeck.csproj -c Release -p:Platform=x64
dotnet run --project CodexDeck.Tests/CodexDeck.Tests.csproj -c Release
```

---

## Privacy & Security

- All credentials stay strictly on your machine and are managed locally via `codex-auth`. No tokens, cookies, or emails are uploaded anywhere.
- Auto-update downloads require HTTPS and enforce strict **SHA-256** verification before installation.

## Links

- **Website**: [https://lumofyi.com](https://lumofyi.com) (Lumo AI Directory)
- **Issues & Feature Requests**: [GitHub Issues](https://github.com/lumofyi/lumo-codex-deck/issues)
- **License**: [MIT](./LICENSE)
