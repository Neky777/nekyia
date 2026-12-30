#!/bin/bash
# Build tools stay under build/. Nothing is installed on a user's Mac by the DMG.
set -euo pipefail
cd "$(dirname "$0")/.."
app=$1
dmg=$2
volume=$3
requirements=scripts/installer/requirements.txt
envdir=build/installer-env
if ! cmp -s "$requirements" "$envdir/installed.txt" || [[ ! -x "$envdir/bin/python" ]]; then
    if command -v uv >/dev/null; then
        uv venv --python python3 --allow-existing "$envdir"
        uv pip install --python "$envdir/bin/python" --only-binary :all: --require-hashes -r "$requirements"
    else
        python3 -m venv "$envdir"
        "$envdir/bin/python" -m pip install --disable-pip-version-check --only-binary :all: --require-hashes -r "$requirements"
    fi
    cp "$requirements" "$envdir/installed.txt"
fi
art=$(mktemp -d "$PWD/build/installer.XXXXXX")
trap 'rm -rf "$art"' EXIT
swift scripts/installer/Horizon.swift "$art"
tiffutil -cathidpicheck "$art/Horizon.png" "$art/Horizon@2x.png" -out "$art/Horizon.tiff"
"$envdir/bin/python" scripts/installer/image.py "$app" "$dmg" "$volume" "$art/Horizon.tiff"
