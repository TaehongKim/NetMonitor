#!/bin/bash
# Builds a prebuilt distribution zip for other Macs: build/NetMonitor-mac-vX.Y.Z.zip (+ SHA256SUMS-mac.txt)
# On the target Mac: unzip, then run ./install.sh inside the NetMonitor folder (no Swift needed).
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
VERSION="$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$ROOT/Resources/Info.plist")"
ZIP="$ROOT/build/NetMonitor-mac-v$VERSION.zip"
UNIVERSAL="${UNIVERSAL:-1}" "$ROOT/scripts/build-app.sh"
DIST="$ROOT/build/dist/NetMonitor"
rm -rf "$ROOT/build/dist" "$ZIP"
mkdir -p "$DIST"
ditto "$ROOT/build/NetMonitor.app" "$DIST/NetMonitor.app"
cp "$ROOT/build/NetMonitorHelper" "$ROOT/build/com.netmonitor.helper.plist" "$DIST/"
cp "$ROOT/scripts/install.sh" "$ROOT/scripts/uninstall.sh" "$DIST/"
chmod 755 "$DIST/install.sh" "$DIST/uninstall.sh"
cat > "$DIST/README.txt" <<'TXT'
NetMonitor for macOS

Install or update:  ./install.sh      (administrator password required; rules are kept on update)
Remove:             in the app, press "Restore service order" and delete all rules, quit it, then ./uninstall.sh
TXT
ditto -c -k --norsrc --noextattr --keepParent "$DIST" "$ZIP"
(cd "$ROOT/build" && shasum -a 256 "$(basename "$ZIP")" > SHA256SUMS-mac.txt)
echo "Created $ZIP"
cat "$ROOT/build/SHA256SUMS-mac.txt"
lipo -archs "$DIST/NetMonitor.app/Contents/MacOS/NetMonitorApp" | sed 's/^/Architectures: /'
