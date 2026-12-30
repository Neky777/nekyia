//! One bounded wait at a time on the lead's existing stdio connection.
//! Keep only routing metadata here. A cursor expires with the CLI. Restart
//! with a baseline and resume_team for the durable state after reconnecting.
use super::*;
use nekyia_session::team_space;
use std::collections::{BTreeMap, BTreeSet, VecDeque};
use std::os::unix::fs::MetadataExt;

const MAX_TRACKED: usize = 64;
const GROUP_EXCERPT: usize = 192;

fn wait_limit(decisions: bool) -> u64 {
    if decisions {
        crate::SHIFT_WAIT_SECS * 1_000
    } else {
        300_000
    }
}

// Only ordinary, non-empty replies can wait for the rest of the group.
// Structured failures always take precedence over a worker's prose.
fn needs_attention(row: &Value) -> bool {
    let verdict = &row["outcome"]["verdict"];
    !matches!(row["status"].as_str(), Some("idle" | "done"))
        || !row["blocker"].is_null()
        || row["failure"].as_str().is_some_and(|v| !v.is_empty())
        || row["report"].as_str().is_none_or(|v| v.trim().is_empty())
        || ((!row["reviewOf"].is_null() || !verdict.is_null()) && verdict != "approved")
        || row["outcome"]["checks"]
            .as_array()
            .is_some_and(|checks| checks.iter().any(|c| c["status"] == "failed"))
}

const INBOX_PAGE: usize = 24;
const INVALID: &str = "invalid cursor";

#[derive(Clone, Copy, PartialEq, Eq)]
struct Mark(u64, SystemTime);
fn mark(path: &Path) -> Option<Mark> {
    let m = fs::symlink_metadata(path).ok()?;
    Some(Mark(m.ino(), m.modified().ok()?))
}

#[derive(Clone, PartialEq, Eq)]
struct Job {
    mark: Mark,
    status: &'static str,
    blocker: Option<&'static str>,
    hint: Option<(&'static str, u64)>,
    retry_after: Option<u64>,
    retry_at: Option<u64>,
    reply: (Option<u64>, Option<u64>),
}
impl Job {
    fn parse(row: &Value, mark: Mark, owner: &str) -> Option<Self> {
        if row["leader"] != owner {
            return None;
        }
        let status = [
            "running",
            "idle",
            "done",
            "failed",
            "blocked",
            "interrupted",
            "cancelled",
        ]
        .into_iter()
        .find(|&k| row["status"] == k)?;
        let blocker = ["access", "limit", "connection", "other"]
            .into_iter()
            .find(|&k| row["blocker"] == k && row["replacement"].is_null());
        let retry_after = blocker
            .filter(|reason| *reason == "limit")
            .and_then(|_| row["retryAfter"].as_u64());
        let retry_at = retry_after.map(|delay| {
            row["resourceAt"]
                .as_u64()
                .or_else(|| {
                    mark.1
                        .duration_since(std::time::UNIX_EPOCH)
                        .ok()
                        .map(|time| time.as_secs())
                })
                .unwrap_or_default()
                .saturating_add(delay)
        });
        Some(Self {
            mark,
            status,
            blocker,
            hint: ["setup", "login", "permission", "possible_limit", "quiet"]
                .into_iter()
                .find(|&s| {
                    row["terminalHint"] == s
                        && status == "running"
                        && blocker.is_none()
                        && row["replacement"].is_null()
                })
                .map(|s| (s, row["hintAt"].as_u64().unwrap_or(0))),
            retry_after,
            retry_at,
            reply: (row["repliedAt"].as_u64(), row["turns"].as_u64()),
        })
    }
    fn active(&self) -> bool {
        matches!(self.status, "running" | "idle")
    }
}

#[derive(Clone, Default, PartialEq, Eq)]
struct Snapshot {
    jobs: BTreeMap<String, Job>,
    seq: u64,
    dir: Option<Mark>,
    inbox: Option<Mark>,
    more: bool,
}

// Never send a transcript or a serialized job table through the model.
// Keep four recent positions so an interrupted request can be retried.
#[derive(Default)]
pub(super) struct Positions(VecDeque<(String, Snapshot)>);
impl Positions {
    fn get(&self, token: &str) -> Result<&Snapshot> {
        self.0
            .iter()
            .find(|(id, _)| id == token)
            .map(|(_, s)| s)
            .ok_or(INVALID)
    }
    fn remember(&mut self, snapshot: Snapshot) -> Result<String> {
        if let Some((id, _)) = self.0.iter().find(|(_, s)| *s == snapshot) {
            return Ok(id.clone());
        }
        let token = unique()?;
        if self.0.len() == 4 {
            self.0.pop_front();
        }
        self.0.push_back((token.clone(), snapshot));
        Ok(token)
    }
}

impl Snapshot {
    fn changed(&self, dir: &Path) -> bool {
        self.more
            || self.dir != mark(dir)
            || self.inbox != mark(&dir.join(".inbox-v1"))
            || self
                .jobs
                .iter()
                .any(|(id, j)| j.active() && Some(j.mark) != mark(&dir.join(format!("{id}.json"))))
    }
    fn collect(
        &mut self,
        team: &Team,
        owner: &str,
        baseline: bool,
        events: &mut Vec<Value>,
    ) -> Result<bool> {
        let dir = team.state();
        // Capture stamps before scanning. A concurrent rename will be seen
        // either here or in the next pass, including across timeout boundaries.
        self.dir = Some(mark(dir).ok_or("team state unavailable")?);
        let mut ids: BTreeSet<_> = team.live.keys().cloned().collect();
        ids.extend(
            self.jobs
                .iter()
                .filter(|(_, job)| job.active())
                .map(|(id, _)| id.clone()),
        );
        let mut recent = BTreeSet::new();
        for entry in fs::read_dir(dir).map_err(|_| "cannot list jobs")?.flatten() {
            let name = entry.file_name();
            let Some(id) = name
                .to_str()
                .and_then(|n| n.strip_suffix(".json"))
                .filter(|id| safe_id(id))
            else {
                continue;
            };
            if ids.contains(id) {
                continue;
            }
            if let Ok(m) = entry.metadata()
                && m.is_file()
                && let Ok(time) = m.modified()
            {
                recent.insert((time, id.to_string()));
                if recent.len() > MAX_TRACKED + 32 {
                    recent.pop_first();
                }
            }
        }
        let mut current = BTreeMap::new();
        for id in ids
            .into_iter()
            .chain(recent.into_iter().rev().map(|(_, id)| id))
        {
            if current.len() >= MAX_TRACKED {
                break;
            }
            let prev = self.jobs.get(&id);
            let Some(stamp) = mark(&dir.join(format!("{id}.json"))) else {
                continue;
            };
            if let Some(before) = prev
                && before.mark == stamp
            {
                current.insert(id, before.clone());
                continue;
            }
            let Some(job) = read(dir, &id)
                .ok()
                .and_then(|row| Job::parse(&row, stamp, owner))
            else {
                continue;
            };
            let previous = prev.map(|j| j.status);
            let new_reply = job.status == "idle" && prev.is_some_and(|j| j.reply != job.reply);
            if (baseline && job.status == "idle")
                || (!baseline
                    && (new_reply
                        || (previous != Some(job.status)
                            && (previous.is_some() || job.status != "running"))))
            {
                let kind = if job.active() {
                    "job_status"
                } else {
                    "job_ended"
                };
                events.push(json!({"kind":kind,"id":id,"previous":previous,"status":job.status}));
            }
            if let Some((reason, _)) = job.hint
                && prev.and_then(|p| p.hint) != job.hint
            {
                events.push(
                    json!({"kind":"terminal_hint","id":id,"reason":reason,"status":job.status}),
                );
            }
            if let Some(reason) = job.blocker
                && prev.map(|j| (j.blocker, j.retry_after, j.retry_at))
                    != Some((Some(reason), job.retry_after, job.retry_at))
            {
                let mut event =
                    json!({"kind":"blocker","id":id,"reason":reason,"status":job.status});
                if let Some(delay) = job.retry_after {
                    event["retryAfter"] = json!(delay);
                }
                if let Some(until) = job.retry_at {
                    event["retryAt"] = json!(until);
                }
                events.push(event);
            }
            current.insert(id, job);
        }
        for (id, prev) in &self.jobs {
            if prev.active() && !current.contains_key(id) {
                events.push(
                    json!({"kind":"job_ended","id":id,"previous":prev.status,"status":"removed"}),
                );
            }
        }
        self.jobs = current;
        self.messages(dir, baseline, events)
    }

    fn messages(&mut self, dir: &Path, baseline: bool, events: &mut Vec<Value>) -> Result<bool> {
        let path = dir.join(".inbox-v1");
        let next = mark(&path);
        if !baseline && !self.more && self.inbox == next {
            return Ok(false);
        }
        self.inbox = next;
        self.more = false;
        let Some(bytes) = team_space::read(&path, 2 << 20)? else {
            self.seq = 0;
            return Ok(false);
        };
        let rows: Vec<Value> = serde_json::from_slice(&bytes).map_err(|_| "invalid team inbox")?;
        let end = rows.last().and_then(|r| r["seq"].as_u64()).unwrap_or(0);
        if end < self.seq {
            self.seq = 0
        }
        let answered: BTreeSet<_> = rows
            .iter()
            .filter(|r| matches!(r["type"].as_str(), Some("reply" | "ack")) && r["from"] == "lead")
            .filter_map(|r| r["ref"].as_u64())
            .collect();
        let mut batch = Vec::new();
        for row in rows {
            let Some(seq) = row["seq"].as_u64().filter(|s| *s > self.seq) else {
                continue;
            };
            if row["to"] != "lead" {
                continue;
            }
            let kind = match (row["kind"].as_str(), row["type"].as_str()) {
                (Some("message"), Some("help")) if !answered.contains(&seq) => "help",
                (Some("message"), Some("reply")) => "reply",
                (Some("message"), Some("result")) if !answered.contains(&seq) => "result",
                (Some("message"), Some("ack")) => "ack",
                (Some("resource"), _) => "resource",
                (Some("message"), _) if !baseline && row["from"] == "user" => "guidance",
                _ => continue,
            };
            let mut event = json!({"kind":kind,"seq":seq});
            if let Some(from) = row["from"].as_str().filter(|s| safe_id(s) || *s == "user") {
                event["from"] = json!(from)
            }
            if matches!(kind, "reply" | "ack")
                && let Some(id) = row["ref"].as_u64()
            {
                event["ref"] = json!(id)
            }
            batch.push(event);
        }
        let truncated = batch.len() > INBOX_PAGE;
        self.seq = end;
        if truncated {
            if baseline {
                batch.drain(..batch.len() - INBOX_PAGE);
            } else {
                batch.truncate(INBOX_PAGE);
                self.seq = batch[INBOX_PAGE - 1]["seq"].as_u64().unwrap();
                self.more = true;
            }
        }
        events.extend(batch);
        Ok(truncated)
    }
}

impl Team {
    // The MCP connection stays responsive to cancellation, EOF and queued
    // requests. Do not consume the next frame here; serve() owns its buffer.
    fn pause(&self, duration: Duration) -> bool {
        match self.buffered_request {
            None => {
                thread::sleep(duration);
                false
            }
            Some(true) => true,
            Some(false) => {
                let mut input = libc::pollfd {
                    fd: libc::STDIN_FILENO,
                    events: libc::POLLIN,
                    revents: 0,
                };
                // SAFETY: input is one live pollfd and poll borrows it only for this call.
                unsafe { libc::poll(&mut input, 1, duration.as_millis().max(1) as i32) != 0 }
            }
        }
    }

    pub(super) fn sleep_until_update(&mut self, args: &Value) -> Result<Value> {
        let fields = args.as_object().ok_or("invalid arguments")?;
        if fields
            .keys()
            .any(|k| !matches!(k.as_str(), "ids" | "cursor" | "timeout_ms" | "until"))
        {
            return Err("unknown argument");
        }
        let ids = args["ids"]
            .as_array()
            .filter(|a| (1..=20).contains(&a.len()))
            .ok_or("list 1 to 20 running job IDs")?;
        let mut watched = BTreeMap::new();
        for id in ids {
            let id = id.as_str().filter(|s| safe_id(s)).ok_or("invalid job ID")?;
            if watched.insert(id, None).is_some() {
                return Err("duplicate job ID");
            }
        }
        let owner =
            handoff::leader(self.cfg["leader"].as_str().ok_or("leader required")?)?.to_owned();
        let decisions = match fields.get("until") {
            None => self.cfg["mode"] == "coordinate" && watched.len() > 1,
            Some(v) if v == "decision" => true,
            Some(v) if v == "any" => false,
            _ => return Err("invalid wait mode"),
        };
        let limit = wait_limit(decisions);
        let ms = fields
            .get("timeout_ms")
            .map_or(Ok(limit), |v| {
                v.as_u64()
                    .filter(|m| (1..=crate::SHIFT_WAIT_SECS * 1_000).contains(m))
                    .ok_or("invalid timeout")
            })?
            .min(limit);
        let mut snapshot = match fields.get("cursor") {
            Some(v) => self.updates.get(v.as_str().ok_or(INVALID)?)?.clone(),
            None => Snapshot::default(),
        };
        let mut baseline = !fields.contains_key("cursor");
        let start = Instant::now();
        let deadline = start + Duration::from_millis(ms);
        let mut events = Vec::new();
        let mut truncated = false;
        let mut reports = BTreeMap::new();
        let excerpt = if decisions && watched.len() > 1 {
            GROUP_EXCERPT
        } else {
            512
        };
        let mut attention = false;
        let mut settling = BTreeMap::new();
        let reason = loop {
            self.reap();
            if self.transferring() {
                return Err("team changed; resume the team");
            }
            // Always check the current state, including on cursor reuse. A
            // worker can finish between dispatch and the first sleep call.
            for (&id, last) in &mut watched {
                let stamp = mark(&self.state().join(format!("{id}.json"))).ok_or("unknown job")?;
                if *last == Some(stamp) && !settling.contains_key(id) {
                    continue;
                }
                let row = read(self.state(), id)?;
                let job = Job::parse(&row, stamp, &owner).ok_or("unknown job or owner")?;
                *last = Some(stamp);
                // Re-read already returned jobs if a user starts a follow-up while we wait.
                reports.remove(id);
                // A blocked worker posts its resource request before the final
                // report. Allow the guard a bounded window to finish that turn.
                if decisions
                    && job.blocker == Some("limit")
                    && job.status == "running"
                    && self.backups.contains_key(id)
                    && settling.entry(id).or_insert_with(Instant::now).elapsed()
                        < Duration::from_secs(8)
                {
                    continue;
                }
                settling.remove(id);
                let previous = snapshot.jobs.insert(id.to_owned(), job.clone());
                if job.status == "running"
                    && job.blocker.is_none()
                    && (job.hint.is_none() || job.hint == previous.and_then(|p| p.hint))
                {
                    continue;
                }
                let mut event = json!({"kind":"job_status","id":id,"status":job.status});
                if let Some((reason, _)) = job.hint {
                    event["kind"] = json!("terminal_hint");
                    event["reason"] = json!(reason);
                } else if let Some(reason) = job.blocker {
                    event["kind"] = json!("blocker");
                    event["reason"] = json!(reason);
                } else if matches!(job.status, "done" | "idle" | "failed" | "blocked")
                    && let Some(report) = row["report"].as_str().filter(|s| !s.is_empty())
                {
                    let end = report.floor_char_boundary(excerpt);
                    event["report"] = json!(&report[..end]);
                    event["truncated"] = json!(end < report.len());
                }
                let urgent = needs_attention(&row);
                if urgent {
                    attention = true;
                    event["attention"] = json!(true);
                }
                reports.insert(id, event);
            }
            let mut messages = Vec::new();
            truncated |= snapshot.messages(self.state(), baseline, &mut messages)?;
            messages.retain(|e| {
                e["from"]
                    .as_str()
                    .is_some_and(|id| id == "user" || watched.contains_key(id))
                    && e["kind"] != "ack"
                    && (!baseline || e["kind"] != "reply")
            });
            attention |= messages.iter().any(|e| {
                e["kind"] != "result"
                    && !(e["kind"] == "resource"
                        && e["from"]
                            .as_str()
                            .is_some_and(|id| settling.contains_key(id)))
            });
            events.extend(messages);
            baseline = false;
            if attention
                || reports.len() == watched.len()
                || (!decisions && (!events.is_empty() || !reports.is_empty()))
                || events.len() >= INBOX_PAGE
            {
                break "event";
            }
            let remaining = deadline.saturating_duration_since(Instant::now());
            if remaining.is_zero() {
                break "timeout";
            }
            if snapshot.more {
                continue;
            }
            if self.pause(remaining.min(Duration::from_millis(300))) {
                break "interrupted";
            }
        };
        let mut replacements = Vec::new();
        if decisions && reason == "event" && !events.iter().any(|e| e["kind"] == "guidance") {
            for (&id, event) in &mut reports {
                if event["reason"] != "limit"
                    || event["kind"] != "blocker"
                    || event["status"] != "idle"
                    || !self.backups.contains_key(id)
                    || Instant::now() >= deadline
                    || self.pause(Duration::ZERO)
                {
                    continue;
                }
                match self.route_limit(id) {
                    Ok(route) => {
                        replacements.push(route["replacement"].clone());
                        *event = route;
                    }
                    Err(message) => event["handoffSkipped"] = json!(message),
                }
            }
        }
        snapshot
            .jobs
            .retain(|id, _| watched.contains_key(id.as_str()));
        let cursor = self.updates.remember(snapshot)?;
        let remaining: Vec<Value> = watched
            .keys()
            .copied()
            .filter(|id| {
                reports
                    .get(id)
                    .is_none_or(|event| event["status"] == "running")
            })
            .map(|id| json!(id))
            .chain(replacements)
            .collect();
        let events: Vec<_> = reports.into_values().chain(events).collect();
        Ok(
            json!({"cursor":cursor,"events":events,"reason":reason,"remaining":remaining,
                  "attention":attention,"elapsed_ms":start.elapsed().as_millis(),"truncated":truncated}),
        )
    }
}

impl Team {
    pub(super) fn wait_updates(&mut self, args: &Value) -> Result<Value> {
        let fields = args.as_object().ok_or("invalid arguments")?;
        if fields
            .keys()
            .any(|k| !matches!(k.as_str(), "cursor" | "timeout_ms"))
        {
            return Err("unknown argument");
        }
        let token = fields
            .get("cursor")
            .map_or(Ok(""), |v| v.as_str().ok_or(INVALID))?;
        let ms = fields.get("timeout_ms").map_or(Ok(0), |v| {
            v.as_u64().filter(|m| *m <= 12000).ok_or("invalid timeout")
        })?;
        let owner =
            handoff::leader(self.cfg["leader"].as_str().ok_or("leader required")?)?.to_owned();
        let baseline = token.is_empty();
        let mut snapshot = if baseline {
            Snapshot::default()
        } else {
            self.updates.get(token)?.clone()
        };
        let deadline = Instant::now() + Duration::from_millis(ms);
        let mut events = Vec::new();
        loop {
            self.reap();
            let truncated = if baseline || snapshot.changed(self.state()) {
                snapshot.collect(self, &owner, baseline, &mut events)?
            } else {
                false
            };
            if baseline || !events.is_empty() || Instant::now() >= deadline {
                let cursor = self.updates.remember(snapshot)?;
                return Ok(
                    json!({"cursor":cursor,"events":events,"baseline":baseline,"truncated":truncated}),
                );
            }
            thread::sleep(
                deadline
                    .saturating_duration_since(Instant::now())
                    .min(Duration::from_millis(80)),
            );
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::time::Instant;

    const LEADER: &str = "11111111-1111-4111-8111-111111111111";
    const OTHER: &str = "22222222-2222-4222-8222-222222222222";

    #[test]
    fn terminal_hints_wake_both_waits_once_without_fabricating_a_blocker() {
        let dir = temp_state();
        let mut team = team(&dir, LEADER);
        let id = unique().unwrap();
        job(&dir, &id, LEADER, "running", None);
        let mut row = read(&dir, &id).unwrap();
        row["terminalHint"] = json!("login");
        row["hintAt"] = json!(1);
        save(&dir, &row).unwrap();
        let change = team.wait_updates(&json!({})).unwrap();
        assert_eq!(kinds(&change), ["terminal_hint"]);
        let mut args = json!({"ids":[id], "until":"decision", "timeout_ms":5});
        let result = team.sleep_until_update(&args).unwrap();
        assert_eq!(result["attention"], true);
        assert_eq!(result["remaining"], json!([id]));
        assert_eq!(result["events"][0]["reason"], "login");
        assert_eq!(result["events"][0]["kind"], "terminal_hint");
        args["cursor"] = result["cursor"].clone();
        assert_eq!(team.sleep_until_update(&args).unwrap()["reason"], "timeout");
        row["terminalHint"] = json!("a secret from the screen");
        save(&dir, &row).unwrap();
        assert_eq!(team.sleep_until_update(&args).unwrap()["reason"], "timeout");
        assert!(read(&dir, &id).unwrap()["blocker"].is_null());
        fs::remove_dir_all(dir).unwrap();
    }

    fn temp_state() -> PathBuf {
        let dir = std::env::temp_dir().join(format!("nekyia-signals-{}", unique().unwrap()));
        fs::create_dir(&dir).unwrap();
        dir
    }

    fn team(dir: &Path, leader: &str) -> Team {
        Team::new(
            json!({"leader": leader, "state": dir}),
            roster::Roster {
                slots: vec![],
                limit: 0,
            },
        )
        .unwrap()
    }

    fn job(dir: &Path, id: &str, leader: &str, status: &str, blocker: Option<&str>) {
        let mut record = json!({
            "id": id,
            "leader": leader,
            "interactive": true,
            "profile": "pi",
            "slot": "pi",
            "started": 1,
            "status": status,
        });
        if let Some(reason) = blocker {
            record["blocker"] = json!(reason);
        }
        save(dir, &record).unwrap();
    }

    fn inbox(dir: &Path, rows: &[Value]) {
        team_space::write(&dir.join(".inbox-v1"), &serde_json::to_vec(rows).unwrap()).unwrap();
    }

    fn kinds(result: &Value) -> Vec<&str> {
        result["events"]
            .as_array()
            .unwrap()
            .iter()
            .filter_map(|event| event["kind"].as_str())
            .collect()
    }

    fn cursor(result: &Value) -> String {
        result["cursor"].as_str().unwrap().to_owned()
    }

    #[test]
    fn deadlines_depend_only_on_wait_intent() {
        assert_eq!(wait_limit(true), 28_800_000);
        assert_eq!(wait_limit(false), 300_000);
    }

    #[test]
    fn only_ordinary_reports_may_be_batched() {
        let mut row = json!({"status":"idle","report":"ok"});
        assert!(!needs_attention(&row));
        for patch in [
            json!({"blocker":"limit"}),
            json!({"status":"cancelled"}),
            json!({"report":"  "}),
            json!({"failure":"exit 1"}),
            json!({"outcome":{"checks":[{"status":"failed"}]}}),
            json!({"outcome":{"verdict":"changes_requested"}}),
            json!({"reviewOf":"author"}),
        ] {
            let mut other = row.clone();
            other
                .as_object_mut()
                .unwrap()
                .extend(patch.as_object().unwrap().clone());
            assert!(needs_attention(&other), "{other}");
        }
        row["reviewOf"] = json!("author");
        row["outcome"] = json!({"verdict":"approved"});
        assert!(!needs_attention(&row));
    }

    #[test]
    fn blocker_event_keeps_retry_after_when_the_worker_is_already_closed() {
        let dir = temp_state();
        let mut lead = team(&dir, LEADER);
        let first = lead.wait_updates(&json!({"timeout_ms":0})).unwrap();
        let mut row = json!({
            "id":"aaaaaaaaaaaaaaaaaaaaaaaa",
            "leader":LEADER,
            "interactive":true,
            "profile":"pi",
            "slot":"pi",
            "status":"done",
            "blocker":"limit",
            "resourceAt":100,
            "retryAfter":45
        });
        save(&dir, &row).unwrap();
        let result = lead
            .wait_updates(&json!({"cursor":cursor(&first),"timeout_ms":0}))
            .unwrap();
        let event = result["events"]
            .as_array()
            .unwrap()
            .iter()
            .find(|event| event["kind"] == "blocker")
            .unwrap();
        assert_eq!(event["status"], "done");
        assert_eq!(event["retryAfter"], 45);
        assert_eq!(event["retryAt"], 145);

        row["retryAfter"] = json!(60);
        save(&dir, &row).unwrap();
        let result = lead
            .wait_updates(&json!({"cursor":cursor(&result),"timeout_ms":0}))
            .unwrap();
        let event = result["events"]
            .as_array()
            .unwrap()
            .iter()
            .find(|event| event["kind"] == "blocker")
            .unwrap();
        assert_eq!(event["retryAfter"], 60);
        assert_eq!(event["retryAt"], 160);
        fs::remove_dir_all(dir).unwrap();
    }

    #[test]
    fn queued_results_wait_but_an_unanswered_question_breaks_a_group_wait() {
        let dir = temp_state();
        let a = "aaaaaaaaaaaaaaaaaaaaaaaa";
        let b = "bbbbbbbbbbbbbbbbbbbbbbbb";
        let mut lead = team(&dir, LEADER);
        lead.cfg["mode"] = json!("coordinate");
        for id in [a, b] {
            job(&dir, id, LEADER, "running", None);
        }
        let mut row = read(&dir, a).unwrap();
        row["status"] = json!("idle");
        row["report"] = json!("好".repeat(700));
        save(&dir, &row).unwrap();
        let result =
            json!({"seq":1,"kind":"message","type":"result","to":"lead","from":a,"text":"PRIVATE"});
        inbox(&dir, std::slice::from_ref(&result));
        let mut args = json!({"ids":[a,b],"timeout_ms":5});
        let timed = lead.sleep_until_update(&args).unwrap();
        assert_eq!(timed["reason"], "timeout");
        assert_eq!(kinds(&timed), ["job_status", "result"]);
        assert_eq!(
            timed["events"][0]["report"].as_str().unwrap().len(),
            GROUP_EXCERPT
        );
        assert_eq!(timed["remaining"], json!([b]));
        assert!(!timed.to_string().contains("PRIVATE"));
        args["cursor"] = timed["cursor"].clone();
        inbox(
            &dir,
            &[
                result,
                json!({"seq":2,"kind":"message","to":"lead","from":b,"type":"help","text":"PRIVATE"}),
            ],
        );
        let wake = lead.sleep_until_update(&args).unwrap();
        assert_eq!(wake["reason"], "event");
        assert_eq!(wake["attention"], true);
        assert_eq!(kinds(&wake), ["job_status", "help"]);
        assert!(!wake.to_string().contains("PRIVATE"));
        fs::remove_dir_all(dir).unwrap();
    }

    #[test]
    fn sleep_rechecks_jobs_without_polling_the_model() {
        let dir = temp_state();
        let id = "aaaaaaaaaaaaaaaaaaaaaaaa";
        let other = "bbbbbbbbbbbbbbbbbbbbbbbb";
        job(&dir, id, LEADER, "running", None);
        job(&dir, other, OTHER, "idle", None);
        let mut lead = team(&dir, LEADER);
        for ids in [
            json!([]),
            json!([other]),
            json!([id, id]),
            json!(["../bad"]),
        ] {
            assert!(
                lead.sleep_until_update(&json!({"ids":ids, "timeout_ms":1}))
                    .is_err()
            );
        }
        let args = json!({"ids":[id], "timeout_ms":5});
        let first = lead.sleep_until_update(&args).unwrap();
        assert_eq!(first["reason"], "timeout");
        assert!(kinds(&first).is_empty());
        lead.buffered_request = Some(true);
        assert_eq!(
            lead.sleep_until_update(&args).unwrap()["reason"],
            "interrupted"
        );
        lead.buffered_request = None;
        let copy = dir.clone();
        let writer = thread::spawn(move || {
            thread::sleep(Duration::from_millis(80));
            let mut row = read(&copy, id).unwrap();
            row["status"] = json!("idle");
            row["report"] = json!("好".repeat(200));
            row["task"] = json!("PRIVATE");
            save(&copy, &row).unwrap();
        });
        let reply = lead
            .sleep_until_update(&json!({"ids":[id],"cursor":cursor(&first),"timeout_ms":2000}))
            .unwrap();
        writer.join().unwrap();
        assert_eq!(reply["reason"], "event");
        assert_eq!(reply["events"][0]["report"].as_str().unwrap().len(), 510);
        assert_eq!(reply["events"][0]["truncated"], true);
        assert!(!reply.to_string().contains("PRIVATE"));
        assert_eq!(lead.sleep_until_update(&args).unwrap()["reason"], "event");
        job(&dir, id, LEADER, "running", Some("limit"));
        assert_eq!(kinds(&lead.sleep_until_update(&args).unwrap()), ["blocker"]);
        job(&dir, id, LEADER, "running", None);
        inbox(
            &dir,
            &[
                json!({"seq":1,"kind":"message","type":"help","to":"lead","from":id,"text":"PRIVATE"}),
            ],
        );
        let help = lead.sleep_until_update(&args).unwrap();
        assert_eq!(kinds(&help), ["help"]);
        assert!(!help.to_string().contains("PRIVATE"));
        assert_eq!(
            lead.sleep_until_update(&json!({"ids":[id],"cursor":cursor(&help),"timeout_ms":5}))
                .unwrap()["reason"],
            "timeout"
        );
        fs::remove_dir_all(dir).unwrap();
    }

    #[test]
    fn baseline_hints_are_owner_scoped_bounded_and_never_wait() {
        let dir = temp_state();
        let own = "aaaaaaaaaaaaaaaaaaaaaaaa";
        let hidden = "bbbbbbbbbbbbbbbbbbbbbbbb";
        let asker = "cccccccccccccccccccccccc";
        job(&dir, own, LEADER, "running", Some("limit"));
        job(&dir, hidden, OTHER, "running", Some("access"));
        inbox(
            &dir,
            &[
                json!({"seq":1,"kind":"message","type":"help","from":asker,"to":"lead","text":"SECRET HELP"}),
                json!({"seq":2,"kind":"message","type":"reply","from":asker,"to":"lead","ref":1,"text":"SECRET REPLY","artifact":"private/x"}),
                json!({"seq":3,"kind":"resource","from":asker,"to":"lead","text":"SECRET RESOURCE"}),
                json!({"seq":4,"kind":"message","type":"help","from":asker,"to":hidden,"text":"not for lead"}),
                json!({"seq":5,"kind":"message","from":asker,"to":"lead","text":"plain message ignored"}),
                json!({"seq":6,"kind":"resource","from":"../../bad id","to":"lead","text":"bad actor"}),
            ],
        );
        let mut t = team(&dir, LEADER);
        let started = Instant::now();
        let base = t.wait_updates(&json!({"timeout_ms":12000})).unwrap();
        assert!(started.elapsed() < Duration::from_secs(1));
        assert_eq!(base["baseline"], true);
        assert_eq!(base["truncated"], false);
        let events = base["events"].as_array().unwrap();
        assert!(
            events
                .iter()
                .any(|e| e["kind"] == "blocker" && e["id"] == own && e["reason"] == "limit")
        );
        assert!(
            events
                .iter()
                .any(|e| e["kind"] == "help" && e["seq"] == 1 && e["from"] == asker)
        );
        assert!(
            events
                .iter()
                .any(|e| e["kind"] == "reply" && e["seq"] == 2 && e["ref"] == 1)
        );
        assert!(
            events
                .iter()
                .any(|e| e["kind"] == "resource" && e["seq"] == 3)
        );
        assert!(
            events
                .iter()
                .any(|e| e["kind"] == "resource" && e["seq"] == 6 && e.get("from").is_none())
        );
        assert!(!base.to_string().contains(hidden));
        assert!(!base.to_string().contains("SECRET"));
        assert!(!base.to_string().contains("private/x"));
        assert!(!kinds(&base).contains(&"job_status")); // running is not hinted
        let _ = fs::remove_dir_all(dir);
    }

    #[test]
    fn subsequent_calls_report_status_end_blocker_and_inbox_without_text() {
        let dir = temp_state();
        let id = "aaaaaaaaaaaaaaaaaaaaaaaa";
        job(&dir, id, LEADER, "running", None);
        let mut t = team(&dir, LEADER);
        let base = t.wait_updates(&json!({})).unwrap();
        assert_eq!(base["events"], json!([]));
        let c0 = cursor(&base);

        job(&dir, id, LEADER, "idle", None);
        let idle = t
            .wait_updates(&json!({"cursor":c0, "timeout_ms":0}))
            .unwrap();
        assert_eq!(idle["baseline"], false);
        assert_eq!(kinds(&idle), vec!["job_status"]);
        assert_eq!(idle["events"][0]["previous"], "running");
        assert_eq!(idle["events"][0]["status"], "idle");
        let c1 = cursor(&idle);

        job(&dir, id, LEADER, "idle", Some("access"));
        let blocked = t.wait_updates(&json!({"cursor":c1})).unwrap();
        assert_eq!(kinds(&blocked), vec!["blocker"]);
        assert_eq!(blocked["events"][0]["reason"], "access");
        assert_eq!(blocked["events"][0]["status"], "idle");
        let c2 = cursor(&blocked);

        job(&dir, id, LEADER, "done", Some("access"));
        let ended = t.wait_updates(&json!({"cursor":c2})).unwrap();
        assert_eq!(kinds(&ended), vec!["job_ended"]);
        assert_eq!(ended["events"][0]["previous"], "idle");
        assert_eq!(ended["events"][0]["status"], "done");
        let c3 = cursor(&ended);

        // Repeating the same state must not replay events.
        let again = t.wait_updates(&json!({"cursor":c3})).unwrap();
        assert_eq!(again["events"], json!([]));
        let c4 = cursor(&again);

        let worker = "cccccccccccccccccccccccc";
        inbox(
            &dir,
            &[json!({"seq":1,"kind":"resource","from":worker,"to":"lead","text":"SECRET BODY"})],
        );
        let resource = t
            .wait_updates(&json!({"cursor":c4, "timeout_ms":0}))
            .unwrap();
        assert_eq!(kinds(&resource), vec!["resource"]);
        assert_eq!(resource["events"][0]["seq"], 1);
        assert_eq!(resource["events"][0]["from"], worker);
        assert!(!resource.to_string().contains("SECRET"));
        let _ = fs::remove_dir_all(dir);
    }

    #[test]
    fn malformed_corrupt_out_of_scope_and_invalid_args_fail_closed() {
        let dir = temp_state();
        let mut t = team(&dir, LEADER);
        let base = t.wait_updates(&json!({})).unwrap();
        let valid = cursor(&base);
        assert!(valid.len() < 200);
        let mut flipped = valid.clone().into_bytes();
        let index = flipped.len() - 3;
        flipped[index] = if flipped[index] == b'A' { b'B' } else { b'A' };
        for bad in [
            String::from("junk"),
            String::from("u1."),
            String::from_utf8(flipped).unwrap(),
            format!("{valid}="),
            "u2.abc".into(),
        ] {
            assert_eq!(
                t.wait_updates(&json!({"cursor":bad})),
                Err("invalid cursor")
            );
        }
        let mut other = team(&dir, OTHER);
        assert_eq!(
            other.wait_updates(&json!({"cursor":valid})),
            Err("invalid cursor")
        );
        for bad in [
            json!([]),
            json!({"extra":1}),
            json!({"cursor":5}),
            json!({"timeout_ms":-1}),
            json!({"timeout_ms":12001}),
            json!({"timeout_ms":"1"}),
            json!({"cursor":"","x":true}),
        ] {
            assert!(t.wait_updates(&bad).is_err());
        }
        assert!(t.wait_updates(&json!({"timeout_ms":0})).is_ok());
        let _ = fs::remove_dir_all(dir);
    }

    #[test]
    fn wait_wakes_on_finish_and_ignores_other_leaders_and_text_changes() {
        let dir = temp_state();
        let own = "aaaaaaaaaaaaaaaaaaaaaaaa";
        let other = "bbbbbbbbbbbbbbbbbbbbbbbb";
        job(&dir, own, LEADER, "running", None);
        job(&dir, other, OTHER, "running", None);
        let mut t = team(&dir, LEADER);
        let c0 = cursor(&t.wait_updates(&json!({})).unwrap());

        let finish_dir = dir.clone();
        let finish = thread::spawn(move || {
            thread::sleep(Duration::from_millis(120));
            job(&finish_dir, own, LEADER, "done", None);
        });
        let started = Instant::now();
        let woke = t
            .wait_updates(&json!({"cursor":c0, "timeout_ms":4000}))
            .unwrap();
        finish.join().unwrap();
        assert!(started.elapsed() < Duration::from_millis(1500));
        assert_eq!(kinds(&woke), vec!["job_ended"]);

        // Another leader's state change must not emit an event or wake early.
        let c1 = cursor(&woke);
        let quiet_dir = dir.clone();
        let quiet = thread::spawn(move || {
            thread::sleep(Duration::from_millis(80));
            job(&quiet_dir, other, OTHER, "failed", None);
        });
        let started = Instant::now();
        let observed = t
            .wait_updates(&json!({"cursor":c1, "timeout_ms":220}))
            .unwrap();
        quiet.join().unwrap();
        assert_eq!(observed["events"], json!([]));
        assert!(started.elapsed() >= Duration::from_millis(180));
        let _ = fs::remove_dir_all(dir);
    }

    #[test]
    fn wait_wakes_on_blocker_and_inbox_and_handles_inbox_reset() {
        let dir = temp_state();
        let id = "aaaaaaaaaaaaaaaaaaaaaaaa";
        let worker = "cccccccccccccccccccccccc";
        job(&dir, id, LEADER, "running", None);
        let mut t = team(&dir, LEADER);
        let c0 = cursor(&t.wait_updates(&json!({})).unwrap());

        let blocker_dir = dir.clone();
        let sender = thread::spawn(move || {
            thread::sleep(Duration::from_millis(100));
            // In-place rewrite must still wake the bounded metadata polling.
            fs::write(
                blocker_dir.join(format!("{id}.json")),
                json!({"id":id,"leader":LEADER,"interactive":true,"profile":"pi","slot":"pi","started":1,"status":"running","blocker":"connection"}).to_string(),
            )
            .unwrap();
        });
        let started = Instant::now();
        let woke = t
            .wait_updates(&json!({"cursor":c0, "timeout_ms":3000}))
            .unwrap();
        sender.join().unwrap();
        assert!(started.elapsed() < Duration::from_millis(1200));
        assert_eq!(kinds(&woke), vec!["blocker"]);
        assert_eq!(woke["events"][0]["reason"], "connection");
        let c1 = cursor(&woke);

        let inbox_dir = dir.clone();
        let sender = thread::spawn(move || {
            thread::sleep(Duration::from_millis(100));
            inbox(
                &inbox_dir,
                &[
                    json!({"seq":7,"kind":"message","type":"reply","from":worker,"to":"lead","ref":4,"text":"SECRET"}),
                ],
            );
        });
        let started = Instant::now();
        let reply = t
            .wait_updates(&json!({"cursor":c1, "timeout_ms":3000}))
            .unwrap();
        sender.join().unwrap();
        assert!(started.elapsed() < Duration::from_millis(1200));
        assert_eq!(kinds(&reply), vec!["reply"]);
        assert_eq!(reply["events"][0]["seq"], 7);
        assert_eq!(reply["events"][0]["ref"], 4);
        let c2 = cursor(&reply);

        // A restarted inbox with lower sequence numbers is delivered safely.
        inbox(
            &dir,
            &[json!({"seq":1,"kind":"resource","from":worker,"to":"lead","text":"again"})],
        );
        let reset = t.wait_updates(&json!({"cursor":c2})).unwrap();
        assert_eq!(kinds(&reset), vec!["resource"]);
        assert_eq!(reset["events"][0]["seq"], 1);
        let _ = fs::remove_dir_all(dir);
    }
}
