#!/usr/bin/env python3
"""Measure disposable concurrent nekyia-session holders on macOS.

Each holder gets a private 0700 scratch directory, its own Unix listener and a
tiny POSIX-shell fixture. No agents, providers, network or real user data are
used. The fixture uses the v1 attach protocol from engine/tests/session.rs and
Sources/Desktop/SessionSocket.swift. CPU ticks and memory come from libproc as
in scripts/bench-workers.py; the child environment is isolated as in
scripts/check-agent-contracts.py.
"""
import argparse
import ctypes
import hashlib
import json
import os
from pathlib import Path
import platform
import select
import shutil
import socket
import stat
import struct
import subprocess
import sys
import tempfile
import time

ATTACH = b"A" + struct.pack(">HHHH", 24, 80, 0, 0)
MAX_FRAME = 8 << 20
FIXTURE = """#!/bin/sh
stty -echo
printf 'READY %s\\n' "$1"
while IFS= read -r line; do
  case "$line" in
    "ping "*) printf 'PONG %s\\n' "${line#ping }" ;;
    "burst "*)
      set -- $line
      yes "row $3 0123456789abcdefghijklmnopqrstuvwxyz" | head -n "$2"
      printf 'DONE %s %s\\n' "$3" "$2" ;;
    "exit "*) exit "${line#exit }" ;;
  esac
done
"""

LIBPROC = ctypes.CDLL("/usr/lib/libproc.dylib")
LIBPROC.proc_pid_rusage.argtypes = [ctypes.c_int, ctypes.c_int, ctypes.c_void_p]
LIBPROC.proc_pid_rusage.restype = ctypes.c_int


class Timebase(ctypes.Structure):
    _fields_ = [("numer", ctypes.c_uint32), ("denom", ctypes.c_uint32)]


_libsystem = ctypes.CDLL("/usr/lib/libSystem.B.dylib")
_timebase = Timebase()
if _libsystem.mach_timebase_info(ctypes.byref(_timebase)) != 0 or not _timebase.denom:
    raise RuntimeError("mach_timebase_info failed")
NS_PER_TICK = _timebase.numer / _timebase.denom


def sample(pid):
    """Return resident bytes, physical footprint and CPU seconds for pid."""
    usage = (ctypes.c_uint64 * 32)()
    if LIBPROC.proc_pid_rusage(pid, 2, usage) != 0:
        raise ProcessLookupError(pid)
    # rusage_info_v2 begins with a 16-byte UUID, then 64-bit fields.
    rss, footprint = usage[8], usage[9]
    cpu_s = (usage[2] + usage[3]) * NS_PER_TICK / 1e9
    return {"rss": rss, "footprint": footprint, "cpu_s": cpu_s}


def sha256(path):
    digest = hashlib.sha256()
    with open(path, "rb") as handle:
        for chunk in iter(lambda: handle.read(1 << 20), b""):
            digest.update(chunk)
    return digest.hexdigest()


def alive(pid):
    try:
        os.kill(pid, 0)
        return True
    except ProcessLookupError:
        return False
    except PermissionError:
        return True


def parent_of(pid):
    output = subprocess.check_output(
        ["/bin/ps", "-o", "ppid=", "-p", str(pid)], text=True).strip()
    return int(output)


def socket_is_private(path):
    try:
        info = os.lstat(str(path))
    except FileNotFoundError:
        return False
    return (stat.S_ISSOCK(info.st_mode) and stat.S_IMODE(info.st_mode) == 0o600
            and info.st_uid == os.geteuid())


def feed(session, data):
    buf = session["buf"]
    buf.extend(data)
    while len(buf) >= 5:
        tag = buf[0]
        value = int.from_bytes(buf[1:5], "big")
        if tag == 68:  # D: output or snapshot
            if value > MAX_FRAME:
                raise RuntimeError(
                    f"session {session['index']}: frame {value} exceeds 8 MiB")
            if len(buf) < 5 + value:
                break
            payload = bytes(buf[5:5 + value])
            del buf[:5 + value]
            session["frames"] += 1
            session["bytes"] += value
            session["tail"].extend(payload)
            if len(session["tail"]) > 16384:
                del session["tail"][:-16384]
        elif tag in (72, 69):  # H: child pid, E: exit status
            del buf[:5]
            if tag == 72:
                if session["hello"] is not None:
                    session["protocol_errors"].append("duplicate hello")
                session["hello"] = value
            else:
                if session["exit"] is not None:
                    session["protocol_errors"].append("duplicate exit")
                session["exit"] = value
        else:
            raise RuntimeError(
                f"session {session['index']}: unexpected frame tag {tag!r}")


def recv_into(session, timeout):
    readable, _, _ = select.select(
        [session["sock"]], [], [], max(0.0, timeout))
    if not readable:
        return False
    try:
        data = session["sock"].recv(65536)
    except (ConnectionResetError, BrokenPipeError):
        data = b""
    if not data:
        session["eof"] = True
        return False
    feed(session, data)
    return True


def wait_for(session, predicate, timeout, what):
    deadline = time.monotonic() + timeout
    while True:
        if predicate():
            return
        if session["proc"].poll() is not None and session["exit"] is None:
            raise RuntimeError(
                f"session {session['index']}: holder exited rc="
                f"{session['proc'].returncode} while waiting for {what}")
        remaining = deadline - time.monotonic()
        if remaining <= 0 or session["eof"]:
            raise RuntimeError(
                f"session {session['index']}: timeout/eof waiting for {what} "
                f"(hello={session['hello']}, exit={session['exit']})")
        recv_into(session, min(0.05, remaining))


def start_session(index, folder, binary, fixture, nonce, lines, timeout):
    path = folder / f"s{index}"
    if len(os.fsencode(str(path))) >= 100:
        raise RuntimeError("socket path is too long; use a shorter --scratch")
    listener = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    listener.bind(str(path))
    os.chmod(str(path), 0o600)
    listener.listen(4)
    client = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    client.connect(str(path))
    client.sendall(ATTACH)
    env = {
        "HOME": str(folder), "PATH": "/bin:/usr/bin",
        "TERM": "xterm-256color", "LANG": "en_US.UTF-8", "TMPDIR": str(folder),
    }
    proc = subprocess.Popen(
        [str(binary), "/bin/sh", str(fixture), nonce], stdin=listener,
        stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, cwd=str(folder),
        env=env, close_fds=True)
    listener.close()
    session = {
        "index": index, "sock": client, "path": path, "proc": proc,
        "hello": None, "exit": None, "eof": False, "buf": bytearray(),
        "tail": bytearray(), "frames": 0, "bytes": 0, "nonce": nonce,
        "lines": lines, "protocol_errors": [],
    }
    try:
        wait_for(
            session,
            lambda: (session["hello"] is not None
                     and f"READY {nonce}".encode() in session["tail"]),
            timeout, "hello and READY")
    except Exception:
        force_kill(session)
        raise
    return session


def force_kill(session):
    proc = session.get("proc")
    if proc is not None and proc.poll() is None:
        proc.terminate()
        try:
            proc.wait(timeout=2)
        except subprocess.TimeoutExpired:
            proc.kill()
            try:
                proc.wait(timeout=2)
            except subprocess.TimeoutExpired:
                pass
    sock = session.get("sock")
    if sock is not None:
        try:
            sock.close()
        except OSError:
            pass


def memory_stats(per_holder, totals):
    means = [sum(values) / len(values) for values in per_holder.values()]
    peaks = [max(values) for values in per_holder.values()]
    return {
        "per_holder_mean": int(sum(means) / len(means)),
        "per_holder_max": int(max(peaks)),
        "total_max": int(max(totals)),
    }


def cpu_stats(before, after, elapsed, count):
    cpu_ms = sum((after[i]["cpu_s"] - before[i]["cpu_s"]) * 1000.0 for i in before)
    return {
        "elapsed_s": round(elapsed, 4),
        "cpu_ms_total": round(cpu_ms, 3),
        "cpu_ms_per_holder": round(cpu_ms / count, 3),
        "cpu_pct_one_core_total": round(cpu_ms / (elapsed * 1000.0) * 100.0, 3),
        "cpu_pct_one_core_per_holder": round(
            cpu_ms / (elapsed * 1000.0) * 100.0 / count, 3),
    }


def measure_idle(sessions, seconds):
    before = {s["index"]: sample(s["proc"].pid) for s in sessions}
    rss = {s["index"]: [] for s in sessions}
    footprint = {s["index"]: [] for s in sessions}
    rss_totals, fp_totals = [], []

    def take():
        total_rss = total_fp = 0
        for s in sessions:
            snap = sample(s["proc"].pid)
            rss[s["index"]].append(snap["rss"])
            footprint[s["index"]].append(snap["footprint"])
            total_rss += snap["rss"]
            total_fp += snap["footprint"]
        rss_totals.append(total_rss)
        fp_totals.append(total_fp)

    started = time.monotonic()
    deadline = started + seconds
    take()
    while True:
        remaining = deadline - time.monotonic()
        if remaining <= 0:
            break
        time.sleep(min(0.05, remaining))
        take()
    elapsed = time.monotonic() - started
    after = {s["index"]: sample(s["proc"].pid) for s in sessions}
    result = cpu_stats(before, after, elapsed, len(sessions))
    rss_stats = memory_stats(rss, rss_totals)
    fp_stats = memory_stats(footprint, fp_totals)
    result.update({
        "rss_bytes_per_holder_mean": rss_stats["per_holder_mean"],
        "rss_bytes_per_holder_max": rss_stats["per_holder_max"],
        "rss_bytes_total_max": rss_stats["total_max"],
        "phys_footprint_bytes_per_holder_mean": fp_stats["per_holder_mean"],
        "phys_footprint_bytes_total_max": fp_stats["total_max"],
    })
    return result


def measure_busy(sessions, lines, timeout):
    before = {s["index"]: sample(s["proc"].pid) for s in sessions}
    bytes0 = {s["index"]: s["bytes"] for s in sessions}
    frames0 = {s["index"]: s["frames"] for s in sessions}
    rss = {s["index"]: [] for s in sessions}
    footprint = {s["index"]: [] for s in sessions}
    rss_totals, fp_totals = [], []
    started = time.monotonic()
    deadline = started + timeout
    for s in sessions:
        s["tail"].clear()
        s["marker"] = f"DONE {s['nonce']} {lines}".encode()
        command = f"burst {lines} {s['nonce']}\n".encode()
        s["sock"].sendall(b"I" + struct.pack(">H", len(command)) + command)
    pending = list(sessions)
    last_sample = 0.0
    while pending:
        remaining = deadline - time.monotonic()
        if remaining <= 0:
            raise RuntimeError(
                f"busy timeout with {len(pending)}/{len(sessions)} holders unfinished")
        by_sock = {s["sock"]: s for s in pending}
        readable, _, _ = select.select(
            list(by_sock), [], [], min(0.05, remaining))
        for sock in readable:
            session = by_sock[sock]
            try:
                data = sock.recv(65536)
            except ConnectionResetError:
                data = b""
            if not data:
                raise RuntimeError(
                    f"session {session['index']}: unexpected EOF during busy output")
            feed(session, data)
            if session["marker"] in session["tail"]:
                pending.remove(session)
        now = time.monotonic()
        if now - last_sample >= 0.05 or not pending:
            total_rss = total_fp = 0
            for s in sessions:
                snap = sample(s["proc"].pid)
                rss[s["index"]].append(snap["rss"])
                footprint[s["index"]].append(snap["footprint"])
                total_rss += snap["rss"]
                total_fp += snap["footprint"]
            rss_totals.append(total_rss)
            fp_totals.append(total_fp)
            last_sample = now
    elapsed = time.monotonic() - started
    after = {s["index"]: sample(s["proc"].pid) for s in sessions}
    result = cpu_stats(before, after, elapsed, len(sessions))
    rss_stats = memory_stats(rss, rss_totals)
    fp_stats = memory_stats(footprint, fp_totals)
    output_bytes = sum(s["bytes"] - bytes0[s["index"]] for s in sessions)
    output_frames = sum(s["frames"] - frames0[s["index"]] for s in sessions)
    result.update({
        "output_bytes_total": output_bytes,
        "output_bytes_per_holder_mean": int(output_bytes / len(sessions)),
        "output_frames_per_holder_mean": round(output_frames / len(sessions), 2),
        "rss_bytes_per_holder_mean": rss_stats["per_holder_mean"],
        "rss_bytes_per_holder_max": rss_stats["per_holder_max"],
        "rss_bytes_total_max": rss_stats["total_max"],
        "phys_footprint_bytes_per_holder_mean": fp_stats["per_holder_mean"],
        "phys_footprint_bytes_total_max": fp_stats["total_max"],
    })
    for s in sessions:
        if s["marker"] not in s["tail"]:
            raise RuntimeError(f"session {s['index']}: missing {s['marker']!r}")
        if s["protocol_errors"]:
            raise RuntimeError(f"session {s['index']}: {s['protocol_errors']}")
        if s["exit"] is not None or s["proc"].poll() is not None:
            raise RuntimeError(f"session {s['index']}: exited during busy phase")
        if not alive(s["hello"]):
            raise RuntimeError(f"session {s['index']}: child not alive after busy")
    if output_bytes <= 0 or output_frames <= 0:
        raise RuntimeError("busy phase produced no framed output")
    return result


def check_reconnect(session, timeout, delay=0.2):
    old_pid = session["hello"]
    session["sock"].close()
    time.sleep(delay)
    if session["proc"].poll() is not None:
        raise RuntimeError(f"session {session['index']}: holder died detached")
    if not alive(old_pid):
        raise RuntimeError(f"session {session['index']}: child died detached")
    if not socket_is_private(session["path"]):
        raise RuntimeError(f"session {session['index']}: detached socket invalid")
    client = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    client.connect(str(session["path"]))
    client.sendall(ATTACH)
    session.update({
        "sock": client, "buf": bytearray(), "tail": bytearray(),
        "hello": None, "exit": None, "eof": False,
    })
    snapshot = f"DONE {session['nonce']} {session['lines']}".encode()
    wait_for(
        session,
        lambda: (session["hello"] is not None
                 and snapshot in session["tail"]),
        timeout, "reattach hello and snapshot")
    if session["hello"] != old_pid:
        raise RuntimeError(
            f"session {session['index']}: reconnect pid {session['hello']} != {old_pid}")
    if session["protocol_errors"]:
        raise RuntimeError(f"session {session['index']}: {session['protocol_errors']}")
    session["tail"].clear()
    ping = f"after-{session['nonce']}"
    command = f"ping {ping}\n".encode()
    session["sock"].sendall(b"I" + struct.pack(">H", len(command)) + command)
    wait_for(
        session, lambda: f"PONG {ping}".encode() in session["tail"],
        timeout, "scripted ping after reconnect")
    if session["hello"] != old_pid or not alive(old_pid):
        raise RuntimeError(f"session {session['index']}: session changed after reconnect")


def cleanup_session(session, mode, timeout):
    path = session["path"]
    child = session["hello"]
    proc = session["proc"]
    if mode == "exit":
        command = b"exit 7\n"
        session["sock"].sendall(b"I" + struct.pack(">H", len(command)) + command)
        wait_for(session, lambda: session["exit"] is not None,
                 timeout, "scripted exit status")
        expected = 7
    else:
        control = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        control.connect(str(path))
        control.sendall(b"X")
        control.close()
        wait_for(session, lambda: session["exit"] is not None,
                 timeout, "X stop status")
        expected = 0
    if session["exit"] != expected:
        raise RuntimeError(
            f"session {session['index']}: exit status {session['exit']} != {expected}")
    if session["protocol_errors"]:
        raise RuntimeError(f"session {session['index']}: {session['protocol_errors']}")
    try:
        session["sock"].close()
    except OSError:
        pass
    try:
        rc = proc.wait(timeout=timeout)
    except subprocess.TimeoutExpired as exc:
        raise RuntimeError(f"session {session['index']}: holder did not exit") from exc
    if rc != 0:
        raise RuntimeError(f"session {session['index']}: holder exit rc={rc}")
    deadline = time.monotonic() + 2.0
    while os.path.lexists(str(path)):
        if time.monotonic() > deadline:
            raise RuntimeError(f"session {session['index']}: socket not removed")
        time.sleep(0.02)
    while alive(child):
        if time.monotonic() > deadline:
            raise RuntimeError(f"session {session['index']}: child process leaked")
        time.sleep(0.02)


def run_count(count, binary, scratch_root, args, run_id):
    folder = scratch_root / f"n{count}"
    folder.mkdir(mode=0o700)
    fixture = folder / "fixture"
    fixture.write_text(FIXTURE)
    os.chmod(str(fixture), 0o700)
    sessions = []
    try:
        for index in range(count):
            nonce = f"{run_id}-{index}"
            sessions.append(start_session(
                index, folder, binary, fixture, nonce, args.lines, args.timeout))
        checks = {"hello_pid": True, "child_parent": True, "socket_mode": True,
                  "ready": True, "detached_alive": True, "reconnect_pid": True,
                  "reconnect_snapshot": True, "scripted_ping": True,
                  "cleanup_modes": {"exit": 0, "stop": 0}, "socket_removed": True,
                  "holder_exited": True, "child_reaped": True}
        for s in sessions:
            if s["hello"] is None or s["hello"] <= 1:
                raise RuntimeError(f"session {s['index']}: invalid hello pid")
            if parent_of(s["hello"]) != s["proc"].pid:
                raise RuntimeError(f"session {s['index']}: child parent mismatch")
            if not socket_is_private(s["path"]):
                raise RuntimeError(f"session {s['index']}: socket permissions invalid")
        idle = measure_idle(sessions, args.idle)
        busy = measure_busy(sessions, args.lines, args.timeout)
        for s in sessions:
            check_reconnect(s, args.timeout)
        for index, s in enumerate(sessions):
            mode = "exit" if index % 2 == 0 else "stop"
            cleanup_session(s, mode, args.timeout)
            checks["cleanup_modes"][mode] += 1
        for s in sessions:
            if s["proc"].poll() is None:
                raise RuntimeError(f"session {s['index']}: holder still alive")
            if os.path.lexists(str(s["path"])):
                raise RuntimeError(f"session {s['index']}: socket still exists")
            if alive(s["hello"]):
                raise RuntimeError(f"session {s['index']}: child still exists")
        return {
            "holders": count, "ok": True, "idle": idle, "busy": busy,
            "checks": checks, "sessions_cleaned": len(sessions),
        }
    finally:
        for s in sessions:
            force_kill(s)
        shutil.rmtree(str(folder), ignore_errors=True)


def parse_counts(text):
    try:
        counts = [int(item) for item in text.split(",") if item.strip()]
    except ValueError as exc:
        raise argparse.ArgumentTypeError("counts must be comma-separated integers") from exc
    if not counts or any(c < 1 or c > 64 for c in counts):
        raise argparse.ArgumentTypeError("each count must be between 1 and 64")
    if len(set(counts)) != len(counts):
        raise argparse.ArgumentTypeError("counts must be unique")
    return counts


def main():
    repo = Path(__file__).resolve().parent.parent
    default_binary = repo / "build/release/NEKYIA.app/Contents/MacOS/nekyia-session"
    parser = argparse.ArgumentParser(
        description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument(
        "binary", nargs="?", default=str(default_binary),
        help="path to nekyia-session (default: %(default)s)")
    parser.add_argument(
        "--counts", type=parse_counts, default=parse_counts("1,4,16,32"),
        help="comma-separated concurrent holder counts (default: 1,4,16,32)")
    parser.add_argument(
        "--idle", type=float, default=1.0,
        help="idle measurement window seconds per count (default: 1.0)")
    parser.add_argument(
        "--lines", type=int, default=40000,
        help="deterministic output lines per holder in busy phase (default: 40000)")
    parser.add_argument(
        "--timeout", type=float, default=30.0,
        help="protocol and busy timeout seconds (default: 30)")
    parser.add_argument(
        "--scratch", default="/tmp",
        help="parent directory for the private 0700 scratch dir (default: /tmp)")
    parser.add_argument(
        "--json", metavar="PATH", help="write detailed JSON results to PATH")
    args = parser.parse_args()
    if not (0.1 <= args.idle <= 30.0):
        parser.error("--idle must be between 0.1 and 30")
    if not (100 <= args.lines <= 1_000_000):
        parser.error("--lines must be between 100 and 1000000")
    if not (1.0 <= args.timeout <= 300.0):
        parser.error("--timeout must be between 1 and 300")
    binary = Path(args.binary).resolve()
    if not binary.is_file() or not os.access(str(binary), os.X_OK):
        parser.error(f"nekyia-session is not executable: {binary}")
    if platform.system() != "Darwin":
        parser.error("this harness measures macOS libproc metrics")
    scratch = Path(args.scratch).resolve()
    scratch.mkdir(parents=True, exist_ok=True)
    scratch_root = Path(tempfile.mkdtemp(prefix="nekyia-holders-", dir=str(scratch)))
    os.chmod(str(scratch_root), 0o700)
    run_id = f"{os.getpid()}{os.urandom(3).hex()}"
    results = []
    system = f"{platform.system()} {platform.release()} {platform.machine()}"
    print(f"{system} | {binary} | sha256 {sha256(binary)[:12]}", flush=True)
    try:
        for count in args.counts:
            print(f"running {count} holder(s)...", flush=True)
            results.append(run_count(
                count, binary, scratch_root, args, f"{run_id}c{count}"))
            r = results[-1]
            idle, busy = r["idle"], r["busy"]
            mib = 1024.0 * 1024.0
            print(
                f"{count:>2} holders | ok | "
                f"idle {idle['cpu_ms_total']:.2f} ms CPU total "
                f"({idle['cpu_ms_per_holder']:.2f} ms/holder, "
                f"{idle['cpu_pct_one_core_total']:.2f}% one core), "
                f"RSS {idle['rss_bytes_per_holder_mean'] / mib:.1f} MiB/holder "
                f"(max {idle['rss_bytes_per_holder_max'] / mib:.1f}, "
                f"total max {idle['rss_bytes_total_max'] / mib:.1f}) | "
                f"busy {busy['elapsed_s']:.2f}s, "
                f"{busy['cpu_ms_total']:.1f} ms CPU total "
                f"({busy['cpu_ms_per_holder']:.1f} ms/holder, "
                f"{busy['cpu_pct_one_core_total']:.1f}% one core), "
                f"{busy['output_bytes_per_holder_mean'] / 1e6:.2f} MB/holder, "
                f"RSS max {busy['rss_bytes_per_holder_max'] / mib:.1f} MiB/holder",
                flush=True)
    finally:
        shutil.rmtree(str(scratch_root), ignore_errors=True)
    report = {
        "system": system, "binary": str(binary), "binary_sha256": sha256(binary),
        "workload": {
            "lines_per_holder": args.lines, "idle_s": args.idle,
            "attach": [24, 80], "fixture": "POSIX sh", "providers": False,
        },
        "results": results,
    }
    if args.json:
        Path(args.json).write_text(json.dumps(report, indent=2) + "\n")
    return 0


if __name__ == "__main__":
    sys.exit(main())
