set -eu
mkdir -p build
swiftc -swift-version 5 Sources/{AppModel,CodexService,DeviceLoginSession,QuotaHistoryService,ResetStore,TiboService,TokenStatsService,UpdateService,WakeUpService}.swift Tests/main.swift -o build/AccountTests
build/AccountTests -autoRestartChatGPT YES
