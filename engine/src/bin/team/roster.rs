// The owner selects models, flags and quotas. An MCP caller can only name
// one of the resulting profiles. Count running turns even after a lead restart.
use super::{Result, Value, json};
use nekyia_session::access::PARTICLE;
use std::process::Command;

const MAX: usize = 20;

pub struct Roster {
    pub slots: Vec<Slot>,
    pub limit: usize,
}

pub struct Slot {
    pub id: String,
    pub kind: String,
    pub model: Option<String>,
    pub effort: Option<String>,
    pub quantity: usize,
}

fn option<'a>(options: &'a Value, key: &str) -> Result<Option<&'a str>> {
    options
        .get(key)
        .map(|v| v.as_str().ok_or("invalid model settings"))
        .transpose()
}

fn validate(kind: &str, model: Option<&str>, effort: Option<&str>) -> Result<()> {
    if let Some(id) = model
        && (id.is_empty()
            || id.len() > 160
            || id.starts_with(['-', '/'])
            || !id
                .bytes()
                .all(|c| c.is_ascii_alphanumeric() || b"._:/+-@[]".contains(&c)))
    {
        return Err("invalid model ID");
    }
    if let Some(level) = effort {
        let supported = match kind {
            "codex" => &[
                "none",
                "minimal",
                "low",
                "medium",
                "high",
                "xhigh",
                "max",
                "ultra",
                "persistent",
            ][..],
            "agentastic" if matches!(model, None | Some(PARTICLE | "agentastic:code-free")) => {
                &["none", "low", "high", "max"]
            }
            "agentastic" => &[
                "none", "minimal", "low", "medium", "high", "xhigh", "max", "pro",
            ],
            "pi" => &["off", "minimal", "low", "medium", "high", "xhigh", "max"],
            "daimon" => &["low", "medium", "high", "xhigh", "max", "persistent"],
            "agy" => &["none", "low", "medium", "high", "xhigh", "max"],
            "claude" => &["low", "medium", "high", "xhigh", "max"],
            "cursor" if model.is_some_and(|id| !id.contains(['[', ']'])) => {
                &["low", "medium", "high"]
            }
            "opencode" if model.is_some() => {
                &["none", "minimal", "low", "medium", "high", "xhigh", "max"]
            }
            _ => &[],
        };
        if !supported.contains(&level) {
            return Err("unsupported reasoning effort");
        }
    }
    Ok(())
}

pub fn apply(
    cmd: &mut Command,
    kind: &str,
    model: Option<&str>,
    effort: Option<&str>,
) -> Result<()> {
    validate(kind, model, effort)?;
    // A profile without model settings must never silently enter Auto.
    let (model, effort) = if kind == "agentastic" && model.is_none() {
        (Some(PARTICLE), Some(effort.unwrap_or("max")))
    } else {
        (model, effort)
    };
    if let Some(id) = model {
        // The Cursor CLI accepts reasoning as a parameter of a specific
        // model. Never pass an effort flag understood by a different CLI.
        if kind == "cursor"
            && let Some(level) = effort
        {
            cmd.arg("--model").arg(format!("{id}[effort={level}]"));
            return Ok(());
        }
        if kind == "opencode" {
            // The full OpenCode v2 TUI has no --model flag. Supply a
            // process-local overlay to its own standalone server.
            let mut config = match std::env::var("OPENCODE_CONFIG_CONTENT") {
                Ok(raw) if !raw.trim().is_empty() => serde_json::from_str::<Value>(&raw)
                    .map_err(|_| "invalid OpenCode configuration overlay")?,
                _ => serde_json::json!({}),
            };
            if !config.is_object() {
                return Err("invalid OpenCode configuration overlay");
            }
            config["model"] = Value::String(
                effort.map_or_else(|| id.to_owned(), |level| format!("{id}#{level}")),
            );
            cmd.env("OPENCODE_CONFIG_CONTENT", config.to_string());
            return Ok(());
        }
        cmd.args(["--model", id]);
    }
    if let Some(level) = effort {
        match kind {
            "codex" | "agentastic" => cmd.arg("-c").arg(format!("model_reasoning_effort={level}")),
            "pi" => cmd.args(["--thinking", level]),
            "claude" | "agy" | "daimon" => cmd.args(["--effort", level]),
            _ => return Err("unsupported reasoning effort"),
        };
    }
    Ok(())
}

pub fn configure_lead(cmd: &mut Command, kind: &str, cfg: &Value) -> Result<()> {
    let lead = &cfg["roster"]["lead"];
    apply(cmd, kind, option(lead, "model")?, option(lead, "effort")?)
}

impl Slot {
    fn parse(kind: &str, options: &Value, quantity: usize) -> Result<Self> {
        if !(1..=MAX).contains(&quantity) || !options.is_object() {
            return Err("invalid worker row");
        }
        let model = option(options, "model")?;
        let effort = option(options, "effort")?;
        validate(kind, model, effort)?;
        // '#' is not permitted in a model ID. Reordering rows and resizing
        // the pool never changes a profile's identity.
        let mut id = kind.to_owned();
        if let Some(m) = model {
            id.push(':');
            id.push_str(m);
        }
        if let Some(e) = effort {
            id.push('#');
            id.push_str(e);
        }
        Ok(Self {
            id,
            kind: kind.to_owned(),
            model: model.map(str::to_owned),
            effort: effort.map(str::to_owned),
            quantity,
        })
    }
}

impl Roster {
    pub fn parse(cfg: &Value) -> Result<Self> {
        let profiles = cfg["profiles"].as_object().ok_or("missing profiles")?;
        let Some(roster) = cfg.get("roster") else {
            let slots = profiles
                .keys()
                .map(|k| Slot::parse(k, &json!({}), 4))
                .collect::<Result<_>>()?;
            return Ok(Self { slots, limit: 4 });
        };
        let rows = roster["slots"].as_array().ok_or("missing worker rows")?;
        if !(1..=MAX).contains(&rows.len()) || !roster["lead"].is_object() {
            return Err("invalid roster");
        }
        let mut slots = Vec::<Slot>::new();
        let mut total = 0;
        for row in rows {
            let kind = row["kind"]
                .as_str()
                .filter(|k| profiles.contains_key(*k))
                .ok_or("unknown harness")?;
            let n = row["quantity"].as_u64().ok_or("missing worker quantity")?;
            let slot = Slot::parse(kind, &row["options"], n as usize)?;
            if slots.iter().any(|s| s.id == slot.id) {
                return Err("duplicate worker row");
            }
            total += slot.quantity;
            slots.push(slot);
        }
        let limit = match roster.get("sharedLimit") {
            Some(v) if v == 4 => total.min(4),
            None if total <= MAX => total,
            _ => return Err("invalid worker limit"),
        };
        Ok(Self { slots, limit })
    }

    pub fn resolve(&self, profile: &str, follow: bool) -> Result<&Slot> {
        if let Some(found) = self.slots.iter().find(|s| s.id == profile) {
            return Ok(found);
        }
        // Compatibility with a leader which only knows the harness name.
        // A follow-up must never move to a different model or effort.
        if !follow {
            let mut matches = self.slots.iter().filter(|s| s.kind == profile);
            if let (Some(found), None) = (matches.next(), matches.next()) {
                return Ok(found);
            }
        }
        Err("profile unavailable or ambiguous; use an exact profile from get_team")
    }
}
