#!/bin/bash
# Run: bash check/renew.sh   (uses fake tools and a temporary HOME, never touches the iPhone)
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
export HOME=$(mktemp -d)
trap 'rm -rf "$HOME"' EXIT
export PATH=$HOME/bin:$PATH LOG=$HOME/log
s=$HOME/.local/state/xlauncher-renew
mkdir -p "$HOME/bin" "$HOME/xtool-alt/squashfs-root" "$HOME/.local/bin" "$s"
mkdir -p "$HOME/project/tools/renew"
cp "$root/tools/renew/renew.sh" "$HOME/project/tools/renew/"
script=$HOME/project/tools/renew/renew.sh
echo udid=test >"$HOME/project/tools/local.env"
echo '[[ ! -e $HOME/plugged ]] || echo test' >"$HOME/bin/idevice_id"
echo '[[ ! -e $HOME/nodesktop ]] || exit 1; echo "notify $*" >>"$LOG"' >"$HOME/bin/notify-send"
echo ':' >"$HOME/bin/sleep"
echo '[[ $* == *sidestore.app* ]] && echo client_info' >"$HOME/bin/curl"
echo 'echo "alt $* $XTL_OMNISETTE_URL" >>"$LOG"; [[ ! -e $HOME/revokes ]] || echo "Continue? (yes/no): Cancelled."; [[ ! -e $HOME/altbroken ]]' >"$HOME/xtool-alt/squashfs-root/AppRun"
echo 'echo "stock $*" >>"$LOG"; [[ ! -e $HOME/revokes ]] || echo "Continue? (yes/no): Cancelled."; [[ ! -e $HOME/stockbroken ]]' >"$HOME/.local/bin/xtool"
for f in "$HOME"/bin/* "$HOME/xtool-alt/squashfs-root/AppRun" "$HOME/.local/bin/xtool"; do sed -i '1i #!/bin/bash' "$f"; chmod +x "$f"; done
run() { : >"$LOG"; bash "$script"; }
has() { grep -q "$1" "$LOG" || { echo "FAIL: expected '$1'"; cat "$LOG"; exit 1; }; }
quiet() { [[ ! -s $LOG ]] || { echo "FAIL: expected nothing"; cat "$LOG"; exit 1; }; }

run; quiet                                             # never renewed, unplugged
touch -d '3 days ago' "$s/renewed"; run; quiet         # 4 days left
touch -d '4 days ago' "$s/renewed"; touch "$HOME/nodesktop"; run; [[ ! -e $s/reminded ]]
rm "$HOME/nodesktop"; run; has 'Renew XLauncher Expires'   # 3 days left, reminder was not lost
run; quiet                                             # once a day
touch -d '8 days ago' "$s/renewed"; rm "$s/reminded"; run; has 'Expired'
touch "$HOME/plugged"; run; has 'alt.*XLauncher.ipa https://ani.sidestore.app'; has 'XLauncher renewed'
run; quiet                                             # plugged, just renewed
touch -d '2 days ago' "$s/renewed"; touch "$HOME/altbroken"; run; has stock; has 'XLauncher renewed'
touch -d '2 days ago' "$s/renewed"; touch "$HOME/stockbroken"; run; has 'renewal failed'
rm "$HOME/altbroken" "$HOME/stockbroken"; touch "$HOME/revokes"
run; has 'renewal failed'                              # refused to revoke: not renewed, although xtool exits 0
rm "$HOME/revokes"
run; has alt                                           # next plug-in or hourly check retries
echo ok
