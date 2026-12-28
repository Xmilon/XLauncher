#!/bin/sh
# Installs the xlauncher program with what it needs, then XLauncher on the iPhone:
#   curl -fsSL https://raw.githubusercontent.com/Xmilon/XLauncher/main/install.sh | sh
# For Linux. On Windows, install.ps1 does the same. Everything is in main, so a download that stops halfway runs nothing.
set -eu

main() {
    [ "$(uname -s)" = Linux ] || die "This is for Linux. On Windows, use install.ps1 (see the README)."
    case $(uname -m) in
        x86_64 | aarch64) arch=$(uname -m) ;;
        *) die "There is no xlauncher for $(uname -m) yet." ;;
    esac
    # The one thing it needs from the system: usbmuxd talks to iPhones on USB.
    if ! PATH=$PATH:/usr/sbin:/sbin command -v usbmuxd >/dev/null; then
        echo "Installing usbmuxd, which talks to iPhones on USB."
        if command -v pacman >/dev/null; then root pacman -S --needed --noconfirm usbmuxd || root pacman -Sy --needed --noconfirm usbmuxd # its list may be old
        elif command -v apt-get >/dev/null; then root apt-get update && root apt-get install -y usbmuxd
        elif command -v dnf >/dev/null; then root dnf install -y usbmuxd
        elif command -v zypper >/dev/null; then root zypper --non-interactive install usbmuxd
        else die "Install usbmuxd with your package manager, then run this again."; fi
        # It starts when an iPhone is plugged in; for one that is in already, this says so again.
        if command -v udevadm >/dev/null; then root udevadm trigger --action=add --subsystem-match=usb 2>/dev/null || true; fi
    fi
    bin=$HOME/.local/bin
    mkdir -p "$bin"
    echo "Downloading xlauncher"
    curl -fL --progress-bar -o "$bin/xlauncher.new" "https://github.com/Xmilon/XLauncher/releases/latest/download/xlauncher-linux-$arch"
    chmod +x "$bin/xlauncher.new"
    mv "$bin/xlauncher.new" "$bin/xlauncher"
    case :$PATH: in *":$bin:"*) ;; *) echo "Add $bin to your PATH to run xlauncher later." ;; esac
    # This script itself comes through standard input, so questions go to the terminal.
    if (: </dev/tty) 2>/dev/null; then "$bin/xlauncher" install </dev/tty; else echo "Now run: $bin/xlauncher install"; fi
}

root() { if [ "$(id -u)" = 0 ]; then "$@"; else sudo "$@"; fi; }
die() { echo "$*" >&2; exit 1; }

main
