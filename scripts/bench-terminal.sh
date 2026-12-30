#!/bin/bash
# Local, opt-in display measurement. Build an instrumented desktop outside
# the packaged app and give it a fresh PTY and nonactivating panel per run.
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/ichor-flags.sh
swift build --disable-automatic-resolution -j 4 -c release --product NekyiaDesktop \
    -Xswiftc -DNEKYIA_TERMINAL_BENCH "${ichor_flags[@]}" >&2
ICHOR_LIB_DIR="$ichor_lib_dir" cargo build --locked --release --manifest-path engine/Cargo.toml \
    --bin nekyia-session --no-default-features --features ichor >&2
mkdir -p build
tmp=$(mktemp -d "$PWD/build/echo.XXXXXXXX")
trap 'rm -r -- "$tmp"' EXIT
install -m 755 .build/release/NekyiaDesktop "$tmp/NekyiaDesktop"
install -m 755 engine/target/release/nekyia-session "$tmp/nekyia-session"
for mode in quiet busy; do
    for renderer in ichor swiftterm; do
        "$tmp/NekyiaDesktop" --bench-terminal "$renderer" "$mode"
    done
done
