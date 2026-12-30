//! Launch policy travels with a new session and its worker roster. Never attach
//! new permissions to an already-running CLI.
use serde_json::Value;
use std::process::Command;

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum Access {
    Ask,
    Workspace,
    Full,
}

pub const PARTICLE: &str = "agentastic:particle";

impl Access {
    pub fn read(cfg: &Value) -> Result<Self, &'static str> {
        match cfg.get("agentAccess") {
            None => Ok(Self::Full), // pre-Alpha team spec
            Some(v) if v == "ask" => Ok(Self::Ask),
            Some(v) if v == "workspace" => Ok(Self::Workspace),
            Some(v) if v == "full" => Ok(Self::Full),
            _ => Err("invalid agent access mode"),
        }
    }
    pub fn apply(self, cmd: &mut Command, kind: &str) -> Result<(), &'static str> {
        let flags: &[&str] = match (kind, self) {
            ("codex" | "agentastic", Self::Full) => &["--dangerously-bypass-approvals-and-sandbox"],
            ("codex" | "agentastic", Self::Ask) => {
                &["--sandbox", "read-only", "--ask-for-approval", "on-request"]
            }
            ("codex" | "agentastic", Self::Workspace) => &[
                "--sandbox",
                "workspace-write",
                "--ask-for-approval",
                "on-request",
            ],
            ("claude", Self::Full) | ("agy", Self::Full) => &["--dangerously-skip-permissions"],
            ("claude", _) => &["--permission-mode", "default"],
            ("pi", Self::Full) => {
                cmd.env_remove("NEKYIA_PI_CONFIRM");
                &["--approve"]
            }
            ("pi", _) => {
                cmd.env("NEKYIA_PI_CONFIRM", "1");
                &["--no-approve"]
            }
            ("daimon", Self::Full) => &["--access", "full"],
            ("daimon", _) => &["--access", "read"],
            ("cursor", Self::Full) => &["--force", "--trust"],
            // Keep the PTY, environment and report socket private to this worker.
            ("devin", Self::Full) => &[
                "--process-model",
                "in-process",
                "--permission-mode",
                "smart",
            ],
            ("devin", _) => &[
                "--process-model",
                "in-process",
                "--permission-mode",
                "normal",
            ],
            ("opencode", Self::Full) => &["--auto"],
            ("agy" | "cursor" | "opencode", _) => &[],
            _ => return Err("unknown agent"),
        };
        cmd.args(flags);
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;
    #[test]
    fn policy_selects_limits_and_preserves_old_jobs() {
        assert_eq!(Access::read(&json!({})), Ok(Access::Full));
        assert!(Access::read(&json!({"agentAccess":"typo"})).is_err());
        for mode in [Access::Ask, Access::Workspace] {
            for name in [
                "codex",
                "pi",
                "opencode",
                "claude",
                "cursor",
                "agy",
                "devin",
                "agentastic",
            ] {
                let mut cmd = Command::new("fixture");
                mode.apply(&mut cmd, name).unwrap();
                let args: Vec<_> = cmd.get_args().map(|s| s.to_str().unwrap()).collect();
                assert!(!args.iter().any(|a| a.contains("dangerously")
                    || matches!(*a, "--trust" | "--force" | "--auto" | "--approve")));
                if name == "codex" {
                    assert!(args.contains(&"on-request"));
                    assert!(args.contains(&if mode == Access::Ask {
                        "read-only"
                    } else {
                        "workspace-write"
                    }));
                }
            }
        }
    }
}
