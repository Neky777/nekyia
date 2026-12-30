"""Exercise the packaged per-terminal completion hooks without sending model requests."""
import json
import os
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

helper = Path(sys.argv[1] if len(sys.argv) > 1 else "build/release/NEKYIA.app").resolve()
helper = helper / "Contents/MacOS/nekyia-team"
leader = "5e94cbaa-cba5-41eb-8300-0ca51b23e9d0"
with tempfile.TemporaryDirectory(dir="/tmp") as tmp:
    root = Path(tmp).resolve()
    wrapper = root / "fixture"
    # Let the installed Codex validate MCP config, substituting only the interactive agent.
    wrapper.write_text("""#!/bin/sh
if [ "$1" = mcp ]; then exec codex "$@"; fi
printf '%s\\n' "$NEKYIA_REPLY_SCOPE"
printf '%s\\n' "$@"
""")
    wrapper.chmod(0o700)
    env = dict(HOME=str(root), PATH=os.environ["PATH"], CODEX_HOME=str(root/".codex"),
               HTTP_PROXY="http://127.0.0.1:1", HTTPS_PROXY="http://127.0.0.1:1", PI_OFFLINE="1")
    canvas = "--canvas" in sys.argv[2:]
    if canvas:
        directory = root / "холст проекта"
        directory.mkdir(mode=0o700)
        env.update(NEKYIA_CANVAS_DIR=str(directory), NEKYIA_CANVAS_HOST=str(helper.with_name("nekyia-canvas")))
    (root/".codex").mkdir(mode=0o700)
    assert shutil.which("codex") and shutil.which("node")
    for kind in ("codex", "claude", "pi"):
        state = root / kind
        state.mkdir(mode=0o700)
        config = dict(prism=True, live=1, leader=leader, mode="develop", harness=kind,
                      profiles={"pi": str(wrapper)}, root=str(root), isolated=False,
                      state=str(state), roster=dict(lead={}, slots=[dict(kind="pi", options={}, quantity=1)]))
        raw = json.dumps(config)
        output = subprocess.check_output([helper, "lead", raw, kind, wrapper], env=env, cwd=root,
                                         text=True, timeout=15)
        scope, *args = output.splitlines()
        assert json.loads(scope)["leader"] == leader
        delivered = state / (".reply-" + leader)
        context = {**env, "NEKYIA_REPLY_SCOPE": scope, "NEKYIA_REPLY_HOST": str(helper)}
        if kind == "codex":
            if canvas:
                table = next(item for item in args if item.startswith("mcp_servers.nekyia_canvas="))
                assert "NEKYIA_CANVAS_DIR" in table and "nekyia-canvas" in table
                assert "NEKYIA_CANVAS_HOST" in next(item for item in args if item.startswith("mcp_servers.nekyia="))
            notify = json.loads(next(item[7:] for item in args if item.startswith("notify=")))
            assert notify == [str(helper), "answered", kind]

            def codex_event(name, message):
                event = {"type": name, "last-assistant-message": message, "turn-id": leader}
                subprocess.run([*notify, json.dumps(event)], cwd=root, env=context, check=True)

            codex_event("agent-turn-complete", "")
            codex_event("agent-turn-start", "partial")
            assert not delivered.exists()
            codex_event("agent-turn-complete", "final")
            first = delivered.read_bytes()
            codex_event("agent-turn-complete", "final")
            assert delivered.read_bytes() == first
        elif kind == "claude":
            if canvas:
                servers = json.loads(args[args.index("--mcp-config")+1])["mcpServers"]
                assert servers["nekyia_canvas"]["env"]["NEKYIA_CANVAS_DIR"] == str(directory)
                assert servers["nekyia_canvas"]["command"] == env["NEKYIA_CANVAS_HOST"]
                assert "mcp__nekyia_canvas__canvas_publish" in args[args.index("--allowedTools")+1]
            settings = json.loads(args[args.index("--settings")+1])
            cmd = settings["hooks"]["Stop"][0]["hooks"][0]["command"]
            assert cmd == '"$NEKYIA_REPLY_HOST" answered claude'
            for name in ("SubagentStop", "Stop"):
                event = {"hook_event_name": name, "last_assistant_message": "final"}
                subprocess.run(["/bin/sh", "-c", cmd], input=json.dumps(event), text=True, cwd=root,
                               env=context, check=True)
                assert delivered.exists() == (name == "Stop")
        else:
            module = Path(args[args.index("-e")+1])
            fixture = root/"pi.mjs"
            fixture.write_bytes(module.read_bytes())
            scope_config = (state/(".pool-"+leader)).read_text()
            check = """
                import start from "./pi.mjs"
                const handlers = {}
                const tools = {}
                start({ on: (name, fn) => { handlers[name] = fn }, registerTool(t) {tools[t.name] = t} })
                if(process.env.NEKYIA_CANVAS_DIR && process.env.REASON === "stop") {
                    const run = async (name,args) => JSON.parse((await tools["canvas_"+name].execute("test",args)).content[0].text)
                    const card=await run("publish",{title:"Эскиз",kind:"text",content:"test"})
                    const list=await run("list",{})
                    const read=await run("read",{id:card.id})
                    if(list.cards[0].id!==card.id || read.content!=="test") throw Error("canvas round trip")
                    const scene=await run("draw",{title:"Тест",layers:[{id:"layer",type:"rect",x:0,y:0,w:100,h:50}]})
                    const info=await run("inspect",{id:scene.id,x:10,y:10})
                    if(info.hits[0]!=="layer") throw Error("scene inspect")
                    const image=await tools.canvas_render.execute("test",{id:scene.id,width:390,height:844})
                    if(image.content[0].type!=="image" || image.content[0].mimeType!=="image/png") throw Error("canvas png")
                }
                const message = {role:"assistant", stopReason:process.env.REASON,
                                 content:[{type:"text",text:"final"}]}
                handlers.agent_end({messages:[message]})
                handlers.session_shutdown()
            """
            for reason in ("aborted", "error", "toolUse", "stop"):
                subprocess.run(["node", "--input-type=module", "-e", check], cwd=root, timeout=8,
                               env={**context, "NEKYIA_TEAM_HOST": str(helper), "NEKYIA_TEAM_TOOLS": "[]",
                                    "NEKYIA_TEAM_SPEC": scope_config, "REASON": reason}, check=True)
                assert delivered.exists() == (reason == "stop")
        receipt = delivered.read_text()
        assert len(receipt) == 24 and int(receipt, 16) >= 0
        print(kind, "completion hook OK")
