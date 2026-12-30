# Shared by desktop.sh and the private alpha packager. Keep Developer ID
# distribution independent of the maintainer's optional local certificate.
signing="${NEKYIA_SIGN_IDENTITY:--}"
local_signing=false

select_private_signing() {
    local dir="$HOME/Library/Application Support/art.nekyia.PrismStudio/LocalSigning"
    if [[ -n "${NEKYIA_SIGN_IDENTITY:-}" || ( ! -e "$dir" && ! -L "$dir" ) ]]; then return 0; fi
    if [[ ! -f "$dir/identity.sha1" ]] ||
        ! signing=$(cat "$dir/identity.sha1") ||
        [[ ! "$signing" =~ ^[0-9a-fA-F]{40}$ ]]; then
        echo 'Missing or invalid NEKYIA local signing fingerprint. See docs/alpha.md.' >&2
        return 1
    fi
    local_signing=true
}

verify_private_signing() {
    if $local_signing; then
        codesign --verify --strict -R="certificate leaf = H\"$signing\"" "$1"
    fi
}

sign_binary() {
    if $local_signing; then
        codesign --force --timestamp=none --sign "$signing" "$1"
        verify_private_signing "$1"
    elif [[ "$signing" == - ]]; then
        codesign --force --sign - "$1"
    else
        codesign --force --timestamp --options runtime --sign "$signing" "$1"
    fi
}
