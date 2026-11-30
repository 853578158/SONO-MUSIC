#!/bin/zsh
set -euo pipefail
cd "${0:A:h}/.."
mkdir -p .build/validation ../Sono-Player-macOS-Files/temporary/module-cache
CONFIGURATION="${SONO_TEST_CONFIGURATION:-debug}"
case "$CONFIGURATION" in
    debug) OPTIMIZATION=-Onone ;;
    release) OPTIMIZATION=-O ;;
    *) print -u2 'SONO_TEST_CONFIGURATION must be debug or release'; exit 2 ;;
esac
SDK_PATH="$(xcrun --sdk macosx26.5 --show-sdk-path)"
SDKROOT="$SDK_PATH" swiftc "$OPTIMIZATION" -sdk "$SDK_PATH" -module-cache-path ../Sono-Player-macOS-Files/temporary/module-cache -D DEBUG -D SONO_VALIDATION -parse-as-library -swift-version 6 -target arm64-apple-macos26.0 \
    Sources/SonoPlayer/*.swift \
    Tests/SonoPlayerTests/LyricsTests.swift Tests/SonoPlayerTests/LyricsArtworkPreparationTests.swift Tests/SonoPlayerTests/CapsuleSelectionTests.swift Tests/SonoPlayerTests/BrowsePerformanceTests.swift Tests/SonoPlayerTests/PlayerTests.swift Tests/SonoPlayerTests/OnlineTests.swift Tests/SonoPlayerTests/Stage2BoundaryTests.swift Tests/SonoPlayerTests/AlignmentTests.swift Tests/SonoPlayerTests/PlaybackRecoveryTests.swift Tests/SonoPlayerTests/ReplicaInputTests.swift Tests/SonoPlayerTests/ReplicaEvidence.swift Tests/SonoPlayerTests/CarouselMotionTests.swift Tests/SonoPlayerTests/BrowseInteractionTests.swift -o .build/validation/SonoValidation
if [[ "${1:-}" != --build-only ]]; then .build/validation/SonoValidation "$@"; fi
