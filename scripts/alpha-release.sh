#!/bin/bash
# Local by default. Only --public submits files to the Apple notary service.
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/alpha-version.sh
public=false
case "$#" in
    0) ;;
    1) case "$1" in --public) public=true;; --package-only|--preflight) ;; *) exit 2;; esac ;;
    *) exit 2 ;;
esac
if $public || [[ "${1:-}" == --preflight ]]; then
    # Local prerequisites only. Do not submit an archive or print account details.
    missing=0
    problem() { printf 'Missing: %s\n' "$1" >&2; missing=1; }
    if [[ "${NEKYIA_SIGN_IDENTITY:-}" != "Developer ID Application: "* ]] ||
        ! security find-identity -v -p codesigning | grep -F "\"$NEKYIA_SIGN_IDENTITY\"" >/dev/null; then
        problem 'a valid Developer ID Application identity in NEKYIA_SIGN_IDENTITY'
    fi
    [[ -n "${NEKYIA_NOTARY_PROFILE:-}" ]] || problem 'NEKYIA_NOTARY_PROFILE for the Apple notary service'
    for tool in notarytool stapler; do
        xcrun --find "$tool" >/dev/null 2>&1 || problem "$tool in the selected developer tools"
    done
    swift scripts/update-sign.swift check || problem 'a readable release key matching the configured update public key'
    (( missing == 0 )) || exit 1
    if ! $public; then
        echo "Local distribution checks passed for $alpha_version. Notary credentials have not been tested online."
        exit 0
    fi
fi
if [[ "$#" == 0 ]] || $public; then
    bash scripts/linux.sh
    bash scripts/desktop.sh --alpha
fi
app="$PWD/build/release/NEKYIA.app"
plist="$app/Contents/Info.plist"
read_key() { plutil -extract "$1" raw "$plist"; }
test "$(read_key CFBundleIdentifier)" = art.nekyia.PrismStudio
test "$(read_key CFBundleDisplayName)" = NEKYIA
test "$(read_key CFBundleVersion)" = "$alpha_build"
version=$(read_key NEKYIARelease)
test "$version" = "$alpha_version"
test "$(read_key NEKYIATeamRelease)" = "$alpha_team_version"
# Packaging an existing app must honor the requested compiler as well.
if [[ -n "${NEKYIA_TALOS_RC+x}${NEKYIA_TALOS_SHA256+x}" ]]; then
    test -n "${NEKYIA_TALOS_RC:-}"
    test "${NEKYIA_SWIFTTERM_ONLY:-0}" != 1
    test "$(read_key NEKYIAIchorCompiler)" = "TALOS 0.5.0"
    archive=$(python3 scripts/verify-talos.py "${ICHOR_ROOT:-../ichor}" "$NEKYIA_TALOS_RC")
    test "$(read_key NEKYIAIchorArchive)" = "$archive"
elif [[ "${NEKYIA_SWIFTTERM_ONLY:-0}" == 1 ]]; then
    ! read_key NEKYIAIchorCompiler >/dev/null 2>&1 || exit 1
else
    test "$(read_key NEKYIAIchorCompiler)" = "Blood 0.0.25"
fi
grep -Fq '#grid {' Resources/Mobile/style.css
grep -Fq 'href="/style.css"' Resources/Mobile/index.html
python3 -m json.tool Resources/Mobile/app.webmanifest > /dev/null
for file in index.html mobile.js style.css app.webmanifest sw.js; do
    cmp "Resources/Mobile/$file" "$app/Contents/Resources/Mobile/$file"
done
cmp Resources/Syzygy/Silver.png "$app/Contents/Resources/Mobile/icon.png"
cmp Resources/NEKYIA-SKILL.md "$app/Contents/Resources/NEKYIA-SKILL.md"
python3 scripts/check-workspace-guide.py "$app"
for helper in NekyiaDesktop nekyia-session nekyia-team nekyia-render nekyia-canvas nekyia-relaunch nekyia-askpass prism-workspace; do
    test -x "$app/Contents/MacOS/$helper"
done
for arch in aarch64 x86_64; do
    for helper in nekyia-session nekyia-team; do
        cmp "build/Linux/$arch/$helper" "$app/Contents/Resources/Linux/$arch/$helper"
    done
done
res="$app/Contents/Resources"
cmp LICENSE "$res/NEKYIA-LICENSE.txt"
cmp THIRD_PARTY.md "$res/NEKYIA-THIRD-PARTY.md"
cmp notices/SwiftTerm-LICENSE.txt "$res/SwiftTerm-LICENSE.txt"
cmp engine/NOTICES.txt "$res/Session-NOTICES.txt"
cmp Resources/PrismIcons/Agents/LICENSE-LobeHub "$res/PrismIcons/Agents/LICENSE-LobeHub"
if read_key NEKYIAIchorCompiler >/dev/null 2>&1; then
    for file in LICENSE NOTICE brand/aion/ARTWORK.txt notices/blood/{LICENSE,THIRD-PARTY-NOTICES.md,UNICODE-LICENSE.txt}; do
        cmp "${ICHOR_ROOT:-../ichor}/$file" "$res/ICHOR/$file"
    done
fi
for file in Welcome.html Overview.html UpdatePublicKey prism-workspace.sha256 Syzygy.ans nekyia-pi.ts ArtBoard.html ArtStudio.js ArtStudio.css ArtLibrary.js ArtLibrary.css ArtPreview.js; do test -s "$res/$file"; done
for file in Resources/ArtDocument.js Resources/CanvasFonts/*; do
    cmp "$file" "$res/${file##*/}"
done
for file in export.mjs package.json package-lock.json; do
    cmp "tools/canvas-fig/$file" "$res/CanvasFig/$file"
done
test -s "$res/CanvasFig/node_modules/@open-pencil/core/dist/io/formats/fig/index.js"
codesign --verify --strict --deep "$app"
if ! $public; then
    source scripts/desktop-signing.sh
    select_private_signing
    if $local_signing; then
        verify_private_signing "$app"
        for binary in "$app"/Contents/MacOS/*; do
            verify_private_signing "$binary"
        done
    fi
fi
dir="$PWD/build/distribution"
mkdir -p "$dir"
tmp=$(mktemp -d "$dir/.pack.XXXXXX")
trap 'rm -rf "$tmp"' EXIT
python3 scripts/overview.py "$tmp/Overview.html"
cmp "$tmp/Overview.html" "$res/Overview.html"
cmp "$tmp/Welcome.html" "$res/Welcome.html"
base="NEKYIA-$version"
notarize() {
    xcrun notarytool submit "$1" --keychain-profile "$NEKYIA_NOTARY_PROFILE" --wait
    xcrun stapler staple "$2"
    xcrun stapler validate "$2"
}
if $public; then
    codesign --display --verbose=4 "$app" 2>&1 | grep -F "Authority=$NEKYIA_SIGN_IDENTITY" >/dev/null
    ditto -c -k --keepParent "$app" "$tmp/apple.zip"
    notarize "$tmp/apple.zip" "$app"
    spctl --assess --type execute --verbose "$app"
fi
mkdir "$tmp/out"
dmg="$tmp/out/$base.dmg"
bash scripts/installer.sh "$app" "$dmg" "NEKYIA Alpha $alpha_number"
if $public; then
    codesign --timestamp --sign "$NEKYIA_SIGN_IDENTITY" "$dmg"
    notarize "$dmg" "$dmg"
    spctl --assess --type open --context context:primary-signature --verbose "$dmg"
fi
hdiutil verify -quiet "$dmg"
ditto -c -k --keepParent "$app" "$tmp/update.zip"
swift scripts/update-sign.swift sign "$res/UpdatePublicKey" "$tmp/update.zip" "$tmp/out/$base.nekyiaupdate"
chmod 644 "$tmp/out/$base.nekyiaupdate"
(cd "$tmp/out"; shasum -a 256 "$base.dmg" "$base.nekyiaupdate" > SHA256SUMS; shasum -a 256 -c SHA256SUMS)
if $public; then dest="$dir/public"; else dest="$dir/local"; fi
mkdir -p "$dest"
mv "$tmp/out/"* "$dest/"
printf 'Release files in %s\n' "$dest"
