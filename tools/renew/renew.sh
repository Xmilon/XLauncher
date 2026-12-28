#!/bin/bash
# Run by xlauncher-renew.path when the iPhone is plugged in, and hourly by xlauncher-renew.timer.
# Renews XLauncher when the iPhone is connected, and reminds daily once 3 days or less are left.
# Installs the saved ipa instead of rebuilding, so a Swift or SDK update cannot break renewal.
project=$(cd "$(dirname "$0")/../.." && pwd)
. "$project/tools/local.env" # udid, app
state=$HOME/.local/state/xlauncher-renew
day=86400
set -o pipefail
mkdir -p "$state"

# Seconds since the state file was touched; huge when it does not exist.
age() { echo $(( $(date +%s) - $(stat -c %Y "$state/$1" 2>/dev/null || echo 0) )); }
notify() { notify-send -a "XLauncher renewal" "$@"; }
# usbmuxd creates its socket shortly before it lists the iPhone, so allow a few seconds.
connected() {
    for _ in {1..10}; do
        idevice_id -l 2>/dev/null | grep -qxF "$udid" && return
        sleep 1
    done
    return 1
}

# iOS does not replace XLauncher while one of its apps runs in the background, such as music. This file closes them.
container() { timeout 30 afcclient -u "$udid" --container "$app" -- "$@" >/dev/null 2>&1; }

# xtool asks a helper server for Apple's machine data. These share their machines (Sources/Anisette.swift), and one or
# another is always down, so take the first that answers. Needs xtool 1.26 or newer.
pick_server() {
    local server
    for server in https://ani.iloader.app https://ani.sidestore.{io,app,zip} https://ani.846969.xyz https://new.ani.sidestore.io; do
        [[ $(curl -sf -m 8 "$server/v3/client_info") == *client_info* ]] && { export XTL_OMNISETTE_URL=$server; return; }
    done
}

install() {
    pick_server
    container put -f /dev/null /Library/XLauncher/installing && sleep 4 # Guest/Install.m quits after 3 s
    for xtool in "$HOME/xtool-alt/squashfs-root/AppRun" "$HOME/.local/bin/xtool"; do
        # Closed stdin: never auto-accept a prompt to revoke a certificate. xtool then says "Cancelled." and still exits 0.
        # It asks when its copy of the signing key is gone: ~/.config/xtool/data/TEAM_ID.
        timeout 300 "$xtool" install --usb --udid "$udid" "$1" </dev/null 2>&1 | tee "$state/install.log" &&
            ! grep -q 'must be revoked\|Cancelled' "$state/install.log" && { container rm /Library/XLauncher/installing; return 0; }
    done
    container rm /Library/XLauncher/installing
    return 1
}

if (( $(age renewed) > day )) && connected; then
    if install "$project/XLauncher.ipa"; then
        touch "$state/renewed"
        rm -f "$state/reminded"
        notify "XLauncher renewed" "Good for 7 more days. You can unplug the iPhone."
        exit 0
    fi
    notify -u critical "XLauncher renewal failed" "Unlock the iPhone, close XLauncher, then unplug it and plug it back in. Also retries hourly. Log: journalctl --user -u xlauncher-renew"
fi

# shortcut: assumes a free Apple account's 7 days from the last renewal, change if the account becomes paid
left=$(( 7 * day - $(age renewed) ))
if [[ -e $state/renewed ]] && (( left <= 3 * day && $(age reminded) > day )); then
    if (( left > 0 )); then
        msg="Expires $(date -d "+$left seconds" '+%a %d %b, %H:%M'). Plug in and unlock the iPhone."
    else
        msg="Expired. Plug in and unlock the iPhone. Do not delete the app: that erases your data."
    fi
    # Mark as reminded only if it was shown: nobody sees it before login.
    notify -u critical "Renew XLauncher" "$msg" && touch "$state/reminded"
fi
exit 0
