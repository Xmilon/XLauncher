#!/bin/bash
# Run by xlauncher-renew.path when the iPhone is plugged in, and hourly by xlauncher-renew.timer.
# Renews XLauncher when the iPhone is connected, and reminds daily once 3 days or less are left.
# Installs the saved ipa instead of rebuilding, so a Swift or SDK update cannot break renewal.
project=$(cd "$(dirname "$0")/../.." && pwd)
. "$project/tools/local.env" # udid
state=$HOME/.local/state/xlauncher-renew
day=86400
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

# Our own program (tools/installer), as install.sh or cargo puts it there. It closes XLauncher's apps, never revokes a
# certificate, and says so instead of asking when Apple wants a new sign-in: then run xlauncher login.
install() { XL_UDID=$udid timeout 900 "$HOME/.local/bin/xlauncher" install "$1" </dev/null; }

if (( $(age renewed) > day )) && connected; then
    if install "$project/XLauncher.ipa"; then
        touch "$state/renewed"
        rm -f "$state/reminded"
        notify "XLauncher renewed" "Good for 7 more days. You can unplug the iPhone."
        exit 0
    fi
    notify -u critical "XLauncher renewal failed" "Unlock the iPhone, close XLauncher, then unplug it and plug it back in. If that does not help, run xlauncher login. Also retries hourly. Log: journalctl --user -u xlauncher-renew"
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
