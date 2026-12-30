"""Compare idle team supervisors with offline PTY workers on macOS."""
import ctypes
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import time

lib = ctypes.CDLL('/usr/lib/libproc.dylib')


def sample(pid):
    # proc_taskinfo from sys/proc_info.h and rusage_info_v2.
    info = (ctypes.c_int32 * 24)()
    assert lib.proc_pidinfo(pid, 4, 0, info, 96) == 96
    usage = (ctypes.c_uint64 * 32)()
    assert lib.proc_pid_rusage(pid, 2, usage) == 0
    return info[19], info[20], (usage[2] + usage[3]), usage[9]


def run(binary, folder):
    root = Path(folder).resolve()
    state = root / "jobs"
    state.mkdir(mode=0o700)
    fixture = root / "codex"
    fixture.write_text('#!/bin/sh\nprintf "idle" | "$NEKYIA_WORKER_HOST" report\nexec /bin/cat\n')
    fixture.chmod(0o700)
    config = dict(isolated=False, root=str(root), state=str(state),
                  profiles={"codex": str(fixture)},
                  roster=dict(lead={}, slots=[dict(kind="codex", options={}, quantity=10)]))
    proc = subprocess.Popen([str(Path(binary).resolve()), "stdio", json.dumps(config)],
                            cwd=root, env=dict(HOME=str(root), PATH="/usr/bin:/bin", TERM="xterm-256color"),
                            stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)

    def rpc(name, **args):
        print(json.dumps(dict(id=1, method='tools/call', params=dict(name=name, arguments=args))),
              file=proc.stdin, flush=True)
        out = json.loads(proc.stdout.readline())["result"]
        assert not out["isError"], out
        return json.loads(out["content"][0]["text"])

    try:
        slot = rpc("get_team")["pool"][0]["profile"]
        for _ in range(10):
            rpc("spawn_agent", profile=slot, task="local fixture")
        for _ in range(100):
            rows = rpc("get_team")["jobs"]
            if len(rows) == 10 and all(r["status"] == "idle" for r in rows):
                break
            time.sleep(.1)
        else:
            raise RuntimeError("workers did not reach idle")
        ids = list(map(int, subprocess.check_output(["pgrep", "-P", str(proc.pid)]).split()))
        assert len(ids) == 10
        time.sleep(.5)
        begin = [sample(pid) for pid in ids]
        time.sleep(6)
        end = [sample(pid) for pid in ids]
        a, b = [list(map(sum, zip(*samples))) for samples in (begin, end)]
        print(binary, '10 supervisors / 6s:', b[0]-a[0], 'unix calls,', b[1]-a[1],
              'context switches,', b[2]-a[2], 'CPU ticks,', b[3], 'bytes footprint')
    finally:
        proc.stdin.close()
        proc.wait(timeout=12)


for program in sys.argv[1:]:
    with tempfile.TemporaryDirectory(dir="/tmp") as tmp:
        run(program, tmp)
