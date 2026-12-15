#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
swift build -c release
BIN_DIR="$(swift build -c release --show-bin-path)"
if [[ "${UNIVERSAL:-0}" == 1 ]]; then
    # Build x86_64 separately and merge with lipo (Xcode's --arch build trips over the duplicate .strings/.xcstrings).
    X86=(-c release --triple x86_64-apple-macosx15.0 --scratch-path "$ROOT/.build-x86_64")
    swift build "${X86[@]}"
    X86_DIR="$(swift build "${X86[@]}" --show-bin-path)"
    UNI_DIR="$ROOT/.build/universal"; mkdir -p "$UNI_DIR"
    for bin in NetMonitorApp NetMonitorHelper; do lipo -create "$BIN_DIR/$bin" "$X86_DIR/$bin" -output "$UNI_DIR/$bin"; done
    BIN_APP="$UNI_DIR/NetMonitorApp"; BIN_HELPER="$UNI_DIR/NetMonitorHelper"
else
    BIN_APP="$BIN_DIR/NetMonitorApp"; BIN_HELPER="$BIN_DIR/NetMonitorHelper"
fi
APP="$ROOT/build/NetMonitor.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_APP" "$APP/Contents/MacOS/NetMonitorApp"
cp "$ROOT/Resources/Info.plist" "$APP/Contents/Info.plist"
cp "$ROOT/Resources/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
ditto "$ROOT/Resources/en.lproj" "$APP/Contents/Resources/en.lproj"
ditto "$ROOT/Resources/ko.lproj" "$APP/Contents/Resources/ko.lproj"
ditto "$BIN_DIR/NetMonitor_NetMonitorApp.bundle" "$APP/Contents/Resources/NetMonitor_NetMonitorApp.bundle"
codesign --force --sign - "$APP"
cp "$BIN_HELPER" "$ROOT/build/NetMonitorHelper"
codesign --force --sign - "$ROOT/build/NetMonitorHelper"
cp "$ROOT/Resources/com.netmonitor.helper.plist" "$ROOT/build/com.netmonitor.helper.plist"
echo "Built $APP"
