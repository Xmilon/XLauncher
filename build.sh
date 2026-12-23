#!/bin/bash
# Builds XLauncher.ipa: our interface, debugger, guest code and widget inside a LiveContainer build (vendor/LiveContainer.ipa).
# Needs Swift, xtool's Darwin SDK, and vendor/fetch.sh to have been run once.
set -euo pipefail
cd "$(dirname "$0")"
test_apps=false
[[ ${1-} == --test-apps ]] && test_apps=true # also bundles Apps/* for Settings > Developer > Test apps
id=com.example.XLauncher
sdk=$HOME/.config/swiftpm/swift-sdks/darwin.artifactbundle
platform=$sdk/Developer/Platforms/iPhoneOS.platform/Developer
ios=$platform/SDKs/iPhoneOS.sdk
toolchain=$sdk/Developer/Toolchains/XcodeDefault.xctoolchain/usr/lib/swift
# The clang that comes with Swift for Linux, wherever Swift is installed (package, swiftly, tarball).
clang=$(swiftc -print-target-info | sed -n 's/.*"runtimeResourcePath": "\(.*\)\/lib\/swift".*/\1/p')/bin/clang
linker=$sdk/toolset/bin/ld64.lld
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

swift_ios() {
    swiftc -target arm64-apple-ios26.0 -sdk "$ios" -resource-dir "$toolchain" -use-ld=lld -Xclang-linker --ld-path="$linker" \
        -Xfrontend -enable-cross-import-overlays -Fsystem "$ios/System/Library/SubFrameworks" \
        -external-plugin-path "$platform/usr/lib/swift/host/plugins#$platform/usr/bin/swift-plugin-server" \
        -O -whole-module-optimization -parse-as-library -module-cache-path "$work/swift-modules" \
        -Xlinker "$toolchain/clang/lib/darwin/libclang_rt.ios.a" "$@"
}
clang_ios() {
    "$clang" -target arm64-apple-ios26.0 -isysroot "$ios" -fobjc-arc -fmodules -fmodules-cache-path="$work/modules" \
        -Os -Wall -Werror=objc-method-access "$@"
}
echo "let buildVersion = \"$(git describe --tags --always --dirty 2>/dev/null || echo unknown)\"" > "$work/Build.swift"
echo "let widgetSecret = \"$(head -c 32 /dev/urandom | od -An -vtx1 | tr -d ' \n')\"" > "$work/Secret.swift"

library() { # name, sources...
    clang_ios -fuse-ld=lld --ld-path="$linker" -dynamiclib -install_name "@rpath/$1" "${@:2}" -o "$work/$1"
}

for source in Engine/Engine.m Engine/Scene.m Engine/Sign.m Guest/Memory.m Debugger/XLHelper.m; do clang_ios -c "$source" -o "$work/$(basename "$source" .m).o"; done
library XLGuest.dylib Guest/*.m Debugger/XLHelper.m
library TweakLoader.dylib Guest/TweakLoader.c

swift_ios -swift-version 6 -module-name XLauncher -import-objc-header Engine/Engine.h -emit-library -Xlinker -install_name -Xlinker @rpath/XLauncherUI \
    Sources/*.swift vendor/BigUInt.swift "$work"/{Secret,Build}.swift "$work"/{Engine,Scene,Sign,Memory,XLHelper}.o -framework Security -o "$work/XLauncherUI"
swift_ios -swift-version 5 -module-name XLDebugger -import-objc-header Debugger/XLHelper.h -I vendor/StikJIT/idevice -I vendor/StikJIT/iokit \
    -emit-library -Xlinker -install_name -Xlinker @rpath/XLDebugger.dylib vendor/StikJIT/Sources/*.swift Debugger/*.swift \
    -L vendor/StikJIT/idevice -Xlinker -hidden-lidevice_ffi -framework IOKit -Xlinker -dead_strip -o "$work/XLDebugger.dylib"
# The phone control: the same Rust code as on the PC. Its own library, as XLDebugger.dylib already has another build of idevice.
rustup target list --installed | grep -qx aarch64-apple-ios || rustup target add aarch64-apple-ios
SDKROOT=$ios IPHONEOS_DEPLOYMENT_TARGET=26.0 CC_aarch64_apple_ios=$clang AR_aarch64_apple_ios=/usr/lib/swift/usr/bin/llvm-ar \
    CFLAGS_aarch64_apple_ios="-target arm64-apple-ios26.0 -isysroot $ios" \
    cargo rustc --lib --crate-type staticlib --release --quiet --target aarch64-apple-ios --manifest-path tools/control/Cargo.toml
swift_ios -swift-version 5 -module-name XLControl -emit-library -Xlinker -install_name -Xlinker @rpath/XLControl.dylib \
    Control/XLControl.swift vendor/StikJIT/Sources/RemotePairingPortResolver.swift \
    -L tools/control/target/aarch64-apple-ios/release -lphone_control -framework Vision -framework CoreML -framework Security \
    -Xlinker -exported_symbol -Xlinker _xl_serve -Xlinker -exported_symbol -Xlinker _xl_stop -Xlinker -exported_symbol -Xlinker _xl_open_window \
    -Xlinker -dead_strip -o "$work/XLControl.dylib"
swift_ios -swift-version 5 -module-name XLauncherWidget -application-extension -emit-executable \
    -Xlinker -e -Xlinker _NSExtensionMain -framework Security \
    Widget/{Widget,LiveActivity}.swift Sources/{WidgetData,WidgetChannel,ThemeColor,LiveActivityData}.swift "$work/Secret.swift" -o "$work/XLauncherWidget"
# Metadata.appintents names the intent types, so stop if one was renamed.
for pair in Widget:XLauncherWidget Sources:XLauncherUI; do
    metadata=${pair%:*}/Metadata.appintents
    symbols=$(/usr/lib/swift/usr/bin/llvm-nm "$work/${pair#*:}")
    for type in $(grep -oE '"(mangledTypeName|autoShortcutProviderMangledName)":"[^"]*"' "$metadata/extract.actionsdata" | cut -d'"' -f4); do
        grep -q "\$s${type}Mn$" <<<"$symbols" || { echo "$metadata: no type $type in the code" >&2; exit 1; }
    done
done

unzip -q vendor/LiveContainer.ipa -d "$work/ipa"
app=$work/ipa/Payload/LiveContainer.app
frameworks=$app/Frameworks
mv "$frameworks/LiveContainerSwiftUI.framework" "$frameworks/LCInterface.framework"
mkdir "$frameworks/LiveContainerSwiftUI.framework" "$app/PlugIns/XLauncherWidget.appex"
mv "$work/XLauncherUI" "$frameworks/LiveContainerSwiftUI.framework/LiveContainerSwiftUI"
mv "$frameworks/TweakLoader.dylib" "$frameworks/LCTweakLoader.dylib"
mv "$work"/{TweakLoader,XLGuest,XLDebugger,XLControl}.dylib "$frameworks/"
mv "$work/XLauncherWidget" "$app/PlugIns/XLauncherWidget.appex/"
cp -r Widget/Info.plist Widget/Metadata.appintents "$app/PlugIns/XLauncherWidget.appex/" # Metadata.appintents: what Xcode would make from the intents in Widget.swift
cp -r Sources/Metadata.appintents "$app/"
cp icon.png LICENSE vendor/StikJIT/Scripts/universal.js "$app/"
if $test_apps; then
    mkdir "$app/TestApps"
    for project in Apps/*/; do (cd "$project" && xtool dev build --ipa >&2) && cp "$project"xtool/*.ipa "$app/TestApps/"; done
fi
python3 -I - "$app" "$id" <<'E'
import glob, plistlib, sys
app, bundle_id = sys.argv[1:]
def edit(path, change, source=None):
    with open(source or path, 'rb') as f: info = plistlib.load(f)
    change(info)
    with open(path, 'wb') as f: plistlib.dump(info, f)
def main(info):
    for key in ('CFBundleIconName', 'CFBundleIcons', 'CFBundleIcons~ipad'): info.pop(key, None)
    info.update(CFBundleIdentifier=bundle_id, CFBundleDisplayName='XLauncher', CFBundleName='XLauncher', CFBundleIconFile='icon', MinimumOSVersion='26.0',
                NSSupportsLiveActivities=True, BGTaskSchedulerPermittedIdentifiers=['xlauncher.update-check']) # Sources/Updater.swift
    info.setdefault('UIApplicationSceneManifest', {})['UIApplicationSupportsMultipleScenes'] = True # Sources/Cards.swift
    info['UIApplicationShortcutItems'] = [{'UIApplicationShortcutItemType': 'launcher', 'UIApplicationShortcutItemTitle': 'Show XLauncher', 'UIApplicationShortcutItemIconSymbolName': 'square.grid.2x2'}]
    info['LSApplicationQueriesSchemes'].append('clashmi')
    info['CFBundleDocumentTypes'] = [{'CFBundleTypeName': 'iOS app', 'LSHandlerRank': 'Alternate', 'LSItemContentTypes': ['com.apple.itunes.ipa']}]
    for key in info:
        if key.endswith('UsageDescription') and info[key] == 'The guest app is requesting for this permission.':
            info[key] = 'An app you installed in XLauncher asks for this. XLauncher also asks you for each app.'
edit(app + '/Info.plist', main)
for names in glob.glob(app + '/*.lproj/InfoPlist.strings'): edit(names, lambda i: i.update(CFBundleName='XLauncher')) # shown in Settings > Home Screen icons
edit(app + '/PlugIns/LiveProcess.appex/Info.plist', lambda i: i.update(CFBundleIdentifier=bundle_id + '.LiveProcess'))
edit(app + '/PlugIns/XLauncherWidget.appex/Info.plist', lambda i: i.update(CFBundleIdentifier=bundle_id + '.Widget'))
frameworks = app + '/Frameworks/'
edit(frameworks + 'LiveContainerSwiftUI.framework/Info.plist',
     lambda i: i.update(CFBundleIdentifier='com.example.XLauncherUI', CFBundleName='XLauncherUI', MinimumOSVersion='26.0'),
     frameworks + 'LCInterface.framework/Info.plist')
E
rm -f XLauncher.ipa
(cd "$work/ipa" && zip -qry - Payload) > XLauncher.ipa
echo "XLauncher.ipa: $id"
