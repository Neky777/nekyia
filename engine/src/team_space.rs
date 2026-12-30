//! Small, pull-only project inbox. No message is ever written to a PTY.
use serde_json::{Value, json};
use std::{
    fs::{self, File, OpenOptions},
    io::{Read, Write},
    os::unix::fs::{DirBuilderExt, MetadataExt, OpenOptionsExt},
    path::Path,
    time::{SystemTime, UNIX_EPOCH},
};

pub type Result<T> = std::result::Result<T, &'static str>;
pub fn private(path: &Path) -> Result<()> {
    if !path.is_absolute() {
        return Err("expected absolute state directory");
    }
    let m = path
        .symlink_metadata()
        .map_err(|_| "missing project state")?;
    if !m.is_dir() || m.uid() != unsafe { libc::geteuid() } || m.mode() & 0o077 != 0 {
        return Err("unsafe project state");
    }
    Ok(())
}
// A concurrent spawn can inherit the open file until exec. Closing just the
// parent's descriptor would keep this short-lived change locked in the child.
#[must_use]
#[derive(Debug)]
pub struct ChangeLock(File);

impl Drop for ChangeLock {
    fn drop(&mut self) {
        let _ = self.0.unlock();
    }
}

pub fn lock(dir: &Path, key: &str) -> Result<ChangeLock> {
    private(dir)?;
    let f = OpenOptions::new()
        .read(true)
        .write(true)
        .create(true)
        .truncate(false)
        .mode(0o600)
        .custom_flags(libc::O_NOFOLLOW | libc::O_NONBLOCK)
        .open(dir.join(key))
        .map_err(|_| "cannot open project lock")?;
    let m = f.metadata().map_err(|_| "unknown project lock")?;
    if !m.is_file()
        || m.nlink() != 1
        || m.uid() != unsafe { libc::geteuid() }
        || m.mode() & 0o077 != 0
    {
        return Err("unsafe project lock");
    }
    // Eight peers can each be waiting behind a durable sync on a busy disk.
    // Only inbox writers may queue. Lease and project locks still fail immediately.
    let deadline = (key == ".inbox-lock")
        .then(|| std::time::Instant::now() + std::time::Duration::from_secs(1));
    loop {
        match f.try_lock() {
            Ok(()) => return Ok(ChangeLock(f)),
            Err(fs::TryLockError::WouldBlock)
                if deadline.is_some_and(|end| std::time::Instant::now() < end) =>
            {
                std::thread::sleep(std::time::Duration::from_millis(5));
            }
            Err(_) => return Err("another change in progress, retry shortly"),
        }
    }
}
/// Overlay the lead's ledger on a single GitHub author report. Both the
/// bridge and the SSH activity stream use this read-only path. A worker's
/// cached decision is never sufficient, even for the same commit on a later turn.
pub fn annotate_github(state: &Path, row: &mut Value) {
    if row["github"]["pull"] != true || row["github"]["review"] == true {
        return;
    }
    row["github"].as_object_mut().unwrap().remove("decision");
    if row["github"]["phase"] != "ready" {
        return;
    }
    let Some(id) = row["id"]
        .as_str()
        .filter(|s| s.len() == 24 && s.bytes().all(|b| b.is_ascii_hexdigit()))
    else {
        return;
    };
    let dir = state.join("github-decisions");
    if private(&dir).is_err() {
        return;
    }
    let file = dir.join(format!("{id}.json"));
    if let Ok(Some(bytes)) = read(&file, 4096)
        && let Ok(d) = serde_json::from_slice::<Value>(&bytes)
        && d["id"] == id
        && d["sha"]
            .as_str()
            .is_some_and(|s| s.len() == 40 && s.bytes().all(|b| b.is_ascii_hexdigit()))
        && d["sha"] == row["github"]["sha"]
        && d["turn"].as_u64().is_some_and(|n| n > 0)
        && d["turn"] == row["turns"]
        && d["leader"].as_str().is_some_and(|s| !s.is_empty())
        && d["leader"] == row["leader"]
        && matches!(
            d["decision"].as_str(),
            Some("approved" | "merged" | "changes_requested" | "reviewing" | "inconclusive")
        )
    {
        row["github"]["decision"] = d["decision"].clone();
        if d["decision"] == "merged" {
            row["github"]["phase"] = json!("merged");
        }
    }
}

pub fn now() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or_default()
        .as_secs()
}
pub fn read(path: &Path, max: usize) -> Result<Option<Vec<u8>>> {
    let mut retries = 3;
    let file = loop {
        let file = match OpenOptions::new()
            .read(true)
            .custom_flags(libc::O_NOFOLLOW | libc::O_NONBLOCK)
            .open(path)
        {
            Ok(v) => v,
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => return Ok(None),
            Err(_) => return Err("cannot open data file"),
        };
        let m = file.metadata().map_err(|_| "missing metadata")?;
        // A writer can atomically replace the path between open and fstat.
        // Reopen the new snapshot rather than reading the now-unlinked inode.
        if m.nlink() == 0 && retries > 0 {
            retries -= 1;
            continue;
        }
        if !m.is_file() || m.nlink() != 1 || m.len() > max as u64 {
            return Err("invalid data file");
        }
        break file;
    };
    let mut bytes = Vec::new();
    file.take(max as u64 + 1)
        .read_to_end(&mut bytes)
        .map_err(|_| "cannot read data file")?;
    if bytes.len() > max {
        return Err("file too large");
    }
    Ok(Some(bytes))
}
pub fn write(path: &Path, bytes: &[u8]) -> Result<()> {
    let mut nonce = [0u8; 8];
    File::open("/dev/urandom")
        .and_then(|mut f| f.read_exact(&mut nonce))
        .map_err(|_| "no temporary name")?;
    let tmp = path.with_file_name(format!(".write-{:x}", u64::from_le_bytes(nonce)));
    let mut f = OpenOptions::new()
        .create_new(true)
        .write(true)
        .mode(0o600)
        .open(&tmp)
        .map_err(|_| "cannot stage update")?;
    let r = f
        .write_all(bytes)
        .and_then(|_| f.sync_all())
        .and_then(|_| fs::rename(&tmp, path));
    if r.is_err() {
        let _ = fs::remove_file(tmp);
    }
    r.map_err(|_| "cannot save update")
}
pub fn text<'a>(a: &'a Value, key: &str, limit: usize) -> Result<&'a str> {
    a[key]
        .as_str()
        .map(str::trim)
        .filter(|s| {
            !s.is_empty()
                && s.len() <= limit
                && !s.chars().any(|c| c.is_control() && c != '\n' && c != '\t')
        })
        .ok_or("missing, oversized or invalid text")
}
pub fn init(dir: &Path) -> Result<()> {
    if !dir.exists() {
        fs::DirBuilder::new()
            .recursive(true)
            .mode(0o700)
            .create(dir)
            .map_err(|_| "cannot open project state")?;
    }
    private(dir)
}
fn worker_id(s: &str) -> bool {
    s.len() == 24 && s.bytes().all(|c| c.is_ascii_hexdigit())
}
const ARTIFACT_MAX: usize = 512;
const PENDING_MAX: usize = 20;
const INBOX_MAX: usize = 512;
fn artifact(a: &Value) -> Result<Option<&str>> {
    let Some(v) = a.get("artifact") else {
        return Ok(None);
    };
    if v.is_null() {
        return Ok(None);
    }
    let s = v.as_str().ok_or("invalid artifact path")?;
    if s.is_empty()
        || s.len() > ARTIFACT_MAX
        || s.trim().is_empty()
        || s.starts_with('/')
        || s.starts_with('~')
        || s.contains('\\')
        || s.chars().any(char::is_control)
        || Path::new(s).is_absolute()
        || s.split('/')
            .any(|part| part.is_empty() || part == "." || part == "..")
    {
        return Err("invalid artifact path");
    }
    Ok(Some(s))
}
fn is_help(row: &Value) -> bool {
    row["kind"] == "message" && row["type"] == "help"
}
fn is_reply(row: &Value) -> bool {
    row["kind"] == "message" && row["type"] == "reply"
}
fn is_result(row: &Value) -> bool {
    row["kind"] == "message" && row["type"] == "result"
}
fn is_ack(row: &Value) -> bool {
    row["kind"] == "message" && row["type"] == "ack"
}
fn author_label(dir: &Path, actor: &str) -> Result<Option<String>> {
    if !worker_id(actor) {
        return Ok(None);
    }
    Ok(peers(dir)?.iter().find(|p| p["id"] == actor).map(|p| {
        let model = p["profile"].as_str().unwrap_or("worker");
        let title = p["title"]
            .as_str()
            .unwrap_or("")
            .chars()
            .take(64)
            .collect::<String>();
        format!("{model} · {title}")
    }))
}
fn next_seq(rows: &[Value]) -> Result<u64> {
    rows.last()
        .and_then(|r| r["seq"].as_u64())
        .unwrap_or(0)
        .checked_add(1)
        .ok_or("invalid inbox sequence")
}
fn save(path: &Path, rows: &mut Vec<Value>) -> Result<()> {
    if rows.len() > INBOX_MAX {
        rows.drain(..rows.len() - INBOX_MAX);
    }
    let bytes = serde_json::to_vec(rows).map_err(|_| "cannot encode inbox")?;
    if bytes.len() > 2 << 20 {
        return Err("team inbox too large");
    }
    write(path, &bytes)
}
fn peers(dir: &Path) -> Result<Vec<Value>> {
    let mut entries = vec![];
    for item in fs::read_dir(dir)
        .map_err(|_| "missing project state")?
        .flatten()
    {
        let name = item.file_name();
        let Some(id) = name
            .to_str()
            .and_then(|s| s.strip_prefix(".live-"))
            .filter(|s| worker_id(s))
        else {
            continue;
        };
        if let Ok(Some(bytes)) = read(&dir.join(format!("{id}.json")), 262144)
            && let Ok(v) = serde_json::from_slice::<Value>(&bytes)
            && v["id"] == id
            && matches!(v["status"].as_str(), Some("running" | "idle"))
        {
            entries.push(
                json!({"id":id,"title":v["title"],"profile":v["profile"],"status":v["status"]}),
            );
        }
        if entries.len() == 80 {
            break;
        }
    }
    Ok(entries)
}

/// Broadcast to a complete Swarm roster.
pub fn swarm_message(dir: &Path, members: &[&str], body: &str) -> Result<()> {
    if members.len() < 2 {
        return Err("invalid swarm recipients");
    }
    swarm_chat(dir, members, body, None)
}

/// One atomic inbox update. A broadcast to "all" would also reach unrelated
/// jobs in the project. Only the swarm owner supplies these validated IDs.
pub fn swarm_chat(
    dir: &Path,
    members: &[&str],
    body: &str,
    reply: Option<(u64, &str)>,
) -> Result<()> {
    if !(1..=8).contains(&members.len()) || members.iter().any(|id| !worker_id(id)) {
        return Err("invalid swarm recipients");
    }
    let _guard = lock(dir, ".inbox-lock")?;
    let path = dir.join(".inbox-v1");
    let mut rows: Vec<Value> = match read(&path, 2 << 20)? {
        Some(bytes) => serde_json::from_slice(&bytes).map_err(|_| "invalid team inbox")?,
        None => Vec::new(),
    };
    for id in members {
        let seq = next_seq(&rows)?;
        let mut entry =
            json!({"seq":seq,"time":now(),"kind":"message","from":"user","to":id,"text":body});
        if let Some((parent, quote)) = reply {
            // Swarm event numbers are independent of project inbox refs.
            entry["replyTo"] = json!(parent);
            entry["quote"] = json!(quote);
        }
        rows.push(entry);
    }
    save(&path, &mut rows)
}

pub fn channel(dir: &Path, actor: &str, a: &Value, review: bool) -> Result<Value> {
    init(dir)?;
    let op = a["op"].as_str().unwrap_or("inbox");
    if op == "peers" {
        return Ok(json!({"you":actor,"peers":peers(dir)?}));
    }
    let path = dir.join(".inbox-v1");
    let posting = matches!(
        op,
        "message" | "feedback" | "resource" | "skill" | "help" | "reply" | "result" | "ack"
    );
    let _lock = if posting {
        Some(lock(dir, ".inbox-lock")?)
    } else {
        None
    };
    let mut rows: Vec<Value> = match read(&path, 2 << 20)? {
        Some(bytes) => serde_json::from_slice(&bytes).map_err(|_| "invalid team inbox")?,
        None => vec![],
    };
    let visible =
        |row: &Value| review || row["to"] == actor || row["from"] == actor || row["to"] == "all";
    if op == "inbox" {
        let since = a["after"].as_u64().unwrap_or(0);
        let filter = a["kind"].as_str().unwrap_or("");
        rows.retain(|row| {
            row["seq"].as_u64().unwrap_or(0) > since
                && (filter.is_empty() || row["kind"] == filter)
                && visible(row)
        });
        let n = if review { 200 } else { 12 };
        if since == 0 {
            rows.drain(..rows.len().saturating_sub(n));
        } else {
            rows.truncate(n);
        }
        return Ok(json!({"you":actor,"entries":rows}));
    }
    if matches!(op, "requests" | "results") {
        let results = op == "results";
        let since = a["after"].as_u64().unwrap_or(0);
        let answered: std::collections::BTreeSet<_> = rows
            .iter()
            .filter(|r| {
                if results {
                    is_ack(r) && r["from"] == actor
                } else {
                    is_reply(r)
                }
            })
            .filter_map(|r| r["ref"].as_u64())
            .collect();
        let first = rows.first().and_then(|r| r["seq"].as_u64());
        rows.retain(|row| {
            let addressed = if results {
                is_result(row) && row["to"] == actor
            } else {
                is_help(row) && visible(row)
            };
            addressed
                && row["seq"]
                    .as_u64()
                    .is_some_and(|seq| seq > since && !answered.contains(&seq))
        });
        let omitted = rows.len().saturating_sub(PENDING_MAX);
        let mut out = json!({"you":actor});
        if since == 0 && omitted > 0 {
            rows.drain(..omitted);
            out["gap"] = json!({"omitted":omitted,"before":rows[0]["seq"]});
        } else {
            rows.truncate(PENDING_MAX);
            if first.is_some_and(|first| since.saturating_add(1) < first) {
                out["gap"] = json!({"after":since,"before":first});
            }
        }
        out[op] = Value::Array(rows);
        return Ok(out);
    }
    if !posting {
        return Err("unknown channel operation");
    }
    if op == "ack" {
        let reference = a["ref"]
            .as_u64()
            .filter(|n| *n > 0)
            .ok_or("invalid result reference")?;
        let original = rows
            .iter()
            .find(|row| row["seq"].as_u64() == Some(reference) && is_result(row))
            .ok_or("result not found")?;
        let sender = original["from"]
            .as_str()
            .filter(|s| !s.is_empty() && *s != "all")
            .ok_or("invalid result")?
            .to_string();
        if actor == "all" || actor == sender || original["to"] != actor {
            return Err("only the addressed recipient can acknowledge a result");
        }
        if let Some(existing) = rows.iter().find(|row| {
            is_ack(row) && row["from"] == actor && row["ref"].as_u64() == Some(reference)
        }) {
            return Ok(
                json!({"seq":existing["seq"],"ref":reference,"to":sender,"status":"posted"}),
            );
        }
        let seq = next_seq(&rows)?;
        let label = author_label(dir, actor)?;
        rows.push(json!({"seq":seq,"time":now(),"kind":"message","type":"ack","from":actor,"label":label,"to":sender,"text":"received","ref":reference}));
        save(&path, &mut rows)?;
        return Ok(json!({"seq":seq,"ref":reference,"to":sender,"status":"posted"}));
    }
    let body = text(a, "text", 2048)?;
    let (to, reply_ref, artifact) = match op {
        "help" | "result" => {
            let to = text(a, "to", 48)?;
            if to == actor
                || (to != "lead" && (!worker_id(to) || !peers(dir)?.iter().any(|p| p["id"] == to)))
            {
                return Err("select an open peer or lead");
            }
            (
                to.to_string(),
                None,
                if op == "result" { artifact(a)? } else { None },
            )
        }
        "reply" => {
            let reference = a["ref"]
                .as_u64()
                .filter(|n| *n > 0)
                .ok_or("invalid help reference")?;
            let artifact = artifact(a)?;
            let original = rows
                .iter()
                .find(|row| row["seq"].as_u64() == Some(reference) && is_help(row))
                .ok_or("help request not found")?;
            let asker = original["from"]
                .as_str()
                .filter(|s| !s.is_empty() && *s != "all")
                .ok_or("invalid help request")?;
            if actor == "all" || actor == asker || original["to"] != actor {
                return Err("only the addressed recipient can reply");
            }
            (asker.to_string(), Some(reference), artifact)
        }
        "message" => (text(a, "to", 48)?.to_string(), None, None),
        "resource" => ("lead".to_string(), None, None),
        _ => ("user".to_string(), None, None),
    };
    if !matches!(op, "help" | "reply" | "result")
        && (to == actor
            || (!matches!(to.as_str(), "all" | "lead" | "user")
                && (!worker_id(&to) || !peers(dir)?.iter().any(|p| p["id"].as_str() == Some(&to)))))
    {
        return Err("select an open peer, lead, user or all");
    }
    let seq = next_seq(&rows)?;
    let label = author_label(dir, actor)?;
    let kind = if matches!(op, "help" | "reply" | "result") {
        "message"
    } else {
        op
    };
    let mut row =
        json!({"seq":seq,"time":now(),"kind":kind,"from":actor,"label":label,"to":to,"text":body});
    if matches!(op, "help" | "reply" | "result") {
        row["type"] = json!(op);
        if let Some(reference) = reply_ref {
            row["ref"] = json!(reference);
        }
        if let Some(path) = artifact {
            row["artifact"] = json!(path);
        }
    }
    rows.push(row);
    save(&path, &mut rows)?;
    Ok(json!({"seq":seq,"to":to,"status":"posted"}))
}
pub fn dispatch(
    dir: &Path,
    root: &Path,
    actor: &str,
    a: &Value,
    review: bool,
    edit: bool,
) -> Result<Value> {
    match a["op"].as_str() {
        Some(
            "search" | "read_note" | "save_note" | "history" | "archive_note" | "restore_note",
        ) => crate::knowledge::handle(root, actor, a, edit),
        _ => channel(dir, actor, a, review),
    }
}
/// Handle one desktop project request at an already selected state directory.
/// Plan operations use the narrow run_plan bridge; everything else keeps the
/// existing user channel and notes path. Channel requests never reach the plan.
pub fn desktop_at(dir: &Path, root: &Path, request: &Value) -> Result<Value> {
    if request["op"]
        .as_str()
        .is_some_and(|op| op.starts_with("plan_"))
    {
        return crate::run_plan::desktop(dir, request);
    }
    dispatch(dir, root, "user", request, true, true)
}
pub fn desktop(request: &Value) -> Result<Value> {
    let dir = Path::new(text(request, "state", 4096)?);
    let root = Path::new(text(request, "root", 4096)?);
    desktop_at(dir, root, &request["request"])
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn finished_change_releases_lock_even_if_a_child_still_holds_the_descriptor() {
        let dir = std::env::temp_dir().join(format!("nk-lock-{}", std::process::id()));
        init(&dir).unwrap();
        let key = ".reassign-lock";
        let first = lock(&dir, key).unwrap();
        // Model a concurrent fork between lock acquisition and exec without
        // forking the multithreaded test runner. Both refer to one open file.
        let child = first.0.try_clone().unwrap();
        assert!(lock(&dir, key).is_err());
        drop(first);
        let second = lock(&dir, key).unwrap();
        drop(child);
        assert!(lock(&dir, key).is_err());
        drop(second);
        drop(lock(&dir, key).unwrap());
        fs::remove_dir_all(dir).unwrap();
    }

    #[test]
    fn reading_a_replaced_snapshot_still_rejects_links_and_oversized_data() {
        let dir = temp("atomic-status");
        let path = dir.join("status");
        fs::write(&path, b"live").unwrap();
        std::thread::scope(|scope| {
            scope.spawn(|| {
                let next = dir.join("next");
                for _ in 0..128 {
                    fs::write(&next, b"live").unwrap();
                    fs::rename(&next, &path).unwrap();
                }
            });
            for _ in 0..512 {
                assert_eq!(read(&path, 4).unwrap().as_deref(), Some(&b"live"[..]));
            }
        });
        assert!(read(&path, 3).is_err());
        let other = dir.join("other");
        fs::hard_link(&path, &other).unwrap();
        assert!(read(&path, 4).is_err());
        fs::remove_file(&other).unwrap();
        std::os::unix::fs::symlink(&path, &other).unwrap();
        assert!(read(&other, 4).is_err());
        fs::remove_dir_all(dir).unwrap();
    }

    #[test]
    fn simultaneous_swarm_claims_and_direction_share_one_sequence() {
        let dir = temp("inbox-race");
        let gate = std::sync::Barrier::new(9);
        let members = ["1234567890abcdef12345678", "2234567890abcdef12345678"];
        std::thread::scope(|scope| {
            for i in 0..8 {
                let (dir, gate) = (&dir, &gate);
                scope.spawn(move || {
                    gate.wait();
                    channel(
                        dir,
                        "writer",
                        &json!({"op":"message","to":"all","text":format!("scope {i}")}),
                        false,
                    )
                    .unwrap();
                });
            }
            gate.wait();
            swarm_message(&dir, &members, "check").unwrap();
        });
        let feed = channel(&dir, "user", &json!({}), true).unwrap();
        let rows = feed["entries"].as_array().unwrap();
        assert_eq!(rows.len(), 10);
        assert!(rows.iter().enumerate().all(|(i, row)| row["seq"] == i + 1));
        for id in members {
            assert_eq!(rows.iter().filter(|r| r["to"] == id).count(), 1);
        }
        fs::remove_dir_all(dir).unwrap();
    }

    #[test]
    fn inbox_is_project_scoped_and_pulled_by_recipient() {
        let dir = std::env::temp_dir().join(format!("nk-msg-{}", std::process::id()));
        init(&dir).unwrap();
        let target = "1234567890abcdef12345678";
        write(&dir.join(format!(".live-{target}")), b"").unwrap();
        write(
            &dir.join(format!("{target}.json")),
            json!({"id":target,"status":"running"})
                .to_string()
                .as_bytes(),
        )
        .unwrap();
        let post = |a| channel(&dir, "writer", &a, false);
        post(json!({"op":"message","to":target,"text":"ready","from":"spoof"})).unwrap();
        post(json!({"op":"feedback","text":"missing model"})).unwrap();
        assert!(post(json!({"op":"message","to":"ghost","text":"no"})).is_err());
        let inbox = |who, all| channel(&dir, who, &json!({}), all).unwrap();
        assert_eq!(inbox(target, false)["entries"][0]["from"], "writer");
        assert_eq!(inbox("other", false)["entries"], json!([]));
        assert_eq!(inbox("user", true)["entries"].as_array().unwrap().len(), 2);
        fs::remove_dir_all(dir).unwrap();
    }
    #[test]
    fn github_decisions_track_only_the_exact_author_revision() {
        let root = temp("pr-ledger");
        let dir = root.join("github-decisions");
        fs::DirBuilder::new().mode(0o700).create(&dir).unwrap();
        let id = "1234567890abcdef12345678";
        let sha = "a".repeat(40);
        let row = json!({"id":id,"leader":"one","turns":3,
            "github":{"pull":true,"sha":sha,"phase":"ready","decision":"approved"}});
        let decision = json!({"id":id,"leader":"one","turn":3,"sha":sha,"decision":"merged"});
        let file = dir.join(format!("{id}.json"));
        let overlay = || {
            let mut job = row.clone();
            annotate_github(&root, &mut job);
            job["github"].clone()
        };
        assert_eq!(overlay()["decision"], Value::Null);
        for (field, wrong) in [
            ("id", json!("wrong")),
            ("leader", json!("two")),
            ("sha", json!("b".repeat(40))),
            ("turn", json!(2)),
            ("decision", json!("unknown")),
        ] {
            let mut conflict = decision.clone();
            conflict[field] = wrong;
            write(&file, conflict.to_string().as_bytes()).unwrap();
            assert_eq!(overlay()["phase"], "ready");
            assert_eq!(overlay()["decision"], Value::Null);
        }
        write(&file, decision.to_string().as_bytes()).unwrap();
        assert_eq!(overlay()["phase"], "merged");
        fs::rename(&dir, root.join("other")).unwrap();
        std::os::unix::fs::symlink(root.join("other"), &dir).unwrap();
        assert_eq!(overlay()["decision"], Value::Null);
        fs::remove_dir_all(root).unwrap();
    }

    fn temp(name: &str) -> std::path::PathBuf {
        let dir = std::env::temp_dir().join(format!("nk-{name}-{}", std::process::id()));
        let _ = fs::remove_dir_all(&dir);
        init(&dir).unwrap();
        dir
    }
    fn worker(dir: &Path, id: &str) {
        write(&dir.join(format!(".live-{id}")), b"").unwrap();
        write(
            &dir.join(format!("{id}.json")),
            json!({"id":id,"status":"running","profile":"test","title":id})
                .to_string()
                .as_bytes(),
        )
        .unwrap();
    }
    fn close(dir: &Path, id: &str) {
        let _ = fs::remove_file(dir.join(format!(".live-{id}")));
        let _ = fs::remove_file(dir.join(format!("{id}.json")));
    }
    fn stored(dir: &Path) -> Vec<Value> {
        serde_json::from_slice(&read(&dir.join(".inbox-v1"), 2 << 20).unwrap().unwrap()).unwrap()
    }
    #[test]
    fn peer_help_and_reply_keep_recipient_and_visibility() {
        let dir = temp("help");
        let asker = "aaaaaaaaaaaaaaaaaaaaaaaa";
        let helper = "bbbbbbbbbbbbbbbbbbbbbbbb";
        let other = "cccccccccccccccccccccccc";
        for id in [asker, helper, other] {
            worker(&dir, id);
        }
        let post = |who, a| channel(&dir, who, &a, false);
        let posted = post(
            asker,
            json!({"op":"help","to":helper,"text":"please review","from":"spoof","artifact":"/etc/passwd"}),
        )
        .unwrap();
        assert_eq!(posted, json!({"seq":1,"to":helper,"status":"posted"}));
        for bad in [
            json!({"op":"help","to":"all","text":"broadcast"}),
            json!({"op":"help","to":"user","text":"owner"}),
            json!({"op":"help","to":asker,"text":"self"}),
            json!({"op":"help","to":"dddddddddddddddddddddddd","text":"closed"}),
            json!({"op":"help","to":helper}),
            json!({"op":"help","to":helper,"text":""}),
            json!({"op":"help","to":helper,"text":"x".repeat(2049)}),
        ] {
            assert!(post(asker, bad).is_err());
        }
        for who in [asker, other, "lead"] {
            assert!(post(who, json!({"op":"reply","ref":1,"text":"not mine"})).is_err());
        }
        for bad_ref in [json!(null), json!(0), json!("1"), json!(99)] {
            assert!(post(helper, json!({"op":"reply","ref":bad_ref,"text":"bad"})).is_err());
        }
        for bad in [
            json!("/etc/passwd"),
            json!("../secret"),
            json!("a/../b"),
            json!("./a"),
            json!("a/./b"),
            json!("a//b"),
            json!("a\\b"),
            json!("~root/x"),
            json!("a\nb"),
            json!(""),
            json!("   "),
            json!("x".repeat(513)),
            json!(7),
        ] {
            assert!(
                post(
                    helper,
                    json!({"op":"reply","ref":1,"text":"bad","artifact":bad})
                )
                .is_err()
            );
        }
        assert_eq!(stored(&dir).len(), 1);
        close(&dir, asker);
        let reply = post(
            helper,
            json!({"op":"reply","ref":1,"text":"here you go","to":"all","artifact":"reports/review.md"}),
        )
        .unwrap();
        assert_eq!(reply, json!({"seq":2,"to":asker,"status":"posted"}));
        let bare = post(helper, json!({"op":"reply","ref":1,"text":"no artifact"})).unwrap();
        assert_eq!(bare, json!({"seq":3,"to":asker,"status":"posted"}));
        let rows = stored(&dir);
        assert_eq!(rows.len(), 3);
        assert_eq!(rows[0]["kind"], "message");
        assert_eq!(rows[0]["type"], "help");
        assert_eq!(rows[0]["from"], asker);
        assert_eq!(rows[0]["to"], helper);
        assert!(rows[0].get("artifact").is_none() && rows[0].get("ref").is_none());
        assert_eq!(rows[1]["kind"], "message");
        assert_eq!(rows[1]["type"], "reply");
        assert_eq!(rows[1]["ref"], 1);
        assert_eq!(rows[1]["from"], helper);
        assert_eq!(rows[1]["to"], asker);
        assert_eq!(rows[1]["artifact"], "reports/review.md");
        assert_eq!(rows[2]["type"], "reply");
        assert!(rows[2].get("artifact").is_none());
        let inbox = |who, all| channel(&dir, who, &json!({"op":"inbox"}), all).unwrap();
        assert_eq!(inbox(helper, false)["entries"].as_array().unwrap().len(), 3);
        assert_eq!(inbox(asker, false)["entries"].as_array().unwrap().len(), 3);
        assert_eq!(inbox(other, false)["entries"], json!([]));
        assert_eq!(inbox(other, true)["entries"].as_array().unwrap().len(), 3);
        assert_eq!(inbox("user", true)["entries"].as_array().unwrap().len(), 3);
        assert_eq!(inbox(other, true)["entries"][0]["type"], "help");
        assert_eq!(inbox(other, true)["entries"][1]["type"], "reply");
        close(&dir, helper);
        close(&dir, other);
        assert!(
            post(
                asker,
                json!({"op":"reply","ref":1,"text":"closed recipient"})
            )
            .is_err()
        );
        let plain =
            post(other, json!({"op":"message","to":"all","text":"plain"})).unwrap_or_else(|_| {
                channel(
                    &dir,
                    "writer",
                    &json!({"op":"message","to":"all","text":"plain"}),
                    false,
                )
                .unwrap()
            });
        assert_eq!(plain["seq"], 4);
        let rows = stored(&dir);
        assert_eq!(rows[3]["kind"], "message");
        assert!(rows[3].get("type").is_none() && rows[3].get("ref").is_none());
        assert_eq!(
            inbox("writer", false)["entries"].as_array().unwrap().len(),
            1
        );
        assert!(post("writer", json!({"op":"reply","ref":4,"text":"not help"})).is_err());
        assert!(post("writer", json!({"op":"message","to":"ghost","text":"no"})).is_err());
        fs::remove_dir_all(dir).unwrap();
    }
    #[test]
    fn pending_requests_are_scoped_bounded_resolved_and_gapped() {
        let dir = temp("requests");
        let a = "111111111111111111111111";
        let b = "222222222222222222222222";
        let c = "333333333333333333333333";
        let d = "444444444444444444444444";
        for id in [a, b, c, d] {
            worker(&dir, id);
        }
        let post = |who, x| channel(&dir, who, &x, false);
        post(a, json!({"op":"help","to":b,"text":"a asks b"})).unwrap();
        post(b, json!({"op":"help","to":c,"text":"b asks c"})).unwrap();
        post(a, json!({"op":"help","to":"lead","text":"a asks lead"})).unwrap();
        let reqs = |who, x, all| channel(&dir, who, &x, all).unwrap();
        let seqs = |v: &Value| {
            v["requests"]
                .as_array()
                .unwrap()
                .iter()
                .map(|r| r["seq"].as_u64().unwrap())
                .collect::<Vec<_>>()
        };
        assert_eq!(seqs(&reqs(b, json!({"op":"requests"}), false)), vec![1, 2]);
        assert_eq!(seqs(&reqs(c, json!({"op":"requests"}), false)), vec![2]);
        assert_eq!(seqs(&reqs(a, json!({"op":"requests"}), false)), vec![1, 3]);
        assert_eq!(
            seqs(&reqs("lead", json!({"op":"requests"}), false)),
            vec![3]
        );
        assert_eq!(
            seqs(&reqs(d, json!({"op":"requests"}), false)),
            Vec::<u64>::new()
        );
        assert_eq!(
            seqs(&reqs("user", json!({"op":"requests"}), true)),
            vec![1, 2, 3]
        );
        assert_eq!(
            seqs(&reqs(d, json!({"op":"requests"}), true)),
            vec![1, 2, 3]
        );
        assert_eq!(reqs(b, json!({"op":"requests"}), false).get("gap"), None);
        post(
            b,
            json!({"op":"reply","ref":1,"text":"answer 1","artifact":"out/a.txt"}),
        )
        .unwrap();
        post(c, json!({"op":"reply","ref":2,"text":"answer 2"})).unwrap();
        post("lead", json!({"op":"reply","ref":3,"text":"answer 3"})).unwrap();
        let rows = stored(&dir);
        assert_eq!(rows[3]["to"], a);
        assert_eq!(rows[3]["ref"], 1);
        assert_eq!(rows[4]["to"], b);
        assert_eq!(rows[5]["to"], a);
        assert_eq!(rows[5]["from"], "lead");
        for who in [a, b, c, "lead"] {
            assert_eq!(
                seqs(&reqs(who, json!({"op":"requests"}), false)),
                Vec::<u64>::new()
            );
        }
        assert_eq!(
            seqs(&reqs("user", json!({"op":"requests"}), true)),
            Vec::<u64>::new()
        );
        assert!(post(b, json!({"op":"reply","ref":3,"text":"wrong recipient"})).is_err());
        for _ in 0..22 {
            post(a, json!({"op":"help","to":b,"text":"more"})).unwrap();
        }
        let bounded = reqs(b, json!({"op":"requests"}), false);
        let list = seqs(&bounded);
        assert_eq!(list.len(), 20);
        assert_eq!(list, (9..=28).collect::<Vec<_>>());
        assert_eq!(bounded["gap"], json!({"omitted":2,"before":9}));
        let page = reqs(b, json!({"op":"requests","after":7}), false);
        assert_eq!(seqs(&page), (8..=27).collect::<Vec<_>>());
        assert!(page.get("gap").is_none());
        let tail = reqs(b, json!({"op":"requests","after":27}), false);
        assert_eq!(seqs(&tail), vec![28]);
        let all = stored(&dir);
        let kept: Vec<Value> = all
            .into_iter()
            .filter(|r| r["seq"].as_u64().unwrap() > 10)
            .collect();
        write(&dir.join(".inbox-v1"), &serde_json::to_vec(&kept).unwrap()).unwrap();
        let gapped = reqs(b, json!({"op":"requests","after":2}), false);
        assert_eq!(seqs(&gapped), (11..=28).collect::<Vec<_>>());
        assert_eq!(gapped["gap"], json!({"after":2,"before":11}));
        let trimmed = reqs(b, json!({"op":"requests"}), false);
        assert_eq!(seqs(&trimmed), (11..=28).collect::<Vec<_>>());
        assert_eq!(trimmed["gap"], json!({"after":0,"before":11}));
        assert_eq!(reqs(b, json!({"op":"requests","after":2}), false)["you"], b);
        fs::remove_dir_all(dir).unwrap();
    }
    #[test]
    fn desktop_plan_bridge_is_whitelisted_and_shares_the_lead_plan() {
        let dir = temp("desktop-plan");
        let state = dir.to_str().unwrap();
        let user = |request: Value| desktop(&json!({"state":state,"root":state,"request":request}));
        let lead = |request: Value| crate::run_plan::dispatch(&dir, &request);
        assert_eq!(user(json!({"op":"plan_resume"})).unwrap()["revision"], 0);
        assert!(!dir.join(".plan-v1").exists());
        assert!(user(json!({"op":"plan_detail","id":"code"})).is_err());
        lead(json!({"op":"create","revision":0,"title":"Ship","steps":[
            {"id":"code","title":"Implement"},{"id":"check","title":"Verify","deps":["code"]}
        ]}))
        .unwrap();
        assert!(
            user(json!({"op":"plan_update","id":"code","revision":1,"status":"running"})).is_ok()
        );
        lead(
            json!({"op":"update","revision":2,"id":"code","status":"blocked","note":"agent pause"}),
        )
        .unwrap();
        lead(json!({"op":"update","revision":3,"id":"code","status":"running","job":"aaaaaaaaaaaaaaaaaaaaaaaa"})).unwrap();
        assert_eq!(
            user(json!({"op":"plan_resume"})).unwrap(),
            lead(json!({"op":"resume"})).unwrap()
        );
        assert_eq!(
            user(json!({"op":"plan_detail","id":"code"})).unwrap(),
            lead(json!({"op":"detail","id":"code"})).unwrap()
        );
        let updated = user(json!({"op":"plan_update","id":"code","revision":4,
            "status":"blocked","note":"user pause"}))
        .unwrap();
        assert_eq!(updated["revision"], 5);
        assert_eq!(updated["steps"][0]["job"], "aaaaaaaaaaaaaaaaaaaaaaaa");
        assert_eq!(lead(json!({"op":"resume"})).unwrap(), updated);
        let before = read(&dir.join(".plan-v1"), 3 << 20).unwrap().unwrap();
        for bad in [
            json!({"op":"plan_update","id":"code","revision":4,"status":"interrupted"}),
            json!({"op":"plan_update","id":"code","revision":5,"status":"running","job":"bbbbbbbbbbbbbbbbbbbbbbbb"}),
            json!({"op":"plan_update","id":"code","revision":5,"status":"running","artifacts":["out/report.md"]}),
            json!({"op":"plan_update","id":"code","revision":5,"status":"running","extra":"x"}),
            json!({"op":"plan_resume","revision":5}),
            json!({"op":"plan_resume","job":"bbbbbbbbbbbbbbbbbbbbbbbb"}),
            json!({"op":"plan_detail","id":"code","artifacts":["out/report.md"]}),
            json!({"op":"plan_create","revision":5}),
            json!({"op":"plan_replace","revision":5}),
            json!({"op":"plan_unknown"}),
            json!({"op":"create","revision":5,"title":"Reset","steps":[{"id":"code","title":"X"}]}),
            json!({"op":"replace","revision":5,"title":"Reset","steps":[{"id":"code","title":"X"}]}),
            json!({"op":"resume"}),
            json!({"op":"update","revision":5,"id":"code","status":"done"}),
            json!({"op":"detail","id":"code"}),
        ] {
            assert!(user(bad.clone()).is_err(), "{bad}");
        }
        let after = read(&dir.join(".plan-v1"), 3 << 20).unwrap().unwrap();
        assert_eq!(after, before);
        assert!(!dir.join("out").exists());
        for actor in ["user", "lead", "worker"] {
            assert!(dispatch(&dir, &dir, actor, &json!({"op":"plan_resume"}), true, true).is_err());
            assert!(
                dispatch(
                    &dir,
                    &dir,
                    actor,
                    &json!({"op":"plan_update","id":"code","revision":5,"status":"running"}),
                    true,
                    true
                )
                .is_err()
            );
            assert!(channel(&dir, actor, &json!({"op":"plan_detail","id":"code"}), true).is_err());
        }
        assert_eq!(
            read(&dir.join(".plan-v1"), 3 << 20).unwrap().unwrap(),
            after
        );
        assert_eq!(
            desktop_at(&dir, &dir, &json!({"op":"plan_resume"})).unwrap(),
            updated
        );
        assert!(user(json!({"op":"inbox"})).is_ok());
        assert!(desktop_at(&dir, &dir, &json!({"op":"inbox"})).is_ok());
        fs::remove_dir_all(dir).unwrap();
    }
    #[test]
    fn directed_results_ack_receipts_are_private_pending_and_idempotent() {
        let dir = temp("results");
        let a = "aaaaaaaaaaaaaaaaaaaaaaaa";
        let b = "bbbbbbbbbbbbbbbbbbbbbbbb";
        let c = "cccccccccccccccccccccccc";
        for id in [a, b, c] {
            worker(&dir, id);
        }
        let post = |who, x| channel(&dir, who, &x, false);
        let posted = post(
            a,
            json!({"op":"result","to":b,"text":"done","from":"spoof","artifact":"reports/done.md"}),
        )
        .unwrap();
        assert_eq!(posted, json!({"seq":1,"to":b,"status":"posted"}));
        for bad in [
            json!({"op":"result","to":"all","text":"broadcast"}),
            json!({"op":"result","to":"user","text":"owner"}),
            json!({"op":"result","to":a,"text":"self"}),
            json!({"op":"result","to":"dddddddddddddddddddddddd","text":"closed"}),
            json!({"op":"result","to":b}),
            json!({"op":"result","to":b,"text":""}),
            json!({"op":"result","to":b,"text":"x".repeat(2049)}),
        ] {
            assert!(post(a, bad).is_err());
        }
        for bad in [
            json!("/etc/passwd"),
            json!("../secret"),
            json!("a/../b"),
            json!("./a"),
            json!("a/./b"),
            json!("a//b"),
            json!("a\\b"),
            json!("~root/x"),
            json!("a\nb"),
            json!(""),
            json!("x".repeat(513)),
            json!(7),
        ] {
            assert!(post(a, json!({"op":"result","to":b,"text":"bad","artifact":bad})).is_err());
        }
        let bare = post(a, json!({"op":"result","to":b,"text":"bare"})).unwrap();
        assert_eq!(bare, json!({"seq":2,"to":b,"status":"posted"}));
        let null_art = post(
            a,
            json!({"op":"result","to":b,"text":"null art","artifact":null}),
        )
        .unwrap();
        assert_eq!(null_art, json!({"seq":3,"to":b,"status":"posted"}));
        let to_c = post(
            a,
            json!({"op":"result","to":c,"text":"for c","artifact":"out/c.txt"}),
        )
        .unwrap();
        assert_eq!(to_c, json!({"seq":4,"to":c,"status":"posted"}));
        let to_lead = post(b, json!({"op":"result","to":"lead","text":"for lead"})).unwrap();
        assert_eq!(to_lead, json!({"seq":5,"to":"lead","status":"posted"}));
        let ask = post(a, json!({"op":"help","to":b,"text":"please review"})).unwrap();
        assert_eq!(ask, json!({"seq":6,"to":b,"status":"posted"}));
        let reply = post(b, json!({"op":"reply","ref":6,"text":"reviewed"})).unwrap();
        assert_eq!(reply, json!({"seq":7,"to":a,"status":"posted"}));
        let results = |who, x, all| channel(&dir, who, &x, all).unwrap();
        let seqs = |v: &Value| {
            v["results"]
                .as_array()
                .unwrap()
                .iter()
                .map(|r| r["seq"].as_u64().unwrap())
                .collect::<Vec<_>>()
        };
        let b_pending = results(b, json!({"op":"results"}), false);
        assert_eq!(seqs(&b_pending), vec![1, 2, 3]);
        assert_eq!(b_pending["you"], b);
        assert_eq!(b_pending["results"][0]["type"], "result");
        assert_eq!(b_pending["results"][0]["kind"], "message");
        assert_eq!(b_pending["results"][0]["from"], a);
        assert_eq!(b_pending["results"][0]["to"], b);
        assert_eq!(b_pending["results"][0]["artifact"], "reports/done.md");
        assert!(b_pending["results"][1].get("artifact").is_none());
        assert!(b_pending["results"][2].get("artifact").is_none());
        assert_eq!(seqs(&results(c, json!({"op":"results"}), false)), vec![4]);
        assert_eq!(
            seqs(&results("lead", json!({"op":"results"}), false)),
            vec![5]
        );
        assert_eq!(
            seqs(&results(a, json!({"op":"results"}), false)),
            Vec::<u64>::new()
        );
        assert_eq!(
            seqs(&results("other", json!({"op":"results"}), false)),
            Vec::<u64>::new()
        );
        assert_eq!(
            seqs(&results("user", json!({"op":"results"}), true)),
            Vec::<u64>::new()
        );
        assert_eq!(
            channel(&dir, b, &json!({"op":"requests"}), false).unwrap()["requests"]
                .as_array()
                .unwrap()
                .len(),
            0
        );
        for who in [a, c, "other", "lead", "all"] {
            assert!(post(who, json!({"op":"ack","ref":1})).is_err());
        }
        for bad_ref in [
            json!(null),
            json!(0),
            json!("1"),
            json!(99),
            json!(6),
            json!(7),
        ] {
            assert!(post(b, json!({"op":"ack","ref":bad_ref})).is_err());
        }
        let ack = post(b, json!({"op":"ack","ref":1,"to":"all","text":"ignored"})).unwrap();
        assert_eq!(ack, json!({"seq":8,"ref":1,"to":a,"status":"posted"}));
        let again = post(b, json!({"op":"ack","ref":1})).unwrap();
        assert_eq!(again, ack);
        assert_eq!(
            seqs(&results(b, json!({"op":"results"}), false)),
            vec![2, 3]
        );
        assert_eq!(seqs(&results(c, json!({"op":"results"}), false)), vec![4]);
        let ack_c = post(c, json!({"op":"ack","ref":4})).unwrap();
        assert_eq!(ack_c, json!({"seq":9,"ref":4,"to":a,"status":"posted"}));
        assert_eq!(
            seqs(&results(c, json!({"op":"results"}), false)),
            Vec::<u64>::new()
        );
        let rows = stored(&dir);
        assert_eq!(rows.len(), 9);
        assert_eq!(rows[7]["kind"], "message");
        assert_eq!(rows[7]["type"], "ack");
        assert_eq!(rows[7]["from"], b);
        assert_eq!(rows[7]["to"], a);
        assert_eq!(rows[7]["ref"], 1);
        assert_eq!(rows[7]["text"], "received");
        assert!(rows[7].get("artifact").is_none());
        let inbox = |who, all| channel(&dir, who, &json!({"op":"inbox"}), all).unwrap();
        let entries = |v: &Value| {
            v["entries"]
                .as_array()
                .unwrap()
                .iter()
                .map(|r| r["seq"].as_u64().unwrap())
                .collect::<Vec<_>>()
        };
        assert_eq!(entries(&inbox(a, false)), vec![1, 2, 3, 4, 6, 7, 8, 9]);
        assert_eq!(entries(&inbox(b, false)), vec![1, 2, 3, 5, 6, 7, 8]);
        assert_eq!(entries(&inbox(c, false)), vec![4, 9]);
        assert_eq!(entries(&inbox("other", false)), Vec::<u64>::new());
        assert_eq!(entries(&inbox("user", true)).len(), 9);
        close(&dir, b);
        assert!(post(a, json!({"op":"result","to":b,"text":"late"})).is_err());
        close(&dir, a);
        close(&dir, c);
        fs::remove_dir_all(dir).unwrap();
    }
    #[test]
    fn pending_results_are_recipient_scoped_bounded_paginated_and_gapped() {
        let dir = temp("results-pending");
        let a = "111111111111111111111111";
        let b = "222222222222222222222222";
        let c = "333333333333333333333333";
        for id in [a, b, c] {
            worker(&dir, id);
        }
        let post = |who, x| channel(&dir, who, &x, false);
        for n in 0..22 {
            post(a, json!({"op":"result","to":b,"text":format!("r{n}")})).unwrap();
        }
        post(c, json!({"op":"result","to":b,"text":"from c"})).unwrap();
        let results = |who, x, all| channel(&dir, who, &x, all).unwrap();
        let seqs = |v: &Value| {
            v["results"]
                .as_array()
                .unwrap()
                .iter()
                .map(|r| r["seq"].as_u64().unwrap())
                .collect::<Vec<_>>()
        };
        assert_eq!(
            post(b, json!({"op":"ack","ref":1})).unwrap(),
            json!({"seq":24,"ref":1,"to":a,"status":"posted"})
        );
        // Only the recipient has a pending delivery. The sender sees it in the inbox.
        assert!(seqs(&results(c, json!({"op":"results"}), false)).is_empty());
        let bounded = results(b, json!({"op":"results"}), false);
        let list = seqs(&bounded);
        assert_eq!(list.len(), 20);
        assert_eq!(list, (4..=23).collect::<Vec<_>>());
        assert_eq!(bounded["gap"], json!({"omitted":2,"before":4}));
        assert_eq!(bounded["you"], b);
        let page = results(b, json!({"op":"results","after":2}), false);
        assert_eq!(seqs(&page), (3..=22).collect::<Vec<_>>());
        assert!(page.get("gap").is_none());
        let tail = results(b, json!({"op":"results","after":22}), false);
        assert_eq!(seqs(&tail), vec![23]);
        let tail2 = results(b, json!({"op":"results","after":23}), false);
        assert_eq!(seqs(&tail2), Vec::<u64>::new());
        assert_eq!(
            seqs(&results("user", json!({"op":"results"}), true)),
            Vec::<u64>::new()
        );
        assert_eq!(
            seqs(&results(a, json!({"op":"results"}), true)),
            Vec::<u64>::new()
        );
        let all = stored(&dir);
        assert_eq!(all.len(), 24);
        let kept: Vec<Value> = all
            .into_iter()
            .filter(|r| r["seq"].as_u64().unwrap() > 10)
            .collect();
        write(&dir.join(".inbox-v1"), &serde_json::to_vec(&kept).unwrap()).unwrap();
        let gapped = results(b, json!({"op":"results","after":2}), false);
        assert_eq!(seqs(&gapped), (11..=23).collect::<Vec<_>>());
        assert_eq!(gapped["gap"], json!({"after":2,"before":11}));
        let trimmed = results(b, json!({"op":"results"}), false);
        assert_eq!(seqs(&trimmed), (11..=23).collect::<Vec<_>>());
        assert_eq!(trimmed["gap"], json!({"after":0,"before":11}));
        assert_eq!(
            results(b, json!({"op":"results","after":2}), false)["you"],
            b
        );
        fs::remove_dir_all(dir).unwrap();
    }
}
