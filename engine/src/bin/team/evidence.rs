//! Per-assignment observations in the worker's own checkout. Never run status,
//! diff or ls-files --modified: even read-only comparisons can run clean filters.
//! Only names and fixed diagnostics leave this module. No file contents, object
//! IDs, Git diagnostics or absolute paths go in the record.
use serde_json::{Value, json};
use std::{
    collections::BTreeMap,
    ffi::CString,
    fs::File,
    io::{self, Read},
    os::fd::{AsRawFd, FromRawFd},
    path::Path,
    process::{Command, Stdio},
    sync::mpsc::{self, Receiver, SyncSender},
    thread,
    time::{Duration, Instant},
};

const TIME_LIMIT: Duration = Duration::from_millis(450);
const MAX_LIST: usize = 512 * 1024;
const MAX_ENTRIES: usize = 4096;
const MAX_FILES: usize = 32;
const MAX_NAMES: usize = 4096;
const TIMEOUT: &str = "snapshot timed out";
const LIMIT: &str = "snapshot limit exceeded";
const UNAVAILABLE: &str = "Git worktree unavailable";
pub(super) const NO_START: &str = "no assignment baseline";

// A bounded worker thread per guard. A stuck network filesystem can spoil a
// sample, but cannot stall terminal I/O or accumulate more scanner threads.
struct Request {
    deadline: Instant,
    result: SyncSender<Snapshot>,
}

pub(super) struct Tracker {
    requests: SyncSender<Request>,
    before: Option<Snapshot>,
}

pub(super) struct Scan {
    deadline: Instant,
    result: Receiver<Snapshot>,
}

impl Scan {
    pub(super) fn poll(&self) -> Option<Snapshot> {
        match self.result.try_recv() {
            Ok(result) => Some(result),
            Err(mpsc::TryRecvError::Disconnected) => Some(Err(UNAVAILABLE)),
            Err(_) if Instant::now() >= self.deadline => Some(Err(TIMEOUT)),
            Err(_) => None,
        }
    }

    // Only before launch or after leaving the terminal loop.
    pub(super) fn wait(self) -> Snapshot {
        self.result
            .recv_timeout(self.deadline.saturating_duration_since(Instant::now()))
            .unwrap_or_else(|err| match err {
                mpsc::RecvTimeoutError::Timeout => Err(TIMEOUT),
                mpsc::RecvTimeoutError::Disconnected => Err(UNAVAILABLE),
            })
    }
}

impl Tracker {
    pub(super) fn launch(cwd: &Path) -> Self {
        let (requests, rx) = mpsc::sync_channel::<Request>(1);
        let cwd = cwd.to_owned();
        let _ = thread::Builder::new().spawn(move || {
            for request in rx {
                let _ = request.result.send(snapshot(&cwd, request.deadline));
            }
        });
        let mut tracker = Self {
            requests,
            before: None,
        };
        tracker.before = Some(tracker.scan().wait());
        tracker
    }

    pub(super) fn scan(&self) -> Scan {
        let deadline = Instant::now() + TIME_LIMIT;
        let (tx, result) = mpsc::sync_channel(1);
        let _ = self.requests.try_send(Request {
            deadline,
            result: tx,
        });
        Scan { deadline, result }
    }

    pub(super) fn begin(&mut self, record: &mut Value, before: Snapshot) {
        self.before = Some(before);
        if let Some(fields) = record.as_object_mut() {
            fields.remove("evidence");
        }
    }

    pub(super) fn finish(&mut self, record: &mut Value, after: Snapshot) {
        let before = self.before.take().unwrap_or(Err(NO_START));
        record["evidence"] = report(before, after, record["isolated"] == true);
    }

    pub(super) fn exit(&mut self, record: &mut Value) {
        // Closing an idle terminal must not append other people's later edits.
        if record["status"] == "running" {
            self.finish(record, self.scan().wait());
        }
    }
}

fn git(cwd: &Path) -> Command {
    let mut cmd = Command::new("/usr/bin/git");
    cmd.current_dir(cwd)
        .env_clear()
        .env("PATH", "/usr/bin:/bin")
        .env("GIT_CONFIG_NOSYSTEM", "1")
        .env("GIT_CONFIG_GLOBAL", "/dev/null")
        .env("GIT_TERMINAL_PROMPT", "0")
        .env("GIT_NO_LAZY_FETCH", "1")
        .env("GIT_ALLOW_PROTOCOL", "")
        .stdin(Stdio::null())
        .stderr(Stdio::null())
        .args([
            "--no-pager",
            "--no-optional-locks",
            "-c",
            "core.hooksPath=/dev/null",
            "-c",
            "core.fsmonitor=false",
            "-c",
            "submodule.recurse=false",
        ]);
    cmd
}

// Read the pipe incrementally. Waiting for exit before draining, or draining
// until EOF without a deadline, could leave a child stuck on a full pipe.
fn listing(cwd: &Path, deadline: Instant) -> Result<Vec<u8>, &'static str> {
    if Instant::now() >= deadline {
        return Err(TIMEOUT);
    }
    let mut child = git(cwd)
        .args([
            "ls-files",
            "-z",
            "-t",
            "--stage",
            "--cached",
            "--others",
            "--exclude-standard",
            "--",
            ".",
        ])
        .stdout(Stdio::piped())
        .spawn()
        .map_err(|_| UNAVAILABLE)?;
    let result = (|| {
        let mut pipe = child.stdout.take().ok_or(UNAVAILABLE)?;
        let mut fd = libc::pollfd {
            fd: pipe.as_raw_fd(),
            events: libc::POLLIN,
            revents: 0,
        };
        let mut bytes = Vec::new();
        let mut buf = [0; 8192];
        loop {
            let left = deadline.saturating_duration_since(Instant::now());
            if left.is_zero() {
                return Err(TIMEOUT);
            }
            let ready =
                unsafe { libc::poll(&mut fd, 1, left.as_nanos().div_ceil(1_000_000) as i32) };
            if ready < 0 {
                return Err(UNAVAILABLE);
            }
            if ready == 0 {
                return Err(TIMEOUT);
            }
            let n = pipe.read(&mut buf).map_err(|_| UNAVAILABLE)?;
            if n == 0 {
                break;
            }
            if bytes.len() + n > MAX_LIST {
                return Err(LIMIT);
            }
            bytes.extend_from_slice(&buf[..n]);
        }
        loop {
            if let Some(status) = child.try_wait().map_err(|_| UNAVAILABLE)? {
                return status.success().then_some(bytes).ok_or(UNAVAILABLE);
            }
            if Instant::now() >= deadline {
                return Err(TIMEOUT);
            }
            thread::sleep(Duration::from_millis(1));
        }
    })();
    if result.is_err() {
        let _ = child.kill();
        let _ = child.wait();
    }
    result
}

fn public_path(name: &str) -> bool {
    if name.len() > 240 {
        return false;
    }
    name.split('/').all(|part| {
        let lower = part.to_ascii_lowercase();
        !part.is_empty()
            && part.trim() == part
            && !part.starts_with('-')
            && !part.chars().all(|c| c == '.')
            && part
                .chars()
                .all(|c| c.is_alphanumeric() || " ._-+@#()[]".contains(c))
            && !matches!(
                lower.as_str(),
                ".git" | ".ssh" | ".aws" | ".gnupg" | ".npmrc" | ".netrc" | "auth.json"
            )
            && ![
                ".env",
                "id_rsa",
                "id_ed25519",
                "id_ecdsa",
                "sk-",
                "akia",
                "aiza",
            ]
            .iter()
            .any(|s| lower.starts_with(s))
            && ![".key", ".pem", ".p12", ".p8", ".pfx", ".ed25519"]
                .iter()
                .any(|s| lower.ends_with(s))
            && ![
                "credential",
                "password",
                "secret",
                "github_pat_",
                "ghp_",
                "gho_",
                "ghu_",
                "ghs_",
                "ghr_",
                "glpat-",
                "xoxb-",
                "xoxp-",
                "sk_live_",
                "sk-proj-",
                "sk-ant-",
            ]
            .iter()
            .any(|s| lower.contains(s))
    })
}

#[derive(PartialEq, Eq)]
struct Stamp {
    inode: u64,
    size: i64,
    mode: libc::mode_t,
    modified: (i64, u32),
    changed: (i64, u32),
}

// Tracked paths can now have symlink parents. Pin each directory and stat
// only the final link itself. Never open a worktree file, device or FIFO.
fn stamp(root: &File, path: &str) -> io::Result<Stamp> {
    let mut parent = root.as_raw_fd();
    let mut dir;
    let mut parts = path.split('/').peekable();
    while let Some(part) = parts.next() {
        let name = CString::new(part)?;
        if parts.peek().is_none() {
            let mut stat = std::mem::MaybeUninit::<libc::stat>::uninit();
            if unsafe {
                libc::fstatat(
                    parent,
                    name.as_ptr(),
                    stat.as_mut_ptr(),
                    libc::AT_SYMLINK_NOFOLLOW,
                )
            } != 0
            {
                return Err(io::Error::last_os_error());
            }
            let s = unsafe { stat.assume_init() };
            if !matches!(s.st_mode & libc::S_IFMT, libc::S_IFREG | libc::S_IFLNK) {
                return Err(io::ErrorKind::Unsupported.into());
            }
            return Ok(Stamp {
                inode: s.st_ino,
                size: s.st_size,
                mode: s.st_mode,
                modified: (s.st_mtime, s.st_mtime_nsec as u32),
                changed: (s.st_ctime, s.st_ctime_nsec as u32),
            });
        }
        let flags = libc::O_DIRECTORY | libc::O_NOFOLLOW | libc::O_RDONLY | libc::O_CLOEXEC;
        let fd = unsafe { libc::openat(parent, name.as_ptr(), flags) };
        if fd < 0 {
            return Err(io::Error::last_os_error());
        }
        dir = unsafe { File::from_raw_fd(fd) };
        parent = dir.as_raw_fd();
    }
    Err(io::ErrorKind::InvalidInput.into())
}

pub(super) type Snapshot = Result<Tree, &'static str>;

#[derive(PartialEq, Eq)]
struct FileState {
    index: Vec<u8>,
    stamp: Option<Stamp>,
}

#[derive(Default)]
pub(super) struct Tree {
    entries: BTreeMap<String, Option<FileState>>,
    skipped: bool,
}

fn snapshot(cwd: &Path, deadline: Instant) -> Snapshot {
    let bytes = listing(cwd, deadline)?;
    let root = File::open(cwd).map_err(|_| UNAVAILABLE)?;
    collect(&root, &bytes, deadline)
}

fn collect(root: &File, bytes: &[u8], deadline: Instant) -> Snapshot {
    let mut tree = Tree::default();
    for (i, line) in bytes
        .split(|&b| b == 0)
        .filter(|line| !line.is_empty())
        .enumerate()
    {
        if i >= MAX_ENTRIES {
            return Err(LIMIT);
        }
        if Instant::now() >= deadline {
            return Err(TIMEOUT);
        }
        // -t disambiguates untracked names from the --stage index prefix.
        let (index, path) = if let Some(path) = line.strip_prefix(b"? ") {
            (&[][..], path)
        } else {
            let tab = line.iter().position(|&b| b == b'\t').ok_or(UNAVAILABLE)?;
            (&line[..tab], &line[tab + 1..])
        };
        let Some(path) = std::str::from_utf8(path).ok().filter(|p| public_path(p)) else {
            tree.skipped = true;
            continue;
        };
        let value = match stamp(root, path) {
            Ok(stat) => Some(FileState {
                index: index.to_vec(),
                stamp: Some(stat),
            }),
            Err(e) if e.kind() == io::ErrorKind::NotFound => Some(FileState {
                index: index.to_vec(),
                stamp: None,
            }),
            Err(_) => None,
        };
        let entry = tree.entries.entry(path.to_owned());
        if matches!(entry, std::collections::btree_map::Entry::Occupied(_)) || value.is_none() {
            // Ignore conflicts or unreadable entries on *both* sides, rather
            // than mistaking a failed stat for a deletion.
            tree.skipped = true;
            entry.insert_entry(None);
        } else {
            entry.insert_entry(value);
        }
    }
    Ok(tree)
}

fn report(before: Snapshot, after: Snapshot, isolated: bool) -> Value {
    let mut limitations = vec![
        "Git index and metadata only. Touches may count. Edits with unchanged metadata can be missed.",
        "Uses repository ignore rules. No history between snapshots.",
    ];
    if !isolated {
        limitations.push("Shared checkout. Changes may come from anyone.");
    }
    let mut files = Vec::new();
    let mut truncated = false;
    let status = match (before, after) {
        (Ok(before), Ok(after)) => {
            let mut budget = MAX_NAMES;
            let paths = before.entries.keys().chain(
                after
                    .entries
                    .keys()
                    .filter(|k| !before.entries.contains_key(*k)),
            );
            for name in paths {
                let a = before.entries.get(name);
                let b = after.entries.get(name);
                if a == b || a == Some(&None) || b == Some(&None) {
                    continue;
                }
                if files.len() >= MAX_FILES || name.len() > budget {
                    truncated = true;
                    limitations.push("Changed path list capped.");
                    break;
                }
                budget -= name.len();
                files.push(name.clone());
            }
            files.sort_unstable();
            if before.skipped || after.skipped {
                limitations.push("Some paths were private, unsupported or unreadable.");
                "partial"
            } else if truncated {
                "partial"
            } else {
                "ok"
            }
        }
        (Err(reason), _) | (_, Err(reason)) => {
            truncated = reason == LIMIT;
            limitations.push(reason);
            "unavailable"
        }
    };
    json!({"files":files, "status":status, "truncated":truncated,
        "scope":if isolated {"isolated"} else {"shared"}, "authorship":false, "limitations":limitations})
}

#[cfg(test)]
mod tests {
    use super::super::{apply_turn, jobs};
    use super::*;
    use std::{
        fs,
        io::Write,
        os::unix::{fs::symlink, net::UnixStream},
        path::PathBuf,
    };

    struct Fixture(PathBuf);
    impl Fixture {
        fn new() -> Self {
            let dir =
                std::env::temp_dir().join(format!("nekyia-evidence-{}", jobs::unique().unwrap()));
            fs::create_dir(&dir).unwrap();
            assert!(
                git(&dir)
                    .args(["init", "-q", "--template="])
                    .status()
                    .unwrap()
                    .success()
            );
            Self(dir)
        }

        fn sample(&self) -> Snapshot {
            snapshot(&self.0, Instant::now() + TIME_LIMIT)
        }

        fn indexed(&self, bytes: &[u8]) -> Snapshot {
            collect(
                &File::open(&self.0).unwrap(),
                bytes,
                Instant::now() + TIME_LIMIT,
            )
        }
    }

    impl Drop for Fixture {
        fn drop(&mut self) {
            let _ = fs::remove_dir_all(&self.0);
        }
    }

    #[test]
    fn indexed_dirty_to_dirty_missing_and_index_only_changes() {
        let repo = Fixture::new();
        let file = repo.0.join("dirty");
        fs::write(&file, "data one").unwrap();
        fs::write(repo.0.join("deleted"), "data two").unwrap();
        // Both snapshots have identical cached entries for the dirty paths.
        let listings =
            b"H 100644 index-a 0\tdirty\0H 100644 index-b 0\tdeleted\0H 100644 index-c 0\tindex\0";
        let start = repo.indexed(listings);
        thread::sleep(Duration::from_millis(5));
        fs::write(&file, "data two").unwrap();
        fs::remove_file(repo.0.join("deleted")).unwrap();
        let end = repo.indexed(
            b"H 100644 index-a 0\tdirty\0H 100644 index-b 0\tdeleted\0H 100644 index-d 0\tindex\0",
        );
        let row = report(start, end, true);
        assert_eq!(row["files"], json!(["deleted", "dirty", "index"]));
        assert_eq!(row["status"], "ok");
        assert_eq!(row["scope"], "isolated");
        assert!(!row.to_string().contains("index-"));
        assert!(!row.to_string().contains("data one"));
        assert!(!row.to_string().contains("data two"));
    }

    #[test]
    fn git_observes_only_project_relative_changes_and_runs_no_filters() {
        let repo = Fixture::new();
        let project = repo.0.join("project");
        fs::create_dir(&project).unwrap();
        fs::write(project.join(".gitignore"), "*.tmp\n").unwrap();
        fs::write(project.join(".gitattributes"), "* filter=marker\n").unwrap();
        let mut config = fs::OpenOptions::new()
            .append(true)
            .open(repo.0.join(".git/config"))
            .unwrap();
        writeln!(config, "[core]\n fsmonitor = ./monitor\n[filter \"marker\"]\n clean = touch marker\n required = true").unwrap();
        let monitor = repo.0.join("monitor");
        fs::write(&monitor, "#!/bin/sh\ntouch marker\n").unwrap();
        use std::os::unix::fs::PermissionsExt;
        fs::set_permissions(monitor, fs::Permissions::from_mode(0o700)).unwrap();
        fs::write(project.join("kept"), "no change").unwrap();
        fs::write(project.join("old"), "remove").unwrap();
        fs::write(project.join("edited"), "before").unwrap();
        let mut tracker = Tracker::launch(&project);
        fs::remove_file(project.join("old")).unwrap();
        fs::write(project.join("edited"), "after").unwrap();
        fs::write(project.join("тест 1.rs"), "private payload").unwrap();
        fs::write(project.join("ignored.tmp"), "").unwrap();
        fs::write(repo.0.join("outside"), "").unwrap();
        let mut row = json!({"status":"running","isolated":false});
        tracker.exit(&mut row);
        let evidence = &row["evidence"];
        assert_eq!(evidence["status"], "ok", "{evidence}");
        assert_eq!(evidence["files"], json!(["edited", "old", "тест 1.rs"]));
        assert_eq!(evidence["authorship"], false);
        assert_eq!(evidence["scope"], "shared");
        assert!(!evidence.to_string().contains("private payload"));
        assert!(!evidence.to_string().contains(repo.0.to_str().unwrap()));
        assert!(!repo.0.join("marker").exists());
        assert!(!project.join("marker").exists());
    }

    #[test]
    fn unsafe_names_and_symlink_ancestors_are_never_reported() {
        let repo = Fixture::new();
        let before = repo.sample();
        for name in [
            ".env.local",
            "auth.json",
            "app.pem",
            "ghp_example",
            "secret.txt",
            "bad\nentry",
        ] {
            fs::write(repo.0.join(name), "").unwrap();
        }
        fs::write(repo.0.join("safe"), "").unwrap();
        let row = report(before, repo.sample(), false);
        assert_eq!(row["files"], json!(["safe"]));
        assert_eq!(row["status"], "partial");
        for name in [
            "",
            "../x",
            "/tmp/x",
            "a//b",
            ".Git/config",
            "ok/.ssh/id",
            "a\\b",
            "a\tb",
        ] {
            assert!(!public_path(name), "{name}");
        }
        assert!(!public_path(&"a".repeat(241)));
        symlink(&repo.0, repo.0.join("linked")).unwrap();
        let row = report(
            repo.indexed(b""),
            repo.indexed(b"? linked/safe\0? \xff\0"),
            false,
        );
        assert_eq!(row["files"], json!([]));
        assert_eq!(row["status"], "partial");
    }

    #[test]
    fn capped_output_and_failed_snapshots_never_claim_a_clean_tree() {
        let repo = Fixture::new();
        let before = repo.sample();
        for i in 0..=MAX_FILES {
            fs::write(repo.0.join(format!("file-{i}")), "").unwrap();
        }
        let row = report(before, repo.sample(), true);
        assert_eq!(row["files"].as_array().unwrap().len(), MAX_FILES);
        assert_eq!(row["status"], "partial");
        assert_eq!(row["truncated"], true);
        let capped = repo.indexed(&b"? .env\0".repeat(MAX_ENTRIES + 1));
        let row = report(capped, repo.sample(), false);
        assert_eq!(row["status"], "unavailable");
        assert_eq!(row["files"], json!([]));
        assert_eq!(row["truncated"], true);

        let (_tx, result) = mpsc::sync_channel(1);
        let expired = Scan {
            deadline: Instant::now(),
            result,
        };
        assert!(matches!(expired.poll(), Some(Err(TIMEOUT))));
        assert!(matches!(expired.wait(), Err(TIMEOUT)));
        assert!(matches!(listing(&repo.0, Instant::now()), Err(TIMEOUT)));
        let mut unsupported = Tracker::launch(&repo.0.join("missing"));
        let mut row = json!({"status":"running"});
        unsupported.exit(&mut row);
        assert_eq!(row["evidence"]["status"], "unavailable");
        assert_eq!(row["status"], "running");
    }

    #[test]
    fn reports_followups_and_idle_close_use_distinct_assignment_windows() {
        let repo = Fixture::new();
        let mut tracker = Tracker::launch(&repo.0);
        let (mut control, mut peer) = UnixStream::pair().unwrap();
        let mut row = json!({"id":jobs::unique().unwrap(),"status":"running"});
        let first = json!({"codex":true,"assigned":true,"answer":"ok","thread":"f1741f1e-21ca-46b8-b00a-e758c38c4297","turn":"one"});
        fs::write(repo.0.join("first"), "123").unwrap();
        let mut turn = |row: &mut Value, tracker: &mut Tracker, event: &Value| {
            let sample = tracker.scan().wait();
            apply_turn(&mut control, tracker, row, event, sample).unwrap()
        };
        assert!(turn(&mut row, &mut tracker, &first));
        assert_eq!(row["evidence"]["files"], json!(["first"]));
        let saved = row.clone();
        fs::write(repo.0.join("idle"), "xyz").unwrap();
        let follow = json!({"follow":"next"});
        peer.write_all(b"N").unwrap();
        assert!(!turn(&mut row, &mut tracker, &follow));
        tracker.exit(&mut row);
        assert_eq!(row, saved);

        peer.write_all(b"Y").unwrap();
        assert!(turn(&mut row, &mut tracker, &follow));
        assert!(row.get("evidence").is_none());
        fs::write(repo.0.join("second"), "456").unwrap();
        // A duplicate reply or prompt hook must not consume the new baseline.
        assert!(turn(&mut row, &mut tracker, &first));
        assert!(turn(&mut row, &mut tracker, &json!({"start":true})));
        assert_eq!(row["status"], "running");
        assert!(turn(&mut row, &mut tracker, &json!({"answer":"done"})));
        assert_eq!(row["evidence"]["files"], json!(["second"]));
        jobs::save(&repo.0, &row).unwrap();
        assert_eq!(
            jobs::read(&repo.0, row["id"].as_str().unwrap()).unwrap()["evidence"],
            row["evidence"]
        );

        assert!(turn(&mut row, &mut tracker, &json!({"answer":"manual"})));
        assert_eq!(row["evidence"]["status"], "unavailable");
        assert!(turn(&mut row, &mut tracker, &json!({"start":true})));
        assert!(row.get("evidence").is_none());
        fs::remove_file(repo.0.join("second")).unwrap();
        tracker.exit(&mut row);
        assert_eq!(row["evidence"]["files"], json!(["second"]));
    }
}
