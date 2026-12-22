#!/bin/bash
# Run from Apps/Gloom. An argument saves a screenshot there (.ppm).
set -eu
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cc -O1 -g -fsanitize=address,undefined -Wall -ISources/GloomCore/include check/main.c Sources/GloomCore/*.c -lm -o "$work/check"
"$work/check" "$@"
