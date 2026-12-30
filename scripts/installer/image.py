"""Build the two-item Finder window without scripting Finder or changing its preferences."""
from pathlib import Path
import os
import plistlib
import subprocess
import sys

import dmgbuild
from ds_store import DSStore

POSITIONS = {"NEKYIA.app": (162, 201), "Applications": (518, 201)}
WINDOW = ((240, 160), (680, 416 + 32))  # Artwork plus Finder title bar


def verify(image, background):
    # Remount the compressed artifact. A valid checksum alone cannot tell us
    # if a missing app, stale background or an extra file made it into Finder.
    result = subprocess.check_output([
        "hdiutil", "attach", "-readonly", "-nobrowse", "-noautoopen", "-plist", image
    ])
    mounts = [item for item in plistlib.loads(result)["system-entities"] if "mount-point" in item]
    try:
        if len(mounts) != 1:
            raise ValueError("Expected one installer volume")
        root = Path(mounts[0]["mount-point"])
        visible = {p.name for p in root.iterdir() if not p.name.startswith(".")}
        if visible != POSITIONS.keys() or os.readlink(root / "Applications") != "/Applications":
            raise ValueError("Expected only NEKYIA.app and a link to /Applications")
        if (root / ".background.tiff").read_bytes() != background.read_bytes():
            raise ValueError("The packaged Horizon artwork differs from the source")
        with DSStore.open(str(root / ".DS_Store"), "r") as store:
            view = store["."]["icvp"]
            if view["backgroundType"] != 2 or not store["."]["pBBk"]:
                raise ValueError("Missing Finder background reference")
            if view["iconSize"] != 108 or view["textSize"] != 13 or not view["labelOnBottom"]:
                raise ValueError("Finder labels would miss the Horizon artwork")
            if store["."]["bwsp"]["WindowBounds"] != "{{%d, %d}, {%d, %d}}" % (WINDOW[0] + WINDOW[1]):
                raise ValueError("Unexpected Finder window bounds")
            for name, point in POSITIONS.items():
                if store[name]["Iloc"] != point:
                    raise ValueError(f"Unexpected icon position for {name}")
        subprocess.run(["codesign", "--verify", "--deep", "--strict", root / "NEKYIA.app"], check=True)
        print("Horizon verified: signed NEKYIA.app and Applications")
    finally:
        for item in mounts:
            subprocess.run(["diskutil", "eject", item["dev-entry"]], check=True)


def main():
    app, image, volume, artwork = sys.argv[1:]
    dmgbuild.build_dmg(image, volume, settings={
        "format": "UDZO",
        "files": [app],
        "symlinks": {"Applications": "/Applications"},
        "icon": str(Path(app) / "Contents/Resources/Desktop.icns"),
        "background": artwork,
        "window_rect": WINDOW,
        "icon_locations": POSITIONS,
        "icon_size": 108,
        "text_size": 13,
        # Leave filename extensions to Finder. SetFile would add FinderInfo
        # to the signed bundle and cause strict signature verification to fail.
        "default_view": "icon-view",
    }, lookForHiDPI=False)
    verify(image, Path(artwork))


if __name__ == "__main__":
    main()
