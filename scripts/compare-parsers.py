#!/usr/bin/env python3
"""Compare two local ICHOR archives using the same retained-grid check."""

import argparse
import hashlib
import json
from pathlib import Path
import platform
import runpy
import statistics
import subprocess
import sys
from tempfile import TemporaryDirectory


def build(driver, directory, output):
    archive = directory / "libichor.a"
    meta = json.loads((directory / "manifest.json").read_text())
    digest = hashlib.sha256(archive.read_bytes()).hexdigest()
    subprocess.run(["clang", "-O3", "-Wall", "-Wextra", "-Werror", "-I", directory,
                    driver, archive, "-o", output], check=True)
    return {"library": digest, "ichor": meta["ichor"], "talos": meta["talos"]}


def main():
    parser = argparse.ArgumentParser(
        description="Use trusted ICHOR and TALOS source trees and local archive directories.")
    parser.add_argument("baseline", type=Path)
    parser.add_argument("current", type=Path)
    parser.add_argument("--talos", type=Path, required=True)
    parser.add_argument("--ichor", type=Path, required=True)
    parser.add_argument("--runs", type=int, default=24)
    args = parser.parse_args()
    if args.runs < 2 or args.runs % 2:
        parser.error("--runs must be positive and even to balance the launch order")

    # Reuse the published C timer, byte streams and grid comparator. The
    # benchmark runs offline and expects the public fixtures to be in place.
    bench = args.talos.resolve() / "bench"
    sys.path.insert(0, str(bench))
    from library import cases, fixtures, measure
    fixtures()
    generators = runpy.run_path(str(args.ichor / "scripts/bench.py"))

    def workloads():
        yield from cases("ichor", generators["workloads"])
        for name in ("region_workloads", "edit_workloads"):
            for key, data, *_ in generators[name](100000):
                yield key, data

    rows = {}
    archives = {}
    with TemporaryDirectory() as tmp:
        # TALOS names these roles release and talos even if both libraries
        # came from the same compiler. Expose build-neutral labels here.
        paths = {}
        roles = {"release": "baseline", "talos": "current"}
        for role, name in roles.items():
            paths[role] = Path(tmp) / name
            archives[name] = build(bench / "feed.c", getattr(args, name).resolve(), paths[role])
        for key, data in workloads():
            if key in rows:
                raise ValueError(f"Repeated workload {key}")
            row = measure(paths, data, args.runs)
            for metric in ("median_ms", "samples_ms"):
                row[metric] = {name: row[metric][k] for k, name in roles.items()}
            rows[key] = row
            print(key, f"{row['speedup']:.3f}x", file=sys.stderr, flush=True)

    print(json.dumps({
        "system": f"{platform.system()} {platform.machine()}",
        "archives": archives, "runs": args.runs, "warmups": 1,
        "units": "ms of parser time. Alternating order. Retained grid compared after every run.",
        "cases": rows, "geometric_mean_speedup": statistics.geometric_mean(
            row["speedup"] for row in rows.values())
    }, indent=2, allow_nan=False))


if __name__ == "__main__":
    main()
