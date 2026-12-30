# Sourced from the repository root by the desktop and lab builds.
core="$(cd "${ICHOR_ROOT:-../ichor}" 2>/dev/null && pwd)" || {
    echo "Missing ICHOR. Set ICHOR_ROOT or use NEKYIA_SWIFTTERM_ONLY=1 for a compatibility build." >&2
    exit 1
}
make -C "$core" metal-library
ichor_lib_dir="$core/build"
ichor_flavor=blood
ichor_compiler="Blood 0.0.25"
if [[ -n "${NEKYIA_TALOS_RC+x}" ]]; then
    if [[ -z "$NEKYIA_TALOS_RC" ]] || ! ichor_lib_dir="$(cd -- "$NEKYIA_TALOS_RC" && pwd -P)"; then
        echo "NEKYIA_TALOS_RC must point to a TALOS ichor-rc directory." >&2
        exit 1
    fi
    ichor_sha=$(python3 scripts/verify-talos.py "$core" "$ichor_lib_dir")
    ichor_flavor=talos
    ichor_compiler="TALOS 0.5.0"
else
    if [[ -n "${NEKYIA_TALOS_SHA256+x}" ]]; then
        echo "NEKYIA_TALOS_SHA256 requires NEKYIA_TALOS_RC." >&2
        exit 1
    fi
    ichor_sha=$(shasum -a 256 "$ichor_lib_dir/libichor.a" | cut -d' ' -f1)
fi
echo "ICHOR: $ichor_compiler ($ichor_sha)" >&2
# SwiftPM cannot observe the external static libraries as target inputs.
# Change the module cache key when either archive changes.
ichor_id=$(shasum -a 256 "$core/build/libIchorMetal.a" "$ichor_lib_dir/libichor.a" | shasum -a 256 | cut -c 1-16)
ichor_flags=(
    -Xswiftc -DICHOR -Xswiftc "-DICHOR_BUILD_$ichor_id" -Xswiftc "-I$core/build/IchorMetal"
    -Xlinker "$core/build/libIchorMetal.a" -Xlinker "$ichor_lib_dir/libichor.a"
    -Xlinker -lc++ -Xlinker -framework -Xlinker MetalKit -Xlinker -framework -Xlinker CoreText
)
