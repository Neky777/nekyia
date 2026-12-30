"""Check prompt delivery with the packaged team helper and an offline argument probe."""
import json
from pathlib import Path
import subprocess
import sys
from tempfile import TemporaryDirectory


def verify(app):
    resources = app / "Contents/Resources"
    team = app / "Contents/MacOS/nekyia-team"
    guide = (resources / "NEKYIA-SKILL.md").read_text().strip()
    if not guide or "\0" in guide or len(guide.encode()) > 4096:
        raise ValueError("The bundled guide must fit in 4096 UTF-8 bytes")
    with TemporaryDirectory() as tmp:
        home = Path(tmp).resolve()
        root, state, probe = home / "work", home / "state", home / "probe"
        root.mkdir(mode=0o700)
        state.mkdir(mode=0o700)
        probe.write_text("#!/bin/sh\nprintf '%s\\0' \"$@\"\n")
        probe.chmod(0o700)
        config = json.dumps(dict(root=str(root), state=str(state), mode="coordinate",
                                 leader="69245678-1234-1234-1234-1234567890ab",
                                 isolated=False, profiles={"codex": str(probe)}))

        def invoke(mode, text, *args, body=b""):
            env = dict(HOME=str(home), PATH="/usr/bin:/bin", NEKYIA_AGENT_GUIDE=text)
            return subprocess.run([team, mode, config, *args], cwd=root, env=env,
                                  input=body, stdout=subprocess.PIPE, check=True,
                                  timeout=10).stdout.decode()

        body = b'{"jsonrpc":"2.0","method":"initialize","params":{},"id":1}\n'
        for text, accepted in [(guide, True), ("Custom. " + "a" * 4088, True),
                               ("Custom. " + "a" * 4087 + "é", False)]:
            response = json.loads(invoke("stdio", text, body=body))
            rules = response["result"]["instructions"]
            if rules.endswith(text) != accepted:
                raise RuntimeError("Workspace guide delivery failed during initialization")
            for kind in ("pi", "claude"):
                args = invoke("lead", text, kind, probe).split("\0")
                prompt = args[args.index("--append-system-prompt") + 1]
                if prompt.endswith(text) != accepted:
                    raise RuntimeError(f"Workspace guide delivery failed for {kind}")
    print(f"Guide OK ({len(guide.encode())} bytes), MCP and two offline CLI probes")


if __name__ == "__main__":
    verify(Path(sys.argv[1] if len(sys.argv) > 1 else "build/release/NEKYIA.app").resolve())
