set -eu
mkdir -p build
xcrun swiftc -swift-version 5 Sources/{AppModel,CodexCleanerService,CodexConfigService,CodexHealthService,CodexService,CodexThemeService,DeviceLoginSession,QuotaHistoryService,ResetStore,SeamlessSwitchEngine,SessionHistoryService,ThemeSkin,TiboService,TokenStatsService,UpdateService,WakeUpService}.swift Tests/main.swift -o build/AccountTests
build/AccountTests -autoRestartChatGPT YES
