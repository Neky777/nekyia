#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
origin=${1:-"build/release/NEKYIA Preview.app"}
id=art.nekyia.lifecycle.$(uuidgen)
tmp=$(mktemp -d "$PWD/build/lifetime.XXXXXX")
app="$tmp/Lifecycle Check.app"
ditto "$origin" "$app"
plutil -replace CFBundleIdentifier -string "$id" "$app/Contents/Info.plist"
plutil -replace CFBundleDisplayName -string 'Lifecycle Check' "$app/Contents/Info.plist"
codesign --force --sign - "$app"
codesign --verify --strict "$app"
for step in first second; do
    open -n -g -W --env "NEKYIA_QA_CRASH=${NEKYIA_QA_CRASH:-0}" --stdout "$tmp/$step.log" --stderr "$tmp/$step.err" "$app" --args --check-lifecycle "$tmp"
    cat "$tmp/$step.log" "$tmp/$step.err"
    if [[ $step == first ]]; then
        grep -q 'First launch ready' "$tmp/first.log"
        if [[ ${NEKYIA_QA_CRASH:-0} == 1 ]]; then
            grep -q 'Abrupt exit without app cleanup' "$tmp/first.log"
        fi
        sleep 3
        kill -0 "$(cat "$tmp/pid")"
    fi
done
grep -q "Lifetime verified" "$tmp/second.log"
defaults delete "$id" >/dev/null 2>&1 || true
rm -rf "$tmp"
