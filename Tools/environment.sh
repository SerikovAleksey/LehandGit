# Sourced by build.sh and test.sh. Some CLT 27 releases omit SwiftUI macros.
sdk="${SDKROOT:-$(xcrun --sdk macosx26.5 --show-sdk-path 2>/dev/null || xcrun --sdk macosx --show-sdk-path)}"
mkdir -p .build
host="$(uname -m)"
flags=(-sdk "$sdk" -module-cache-path "$PWD/.build/cache" -swift-version 5)
app_sources=(Sources/{App,Commands,Comparison,Dialogs,Git,Graph,Operations,Shared,Status}.swift)
