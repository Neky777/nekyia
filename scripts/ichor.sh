#!/bin/bash
# Build an opt-in experiment without replacing a packaged NEKYIA application.
set -euo pipefail
cd "$(dirname "$0")/.."
case "${1:---ichor-lab}" in
  --ichor-lab|--check-ichor|--build-only) ;;
  *) echo 'usage: bash scripts/ichor.sh [--ichor-lab|--check-ichor|--build-only]' >&2; exit 64 ;;
esac
source scripts/ichor-flags.sh
swift build --disable-automatic-resolution -j 4 -c debug --product NekyiaDesktop "${ichor_flags[@]}"
mkdir -p build
install -m 755 .build/debug/NekyiaDesktop build/NekyiaIchorLab
if [[ "${1:-}" != "--build-only" ]]; then
    exec build/NekyiaIchorLab "${1:---ichor-lab}"
fi
