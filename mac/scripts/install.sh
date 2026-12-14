#!/bin/bash
# Installs or updates NetMonitor (app + root helper) in one step.
# - Run from the repository (mac/scripts/install.sh): builds from source first.
# - Run from a distribution folder made by package.sh (install.sh next to NetMonitor.app): uses the prebuilt files.
# An update keeps rules, the pinned service order and managed routes; only the binaries and the app's code
# requirement are replaced.
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
SCRIPT="$HERE/$(basename "$0")"
SUPPORT="/Library/Application Support/NetMonitor"
STATE="$SUPPORT/state"
PLIST="/Library/LaunchDaemons/com.netmonitor.helper.plist"
HELPER="$SUPPORT/NetMonitorHelper"
REQFILE="$SUPPORT/client-requirement"
SERVICE="system/com.netmonitor.helper"

root_owned_file() { [[ -f "$1" && ! -L "$1" && "$(stat -f %u "$1")" == 0 ]]; }

if [[ "${1:-}" == "--install-helper" ]]; then
    PAYLOAD="${2:-}"; REQ="${3:-}"
    [[ "$(id -u)" == 0 && $# == 3 && -d "$PAYLOAD" && -n "$REQ" ]] || { echo "Root is required." >&2; exit 1; }
    NEW_HELPER="$PAYLOAD/NetMonitorHelper"; NEW_PLIST="$PAYLOAD/com.netmonitor.helper.plist"
    [[ -f "$NEW_HELPER" && ! -L "$NEW_HELPER" && -f "$NEW_PLIST" && ! -L "$NEW_PLIST" ]] || { echo "Helper files are missing from $PAYLOAD." >&2; exit 1; }
    codesign --verify --strict "$NEW_HELPER"
    plutil -lint "$NEW_PLIST" >/dev/null
    printf '%s' "$REQ" | csreq -r- -b /dev/null || { echo "Invalid client requirement." >&2; exit 1; }
    [[ ! -L "$SUPPORT" && ! -L "$STATE" ]] || { echo "Symbolic-link installation; refusing." >&2; exit 1; }

    if [[ -e "$HELPER" || -L "$HELPER" ]]; then
        # Update: replace binaries and requirement, keep state.
        root_owned_file "$HELPER" && root_owned_file "$PLIST" || { echo "Existing helper installation is unsafe; nothing changed." >&2; exit 1; }
        [[ -d "$SUPPORT" && "$(stat -f '%u:%Lp' "$SUPPORT")" == "0:755" ]] || { echo "Unsafe support directory." >&2; exit 1; }
        [[ ! -L "$REQFILE" ]] && { [[ ! -e "$REQFILE" ]] || root_owned_file "$REQFILE"; } || { echo "Unsafe client requirement file." >&2; exit 1; }
        BACKUP="$(mktemp -d "$SUPPORT/.update.XXXXXX")"
        cp -p "$HELPER" "$BACKUP/NetMonitorHelper"; cp -p "$PLIST" "$BACKUP/plist"
        [[ -e "$REQFILE" ]] && cp -p "$REQFILE" "$BACKUP/client-requirement"
        rollback() {
            echo "Update failed; restoring the previous helper." >&2
            launchctl bootout system "$PLIST" 2>/dev/null || true
            cp -p "$BACKUP/NetMonitorHelper" "$HELPER"; cp -p "$BACKUP/plist" "$PLIST"
            if [[ -e "$BACKUP/client-requirement" ]]; then cp -p "$BACKUP/client-requirement" "$REQFILE"; else rm -f "$REQFILE"; fi
            launchctl bootstrap system "$PLIST" || echo "Could not restart the previous helper." >&2
            rm -rf "$BACKUP"
        }
        trap rollback EXIT
        if launchctl print "$SERVICE" >/dev/null 2>&1; then launchctl bootout system "$PLIST"; fi
        for _ in 1 2 3 4 5 6 7 8 9 10; do launchctl print "$SERVICE" >/dev/null 2>&1 || break; sleep 0.5; done
        ! launchctl print "$SERVICE" >/dev/null 2>&1 || { echo "Helper is still running." >&2; exit 1; }
        install -o root -g wheel -m 755 "$NEW_HELPER" "$SUPPORT/.NetMonitorHelper.new"
        mv -f "$SUPPORT/.NetMonitorHelper.new" "$HELPER"
        install -o root -g wheel -m 644 "$NEW_PLIST" "$PLIST"
        printf '%s\n' "$REQ" > "$SUPPORT/.client-requirement.new"
        chown root:wheel "$SUPPORT/.client-requirement.new"; chmod 644 "$SUPPORT/.client-requirement.new"
        mv -f "$SUPPORT/.client-requirement.new" "$REQFILE"
        xattr -c "$HELPER" 2>/dev/null || true
        launchctl bootstrap system "$PLIST"
        trap - EXIT
        rm -rf "$BACKUP"
        echo "Helper updated. Rules, service order and routes were retained."
        exit 0
    fi

    # Fresh install.
    [[ ! -e "$PLIST" && ! -L "$PLIST" && ! -e "$REQFILE" && ! -L "$REQFILE" ]] || { echo "Partial installation found; run uninstall.sh or remove it manually." >&2; exit 1; }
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
    trap 'rm -f "$PLIST" "$HELPER" "$REQFILE"' EXIT
    printf '%s\n' "$REQ" > "$REQFILE"; chown root:wheel "$REQFILE"; chmod 644 "$REQFILE"
    install -o root -g wheel -m 755 "$NEW_HELPER" "$HELPER"
    xattr -c "$HELPER" 2>/dev/null || true
    install -o root -g wheel -m 644 "$NEW_PLIST" "$PLIST"
    if ! launchctl bootstrap system "$PLIST"; then
        echo "Could not start helper; installed helper files were removed." >&2
        exit 1
    fi
    trap - EXIT
    echo "Helper installed. Existing state was retained."
    exit 0
fi

[[ $# == 0 && "$(id -u)" != 0 ]] || { echo "Run as the logged-in user without arguments." >&2; exit 2; }

if [[ -d "$HERE/NetMonitor.app" ]]; then
    PAYLOAD="$HERE"                       # distribution folder from package.sh
else
    "$HERE/build-app.sh"                  # repository: build from source
    PAYLOAD="$(cd "$HERE/.." && pwd)/build"
fi

APP_DEST="$HOME/Applications/NetMonitor.app"
STAGED="$HOME/Applications/.NetMonitor.app.new"
[[ ! -L "$APP_DEST" ]] || { echo "$APP_DEST is a symbolic link; refusing." >&2; exit 1; }
mkdir -p "$HOME/Applications"
rm -rf "$STAGED"
trap 'rm -rf "$STAGED"' EXIT
ditto "$PAYLOAD/NetMonitor.app" "$STAGED"
xattr -cr "$STAGED" 2>/dev/null || true
codesign --verify --strict "$STAGED"
# Only this app build may talk to the root helper: pin its designated requirement
# (a cdhash for ad-hoc builds, the certificate identity for Apple Development builds).
APP_REQ="$(codesign -d -r- "$STAGED" 2>&1 | sed -n 's/^# designated => //p;s/^designated => //p' | head -1)"
[[ -n "$APP_REQ" ]] || { echo "Could not read the app's code requirement." >&2; exit 1; }

echo "Installing the helper requires an administrator password."
if ! sudo "$SCRIPT" --install-helper "$PAYLOAD" "$APP_REQ"; then
    echo "Helper installation failed. Nothing was changed in $APP_DEST." >&2
    exit 1
fi

# The helper now accepts only the new app, so swap it in.
if pgrep -x NetMonitorApp >/dev/null; then
    osascript -e 'quit app id "com.netmonitor.mac"' >/dev/null 2>&1 || true
    for _ in 1 2 3 4 5 6 7 8 9 10; do pgrep -x NetMonitorApp >/dev/null || break; sleep 0.5; done
    pkill -x NetMonitorApp 2>/dev/null || true
fi
rm -rf "$APP_DEST"
mv "$STAGED" "$APP_DEST"
trap - EXIT
echo "Installed app at $APP_DEST"
open "$APP_DEST" || true
