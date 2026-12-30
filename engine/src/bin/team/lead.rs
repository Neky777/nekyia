use super::{Mode, Result, Value, json, tools};
use std::{
    env,
    os::unix::process::CommandExt,
    process::{Command, Stdio},
};

// A TOML table supplied with -c is merged into existing config. Disable every
// inherited server explicitly, then verify the effective roster before exec.
fn roster(cli: &str, flags: &[String], include_disabled: bool) -> Result<Vec<String>> {
    let out = Command::new(cli)
        .args(["mcp", "list", "--json"])
        .args(flags)
        .stdin(Stdio::null())
        .output()
        .map_err(|_| "MCP check failed")?;
    if !out.status.success() {
        return Err("CLI could not verify MCP settings");
    }
    let list: Value =
        serde_json::from_slice(&out.stdout).map_err(|_| "unrecognized MCP response")?;
    list.as_array()
        .ok_or("missing MCP roster")?
        .iter()
        .filter(|v| include_disabled || v["enabled"] != false)
        .map(|v| {
            v["name"]
                .as_str()
                .map(str::to_owned)
                .ok_or("unknown MCP server")
        })
        .collect()
}

fn extensions(kind: &str, mode: Mode) -> Result<Value> {
    if mode == Mode::Coordinate {
        // The design store is separate from the working tree. No general
        // filesystem or shell MCP is enabled in coordinate-only mode.
        if kind != "pi"
            && let Some(server) = nekyia_session::library::canvas()
        {
            return Ok(json!({"nekyia_canvas":server}));
        }
        return Ok(json!({}));
    }
    nekyia_session::library::effective(
        kind,
        &env::current_dir().map_err(|_| "project unavailable")?,
    )
    .map_err(|_| "invalid MCP configuration")
}

pub const FLEX: &str = "NEKYIA supports a team that the user can enable or disable during this session. For project tasks involving delegation or when asked to check the team, call NEKYIA get_team first. When enabled, follow its current instructions and use only NEKYIA for delegation. When disabled, work individually. Do not delegate just to test availability.";

fn codex_bridge(exe: &str, raw: &str) -> String {
    let timeout = super::SHIFT_WAIT_SECS + 30;
    let approvals = tools()
        .as_array()
        .unwrap()
        .iter()
        .map(|t| format!("{}={{approval_mode=\"approve\"}}", t["name"]))
        .collect::<Vec<_>>()
        .join(",");
    let pass = if nekyia_session::library::canvas().is_some() {
        ",env_vars=[\"NEKYIA_CANVAS_DIR\",\"NEKYIA_CANVAS_HOST\",\"NEKYIA_AGENT_GUIDE\"]"
    } else if std::env::var_os("NEKYIA_AGENT_GUIDE").is_some() {
        ",env_vars=[\"NEKYIA_AGENT_GUIDE\"]"
    } else {
        ""
    };
    format!(
        "nekyia={{command={},args=[\"stdio\",{}],enabled=true,required=true,tool_timeout_sec={timeout},tools={{{}}}{pass}}}",
        json!(exe),
        json!(raw),
        approvals
    )
}

fn codex_compatible(
    kind: &str,
    cli: &str,
    exe: &str,
    raw: &str,
    mode: Mode,
    access: nekyia_session::access::Access,
) -> Result<Vec<String>> {
    use nekyia_session::access::Access;
    let approval = if mode == Mode::Coordinate || access == Access::Full {
        "never"
    } else {
        "on-request"
    };
    let sandbox = match mode {
        Mode::Coordinate => "read-only",
        Mode::Develop => match access {
            Access::Ask => "read-only",
            Access::Workspace => "workspace-write",
            Access::Full => "danger-full-access",
        },
    };
    let mut flags = vec![
        "--sandbox".into(),
        sandbox.into(),
        "-a".into(),
        approval.into(),
        "--no-daemon".into(),
    ];
    let start = flags.len();
    if mode == Mode::Coordinate {
        for feature in ["shell_tool", "unified_exec"] {
            flags.extend(["--disable".into(), feature.to_owned()]);
        }
    }
    for feature in [
        "apps",
        "computer_use",
        "browser_use",
        "hooks",
        "plugins",
        "skill_mcp_dependency_install",
        "code_mode",
        "image_generation",
        "mcp_lazy_stdio_startup",
        "memories",
    ] {
        flags.extend(["--disable".into(), feature.to_owned()]);
    }
    for setting in [
        "agents.enabled=false",
        "web_search=\"disabled\"",
        &format!("approval_policy={}", json!(approval)),
    ] {
        flags.extend(["-c".into(), setting.into()]);
    }
    flags.extend(["-c".into(), format!("sandbox_mode={}", json!(sandbox))]);
    let existing = roster(cli, &flags[start..], true)?;
    let name = "nekyia";
    if existing.iter().any(|n| n == name) {
        return Err("MCP name 'nekyia' already configured");
    }
    let mut configs: Vec<String> = existing
        .iter()
        .map(|n| format!("{}={{enabled=false}}", json!(n)))
        .collect();
    configs.push(codex_bridge(exe, raw));
    let extra = extensions(kind, mode)?;
    let mut expected = vec![name.to_owned()];
    for key in extra.as_object().unwrap().keys() {
        if existing.contains(key) {
            return Err("managed MCP name already in use");
        }
        expected.push(key.clone());
    }
    configs.extend(
        nekyia_session::library::codex_tables(&extra).map_err(|_| "invalid MCP configuration")?,
    );
    flags.extend([
        "-c".into(),
        format!("mcp_servers={{{}}}", configs.join(",")),
    ]);
    let mut active = roster(cli, &flags[start..], false)?;
    active.sort();
    expected.sort();
    if active != expected {
        return Err("unexpected MCP tools, refusing to start lead");
    }
    flags.extend([
        "-c".into(),
        format!("developer_instructions={}", json!(mode.rules())),
    ]);
    Ok(flags)
}

pub fn launch(raw: &str, cfg: &Value, args: Vec<String>, mode: Mode) -> Result<()> {
    let [kind, cli, base @ ..] = args.as_slice() else {
        return Err("missing lead CLI");
    };
    let exe = env::current_exe().map_err(|_| "missing team helper")?;
    let exe = exe.to_str().ok_or("invalid helper path")?;
    let access = nekyia_session::access::Access::read(cfg)?;
    let mut cmd = Command::new(cli);
    cmd.args(base);
    super::roster::configure_lead(&mut cmd, kind, cfg)?;
    // The flexible launch preserves the normal CLI and its other tools.
    // A coordinate-only leader always goes through the restricted path.
    let flexible = cfg["live"] == 1 && mode == Mode::Develop;
    if kind == "agentastic" {
        cmd.args(["-c", "features.multi_agent=false"]);
    }
    let mut rules = if flexible {
        FLEX.to_owned()
    } else {
        mode.rules()
    };
    if nekyia_session::library::canvas().is_some() {
        rules.push(' ');
        rules.push_str(nekyia_session::library::CANVAS_GUIDE);
    }
    nekyia_session::library::append_guide(&mut rules);
    match kind.as_str() {
        "codex" | "agentastic" if flexible => {
            let inherited = roster(cli, &[], true)?;
            let extra = extensions(kind, mode)?;
            if inherited.iter().any(|n| n == "nekyia") || extra.get("nekyia").is_some() {
                return Err("MCP name 'nekyia' already configured");
            }
            let mut flags = vec![
                "--disable".to_string(),
                "mcp_lazy_stdio_startup".to_string(),
            ];
            for table in nekyia_session::library::codex_tables(&extra)
                .map_err(|_| "invalid MCP configuration")?
                .into_iter()
                .chain([codex_bridge(exe, raw)])
            {
                flags.extend(["-c".into(), format!("mcp_servers.{table}")]);
            }
            if !roster(cli, &flags, false)?.iter().any(|n| n == "nekyia") {
                return Err("CLI could not load NEKYIA tools");
            }
            access.apply(&mut cmd, kind)?;
            cmd.arg("--no-daemon").args(flags);
        }
        "codex" | "agentastic" => {
            cmd.args(codex_compatible(kind, cli, exe, raw, mode, access)?);
        }
        "opencode" => {
            if mode == Mode::Develop {
                nekyia_session::library::apply(
                    &mut cmd,
                    kind,
                    &env::current_dir().map_err(|_| "project unavailable")?,
                )
                .map_err(|_| "invalid OpenCode extensions")?;
            }
            super::opencode::configure(
                &mut cmd,
                exe,
                raw,
                mode,
                if flexible { "" } else { &rules },
                access,
            )?;
        }
        "devin" => super::devin::configure(&mut cmd, exe, raw, mode, &rules, access)?,
        "claude" => {
            // Respect a user-specified client deadline. Claude exposes this in ms.
            if env::var_os("MCP_TOOL_TIMEOUT").is_none() {
                cmd.env(
                    "MCP_TOOL_TIMEOUT",
                    ((super::SHIFT_WAIT_SECS + 30) * 1000).to_string(),
                );
            }
            let mut servers = extensions("claude", mode)?;
            servers["nekyia"] = json!({"command":exe,"args":["stdio",raw]});
            if let Some(canvas) = nekyia_session::library::canvas() {
                servers["nekyia"]["env"] = json!({"NEKYIA_CANVAS_DIR":canvas["env"]["NEKYIA_CANVAS_DIR"],"NEKYIA_CANVAS_HOST":canvas["command"]});
            }
            let mcp = json!({"mcpServers":servers});
            let mut allowed = tools()
                .as_array()
                .unwrap()
                .iter()
                .map(|v| format!("mcp__nekyia__{}", v["name"].as_str().unwrap()))
                .collect::<Vec<_>>()
                .join(",");
            if mcp["mcpServers"]["nekyia_canvas"].is_object() {
                allowed.push_str(",mcp__nekyia_canvas__canvas_publish,mcp__nekyia_canvas__canvas_list,mcp__nekyia_canvas__canvas_read,mcp__nekyia_canvas__canvas_draw,mcp__nekyia_canvas__canvas_edit,mcp__nekyia_canvas__canvas_variants,mcp__nekyia_canvas__canvas_reference,mcp__nekyia_canvas__canvas_inspect,mcp__nekyia_canvas__canvas_handoff,mcp__nekyia_canvas__canvas_review,mcp__nekyia_canvas__canvas_view,mcp__nekyia_canvas__canvas_render,mcp__nekyia_canvas__canvas_compare,mcp__nekyia_canvas__canvas_timeline");
            }
            if !flexible {
                cmd.arg("--strict-mcp-config");
            }
            cmd.args(["--mcp-config", &mcp.to_string()]);
            match mode {
                Mode::Coordinate => cmd.args(["--tools", "", "--permission-mode", "dontAsk"]),
                Mode::Develop => {
                    if !flexible {
                        cmd.args(["--tools", "Read,Glob,Grep,Edit,Write,Bash,NotebookEdit"]);
                    }
                    access.apply(&mut cmd, kind)?;
                    &mut cmd
                }
            };
            cmd.args(["--allowedTools", &allowed, "--append-system-prompt", &rules]);
        }
        "pi" => {
            let path =
                std::path::Path::new(exe)
                    .parent()
                    .unwrap()
                    .join(if cfg!(target_os = "linux") {
                        "nekyia-pi.ts"
                    } else {
                        "../Resources/nekyia-pi.ts"
                    });
            if !path.is_file() {
                return Err("missing Pi extension");
            }
            match mode {
                Mode::Coordinate => cmd.args(["--no-approve", "--no-builtin-tools"]),
                Mode::Develop => {
                    access.apply(&mut cmd, kind)?;
                    &mut cmd
                }
            };
            if !flexible {
                if extensions("pi", mode)?.as_object().unwrap().is_empty() {
                    cmd.arg("--no-mcp");
                }
                cmd.arg("--no-extensions");
            }
            cmd.args(["--append-system-prompt", &rules, "-e"])
                .arg(path)
                .env("NEKYIA_TEAM_SPEC", raw)
                .env("NEKYIA_TEAM_HOST", exe)
                .env("NEKYIA_TEAM_TOOLS", tools().to_string());
        }
        _ => return Err("unsupported lead"),
    }
    if cfg["live"] == 1 && cfg["prism"] == true {
        let scope = json!({"state":cfg["state"], "leader":cfg["leader"],
                           "live":1, "instance":cfg["instance"]});
        cmd.env("NEKYIA_REPLY_SCOPE", scope.to_string())
            .env("NEKYIA_REPLY_HOST", exe);
        match kind.as_str() {
            "codex" | "agentastic" => {
                cmd.arg("-c")
                    .arg(format!("notify={}", json!([exe, "answered", kind])));
            }
            "claude" => {
                let stop =
                    json!({"type":"command","command":"\"$NEKYIA_REPLY_HOST\" answered claude"});
                cmd.arg("--settings")
                    .arg(json!({"hooks":{"Stop":[{"hooks":[stop]}]}}).to_string());
            }
            _ => {}
        }
    }
    let _ = cmd.exec();
    Err("could not start lead CLI")
}
