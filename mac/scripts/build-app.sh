#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
swift build -c release
BIN_DIR="$(swift build -c release --show-bin-path)"
APP="$ROOT/build/NetMonitor.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/NetMonitorApp" "$APP/Contents/MacOS/NetMonitorApp"
cp "$ROOT/Resources/Info.plist" "$APP/Contents/Info.plist"
cp "$ROOT/Resources/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
ditto "$ROOT/Resources/en.lproj" "$APP/Contents/Resources/en.lproj"
ditto "$ROOT/Resources/ko.lproj" "$APP/Contents/Resources/ko.lproj"
ditto "$BIN_DIR/NetMonitor_NetMonitorApp.bundle" "$APP/Contents/Resources/NetMonitor_NetMonitorApp.bundle"
codesign --force --sign - "$APP"
cp "$BIN_DIR/NetMonitorHelper" "$ROOT/build/NetMonitorHelper"
codesign --force --sign - "$ROOT/build/NetMonitorHelper"
echo "Built $APP"
