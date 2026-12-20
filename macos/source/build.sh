#!/bin/zsh
set -eu
cd "$(dirname "$0")"
APP="../SURF Meeting Assistant.app"
TASK_WORK="${SURF_BUILD_DIR:-${TMPDIR:-/tmp}/surf-meeting-assistant-build}"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$TASK_WORK/swift-cache"
TASK_WORK="$(cd "$TASK_WORK" && pwd)"
xcrun swiftc -O -swift-version 5 -parse-as-library -module-cache-path "$TASK_WORK/swift-cache" -target arm64-apple-macosx14.0 Core.swift Materials.swift DocumentReader.swift MaterialsView.swift Main.swift -o "$APP/Contents/MacOS/ResearchAssistant.new"
mv "$APP/Contents/MacOS/ResearchAssistant.new" "$APP/Contents/MacOS/ResearchAssistant"
cp paper.txt literature.md general-instructions.txt "$APP/Contents/Resources/"
cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>ResearchAssistant</string>
<key>CFBundleIdentifier</key><string>local.surf.meeting-assistant</string>
<key>CFBundleName</key><string>SURF Meeting Assistant</string>
<key>CFBundleDisplayName</key><string>SURF Meeting Assistant</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleVersion</key><string>3</string>
<key>CFBundleShortVersionString</key><string>1.3.0</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>NSHighResolutionCapable</key><true/>
<key>NSMicrophoneUsageDescription</key><string>Capture meeting audio for English transcription.</string>
</dict></plist>
PLIST
/usr/bin/codesign --force --sign - "$APP"
print "Built: $APP"
