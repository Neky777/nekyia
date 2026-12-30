#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
app="build/NEKYIA Terminal Lab.app"
if [[ "${1:-}" != "--package-only" ]]; then
    swift build -c release --disable-automatic-resolution -j 4
fi
bin=".build/release/NekyiaTerminalLab"
test -x "$bin"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" build/Lab.iconset
swift scripts/icon.swift build/Lab.iconset
iconutil -c icns build/Lab.iconset -o "$app/Contents/Resources/Lab.icns"
install -m 755 "$bin" "$app/Contents/MacOS/NekyiaTerminalLab"
install -m 644 scripts/Info.plist "$app/Contents/"
install -m 644 LICENSE "$app/Contents/Resources/NEKYIA-LICENSE.txt"
install -m 644 THIRD_PARTY.md "$app/Contents/Resources/NEKYIA-THIRD-PARTY.md"
install -m 644 .build/checkouts/SwiftTerm/LICENSE "$app/Contents/Resources/SwiftTerm-LICENSE.txt"
plutil -lint "$app/Contents/Info.plist"
codesign --force --sign - "$app"
codesign --verify --strict "$app"
echo "$PWD/$app"
