//! Read-only project probing and private project-folder creation for the
//! bridge. Validation happens before any mutation, and parents are opened
//! from the root descriptor without following links.
use serde_json::{Value, json};
use std::{
    ffi::{CString, OsStr},
    fs,
    io::{self, Read},
    os::{
        fd::{AsRawFd, FromRawFd, OwnedFd},
        unix::{fs::MetadataExt, process::CommandExt},
    },
    path::{Path, PathBuf},
    process::{Command, Stdio},
    sync::atomic::{AtomicU64, Ordering},
    thread,
    time::{Duration, Instant},
};

use nekyia_session::harness::remote_kinds;
const MAX_PATH: usize = 4095;
const MAX_NAME: usize = 255;
const CLONE_TIMEOUT: Duration = Duration::from_secs(120);
const TEMP_ATTEMPTS: usize = 64;
static NEXT_TEMP: AtomicU64 = AtomicU64::new(0);

fn invalid() -> io::Error {
    io::ErrorKind::InvalidInput.into()
}

fn valid_program(path: &Path) -> bool {
    path.is_absolute() && fs::metadata(path).is_ok_and(|m| m.is_file() && m.mode() & 0o111 != 0)
}

pub(super) fn program(kind: &str, paths: &[PathBuf], shell: Option<&OsStr>) -> io::Result<PathBuf> {
    if !remote_kinds().any(|name| name == kind) {
        return Err(invalid());
    }
    if kind == "zsh" {
        let sh = PathBuf::from(shell.ok_or_else(invalid)?);
        if valid_program(&sh) {
            return Ok(sh);
        }
    }
    if kind == "cursor" {
        // Installers can reassign the shared agent-host symlink. Resolve on
        // every probe and launch. A generic "agent" needs a Cursor target.
        for name in ["cursor-agent", "agent"] {
            for dir in paths {
                let candidate = dir.join(name);
                if !valid_program(&candidate) {
                    continue;
                }
                let Ok(target) = candidate.canonicalize() else {
                    continue;
                };
                if target.iter().any(|part| part == ".grok")
                    || target
                        .file_name()
                        .is_some_and(|s| s == "grok" || s == "gork")
                    || (name == "agent" && !target.iter().any(|part| part == "cursor-agent"))
                {
                    continue;
                }
                return Ok(candidate);
            }
        }
        return Err(io::ErrorKind::NotFound.into());
    }
    paths
        .iter()
        .map(|d| d.join(kind))
        .find(|p| valid_program(p))
        .ok_or_else(|| io::ErrorKind::NotFound.into())
}

pub(super) fn agents(paths: &[PathBuf], shell: Option<&OsStr>) -> Vec<&'static str> {
    remote_kinds()
        .filter(|kind| program(kind, paths, shell).is_ok())
        .collect()
}

fn canonical_home(home: Option<&str>) -> io::Result<String> {
    let home = home
        .filter(|s| Path::new(s).is_absolute() && !s.chars().any(char::is_control))
        .ok_or_else(invalid)?;
    let dir = fs::canonicalize(home)?;
    if !fs::metadata(&dir)?.is_dir() {
        return Err(invalid());
    }
    let path = dir
        .to_str()
        .filter(|s| !s.is_empty() && s.len() <= MAX_PATH && !s.chars().any(char::is_control))
        .ok_or(io::ErrorKind::InvalidData)?;
    Ok(path.to_owned())
}

pub(super) fn info(
    home: Option<&str>,
    paths: &[PathBuf],
    shell: Option<&OsStr>,
) -> io::Result<Value> {
    let path = canonical_home(home)?;
    let agents = agents(paths, shell);
    let github =
        find_git(paths).is_some() && paths.iter().any(|dir| valid_program(&dir.join("gh")));
    Ok(json!({"version":1,"path":path,"agents":agents,"canCreatePrivate":github}))
}

fn check_parent(parent: &str) -> bool {
    if parent.is_empty()
        || parent.len() > MAX_PATH
        || !parent.starts_with('/')
        || parent.chars().any(char::is_control)
    {
        return false;
    }
    if parent == "/" {
        return true;
    }
    parent[1..].split('/').all(|part| {
        !part.is_empty()
            && part != "."
            && part != ".."
            && part.len() <= MAX_NAME
            && !part.chars().any(char::is_control)
    })
}

fn valid_name(name: &str) -> bool {
    !name.is_empty()
        && name.len() <= MAX_NAME
        && name.trim() == name
        && name != "."
        && name != ".."
        && !name
            .chars()
            .any(|c| c == '/' || c == '\\' || c == '\0' || c.is_control())
}

// The parent is already canonical and slash-free inside a component; only
// the new child is appended. The caller checks the combined byte length.
fn child_path(parent: &str, name: &str) -> String {
    if parent == "/" {
        format!("/{name}")
    } else {
        format!("{parent}/{name}")
    }
}

fn parent_issue(errno: Option<i32>) -> &'static str {
    match errno {
        Some(libc::EACCES) | Some(libc::EPERM) => "permission",
        Some(libc::ENOENT) | Some(libc::ENOTDIR) | Some(libc::ELOOP) | Some(libc::ENAMETOOLONG) => {
            "parent"
        }
        _ => "failed",
    }
}

fn child_issue(errno: Option<i32>) -> &'static str {
    match errno {
        Some(libc::EEXIST) => "exists",
        Some(libc::EACCES) | Some(libc::EPERM) => "permission",
        Some(libc::ENOENT) | Some(libc::ENOTDIR) => "parent",
        _ => "failed",
    }
}

fn open_parent(parent: &str) -> Result<OwnedFd, &'static str> {
    let root = c"/";
    let fd = unsafe {
        libc::open(
            root.as_ptr(),
            libc::O_RDONLY | libc::O_DIRECTORY | libc::O_CLOEXEC | libc::O_NOFOLLOW,
        )
    };
    if fd < 0 {
        return Err("failed");
    }
    let mut dir = unsafe { OwnedFd::from_raw_fd(fd) };
    if parent == "/" {
        return Ok(dir);
    }
    for part in parent[1..].split('/') {
        let name = CString::new(part).map_err(|_| "parent")?;
        let next = unsafe {
            libc::openat(
                dir.as_raw_fd(),
                name.as_ptr(),
                libc::O_RDONLY | libc::O_DIRECTORY | libc::O_CLOEXEC | libc::O_NOFOLLOW,
            )
        };
        if next < 0 {
            return Err(parent_issue(io::Error::last_os_error().raw_os_error()));
        }
        dir = unsafe { OwnedFd::from_raw_fd(next) };
    }
    Ok(dir)
}

fn ensure_absent(parent: &OwnedFd, name: &CString) -> Result<(), &'static str> {
    let mut stat: libc::stat = unsafe { std::mem::zeroed() };
    let rc = unsafe {
        libc::fstatat(
            parent.as_raw_fd(),
            name.as_ptr(),
            &mut stat,
            libc::AT_SYMLINK_NOFOLLOW,
        )
    };
    if rc == 0 {
        return Err("exists");
    }
    let errno = io::Error::last_os_error().raw_os_error();
    if errno == Some(libc::ENOENT) {
        return Ok(());
    }
    Err(child_issue(errno))
}

fn make_child(parent: &OwnedFd, name: &CString) -> Result<(), &'static str> {
    if unsafe { libc::mkdirat(parent.as_raw_fd(), name.as_ptr(), 0o700) } < 0 {
        return Err(child_issue(io::Error::last_os_error().raw_os_error()));
    }
    // The bridge sets umask 077. Do not reopen or chmod a path that
    // someone with write access to the parent could have replaced.
    Ok(())
}

fn issue_reply(issue: &'static str) -> Value {
    json!({"version":1,"issue":issue})
}

fn validate(spec: &Value) -> Result<(&str, &str, String, &'static str), &'static str> {
    let parent = spec
        .get("parent")
        .and_then(Value::as_str)
        .filter(|parent| check_parent(parent))
        .ok_or("parent")?;
    let name = spec
        .get("name")
        .and_then(Value::as_str)
        .filter(|name| valid_name(name))
        .ok_or("name")?;
    let path = child_path(parent, name);
    if path.len() > MAX_PATH {
        return Err("name");
    }
    let agent = spec
        .get("agent")
        .and_then(Value::as_str)
        .and_then(|agent| remote_kinds().find(|kind| *kind == agent))
        .ok_or("agent")?;
    Ok((parent, name, path, agent))
}

pub(super) fn create(spec: &Value, paths: &[PathBuf], shell: Option<&OsStr>) -> io::Result<Value> {
    let (parent, name, path, wanted) = match validate(spec) {
        Ok(parts) => parts,
        Err(problem) => return Ok(issue_reply(problem)),
    };
    let parent = match open_parent(parent) {
        Ok(parent) => parent,
        Err(problem) => return Ok(issue_reply(problem)),
    };
    let name = match CString::new(name) {
        Ok(name) => name,
        Err(_) => return Ok(issue_reply("name")),
    };
    if let Err(problem) = ensure_absent(&parent, &name) {
        return Ok(issue_reply(problem));
    }
    // Recheck availability immediately before mkdir; the same detection as
    // probe is also returned on success.
    let available = agents(paths, shell);
    if !available.contains(&wanted) || !available.contains(&"zsh") {
        return Ok(issue_reply("agent"));
    }
    if let Err(problem) = make_child(&parent, &name) {
        return Ok(issue_reply(problem));
    }
    Ok(json!({"version":1,"path":path,"agents":available}))
}

fn valid_repository(repository: &str) -> bool {
    repository
        .split_once('/')
        .is_some_and(|(owner, name)| valid_owner(owner) && valid_slug(name))
}

fn valid_owner(owner: &str) -> bool {
    let owner = owner.as_bytes();
    (1..=39).contains(&owner.len())
        && owner.first().is_some_and(u8::is_ascii_alphanumeric)
        && owner.last().is_some_and(u8::is_ascii_alphanumeric)
        && owner
            .iter()
            .all(|c| c.is_ascii_alphanumeric() || *c == b'-')
}

fn valid_slug(name: &str) -> bool {
    (1..=100).contains(&name.len())
        && name
            .bytes()
            .all(|c| c.is_ascii_alphanumeric() || matches!(c, b'.' | b'_' | b'-'))
        && name != "."
        && name != ".."
        && !name.to_ascii_lowercase().ends_with(".git")
}

fn find_git(paths: &[PathBuf]) -> Option<PathBuf> {
    paths
        .iter()
        .map(|directory| directory.join("git"))
        .find(|path| valid_program(path))
}

fn rename_noreplace(parent: &OwnedFd, from: &CString, to: &CString) -> Result<(), &'static str> {
    let fd = parent.as_raw_fd();
    #[cfg(target_os = "linux")]
    let status = unsafe {
        libc::syscall(
            libc::SYS_renameat2,
            fd,
            from.as_ptr(),
            fd,
            to.as_ptr(),
            libc::RENAME_NOREPLACE,
        )
    };
    #[cfg(target_os = "macos")]
    let status =
        unsafe { libc::renameatx_np(fd, from.as_ptr(), fd, to.as_ptr(), libc::RENAME_EXCL) };
    if status < 0 {
        return Err(child_issue(io::Error::last_os_error().raw_os_error()));
    }
    Ok(())
}

fn make_temp(parent: &OwnedFd) -> Result<(String, CString), &'static str> {
    for _ in 0..TEMP_ATTEMPTS {
        let name = format!(
            ".nekyia-clone-{}-{}",
            std::process::id(),
            NEXT_TEMP.fetch_add(1, Ordering::Relaxed)
        );
        let encoded = CString::new(name.as_bytes()).map_err(|_| "failed")?;
        if unsafe { libc::mkdirat(parent.as_raw_fd(), encoded.as_ptr(), 0o700) } == 0 {
            return Ok((name, encoded));
        }
        let error = io::Error::last_os_error();
        if error.raw_os_error() != Some(libc::EEXIST) {
            return Err(child_issue(error.raw_os_error()));
        }
    }
    Err("failed")
}

struct TempClone {
    path: PathBuf,
    armed: bool,
}

impl TempClone {
    fn new(parent: &str, name: &str) -> Self {
        Self {
            path: Path::new(parent).join(name),
            armed: true,
        }
    }
}

impl Drop for TempClone {
    fn drop(&mut self) {
        if self.armed {
            let _ = fs::remove_dir_all(&self.path);
        }
    }
}

fn stop_clone(child: &mut std::process::Child) {
    let group = child.id() as libc::pid_t;
    unsafe {
        libc::kill(-group, libc::SIGKILL);
    }
    let _ = child.kill();
    let _ = child.wait();
}

fn git_clone(
    git: &Path,
    paths: &[PathBuf],
    repository: &str,
    destination: &Path,
    timeout: Duration,
) -> Result<(), &'static str> {
    let url = format!("https://github.com/{repository}.git");
    let mut command = Command::new(git);
    if paths.iter().any(|dir| valid_program(&dir.join("gh"))) {
        let path = std::env::join_paths(paths.iter().filter(|dir| dir.is_absolute()))
            .map_err(|_| "clone")?;
        command
            .env("PATH", path)
            .env("GH_HOST", "github.com")
            .env("GH_PROMPT_DISABLED", "1")
            .env("GH_NO_UPDATE_NOTIFIER", "1")
            .args([
                "-c",
                "credential.https://github.com.helper=!gh auth git-credential",
            ]);
    }
    command
        .arg("-c")
        .arg("protocol.allow=never")
        .arg("-c")
        .arg("protocol.https.allow=always")
        .arg("clone")
        .arg("--no-recurse-submodules")
        .arg("--")
        .arg(url)
        .arg(destination)
        .env("GIT_TERMINAL_PROMPT", "0")
        .env("GCM_INTERACTIVE", "never")
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::null());
    run_project_command(command, timeout, false).map(|_| ())
}

// Keep the GitHub response on the project host. Only the verified slug
// may leave this function, never the raw payload, output or credentials.
fn create_private_repository(
    paths: &[PathBuf],
    slug: &str,
    timeout: Duration,
) -> Result<String, &'static str> {
    let gh = paths
        .iter()
        .map(|dir| dir.join("gh"))
        .find(|path| valid_program(path))
        .ok_or("gh")?;
    let api = || {
        let mut command = Command::new(&gh);
        command
            .args(["api", "--hostname", "github.com"])
            .env("GH_HOST", "github.com")
            .env("GH_PROMPT_DISABLED", "1")
            .env("GH_NO_UPDATE_NOTIFIER", "1")
            .env_remove("GH_REPO")
            .stdin(Stdio::null())
            .stdout(Stdio::piped())
            .stderr(Stdio::null());
        command
    };
    // Check the login only after explicit opt-in. Failures here cannot
    // leave a repository behind and can be retried safely after sign-in.
    let mut login = api();
    login.args(["user", "--jq", ".login"]);
    let owner = run_project_command(login, timeout.min(Duration::from_secs(12)), true)
        .map_err(|_| "github_login")?;
    let owner = std::str::from_utf8(&owner)
        .map_err(|_| "github_login")?
        .trim_end();
    if !valid_owner(owner) {
        return Err("github_login");
    }
    let mut command = api();
    command.args([
        "--method",
        "POST",
        "user/repos",
        "-f",
        &format!("name={slug}"),
        "-F",
        "private=true",
        "-F",
        "auto_init=true",
    ]);
    // The request can succeed even when the response is lost. Never
    // automatically replay a POST or claim an existing project on failure.
    let output = run_project_command(command, timeout.min(Duration::from_secs(35)), true)
        .map_err(|_| "github_unconfirmed")?;
    let response: Value = serde_json::from_slice(&output).map_err(|_| "github_unconfirmed")?;
    let full = response["full_name"]
        .as_str()
        .filter(|s| valid_repository(s))
        .ok_or("github_unconfirmed")?;
    if response["private"] != true
        || !full
            .split_once('/')
            .is_some_and(|(login, name)| login.eq_ignore_ascii_case(owner) && name == slug)
        || response["default_branch"]
            .as_str()
            .is_none_or(str::is_empty)
    {
        return Err("github_unconfirmed");
    }
    Ok(full.into())
}

fn run_project_command(
    mut command: Command,
    timeout: Duration,
    capture: bool,
) -> Result<Vec<u8>, &'static str> {
    let mut child = command.process_group(0).spawn().map_err(|_| "clone")?;
    let (tx, rx) = std::sync::mpsc::sync_channel(1);
    if let Some(pipe) = child.stdout.take() {
        thread::spawn(move || {
            const MAX_RESPONSE: u64 = 256 * 1024;
            let mut bytes = Vec::new();
            if pipe.take(MAX_RESPONSE + 1).read_to_end(&mut bytes).is_ok()
                && bytes.len() <= MAX_RESPONSE as usize
            {
                let _ = tx.send(bytes);
            }
        });
    }
    let started = Instant::now();
    loop {
        match child.try_wait() {
            Ok(Some(status)) if !status.success() => return Err("clone"),
            Ok(Some(_)) if capture => {
                return rx.recv_timeout(Duration::from_secs(1)).map_err(|_| "clone");
            }
            Ok(Some(_)) => return Ok(Vec::new()),
            Ok(None) if started.elapsed() >= timeout => {
                stop_clone(&mut child);
                return Err("timeout");
            }
            Ok(None) => thread::sleep(Duration::from_millis(25)),
            Err(_) => {
                stop_clone(&mut child);
                return Err("clone");
            }
        }
    }
}

fn clone_project_with(
    spec: &Value,
    paths: &[PathBuf],
    shell: Option<&OsStr>,
    timeout: Duration,
) -> io::Result<Value> {
    let (parent, name, path, wanted) = match validate(spec) {
        Ok(parts) => parts,
        Err(problem) => return Ok(issue_reply(problem)),
    };
    // New private repositories require a separate, explicit action. A
    // malformed clone request can never fall back to creating a repository.
    let create = spec["action"] == "create_github_project";
    let Some(source) = spec[if create { "slug" } else { "repository" }].as_str() else {
        return Ok(issue_reply("repository"));
    };
    let valid_source = if create {
        spec.get("repository").is_none() && valid_slug(source)
    } else {
        spec.get("slug").is_none() && valid_repository(source)
    };
    if !valid_source {
        return Ok(issue_reply("repository"));
    }
    let parent_fd = match open_parent(parent) {
        Ok(parent) => parent,
        Err(problem) => return Ok(issue_reply(problem)),
    };
    let name_c = match CString::new(name) {
        Ok(name) => name,
        Err(_) => return Ok(issue_reply("name")),
    };
    if let Err(problem) = ensure_absent(&parent_fd, &name_c) {
        return Ok(issue_reply(problem));
    }
    let available = agents(paths, shell);
    if !available.contains(&wanted) || !available.contains(&"zsh") {
        return Ok(issue_reply("agent"));
    }
    let git = match find_git(paths) {
        Some(git) => git,
        None => return Ok(issue_reply("clone")),
    };
    let (temp_name, temp_c) = match make_temp(&parent_fd) {
        Ok(temp) => temp,
        Err(problem) => return Ok(issue_reply(problem)),
    };
    let mut temp = TempClone::new(parent, &temp_name);
    let created;
    let repository = if create {
        created = match create_private_repository(paths, source, timeout) {
            Ok(repo) => repo,
            Err(problem) => return Ok(issue_reply(problem)),
        };
        &created
    } else {
        source
    };
    let checkout_error = |problem| {
        if create {
            // A retry should clone this specific repository, never issue
            // another creation request after a successful POST.
            json!({"version":1,"issue":"github_created","repository":repository,"reason":problem})
        } else {
            issue_reply(problem)
        }
    };
    if let Err(problem) = git_clone(&git, paths, repository, &temp.path, timeout) {
        return Ok(checkout_error(problem));
    }
    if !fs::symlink_metadata(temp.path.join(".git"))
        .is_ok_and(|meta| meta.is_dir() && !meta.file_type().is_symlink())
    {
        return Ok(checkout_error("clone"));
    }
    if create {
        // Git can succeed against an empty repository while the first
        // commit is pending. Never pass it to a team as a usable base.
        let mut head = Command::new(&git);
        head.current_dir(&temp.path)
            .args(["rev-parse", "--verify", "--quiet", "HEAD^{commit}"])
            .stdin(Stdio::null())
            .stdout(Stdio::null())
            .stderr(Stdio::null());
        if let Err(problem) = run_project_command(head, timeout.min(Duration::from_secs(5)), false)
        {
            return Ok(checkout_error(problem));
        }
    }
    if let Err(problem) = rename_noreplace(&parent_fd, &temp_c, &name_c) {
        return Ok(checkout_error(problem));
    }
    temp.armed = false;
    Ok(json!({"version":1,"path":path,"agents":available}))
}

pub(super) fn clone_project(
    spec: &Value,
    paths: &[PathBuf],
    shell: Option<&OsStr>,
) -> io::Result<Value> {
    clone_project_with(spec, paths, shell, CLONE_TIMEOUT)
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;
    use std::{
        os::unix::fs::{DirBuilderExt, PermissionsExt},
        sync::atomic::{AtomicU32, Ordering},
    };

    static NEXT_TEST: AtomicU32 = AtomicU32::new(0);

    struct Fixture {
        root: PathBuf,
        parent: PathBuf,
        bin: PathBuf,
        shell: PathBuf,
    }

    impl Fixture {
        fn new(label: &str) -> Self {
            let root = std::env::temp_dir().join(format!(
                "nekyia-remote-clone-{}-{}-{label}",
                std::process::id(),
                NEXT_TEST.fetch_add(1, Ordering::Relaxed)
            ));
            fs::DirBuilder::new().mode(0o700).create(&root).unwrap();
            let root = root.canonicalize().unwrap();
            let parent = root.join("parent");
            let bin = root.join("bin");
            fs::create_dir(&parent).unwrap();
            fs::create_dir(&bin).unwrap();
            let shell = root.join("zsh");
            executable(&shell, "#!/bin/sh\nexit 0\n");
            executable(&bin.join("codex"), "#!/bin/sh\nexit 0\n");
            Self {
                root,
                parent,
                bin,
                shell,
            }
        }

        fn git(&self, body: &str) -> PathBuf {
            let git = self.bin.join("git");
            executable(&git, &format!("#!/bin/sh\nset -eu\n{body}\n"));
            git
        }

        fn paths(&self) -> Vec<PathBuf> {
            vec![self.bin.clone()]
        }

        fn spec(&self, name: &str, repository: &str) -> Value {
            json!({
                "parent": self.parent.to_str().unwrap(),
                "name": name,
                "agent": "codex",
                "repository": repository
            })
        }

        fn clone(&self, spec: &Value, timeout: Duration) -> Value {
            clone_project_with(spec, &self.paths(), Some(self.shell.as_os_str()), timeout).unwrap()
        }

        fn temp_entries(&self) -> Vec<PathBuf> {
            fs::read_dir(&self.parent)
                .unwrap()
                .flatten()
                .map(|entry| entry.path())
                .filter(|path| {
                    path.file_name()
                        .and_then(OsStr::to_str)
                        .is_some_and(|name| name.starts_with(".nekyia-clone-"))
                })
                .collect()
        }
    }

    impl Drop for Fixture {
        fn drop(&mut self) {
            let _ = fs::remove_dir_all(&self.root);
        }
    }

    fn executable(path: &Path, body: &str) {
        fs::write(path, body).unwrap();
        fs::set_permissions(path, fs::Permissions::from_mode(0o755)).unwrap();
    }

    #[test]
    fn remote_cursor_ignores_another_cli_and_recovers_after_repair() {
        use std::os::unix::fs::symlink;
        let fixture = Fixture::new("cursor");
        let wrong = fixture.root.join(".grok/downloads/agent-host-x86_64");
        fs::create_dir_all(wrong.parent().unwrap()).unwrap();
        executable(&wrong, "#!/bin/sh\nexit 15\n");
        symlink(&wrong, fixture.bin.join("agent-host")).unwrap();
        symlink("agent-host", fixture.bin.join("cursor-agent")).unwrap();
        symlink(&fixture.shell, fixture.bin.join("agent")).unwrap();
        assert!(!agents(&fixture.paths(), None).contains(&"cursor"));
        assert!(program("cursor", &fixture.paths(), None).is_err());
        let other = fixture.root.join("other");
        fs::create_dir(&other).unwrap();
        let real = other.join("cursor-agent");
        executable(&real, "#!/bin/sh\nexit 0\n");
        let paths = [fixture.bin.clone(), other.clone()];
        assert_eq!(program("cursor", &paths, None).unwrap(), real);
        let alias_dir = fixture.root.join("alias");
        fs::create_dir(&alias_dir).unwrap();
        symlink(&real, alias_dir.join("agent")).unwrap();
        assert_eq!(
            program("cursor", &[fixture.bin.clone(), alias_dir.clone()], None).unwrap(),
            alias_dir.join("agent")
        );
        fs::remove_file(fixture.bin.join("agent-host")).unwrap();
        symlink(&real, fixture.bin.join("agent-host")).unwrap();
        assert_eq!(
            program("cursor", &paths, None).unwrap(),
            fixture.bin.join("cursor-agent")
        );
    }

    #[test]
    fn path_limit_and_error_classification() {
        let parent = format!(
            "/{}/{}",
            vec!["p".repeat(255); 15].join("/"),
            "q".repeat(254)
        );
        assert_eq!(parent.len(), MAX_PATH);
        assert!(check_parent(&parent));
        assert!(child_path(&parent, "x").len() > MAX_PATH);
        let spec = json!({"parent": parent, "name": "x", "agent": "codex"});
        assert_eq!(validate(&spec).unwrap_err(), "name");
        assert_eq!(parent_issue(Some(libc::ELOOP)), "parent");
        assert_eq!(parent_issue(Some(libc::EACCES)), "permission");
        assert_eq!(parent_issue(Some(libc::EIO)), "failed");
        assert_eq!(child_issue(Some(libc::EEXIST)), "exists");
        assert_eq!(child_issue(Some(libc::EPERM)), "permission");
        assert_eq!(child_issue(Some(libc::EIO)), "failed");
    }

    #[test]
    fn clone_project_stages_https_clone_privately_and_never_replaces_existing() {
        let fixture = Fixture::new("staging");
        fixture.git(
            r#"
            [ "$1" = "-c" ] && [ "$3" = "-c" ] && [ "$5" = "clone" ] &&
            [ "$6" = "--no-recurse-submodules" ] && [ "$7" = "--" ] &&
            [ "$8" = "https://github.com/Owner/repo-zero.git" ] || exit 42
            mkdir -p "$9/.git"
            printf '%s\n' "$8" > "$9/.git/origin"
            "#,
        );
        let reply = clone_project(
            &fixture.spec("project", "Owner/repo-zero"),
            &fixture.paths(),
            Some(fixture.shell.as_os_str()),
        )
        .unwrap();
        let expected = fixture.parent.join("project");
        assert_eq!(
            reply,
            json!({
                "version": 1,
                "path": expected.to_str().unwrap(),
                "agents": ["zsh", "codex"]
            })
        );
        assert_eq!(
            fs::read_to_string(expected.join(".git/origin")).unwrap(),
            "https://github.com/Owner/repo-zero.git\n"
        );
        assert_eq!(
            fs::symlink_metadata(&expected).unwrap().mode() & 0o7777,
            0o700
        );
        assert!(fixture.temp_entries().is_empty());

        fs::create_dir(fixture.parent.join("existing")).unwrap();
        fs::write(fixture.parent.join("existing/keep"), b"keep").unwrap();
        let reply = fixture.clone(
            &fixture.spec("existing", "Owner/repo-zero"),
            Duration::from_secs(2),
        );
        assert_eq!(reply, json!({"version": 1, "issue": "exists"}));
        assert_eq!(
            fs::read(fixture.parent.join("existing/keep")).unwrap(),
            b"keep"
        );
        assert!(fixture.temp_entries().is_empty());
    }

    fn private_spec(fixture: &Fixture) -> Value {
        json!({"action":"create_github_project","name":"Project One","slug":"Project-One",
            "parent":fixture.parent, "agent":"codex"})
    }
    fn new_repo_gh(fixture: &Fixture, response: &str) {
        let script = format!(
            r#"#!/bin/sh
            set -eu
            if [ "$*" = "api --hostname github.com user --jq .login" ]; then echo Owner; exit 0; fi
            [ "$*" = "api --hostname github.com --method POST user/repos -f name=Project-One -F private=true -F auto_init=true" ] || exit 10
            [ "$GH_PROMPT_DISABLED" = 1 ] && [ "$GH_HOST" = github.com ] || exit 11
            printf 'one\n' >> '{}'
            {}
        "#,
            fixture.root.join("posts").display(),
            response
        );
        executable(&fixture.bin.join("gh"), &script);
    }
    const CREATED: &str = r#"printf '%s' '{"full_name":"Owner/Project-One","private":true,"default_branch":"trunk","unrelated":"not for the client"}'"#;

    #[test]
    fn explicit_private_creation_checks_the_folder_before_the_only_post() {
        let fixture = Fixture::new("create-private");
        new_repo_gh(&fixture, CREATED);
        fixture.git(
            r#"
            if [ "$*" = "rev-parse --verify --quiet HEAD^{commit}" ]; then [ -d .git ]; exit; fi
            [ "$2" = "credential.https://github.com.helper=!gh auth git-credential" ] || exit 42
            shift 2
            [ "$8" = "https://github.com/Owner/Project-One.git" ] || exit 43
            /bin/mkdir -p "$9/.git"
        "#,
        );
        let available = info(
            fixture.root.to_str(),
            &fixture.paths(),
            Some(fixture.shell.as_os_str()),
        )
        .unwrap();
        assert_eq!(available["canCreatePrivate"], true);
        let spec = private_spec(&fixture);
        let mut mixed = spec.clone();
        mixed["repository"] = json!("owner/existing");
        assert_eq!(
            fixture.clone(&mixed, Duration::from_secs(2))["issue"],
            "repository"
        );
        let mut injection = spec.clone();
        injection["action"] = json!("clone_project");
        assert_eq!(
            fixture.clone(&injection, Duration::from_secs(2))["issue"],
            "repository"
        );
        for slug in [
            "",
            "../x",
            "owner/name",
            "bad\nname",
            "bad.git",
            "bad.GIT",
            "bad name",
        ] {
            let mut invalid = spec.clone();
            invalid["slug"] = json!(slug);
            assert_eq!(
                fixture.clone(&invalid, Duration::from_secs(2))["issue"],
                "repository"
            );
        }
        assert!(!fixture.root.join("posts").exists());
        let reply = fixture.clone(&spec, Duration::from_secs(3));
        assert_eq!(
            reply["path"],
            fixture.parent.join("Project One").to_str().unwrap(),
            "{reply}"
        );
        assert!(!reply.to_string().contains("not for the client"));
        assert!(fixture.parent.join("Project One/.git").is_dir());
        assert_eq!(
            fixture.clone(&spec, Duration::from_secs(3))["issue"],
            "exists"
        );
        assert_eq!(
            fs::read_to_string(fixture.root.join("posts")).unwrap(),
            "one\n"
        );
    }

    #[test]
    fn private_creation_never_replays_ambiguous_writes_or_reuses_a_public_repo() {
        let fixture = Fixture::new("unconfirmed");
        let spec = private_spec(&fixture);
        fixture.git("exit 1");
        assert_eq!(fixture.clone(&spec, Duration::from_secs(2))["issue"], "gh");
        executable(&fixture.bin.join("gh"), "#!/bin/sh\nexit 1\n");
        assert_eq!(
            fixture.clone(&spec, Duration::from_secs(2))["issue"],
            "github_login"
        );
        assert!(!fixture.root.join("posts").exists());
        for response in [
            r#"exit 1"#,
            r#"printf '%s' '{"full_name":"Other/Project-One","private":true,"default_branch":"main"}'"#,
            r#"printf '%s' '{"full_name":"Owner/Project-One","private":false,"default_branch":"main"}'"#,
            r#"printf '%s' '{"full_name":"Owner/Other","private":true,"default_branch":"main"}'"#,
            r#"printf '%s' '{"full_name":"Owner/Project-One","private":true}'"#,
            r#"printf '%s' 'broken payload'"#,
            "exec /bin/sleep 2",
        ] {
            new_repo_gh(&fixture, response);
            let reply = fixture.clone(&spec, Duration::from_millis(400));
            assert_eq!(reply, issue_reply("github_unconfirmed"));
            assert_eq!(
                fs::read_to_string(fixture.root.join("posts")).unwrap(),
                "one\n"
            );
            fs::remove_file(fixture.root.join("posts")).unwrap();
            assert!(fixture.temp_entries().is_empty());
            assert!(!fixture.parent.join("Project One").exists());
        }
        new_repo_gh(&fixture, CREATED);
        let reply = fixture.clone(&spec, Duration::from_secs(2));
        assert_eq!(reply["issue"], "github_created");
        assert_eq!(reply["repository"], "Owner/Project-One");
        assert!(!reply.to_string().contains("unrelated"));
        assert!(fixture.temp_entries().is_empty());
        assert_eq!(
            fs::read_to_string(fixture.root.join("posts")).unwrap(),
            "one\n"
        );
    }

    #[test]
    fn clone_project_reuses_the_remote_gh_sign_in_only_for_github() {
        let fixture = Fixture::new("private");
        executable(&fixture.bin.join("gh"), "#!/bin/sh\nexit 0\n");
        fixture.git(
            r#"
            [ "$1" = "-c" ] && [ "$2" = "credential.https://github.com.helper=!gh auth git-credential" ] || exit 42
            [ "$GH_HOST" = "github.com" ] && [ "$GH_PROMPT_DISABLED" = "1" ] && [ "$GIT_TERMINAL_PROMPT" = "0" ] || exit 43
            command -v gh > /dev/null || exit 44
            shift 2
            [ "$8" = "https://github.com/Owner/private.git" ] || exit 45
            /bin/mkdir -p "$9/.git"
            "#,
        );
        let result = fixture.clone(
            &fixture.spec("client", "Owner/private"),
            Duration::from_secs(3),
        );
        assert_eq!(
            result["path"],
            fixture.parent.join("client").to_str().unwrap(),
            "{result}"
        );
    }

    #[test]
    fn clone_project_rejects_noncanonical_repositories_before_cloning() {
        let fixture = Fixture::new("repository");
        fixture.git("exit 99");
        let long_owner = format!("{}/repo", "a".repeat(40));
        let long_name = format!("Owner/{}", "a".repeat(101));
        for repository in [
            "",
            "Owner",
            "Owner/repo/extra",
            "Owner/repo.git",
            "../repo",
            "Owner/..",
            "Owner/.",
            "-wner/repo",
            "Owner-/repo",
            "own_er/repo",
            "Owner/re po",
            "Owner/re?po",
            "https://github.com/Owner/repo",
            "/repo",
            "Owner/",
            long_owner.as_str(),
            long_name.as_str(),
        ] {
            let reply = fixture.clone(&fixture.spec("project", repository), Duration::from_secs(2));
            assert_eq!(
                reply,
                json!({"version": 1, "issue": "repository"}),
                "repository={repository:?}"
            );
        }
        assert!(!fixture.parent.join("project").exists());
        assert!(fixture.temp_entries().is_empty());
    }

    #[test]
    fn clone_project_cleans_up_after_failure_and_timeout() {
        let failed = Fixture::new("failed");
        failed.git(r#"mkdir -p "$9"; printf partial > "$9/partial"; exit 37"#);
        let reply = failed.clone(
            &failed.spec("project", "Owner/repo"),
            Duration::from_secs(2),
        );
        assert_eq!(reply, json!({"version": 1, "issue": "clone"}));
        assert!(!failed.parent.join("project").exists());
        assert!(failed.temp_entries().is_empty());

        let timed_out = Fixture::new("timeout");
        timed_out.git(r#"mkdir -p "$9"; printf partial > "$9/partial"; exec sleep 5"#);
        let reply = timed_out.clone(
            &timed_out.spec("project", "Owner/repo"),
            Duration::from_millis(50),
        );
        assert_eq!(reply, json!({"version": 1, "issue": "timeout"}));
        assert!(!timed_out.parent.join("project").exists());
        assert!(timed_out.temp_entries().is_empty());
    }
}
