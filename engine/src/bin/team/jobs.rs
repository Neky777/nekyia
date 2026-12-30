use super::github;
use super::{Result, Value, handoff, json, roster, terminal};
use nekyia_session::worker_frame::FrameRequest;
use std::{
    collections::HashMap,
    env,
    fs::{self, File, OpenOptions},
    io::{self, BufRead, Read, Write},
    os::unix::{fs::OpenOptionsExt, process::CommandExt},
    path::{Path, PathBuf},
    process::{Child, Command, Stdio},
    thread,
    time::{Duration, Instant, SystemTime, UNIX_EPOCH},
};

#[path = "capacity.rs"]
mod capacity;
#[path = "continuation.rs"]
mod continuation;
#[path = "recovery.rs"]
mod recovery;
#[path = "scopes.rs"]
pub(super) mod scopes;
#[path = "signals.rs"]
mod signals;

const MAX_OPEN: usize = 40;
const MAX_EVENT_WORKERS: usize = 20;
pub(super) const MAX_REPORT: usize = 32 * 1024;
pub(super) const MAX_TASK: usize = 16 * 1024;

pub(super) fn unique() -> Result<String> {
    let mut bytes = [0u8; 12];
    File::open("/dev/urandom")
        .and_then(|mut f| f.read_exact(&mut bytes))
        .map_err(|_| "ID unavailable")?;
    Ok(bytes.iter().map(|b| format!("{b:02x}")).collect())
}
pub(super) fn safe_id(id: &str) -> bool {
    id.len() == 24 && id.bytes().all(|c| c.is_ascii_hexdigit())
}
pub(super) fn read(dir: &Path, id: &str) -> Result<Value> {
    if !safe_id(id) {
        return Err("invalid job ID");
    }
    let f = OpenOptions::new()
        .read(true)
        .custom_flags(libc::O_NOFOLLOW | libc::O_NONBLOCK)
        .open(dir.join(format!("{id}.json")))
        .map_err(|_| "unknown job")?;
    let status: Value =
        serde_json::from_reader(f.take(256 * 1024)).map_err(|_| "cannot load report")?;
    if status["id"] != id {
        return Err("job mismatch");
    }
    Ok(status)
}
pub(super) fn save(dir: &Path, record: &Value) -> Result<()> {
    let id = record["id"]
        .as_str()
        .filter(|s| safe_id(s))
        .ok_or("bad record")?;
    let tmp = dir.join(format!(".{id}-{}", unique()?));
    let mut f = OpenOptions::new()
        .create_new(true)
        .mode(0o600)
        .write(true)
        .open(&tmp)
        .map_err(|_| "cannot create report")?;
    let wrote =
        writeln!(f, "{record}").and_then(|_| fs::rename(&tmp, dir.join(format!("{id}.json"))));
    if wrote.is_err() {
        let _ = fs::remove_file(tmp);
    }
    wrote.map_err(|_| "cannot save report")
}

pub struct Team {
    cfg: Value,
    roster: roster::Roster,
    // Inherited guards no longer have a Child handle in this process.
    live: HashMap<String, (String, Option<Child>)>,
    // Only initial, automatically routed assignments. Never persist prompts.
    backups: HashMap<String, Value>,
    generation: Value,
    _ownership: Option<File>,
    updates: signals::Positions,
    pub(super) buffered_request: Option<bool>,
}
impl Team {
    pub fn new(cfg: Value, roster: roster::Roster) -> Result<Self> {
        let mut live = HashMap::new();
        let mut generation = Value::Null;
        let mut ownership = None;
        if let Some(owner) = cfg["leader"].as_str() {
            let dir = Path::new(cfg["state"].as_str().unwrap());
            let token = handoff::token(dir, owner)?;
            if !token.is_empty() {
                ownership = Some(handoff::claim(dir, owner)?);
            }
            generation = json!(token);
            recovery::reconcile(dir, owner)?;
            for id in handoff::inherited(dir, owner)? {
                let record = read(dir, &id)?;
                live.insert(id, (Self::slot_id(&record)?.to_owned(), None));
            }
        }
        Ok(Self {
            cfg,
            roster,
            live,
            generation,
            backups: HashMap::new(),
            _ownership: ownership,
            updates: signals::Positions::default(),
            buffered_request: None,
        })
    }
    pub fn reconfigure(&mut self, cfg: Value) -> Result<()> {
        if cfg != self.cfg {
            self.roster = roster::Roster::parse(&cfg)?;
            self.backups.clear();
            if self.cfg["leader"] != cfg["leader"] || self.cfg["state"] != cfg["state"] {
                self.updates = signals::Positions::default();
            }
            self.cfg = cfg;
        }
        Ok(())
    }
    fn slot_id(record: &Value) -> Result<&str> {
        record
            .get("slot")
            .unwrap_or(&record["profile"])
            .as_str()
            .ok_or("missing worker profile")
    }
    fn admit(&self, slot: &roster::Slot) -> Result<()> {
        let capacity = self.capacity();
        if capacity.active >= self.roster.limit {
            return Err("all parallel tasks are busy; wait for a report");
        }
        if capacity.used(&slot.id) >= slot.quantity {
            return Err("selected profile busy; wait for its report or select another profile");
        }
        Ok(())
    }
    // A hard cap bounds retained processes even if many sessions have drafts.
    // Release only a guarded idle terminal, oldest first. Never cancel for space.
    fn make_room(&mut self) -> Result<()> {
        if self.live.len() < MAX_OPEN {
            return Ok(());
        }
        let mut idle: Vec<_> = self
            .live
            .keys()
            .filter_map(|key| {
                let row = read(self.state(), key).ok()?;
                (row["status"] == "idle").then(|| {
                    (
                        row["started"].as_f64().unwrap_or_default() as u64,
                        key.clone(),
                    )
                })
            })
            .collect();
        idle.sort_unstable();
        for (_, key) in idle {
            if terminal::release(self.state(), &key).is_ok() {
                self.await_exit(&key);
                if self.live.len() < MAX_OPEN {
                    return Ok(());
                }
                break;
            }
        }
        Err("open terminal limit reached; review unsent drafts in Tasks before ending old sessions")
    }
    fn await_exit(&mut self, id: &str) {
        let until = Instant::now() + Duration::from_secs(3);
        while self.live.contains_key(id) && Instant::now() < until {
            thread::sleep(Duration::from_millis(25));
            self.reap();
        }
    }
    fn transferring(&self) -> bool {
        handoff::changed(self.state(), &self.cfg["leader"], &self.generation)
    }
    pub fn root(&self) -> &Path {
        Path::new(self.cfg["root"].as_str().unwrap())
    }
    fn state(&self) -> &Path {
        Path::new(self.cfg["state"].as_str().unwrap())
    }
    fn reap(&mut self) {
        let state = self.state().to_owned();
        self.live.retain(|id, (_, child)| {
            if match child {
                Some(child) => match child.try_wait() {
                    Ok(Some(_)) => false,
                    Ok(None) => true,
                    Err(_) => handoff::running(&state, id),
                },
                None => handoff::running(&state, id),
            } {
                return true;
            }
            recovery::ended(&state, id);
            let _ = fs::remove_file(handoff::lease(&state, id));
            false
        });
        self.backups.retain(|id, _| self.live.contains_key(id));
    }
    fn summary(&self, args: &Value) -> Result<Value> {
        let compact = args["compact"] == true;
        let mut rows: Vec<_> = if compact {
            // Compact reads never enumerate historical reports.
            self.live
                .keys()
                .map(|id| (true, SystemTime::UNIX_EPOCH, id.clone()))
                .collect()
        } else {
            fs::read_dir(self.state())
                .map_err(|_| "cannot list jobs")?
                .flatten()
                .filter_map(|e| {
                    let name = e.file_name().into_string().ok()?;
                    let id = name.strip_suffix(".json")?;
                    if !safe_id(id) {
                        return None;
                    }
                    Some((
                        self.live.contains_key(id),
                        e.metadata().ok()?.modified().ok()?,
                        id.to_owned(),
                    ))
                })
                .collect()
        };
        rows.sort_unstable_by(|a, b| b.cmp(a));
        let jobs: Vec<_> = rows
            .iter()
            .take(24.max(self.live.len()))
            .filter_map(|(_, _, id)| {
                let mut r = read(self.state(), id).ok()?;
                github::annotate(self.state(), &mut r);
                r["open"] = json!(self.live.contains_key(id));
                if r["status"] == "running" && self.live.contains_key(id) && r["terminalMonitoring"] != true {
                    let quiet=fs::metadata(self.state().join(format!("{id}.json"))).ok()
                        .and_then(|m|m.modified().ok()).and_then(|t|t.elapsed().ok()).map(|d|d.as_secs());
                    if quiet.is_some_and(|seconds|seconds>=300) {
                        r["notice"]=json!("No progress event for five minutes. Inspect the terminal before retrying.");
                        r["secondsSinceEvent"]=json!(quiet);
                    }
                }
                if r["status"] == "idle" && !self.live.contains_key(id) {
                    r["status"] = json!("done");
                }
                for key in [
                    "report", "steps", "preview", "thread", "usage", "leader", "samples", "evidence", "outcome",
                ] {
                    r.as_object_mut()?.remove(key);
                }
                if compact {
                    r.as_object_mut()?.retain(|k, _| matches!(k.as_str(),
                        "id" | "slot" | "status" | "blocker" | "terminalHint" | "hintAt" | "retryOf" | "replacement" | "paths" | "secondsSinceEvent" | "github"));
                }
                Some(r)
            })
            .collect();
        let profiles: Vec<_> = self.roster.slots.iter().map(|s| &s.id).collect();
        let capacity = self.capacity();
        let active = capacity.active;
        let pool = capacity.pool(&self.roster);
        let mut summary = json!({"profiles":profiles,"pool":pool,"isolated":self.cfg["isolated"],"mode":self.cfg["mode"].as_str().unwrap_or("coordinate"),
            "jobs":jobs,"active":active,"free":self.roster.limit.saturating_sub(active),"open":self.live.len(),"idle":self.live.len()-active,"limit":self.roster.limit});
        if args.get("workload").is_some() || args.get("candidates").is_some() {
            summary["recommendation"] = capacity.recommend(&self.roster, args)?;
        }
        Ok(summary)
    }
    // A checkpoint describes intent. Only the holder and supervisor know
    // whether a job survived a disconnect. Keep both facts visible.
    fn resume_team(&self) -> Result<Value> {
        let owner = handoff::leader(self.cfg["leader"].as_str().ok_or("leader required")?)?;
        let plan = nekyia_session::run_plan::dispatch(self.state(), &json!({"op":"resume"}))?;
        let mut ids = std::collections::BTreeSet::new();
        ids.extend(self.live.keys().map(String::as_str));
        if let Some(steps) = plan["steps"].as_array() {
            ids.extend(steps.iter().filter_map(|s| s["job"].as_str()));
        }
        let mut workers = Vec::new();
        for id in ids {
            let mut snapshot =
                json!({"id":id,"open":self.live.contains_key(id),"status":"unknown"});
            if let Ok(job) = read(self.state(), id)
                && job["leader"] == owner
            {
                if self.live.contains_key(id)
                    && job["status"] == "running"
                    && job["paths"].is_array()
                {
                    snapshot["paths"] = job["paths"].clone();
                }
                for key in ["status", "slot", "blocker", "terminalHint", "failure"] {
                    if let Some(v) = job[key].as_str().filter(|v| v.len() <= 128) {
                        snapshot[key] = json!(v);
                    }
                }
                if let Some(next) = job["replacement"].as_str().filter(|s| safe_id(s))
                    && read(self.state(), next).is_ok_and(|job| job["leader"] == owner)
                {
                    snapshot["replacement"] = json!(next);
                }
            }
            workers.push(snapshot);
        }
        let capacity = self.capacity();
        let active = capacity.active;
        let slots = capacity.pool(&self.roster);
        Ok(
            json!({"plan":plan, "workers":workers, "pool":slots, "active":active, "free":self.roster.limit.saturating_sub(active),
            "recovery":self.recovery_options()?,
            "hint":"Never relaunch an open job. Follow replacement links first. Review changes, then update run_plan by revision. No steps have been started."}),
        )
    }

    pub fn call(&mut self, name: &str, args: &Value) -> Result<Value> {
        self.reap();
        let id = args["id"].as_str().unwrap_or("");
        match name {
            "get_team" => {
                let mut team = self.summary(args)?;
                team["bridge"] = super::catalog();
                team["baseCommit"] = json!(true);
                team["decisionWait"] = json!(true);
                team["limitHandoff"] = json!(true);
                github::describe(&mut team, &self.cfg);
                team["safeReassign"] = json!(true);
                Ok(team)
            }
            "sleep_until_update" => self.sleep_until_update(args),
            "wait_for_updates" => self.wait_updates(args),
            "spawn_agent" | "handoff_agent" | "reassign_agent" => self.assign(name, args),
            "resume_team" => self.resume_team(),
            "team_channel" | "project_knowledge" => nekyia_session::team_space::dispatch(
                self.state(),
                self.root(),
                "lead",
                args,
                false,
                self.cfg["mode"] == "develop" && self.cfg["agentAccess"] != "ask",
            ),
            "github_task" if !self.transferring() => github::decide(&self.cfg, args),
            "get_result" => {
                let mut record = read(self.state(), id)?;
                if record["status"] == "running"
                    && let Ok(quiet) = fs::symlink_metadata(self.state().join(format!("{id}.json")))
                        .and_then(|m| m.modified())
                        .map_err(|_| ())
                        .and_then(|t| t.elapsed().map_err(|_| ()))
                {
                    record["secondsSinceEvent"] = json!(quiet.as_secs());
                }
                github::annotate(self.state(), &mut record);
                record["closedForRetry"] = json!(self.closed_for_retry(id, &record));
                Ok(record)
            }
            "read_report" => super::brief::page(&read(self.state(), id)?, args),
            "run_plan" => {
                if self.transferring() {
                    return Err("orchestrator is restarting");
                }
                let leader =
                    handoff::leader(self.cfg["leader"].as_str().ok_or("leader required")?)?;
                if let Some(job) = args["job"].as_str()
                    && read(self.state(), job)?["leader"] != leader
                {
                    return Err("job is not owned by this leader");
                }
                nekyia_session::run_plan::dispatch(self.state(), args)
            }
            "read_terminal" if cfg!(feature = "ichor") => self.read_terminal(args),
            "wait_for_terminal" if cfg!(feature = "ichor") => self.terminal_view(args, true),
            "wait_for_events" if cfg!(feature = "ichor") => self.wait_for_events(args),
            "stop_agent" => {
                self.backups.remove(id);
                if !self.live.contains_key(id) {
                    return Err("no active job with that ID");
                }
                if read(self.state(), id)?["status"] == "idle" {
                    terminal::release(self.state(), id)?;
                } else if args["only_if_idle"] == true {
                    return Err("worker is no longer idle");
                } else {
                    handoff::cancel(self.state(), id)?;
                }
                self.await_exit(id);
                if self.live.contains_key(id) {
                    return Ok(json!({"id":id,"status":"cancelling"}));
                }
                read(self.state(), id)
            }
            "wait_for_team" => {
                if !id.is_empty() {
                    read(self.state(), id)?;
                }
                let until = Instant::now() + Duration::from_secs(12);
                while self.live.keys().any(|key| {
                    (id.is_empty() || id == key)
                        && read(self.state(), key).is_ok_and(|row| {
                            row["status"] == "running" && row["terminalHint"].is_null()
                        })
                }) && Instant::now() < until
                {
                    thread::sleep(Duration::from_millis(100));
                    self.reap();
                }
                if id.is_empty() {
                    self.summary(&Value::Null)
                } else {
                    read(self.state(), id)
                }
            }
            "send_message" => self.start_assignment(args, true, None),
            _ => Err("unsupported team tool"),
        }
    }

    fn read_terminal(&mut self, args: &Value) -> Result<Value> {
        self.terminal_view(args, false)
    }

    fn wait_for_events(&mut self, args: &Value) -> Result<Value> {
        let fields = args
            .as_object()
            .filter(|f| f.len() == 2)
            .ok_or("expected workers and timeout_ms")?;
        let ms = fields
            .get("timeout_ms")
            .and_then(Value::as_u64)
            .filter(|n| (1..=terminal::MAX_WAIT_MS).contains(n))
            .ok_or("timeout_ms must be 1..12000")?;
        let entries = fields
            .get("workers")
            .and_then(Value::as_array)
            .filter(|v| (1..=MAX_EVENT_WORKERS).contains(&v.len()))
            .ok_or("workers must contain 1..20 entries")?;
        let mut workers: Vec<(&str, u64)> = Vec::with_capacity(entries.len());
        for entry in entries {
            let id = entry["id"]
                .as_str()
                .filter(|id| safe_id(id))
                .ok_or("invalid job ID")?;
            let after = entry["events_since"]
                .as_u64()
                .filter(|_| entry.as_object().is_some_and(|o| o.len() == 2))
                .ok_or("expected only id and events_since for each worker")?;
            if workers.iter().any(|(key, _)| key.eq_ignore_ascii_case(id)) {
                return Err("duplicate worker ID");
            }
            workers.push((id, after));
        }
        // Admit the entire set before touching any guard, then revalidate
        // every member, even the non-winning workers and on timeout.
        for &(id, _) in &workers {
            self.terminal_status(id, false)?;
        }
        let wake = terminal::wait_events(self.state(), &workers, ms);
        self.reap();
        let statuses = workers
            .iter()
            .map(|(id, _)| self.terminal_status(id, true))
            .collect::<Result<Vec<_>>>()?;
        let wake = wake?;
        // A stop racing another wake cannot be recovered by re-registering
        // the same set. Report it before acknowledging a competing hint.
        if let Some(index) = statuses
            .iter()
            .position(|s| !matches!(s.as_str(), Some("running" | "idle")))
        {
            return Ok(json!({"id":workers[index].0,"status":statuses[index],"reason":"stopped"}));
        }
        let Some((index, event)) = wake else {
            if let Some(index) = statuses.iter().position(|s| s == "idle") {
                return Ok(json!({"id":workers[index].0,"status":"idle","reason":"returned"}));
            }
            return Ok(json!({"reason":"timeout"}));
        };
        let (id, after) = workers[index];
        let status = &statuses[index];
        let mut result = json!({"id":id, "status":status});
        result["reason"] = match event {
            terminal::Wake::Finished(seq, code) => {
                result["event_seq"] = json!(seq);
                result["command_source"] = json!("osc133");
                if let Some(code) = code {
                    result["exit_code"] = json!(code);
                }
                json!("finished")
            }
            terminal::Wake::Gap => {
                result["resync"] = json!("read_terminal");
                result["events_since"] = json!(after);
                json!("gap")
            }
            terminal::Wake::Attention(mut stream) => {
                // Only consume attention on the worker we actually return.
                stream
                    .write_all(b"Y")
                    .map_err(|_| "event wait unavailable")?;
                json!("attention")
            }
            terminal::Wake::Returned if status == "idle" => json!("returned"),
            _ => return Err("worker state changed during event wait"),
        };
        Ok(result)
    }

    fn terminal_status(&self, id: &str, allow_stopped: bool) -> Result<Value> {
        let leader = self.cfg["leader"]
            .as_str()
            .filter(|id| handoff::leader(id).is_ok())
            .ok_or("only the leader can read worker terminals")?;
        if !allow_stopped && !self.live.contains_key(id) {
            return Err("no active job with that ID");
        }
        if self.generation != handoff::token(self.state(), leader)? {
            return Err("orchestrator is restarting");
        }
        let record = read(self.state(), id)?;
        let status = &record["status"];
        let active =
            self.live.contains_key(id) && matches!(status.as_str(), Some("running" | "idle"));
        let stopped = allow_stopped
            && matches!(
                status.as_str(),
                Some("done" | "cancelled" | "failed" | "interrupted")
            );
        if record["leader"].as_str() != Some(leader)
            || record["interactive"] != true
            || record["terminal"] != terminal::worker_uuid(id)
            || !(active || stopped)
        {
            return Err("terminal not available for this worker");
        }
        Ok(status.clone())
    }

    fn terminal_view(&mut self, args: &Value, wait: bool) -> Result<Value> {
        let fields = args.as_object().ok_or("invalid terminal arguments")?;
        if fields.keys().any(|key| {
            !matches!(key.as_str(), "id" | "since" | "region" | "events_since")
                && (!wait || key != "timeout_ms")
        }) {
            return Err("invalid terminal arguments");
        }
        let id = args
            .get("id")
            .and_then(Value::as_str)
            .ok_or("missing worker ID")?;
        if !safe_id(id) {
            return Err("invalid job ID");
        }
        let since = match args.get("since") {
            None => 0,
            Some(value) => value.as_u64().ok_or("invalid since revision")?,
        };
        let request = FrameRequest::options(since, args)?;
        self.terminal_status(id, false)?;
        let wake = if wait {
            let after = request.events_since.ok_or("missing events_since cursor")?;
            let ms = match args.get("timeout_ms") {
                None => terminal::MAX_WAIT_MS,
                Some(value) => value
                    .as_u64()
                    .filter(|n| (1..=terminal::MAX_WAIT_MS).contains(n))
                    .ok_or("timeout_ms must be 1..12000")?,
            };
            let wake = terminal::wait(self.state(), id, after, ms);
            self.reap();
            let status = self.terminal_status(id, true)?;
            if !matches!(status.as_str(), Some("running" | "idle")) {
                return Ok(json!({"reason":"stopped", "status":status}));
            }
            Some(wake?)
        } else {
            None
        };
        let reply = terminal::frame(self.state(), id, request);
        self.reap();
        let status = self.terminal_status(id, wait)?;
        if !matches!(status.as_str(), Some("running" | "idle")) {
            return Ok(json!({"reason":"stopped", "status":status}));
        }
        let mut view = reply?;
        // Clear the reader on a full frame. Empty rows matter on a delta
        // because they erase previously occupied lines. Never mix the CLI's
        // process exit with a shell's OSC 133 command result.
        if view["base"] == 0
            && let Some(rows) = view["lines"].as_array_mut()
        {
            rows.retain(|row| row["text"] != "");
        }
        if view.get("command").is_some() || view["events"].as_array().is_some_and(|v| !v.is_empty())
        {
            view["command_source"] = json!("osc133");
        }
        if let Some(wake) = wake {
            // The channel can wake before the next screen read. Classify
            // the validated window, including D followed by a new prompt.
            let reason = if view["events_reset"] == true || view["events_lost"] != 0 {
                "gap"
            } else if wake == b'A' {
                "attention"
            } else if view["events"]
                .as_array()
                .is_some_and(|events| events.iter().any(|e| e["command"] == "finished"))
            {
                "finished"
            } else if status == "idle" || wake == b'R' {
                "returned"
            } else if wake == b'T' {
                "timeout"
            } else {
                return Err("terminal wait unavailable");
            };
            view["reason"] = json!(reason);
        }
        view["status"] = status;
        Ok(view)
    }

    fn start_assignment(
        &mut self,
        args: &Value,
        follow: bool,
        prior: Option<Value>,
    ) -> Result<Value> {
        if self.transferring() {
            return Err("orchestrator is restarting");
        }
        if prior.is_none() && args.get("resume_workspace").is_some() {
            return Err("resume_workspace is only available on handoff_agent");
        }
        let msg = args[if follow { "message" } else { "task" }]
            .as_str()
            .map(str::trim)
            .filter(|s| !s.is_empty() && s.len() <= MAX_TASK && !s.contains('\0'))
            .ok_or("task must be 1..16384 bytes")?;
        let mut paths = scopes::assignment(args, follow)?;
        let base_commit = match args.get("base_commit") {
            None => None,
            Some(value) => {
                if follow {
                    return Err("base_commit is only available on spawn_agent or reassign_agent");
                }
                if self.cfg["isolated"] != true {
                    return Err("base_commit requires isolated worktrees");
                }
                let commit = value
                    .as_str()
                    .ok_or("base_commit must be a full lowercase hex commit")?;
                Some(validate_base_commit(self.root(), commit)?)
            }
        };
        if follow {
            let id = args["id"].as_str().ok_or("missing worker ID")?;
            if !self.live.contains_key(id) {
                return Err("worker closed; use spawn_agent for a new session");
            }
            let mut prior = read(self.state(), id)?;
            github::annotate(self.state(), &mut prior);
            if (self.cfg["github"] == true) != prior["github"].is_object()
                || matches!(
                    prior["github"]["phase"].as_str(),
                    Some("merged" | "no_changes" | "error")
                )
            {
                return Err(
                    "this task cannot accept more work. Check GitHub and start a new assignment",
                );
            }
            if prior["status"] != "idle" {
                return Err("wait for the worker to finish first");
            }
            let slot = self.roster.resolve(Self::slot_id(&prior)?, true)?;
            self.admit(slot)?;
            if args.get("paths").is_none() {
                paths = scopes::parse(&prior)?;
            }
            let revision =
                super::review::revision(self.state(), &self.cfg["leader"], args, &prior)?;
            terminal::follow(self.state(), id, msg, paths, revision)?;
            self.backups.remove(id);
            let mut record = read(self.state(), id)?;
            scopes::advise(self, &mut record);
            return Ok(record);
        }
        let requested = args["profile"].as_str().ok_or("missing worker profile")?;
        let resume = args["resume_workspace"] == true;
        let existing = if resume {
            self.resume_workspace(prior.as_ref().ok_or("missing handoff source")?)?
        } else {
            None
        };
        self.admit(self.roster.resolve(requested, false)?)?;
        if self.cfg["isolated"] == true && !resume {
            // Do not publish, evict a terminal or reserve a slot for a folder
            // that cannot back a task. Keep network checks on the supervisor.
            check_project(
                self.root(),
                self.cfg["github"] == true,
                base_commit.is_some(),
            )?;
        }
        self.make_room()?;
        let new_id = unique()?;
        let isolated = self.cfg["isolated"] == true;
        let slot = self.roster.resolve(requested, false)?;
        let profile = slot.kind.as_str();
        let binary = self.cfg["profiles"]
            .get(profile)
            .and_then(Value::as_str)
            .ok_or("profile not enabled")?;
        let workspace = existing.unwrap_or(&new_id);
        let cwd = if isolated {
            self.state().join("worktrees").join(workspace)
        } else {
            self.root().into()
        };
        let branch = if isolated {
            Some(format!("nekyia/{workspace}"))
        } else {
            None
        };
        let title: String = args["title"]
            .as_str()
            .unwrap_or("")
            .chars()
            .filter(|ch| !ch.is_control())
            .take(72)
            .collect();
        let mut record = json!({"id":new_id,"leader":self.cfg["leader"],"title":title,"profile":profile,"slot":slot.id,
            "requestedModel":slot.model,"effort":slot.effort,"workspace":workspace,"isolated":isolated,"branch":branch,
            "started":SystemTime::now().duration_since(UNIX_EPOCH).unwrap_or_default().as_secs_f64(),"status":"running","interactive":true});
        if let Some(commit) = &base_commit {
            record["baseCommit"] = json!(commit);
        }
        scopes::set(&mut record, paths);
        let mut task = format!(
            "{} Respect project rules and do not disclose secrets. Finish with a concise report of changes, checks and blockers.\n\n{msg}",
            terminal::INTRO
        );
        super::review::prepare(self.state(), args, &mut record, &mut task)?;
        github::configure(
            &self.cfg,
            prior.as_ref(),
            self.state(),
            args,
            &mut record,
            &mut task,
        )?;
        if let Some(prev) = &prior {
            record["retryOf"] = prev["id"].clone();
        }
        if resume {
            // The leader generation may have rotated during Git validation.
            self.recovery_owner()?;
            record["resumedWorkspace"] = json!(true);
        }
        let mut job = json!({"record":record,"generation":self.generation,"root":self.root(),"state":self.state(),"cwd":cwd,"binary":binary,"task":task});
        if let Some(mode) = self.cfg.get("agentAccess") {
            job["agentAccess"] = mode.clone();
        }
        // A swarm's lifetime pipe and deadline still end all its peers.
        if let Some(minutes) = self.cfg.get("swarmMinutes") {
            job["swarmMinutes"] = minutes.clone();
        }
        // No process is started until the replacement link is durable.
        // A failed launch leaves the original assignment eligible for retry.
        save(self.state(), &record)?;
        let lease = match handoff::acquire(self.state(), &new_id) {
            Ok(file) => file,
            Err(_) => {
                let _ = fs::remove_file(self.state().join(format!("{new_id}.json")));
                return Err("worker lease unavailable");
            }
        };
        if let Some(prev) = &prior {
            let mut linked = prev.clone();
            linked["replacement"] = json!(new_id);
            if let Err(e) = save(self.state(), &linked) {
                let _ = fs::remove_file(handoff::lease(self.state(), &new_id));
                let _ = fs::remove_file(self.state().join(format!("{new_id}.json")));
                return Err(e);
            }
        }
        // The lifetime pipe closes when the leader exits. Only an explicit
        // same-session handoff allows this job to outlive the bridge.
        let launched = (|| -> io::Result<Child> {
            let mut child = Command::new(env::current_exe()?)
                .arg("worker")
                .process_group(0)
                .stdin(Stdio::piped())
                .stdout(Stdio::from(lease))
                .stderr(Stdio::null())
                .spawn()?;
            if let Err(err) = writeln!(child.stdin.as_mut().unwrap(), "{job}") {
                drop(child.stdin.take());
                let _ = child.wait();
                return Err(err);
            }
            Ok(child)
        })();
        match launched {
            Ok(c) => {
                self.live.insert(new_id, (slot.id.clone(), Some(c)));
                scopes::advise(self, &mut record);
                Ok(record)
            }
            Err(_) => {
                let _ = fs::remove_file(handoff::lease(self.state(), &new_id));
                let _ = fs::remove_file(self.state().join(format!("{new_id}.json")));
                if let Some(prev) = &prior {
                    save(self.state(), prev)?;
                }
                Err("worker launch failed")
            }
        }
    }
}

impl Drop for Team {
    fn drop(&mut self) {
        if self.transferring() {
            return;
        }
        let state = self.state().to_owned();
        for (id, (_, child)) in &mut self.live {
            if let Some(child) = child {
                drop(child.stdin.take());
            } else if handoff::running(&state, id) {
                let _ = handoff::cancel(&state, id);
            }
        }
        for child in self
            .live
            .values_mut()
            .filter_map(|(_, child)| child.as_mut())
        {
            let _ = child.wait();
        }
    }
}

pub(super) struct Guard<'a> {
    stop: &'a Path,
    leader: Value,
    generation: Value,
    inherited: bool,
    pub(super) watch: Option<terminal::Watch>,
}
impl Guard<'_> {
    pub(super) fn cancelled(&mut self, timeout: i32) -> bool {
        self.wait(-1, -1, timeout).0
    }
    pub(super) fn wait(
        &mut self,
        events: i32,
        control: i32,
        mut timeout: i32,
    ) -> (bool, bool, bool) {
        use std::os::fd::AsRawFd;
        let input = |fd| libc::pollfd {
            fd,
            events: libc::POLLIN,
            revents: 0,
        };
        let leader = if self.inherited { -1 } else { 0 };
        let mut fds = [input(leader), input(events), input(control), input(-1)];
        let count = if let Some(watch) = &self.watch {
            fds[3].fd = watch.client.as_raw_fd();
            let left = watch.deadline.saturating_duration_since(Instant::now());
            timeout = timeout.min(left.as_nanos().div_ceil(1_000_000) as i32);
            4
        } else {
            2
        };
        let closed =
            unsafe { libc::poll(fds.as_mut_ptr(), count, timeout) > 0 && fds[0].revents != 0 };
        if closed {
            if !handoff::changed(self.stop.parent().unwrap(), &self.leader, &self.generation) {
                return (true, false, false);
            }
            self.inherited = true;
        }
        let stopped = self.stop.exists()
            || (self.inherited
                && !handoff::pending_or_owned(
                    self.stop.parent().unwrap(),
                    self.leader.as_str().unwrap(),
                ));
        (stopped, fds[2].revents != 0, fds[3].revents != 0)
    }
}

// Git is the only noninteractive subprocess. Cap captured output and
// keep the cancellation pipe responsive during worktree creation.
fn execute(cmd: &mut Command, guard: &mut Guard<'_>) -> Result<(bool, String)> {
    git_output(cmd, Some(guard), 4096)
}

// Read-only continuation probes also run in the bridge, where stdin belongs
// to MCP. Bound their time under the assignment lock without polling stdin.
fn git_output(
    cmd: &mut Command,
    mut guard: Option<&mut Guard<'_>>,
    limit: u64,
) -> Result<(bool, String)> {
    if guard.as_mut().is_some_and(|g| g.cancelled(0)) {
        return Err("cancelled");
    }
    let start = Instant::now();
    let mut child = cmd
        .process_group(0)
        .stdin(Stdio::null())
        .stdout(Stdio::piped())
        .stderr(Stdio::null())
        .spawn()
        .map_err(|_| "could not launch git")?;
    let mut stdout = child.stdout.take().unwrap();
    let (tx, rx) = std::sync::mpsc::sync_channel(1);
    thread::spawn(move || {
        let mut bytes = Vec::new();
        let result = (&mut stdout)
            .take(limit)
            .read_to_end(&mut bytes)
            .map(|_| String::from_utf8_lossy(&bytes).into_owned());
        let _ = tx.send(result);
        let _ = io::copy(&mut stdout, &mut io::sink());
    });
    loop {
        if let Some(status) = child.try_wait().map_err(|_| "git status unavailable")? {
            return Ok((
                status.success(),
                rx.recv_timeout(Duration::from_secs(1))
                    .map_err(|_| "git output unavailable")?
                    .map_err(|_| "git output unavailable")?,
            ));
        }
        let stop = if let Some(g) = &mut guard {
            g.cancelled(50)
        } else {
            thread::sleep(Duration::from_millis(5));
            start.elapsed() >= Duration::from_secs(5)
        };
        if stop {
            unsafe {
                libc::killpg(child.id() as i32, libc::SIGKILL);
            }
            let _ = child.wait();
            return Err(if guard.is_some() {
                "cancelled"
            } else {
                "worktree check timed out"
            });
        }
    }
}

// Keep the desktop form and MCP launch gate on the same read-only checks.
// Return only stable codes to the UI. Users may put credentials in a remote URL.
struct ProjectRequirement {
    code: &'static str,
    message: &'static str,
}

fn requirement(
    root: &Path,
    github: bool,
    explicit_base: bool,
) -> Result<Option<ProjectRequirement>> {
    let probe = |args: &[&str]| {
        let mut command = Command::new("/usr/bin/git");
        command.current_dir(root).args(args);
        git_output(&mut command, None, 4096)
    };
    let (ok, path) = probe(&["rev-parse", "--is-inside-work-tree", "--show-prefix"])?;
    if !ok || path.trim_end_matches(['\r', '\n']) != "true" {
        return Ok(Some(ProjectRequirement {
            code: "repository",
            message: "Separate branches need a Git repository root. Open the repository folder or clone the project before starting workers",
        }));
    }
    if github {
        // GitHub mode may start from an unborn local branch. The supervisor
        // fetches the default branch of origin before creating a worktree.
        if let Err(message) = github::check_origin(root) {
            return Ok(Some(ProjectRequirement {
                code: "origin",
                message,
            }));
        }
    } else if !explicit_base && !probe(&["rev-parse", "--verify", "HEAD^{commit}"])?.0 {
        return Ok(Some(ProjectRequirement {
            code: "commit",
            message: "Create the first commit before starting workers on separate branches",
        }));
    }
    Ok(None)
}

fn check_project(root: &Path, github: bool, explicit_base: bool) -> Result<()> {
    match requirement(root, github, explicit_base)? {
        Some(issue) => Err(issue.message),
        None => Ok(()),
    }
}

pub(super) fn team_readiness(input: &Value) -> Result<Value> {
    use std::os::unix::fs::PermissionsExt;
    let root = Path::new(input["root"].as_str().ok_or("missing project")?);
    let github = input["request"]["github"]
        .as_bool()
        .ok_or("missing delivery mode")?;
    if !root.is_absolute() || !root.is_dir() {
        return Ok(json!({"requirement":"folder"}));
    }
    let code = match requirement(root, github, false) {
        Ok(Some(issue)) => issue.code,
        Err(_) => "git",
        Ok(None)
            if github
                && !env::split_paths(&env::var_os("PATH").unwrap_or_default())
                    .filter(|dir| dir.is_absolute())
                    .any(|dir| {
                        dir.join("gh")
                            .metadata()
                            .is_ok_and(|m| m.is_file() && m.permissions().mode() & 0o111 != 0)
                    }) =>
        {
            "gh"
        }
        Ok(None) => "ready",
    };
    Ok(json!({"requirement":code}))
}

fn validate_base_commit(root: &Path, commit: &str) -> Result<String> {
    if !matches!(commit.len(), 40 | 64)
        || !commit
            .bytes()
            .all(|b| b.is_ascii_digit() || (b'a'..=b'f').contains(&b))
    {
        return Err("base_commit must be a full lowercase hex commit");
    }
    let mut check = Command::new("/usr/bin/git");
    check.current_dir(root).args(["cat-file", "-t", commit]);
    let (ok, kind) = git_output(&mut check, None, 64)?;
    if !ok || kind.trim() != "commit" {
        return Err("base_commit must name a commit in the project repository");
    }
    Ok(commit.to_owned())
}

fn perform(job: &Value, guard: &mut Guard<'_>, record: &mut Value) -> Result<String> {
    let dir = PathBuf::from(job["cwd"].as_str().ok_or("no cwd")?);
    if record["resumedWorkspace"] == true {
        continuation::verify_launch(job, record)?;
        if !record["github"].is_object() {
            return terminal::run(job, guard, record);
        }
        github::verify_continuation(&dir, record)?;
        record["github"]["phase"] = json!("working");
    } else if record["isolated"] == true {
        let root = job["root"].as_str().ok_or("no project")?;
        // The project may have moved since admission. Revalidate before
        // creating an issue or branch on the remote.
        let mut check = Command::new("/usr/bin/git");
        check
            .current_dir(root)
            .args(["rev-parse", "--is-inside-work-tree", "--show-prefix"]);
        let (repo, prefix) = execute(&mut check, guard)?;
        if !repo || prefix.trim_end_matches(['\r', '\n']) != "true" {
            return Err(
                "Open the Git repository root before starting workers on separate branches",
            );
        }
        github::begin(
            Path::new(root),
            Path::new(job["state"].as_str().ok_or("no state")?),
            record,
        )?;
        let branch = record["branch"].as_str().ok_or("no branch")?;
        fs::create_dir_all(dir.parent().unwrap()).map_err(|_| "cannot prepare worktree")?;
        let base = record["baseCommit"].as_str().unwrap_or("HEAD");
        let mut create = Command::new("/usr/bin/git");
        create
            .current_dir(root)
            .args(["worktree", "add", "-b", branch])
            .arg(&dir)
            .arg(base);
        if !execute(&mut create, guard)?.0 {
            return Err("git worktree add failed; check HEAD and permissions");
        }
    }
    if record["isolated"] == true {
        let extensions = nekyia_session::library::provision(
            Path::new(job["root"].as_str().ok_or("no project")?),
            &dir,
            record["profile"].as_str().ok_or("missing CLI")?,
        )
        .map_err(
            |_| "cannot provision managed extensions without replacing local worktree files",
        )?;
        if record["github"].is_object() {
            let mut active = job.clone();
            active["managedPaths"] = json!(
                extensions
                    .managed_paths(&dir)
                    .map_err(|_| "invalid managed extension paths")?
            );
            return terminal::run(&active, guard, record);
        }
        return terminal::run(job, guard, record);
    }
    terminal::run(job, guard, record)
}

pub fn supervise() -> Result<()> {
    let mut line = String::new();
    io::stdin()
        .lock()
        .take(super::MAX_FRAME)
        .read_line(&mut line)
        .map_err(|_| "no assignment")?;
    let mut job: Value = serde_json::from_str(&line).map_err(|_| "invalid assignment")?;
    let mut record = job["record"].clone();
    let state = Path::new(job["state"].as_str().ok_or("no state")?).to_owned();
    let id = record["id"]
        .as_str()
        .filter(|key| safe_id(key))
        .ok_or("missing job id")?;
    let stop = state.join(format!("{id}.cancel"));
    let live = handoff::lease(&state, id);
    let mut guard = Guard {
        stop: &stop,
        leader: record["leader"].clone(),
        generation: job["generation"].clone(),
        inherited: false,
        watch: None,
    };
    let outcome = perform(&job, &mut guard, &mut record);
    terminal::attention::clear(&mut record);
    record.as_object_mut().ok_or("record")?.remove("preview");
    record["finished"] = json!(
        SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap_or_default()
            .as_secs_f64()
    );
    let _ = fs::remove_file(&stop);
    job["task"] = Value::Null;
    let (status, report) = match outcome {
        Ok(text) => ("done", text),
        Err("cancelled") => ("cancelled", "Cancelled".into()),
        Err(e) => {
            record["failure"] = json!(if e.starts_with("CLI closed before reporting") {
                "cli_closed"
            } else {
                "worker_failed"
            });
            ("failed", e.into())
        }
    };
    record["status"] = json!(status);
    record["report"] = json!(report);
    if status != "done" && record["github"].is_object() {
        github::stopped(
            Path::new(job["root"].as_str().ok_or("no project")?),
            &mut record,
        );
    }
    let result = save(&state, &record);
    let _ = fs::remove_file(live);
    // A stopped wake must never race ahead of its authoritative status.
    if let Some(mut watch) = guard.watch {
        let _ = watch.client.write_all(b"S");
    }
    result
}

#[cfg(test)]
mod tests {
    use super::*;

    fn temp_state() -> PathBuf {
        let dir = std::env::temp_dir().join(format!("nekyia-team-test-{}", unique().unwrap()));
        std::fs::create_dir(&dir).unwrap();
        dir
    }

    #[test]
    fn read_terminal_requires_leader_ownership_and_worker_state() {
        let dir = temp_state();
        let leader = "11111111-1111-4111-8111-111111111111";
        let other = "22222222-2222-4222-8222-222222222222";
        let empty = || roster::Roster {
            slots: vec![],
            limit: 0,
        };

        let mut no_leader = Team::new(json!({"state": dir}), empty()).unwrap();
        assert!(
            no_leader
                .read_terminal(&json!({"id": "aaaaaaaaaaaaaaaaaaaaaaaa"}))
                .is_err()
        );

        let mut team = Team::new(json!({"leader": leader, "state": dir}), empty()).unwrap();
        assert!(team.read_terminal(&json!({"id": "../../escape"})).is_err());
        assert!(
            team.read_terminal(&json!({"id": "aaaaaaaaaaaaaaaaaaaaaaaa", "path": "/etc/passwd"}))
                .is_err()
        );
        let id = "bbbbbbbbbbbbbbbbbbbbbbbb";
        assert!(team.read_terminal(&json!({"id": id})).is_err());
        assert!(team.read_terminal(&json!({"id": id, "since": -1})).is_err());
        assert!(
            team.read_terminal(&json!({"id": id, "since": "0"}))
                .is_err()
        );

        let mut record = json!({
            "id": id,
            "leader": leader,
            "interactive": true,
            "terminal": terminal::worker_uuid(id),
            "status": "running",
            "profile": "pi"
        });
        save(&dir, &record).unwrap();
        team.live.insert(id.to_owned(), ("pi".to_owned(), None));
        record["leader"] = json!(other);
        save(&dir, &record).unwrap();
        assert!(team.read_terminal(&json!({"id": id, "since": 0})).is_err());

        record["leader"] = json!(leader);
        record["interactive"] = json!(false);
        save(&dir, &record).unwrap();
        assert!(team.read_terminal(&json!({"id": id})).is_err());

        record["interactive"] = json!(true);
        record["status"] = json!("done");
        save(&dir, &record).unwrap();
        assert!(team.read_terminal(&json!({"id": id})).is_err());

        record["status"] = json!("running");
        record["terminal"] = json!(terminal::worker_uuid("aaaaaaaaaaaaaaaaaaaaaaaa"));
        save(&dir, &record).unwrap();
        assert_eq!(
            team.read_terminal(&json!({"id":id,"region":{"start":1,"count":2},"events_since":0})),
            Err("terminal not available for this worker")
        );
        record["terminal"] = Value::Null;
        save(&dir, &record).unwrap();
        assert!(team.read_terminal(&json!({"id": id})).is_err());

        let _ = std::fs::remove_dir_all(dir);
    }

    #[test]
    fn bridge_advertises_safe_reassign_and_marks_closed_results() {
        let dir = temp_state();
        let leader = "11111111-1111-4111-8111-111111111111";
        let id = "aaaaaaaaaaaaaaaaaaaaaaaa";
        let empty = || roster::Roster {
            slots: vec![],
            limit: 0,
        };
        let mut team = Team::new(
            json!({"leader": leader, "state": dir, "isolated": true}),
            empty(),
        )
        .unwrap();
        let summary = team.call("get_team", &json!({})).unwrap();
        assert_eq!(summary["safeReassign"], true);
        save(
            &dir,
            &json!({"id":id,"leader":leader,"interactive":true,"status":"failed","report":"err"}),
        )
        .unwrap();
        let result = team.call("get_result", &json!({"id":id})).unwrap();
        assert_eq!(result["closedForRetry"], true);
        assert!(read(&dir, id).unwrap().get("closedForRetry").is_none());
        let _lease = handoff::acquire(&dir, id).unwrap();
        assert_eq!(
            team.call("get_result", &json!({"id":id})).unwrap()["closedForRetry"],
            false
        );
        let _ = std::fs::remove_dir_all(dir);
    }
}
