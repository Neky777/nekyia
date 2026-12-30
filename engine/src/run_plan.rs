//! Private lead-authored run plan. A single atomic snapshot holds a graph and
//! its bounded, ordered updates. Replay checks the same invariants as a write.
//! Jobs and artifact references are data only. Resume never probes a worker.
use crate::team_space::{self, Result};
use serde_json::{Value, json};
use std::{collections::HashSet, io::ErrorKind, os::unix::fs::MetadataExt, path::Path};

const FILE: &str = ".plan-v1";
const LOCK: &str = ".plan-lock";
const MAX_FILE: usize = 3 << 20;
const STEPS: usize = 32;
const CHECKPOINTS: usize = 32;
const MAX_REVISION: u64 = (1 << 53) - 1;
const INVALID: &str = "invalid stored run plan";
const CONFLICT: &str = "plan revision conflict, resume before retrying";

fn fields(value: &Value, allowed: &[&str]) -> Result<()> {
    let map = value.as_object().ok_or("expected plan object")?;
    if map.keys().any(|k| !allowed.contains(&k.as_str())) {
        return Err("unexpected plan field");
    }
    Ok(())
}

fn revision(value: &Value) -> Result<u64> {
    value["revision"]
        .as_u64()
        .filter(|r| *r <= MAX_REVISION)
        .ok_or("expected current integer plan revision")
}

fn line(value: &Value, limit: usize) -> Result<&str> {
    value
        .as_str()
        .filter(|s| {
            s.len() <= limit
                && !s.trim().is_empty()
                && !s
                    .chars()
                    .any(|c| c.is_control() || matches!(c, '\u{2028}' | '\u{2029}'))
        })
        .ok_or("expected short single-line plan text")
}

fn id(value: &Value) -> Result<&str> {
    value
        .as_str()
        .filter(|s| {
            (1..=48).contains(&s.len())
                && s.bytes().enumerate().all(|(i, b)| {
                    b.is_ascii_lowercase()
                        || b.is_ascii_digit()
                        || (i > 0 && matches!(b, b'_' | b'-'))
                })
        })
        .ok_or("invalid plan step ID")
}

fn list(value: &Value, min: usize, max: usize) -> Result<&[Value]> {
    value
        .as_array()
        .filter(|a| (min..=max).contains(&a.len()))
        .map(Vec::as_slice)
        .ok_or("invalid plan array or length")
}

struct Step<'a> {
    id: &'a str,
    title: &'a str,
    deps: Vec<&'a str>,
    status: &'a str,
    job: Option<&'a str>,
    checkpoints: usize,
}

// Keep the effective assignment and resulting revision with each checkpoint.
// Only explicitly selected data crosses the boundary into the saved plan.
struct Checkpoint<'a> {
    id: &'a str,
    revision: u64,
    status: &'a str,
    job: Option<&'a str>,
    note: Option<&'a str>,
    artifacts: Option<&'a Value>,
}

impl Checkpoint<'_> {
    fn data(&self) -> Value {
        let mut out = json!({"revision":self.revision, "status":self.status});
        if let Some(job) = self.job {
            out["job"] = json!(job);
        }
        if let Some(note) = self.note {
            out["note"] = json!(note);
        }
        if let Some(refs) = self.artifacts {
            out["artifacts"] = refs.clone();
        }
        out
    }
}

#[derive(Default)]
struct Plan<'a> {
    revision: u64,
    title: Option<&'a str>,
    steps: Vec<Step<'a>>,
    updates: Vec<Checkpoint<'a>>,
}

impl<'a> Plan<'a> {
    fn new(value: &'a Value, revision: u64) -> Result<Self> {
        let mut plan = Self {
            title: Some(line(&value["title"], 128)?),
            revision,
            ..Self::default()
        };
        let mut ids = HashSet::new();
        for row in list(&value["steps"], 1, STEPS)? {
            fields(row, &["id", "title", "deps"])?;
            let key = id(&row["id"])?;
            if !ids.insert(key) {
                return Err("duplicate plan step");
            }
            let mut deps = vec![];
            if let Some(values) = row.get("deps") {
                for entry in list(values, 0, 8)? {
                    let dep = id(entry)?;
                    if dep == key || deps.contains(&dep) {
                        return Err("self or duplicate dependency");
                    }
                    deps.push(dep);
                }
            }
            plan.steps.push(Step {
                id: key,
                title: line(&row["title"], 128)?,
                deps,
                status: "pending",
                job: None,
                checkpoints: 0,
            });
        }
        if plan
            .steps
            .iter()
            .any(|s| s.deps.iter().any(|d| !ids.contains(d)))
        {
            return Err("unknown step dependency");
        }
        // Preserve the caller's order, including forward references.
        let mut resolved = HashSet::new();
        while resolved.len() < ids.len() {
            let before = resolved.len();
            for step in &plan.steps {
                if step.deps.iter().all(|d| resolved.contains(d)) {
                    resolved.insert(step.id);
                }
            }
            if resolved.len() == before {
                return Err("cyclic plan dependencies");
            }
        }
        Ok(plan)
    }

    fn decode(value: &'a Value) -> Result<Self> {
        fields(value, &["version", "revision", "title", "steps", "updates"])?;
        if value["version"] != 1 {
            return Err(INVALID);
        }
        let updates = list(&value["updates"], 0, STEPS * CHECKPOINTS)?;
        let base = revision(value)?
            .checked_sub(updates.len() as u64)
            .filter(|r| *r > 0)
            .ok_or(INVALID)?;
        let mut plan = Self::new(value, base)?;
        for update in updates {
            fields(
                update,
                &["revision", "id", "status", "job", "note", "artifacts"],
            )?;
            if revision(update)? != plan.revision + 1 {
                return Err(INVALID);
            }
            plan.update(update)?;
        }
        Ok(plan)
    }

    fn save(&self, path: &Path) -> Result<()> {
        let steps: Vec<_> = self
            .steps
            .iter()
            .map(|s| json!({"id":s.id,"title":s.title,"deps":s.deps}))
            .collect();
        let mut record = json!({"version":1,"revision":self.revision,"title":self.title,
                               "steps":steps});
        record["updates"] = Value::Array(
            self.updates
                .iter()
                .map(|checkpoint| {
                    let mut event = checkpoint.data();
                    event["id"] = json!(checkpoint.id);
                    event
                })
                .collect(),
        );
        let bytes = serde_json::to_vec(&record).map_err(|_| "cannot encode run plan")?;
        if bytes.len() > MAX_FILE {
            return Err("run plan too large");
        }
        team_space::write(path, &bytes)
    }

    fn index(&self, key: &str) -> Result<usize> {
        self.steps
            .iter()
            .position(|s| s.id == key)
            .ok_or("unknown plan step")
    }

    fn unmet(&self, step: &Step<'a>) -> Vec<&'a str> {
        step.deps
            .iter()
            .copied()
            .filter(|dep| {
                !self
                    .steps
                    .iter()
                    .any(|s| s.id == *dep && s.status == "done")
            })
            .collect()
    }

    fn update(&mut self, args: &'a Value) -> Result<()> {
        let i = self.index(id(&args["id"])?)?;
        let step = &self.steps[i];
        let next = args["status"].as_str().ok_or("missing plan status")?;
        let note = args.get("note").map(|v| line(v, 512)).transpose()?;
        let artifacts = args.get("artifacts");
        if let Some(refs) = artifacts {
            let mut seen = HashSet::new();
            for item in list(refs, 1, 4)? {
                if !seen.insert(line(item, 192)?) {
                    return Err("duplicate artifact reference");
                }
            }
        }
        let starting = match (step.status, next) {
            ("pending" | "blocked" | "interrupted", "running") => true,
            ("pending", "blocked") | ("running", "blocked" | "interrupted" | "done") => false,
            ("running" | "blocked" | "interrupted", same)
                if same == step.status && (note.is_some() || artifacts.is_some()) =>
            {
                false
            }
            _ => return Err("invalid plan step transition"),
        };
        if starting && !self.unmet(step).is_empty() {
            return Err("finish dependencies before starting this step");
        }
        let mut job = step.job;
        if let Some(value) = args.get("job") {
            let key = value
                .as_str()
                .filter(|s| s.len() == 24 && s.bytes().all(|b| b.is_ascii_hexdigit()))
                .ok_or("invalid plan job ID")?;
            if !starting && job != Some(key) {
                return Err("assign a job only when starting or resuming a step");
            }
            job = Some(key);
        }
        // Never evict a handoff or consume the last slot needed to finish.
        let reserve = match next {
            "done" => 0,
            "running" => 1,
            _ => 2,
        };
        if step.checkpoints + 1 + reserve > CHECKPOINTS {
            return Err("plan step checkpoint limit reached");
        }
        let step = &mut self.steps[i];
        step.status = next;
        step.job = job;
        step.checkpoints += 1;
        self.revision += 1;
        self.updates.push(Checkpoint {
            id: step.id,
            revision: self.revision,
            status: next,
            job,
            note,
            artifacts,
        });
        Ok(())
    }

    fn summary(&self) -> Value {
        let mut out = json!({"revision":self.revision,"title":self.title,
            "ready":[],"blocked":[],"running":[],"interrupted":[],"done":[]});
        let mut rows = vec![];
        for s in &self.steps {
            let group = match s.status {
                "pending" if self.unmet(s).is_empty() => "ready",
                "pending" => "blocked",
                status => status,
            };
            out[group].as_array_mut().unwrap().push(json!(s.id));
            rows.push(json!({"id":s.id,"title":s.title,"status":s.status,
                             "job":s.job,"checkpoints":s.checkpoints}));
        }
        out["steps"] = Value::Array(rows);
        out
    }

    fn detail(&self, key: &str) -> Result<Value> {
        let step = &self.steps[self.index(key)?];
        let mut history = vec![];
        for checkpoint in self.updates.iter().filter(|c| c.id == key) {
            let mut entry = checkpoint.data();
            entry["job"] = json!(checkpoint.job);
            history.push(entry);
        }
        Ok(json!({"revision":self.revision,"step":{
            "id":step.id,"title":step.title,"status":step.status,"job":step.job,
            "deps":step.deps,"unmet":self.unmet(step),"checkpoints":history
        }}))
    }
}

fn load(path: &Path) -> Result<Option<Value>> {
    match path.symlink_metadata() {
        Err(e) if e.kind() == ErrorKind::NotFound => return Ok(None),
        Ok(m)
            if m.is_file()
                && m.uid() == unsafe { libc::geteuid() }
                && m.mode() & 0o7777 == 0o600 => {}
        _ => return Err("unsafe run plan file"),
    }
    let bytes = team_space::read(path, MAX_FILE)?.ok_or(INVALID)?;
    serde_json::from_slice(&bytes)
        .map(Some)
        .map_err(|_| INVALID)
}

/// Call only for the active lead, with its trusted team state directory.
pub fn dispatch(dir: &Path, args: &Value) -> Result<Value> {
    let op = args["op"].as_str().ok_or("missing plan operation")?;
    match op {
        "resume" => fields(args, &["op"])?,
        "detail" => fields(args, &["op", "id"])?,
        "create" | "replace" => fields(args, &["op", "revision", "title", "steps"])?,
        "update" => fields(
            args,
            &["op", "revision", "id", "status", "job", "note", "artifacts"],
        )?,
        _ => return Err("unknown plan operation"),
    }
    let expected = match op {
        "resume" | "detail" => None,
        _ => Some(revision(args)?),
    };
    team_space::init(dir)?;
    let _guard = expected.map(|_| team_space::lock(dir, LOCK)).transpose()?;
    let path = dir.join(FILE);
    let record = load(&path)?;
    let mut plan = record
        .as_ref()
        .map(Plan::decode)
        .transpose()
        .map_err(|_| INVALID)?
        .unwrap_or_default();
    let Some(expected) = expected else {
        return if op == "detail" {
            plan.detail(id(&args["id"])?)
        } else {
            Ok(plan.summary())
        };
    };
    if expected != plan.revision {
        return Err(CONFLICT);
    }
    if plan.revision == MAX_REVISION {
        return Err("plan revision exhausted");
    }
    match op {
        "create" if record.is_some() => return Err("plan exists, use replace intentionally"),
        "replace" if record.is_none() => return Err("no plan to replace"),
        "create" | "replace" => plan = Plan::new(args, plan.revision + 1)?,
        _ => plan.update(args)?,
    }
    plan.save(&path)?;
    Ok(plan.summary())
}

/// Narrow desktop bridge to the same private plan used by the lead tool. The
/// desktop may only resume, inspect one step, or update the status and optional
/// note at the current revision. Creating, replacing, job assignment and
/// artifact references stay lead-only. No command is run and no referenced
/// file is opened.
pub fn desktop(dir: &Path, args: &Value) -> Result<Value> {
    let request = match args["op"].as_str() {
        Some("plan_resume") => {
            fields(args, &["op"])?;
            json!({"op":"resume"})
        }
        Some("plan_detail") => {
            fields(args, &["op", "id"])?;
            json!({"op":"detail","id":args["id"]})
        }
        Some("plan_update") => {
            fields(args, &["op", "id", "revision", "status", "note"])?;
            let mut request = json!({
                "op":"update",
                "id":args["id"],
                "revision":args["revision"],
                "status":args["status"],
            });
            if let Some(note) = args.get("note") {
                request["note"] = note.clone();
            }
            request
        }
        _ => return Err("unknown plan operation"),
    };
    dispatch(dir, &request)
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::{
        fs,
        os::unix::fs::{DirBuilderExt, PermissionsExt, symlink},
        path::PathBuf,
        sync::atomic::{AtomicUsize, Ordering},
    };

    const A: &str = "aaaaaaaaaaaaaaaaaaaaaaaa";
    const B: &str = "bbbbbbbbbbbbbbbbbbbbbbbb";

    struct State(PathBuf);

    impl State {
        fn new() -> Self {
            static NEXT: AtomicUsize = AtomicUsize::new(0);
            let dir = std::env::temp_dir().join(format!(
                "nk-plan-{}-{}",
                std::process::id(),
                NEXT.fetch_add(1, Ordering::Relaxed)
            ));
            fs::DirBuilder::new().mode(0o700).create(&dir).unwrap();
            Self(dir)
        }

        fn call(&self, args: Value) -> Result<Value> {
            dispatch(&self.0, &args)
        }

        fn bytes(&self) -> Vec<u8> {
            fs::read(self.0.join(FILE)).unwrap()
        }
    }

    impl Drop for State {
        fn drop(&mut self) {
            fs::remove_dir_all(&self.0).unwrap();
        }
    }

    fn create() -> Value {
        json!({"op":"create","revision":0,"title":"Ship","steps":[
            {"id":"verify","title":"Verify","deps":["build"]},
            {"id":"build","title":"Build"}
        ]})
    }

    fn update(revision: u64, status: &str) -> Value {
        json!({"op":"update","revision":revision,"id":"build","status":status})
    }

    #[test]
    fn resume_is_compact_and_gates_work_on_finished_dependencies() {
        let s = State::new();
        let resume = json!({"op":"resume"});
        let detail = json!({"op":"detail","id":"verify"});
        assert_eq!(s.call(resume.clone()).unwrap()["revision"], 0);
        assert!(!s.0.join(FILE).exists());
        assert!(s.call(detail.clone()).is_err());
        let first = s.call(create()).unwrap();
        assert_eq!(first["ready"], json!(["build"]));
        assert_eq!(first["blocked"], json!(["verify"]));
        assert_eq!(
            s.call(detail.clone()).unwrap()["step"]["unmet"],
            json!(["build"])
        );
        let mut early = update(1, "running");
        early["id"] = json!("verify");
        assert!(s.call(early).is_err());
        s.call(update(1, "running")).unwrap();
        let mut done = update(2, "done");
        done["note"] = json!("report ready");
        let finished = s.call(done).unwrap();
        assert_eq!(finished["ready"], json!(["verify"]));
        assert_eq!(finished["done"], json!(["build"]));
        assert_eq!(finished["blocked"], json!([]));
        assert!(!finished.to_string().contains("report ready"));
        assert_eq!(s.call(resume).unwrap(), finished);
        assert_eq!(s.call(detail).unwrap()["step"]["unmet"], json!([]));
        for status in ["running", "pending", "blocked", "interrupted", "done"] {
            assert!(s.call(update(3, status)).is_err());
        }
    }

    #[test]
    fn manual_blocks_cannot_bypass_outstanding_dependencies() {
        let s = State::new();
        let mut req = create();
        req["steps"][0]["deps"] = json!(["build", "review"]);
        req["steps"]
            .as_array_mut()
            .unwrap()
            .push(json!({"id":"review","title":"Review"}));
        let initial = s.call(req).unwrap();
        assert_eq!(initial["ready"], json!(["build", "review"]));
        let apply = |r, key: &str, status: &str| {
            let mut args = update(r, status);
            args["id"] = json!(key);
            s.call(args)
        };
        apply(1, "verify", "blocked").unwrap();
        apply(2, "build", "running").unwrap();
        apply(3, "review", "running").unwrap();
        apply(4, "build", "done").unwrap();
        assert!(apply(5, "verify", "running").is_err());
        let detail = s.call(json!({"op":"detail","id":"verify"})).unwrap();
        assert_eq!(detail["step"]["unmet"], json!(["review"]));
        assert_eq!(detail["step"]["checkpoints"].as_array().unwrap().len(), 1);
        let still_blocked = apply(5, "review", "done").unwrap();
        assert_eq!(still_blocked["blocked"], json!(["verify"]));
        assert_eq!(still_blocked["ready"], json!([]));
        let resumed = apply(6, "verify", "running").unwrap();
        assert_eq!(resumed["running"], json!(["verify"]));
    }

    #[test]
    fn handoff_keeps_prior_jobs_notes_and_inert_artifact_references() {
        for pause in ["blocked", "interrupted"] {
            let s = State::new();
            s.call(create()).unwrap();
            let mut start = update(1, "running");
            start["job"] = json!(A);
            s.call(start).unwrap();
            let mut check = update(2, "running");
            check["note"] = json!("собрано");
            check["artifacts"] = json!(["out/report.txt"]);
            check["job"] = json!(B);
            assert!(s.call(check.clone()).is_err());
            check.as_object_mut().unwrap().remove("job");
            s.call(check).unwrap();
            let stopped = s.call(update(3, pause)).unwrap();
            assert!(stopped[pause].as_array().unwrap().contains(&json!("build")));
            assert!(s.call(update(4, "done")).is_err());
            let mut restart = update(4, "running");
            restart["job"] = json!(B);
            s.call(restart).unwrap();
            let mut finish = update(5, "done");
            finish["note"] = json!("verified");
            let summary = s.call(finish).unwrap();
            assert_eq!(summary["steps"][1]["job"], B);
            assert_eq!(summary["steps"][1]["checkpoints"], 5);
            assert!(!summary.to_string().contains("out/report.txt"));
            let detail = s.call(json!({"op":"detail","id":"build"})).unwrap();
            let history = &detail["step"]["checkpoints"];
            assert_eq!(
                history[1],
                json!({"status":"running","revision":3,"job":A,
                "note":"собрано","artifacts":["out/report.txt"]})
            );
            assert_eq!(history[2]["status"], pause);
            assert_eq!(history[2]["job"], A);
            let saved: Value = serde_json::from_slice(&s.bytes()).unwrap();
            assert_eq!(saved["updates"][2]["job"], A);
            assert_eq!(saved["updates"][2]["revision"], 4);
            assert!(saved["updates"][2].get("op").is_none());
            assert_eq!(history[3]["job"], B);
            assert_eq!(
                history[4],
                json!({"revision":6,"status":"done","job":B,"note":"verified"})
            );
            assert!(!s.0.join("out").exists());
        }
    }

    #[test]
    fn writes_require_the_current_revision_and_explicit_replacement() {
        let s = State::new();
        let mut replace = create();
        replace["op"] = json!("replace");
        assert!(s.call(replace.clone()).is_err());
        for bad in [json!(1), json!(-1), json!("0"), json!(0.0), Value::Null] {
            let mut req = create();
            req["revision"] = bad;
            assert!(s.call(req).is_err());
        }
        for mut req in [create(), replace.clone(), update(0, "running")] {
            req.as_object_mut().unwrap().remove("revision");
            assert!(s.call(req).is_err());
        }
        s.call(create()).unwrap();
        let mut duplicate = create();
        duplicate["revision"] = json!(1);
        assert!(s.call(duplicate).is_err());
        let guard = team_space::lock(&s.0, LOCK).unwrap();
        assert!(s.call(update(1, "running")).is_err());
        drop(guard);
        s.call(update(1, "running")).unwrap();
        let before = s.bytes();
        assert_eq!(s.call(update(1, "done")), Err(CONFLICT));
        assert_eq!(s.call(replace.clone()), Err(CONFLICT));
        assert_eq!(s.bytes(), before);
        replace["revision"] = json!(2);
        replace["title"] = json!("Next");
        let next = s.call(replace).unwrap();
        assert_eq!(next["revision"], 3);
        assert_eq!(next["steps"][1]["checkpoints"], 0);
        assert_eq!(s.call(update(2, "running")), Err(CONFLICT));
        assert_eq!(s.call(json!({"op":"resume"})).unwrap(), next);
    }

    #[test]
    fn rejects_invalid_graphs_and_unsolicited_step_data() {
        let s = State::new();
        for (i, key, v) in [
            (1, "id", json!("verify")),
            (0, "id", json!("../escape")),
            (0, "deps", json!(["build", "build"])),
            (0, "deps", json!(["verify"])),
            (0, "deps", json!(["absent"])),
            (1, "deps", json!(["verify"])),
            (0, "deps", Value::Null),
            (1, "status", json!("done")),
            (1, "prompt", json!("unrequested")),
            (1, "title", json!(" ")),
            (0, "title", json!("я".repeat(65))),
            (0, "id", json!("a".repeat(49))),
        ] {
            let mut req = create();
            req["steps"][i][key] = v;
            assert!(s.call(req).is_err());
        }
        let mut req = create();
        req["steps"] = json!([]);
        assert!(s.call(req.clone()).is_err());
        req["steps"] = Value::Array(
            (0..=STEPS)
                .map(|i| json!({"id":i.to_string(),"title":"Test"}))
                .collect(),
        );
        assert!(s.call(req.clone()).is_err());
        req["steps"].as_array_mut().unwrap().pop();
        req["steps"][0]["deps"] = json!(["1", "2", "3", "4", "5", "6", "7", "8", "9"]);
        assert!(s.call(req.clone()).is_err());
        assert!(!s.0.join(FILE).exists());
        req["steps"][0]["deps"].as_array_mut().unwrap().pop();
        assert_eq!(s.call(req).unwrap()["blocked"], json!(["0"]));
    }

    #[test]
    fn rejects_invalid_transitions_and_unbounded_or_unexpected_inputs() {
        let s = State::new();
        s.call(create()).unwrap();
        for status in ["done", "interrupted", "pending", "unknown"] {
            assert!(s.call(update(1, status)).is_err());
        }
        for (k, v) in [
            ("note", json!("x".repeat(513))),
            ("note", json!("line\nbreak")),
            ("note", json!("\u{0}")),
            ("note", Value::Null),
            ("job", json!("short")),
            ("job", json!("z".repeat(24))),
            ("artifacts", json!(["same", "same"])),
            ("artifacts", json!([])),
            ("artifacts", json!(["a", "b", "c", "d", "e"])),
            ("artifacts", json!(["x".repeat(193)])),
            ("artifacts", json!([{"path":"file"}])),
            ("transcript", json!("unrequested")),
            ("id", json!("unknown")),
        ] {
            let mut req = update(1, "running");
            req[k] = v;
            assert!(s.call(req).is_err());
        }
        s.call(update(1, "running")).unwrap();
        assert!(s.call(update(2, "running")).is_err());
        assert!(s.call(update(2, "pending")).is_err());
        assert!(s.call(json!({"op":"resume","path":"other"})).is_err());
    }

    #[test]
    fn bounded_history_always_leaves_room_to_finish() {
        let s = State::new();
        s.call(create()).unwrap();
        for r in 1..=CHECKPOINTS - 2 {
            let mut req = update(r as u64, "blocked");
            req["note"] = json!("a".repeat(512));
            s.call(req).unwrap();
        }
        let mut extra = update(31, "blocked");
        extra["note"] = json!("one too many");
        assert!(s.call(extra).is_err());
        s.call(update(31, "running")).unwrap();
        let done = s.call(update(32, "done")).unwrap();
        assert_eq!(done["steps"][1]["checkpoints"], CHECKPOINTS);
        assert_eq!(done["revision"], 33);
    }

    #[test]
    fn corrupt_or_incompatible_data_is_never_overwritten() {
        let s = State::new();
        s.call(create()).unwrap();
        s.call(update(1, "running")).unwrap();
        let valid: Value = serde_json::from_slice(&s.bytes()).unwrap();
        let mut corrupt = vec![b"{".to_vec(), vec![b' '; MAX_FILE + 1]];
        for (path, bad) in [
            ("/version", json!(2)),
            ("/revision", json!(1)),
            ("/updates/0/status", json!("done")),
            ("/updates/0/revision", json!(9)),
            ("/steps/0/deps", json!(["verify"])),
        ] {
            let mut v = valid.clone();
            *v.pointer_mut(path).unwrap() = bad;
            corrupt.push(serde_json::to_vec(&v).unwrap());
        }
        for bytes in corrupt {
            team_space::write(&s.0.join(FILE), &bytes).unwrap();
            assert!(s.call(json!({"op":"resume"})).is_err());
            assert!(s.call(update(2, "done")).is_err());
            assert_eq!(s.bytes(), bytes);
        }
    }

    #[test]
    fn private_snapshot_refuses_links_and_open_permissions() {
        let s = State::new();
        s.call(create()).unwrap();
        let path = s.0.join(FILE);
        let target = s.0.join("other");
        for file in [&path, &s.0.join(LOCK)] {
            assert_eq!(file.metadata().unwrap().mode() & 0o777, 0o600);
        }
        fs::set_permissions(&path, fs::Permissions::from_mode(0o644)).unwrap();
        assert!(s.call(json!({"op":"resume"})).is_err());
        fs::set_permissions(&path, fs::Permissions::from_mode(0o600)).unwrap();
        fs::hard_link(&path, &target).unwrap();
        assert!(s.call(update(1, "running")).is_err());
        fs::remove_file(&path).unwrap();
        symlink(&target, &path).unwrap();
        assert!(s.call(json!({"op":"resume"})).is_err());
        assert!(s.call(update(1, "running")).is_err());
        fs::remove_file(&target).unwrap();
        assert!(s.call(create()).is_err());
    }

    #[test]
    fn desktop_reads_and_rejected_updates_do_not_touch_existing_files() {
        let s = State::new();
        assert_eq!(
            desktop(&s.0, &json!({"op":"plan_resume"})).unwrap()["revision"],
            0
        );
        assert!(
            desktop(
                &s.0,
                &json!({"op":"plan_update","id":"build","revision":0,"status":"running"})
            )
            .is_err()
        );
        assert!(desktop(&s.0, &json!({"op":"plan_detail","id":"build"})).is_err());
        assert!(!s.0.join(FILE).exists());
        fs::write(s.0.join("existing.txt"), b"keep").unwrap();
        s.call(create()).unwrap();
        let before = s.bytes();
        let resume = desktop(&s.0, &json!({"op":"plan_resume"})).unwrap();
        assert_eq!(resume, s.call(json!({"op":"resume"})).unwrap());
        let detail = desktop(&s.0, &json!({"op":"plan_detail","id":"verify"})).unwrap();
        assert_eq!(
            detail,
            s.call(json!({"op":"detail","id":"verify"})).unwrap()
        );
        assert_eq!(s.bytes(), before);
        assert_eq!(
            desktop(
                &s.0,
                &json!({"op":"plan_update","id":"build","revision":0,"status":"running"})
            ),
            Err(CONFLICT)
        );
        assert!(
            desktop(
                &s.0,
                &json!({"op":"plan_update","id":"build","revision":1,"status":"done"})
            )
            .is_err()
        );
        assert!(
            desktop(
                &s.0,
                &json!({"op":"plan_update","id":"verify","revision":1,"status":"running"})
            )
            .is_err()
        );
        assert_eq!(s.bytes(), before);
        assert_eq!(fs::read(s.0.join("existing.txt")).unwrap(), b"keep");
        let updated = desktop(
            &s.0,
            &json!({"op":"plan_update","id":"build","revision":1,
                    "status":"running","note":"touch only the plan"}),
        )
        .unwrap();
        assert_eq!(updated["revision"], 2);
        assert_eq!(fs::read(s.0.join("existing.txt")).unwrap(), b"keep");
        assert_eq!(fs::read_dir(&s.0).unwrap().count(), 3);
    }
}
