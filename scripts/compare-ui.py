#!/usr/bin/env python3
"""Alternate two signed, local NEKYIA builds on the isolated Mac UI fixture."""

import argparse
import json
import math
from pathlib import Path
import plistlib
import statistics
import subprocess
import sys
import tempfile
import time


COUNTS = {
    "navigateVisible": 20, "navigateHidden": 20, "settingsConstruct": 5,
    "canvasFirstSync": 1, "canvasFirstDOM": 1, "canvasBusySync": 11,
    "canvasBusyDOM": 11, "canvasReopenSync": 10, "canvasReopenDOM": 10, "panBurstJS": 2,
}


def identify(app):
    with (app / "Contents/Info.plist").open("rb") as f:
        info = plistlib.load(f)
    if (info["CFBundleIdentifier"] != "art.nekyia.PrismStudio"
            or info["CFBundleExecutable"] != "NekyiaDesktop"
            or int(info["CFBundleVersion"]) < 142):
        raise ValueError("Use a desktop alpha with the UI fixture (build 142 or later)")
    subprocess.run(["codesign", "--verify", "--deep", "--strict", app], check=True)
    return {key: info[key] for key in ("NEKYIARelease", "CFBundleVersion",
                                       "NEKYIAIchorCompiler", "NEKYIAIchorArchive")}


def samples(log):
    rows = [row for row in log.splitlines() if row.startswith("NEKYIA_UI_MS ")]
    if len(rows) != 1 or "Studio Art checks OK" not in log.splitlines():
        raise ValueError("The desktop fixture did not finish successfully")
    data = json.loads(rows[0].split(" ", 1)[1])
    for name, expected in COUNTS.items():
        values = data[name]
        if len(values) != expected or any(type(v) not in (int, float) or
                                          not math.isfinite(v) or v < 0 for v in values):
            raise ValueError(f"Invalid samples for {name}")
    return {name: data[name] for name in COUNTS}


def measure(app):
    binary = app / "Contents/MacOS/NekyiaDesktop"
    # The two builds share a bundle ID. Activate only the fixture we launched.
    # Otherwise WebKit can suspend requestAnimationFrame behind the working app.
    activate = """
    ObjC.import('AppKit')
    function run(args) {
        const app = $.NSRunningApplication.runningApplicationWithProcessIdentifier(Number(args[0]))
        if (!app.isNil() && ObjC.unwrap(app.executableURL.path) === args[1]) {
            app.unhide
            app.activateWithOptions($.NSApplicationActivateAllWindows)
        }
    }
    """
    with tempfile.TemporaryDirectory() as scratch, subprocess.Popen(
        [binary, "--check-art", "--measure-ui"], cwd=scratch,
        stdout=subprocess.PIPE, text=True,
    ) as fixture:
        try:
            time.sleep(0.95)
            if fixture.poll() is None:
                subprocess.run(["/usr/bin/osascript", "-l", "JavaScript", "-e", activate,
                                str(fixture.pid), binary], check=True, timeout=5,
                               stdout=subprocess.DEVNULL)
            output, _ = fixture.communicate(timeout=90)
        finally:
            if fixture.poll() is None:
                fixture.kill()
        if fixture.returncode:
            raise subprocess.CalledProcessError(fixture.returncode, fixture.args)
    return samples(output)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("baseline", type=Path, help="Trusted reference .app")
    parser.add_argument("current", type=Path, help="Trusted candidate .app")
    parser.add_argument("--rounds", type=int, choices=range(2, 13, 2), default=4)
    args = parser.parse_args()
    apps = {"baseline": args.baseline.resolve(), "current": args.current.resolve()}
    builds = {name: identify(app) for name, app in apps.items()}
    runs = []
    for index in range(args.rounds):
        for name in (list(apps) if index % 2 == 0 else reversed(apps)):
            if runs:
                time.sleep(1.4)
            print(f"Round {index + 1}/{args.rounds}, {name}", file=sys.stderr)
            runs.append({"build": name, "ms": measure(apps[name])})
    medians = {
        name: {key: statistics.median(v for run in runs if run["build"] == name
                                      for v in run["ms"][key]) for key in COUNTS}
        for name in apps
    }
    print(json.dumps({"builds": builds, "median_ms": medians, "runs": runs}, indent=2))


if __name__ == "__main__":
    main()
