#!/bin/bash
# Standalone comparison with a separate identifier and fixed, selectable samples.
set -euo pipefail
cd "$(dirname "$0")/.."
dir="$PWD/build/prism55"
app="$dir/NEKYIA Colors.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
swift build -c debug -j 4 --disable-automatic-resolution --target LabTerm
bin="$(swift build -c debug --show-bin-path)"
swiftc -swift-version 5 -I "$bin" "$bin/LabTerm.o" Experiments/AgentColors/*.swift -o "$app/Contents/MacOS/Colors"
plist="$app/Contents/Info.plist"
cp scripts/Desktop.plist "$plist"
plutil -replace CFBundleIdentifier -string art.nekyia.PrismColors "$plist"
plutil -replace CFBundleName -string "NEKYIA Colors" "$plist"
plutil -replace CFBundleDisplayName -string "NEKYIA Colors" "$plist"
plutil -replace CFBundleExecutable -string Colors "$plist"
plutil -replace CFBundleVersion -string 55 "$plist"
cp Resources/Syzygy/NEKYIA-Syzygy.icns "$app/Contents/Resources/Desktop.icns"
cp Resources/Syzygy/Silver.png "$app/Contents/Resources/Syzygy.png"
cp Resources/PrismIcons/Agents/{opencode,codex,pi}.svg "$app/Contents/Resources/"
cp Resources/PrismIcons/Agents/LICENSE-LobeHub "$app/Contents/Resources/"
cp LICENSE "$app/Contents/Resources/NEKYIA-LICENSE.txt"
cp THIRD_PARTY.md "$app/Contents/Resources/NEKYIA-THIRD-PARTY.md"
cp .build/checkouts/SwiftTerm/LICENSE "$app/Contents/Resources/SwiftTerm.LICENSE"
codesign --force --sign - "$app"
codesign --verify --deep --strict "$app"
echo "$app"
if [[ "${1:-}" == --check ]];then
    "$app/Contents/MacOS/Colors" --check
fi
