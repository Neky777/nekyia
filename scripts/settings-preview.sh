#!/bin/bash
# Standalone Prism, temporary example projects and a private preferences domain.
set -euo pipefail
cd "$(dirname "$0")/.."
dir="$PWD/build/prism52/settings"
app="$dir/NEKYIA Settings.app"
mkdir -p "$dir"
src="$PWD/build/debug/NEKYIA.app"
if [[ ! -x "$src/Contents/MacOS/nekyia-session" ]]; then bash scripts/desktop.sh --prism --debug; fi
swift build -c debug -j 5 --disable-automatic-resolution --product NekyiaDesktop
ditto "$src" "$app"
install -m 755 .build/debug/NekyiaDesktop "$app/Contents/MacOS/NekyiaDesktop"
plist="$app/Contents/Info.plist"
plutil -replace CFBundleIdentifier -string art.nekyia.PrismSettings "$plist"
plutil -replace CFBundleName -string "NEKYIA Settings" "$plist"
plutil -replace CFBundleDisplayName -string "NEKYIA Settings" "$plist"
codesign -s - -f "$app"
codesign --verify --deep --strict "$app"
echo "$app"
if [[ "${1:-}" == --check ]]; then
    out=$(mktemp -d "$dir/check.XXXXXX")
    echo "$out"
    open -n -W --stdout "$out/out" --stderr "$out/err" "$app" --args --check-settings "$out"
    cat "$out/out"; cat "$out/err"
    grep -q "Settings OK" "$out/out"
fi
