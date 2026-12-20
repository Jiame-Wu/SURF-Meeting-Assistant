#!/bin/zsh
set -eu
cd "$(dirname "$0")"
TASK_WORK="${SURF_BUILD_DIR:-${TMPDIR:-/tmp}/surf-meeting-assistant-build}"
mkdir -p "$TASK_WORK/swift-cache"
TASK_WORK="$(cd "$TASK_WORK" && pwd)"
xcrun swiftc -swift-version 5 -module-cache-path "$TASK_WORK/swift-cache" Core.swift Materials.swift DocumentReader.swift Tests.swift -o "$TASK_WORK/core-tests"
"$TASK_WORK/core-tests"
xcrun swiftc -swift-version 5 -parse-as-library -D AUDIO_TEST -module-cache-path "$TASK_WORK/swift-cache" Core.swift Materials.swift DocumentReader.swift MaterialsView.swift Main.swift AudioTests.swift -o "$TASK_WORK/audio-tests"
"$TASK_WORK/audio-tests"
