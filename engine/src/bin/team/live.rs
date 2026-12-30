//! The CLI owns its credentials, permissions and model for its entire life.
//! The user can change only the worker pool of that exact launch. A live
//! bridge holds a lease; the short edit lock serializes changes with spawns.
//! No polling, PTY input, project files or global CLI settings are involved.
use super::{Mode, Result, Value, handoff, jobs, json, roster, spec};
use std::{
    fs::{self, File, OpenOptions, TryLockError},
    io::{Read, Write},
    os::unix::fs::{MetadataExt, OpenOptionsExt},
    path::PathBuf,
};

const INVALID: &str = "invalid live team state";
const LIMIT: u64 = 128 * 1024;

struct Files {
    dir: PathBuf,
    owner: String,
}

impl Files {
    fn new(cfg: &Value) -> Result<Self> {
        if cfg["live"] != 1 {
            return Err(INVALID);
        }
        Self::for_owner(cfg)
    }
    fn for_owner(cfg: &Value) -> Result<Self> {
        let dir = PathBuf::from(cfg["state"].as_str().ok_or(INVALID)?);
        let owner = handoff::leader(cfg["leader"].as_str().ok_or(INVALID)?)?.to_ascii_lowercase();
        let meta = dir.symlink_metadata().map_err(|_| INVALID)?;
        if !dir.is_absolute()
            || !meta.is_dir()
            || meta.uid() != unsafe { libc::geteuid() }
            || meta.mode() & 0o077 != 0
        {
            return Err(INVALID);
        }
        Ok(Self { dir, owner })
    }

    fn open(&self, name: &str, lock: bool) -> Result<File> {
        let f = OpenOptions::new()
            .read(true)
            .write(lock)
            .create(lock)
            .mode(0o600)
            .custom_flags(libc::O_NOFOLLOW | libc::O_NONBLOCK)
            .open(self.dir.join(format!(".{name}-{}", self.owner)))
            .map_err(|_| INVALID)?;
        let m = f.metadata().map_err(|_| INVALID)?;
        if !m.is_file()
            || m.nlink() != 1
            || m.mode() & 0o077 != 0
            || m.uid() != unsafe { libc::geteuid() }
        {
            return Err(INVALID);
        }
        Ok(f)
    }

    fn lease(&self) -> Result<File> {
        let lease = self.open("bridge", true)?;
        lease
            .try_lock()
            .map_err(|_| "another bridge is already connected")?;
        Ok(lease)
    }

    fn edit(&self) -> Result<File> {
        let guard = self.open("edit", true)?;
        guard.lock().map_err(|_| INVALID)?;
        Ok(guard)
    }

    fn read(&self) -> Result<Value> {
        let file = self.open("pool", false)?;
        let mut text = String::new();
        file.take(LIMIT + 1)
            .read_to_string(&mut text)
            .map_err(|_| INVALID)?;
        if text.len() as u64 > LIMIT {
            return Err(INVALID);
        }
        let cfg = spec(&text)?;
        if !cfg["instance"].as_str().is_some_and(jobs::safe_id) {
            return Err(INVALID);
        }
        Ok(cfg)
    }

    fn save(&self, cfg: &Value) -> Result<()> {
        let bytes = serde_json::to_vec(cfg).map_err(|_| INVALID)?;
        if bytes.len() as u64 > LIMIT {
            return Err(INVALID);
        }
        self.write("pool", &bytes)
    }

    fn write(&self, name: &str, bytes: &[u8]) -> Result<()> {
        let temp = self.dir.join(format!(".write-{}", jobs::unique()?));
        let mut output = OpenOptions::new()
            .create_new(true)
            .write(true)
            .mode(0o600)
            .open(&temp)
            .map_err(|_| INVALID)?;
        if output
            .write_all(bytes)
            .and_then(|_| fs::rename(&temp, self.dir.join(format!(".{name}-{}", self.owner))))
            .is_err()
        {
            let _ = fs::remove_file(temp);
            return Err(INVALID);
        }
        Ok(())
    }
}

// Only the current, enabled leader can publish a receipt. Check this when
// the turn finishes because enable/disable does not relaunch the agent.
fn receipt(scope: &Value, kind: &str, id: &str) -> Result<()> {
    let files = Files::new(scope)?;
    let _edit = files.edit()?;
    let current = files.read()?;
    if current["prism"] != true
        || current["standby"] == true
        || current["instance"] != scope["instance"]
        || current["harness"] != kind
        || !jobs::safe_id(id)
    {
        return Ok(());
    }
    files.write("reply", id.as_bytes())
}

fn final_text(event: &Value, kind: &str) -> bool {
    let message = match kind {
        "codex" | "agentastic" if event["type"] == "agent-turn-complete" => {
            &event["last-assistant-message"]
        }
        "claude" if event["hook_event_name"] == "Stop" => &event["last_assistant_message"],
        _ => return false,
    };
    message.as_str().is_some_and(|s| !s.trim().is_empty())
}

pub fn answered(mut args: impl Iterator<Item = String>) -> Result<()> {
    let scope: Value =
        serde_json::from_str(&std::env::var("NEKYIA_REPLY_SCOPE").map_err(|_| INVALID)?)
            .map_err(|_| INVALID)?;
    let kind = args.next().ok_or(INVALID)?;
    if kind == "pi" {
        // The per-terminal Pi extension has already filtered agent_end.
        return receipt(&scope, &kind, &jobs::unique()?);
    }
    let event: Value = match kind.as_str() {
        "codex" | "agentastic" => serde_json::from_str(&args.next().ok_or(INVALID)?),
        "claude" => serde_json::from_reader(std::io::stdin().take(4 * 1024 * 1024)),
        _ => return Err(INVALID),
    }
    .map_err(|_| INVALID)?;
    if !final_text(&event, &kind) {
        return Ok(());
    }
    // Repeated delivery of the same Codex turn must not ring twice.
    let mut token = event["turn-id"].as_str().unwrap_or("").replace('-', "");
    if token.len() == 32 && token.bytes().all(|c| c.is_ascii_hexdigit()) {
        token.drain(..8);
    } else if !jobs::safe_id(&token) {
        token = jobs::unique()?;
    }
    receipt(&scope, &kind, &token)
}

fn effective_lead(cfg: &Value) -> Value {
    let mut lead = cfg["roster"]["lead"].clone();
    // Keep Particle's implicit launch and its explicit picker defaults identical.
    if cfg["harness"] == "agentastic" && lead.is_object() && lead.get("model").is_none() {
        lead["model"] = json!(nekyia_session::access::PARTICLE);
        if lead.get("effort").is_none() {
            lead["effort"] = json!("max");
        }
    }
    lead
}

fn compatible(current: &Value, next: &Value) -> bool {
    ["live", "root", "state", "leader", "mode", "harness"]
        .iter()
        .all(|key| current[*key] == next[*key])
        && effective_lead(current) == effective_lead(next)
}

pub fn prepare(cfg: &mut Value) -> Result<()> {
    let files = Files::new(cfg)?;
    let _edit = files.edit()?;
    let lease = files.open("bridge", true)?;
    lease
        .try_lock()
        .map_err(|_| "this terminal already has a team bridge")?;
    cfg["instance"] = json!(jobs::unique()?);
    files.save(cfg)
}

pub fn update(mut cfg: Value) -> Result<&'static str> {
    let files = Files::new(&cfg)?;
    let _edit = files.edit()?;
    let lease = match files.open("bridge", false) {
        Ok(file) => file,
        Err(_) if !files.dir.join(format!(".bridge-{}", files.owner)).exists() => {
            return Ok("offline");
        }
        Err(err) => return Err(err),
    };
    match lease.try_lock() {
        Ok(()) => return Ok("offline"),
        Err(TryLockError::WouldBlock) => (),
        Err(_) => return Err(INVALID),
    }
    let current = files.read()?;
    if !compatible(&current, &cfg) {
        return Ok("restart");
    }
    if cfg["standby"] == true
        && !handoff::inherited(&files.dir, cfg["leader"].as_str().ok_or(INVALID)?)?.is_empty()
    {
        return Ok("busy");
    }
    cfg["instance"] = current["instance"].clone();
    files.save(&cfg)?;
    Ok("applied")
}

// Keep the exact schema on disk only. Tool descriptions and desktop build
// numbers can change without affecting the input accepted by a running CLI.
fn schemas() -> Value {
    let mut map = serde_json::Map::new();
    for tool in super::tools().as_array().unwrap() {
        map.insert(
            tool["name"].as_str().unwrap().to_owned(),
            tool["inputSchema"].clone(),
        );
    }
    Value::Object(map)
}

const MAX_RECEIPT: u64 = 64 * 1024;

// A CLI may outlive many desktop builds. Advertise only the catalog served
// to this exact live launch. Old receipts and unlocked files prove nothing.
pub fn diagnose(request: &Value) -> Result<Value> {
    let leader = handoff::leader(request["request"]["leader"].as_str().ok_or(INVALID)?)?;
    let files = Files::new(&json!({"state":request["state"],"leader":leader,"live":1}))?;
    let mut info = json!({"expected":super::RELEASE,"status":"offline"});
    let lease = match files.open("bridge", false) {
        Ok(file) => file,
        Err(_) if !files.dir.join(format!(".bridge-{}", files.owner)).exists() => return Ok(info),
        Err(err) => return Err(err),
    };
    match lease.try_lock() {
        Ok(()) => return Ok(info),
        Err(TryLockError::WouldBlock) => (),
        Err(_) => return Err(INVALID),
    }
    let cfg = files.read()?;
    if cfg["root"] != request["root"]
        || cfg["state"] != request["state"]
        || !cfg["leader"]
            .as_str()
            .is_some_and(|id| id.eq_ignore_ascii_case(leader))
    {
        return Err(INVALID);
    }
    info["open"] =
        json!(handoff::inherited(&files.dir, cfg["leader"].as_str().ok_or(INVALID)?)?.len());
    info["status"] = json!("unverified");
    let Ok(file) = files.open("catalog", false) else {
        return Ok(info);
    };
    if file.metadata().map_err(|_| INVALID)?.len() > MAX_RECEIPT {
        return Ok(info);
    }
    let active: Value = serde_json::from_reader(file.take(MAX_RECEIPT + 1)).map_err(|_| INVALID)?;
    if active["instance"] != cfg["instance"] {
        return Ok(info);
    }
    let expected = super::catalog();
    let tools = active["tools"].as_array().ok_or(INVALID)?;
    let missing: Vec<_> = expected["tools"]
        .as_array()
        .unwrap()
        .iter()
        .filter(|name| !tools.contains(name))
        .collect();
    let supported = missing.is_empty()
        && tools.len() == expected["tools"].as_array().unwrap().len()
        && active["contract"] == expected["contract"]
        && active["version"]
            .as_str()
            .is_some_and(|s| !s.is_empty() && s.len() <= 64)
        && active["schemas"] == schemas();
    info["status"] = if cfg["standby"] == true {
        json!("standby")
    } else if supported && active["version"] == super::RELEASE {
        json!("current")
    } else if supported {
        json!("compatible")
    } else {
        json!("outdated")
    };
    info["missing"] = json!(missing);
    info["version"] = active["version"].clone();
    info["count"] = json!(tools.len());
    Ok(info)
}

fn disabled() -> Value {
    json!({"enabled":false,"profiles":[],"pool":[],"active":0,"limit":0,"jobs":[]})
}

// Decision waits release the roster lock. Reacquire it before a handoff.
pub(super) fn current_assignment(cfg: &Value) -> Result<Option<File>> {
    if cfg["live"] != 1 {
        return Ok(None);
    }
    let files = Files::new(cfg)?;
    let lock = files.edit()?;
    if cfg["standby"] == true || files.read()? != *cfg {
        return Err("team changed; resume the team");
    }
    Ok(Some(lock))
}

// A second static bridge would otherwise inherit the first bridge's workers
// and cancel them on EOF. Use the same owner lock before reading any jobs.
pub fn static_lease(cfg: &Value) -> Result<File> {
    Files::for_owner(cfg)?.lease()
}

pub struct Controller {
    files: Files,
    launch: Value,
    _lease: File,
}

impl Controller {
    pub fn open(launch: Value) -> Result<Self> {
        let files = Files::new(&launch)?;
        let _edit = files.edit()?;
        let lease = files.lease()?;
        let live = Self {
            files,
            launch,
            _lease: lease,
        };
        live.current()?;
        Ok(live)
    }

    pub fn record_catalog(&self) -> Result<()> {
        let mut catalog = super::catalog();
        catalog["instance"] = self.launch["instance"].clone();
        catalog["schemas"] = schemas();
        self.files.write(
            "catalog",
            &serde_json::to_vec(&catalog).map_err(|_| INVALID)?,
        )
    }

    fn current(&self) -> Result<Value> {
        let cfg = self.files.read()?;
        if !compatible(&self.launch, &cfg) || self.launch["instance"] != cfg["instance"] {
            return Err(INVALID);
        }
        Ok(cfg)
    }

    pub fn call(&self, team: &mut jobs::Team, request: &Value) -> Result<Value> {
        let name = request["params"]["name"]
            .as_str()
            .ok_or("missing tool name")?;
        // A long wait never blocks the settings panel.
        let _guard = matches!(
            name,
            "spawn_agent" | "send_message" | "reassign_agent" | "handoff_agent" | "run_plan"
        )
        .then(|| self.files.edit())
        .transpose()?;
        let cfg = self.current()?;
        if cfg["standby"] == true && !matches!(name, "team_channel" | "project_knowledge") {
            return if name == "get_team" {
                Ok(disabled())
            } else {
                Err("no team assigned to this terminal")
            };
        }
        team.reconfigure(cfg)?;
        let mut result = super::handle(team, request)?;
        if matches!(
            name,
            "read_terminal"
                | "wait_for_terminal"
                | "wait_for_events"
                | "wait_for_updates"
                | "sleep_until_update"
        ) {
            // Never hold the pool edit lock across a terminal wait.
            let next = self.current()?;
            if next["standby"] == true {
                return Err("no team assigned to this terminal");
            }
            team.reconfigure(next)?;
        }
        // The user may have changed the pool while this call waited for
        // workers. Return the new capacity alongside the completed jobs.
        let waited = name == "wait_for_team" && result.get("pool").is_some();
        if waited {
            let next = self.current()?;
            if next["standby"] == true {
                return Ok(disabled());
            }
            team.reconfigure(next)?;
            result = team.call("get_team", &json!({}))?;
        }
        if name == "get_team" || waited {
            result["enabled"] = json!(true);
            result["instructions"] = json!(Mode::from_config(&self.launch)?.rules());
        }
        Ok(result)
    }
}

pub fn roster_for(cfg: &Value) -> Result<roster::Roster> {
    if cfg["live"] == 1 {
        if !Mode::from_config(cfg)?.supported(cfg["harness"].as_str().ok_or(INVALID)?)
            || !cfg["roster"]["lead"].is_object()
        {
            return Err(INVALID);
        }
        if cfg["standby"] == true {
            if !nekyia_session::harness::standby(cfg["harness"].as_str().ok_or(INVALID)?)
                || cfg["mode"] != "develop"
                || cfg["profiles"] != json!({})
                || cfg["isolated"] != false
                || cfg["roster"]["lead"] != json!({})
                || cfg["roster"]["slots"] != json!([])
            {
                return Err(INVALID);
            }
            return Ok(roster::Roster {
                slots: vec![],
                limit: 0,
            });
        }
    }
    roster::Roster::parse(cfg)
}
