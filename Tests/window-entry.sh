set -eu
mkdir -p build
sources=()
for source in Sources/*.swift; do
    if [[ "$source" != Sources/main.swift ]]; then sources+=("$source"); fi
done
xcrun swiftc -sdk "$(xcrun --show-sdk-path)" -swift-version 5 -warnings-as-errors "${sources[@]}" Tests/WindowEntry.swift -o build/WindowEntryTests
build/WindowEntryTests
