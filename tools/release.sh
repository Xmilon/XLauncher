#!/bin/bash
# Makes a release the phone's updater finds: tags the current commit, builds XLauncher.ipa with our own apps inside,
# and publishes both with the notes on GitHub. Needs a clean commit, gh logged in, and a public repo.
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
    gh release create "$version" XLauncher.ipa --title "XLauncher $version" --notes-file "$notes"
fi
