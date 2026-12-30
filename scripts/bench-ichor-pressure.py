#!/usr/bin/env python3
"""Run one instrumented macOS ICHOR benchmark alongside disposable busy PTYs."""
import argparse
from contextlib import ExitStack
import importlib.util
import json
import os
import plistlib
from pathlib import Path
import select
import signal
import subprocess
import sys
import tempfile
import time

sys.dont_write_bytecode = True
spec = importlib.util.spec_from_file_location("holders", Path(__file__).with_name("bench-holders.py"))
holders = importlib.util.module_from_spec(spec)
spec.loader.exec_module(holders)

PERIOD = 0.008
# Eight cursor-addressed rows. No newlines, so PTY output translation is inert.
ROWS = "".join(f"\033[{i};1H\033[36m✓ working {'0123456789' * 5}\033[0m" for i in range(1, 9))
BODY = (ROWS + "\033[9;1Hupdate ").encode().ljust(632)
FIXTURE = f"""stty -echo || exit 1
printf 'READY %s' "$1"
while IFS= read -r seq; do
  printf '%s%s' '{BODY.decode()}' "$seq" || exit 1
done
"""


# Defer interruption until a newly spawned process is registered for cleanup.
interrupted = False


def stop(signum, frame):
    global interrupted
    interrupted = True


def metrics(samples):
    if not samples:
        return None
    start, cpu, _ = samples[0]
    end, final, _ = samples[-1]
    return {"samples": len(samples), "elapsed_s": round(end - start, 5),
            "cpu_pct_one_core_total": round(100 * (final - cpu) / (end - start), 3)
            if end > start else None,
            "rss_bytes_total_max": max(row[2] for row in samples)}


def measure(desktop, args, sessions, folder):
    sockets = {s["sock"]: s for s in sessions}
    for s in sessions:
        s["tail"].clear()
        s["updates"] = 0
        s["sock"].settimeout(0.1)
    background, foreground = [], []

    def sample(proc):
        if sessions:
            group = [holders.sample(s["proc"].pid) for s in sessions]
            background.append((time.monotonic(), sum(x["cpu_s"] for x in group),
                               sum(x["rss"] for x in group)))
        if proc.poll() is None:
            try:
                snap = holders.sample(proc.pid)
                foreground.append((time.monotonic(), snap["cpu_s"], snap["rss"]))
            except ProcessLookupError:
                pass

    with tempfile.TemporaryFile(dir=folder) as output:
        proc = subprocess.Popen([desktop, "--bench-terminal", "ichor", args.mode],
                                cwd=folder, stdin=subprocess.DEVNULL, stdout=output,
                                start_new_session=True)
        try:
            start = tick = next_sample = time.monotonic()
            sent = 0
            while proc.poll() is None:
                now = time.monotonic()
                if interrupted:
                    raise RuntimeError("interrupted")
                if now - start >= args.timeout:
                    raise RuntimeError("foreground benchmark timed out")
                if now >= next_sample:
                    sample(proc)
                    next_sample = now + 0.05
                if now >= tick:
                    sent += 1
                    packet = b"I\x00\x09" + b"%08d\n" % sent
                    for sock in sockets:
                        sock.sendall(packet)
                    # Keep absolute deadlines, skipping missed ticks instead of bursting.
                    tick += (1 + int((now - tick) / PERIOD)) * PERIOD
                delay = max(0, tick - time.monotonic())
                if not sockets:
                    time.sleep(delay)
                    continue
                # One bounded read per ready holder per pass, including split frames.
                for sock in select.select(list(sockets), [], [], delay)[0]:
                    s = sockets[sock]
                    data = sock.recv(8192)
                    if not data:
                        raise RuntimeError(f"holder {s['index']} closed early")
                    holders.feed(s, data)
                    if s["exit"] is not None or s["protocol_errors"]:
                        raise RuntimeError(f"holder {s['index']} failed")
                    tail = s["tail"]
                    while len(tail) >= 640:
                        s["updates"] += 1
                        if tail[:640] != BODY + b"%08d" % s["updates"]:
                            raise RuntimeError(f"holder {s['index']} output mismatch")
                        del tail[:640]
            elapsed = time.monotonic() - start
            sample(proc)
            if proc.returncode:
                raise RuntimeError(f"foreground exited {proc.returncode}")
            output.seek(0)
            report = json.load(output)
        finally:
            if proc.poll() is None:
                os.killpg(proc.pid, signal.SIGKILL)
                proc.wait()

    if not isinstance(report, dict) or not {"key_to_present_ms", "key_to_mailbox_ms"} <= report.keys():
        raise ValueError("missing foreground latency metrics")
    counts = [s["updates"] for s in sessions]
    if 0 in counts:
        raise RuntimeError("no verified output from one or more background PTYs")
    report.update(background=len(counts), background_pressure={
        "elapsed_s": round(elapsed, 5), "bytes_per_update": 640, "target_hz_per_pty": 125,
        "sent_per_pty": sent if counts else 0, "verified_updates_per_pty": counts,
        "verified_updates": sum(counts),
        "actual_hz_per_pty": round(sum(counts) / len(counts) / elapsed, 3) if counts else None,
        "holders": metrics(background), "desktop": metrics(foreground),
        "limitations": "Synthetic PTYs, no background views. PID-only CPU and sampled peak RSS "
                       "(~50 ms), excluding children and harness. Desktop samples may miss startup "
                       "and exit. Rate counts complete replies observed during the foreground run."
    })
    return report


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("desktop", type=Path)
    parser.add_argument("--background", type=int, choices=(0, 9, 19), default=19)
    parser.add_argument("--mode", choices=("quiet", "busy"), default="busy")
    parser.add_argument("--timeout", type=float, default=30)
    args = parser.parse_args()
    desktop = args.desktop.absolute()
    binary = desktop.with_name("nekyia-session")
    if not 0 < args.timeout <= 300:
        parser.error("timeout must be in (0, 300] seconds")
    for path in (desktop, binary):
        if not path.is_file() or not os.access(path, os.X_OK):
            parser.error(f"not executable: {path}")

    with (desktop.parent.parent / "Info.plist").open("rb") as file:
        identity = plistlib.load(file).get("CFBundleIdentifier")
    if identity not in ("art.nekyia.Benchmark.blood", "art.nekyia.Benchmark.talos"):
        parser.error("use a bundle built with --alpha --terminal-bench")

    for sig in (signal.SIGINT, signal.SIGTERM, signal.SIGHUP):
        signal.signal(sig, stop)
    with tempfile.TemporaryDirectory(prefix="ichor-", dir="/tmp") as root, ExitStack() as cleanup:
        folder = Path(root)
        fixture = folder / "fixture"
        fixture.write_text(FIXTURE, encoding="utf-8")
        sessions = []
        for i in range(args.background):
            if interrupted:
                raise RuntimeError("interrupted")
            session = holders.start_session(
                i, folder, binary, fixture, os.urandom(6).hex(), 0, min(5, args.timeout))
            cleanup.callback(holders.force_kill, session)
            sessions.append(session)
        if interrupted:
            raise RuntimeError("interrupted")
        report = measure(desktop, args, sessions, folder)
    print(json.dumps(report, allow_nan=False))


if __name__ == "__main__":
    try:
        main()
    except (OSError, RuntimeError, ValueError) as exc:
        sys.exit(f"bench-ichor-pressure: {exc}")
