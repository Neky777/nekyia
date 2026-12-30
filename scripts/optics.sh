#!/bin/bash
# Opt-in build of the selection lens and floating panels. Never install over the user's app.
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/optics-bundle.sh
src="$PWD/build/debug/NEKYIA.app"
mkdir -p "$dir"
if [[ ! -x "$src/Contents/MacOS/nekyia-session" ]]; then bash scripts/desktop.sh --prism --debug; fi
swift build -c debug -j 5 --disable-automatic-resolution -Xswiftc -DPRISM_OPTICS --product NekyiaDesktop
ditto "$src" "$app"
install -m 755 .build/debug/NekyiaDesktop "$app/Contents/MacOS/NekyiaDesktop"
install -m 644 Experiments/Optics/PrismLens.metal "$app/Contents/Resources/"
plist="$app/Contents/Info.plist"
plutil -replace CFBundleIdentifier -string "$bundle" "$plist"
plutil -replace CFBundleName -string "$name" "$plist"
plutil -replace CFBundleDisplayName -string "$name" "$plist"
codesign -s - -f "$app"
codesign --verify --deep --strict "$app"
echo "$app"
