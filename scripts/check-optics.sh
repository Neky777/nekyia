#!/bin/bash
# Isolated fixture. This needs a foreground window for AppKit focus.
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/optics-bundle.sh
test "$(plutil -extract CFBundleIdentifier raw "$app/Contents/Info.plist")" = "$bundle"
codesign --verify --deep --strict "$app"
cmp Experiments/Optics/PrismLens.metal "$app/Contents/Resources/PrismLens.metal"
out=$(mktemp -d "$dir/qa.XXXXXX")
echo "$out"
open -n -W --stdout "$out/out" --stderr "$out/err" "$app" --args --check-optics "$out"
cat "$out/err"
if [[ "${1:-}" == --bar ]]; then
    grep 'Toolbar OK' "$out/out"
    for mode in 08-bar 09-opaque 10-code 11-project 12-hidden; do
        test -s "$out/$mode.png"
    done
    if cmp -s "$out/08-bar.png" "$out/09-opaque.png" || cmp -s "$out/08-bar.png" "$out/10-code.png"; then
        echo 'Toolbar did not change' >&2
        exit 1
    fi
else
    grep 'Selection OK' "$out/out"
    for mode in 08-sidebar 09-plain 10-orbit 11-neighbor; do
        test -s "$out/$mode.png"
    done
    if cmp -s "$out/08-sidebar.png" "$out/09-plain.png"; then exit 1; fi
fi
grep 'Optics OK' "$out/out"
for mode in 01-search 02-matte 03-short 04-desks 05-add 06-drag 07-live; do
    test -s "$out/$mode.png"
done
if cmp -s "$out/01-search.png" "$out/02-matte.png"; then
    echo 'Optical and flat samples are identical' >&2
    exit 1
fi
