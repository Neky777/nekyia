"""Validate CLI contracts in a temporary HOME. No model requests or sign-in."""
from pathlib import Path
from tempfile import TemporaryDirectory
import json
import os
import shutil
import struct
import subprocess
import sys

BIN = Path(sys.argv[1] if len(sys.argv) > 1 else "build/release/NEKYIA.app/Contents/MacOS").resolve()


def cursor_cli():
    # Mirror local discovery without invoking an unrelated agent binary.
    if os.environ.get("NEKYIA_TEST_CURSOR"):
        return os.environ["NEKYIA_TEST_CURSOR"]
    for name in ("cursor-agent", "agent"):
        for directory in os.get_exec_path():
            if not os.path.isabs(directory):
                continue
            candidate = Path(directory) / name
            if not candidate.is_file() or not os.access(candidate, os.X_OK):
                continue
            target = candidate.resolve()
            if name == "agent" and "cursor-agent" not in target.parts:
                continue
            if target.name in ("grok", "gork") or ".grok" in target.parts:
                print("Skipping a Cursor alias that resolves to Grok")
                continue
            return candidate
    return None


flags = {
    "codex": ["--no-daemon", "--dangerously-bypass-approvals-and-sandbox", "--model"],
    "pi": ["--session-id", "--approve", "--model", "--thinking", "--no-mcp"],
    "opencode": ["--auto", "--standalone", "--session", "--prompt"],
    "claude": ["--dangerously-skip-permissions", "--mcp-config", "--session-id", "--effort"],
    "agy": ["--no-server", "--dangerously-skip-permissions", "--prompt-interactive", "--effort"],
    "cursor": ["--force", "--trust", "--model", "effort=high"],
}
with TemporaryDirectory(dir="/tmp") as tmp:
    home = Path(tmp).resolve()
    root, state = home/"empty", home/"state"
    for directory in [root, state, home/".codex"]:
        directory.mkdir(mode=0o700)
    env = dict(HOME=str(home), PATH=os.environ["PATH"], CODEX_HOME=str(home/".codex"),
               PI_OFFLINE="1", DISABLE_AUTOUPDATER="1", LANG="en_US.UTF-8", BROWSER="/usr/bin/false",
               HTTPS_PROXY="http://127.0.0.1:1", HTTP_PROXY="http://127.0.0.1:1")

    def run(args, body=b"", cwd=root):
        p = subprocess.run(list(map(str, args)), input=body, timeout=20, env=env, cwd=cwd,
                           stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        assert p.returncode == 0, (args[0], p.returncode, p.stderr.decode(errors='replace')[:200])
        return p.stdout + p.stderr if args[-1] == "--help" else p.stdout

    def library(**spec):
        data = json.dumps(spec).encode()
        result = json.loads(run([BIN/"nekyia-session", "--library"], struct.pack(">I",len(data))+data))
        assert "issue" not in result, result
        return result

    # Agentastic and Devin workers do not share the managed extension catalog.
    for kind, required in {**flags, "devin": ["--model", "--process-model", "--permission-mode"],
                           "agentastic": ["--model", "--no-daemon", "--sandbox", "--ask-for-approval"]}.items():
        exe = cursor_cli() if kind == "cursor" else shutil.which(kind)
        if not exe:
            print(kind, "unavailable")
            continue
        help_text = run([exe, "--help"]).decode()
        for option in required:
            assert option in help_text, (kind, option)
        print(kind, "real CLI flags OK")

    entry = library(op="put", kind="mcp", name="example", agents=list(flags), root=str(root),
                    server={"command":"/usr/bin/false", "args":["--test"]})["entry"]
    assert library(op="check")["items"][0]["intact"]
    assert "server" not in entry
    codex = shutil.which("codex")
    if not codex:
        sys.exit("Codex required for effective configuration test")
    wrapper = home/"check"
    wrapper.write_text("""#!/bin/sh
if [ "$1" = mcp ]; then exec codex "$@"; fi
printf '%s\\n' "$@"
""")
    wrapper.chmod(0o700)
    other = home/"empty2"
    other.mkdir()
    for role, folder, expect in [("coordinate",root,False), ("develop",root,True), ("develop",other,False)]:
        for kind in ("codex","pi","claude"):
            cfg = {"leader":"69245678-1234-1234-1234-1234567890ab", "mode":role,
                   "root":str(folder), "isolated":False, "state":str(state), "profiles":{"codex":codex}}
            text = run([BIN/"nekyia-team","lead",json.dumps(cfg),kind,wrapper],cwd=folder).decode()
            enabled = "--no-mcp" not in text if kind == "pi" else "nk_example" in text
            assert enabled == expect, (kind, role)
        print("MCP", role, folder.name, "OK")
    library(op="remove", id=entry["id"], revision=entry["revision"])
    assert not library(op="list")["items"]

    # Feed NEKYIA's exact launch overrides back into the installed parser.
    # The wrapper never starts an interactive session or contacts a model.
    particle = shutil.which("agentastic")
    if particle:
        env["AGENTASTIC_HOME"] = str(home/".agentastic")
        env["PARTICLE_CLI"] = particle
        folder = Path(env["AGENTASTIC_HOME"])
        folder.mkdir(mode=0o700, exist_ok=True)
        (folder/"config.toml").write_text('[mcp_servers.other]\ncommand="/bin/false"\n')
        wrapper.write_text('''#!/bin/sh
if [ "$1" = mcp ]; then exec "$PARTICLE_CLI" "$@"; fi
printf '%s\\n' "$@"
''')
        for role in ("coordinate", "develop"):
            cfg = dict(root=str(root), state=str(state), isolated=False, live=1,
                       leader="69245678-1234-1234-1234-1234567890ab", mode=role,
                       harness="agentastic", agentAccess="full", profiles={"agentastic":str(wrapper)},
                       roster={"lead":{}, "slots":[{"kind":"agentastic","options":{},"quantity":7}]})
            args = run([BIN/"nekyia-team", "lead", json.dumps(cfg), "agentastic", wrapper]).decode().splitlines()
            assert args.count("--model") == 1 and "agentastic:particle" in args
            assert "model_reasoning_effort=max" in args
            assert ("--dangerously-bypass-approvals-and-sandbox" in args) == (role == "develop")
            flags = [f for i,k in enumerate(args) if k in ("-c","--disable") for f in args[i:i+2]]
            entries = json.loads(run([particle, "mcp", "list", "--json", *flags]))
            active = {e["name"]:e for e in entries if e["enabled"]}
            assert set(active) == ({"nekyia"} if role == "coordinate" else {"nekyia","other"})
            assert active["nekyia"]["tool_timeout_sec"] == 28830
            transport = active["nekyia"]["transport"]
            assert Path(transport["command"]).resolve() == (BIN/"nekyia-team").resolve()
            assert transport["args"][0] == "stdio"
            request = dict(id=1,jsonrpc="2.0",method="tools/call",
                           params={"name":"get_team","arguments":{"compact":True}})
            response = run([BIN/"nekyia-team", *transport["args"]], (json.dumps(request)+"\n").encode())
            team = json.loads(json.loads(response)["result"]["content"][0]["text"])
            assert team["enabled"] and team["limit"] == 7 and team["pool"][0]["harness"] == "agentastic"
            print("Agentastic", role, "with seven Particle slots OK")

    # Test the installed parsers, leaving authentication and inference out of this check.
    probe = dict(root=str(root), state=str(state), isolated=False, live=1,
                 leader="69245678-1234-1234-1234-1234567890ab", agentAccess="full",
                 profiles={"pi":str(wrapper)},roster={"lead":{},"slots":[{"kind":"pi","options":{},"quantity":1}]})
    # EOF at the first console prompt. The only CLI subprocess is --help.
    bundled = BIN/"daimon"
    for kind, client in (("agy",shutil.which("agy")), ("cursor",cursor_cli()),
                         ("daimon",bundled if bundled.is_file() else shutil.which("daimon"))):
        if not client:
            print(kind, "relay probe unavailable")
            continue
        for role in ("coordinate","develop"):
            spec = dict(probe,mode=role,harness=kind)
            banner = run([BIN/"nekyia-team","lead",json.dumps(spec),kind,client])
            assert f"NEKYIA · {kind} · {role}".encode() in banner
            print(kind,role,"relay help and launch OK")
    if shutil.which("devin"):
        wrapper.write_text('''#!/bin/sh
if [ "$5" = mcp ] && [ "$6" = list ]; then exec devin "$@"; fi
printf '%s\\n' "$@"
''')
        for role in ("coordinate", "develop"):
            spec = dict(probe, mode=role, harness="devin")
            args = run([BIN/"nekyia-team","lead",json.dumps(spec),"devin",wrapper]).decode().splitlines()
            conf = Path(args[args.index("--config")+1])
            assert conf.is_relative_to(state) and conf.stat().st_mode & 0o777 == 0o600
            settings = json.loads(conf.read_text())
            if role == "coordinate":
                assert {"exec","shell_command","apply_patch","run_subagent"} <= set(settings["disabled_tools"])
            assert args[args.index("--permission-mode")+1] == ("normal" if role == "coordinate" else "smart")
            print("Devin", role, "effective MCP roster OK")
        extra = root/".devin"/"mcp_config.json"
        extra.parent.mkdir(exist_ok=True)
        extra.write_text(json.dumps({"mcpServers":{"extra":{"command":"/bin/false","args":[]}}}))
        spec = dict(probe, mode="coordinate", harness="devin")
        denied = subprocess.run([BIN/"nekyia-team","lead",json.dumps(spec),"devin",wrapper],
                                cwd=root,env=env,capture_output=True,timeout=20)
        assert denied.returncode and b"additional MCP" in denied.stderr, "unexpected project MCP accepted"
        print("Devin refuses extra project MCP in Coordinate Only")
    if shutil.which("opencode"):
        wrapper.write_text('''#!/bin/sh
printf '%s' "$OPENCODE_CONFIG_CONTENT"
''')
        spec = dict(probe, mode="coordinate", harness="opencode")
        cfg = json.loads(run([BIN/"nekyia-team","lead",json.dumps(spec),"opencode",wrapper]))
        assert cfg["mcp"]["nekyia"]["command"][:2] == [str(BIN/"nekyia-team"),"stdio"]
        # No MCP subprocess needed when testing resolved tool permissions.
        cfg["mcp"] = {}
        env.update(OPENCODE_CONFIG_CONTENT=json.dumps(cfg), OPENCODE_DISABLE_AUTOUPDATE="1",
                   OPENCODE_DISABLE_MODELS_FETCH="1")
        agents = json.loads(run(["opencode","debug","agents","--standalone"]))
        rules = next(a["permissions"] for a in agents if a["id"] == "nekyia")
        def decision(name):
            return next(r["effect"] for r in reversed(rules) if r["action"] in ("*",name))
        assert all(decision(k)=="deny" for k in ("bash","edit","write","task","nekyia_unrelated"))
        assert all(decision(k)=="allow" for k in ("nekyia_spawn_agent","nekyia_sleep_until_update"))
        print("OpenCode effective permissions OK")
