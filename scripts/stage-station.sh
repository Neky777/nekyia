#!/bin/bash
# Stage the signed app's client and the checksum of its matched Linux module.
set -eu
cd "$(dirname "$0")/.."
target="${1:?Pass the paired Rust workspace target directory}"
server="$target/x86_64-unknown-linux-musl/release/prism-workspace"
client="$target/release/prism-workspace"
test -x "$server" && test -x "$client"
mkdir -p build/Station
install -m 755 "$client" build/Station/prism-workspace
shasum -a 256 "$server" | cut -d ' ' -f1 > build/Station/prism-workspace.sha256
