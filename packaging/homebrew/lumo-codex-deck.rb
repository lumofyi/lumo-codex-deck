cask "lumo-codex-deck" do
  arch arm: "arm64", intel: "x64"

  version "2.0.0"
  sha256 :no_check

  url "https://github.com/lumofyi/lumo-codex-deck/releases/latest/download/Lumo-CodexDeck-macOS-#{arch}.dmg"
  name "Lumo CodexDeck"
  desc "Multi-account switcher, daily token & API cost dashboard, and global reset tracker for Codex / ChatGPT"
  homepage "https://lumofyi.com"

  depends_on macos: ">= :ventura"

  app "Lumo CodexDeck.app"

  postflight do
    system_command "/usr/bin/xattr",
                   args: ["-cr", "#{appdir}/Lumo CodexDeck.app"],
                   sudo: false
  end

  zap trash: [
    "~/Library/Application Support/LumoCodexDeck",
    "~/Library/Application Support/CodexSwitch",
    "~/Library/LaunchAgents/com.zengdada.codexswitch.plist",
    "~/Library/Preferences/com.zengdada.codexswitch.plist",
  ]
end
