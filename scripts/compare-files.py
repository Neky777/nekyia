#!/usr/bin/env python3
"""Compare local search and patch parsing on trusted NEKYIA source trees."""

import argparse
import json
from pathlib import Path
import statistics
import subprocess
import sys
from tempfile import TemporaryDirectory


ROOT = Path(__file__).resolve().parents[1]
MODELS = ("PrismFilesBackend", "PrismFilesText", "PrismGitModels", "PrismGitDiff")


def build(source, destination):
    models = [source / "Sources/Desktop" / (name + ".swift") for name in MODELS]
    subprocess.run(["swiftc", "-O", "-whole-module-optimization", "-warnings-as-errors",
                    *models, ROOT / "scripts/ProjectFileProbe.swift", "-o", destination], check=True)


def populate(folder):
    # Stay under the per-directory limit but exceed the total scan limit.
    # Both binaries read this exact directory, including its enumeration order.
    for i in range(42):
        directory = folder / f"module-{i}"
        directory.mkdir(parents=True)
        for j in range(499):
            name = "needle" if j == 106 else "normal"
            (directory / f"file-{(j * 317) % 499}-{name}.swift").touch()


def compare(scratch, sources, rounds):
    for name, tree in sources.items():
        build(tree, scratch / name)
    fixture = scratch / "fixture"
    populate(fixture)
    expected = None
    runs = []
    for pair in range(rounds + 1):
        for name in (list(sources) if pair % 2 else reversed(sources)):
            row = json.loads(subprocess.check_output([scratch / name, fixture]))
            if expected is None:
                expected = row["result"]
            if expected != row["result"]:
                raise ValueError(f"File results differ for {name} in pair {pair}")
            if pair:
                runs.append({"build": name, "ms": row["ms"]})
    medians = {
        name: {key: statistics.median(r["ms"][key] for r in runs if r["build"] == name)
               for key in runs[0]["ms"]} for name in sources
    }
    return {"runs": runs, "matched": expected, "rounds": rounds, "warmup": 1, "median_ms": medians}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("baseline", type=Path, help="Alpha 90 checkout")
    parser.add_argument("--rounds", type=int, choices=range(2, 25, 2), default=12)
    args = parser.parse_args()
    sources = {"baseline": args.baseline.resolve(), "current": ROOT}
    if sources["baseline"] == ROOT:
        parser.error("Provide a separate baseline checkout")
    print("Building local probes and creating 20,958 temporary files", file=sys.stderr)
    with TemporaryDirectory() as tmp:
        report = compare(Path(tmp).resolve(), sources, args.rounds)
    print(json.dumps(report, allow_nan=False, indent=2))


if __name__ == "__main__":
    main()
