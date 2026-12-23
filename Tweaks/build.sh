#!/bin/bash
# Makes a .deb from a folder here: Tweaks/build.sh MyTweak. The folder has NAME.plist (which apps), control, and the code:
# Objective-C and C files, and Swift files with what starts them in Load.c.
set -eu
cd "$(dirname "$0")/$1"
name=$1
sdk=$(echo ~/.config/swiftpm/swift-sdks/darwin.artifactbundle)
ios=$sdk/Developer/Platforms/iPhoneOS.platform/Developer/SDKs/iPhoneOS.sdk
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
place=$work/data/Library/MobileSubstrate/DynamicLibraries
mkdir -p "$place" "$work/control"
# Headers get room for the paths XLauncher adds (Sources/Tweaks.swift).
objects=()
for source in *.m *.c; do
    [ -e "$source" ] || continue
    clang -target arm64-apple-ios18.0 -isysroot "$ios" -fobjc-arc -fmodules -fmodules-cache-path="$work/clang" -Os -Wall -c "$source" -o "$work/$source.o"
    objects+=("$work/$source.o")
done
frameworks=(-framework UIKit -framework Foundation -framework QuartzCore -framework MediaPlayer)
if ls ./*.swift >/dev/null 2>&1; then
    toolchain=$sdk/Developer/Toolchains/XcodeDefault.xctoolchain/usr/lib/swift
    swiftc -target arm64-apple-ios18.0 -sdk "$ios" -resource-dir "$toolchain" -use-ld=lld -Xclang-linker --ld-path="$sdk/toolset/bin/ld64.lld" \
        -Fsystem "$ios/System/Library/SubFrameworks" -module-cache-path "$work/swift" -swift-version 5 -O -whole-module-optimization -parse-as-library \
        -module-name "$name" -emit-library -Xlinker -headerpad -Xlinker 0x1000 -Xlinker -install_name -Xlinker "@rpath/$name.dylib" \
        *.swift "${objects[@]}" "${frameworks[@]}" -Xlinker "$toolchain/clang/lib/darwin/libclang_rt.ios.a" -o "$place/$name.dylib"
else
    clang -target arm64-apple-ios18.0 -isysroot "$ios" -fuse-ld=lld --ld-path="$sdk/toolset/bin/ld64.lld" -dynamiclib -Wl,-headerpad,0x1000 \
        -install_name "@rpath/$name.dylib" "${frameworks[@]}" "${objects[@]}" -o "$place/$name.dylib"
fi
cp "$name.plist" "$place/"
cp control "$work/control/"
echo 2.0 > "$work/debian-binary"
for part in control data; do tar -C "$work/$part" --owner=0 --group=0 --sort=name --mtime=@0 -czf "$work/$part.tar.gz" .; done
rm -f "../$name.deb"
(cd "$work" && ar rcS "$name.deb" debian-binary control.tar.gz data.tar.gz)
mv "$work/$name.deb" ..
echo "Tweaks/$name.deb"
