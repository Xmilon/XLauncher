#!/bin/bash
# Downloads the one library that is too big for git: idevice, built by the StikJIT project.
set -euo pipefail
cd "$(dirname "$0")/StikJIT/idevice"
commit=a9ccad90c7a8cb547f77ff338890e6633a65ac43
sum=4db23fe1d342927b9480bb9a8577f219994365621dc28aa0018e23ea1990ecc8
echo "$sum  libidevice_ffi.a" | sha256sum -c --quiet 2>/dev/null && exit 0
curl -fL -o libidevice_ffi.a.part "https://raw.githubusercontent.com/StikDebug/StikJIT/$commit/idevice/libidevice_ffi.a"
echo "$sum  libidevice_ffi.a.part" | sha256sum -c --quiet
mv libidevice_ffi.a.part libidevice_ffi.a
