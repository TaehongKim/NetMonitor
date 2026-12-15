#!/bin/bash
set -euo pipefail
SCRIPT="$(cd "$(dirname "$0")" && pwd)/$(basename "$0")"
PLIST="/Library/LaunchDaemons/com.netmonitor.helper.plist"
HELPER="/Library/Application Support/NetMonitor/NetMonitorHelper"
SERVICE="system/com.netmonitor.helper"

if [[ "${1:-}" == "--remove-helper" ]]; then
    [[ "$(id -u)" == 0 && $# == 1 ]] || { echo "Root is required." >&2; exit 1; }
    [[ -f "$PLIST" && ! -L "$PLIST" && "$(stat -f %u "$PLIST")" == 0 && -f "$HELPER" && ! -L "$HELPER" && "$(stat -f %u "$HELPER")" == 0 ]] || { echo "Helper installation is missing or unsafe; no files removed." >&2; exit 1; }
    if launchctl print "$SERVICE" >/dev/null 2>&1; then
        launchctl bootout system "$PLIST"
    fi
    if launchctl print "$SERVICE" >/dev/null 2>&1; then
        echo "Helper is still running; no files removed." >&2; exit 1
    fi
    if ! "$HELPER" --uninstall-check; then
        launchctl bootstrap system "$PLIST" || echo "Could not restart helper." >&2
        echo "Restore the service order and delete all rules in the app before removal. (To update, just run install.sh again.)" >&2
        exit 1
    fi
    rm -f "$PLIST" "$HELPER" "/Library/Application Support/NetMonitor/client-requirement"
    echo "Helper removed. State files were retained."
    exit 0
fi

[[ $# == 0 && "$(id -u)" != 0 ]] || { echo "Run as the logged-in user without arguments." >&2; exit 2; }
sudo "$SCRIPT" --remove-helper
echo "The app and user settings were retained. Remove $HOME/Applications/NetMonitor.app manually if desired."
