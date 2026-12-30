//! Portable project notes. All sizes are UTF-8 bytes unless stated otherwise.
//!
//! * search {query?, archived?:bool, offset?:uint} -> {notes:[{id,title,revision,snippet}]}
//!   archived=true selects only archived notes. All query words must occur.
//!   Offset is 0..=128 (default 0). Up to 8 results per page, snippets <=120 characters.
//!   Limits: 256-byte query, 128 notes including archives, 512 directory entries.
//!   IDs match [a-z0-9][a-z0-9_-]{0,63}. Title <=128, actor <=64, body <=16384.
//! * read_note {id, revision?}, save_note {id,title,text,expected} and
//!   restore_note {id,revision,expected} -> {id,title,revision,text}.
//! * history {id} -> {versions:[{revision,time,actor}]} newest first, Unix seconds.
//! * archive_note {id,expected} -> {id,revision,archived:true}.
//!
//! Mutations require edit and the current opaque revision ("" only for creation).
//! Archive adds a readable snapshot. Restore any retained revision, including the
//! archive snapshot, to append an active copy. Keep the latest 32 snapshots.
//! A revision is 16 lowercase hex digits. Writers take a nonblocking advisory
//! lock on the knowledge directory. Retry contention, reload on revision conflict.
//! A file is bounded to 544 KiB, each comment line to 768 bytes.
//! One atomic replacement of <id>.md commits both the head and its history.
//! Each Markdown section has a v1 JSON comment and a byte-counted body so even
//! pasted copies of other notes cannot introduce fake revisions.
use crate::team_space::{Result, now, read, text, write};
use serde_json::{Value, json};
use std::{
    ffi::CString,
    fs::{self, File},
    io,
    os::{
        fd::{AsRawFd, FromRawFd},
        unix::{ffi::OsStrExt, fs::MetadataExt},
    },
    path::{Component, Path},
};

const BODY: usize = 16 * 1024;
const TITLE: usize = 128;
const ACTOR: usize = 64;
const VERSIONS: usize = 32;
const MAX_FILE: usize = (BODY + 1024) * VERSIONS;
const MAX_NOTES: usize = 128;
const HEADER: &str = "<!-- nekyia-knowledge-v1 ";
const INVALID: &str = "invalid knowledge note";
const UNSAFE: &str = "unsafe knowledge directory";
const CONFLICT: &str = "note revision conflict";
const MISSING: &str = "note not found";

fn valid_id(id: &str) -> bool {
    (1..=64).contains(&id.len())
        && id.bytes().enumerate().all(|(i, c)| {
            c.is_ascii_lowercase() || c.is_ascii_digit() || (i != 0 && matches!(c, b'_' | b'-'))
        })
}

fn token(s: &str) -> bool {
    s.len() == 16 && s.bytes().all(|c| c.is_ascii_hexdigit())
}

// Reject common accidental credential pastes on both import and export. This is
// a heuristic, not a guarantee. Never include payloads or paths in diagnostics.
fn check(s: &str, limit: usize, multiline: bool) -> Result<()> {
    if s.len() > limit
        || s.trim().is_empty()
        || s.chars()
            .any(|c| c.is_control() && !(multiline && matches!(c, '\t' | '\n')))
    {
        return Err("invalid or oversized note field");
    }
    let lower = s.to_ascii_lowercase();
    let compact: String = lower
        .chars()
        .filter(|c| !c.is_whitespace() && !matches!(*c, '"' | '\''))
        .collect();
    if [
        "private key-----",
        "bearer ",
        "github_pat_",
        "ghp_",
        "gho_",
        "ghs_",
        "ghu_",
        "ghr_",
        "glpat-",
        "xoxp-",
        "xoxb-",
        "sk-proj-",
        "sk-ant-",
        "sk_live_",
    ]
    .iter()
    .any(|&needle| lower.contains(needle))
        || [
            "password",
            "passwd",
            "secret",
            "api_key",
            "apikey",
            "api-key",
            "token",
            "authorization",
        ]
        .iter()
        .any(|&key| {
            compact
                .match_indices(key)
                .any(|(i, _)| compact[i + key.len()..].starts_with(['=', ':']))
        })
        || lower
            .split(|c: char| !c.is_ascii_alphanumeric() && !matches!(c, '-' | '_'))
            .any(|word| {
                (word.starts_with("sk-") && word.len() >= 20)
                    || (word.starts_with("akia") && word.len() == 20)
                    || (word.starts_with("aiza") && word.len() == 39)
            })
        || lower.split_whitespace().any(|word| {
            word.split_once("://").is_some_and(|(_, rest)| {
                rest.split('/')
                    .next()
                    .is_some_and(|host| host.contains('@'))
            })
        })
    {
        return Err("remove possible credentials from note");
    }
    Ok(())
}

// Pin every ancestor, including project parents. Only the two fixed children
// may be created. A missing directory is distinct from a refused link.
fn directory(root: &Path, create: bool) -> Result<Option<File>> {
    if !root.is_absolute() {
        return Err(UNSAFE);
    }
    let mut dir = File::open("/").map_err(|_| UNSAFE)?;
    let parents = root.components().skip(1).map(|part| (part, false));
    for (part, child) in parents.chain([
        (Component::Normal(".nekyia".as_ref()), true),
        (Component::Normal("knowledge".as_ref()), true),
    ]) {
        let Component::Normal(name) = part else {
            return Err(UNSAFE);
        };
        let name = CString::new(name.as_bytes()).map_err(|_| UNSAFE)?;
        let parent = dir.as_raw_fd();
        if child
            && create
            && unsafe { libc::mkdirat(parent, name.as_ptr(), 0o700) } < 0
            && io::Error::last_os_error().kind() != io::ErrorKind::AlreadyExists
        {
            return Err("cannot create knowledge directory");
        }
        let flags = libc::O_RDONLY | libc::O_CLOEXEC | libc::O_DIRECTORY | libc::O_NOFOLLOW;
        let fd = unsafe { libc::openat(parent, name.as_ptr(), flags) };
        if fd < 0 {
            if child && !create && io::Error::last_os_error().kind() == io::ErrorKind::NotFound {
                return Ok(None);
            }
            return Err(UNSAFE);
        }
        dir = unsafe { File::from_raw_fd(fd) };
        if child {
            let m = dir.metadata().map_err(|_| UNSAFE)?;
            if m.uid() != unsafe { libc::geteuid() } || m.mode() & 0o022 != 0 {
                return Err(UNSAFE);
            }
        }
    }
    Ok(Some(dir))
}

// Give the path-based team_space helpers a stable parent even if a component
// is swapped after openat. Never change the process working directory.
#[cfg(target_os = "linux")]
fn within(dir: &File, f: impl FnOnce(&Path) -> Result<Value>) -> Result<Value> {
    f(Path::new(&format!("/proc/self/fd/{}", dir.as_raw_fd())))
}

#[cfg(target_os = "macos")]
fn within(dir: &File, f: impl FnOnce(&Path) -> Result<Value> + Send) -> Result<Value> {
    unsafe extern "C" {
        fn pthread_fchdir_np(fd: libc::c_int) -> libc::c_int;
    }
    // The temporary thread owns its cwd for exactly the lifetime of the call.
    std::thread::scope(|scope| {
        std::thread::Builder::new()
            .spawn_scoped(scope, move || {
                if unsafe { pthread_fchdir_np(dir.as_raw_fd()) } != 0 {
                    return Err(UNSAFE);
                }
                f(Path::new("."))
            })
            .map_err(|_| UNSAFE)?
            .join()
            .map_err(|_| "knowledge operation failed")?
    })
}

struct Version<'a> {
    raw: &'a str,
    title: &'a str,
    body: &'a str,
    actor: String,
    time: u64,
    archived: bool,
    revision: String,
    parent: String,
}

impl Version<'_> {
    fn note(&self, id: &str) -> Value {
        json!({"id":id,"title":self.title,"revision":self.revision,"text":self.body})
    }
}

// Stable FNV-1a change detector, not authentication. Include the previous
// revision in the record so identical saves within a second advance the head.
fn parse<'a>(id: &str, data: &'a str) -> Result<Version<'a>> {
    let (header, rest) = data.split_once('\n').ok_or(INVALID)?;
    if header.len() > 768 {
        return Err(INVALID);
    }
    let meta: Value = serde_json::from_str(
        header
            .strip_prefix(HEADER)
            .and_then(|s| s.strip_suffix(" -->"))
            .ok_or(INVALID)?,
    )
    .map_err(|_| INVALID)?;
    let parent = meta["parent"].as_str().ok_or(INVALID)?;
    if meta["id"] != id || (!parent.is_empty() && !token(parent)) {
        return Err(INVALID);
    }
    check(id, 64, false)?;
    let actor = meta["actor"].as_str().ok_or(INVALID)?;
    check(actor, ACTOR, false)?;
    let (title, rest) = rest
        .strip_prefix("# ")
        .and_then(|s| s.split_once("\n\n"))
        .ok_or(INVALID)?;
    check(title, TITLE, false)?;
    let len = meta["bytes"]
        .as_u64()
        .filter(|n| *n <= BODY as u64)
        .ok_or(INVALID)? as usize;
    let (body, tail) = rest.split_at_checked(len).ok_or(INVALID)?;
    check(body, BODY, true)?;
    let tail = tail.strip_prefix("\n\n").ok_or(INVALID)?;
    let raw = &data[..data.len() - tail.len()];
    let hash = raw.bytes().fold(0xcbf29ce484222325u64, |h, b| {
        (h ^ u64::from(b)).wrapping_mul(0x100000001b3)
    });
    Ok(Version {
        raw,
        title,
        body,
        actor: actor.to_owned(),
        time: meta["time"].as_u64().ok_or(INVALID)?,
        archived: meta["archived"].as_bool().ok_or(INVALID)?,
        revision: format!("{hash:016x}"),
        parent: parent.to_owned(),
    })
}

fn history<'a>(id: &str, mut data: &'a str) -> Result<Vec<Version<'a>>> {
    let mut versions = Vec::new();
    while !data.is_empty() {
        if versions.len() == VERSIONS {
            return Err(INVALID);
        }
        let v = parse(id, data)?;
        data = &data[v.raw.len()..];
        versions.push(v);
    }
    // An unpaired parent is valid only where retention pruned the oldest entry.
    if versions
        .windows(2)
        .any(|pair| pair[0].parent != pair[1].revision)
        || (versions.len() < VERSIONS && versions.last().is_some_and(|v| !v.parent.is_empty()))
    {
        return Err(INVALID);
    }
    Ok(versions)
}

fn ids(dir: &Path, reserve: usize) -> Result<Vec<String>> {
    let mut names = Vec::new();
    for (i, entry) in fs::read_dir(dir).map_err(|_| UNSAFE)?.enumerate() {
        if i + reserve >= 512 {
            return Err("too many knowledge directory entries");
        }
        let name = entry.map_err(|_| UNSAFE)?.file_name();
        if let Some(id) = name
            .to_str()
            .and_then(|n| n.strip_suffix(".md"))
            .filter(|id| valid_id(id))
        {
            if names.len() == MAX_NOTES {
                return Err("too many knowledge notes");
            }
            names.push(id.to_owned());
        }
    }
    names.sort_unstable();
    Ok(names)
}

fn search(dir: &Path, query: &str, archived: bool, offset: usize) -> Result<Value> {
    let query = query.to_lowercase();
    let words: Vec<_> = query.split_whitespace().collect();
    let mut hits = Vec::new();
    for id in ids(dir, 0)? {
        let Some(data) = read(&dir.join(format!("{id}.md")), MAX_FILE)? else {
            continue;
        };
        if !data.starts_with(HEADER.as_bytes()) {
            continue;
        }
        let head = parse(&id, std::str::from_utf8(&data).map_err(|_| INVALID)?)?;
        if head.archived != archived {
            continue;
        }
        let heading = format!("{} {}", id, head.title.to_lowercase());
        let body = head.body.to_lowercase();
        if !words
            .iter()
            .all(|&word| heading.contains(word) || body.contains(word))
        {
            continue;
        }
        let score = words.iter().filter(|word| heading.contains(**word)).count();
        let start = words
            .iter()
            .filter_map(|&word| body.find(word))
            .min()
            .map(|pos| body[..pos].chars().count().saturating_sub(32))
            .unwrap_or(0);
        let snippet: String = head.body.chars().skip(start).take(120).collect();
        let snippet = snippet.split_whitespace().collect::<Vec<_>>().join(" ");
        hits.push((
            score,
            json!({"id":id,"title":head.title,"revision":head.revision,"snippet":snippet}),
        ));
    }
    // Stable sort retains lexical id order within the same score.
    hits.sort_by_key(|(score, _)| std::cmp::Reverse(*score));
    let notes: Vec<_> = hits
        .into_iter()
        .skip(offset)
        .take(8)
        .map(|(_, note)| note)
        .collect();
    Ok(json!({"notes":notes}))
}

/// The caller supplies the authenticated actor and project edit permission.
/// Only explicit fields enter the file. Neither actor nor edit comes from a.
pub fn handle(root: &Path, actor: &str, a: &Value, edit: bool) -> Result<Value> {
    let op = a["op"].as_str().ok_or("missing knowledge operation")?;
    if op == "search" {
        let query = match a.get("query") {
            None => "",
            Some(q) => q
                .as_str()
                .filter(|s| s.len() <= 256)
                .ok_or("invalid query")?,
        };
        let archived = match a.get("archived") {
            None => false,
            Some(v) => v.as_bool().ok_or("invalid archive filter")?,
        };
        let offset = match a.get("offset") {
            None => 0,
            Some(v) => v
                .as_u64()
                .filter(|n| *n <= MAX_NOTES as u64)
                .ok_or("invalid search offset")? as usize,
        };
        let Some(dir) = directory(root, false)? else {
            return Ok(json!({"notes":[]}));
        };
        return within(&dir, |path| search(path, query, archived, offset));
    }
    let change = match op {
        "read_note" | "history" => false,
        "save_note" | "restore_note" | "archive_note" if edit => true,
        "save_note" | "restore_note" | "archive_note" => return Err("knowledge is read-only"),
        _ => return Err("unknown knowledge operation"),
    };
    let id = a["id"]
        .as_str()
        .filter(|id| valid_id(id))
        .ok_or("invalid note id")?;
    check(id, 64, false)?;
    let expected = if change {
        check(actor, ACTOR, false)?;
        a["expected"]
            .as_str()
            .filter(|s| token(s) || (op == "save_note" && s.is_empty()))
            .ok_or("expected revision required")?
    } else {
        ""
    };
    let saved = if op == "save_note" {
        if a["title"].as_str().is_some_and(|s| s.len() > TITLE) {
            return Err("note title too long");
        }
        let title = text(a, "title", TITLE)?;
        let body = a["text"].as_str().ok_or("note text required")?;
        check(title, TITLE, false)?;
        check(body, BODY, true)?;
        Some((title, body))
    } else {
        None
    };

    let creating = saved.is_some() && expected.is_empty();
    let dir = directory(root, creating)?.ok_or(MISSING)?;
    // The open directory is the cross-process lock. Keep it live through rename.
    if change {
        dir.try_lock()
            .map_err(|_| "another knowledge change in progress, retry shortly")?;
    }
    within(&dir, |dir| {
        let path = dir.join(format!("{id}.md"));
        let data = read(&path, MAX_FILE)?;
        let versions = match data.as_deref() {
            Some([]) => return Err(INVALID),
            Some(bytes) => history(id, std::str::from_utf8(bytes).map_err(|_| INVALID)?)?,
            None if creating => Vec::new(),
            None => return Err(MISSING),
        };
        let head = versions.first();
        if change && head.map_or("", |v| v.revision.as_str()) != expected {
            return Err(CONFLICT);
        }
        if op == "history" {
            let rows: Vec<_> = versions
                .iter()
                .map(|v| json!({"revision":v.revision,"time":v.time,"actor":v.actor}))
                .collect();
            return Ok(json!({"versions":rows}));
        }
        let selected = || {
            let revision = a["revision"]
                .as_str()
                .filter(|s| token(s))
                .ok_or("revision required")?;
            versions
                .iter()
                .find(|v| v.revision == revision)
                .ok_or("revision not found")
        };
        if op == "read_note" {
            let v = if a.get("revision").is_some() {
                selected()?
            } else {
                head.ok_or(MISSING)?
            };
            return Ok(v.note(id));
        }
        if head.is_some_and(|v| v.archived) && op != "restore_note" {
            return Err("restore archived note first");
        }
        if creating && ids(dir, 1)?.len() >= MAX_NOTES {
            return Err("knowledge note limit reached");
        }
        let (title, body) = match saved {
            Some(fields) => fields,
            None => {
                let v = if op == "restore_note" {
                    selected()?
                } else {
                    head.ok_or(MISSING)?
                };
                (v.title, v.body)
            }
        };
        let archived = op == "archive_note";
        let meta = json!({"id":id,"time":now(),"actor":actor,"archived":archived,
                          "parent":expected,"bytes":body.len()});
        let mut next = format!("{HEADER}{meta} -->\n# {title}\n\n{body}\n\n");
        for v in versions.iter().take(VERSIONS - 1) {
            next.push_str(v.raw);
        }
        if next.len() > MAX_FILE {
            return Err("knowledge file too large");
        }
        let new = parse(id, &next)?;
        write(&path, next.as_bytes())?;
        if archived {
            Ok(json!({"id":id,"revision":new.revision,"archived":true}))
        } else {
            Ok(new.note(id))
        }
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::{
        os::unix::fs::symlink,
        path::PathBuf,
        sync::atomic::{AtomicUsize, Ordering},
    };

    struct Project(PathBuf);
    impl Project {
        fn new() -> Self {
            static N: AtomicUsize = AtomicUsize::new(0);
            let path = std::env::temp_dir().canonicalize().unwrap().join(format!(
                "nk-knowledge-{}-{}-{}",
                std::process::id(),
                now(),
                N.fetch_add(1, Ordering::Relaxed)
            ));
            fs::create_dir(&path).unwrap();
            Self(path)
        }
        fn run(&self, a: Value) -> Result<Value> {
            handle(&self.0, "writer", &a, true)
        }
        fn file(&self) -> PathBuf {
            self.0.join(".nekyia/knowledge/intro.md")
        }
    }
    impl Drop for Project {
        fn drop(&mut self) {
            let _ = fs::remove_dir_all(&self.0);
        }
    }
    fn save() -> Value {
        json!({"op":"save_note","id":"intro","expected":"","title":"First note",
            "text":"  Привет\n\n<!-- nekyia-knowledge-v1 {} -->\n","actor":"spoof"})
    }

    #[test]
    fn missing_and_denied_operations_leave_no_state() {
        let p = Project::new();
        assert_eq!(
            handle(&p.0, "reader", &json!({"op":"search"}), false).unwrap(),
            json!({"notes":[]})
        );
        for op in ["save_note", "restore_note", "archive_note"] {
            let mut a = save();
            a["op"] = json!(op);
            assert!(handle(&p.0, "reader", &a, false).is_err());
        }
        for id in ["../x", ".hidden", "a/b", "X", "x.md", ""] {
            let mut a = save();
            a["id"] = json!(id);
            assert!(p.run(a).is_err());
        }
        for body in ["password = dummy".to_string(), "я".repeat(BODY / 2 + 1)] {
            let mut a = save();
            a["text"] = json!(body);
            assert!(p.run(a).is_err());
        }
        assert!(!p.0.join(".nekyia").exists());
    }

    #[test]
    fn portable_history_and_reversible_archive() {
        let p = Project::new();
        let first = p.run(save()).unwrap();
        assert_eq!(first["text"], save()["text"]);
        assert!(
            fs::read_to_string(p.file())
                .unwrap()
                .contains("# First note\n\n  Привет")
        );
        assert_eq!(p.run(save()), Err(CONFLICT));
        let mut update = save();
        update["expected"] = first["revision"].clone();
        update["text"] = json!("Changed");
        assert!(handle(&p.0, "reader", &update, false).is_err());
        let second = p.run(update.clone()).unwrap();
        assert_eq!(p.run(update), Err(CONFLICT));
        let old = json!({"op":"read_note","id":"intro","revision":first["revision"]});
        assert_eq!(p.run(old).unwrap(), first);
        let archive = p
            .run(json!({"op":"archive_note","id":"intro","expected":second["revision"]}))
            .unwrap();
        assert_eq!(p.run(json!({"op":"search"})).unwrap(), json!({"notes":[]}));
        let hits = p.run(json!({"op":"search","archived":true})).unwrap();
        assert_eq!(hits["notes"][0]["revision"], archive["revision"]);
        let mut restore = json!({"op":"restore_note","id":"intro","revision":first["revision"],"expected":second["revision"]});
        assert_eq!(p.run(restore.clone()), Err(CONFLICT));
        restore["expected"] = archive["revision"].clone();
        let restored = p.run(restore).unwrap();
        assert_ne!(restored["revision"], first["revision"]);
        assert_eq!(restored["text"], first["text"]);
        let q = Project::new();
        directory(&q.0, true).unwrap();
        fs::copy(p.file(), q.file()).unwrap();
        let h = q.run(json!({"op":"history","id":"intro"})).unwrap();
        let rows = h["versions"].as_array().unwrap();
        assert_eq!(rows.len(), 4);
        assert_eq!(rows[0]["actor"], "writer");
        assert!(rows[0]["time"].is_u64());
        assert_eq!(rows[1]["revision"], archive["revision"]);
        let hits = q
            .run(json!({"op":"search","query":"first ПРИВЕТ"}))
            .unwrap();
        assert_eq!(hits["notes"][0]["revision"], restored["revision"]);
        assert!(hits["notes"][0].get("text").is_none());
    }

    #[test]
    fn refuses_symlink_ancestors_leaf_and_hardlinks() {
        let p = Project::new();
        let other = Project::new();
        other.run(save()).unwrap();
        let link = p.0.join("parent");
        symlink(&other.0, &link).unwrap();
        assert!(handle(&link, "reader", &json!({"op":"search"}), false).is_err());
        let state = p.0.join(".nekyia");
        symlink(other.0.join(".nekyia"), &state).unwrap();
        assert!(p.run(save()).is_err());
        fs::remove_file(&state).unwrap();
        fs::create_dir(&state).unwrap();
        let dir = state.join("knowledge");
        symlink(other.file().parent().unwrap(), &dir).unwrap();
        assert!(p.run(json!({"op":"search"})).is_err());
        fs::remove_file(&dir).unwrap();
        fs::create_dir(dir).unwrap();
        symlink(other.file(), p.file()).unwrap();
        let read_note = json!({"op":"read_note","id":"intro"});
        assert!(p.run(read_note.clone()).is_err());
        assert!(p.run(save()).is_err());
        fs::remove_file(p.file()).unwrap();
        fs::hard_link(other.file(), p.file()).unwrap();
        assert!(p.run(read_note).is_err());
    }

    #[test]
    fn bounded_search_pages_and_match_context() {
        let p = Project::new();
        let mut a = save();
        a["text"] = json!(format!("{} unique", "я".repeat(200)));
        for i in 0..9 {
            a["id"] = json!(format!("item-{i}"));
            p.run(a.clone()).unwrap();
        }
        let hits = p.run(json!({"op":"search","query":"UNIQUE"})).unwrap();
        let rows = hits["notes"].as_array().unwrap();
        assert_eq!(rows.len(), 8);
        assert_eq!(rows[0]["id"], "item-0");
        let snippet = rows[0]["snippet"].as_str().unwrap();
        assert!(snippet.contains("unique") && snippet.chars().count() <= 120);
        let next = p
            .run(json!({"op":"search","query":"unique","offset":8}))
            .unwrap();
        assert_eq!(next["notes"].as_array().unwrap().len(), 1);
        assert_eq!(next["notes"][0]["id"], "item-8");
    }

    #[test]
    fn broken_history_is_never_overwritten() {
        let p = Project::new();
        let first = p.run(save()).unwrap();
        let mut update = save();
        update["expected"] = first["revision"].clone();
        update["text"] = json!("Changed");
        let second = p.run(update.clone()).unwrap();
        let damaged = fs::read_to_string(p.file())
            .unwrap()
            .replace("Привет", "привет");
        fs::write(p.file(), &damaged).unwrap();
        update["expected"] = second["revision"].clone();
        assert_eq!(p.run(update), Err(INVALID));
        assert_eq!(fs::read_to_string(p.file()).unwrap(), damaged);
    }

    #[test]
    fn repeated_saves_advance_revision_and_bound_history() {
        let p = Project::new();
        let mut a = save();
        for _ in 0..=VERSIONS {
            let note = p.run(a.clone()).unwrap();
            assert_ne!(a["expected"], note["revision"]);
            a["expected"] = note["revision"].clone();
        }
        let h = p.run(json!({"op":"history","id":"intro"})).unwrap();
        assert_eq!(h["versions"].as_array().unwrap().len(), VERSIONS);
        let _lock = directory(&p.0, false).unwrap().unwrap();
        _lock.try_lock().unwrap();
        assert!(p.run(a).is_err());
    }
}
