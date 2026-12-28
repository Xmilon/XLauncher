#!/bin/bash
# Makes a release the phone's updater finds: tags the current commit, builds XLauncher.ipa with our own apps inside,
# and publishes both with the notes on GitHub. Needs a clean commit, gh logged in, a public repo, and for the
# computer's program: cargo-zigbuild, zig, mingw-w64-gcc and the three Rust targets below.
#   tools/release.sh v1.2.0 notes.md            publish on GitHub
#   tools/release.sh --local v1.2.0 notes.md    only build into release/, to test with the updater's source set
#                                               to http://<this PC>:8765/latest.json (see docs/DEVELOPING.md)
set -euo pipefail
cd "$(dirname "$0")/.."
local=false
[[ ${1-} == --local ]] && { local=true; shift; }
version=${1-} notes=${2-}
[[ $version =~ ^v[0-9]+(\.[0-9]+)*$ && -f $notes ]] || { echo "usage: tools/release.sh [--local] v1.2.0 notes.md" >&2; exit 1; }
git diff --quiet HEAD || { echo "Commit your changes first: the version comes from the tag." >&2; exit 1; }
git tag "$version"
./build.sh --test-apps
# The programs that install.sh, install.ps1 and xlauncher update download. zig links them for older Linux versions too.
programs=$(mktemp -d)
trap 'rm -rf "$programs"' EXIT
if ! $local; then
    for target in {x86_64,aarch64}-unknown-linux-gnu x86_64-pc-windows-gnu; do
        glibc=.2.31; tool=zigbuild; end=
        [[ $target == *linux* ]] || { glibc=; tool=build; end=.exe; }
        cargo $tool --release --locked --manifest-path tools/installer/Cargo.toml --target $target$glibc
        name=${target/-unknown-linux-gnu/}; [[ $target == *linux* ]] && name=linux-$name || name=windows-x86_64
        cp "tools/installer/target/$target/release/xlauncher$end" "$programs/xlauncher-$name$end"
    done
fi
[[ $(git describe --tags --always --dirty) == "$version" ]] || { echo "The build is not exactly $version." >&2; exit 1; }
if $local; then
    rm -rf release && mkdir release && cp XLauncher.ipa release/
    python3 -I - "$version" "$notes" > release/latest.json <<'E'
import json, os, sys, datetime
version, notes = sys.argv[1:]
print(json.dumps({'tag_name': version, 'body': open(notes).read(), 'published_at': datetime.datetime.now(datetime.timezone.utc).strftime('%Y-%m-%dT%H:%M:%SZ'),
                  'assets': [{'name': 'XLauncher.ipa', 'browser_download_url': 'XLauncher.ipa', 'size': os.path.getsize('release/XLauncher.ipa')}]}))
E
    echo "release/ is ready. Serve it with: python3 -m http.server 8765 -d release"
else
    git push origin "$version"
    gh release create "$version" XLauncher.ipa "$programs"/* --title "XLauncher $version" --notes-file "$notes"
fi
