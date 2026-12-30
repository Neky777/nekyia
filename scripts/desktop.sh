#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/alpha-version.sh
mode=release
prism=false
canvas=false
source scripts/desktop-signing.sh
if [[ "${1:-}" == "--prism" || "${1:-}" == "--alpha" ]]; then prism=true; shift; fi
if [[ "${1:-}" == "--canvas" ]]; then prism=true; canvas=true; shift; fi
if [[ "${1:-}" == "--debug" ]]; then mode=debug; shift; fi
bench=false
if [[ "${1:-}" == "--terminal-bench" ]]; then bench=true; shift; fi
package_only=false
if [[ "${1:-}" == "--package-only" ]]; then package_only=true; shift; fi
if (( $# )); then echo "Unexpected build argument: $1" >&2; exit 2; fi
if $prism && ! $canvas && ! $bench && [[ "$mode" == release ]]; then
    select_private_signing
fi
swift_args=(--disable-automatic-resolution -j 4 -c "$mode" --product NekyiaDesktop)
cargo_args=(--manifest-path engine/Cargo.toml --locked)
if [[ "$mode" == release ]]; then cargo_args+=(--release); fi
ichor_flavor=none
if $prism && ! $canvas && [[ "${NEKYIA_SWIFTTERM_ONLY:-0}" != 1 ]]; then
    source scripts/ichor-flags.sh
    swift_args+=("${ichor_flags[@]}")
    export ICHOR_LIB_DIR="$ichor_lib_dir"
    cargo_args+=(--no-default-features --features ichor)
elif [[ -n "${NEKYIA_TALOS_RC+x}${NEKYIA_TALOS_SHA256+x}" ]]; then
    echo "TALOS requires --alpha with ICHOR enabled." >&2
    exit 1
fi
out="build/$mode"
if $bench; then
    if [[ "$ichor_flavor" == none || "$mode" != release ]] || $package_only; then
        echo "Use --alpha --terminal-bench for a fresh instrumented release build." >&2
        exit 2
    fi
    swift_args+=(-Xswiftc -DNEKYIA_TERMINAL_BENCH)
    out="build/bench/$ichor_flavor"
fi
# Package-only must never reuse SwiftPM output for the other compiler,
# a diagnostic build, or a different pair of external archives.
receipt=".build/nekyia-$mode.link"
link_record() {
    printf '%s %s %s ' "$ichor_flavor" "${ichor_id:-none}" "$bench"
    shasum -a 256 ".build/$mode/NekyiaDesktop" | cut -d' ' -f1
}
if ! $package_only; then
    swift build "${swift_args[@]}"
    link_record > "$receipt"
elif $prism && ! $canvas; then
    if [[ ! -f "$receipt" ]] || ! link_record | cmp -s - "$receipt"; then
        echo "No matching desktop binary. Run a full --alpha build first." >&2
        exit 1
    fi
fi
cargo build "${cargo_args[@]}"
app="build/$mode/NEKYIA Preview.app"
if $prism; then app="$out/NEKYIA.app"; fi
if $canvas; then app="build/$mode/NEKYIA Canvas 2.app"; fi
if $prism && ! $canvas; then
    mkdir -p "$out"
    target_app="$app"
    stage=$(mktemp -d "$out/.alpha.XXXXXX")
    trap 'rm -rf "$stage"' EXIT
    app="$stage/NEKYIA.app"
fi
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
install -m 644 Resources/Syzygy/NEKYIA-Syzygy.icns "$app/Contents/Resources/Desktop.icns"
install -m 644 Resources/Syzygy/Silver.png "$app/Contents/Resources/Syzygy.png"
install -m 755 ".build/$mode/NekyiaDesktop" "$app/Contents/MacOS/"
install -m 755 "engine/target/$mode/nekyia-session" "$app/Contents/MacOS/"
sign_binary "$app/Contents/MacOS/nekyia-session"
install -m 755 "engine/target/$mode/nekyia-team" "$app/Contents/MacOS/"
sign_binary "$app/Contents/MacOS/nekyia-team"
if $prism && ! $canvas && [[ -n "${NEKYIA_DAIMON_BIN:-}" ]]; then
    if [[ "$NEKYIA_DAIMON_BIN" != /* || ! -f "$NEKYIA_DAIMON_BIN" || ! -x "$NEKYIA_DAIMON_BIN" ]]; then
        echo "NEKYIA_DAIMON_BIN must be an absolute path to an executable." >&2
        exit 1
    fi
    install -m 755 "$NEKYIA_DAIMON_BIN" "$app/Contents/MacOS/daimon"
    sign_binary "$app/Contents/MacOS/daimon"
fi
mkdir -p "$app/Contents/Resources/Mobile"
install -m 644 Resources/Mobile/* "$app/Contents/Resources/Mobile/"
install -m 644 Resources/Syzygy/Silver.png "$app/Contents/Resources/Mobile/icon.png"
install -m 644 scripts/nekyia-pi.ts Resources/NEKYIA-SKILL.md "$app/Contents/Resources/"
if [[ -d build/Linux ]]; then
    for arch in aarch64 x86_64; do
        (cd "build/Linux/$arch" && shasum -a 256 -c SHA256SUMS)
        target="$app/Contents/Resources/Linux/$arch"
        mkdir -p "$target"
        install -m 644 "build/Linux/$arch/nekyia-session" "build/Linux/$arch/nekyia-team" "$target/"
    done
elif [[ -d "$app/Contents/Resources/Linux" ]]; then
    echo "Cached Linux resources in bundle; regenerate with scripts/linux.sh." >&2
    exit 1
fi
install -m 644 scripts/Desktop.plist "$app/Contents/Info.plist"
if $prism; then
    plutil -replace CFBundleIdentifier -string art.nekyia.PrismStudio "$app/Contents/Info.plist"
    plutil -replace CFBundleName -string 'NEKYIA' "$app/Contents/Info.plist"
    plutil -replace CFBundleDisplayName -string 'NEKYIA' "$app/Contents/Info.plist"
    if ! $canvas; then
        install -m 755 "engine/target/$mode/nekyia-canvas" "$app/Contents/MacOS/"
        sign_binary "$app/Contents/MacOS/nekyia-canvas"
        swiftc -O -swift-version 5 scripts/art-render/*.swift -o "$app/Contents/MacOS/nekyia-render"
        sign_binary "$app/Contents/MacOS/nekyia-render"
        install -m 644 Resources/ArtBoard.html Resources/ArtSky.js Resources/ArtStudio.css Resources/ArtStudio.js Resources/ArtScene.js \
            Resources/ArtDocument.js Resources/CanvasFonts/* Resources/ArtLibrary.js Resources/ArtLibrary.css Resources/ArtPreview.js "$app/Contents/Resources/"
    fi
    if $canvas; then
        plutil -replace CFBundleVersion -string 51 "$app/Contents/Info.plist"
        plutil -replace CFBundleIdentifier -string art.nekyia.PrismCanvas2 "$app/Contents/Info.plist"
        plutil -replace CFBundleName -string 'NEKYIA Canvas 2' "$app/Contents/Info.plist"
        plutil -replace CFBundleDisplayName -string 'NEKYIA Canvas 2' "$app/Contents/Info.plist"
    else
        scripts/package-canvas-fig.sh "$app/Contents/Resources/CanvasFig"
        bridge=build/Station
        if [[ -f "$bridge/prism-workspace" && -f "$bridge/prism-workspace.sha256" ]]; then
            install -m 755 "$bridge/prism-workspace" "$app/Contents/MacOS/prism-workspace"
            install -m 644 "$bridge/prism-workspace.sha256" "$app/Contents/Resources/prism-workspace.sha256"
            sign_binary "$app/Contents/MacOS/prism-workspace"
        else
            rm -f "$app/Contents/MacOS/prism-workspace" "$app/Contents/Resources/prism-workspace.sha256"
        fi
        if [[ "$ichor_flavor" != none ]]; then
            if [[ "$(shasum -a 256 "$ichor_lib_dir/libichor.a" | cut -d' ' -f1)" != "$ichor_sha" ]]; then
                echo "ICHOR changed during the build." >&2
                exit 1
            fi
            plutil -insert NEKYIAIchorCompiler -string "$ichor_compiler" "$app/Contents/Info.plist"
            plutil -insert NEKYIAIchorArchive -string "$ichor_sha" "$app/Contents/Info.plist"
            for file in LICENSE NOTICE brand/aion/ARTWORK.txt notices/blood/{LICENSE,THIRD-PARTY-NOTICES.md,UNICODE-LICENSE.txt}; do
                target="$app/Contents/Resources/ICHOR/$file"
                mkdir -p "$(dirname "$target")"
                install -m 644 "$core/$file" "$target"
            done
        fi
        if $bench; then
            plutil -replace CFBundleIdentifier -string "art.nekyia.Benchmark.$ichor_flavor" "$app/Contents/Info.plist"
        fi
        plutil -replace CFBundleVersion -string "$alpha_build" "$app/Contents/Info.plist"
        plutil -replace NEKYIARelease -string "$alpha_version" "$app/Contents/Info.plist"
        # Pin the team catalog independently of desktop-only patches.
        plutil -replace NEKYIATeamRelease -string "$alpha_team_version" "$app/Contents/Info.plist"
        swiftc -O -swift-version 5 scripts/alpha-relaunch.swift -o "$app/Contents/MacOS/nekyia-relaunch"
        sign_binary "$app/Contents/MacOS/nekyia-relaunch"
        swiftc -O -swift-version 5 scripts/server-askpass.swift -o "$app/Contents/MacOS/nekyia-askpass"
        sign_binary "$app/Contents/MacOS/nekyia-askpass"
        if [[ -n "${NEKYIA_UPDATE_PUBLIC_KEY:-}" ]]; then
            install -m 644 "$NEKYIA_UPDATE_PUBLIC_KEY" "$app/Contents/Resources/UpdatePublicKey"
        else
            if [[ "$signing" == - ]]; then swift scripts/update-sign.swift init; fi
            swift scripts/update-sign.swift public "$app/Contents/Resources/UpdatePublicKey"
            chmod 644 "$app/Contents/Resources/UpdatePublicKey"
        fi
        test "$(wc -c < "$app/Contents/Resources/UpdatePublicKey")" -eq 32
        python3 scripts/overview.py "$app/Contents/Resources/Overview.html"
        plutil -replace CFBundleDevelopmentRegion -string en "$app/Contents/Info.plist"
        plutil -replace CFBundleLocalizations -json '["ru","en"]' "$app/Contents/Info.plist"
        for language in en ru; do
            strings="$language.lproj/InfoPlist.strings"
            plutil -lint "Resources/$strings"
            mkdir -p "$app/Contents/Resources/$language.lproj"
            install -m 644 "Resources/$strings" "$app/Contents/Resources/$strings"
        done
    fi
    install -m 644 Resources/Syzygy/Terminal/Syzygy.ans "$app/Contents/Resources/"
    icons="$app/Contents/Resources/PrismIcons"
    mkdir -p "$icons/Agents"
    install -m 644 Resources/PrismIcons/*.svg "$icons/"
    install -m 644 Resources/PrismIcons/Agents/*.svg Resources/PrismIcons/Agents/LICENSE-LobeHub "$icons/Agents/"
fi
install -m 644 engine/NOTICES.txt "$app/Contents/Resources/Session-NOTICES.txt"
install -m 644 LICENSE "$app/Contents/Resources/NEKYIA-LICENSE.txt"
install -m 644 THIRD_PARTY.md "$app/Contents/Resources/NEKYIA-THIRD-PARTY.md"
install -m 644 .build/checkouts/SwiftTerm/LICENSE "$app/Contents/Resources/SwiftTerm-LICENSE.txt"
plutil -lint "$app/Contents/Info.plist"
sign_binary "$app"
codesign --verify --deep --strict "$app"
if $prism && ! $canvas; then
    if [[ -d "$target_app" ]]; then mv "$target_app" "$stage/previous"; fi
    if ! mv "$app" "$target_app"; then
        if [[ -d "$stage/previous" ]]; then mv "$stage/previous" "$target_app"; fi
        exit 1
    fi
    app="$target_app"
fi
echo "$PWD/$app"
