#!/bin/bash
# Sets up this PC to build XLauncher, step by step: tools, the big library, tools/local.env, a build, and (if you say y) an install.
# Safe to run again: it skips what is done and never overwrites tools/local.env.
set -euo pipefail
cd "$(dirname "$0")"
step() { printf '\n== %s\n' "$*"; }
missing=0
need() { # command, how to install it
    if command -v "$1" >/dev/null; then echo "ok    $1"; else echo "MISSING $1: $2"; missing=1; fi
}

step "1/6 Checking tools"
need swift "https://swift.org/install/linux/ (Arch: yay -S swift-bin)"
need xtool "download the AppImage from https://github.com/xtool-org/xtool/releases, put it in your PATH as xtool, then run: xtool setup"
need idevice_id "Arch: sudo pacman -S libimobiledevice usbmuxd | Debian/Ubuntu: sudo apt install libimobiledevice-utils usbmuxd | Fedora: sudo dnf install libimobiledevice-utils usbmuxd"
need usbmuxd "same package list as idevice_id above"
need cargo "only for tools/phone. Arch: sudo pacman -S rust | Debian/Ubuntu: sudo apt install cargo | Fedora: sudo dnf install cargo"
for tool in python3 curl zip unzip openssl; do need "$tool" "Arch: sudo pacman -S $tool | Debian/Ubuntu: sudo apt install $tool | Fedora: sudo dnf install $tool"; done
if [[ -d $HOME/.config/swiftpm/swift-sdks/darwin.artifactbundle ]]; then echo "ok    iOS SDK"; else echo "MISSING iOS SDK: run xtool setup (it needs Xcode.xip from Apple)"; missing=1; fi
# build.sh calls Swift's own clang at this path, where Arch's swift-bin puts it.
clang=$(swiftc -print-target-info 2>/dev/null | sed -n 's/.*"runtimeResourcePath": "\(.*\)\/lib\/swift".*/\1/p')/bin/clang
[[ -x $clang ]] || { echo "MISSING clang next to Swift ($clang): install the full Swift toolchain from swift.org/install"; missing=1; }
(( missing == 0 )) || { echo; echo "Install what is missing above, then run ./setup.sh again."; exit 1; }

step "2/6 Downloading the library that is too big for git"
vendor/fetch.sh && echo "ok"

step "3/6 Your iPhone and Apple team (tools/local.env)"
if [[ -f tools/local.env ]]; then
    echo "tools/local.env exists, keeping it."
else
    mapfile -t phones < <(idevice_id -l 2>/dev/null)
    teams=("$HOME"/.config/xtool/data/??????????)
    if (( ${#phones[@]} != 1 )); then
        echo "Connect one iPhone with a cable, unlock it and tap Trust, then run ./setup.sh again. Skipping this for now."
    else
        if [[ ${#teams[@]} == 1 && -f ${teams[0]} ]]; then
            team=${teams[0]##*/}
        else
            read -rp "Your Apple team ID (10 letters and numbers, from xtool auth or developer.apple.com): " team || true
        fi
        [[ $team =~ ^[A-Z0-9]{10}$ ]] || { echo "That is not a team ID. Run ./setup.sh again."; exit 1; }
        umask 077
        printf 'udid=%s\napp=XTL-%s.com.example.XLauncher\n' "${phones[0]}" "$team" > tools/local.env
        echo "Saved tools/local.env. It stays on this PC and is not in git."
    fi
fi

step "4/6 Building"
./build.sh

step "5/6 Install on the iPhone"
answer=n
[[ -f tools/local.env ]] && { read -rp "Install XLauncher.ipa now? Go to the iPhone's Home Screen first. [y/N] " answer || true; }
if [[ $answer == [yY]* ]]; then
    . tools/local.env
    # Closed stdin: xtool can never accept a prompt to revoke a certificate.
    xtool install --usb --udid "$udid" XLauncher.ipa </dev/null
    echo "Installed. First time? Run tools/export-certificate cert.p12 and import that file in XLauncher, then delete it."
else
    echo "Skipped. Later: xtool install --usb XLauncher.ipa </dev/null"
fi
step "6/6 VS Code extension (optional)"
if command -v code >/dev/null && command -v npm >/dev/null; then
    answer=n
    read -rp "Install the VS Code extension that builds your apps and runs them on the iPhone? [y/N] " answer || true
    if [[ $answer == [yY]* ]]; then
        (cd tools/vscode && npm install --no-audit --no-fund && npm run package) && code --install-extension tools/vscode/xlauncher-device.vsix
    fi
else
    echo "Skipped: it needs VS Code (code) and Node.js (npm)."
fi
echo; echo "Done. Tests: bash check/run.sh"
