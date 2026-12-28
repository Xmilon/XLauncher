#!/bin/bash
# Tests everything that does not need an iPhone. Run from the project folder.
set -eu
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
# Zipping a folder through NSFileCoordinator exists only on Apple systems.
sed '/static func zip/,/^    }$/d' Sources/AppBackup.swift > "$work/AppBackup.swift"
swiftc -g Sources/{Storage,LauncherState,SigningInfo,ThemeColor,AppLink,IPAApp,IPAInstaller,AppUpdates,PairingFile,WidgetData,Usage,Version,SRP,GrandSlam,DeveloperServices}.swift \
    vendor/BigUInt.swift "$work/AppBackup.swift" Sources/Tweaks.swift check/main.swift -o "$work/check"
"$work/check"
bash check/renew.sh
cargo test --quiet --manifest-path tools/installer/Cargo.toml
python3 check/phone_mcp.py
python3 check/agent.py
if command -v node >/dev/null; then node --test tools/vscode/test/; fi
