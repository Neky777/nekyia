# Common identity for the isolated Optics apps, sourced by build and UI checks.
dir="$PWD/build/prism52"
name="NEKYIA Optics"
bundle=art.nekyia.PrismOptics
case "${1:-}" in
    --bar)
        dir="$dir/toolbar/round"
        name="NEKYIA Optics Bar 2"
        bundle=art.nekyia.PrismOptics.Bar2
        ;;
    "") ;;
    *) echo "Use --bar for the floating toolbar" >&2; exit 2 ;;
esac
app="$dir/$name.app"
