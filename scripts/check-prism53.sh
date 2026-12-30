#!/bin/bash
# Run from a logged-in Mac desktop. The isolated UI checks need foreground focus.
set -euo pipefail
umask 077
cd "$(dirname "$0")/.."
source scripts/alpha-version.sh
app=${1:-"$PWD/build/release/NEKYIA.app"}
test "$(plutil -extract CFBundleIdentifier raw "$app/Contents/Info.plist")" = art.nekyia.PrismStudio
test "$(plutil -extract CFBundleVersion raw "$app/Contents/Info.plist")" = "$alpha_build"
test "$(plutil -extract NEKYIARelease raw "$app/Contents/Info.plist")" = "$alpha_version"
test "$(plutil -extract NEKYIATeamRelease raw "$app/Contents/Info.plist")" = "$alpha_team_version"
codesign --verify --deep --strict "$app"
for language in ru en; do
    cmp "Resources/$language.lproj/InfoPlist.strings" "$app/Contents/Resources/$language.lproj/InfoPlist.strings"
done
mkdir -p build/qa
run=$(mktemp -d "$PWD/build/qa/check.XXXXXX")
echo "$run"
failed=0
for lang in ${LANGUAGES:-en ru}; do
    case "$lang" in en|ru) ;; *) echo "Unsupported language $lang" >&2; exit 2;; esac
    for test in ${CHECKS:-settings flows graph prism prism41 mobile swarm ichor art}; do
        out="$run/$lang-$test"
        mkdir "$out"
        candidate="$app"
        args=("--check-$test" "$out")
        swarm=0
        environment=(--env "NEKYIA_CHECK_LANGUAGE=$lang" --env "NEKYIA_CHECK_REDUCE_MOTION=${REDUCED:-0}")
        case $test in
            settings) suffix=PrismSettings; result="Settings OK" ;;
            flows) suffix=PrismFlows; result="Flows OK" ;;
            graph)
                suffix=PrismFlows
                args=(--check-flows "$out")
                result="Graph OK"
                fixture=${GRAPH_ROOT:-}
                if [[ -z "$fixture" ]]; then
                    fixture="$out/Orbit"
                    mkdir -p "$fixture/compiler" "$fixture/tests"
                    printf 'from .parser import parse\n\ndef run(text):\n    return parse(text)\n' > "$fixture/compiler/driver.py"
                    printf 'def parse(text):\n    return text.split()\n' > "$fixture/compiler/parser.py"
                    printf 'from compiler.driver import run\n' > "$fixture/tests/test_driver.py"
                fi
                [[ -d "$fixture" && "$fixture" = /* ]] || exit 2
                environment+=(--env "NEKYIA_CHECK_GRAPH=$fixture")
                ;;
            prism) result="Prism checks OK" ;;
            workers|mobile)
                args=(--check-prism "$out" "--$test-only")
                result="Prism checks OK" ;;
            swarm)
                args=(--check-prism "$out")
                swarm=1
                result="Prism checks OK" ;;
            ichor)
                args=(--check-ichor)
                result="PASS: one parser, same PID" ;;
            prism41) result="Studio 41 checks OK" ;;
            art)
                result="Studio Art checks OK"
                if [[ -z "${ART_SAMPLE:-}" && -z "${ART_PAIR:-}" ]]; then
                    python3 scripts/check-art-studio.py "$app/Contents/MacOS/nekyia-canvas" --fixtures "$out"
                else
                    cp "${ART_SAMPLE:?Set both ART_SAMPLE and ART_PAIR}" "$out/sample.html"
                    cp "${ART_PAIR:?Set both ART_SAMPLE and ART_PAIR}" "$out/pair.json"
                fi
                ;;
            *) exit 2 ;;
        esac
        if [[ $test = settings || $test = flows || $test = graph ]]; then
            candidate="$out/Check.app"
            ditto "$app" "$candidate"
            plutil -replace CFBundleIdentifier -string "art.nekyia.$suffix" "$candidate/Contents/Info.plist"
            codesign -f -s - "$candidate"
            codesign --verify --deep --strict "$candidate"
        fi
        echo "Checking $lang $test"
        open -n -W "${environment[@]}" \
          --env "NEKYIA_CHECK_SWARM_CHAT=$swarm" --stdout "$out/out" --stderr "$out/err" "$candidate" --args "${args[@]}"
        if ! grep -F "$result" "$out/out"; then tail -6 "$out/err"; failed=1; fi
        if [[ $test = settings ]] && ! grep -F "Settings language $lang" "$out/out"; then failed=1; fi
        if [[ $candidate = "$out/Check.app" ]]; then rm -r "$candidate"; fi
    done
done
exit "$failed"
