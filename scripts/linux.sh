#!/bin/bash
# Build two self-contained Linux executables for each remote CPU. The macOS
# client itself never runs these binaries. No compiler is needed on a server.
set -euo pipefail
cd "$(dirname "$0")/.."
host=$(rustc -vV | awk '/^host:/ {print $2}')
linker="$(rustc --print sysroot)/lib/rustlib/$host/bin/rust-lld"
test -x "$linker"
cargo_args=(--release --locked -j 3 --manifest-path engine/Cargo.toml)
if [[ "${NEKYIA_SWIFTTERM_ONLY:-0}" != 1 ]]; then
    core="$(cd "${ICHOR_ROOT:-../ichor}" && pwd)"
    # Blood uses llvm-ar for non-Darwin archives. Rust's llvm-tools
    # component supplies it without a separate system LLVM install.
    export PATH="$PATH:${linker%/*}"
    command -v llvm-ar >/dev/null || { echo 'Install rustup component llvm-tools or supply llvm-ar on PATH.' >&2; exit 1; }
    cargo_args+=(--no-default-features --features ichor)
fi
for cpu in aarch64 x86_64; do
    target="$cpu-unknown-linux-musl"
    flags="-C linker=$linker -C link-self-contained=yes -C strip=symbols"
    if [[ -n "${NEKYIA_LINUX_SYSROOT:-}" ]]; then flags="$flags --sysroot=$NEKYIA_LINUX_SYSROOT"; fi
    if [[ "${NEKYIA_SWIFTTERM_ONLY:-0}" != 1 ]]; then
        export ICHOR_LIB_DIR="$core/build/$target"
        make -C "$core" linux-library TARGET="$target"
    fi
    RUSTFLAGS="$flags" cargo build "${cargo_args[@]}" --target "$target"
    dir="build/Linux/$cpu"
    mkdir -p "$dir"
    for bin in nekyia-session nekyia-team; do
        install -m 644 "engine/target/$target/release/$bin" "$dir/$bin"
    done
    (cd "$dir" && shasum -a 256 nekyia-session nekyia-team > SHA256SUMS)
done
