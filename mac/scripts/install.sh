#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SCRIPT="$ROOT/scripts/install.sh"
SUPPORT="/Library/Application Support/NetMonitor"
STATE="$SUPPORT/state"
PLIST="/Library/LaunchDaemons/com.netmonitor.helper.plist"
HELPER="$SUPPORT/NetMonitorHelper"

if [[ "${1:-}" == "--install-helper" ]]; then
    REQ="${2:-}"
    [[ "$(id -u)" == 0 && $# == 2 && -n "$REQ" ]] || { echo "Root is required." >&2; exit 1; }
    [[ ! -L "$SUPPORT" && ! -L "$STATE" && ! -e "$HELPER" && ! -L "$HELPER" && ! -e "$PLIST" && ! -L "$PLIST" ]] || { echo "Existing or symbolic-link installation; refusing to overwrite." >&2; exit 1; }
    if [[ -e "$SUPPORT" ]]; then
        [[ -d "$SUPPORT" && "$(stat -f '%u:%Lp' "$SUPPORT")" == "0:755" ]] || { echo "Unsafe support directory." >&2; exit 1; }
    else
        install -d -o root -g wheel -m 755 "$SUPPORT"
    fi
    if [[ -e "$STATE" ]]; then
        [[ -d "$STATE" && "$(stat -f '%u:%Lp' "$STATE")" == "0:700" ]] || { echo "Unsafe state directory." >&2; exit 1; }
    else
        install -d -o root -g wheel -m 700 "$STATE"
    fi
    codesign --verify --strict "$ROOT/build/NetMonitorHelper"
    printf '%s' "$REQ" | csreq -r- -b /dev/null || { echo "Invalid client requirement." >&2; exit 1; }
    REQFILE="$SUPPORT/client-requirement"
    [[ ! -e "$REQFILE" && ! -L "$REQFILE" ]] || { echo "Existing client requirement; refusing to overwrite." >&2; exit 1; }
    plutil -lint "$ROOT/Resources/com.netmonitor.helper.plist" >/dev/null
    trap 'rm -f "$PLIST" "$HELPER" "$REQFILE"' EXIT
    printf '%s\n' "$REQ" > "$REQFILE"; chown root:wheel "$REQFILE"; chmod 644 "$REQFILE"
    install -o root -g wheel -m 755 "$ROOT/build/NetMonitorHelper" "$HELPER"
    install -o root -g wheel -m 644 "$ROOT/Resources/com.netmonitor.helper.plist" "$PLIST"
    if ! launchctl bootstrap system "$PLIST"; then
        echo "Could not start helper; installed helper files were removed." >&2
        exit 1
    fi
    trap - EXIT
    echo "Helper installed. Existing state was retained."
    exit 0
fi

[[ $# == 0 && "$(id -u)" != 0 ]] || { echo "Run as the logged-in user without arguments." >&2; exit 2; }
# An installed helper only accepts the app build it was installed with. Replacing the app first would lock
# you out of the helper (and of "Restore service order"), so stop before touching anything.
[[ ! -e "$HELPER" && ! -L "$HELPER" ]] || { echo "A helper is already installed. Run scripts/uninstall.sh first (restore the service order and delete rules in the app before that)." >&2; exit 1; }
APP_DEST="$HOME/Applications/NetMonitor.app"
[[ ! -e "$APP_DEST" && ! -L "$APP_DEST" ]] || { echo "App already exists at $APP_DEST; refusing to overwrite." >&2; exit 1; }
"$ROOT/scripts/build-app.sh"
mkdir -p "$HOME/Applications"
mkdir "$APP_DEST"
if ! ditto "$ROOT/build/NetMonitor.app" "$APP_DEST"; then
    rm -rf "$APP_DEST"
    echo "Could not copy the app." >&2
    exit 1
fi
echo "Installing the helper requires an administrator password."
# Only the app you just installed may talk to the root helper: pin its designated requirement
# (a cdhash for ad-hoc builds, the certificate identity for Apple Development builds).
APP_REQ="$(codesign -d -r- "$APP_DEST" 2>&1 | sed -n 's/^# designated => //p;s/^designated => //p' | head -1)"
[[ -n "$APP_REQ" ]] || { echo "Could not read the app's code requirement." >&2; exit 1; }
if ! sudo "$SCRIPT" --install-helper "$APP_REQ"; then
    echo "Helper installation failed. The app remains at $APP_DEST." >&2
    exit 1
fi
echo "Installed app at $APP_DEST"
