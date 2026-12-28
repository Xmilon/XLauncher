#!/bin/bash
# Run: bash check/xlauncher.sh   (uses fake tools and a temporary HOME, never touches the iPhone)
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
export HOME=$(mktemp -d)
trap 'rm -rf "$HOME"' EXIT
unset XDG_DATA_HOME
export PATH=$HOME/bin:$PATH LOG=$HOME/log
data=$HOME/.local/share/xlauncher
mkdir -p "$HOME/bin" "$HOME/xtool-alt/squashfs-root"
echo '[[ ! -e $HOME/plugged ]] || echo test' >"$HOME/bin/idevice_id"
echo ':' >"$HOME/bin/usbmuxd"
# Answers as a server, or saves the file that was asked for: a zip for the .ipa, else the script itself.
cat >"$HOME/bin/curl" <<E
for a; do [[ \$a != https:* ]] || url=\$a; done
while [[ \$# -gt 0 && \$1 != -o && \$1 != -*o ]]; do shift; done
case \$url in
    *ani.sidestore.app*) echo client_info ;;
    *.ipa) cp "$HOME/app.zip" "\$2" ;;
    */xlauncher) cp "$root/tools/xlauncher" "\$2" ;;
    *) exit 22 ;;
esac
E
cat >"$HOME/xtool-alt/squashfs-root/AppRun" <<'E'
echo "$* ${XTL_OMNISETTE_URL-}" >>"$LOG"
case "$1 $2" in
    "auth status") [[ -e $HOME/signedin ]] && { echo "Logged in."; sleep 0.1; echo "- Team ID: test"; } ;; # in two parts, as the real one
    "auth login") touch "$HOME/signedin" ;;
    *) [[ ! -e $HOME/revokes ]] || echo "Continue? (yes/no): Cancelled."; [[ ! -e $HOME/broken ]] ;;
esac
E
for f in "$HOME"/bin/* "$HOME/xtool-alt/squashfs-root/AppRun"; do sed -i '1i #!/bin/bash' "$f"; chmod +x "$f"; done
python3 -I -c 'import sys, zipfile; zipfile.ZipFile(sys.argv[1], "w").writestr("a", "b")' "$HOME/app.zip"
piped() { : >"$LOG"; (cd "$HOME" && bash -c "$(cat "$root/tools/xlauncher")" xlauncher "$@") >"$HOME/out" 2>&1; }
run() { : >"$LOG"; "$HOME/.local/bin/xlauncher" "$@" >"$HOME/out" 2>&1; }
has() { grep -q -- "$1" "$LOG" "$HOME/out" || { echo "FAIL: expected '$1'"; cat "$LOG" "$HOME/out"; exit 1; }; }
fails() { if "$@"; then echo "FAIL: should not work: $*"; exit 1; fi; }

fails piped; has usage
fails piped install; has 'Found 0 iPhones'
touch "$HOME/plugged"
fails piped renew; has 'Nothing to renew'
rm "$HOME/signedin"
piped install; has 'auth login'; has 'install --usb --udid test .*XLauncher.ipa https://ani.sidestore.app'; has 'Developer Mode'
[[ -x $HOME/.local/bin/xlauncher && ! -L $HOME/.local/bin/xlauncher && -f $data/XLauncher.ipa ]]
run renew; has '7 more days'; ! grep -q 'auth login' "$LOG"
run update; has 'install --usb'; [[ -x $HOME/.local/bin/xlauncher ]]
touch "$HOME/revokes"; fails run renew; has 'no room'; rm "$HOME/revokes"
touch "$HOME/broken"; fails run renew; has 'Do not delete'; rm "$HOME/broken"
echo damaged >"$HOME/app.zip"; fails run update; has damaged; run renew # the version from before is still there
: >"$LOG"; fails bash "$root/tools/xlauncher" update >"$HOME/out" 2>&1; has 'source folder'
echo ok
