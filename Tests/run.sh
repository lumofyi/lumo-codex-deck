set -eu
mkdir -p build
xcrun swiftc -swift-version 5 Sources/{AppModel,CodexService,DeviceLoginSession,QuotaHistoryService,ResetStore,SeamlessSwitchEngine,ThemeSkin,TiboService,TokenStatsService,UpdateService,WakeUpService}.swift Tests/main.swift -o build/AccountTests
build/AccountTests -autoRestartChatGPT YES
