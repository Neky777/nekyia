#!/usr/bin/env python3
"""Compare two instrumented Mac bundles. Write raw measurements and summary as JSON."""
import argparse
import json
import math
from pathlib import Path
import plistlib
import statistics
import subprocess
import sys

SCRIPTS = Path(__file__).resolve().parent
BENCH = SCRIPTS.parent / "build" / "bench"
COMPILERS = {"blood": "Blood 0.0.25", "talos": "TALOS 0.5.0"}
ALPHA90 = ("2.0.0-alpha.90", "152", "TALOS 0.4.0-rc1",
           "619a989d780c0e1026cfa61e16cc4d3ab4201019cdd4b4f028c64ec9a8c5a082")


def bundle(flavor, app, alpha90=False):
    path = app / "Contents"
    with (path / "Info.plist").open("rb") as f:
        info = plistlib.load(f)
    if alpha90 and (info["NEKYIARelease"], info["CFBundleVersion"],
                    info["NEKYIAIchorCompiler"], info["NEKYIAIchorArchive"]) != ALPHA90:
        sys.exit("Expected the Alpha 90 reference build and archive")
    if (info["CFBundleIdentifier"] != "art.nekyia.Benchmark." + flavor
            or (not alpha90 and info["NEKYIAIchorCompiler"] != COMPILERS[flavor])):
        sys.exit(f"Expected a {flavor} benchmark build in {path}")
    subprocess.run(["codesign", "--verify", "--strict", "--deep", path.parent], check=True)
    return info


def summarize(rows):
    def percentiles(values):
        ordered = sorted(values)
        return [round(ordered[math.ceil(q * len(ordered)) - 1], 3) for q in (0.5, 0.95)]

    def stats(key):
        return percentiles(v for row in rows for v in row[key])

    def median(values):
        return round(statistics.median(values), 3)

    result = {
        "samples": sum(row["samples"] for row in rows),
        "dropped": sum(row["dropped"] for row in rows),
        "present_p50_p95_ms": stats("present_samples_ms"),
        "mailbox_p50_p95_ms": stats("mailbox_samples_ms"),
        "desktop_cpu_pct": median(row["desktop_cpu_ms"] * 100 / row["elapsed_ms"] for row in rows),
    }
    if "frame_stages_ms" in rows[0]:
        names = ["draw", "drawable", "submission_returned", "gpu_end"]
        samples = [v for row in rows for v in row["frame_stages_ms"]]
        if (any(row["frame_stages"] != names or len(row["frame_stages_ms"]) != row["samples"]
                for row in rows) or any(len(v) != len(names) for v in samples)):
            sys.exit("Unexpected frame timing samples")
        result["since_key_p50_p95_ms"] = {
            name: percentiles(values) for name, values in zip(names, zip(*samples))
            if all(t > 0 for t in values)
        }
        result["gpu_end_unavailable"] = sum(v[-1] == 0 for v in samples)
    loads = [row["background_pressure"] for row in rows]
    result["desktop_rss_mib"] = median(s["desktop"]["rss_bytes_total_max"] / 2**20 for s in loads)
    if rows[0]["background"]:
        result.update(
            verified_updates=sum(s["verified_updates"] for s in loads),
            verified_hz_per_pty=median(s["actual_hz_per_pty"] for s in loads),
            holder_cpu_ms_per_1000_updates=median(
                s["holders"]["cpu_pct_one_core_total"] * 10000 /
                (s["actual_hz_per_pty"] * rows[0]["background"]) for s in loads),
            holder_rss_mib=median(s["holders"]["rss_bytes_total_max"] / 2**20 for s in loads))
    return result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--rounds", type=int, choices=range(2, 13, 2), default=4)
    parser.add_argument("--terminals", type=int, choices=(1, 10, 20),
                        help="run only the selected terminal count")
    baseline = parser.add_mutually_exclusive_group()
    baseline.add_argument("--baseline-app", type=Path,
                          help="compare desktop builds with the same TALOS archive")
    baseline.add_argument("--alpha90-app", type=Path,
                          help="compare the entire Alpha 90 and current builds, including their engines")
    args = parser.parse_args()
    if args.baseline_app or args.alpha90_app:
        apps = {"baseline": args.baseline_app or args.alpha90_app, "current": BENCH / "talos" / "NEKYIA.app"}
        flavors = {key: "talos" for key in apps}
    else:
        apps = {key: BENCH / key / "NEKYIA.app" for key in COMPILERS}
        flavors = {key: key for key in apps}
    info = {key: bundle(flavors[key], app, bool(args.alpha90_app and key == "baseline"))
            for key, app in apps.items()}
    compilers = {k: i["NEKYIAIchorCompiler"] for k, i in info.items()}
    versions = {k: (i["NEKYIARelease"], i["CFBundleVersion"]) for k, i in info.items()}
    archives = {k: i["NEKYIAIchorArchive"] for k, i in info.items()}
    if args.alpha90_app:
        if len(set(versions.values())) != 2 or len(set(archives.values())) != 2:
            sys.exit("Expected distinct releases and ICHOR archives")
        metadata = {"versions": versions, "compilers": compilers, "comparison": "full-build"}
    elif args.baseline_app:
        if len(set(versions.values())) != 2 or len(set(archives.values())) != 1:
            sys.exit("Expected distinct releases with the same TALOS archive")
        metadata = {"versions": versions}
    else:
        if len(set(versions.values())) != 1 or len(set(archives.values())) != 2:
            sys.exit("Expected matching releases with distinct ICHOR archives")
        metadata = {"version": versions["blood"]}
    summary, runs, hz = {}, [], set()
    for mode, count in (("quiet", 0), ("busy", 9), ("busy", 19)):
        if args.terminals and args.terminals != count + 1:
            continue
        rows = {k: [] for k in apps}
        for r in range(args.rounds):
            for key in (list(apps) if r % 2 == 0 else list(reversed(apps))):
                desktop = apps[key] / "Contents/MacOS/NekyiaDesktop"
                report = json.loads(subprocess.check_output([
                    sys.executable, SCRIPTS / "bench-ichor-pressure.py", desktop,
                    "--background", str(count), "--mode", mode]))
                hz.add(report["max_hz"])
                if (report["compiler"] != compilers[key] or report["renderer"] != "ichor"
                        or report["load"] != mode or report["background"] != count
                        or len(hz) != 1 or report["samples"] != 36
                        or len(report["mailbox_samples_ms"]) != 36 or len(report["present_samples_ms"]) != 36):
                    sys.exit("Unexpected renderer, display or sample count")
                print(mode, count, r + 1, key, report["key_to_present_ms"], file=sys.stderr, flush=True)
                report["variant"] = key
                rows[key].append(report)
                runs.append(report)
        summary[f"{mode}_{count + 1}"] = {k: summarize(v) for k, v in rows.items()}
    print(json.dumps(dict(**metadata, archives=archives, summary=summary, runs=runs),
                     allow_nan=False, indent=2))


if __name__ == "__main__":
    main()
