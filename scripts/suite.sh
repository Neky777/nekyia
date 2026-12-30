#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
app="$PWD/build/NEKYIA Terminal Lab.app"
if [[ ! -x "$app/Contents/MacOS/NekyiaTerminalLab" ]]; then
    ./scripts/build.sh
fi
dir="$(mktemp -d "$PWD/build/run.XXXXXXXX")"
echo "$dir"
open -n -W "$app" --args --suite "$dir/metrics.json"
swift scripts/summary.swift "$dir/metrics.json" | tee "$dir/summary.txt"
