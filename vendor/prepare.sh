#!/bin/bash
# Makes vendor/LiveContainer.ipa from an official LiveContainer.ipa, so it can be signed with a free Apple account.
# Usage: vendor/prepare.sh path/to/official/LiveContainer.ipa
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
unzip -q "$1" -d "$work"
app=$work/Payload/LiveContainer.app
# LiveProcess runs apps side by side, which JIT needs. The others would each use up another app ID.
rm -rf "$app/PlugIns/ShareExtension.appex" "$app/PlugIns/LaunchAppExtension.appex"
# Free accounts get one app group and LiveContainer asks for two; it works without. Health access is not needed.
health=(com.apple.developer.healthkit com.apple.developer.healthkit.access com.apple.developer.healthkit.background-delivery)
python3 -I "$here/strip_entitlements.py" "$app/LiveContainer" com.apple.security.application-groups "${health[@]}"
python3 -I "$here/strip_entitlements.py" "$app/PlugIns/LiveProcess.appex/LiveProcess" com.apple.security.application-groups "${health[@]}"
rm -f "$here/LiveContainer.ipa"
(cd "$work" && zip -qry - Payload) > "$here/LiveContainer.ipa"
