#!/bin/bash
# No keychain or production signing identity needed.
set -euo pipefail
cd "$(dirname "$0")/.."
test_home=$(mktemp -d)
trap 'rm -rf "$test_home"' EXIT
export HOME="$test_home"
unset NEKYIA_SIGN_IDENTITY
dir="$HOME/Library/Application Support/art.nekyia.PrismStudio/LocalSigning"
pin=1234567890123456789012345678901234567890

# Run each case in a clean shell, including the production errexit behavior.
probe() {
    /bin/bash -eu -c '
        source scripts/desktop-signing.sh
        select_private_signing
        codesign() {
            printf "%s\n" "$*"
            if [[ "${NO_KEY:-}" == yes ]]; then return 1; fi
        }
        sign_binary app
    '
}

test "$(probe)" = '--force --sign - app'
mkdir -p "$dir"
if probe 2>/dev/null; then exit 1; fi
echo invalid > "$dir/identity.sha1"
if probe 2>/dev/null; then exit 1; fi
echo "$pin" > "$dir/identity.sha1"
test "$(probe)" = "--force --timestamp=none --sign $pin app
--verify --strict -R=certificate leaf = H\"$pin\" app"
if NO_KEY=yes probe > "$test_home/attempt"; then exit 1; fi
test "$(cat "$test_home/attempt")" = "--force --timestamp=none --sign $pin app"
test "$(NEKYIA_SIGN_IDENTITY=- probe)" = '--force --sign - app'
test "$(NEKYIA_SIGN_IDENTITY='Developer ID Application: Test' probe)" = \
    '--force --timestamp --options runtime --sign Developer ID Application: Test app'
echo 'Desktop signing policy OK'
