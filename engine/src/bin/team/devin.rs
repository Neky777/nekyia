//! Devin discovers MCP separately from --config, including project-local
//! servers. Limit the XDG overlay to one terminal and verify the merged view.
use super::{Mode, Result, handoff, jobs};
use nekyia_session::access::Access;
use serde_json::{Value, json};
use std::{
    fs::{self, DirBuilder, OpenOptions},
    io::Write,
    os::unix::fs::{DirBuilderExt, MetadataExt, OpenOptionsExt},
    path::Path,
    process::{Command, Stdio},
};

const COORDINATE_DENIED: &[&str] = &[
    "edit",
    "write",
    "notebook_edit",
    "apply_patch",
    "exec",
    "shell_command",
    "get_output",
    "kill_shell",
    "scripted_tools",
    "computer",
    "run_subagent",
    "read_subagent",
    "request_scope",
    "browser_tab",
    "browser_preview",
    "close_browser_preview",
    "add_workspace_directory",
];

const SCOPE: &str = "invalid private Devin configuration directory";
fn private(path: &Path) -> Result<()> {
    let meta = path.symlink_metadata().map_err(|_| SCOPE)?;
    if !meta.is_dir() || meta.mode() & 0o077 != 0 || meta.uid() != unsafe { libc::geteuid() } {
        return Err(SCOPE);
    }
    Ok(())
}

fn replace(dir: &Path, name: &str, bytes: &[u8]) -> Result<()> {
    let tmp = dir.join(format!(".write-{}", jobs::unique()?));
    let mut file = OpenOptions::new()
        .create_new(true)
        .write(true)
        .mode(0o600)
        .open(&tmp)
        .map_err(|_| SCOPE)?;
    file.write_all(bytes)
        .and_then(|_| fs::rename(&tmp, dir.join(name)))
        .map_err(|_| {
            let _ = fs::remove_file(&tmp);
            SCOPE
        })
}

fn verify(bytes: &[u8], exe: &str, raw: &str, mode: Mode) -> Result<()> {
    const ERROR: &str = "could not verify Devin MCP configuration";
    let list: Value = serde_json::from_slice(bytes).map_err(|_| ERROR)?;
    let mut found = false;
    for row in list.as_array().ok_or(ERROR)? {
        if row["enabled"] == false {
            continue;
        }
        if row["name"] == "nekyia" {
            if found
                || row["enabled"] != true
                || row["transport"] != "stdio"
                || row["command"] != exe
                || row["args"] != json!(["stdio", raw])
            {
                return Err(ERROR);
            }
            found = true;
        } else if mode == Mode::Coordinate {
            return Err("Devin has additional MCP servers in Coordinate Only");
        }
    }
    if !found {
        return Err(ERROR);
    }
    Ok(())
}

pub fn configure(
    cmd: &mut Command,
    exe: &str,
    raw: &str,
    mode: Mode,
    rules: &str,
    access: Access,
) -> Result<()> {
    let cfg: Value = serde_json::from_str(raw).map_err(|_| SCOPE)?;
    let state = Path::new(cfg["state"].as_str().ok_or(SCOPE)?);
    let owner = handoff::leader(cfg["leader"].as_str().ok_or(SCOPE)?)?;
    private(state)?;
    let xdg = state.join(format!(".devin-{}", owner.to_ascii_lowercase()));
    let dir = xdg.join("devin");
    for path in [&xdg, &dir] {
        if let Err(e) = DirBuilder::new().mode(0o700).create(path)
            && e.kind() != std::io::ErrorKind::AlreadyExists
        {
            return Err(SCOPE);
        }
        private(path)?;
    }
    let coordinate = mode == Mode::Coordinate;
    let mut settings = json!({"version":1,"process_model":"in-process",
        "permission_mode":if !coordinate && access==Access::Full {"smart"}else{"normal"}});
    if coordinate {
        settings["disabled_tools"] = json!(COORDINATE_DENIED);
        settings["permissions"] = json!({"allow":[],"ask":[],"deny":COORDINATE_DENIED});
        settings["subagents_enabled"] = json!(false);
    }
    let servers =
        json!({"mcpServers":{"nekyia":{"command":exe,"args":["stdio",raw],"transport":"stdio"}}});
    replace(&dir, "config.json", settings.to_string().as_bytes())?;
    replace(&dir, "mcp_config.json", servers.to_string().as_bytes())?;
    replace(&dir, "AGENTS.md", rules.as_bytes())?;
    let config = dir.join("config.json");
    let output = Command::new(cmd.get_program())
        .env("XDG_CONFIG_HOME", &xdg)
        .arg("--config")
        .arg(&config)
        .args(["--process-model", "in-process", "mcp", "list", "--json"])
        .stdin(Stdio::null())
        .output()
        .map_err(|_| "Devin MCP check failed")?;
    if !output.status.success() {
        return Err("Devin could not load NEKYIA tools");
    }
    verify(&output.stdout, exe, raw, mode)?;
    cmd.env("XDG_CONFIG_HOME", xdg).arg("--config").arg(config);
    if coordinate { Access::Ask } else { access }.apply(cmd, "devin")
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn merged_roster_must_prove_exact_bridge_and_no_coordinate_extras() {
        let expected = json!({"name":"nekyia","enabled":true,"transport":"stdio","command":"/fixture","args":["stdio","scope"]});
        let check =
            |rows: Value, mode| verify(rows.to_string().as_bytes(), "/fixture", "scope", mode);
        assert!(check(json!([expected]), Mode::Coordinate).is_ok());
        let extra = json!([expected,{"name":"project","enabled":true}]);
        assert!(check(extra.clone(), Mode::Coordinate).is_err());
        assert!(check(extra, Mode::Develop).is_ok());
        for bad in [
            json!([]),
            json!([expected, expected]),
            json!([{"name":"nekyia","enabled":false}]),
        ] {
            assert!(check(bad, Mode::Develop).is_err());
        }
        let mut spoof = expected;
        spoof["args"] = json!(["stdio", "other"]);
        assert!(check(json!([spoof]), Mode::Coordinate).is_err());
    }
}
