// OpenCode v2 only. Everything here is a process-local config overlay: the
// user's OpenCode files and settings are never read or written.
use super::{Mode, Result, Value, json};
use nekyia_session::access::Access;
use std::process::Command;

const CONFIG: &str = "OPENCODE_CONFIG_CONTENT";
const BRIDGE: &str = "nekyia";
const AGENT: &str = "nekyia";
const TIMEOUT_MS: u64 = (super::SHIFT_WAIT_SECS + 30) * 1000;

fn overlay(cmd: &Command) -> Result<Value> {
    let raw = cmd
        .get_envs()
        .find(|(key, _)| *key == CONFIG)
        .and_then(|(_, value)| value)
        .and_then(|value| value.to_str())
        .map(str::to_owned)
        .or_else(|| std::env::var(CONFIG).ok());
    let Some(raw) = raw.filter(|raw| !raw.trim().is_empty()) else {
        return Ok(json!({}));
    };
    let config: Value =
        serde_json::from_str(&raw).map_err(|_| "invalid OpenCode configuration overlay")?;
    config
        .is_object()
        .then_some(config)
        .ok_or("invalid OpenCode configuration overlay")
}

fn coordinate_permission() -> Value {
    // OpenCode maps an MCP tool to `<server>_<tool>` (for example
    // nekyia_team_channel). Deny every other tool, including inherited MCPs.
    let mut permissions = json!({"*":"deny"});
    for tool in super::tools().as_array().unwrap() {
        let name = tool["name"].as_str().unwrap();
        permissions[format!("nekyia_{name}")] = json!("allow");
    }
    permissions
}

fn configure_agent(config: &mut Value, rules: &str, coordinate: bool) -> Result<()> {
    if rules.trim().is_empty() && !coordinate {
        return Ok(());
    }
    if config
        .get("default_agent")
        .is_some_and(|value| !value.is_null() && value != AGENT)
    {
        return Err("conflicting OpenCode default agent");
    }
    match config.get_mut("agent") {
        None => config["agent"] = json!({}),
        Some(Value::Object(_)) => {}
        Some(_) => return Err("invalid OpenCode agent configuration"),
    }
    if config["agent"]
        .get(AGENT)
        .is_some_and(|value| !value.is_null())
    {
        return Err("conflicting OpenCode agent 'nekyia'");
    }
    let mut agent = json!({"mode":"primary"});
    if !rules.trim().is_empty() {
        agent["prompt"] = json!(rules);
    }
    if coordinate {
        agent["permission"] = coordinate_permission();
    }
    config["agent"][AGENT] = agent;
    config["default_agent"] = json!(AGENT);
    Ok(())
}

fn inject_bridge(config: &mut Value, exe: &str, raw: &str) -> Result<()> {
    match config.get_mut("mcp") {
        None => config["mcp"] = json!({}),
        Some(Value::Object(_)) => {}
        Some(_) => return Err("invalid OpenCode MCP configuration"),
    }
    let mcp = config["mcp"]
        .as_object()
        .ok_or("invalid OpenCode MCP configuration")?;
    if mcp.get(BRIDGE).is_some_and(|value| !value.is_null())
        || mcp
            .get("servers")
            .and_then(Value::as_object)
            .is_some_and(|servers| servers.get(BRIDGE).is_some_and(|value| !value.is_null()))
    {
        return Err("MCP name 'nekyia' already configured");
    }
    config["mcp"][BRIDGE] = json!({
        "type":"local",
        "command":[exe,"stdio",raw],
        "enabled":true,
        "timeout":TIMEOUT_MS
    });
    Ok(())
}

/// Configure an OpenCode v2 process to expose the NEKYIA team bridge.
///
/// The existing `OPENCODE_CONFIG_CONTENT` overlay is preserved, so a model
/// selected by `roster::apply` and MCP entries from `library::apply` survive.
/// Coordinate Only is enforced with explicit deny permissions; it never relies
/// on the CLI's auto-approval flag.
pub fn configure(
    cmd: &mut Command,
    exe: &str,
    raw: &str,
    mode: Mode,
    rules: &str,
    access: Access,
) -> Result<()> {
    if mode == Mode::Coordinate && cmd.get_args().any(|arg| arg == "--auto") {
        return Err("OpenCode auto mode cannot enforce Coordinate Only");
    }
    let mut config = overlay(cmd)?;
    inject_bridge(&mut config, exe, raw)?;
    configure_agent(&mut config, rules, mode == Mode::Coordinate)?;
    match mode {
        Mode::Coordinate => config["permission"] = coordinate_permission(),
        Mode::Develop => {
            if !cmd.get_args().any(|arg| arg == "--auto") {
                access.apply(cmd, "opencode")?;
            }
        }
    }
    cmd.env(CONFIG, config.to_string());
    if !cmd.get_args().any(|arg| arg == "--standalone") {
        cmd.arg("--standalone");
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::process::Command;

    fn config(cmd: &Command) -> Value {
        let raw = cmd
            .get_envs()
            .find(|(key, _)| *key == CONFIG)
            .and_then(|(_, value)| value)
            .and_then(|value| value.to_str())
            .expect("config overlay");
        serde_json::from_str(raw).expect("JSON overlay")
    }

    fn args(cmd: &Command) -> Vec<String> {
        cmd.get_args()
            .map(|arg| arg.to_str().expect("UTF-8 argument").to_owned())
            .collect()
    }

    fn base() -> Command {
        let mut cmd = Command::new("opencode");
        cmd.env(CONFIG, "{}");
        cmd
    }

    #[test]
    fn injects_bridge_and_preserves_model_and_extensions() {
        let mut cmd = base();
        cmd.env(
            CONFIG,
            json!({
                "model":"provider/model#high",
                "instructions":["/tmp/guide/SKILL.md"],
                "mcp":{"nekyia_canvas":{
                    "type":"local","command":["/bin/echo","stdio"],"enabled":true
                }}
            })
            .to_string(),
        );
        configure(
            &mut cmd,
            "/app/nekyia-team",
            r#"{"root":"/project"}"#,
            Mode::Develop,
            "",
            Access::Workspace,
        )
        .unwrap();
        let config = config(&cmd);
        assert_eq!(config["model"], "provider/model#high");
        assert_eq!(config["instructions"], json!(["/tmp/guide/SKILL.md"]));
        assert_eq!(
            config["mcp"]["nekyia_canvas"]["command"],
            json!(["/bin/echo", "stdio"])
        );
        assert_eq!(
            config["mcp"]["nekyia"],
            json!({
                "type":"local",
                "command":["/app/nekyia-team","stdio",r#"{"root":"/project"}"#],
                "enabled":true,
                "timeout":28830000
            })
        );
        let argv = args(&cmd);
        assert_eq!(argv.iter().filter(|arg| *arg == "--standalone").count(), 1);
        assert!(!argv.iter().any(|arg| arg == "--auto"));
    }

    #[test]
    fn develop_full_uses_auto_and_does_not_duplicate_flags() {
        let mut cmd = base();
        cmd.arg("--standalone");
        configure(
            &mut cmd,
            "/app/nekyia-team",
            "{}",
            Mode::Develop,
            "",
            Access::Full,
        )
        .unwrap();
        let argv = args(&cmd);
        assert_eq!(argv.iter().filter(|arg| *arg == "--standalone").count(), 1);
        assert_eq!(argv.iter().filter(|arg| *arg == "--auto").count(), 1);
    }

    #[test]
    fn coordinate_only_denies_everything_but_nekyia_tools() {
        let mut cmd = base();
        configure(
            &mut cmd,
            "/app/nekyia-team",
            "{}",
            Mode::Coordinate,
            "coordinate rules",
            Access::Full,
        )
        .unwrap();
        let config = config(&cmd);
        assert_eq!(config["permission"]["*"], "deny");
        assert_eq!(config["permission"]["nekyia_get_team"], "allow");
        assert_eq!(config["permission"]["nekyia_spawn_agent"], "allow");
        assert!(config["permission"].get("nekyia_*").is_none());
        assert_eq!(config["default_agent"], "nekyia");
        assert_eq!(config["agent"]["nekyia"]["prompt"], "coordinate rules");
        assert_eq!(
            config["agent"]["nekyia"]["permission"],
            config["permission"]
        );
        assert!(!args(&cmd).iter().any(|arg| arg == "--auto"));
    }

    #[test]
    fn coordinate_only_rejects_auto_mode() {
        let mut cmd = base();
        cmd.arg("--auto");
        assert_eq!(
            configure(
                &mut cmd,
                "/app/nekyia-team",
                "{}",
                Mode::Coordinate,
                "",
                Access::Full,
            ),
            Err("OpenCode auto mode cannot enforce Coordinate Only")
        );
    }

    #[test]
    fn rules_use_a_dedicated_primary_agent() {
        let mut cmd = base();
        configure(
            &mut cmd,
            "/app/nekyia-team",
            "{}",
            Mode::Develop,
            "develop rules",
            Access::Workspace,
        )
        .unwrap();
        let config = config(&cmd);
        assert_eq!(config["default_agent"], "nekyia");
        assert_eq!(config["agent"]["nekyia"]["mode"], "primary");
        assert_eq!(config["agent"]["nekyia"]["prompt"], "develop rules");
        assert!(config["agent"]["nekyia"].get("permission").is_none());
    }

    #[test]
    fn rejects_bad_overlays_and_bridge_conflicts() {
        for raw in [
            "not json",
            "[]",
            r#"{"mcp":[]}"#,
            r#"{"mcp":{"nekyia":{}}}"#,
        ] {
            let mut cmd = base();
            cmd.env(CONFIG, raw);
            assert!(
                configure(
                    &mut cmd,
                    "/app/nekyia-team",
                    "{}",
                    Mode::Develop,
                    "",
                    Access::Workspace,
                )
                .is_err(),
                "{raw}"
            );
        }
        let mut cmd = base();
        cmd.env(
            CONFIG,
            json!({"mcp":{"servers":{"nekyia":{"type":"local","command":["x"]}}}}).to_string(),
        );
        assert!(
            configure(
                &mut cmd,
                "/app/nekyia-team",
                "{}",
                Mode::Develop,
                "",
                Access::Workspace,
            )
            .is_err()
        );
    }

    #[test]
    fn empty_rules_preserve_existing_agent_configuration() {
        let mut cmd = base();
        cmd.env(
            CONFIG,
            json!({"agent":{"build":{"prompt":"existing"}},"default_agent":"build"}).to_string(),
        );
        configure(
            &mut cmd,
            "/app/nekyia-team",
            "{}",
            Mode::Develop,
            "   ",
            Access::Workspace,
        )
        .unwrap();
        let config = config(&cmd);
        assert_eq!(config["agent"]["build"]["prompt"], "existing");
        assert_eq!(config["default_agent"], "build");
    }
}
