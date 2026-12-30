//! Linux side of the explicitly selected SSH project. OpenSSH owns the
//! encrypted byte channel. The existing per-terminal holder owns the PTY.
//! A bounded request selects an installed CLI, never a supplied command.
mod folders;
mod projects;

use super::{check, same_user};
use serde_json::{Value, json};
use std::{
    env,
    fs::{self, DirBuilder, File, OpenOptions},
    io::{self, Read, Write},
    net::Shutdown,
    os::{
        fd::{AsRawFd, FromRawFd, OwnedFd},
        unix::{
            fs::{DirBuilderExt, FileTypeExt, MetadataExt, OpenOptionsExt},
            net::{UnixListener, UnixStream},
            process::CommandExt,
        },
    },
    path::{Path, PathBuf},
    process::{Command, Stdio},
    time::Duration,
};

const LIMIT: u64 = 256 * 1024 * 1024;
fn invalid() -> io::Error {
    io::ErrorKind::InvalidInput.into()
}
fn required<'a>(spec: &'a Value, key: &str) -> io::Result<&'a str> {
    spec[key]
        .as_str()
        .filter(|s| !s.is_empty() && !s.chars().any(char::is_control))
        .ok_or_else(invalid)
}
fn uuid(key: &str) -> bool {
    key.len() == 36
        && key.bytes().enumerate().all(|(i, c)| {
            if [8, 13, 18, 23].contains(&i) {
                c == b'-'
            } else {
                c.is_ascii_hexdigit()
            }
        })
}
fn directory(path: &Path) -> io::Result<()> {
    if let Err(e) = DirBuilder::new().mode(0o700).create(path)
        && e.kind() != io::ErrorKind::AlreadyExists
    {
        return Err(e);
    }
    let m = fs::symlink_metadata(path)?;
    if !m.is_dir() || m.uid() != unsafe { libc::geteuid() } || m.mode() & 0o777 != 0o700 {
        return Err(io::ErrorKind::PermissionDenied.into());
    }
    Ok(())
}
fn state() -> io::Result<PathBuf> {
    let home = PathBuf::from(env::var_os("HOME").ok_or_else(invalid)?);
    if !home.is_absolute() {
        return Err(invalid());
    }
    let base = home.join(".nekyia-preview");
    directory(&base)?;
    let private = base.join("v1");
    directory(&private)?;
    Ok(private)
}
fn paths() -> Vec<PathBuf> {
    let mut list = vec![];
    if let Some(home) = env::var_os("HOME") {
        for dir in [
            ".local/bin",
            ".cargo/bin",
            ".bun/bin",
            ".opencode/bin",
            ".agentastic/bin",
            ".antigravity/bin",
            ".npm-global/bin",
        ] {
            list.push(Path::new(&home).join(dir));
        }
        let nvm = Path::new(&home).join(".nvm/versions/node");
        let mut bins: Vec<_> = fs::read_dir(nvm)
            .into_iter()
            .flatten()
            .flatten()
            .map(|e| e.path().join("bin"))
            .collect();
        bins.sort();
        list.extend(bins.into_iter().rev());
    }
    if let Some(path) = env::var_os("PATH") {
        list.extend(env::split_paths(&path));
    }
    list.extend([
        PathBuf::from("/usr/local/bin"),
        PathBuf::from("/usr/bin"),
        PathBuf::from("/bin"),
    ]);
    list.retain(|p| p.is_absolute() && p.is_dir());
    list
}
fn program(kind: &str, paths: &[PathBuf]) -> io::Result<PathBuf> {
    projects::program(kind, paths, env::var_os("SHELL").as_deref())
}
fn cwd(spec: &Value) -> io::Result<PathBuf> {
    let path = Path::new(required(spec, "path")?);
    if !path.is_absolute() {
        return Err(invalid());
    }
    let dir = path.canonicalize()?;
    fs::read_dir(&dir)?;
    Ok(dir)
}
fn team_dir(spec: &Value, base: &Path) -> io::Result<PathBuf> {
    let project = required(spec, "project")?;
    if !uuid(project) {
        return Err(invalid());
    }
    let result = base.join(format!("team-{project}"));
    directory(&result)?;
    Ok(result)
}
// Both launch and a live roster update resolve executable paths on Linux.
// Only the selected CLI, never the Mac's argv or PATH, crosses SSH.
fn team_config(spec: &Value, base: &Path, dir: &Path, paths: &[PathBuf]) -> io::Result<Value> {
    let kind = required(spec, "agent")?;
    let id = required(spec, "id")?.to_ascii_lowercase();
    if !uuid(&id)
        || !nekyia_session::harness::can_lead(
            kind,
            spec["mode"]
                .as_str()
                .unwrap_or(if spec.get("profiles").is_some() {
                    "coordinate"
                } else {
                    "develop"
                }),
        )
    {
        return Err(invalid());
    }
    let mut config = json!({"state":team_dir(spec,base)?,"root":dir,"leader":id});
    nekyia_session::access::Access::read(spec).map_err(|_| invalid())?;
    if let Some(access) = spec.get("agentAccess") {
        config["agentAccess"] = access.clone();
    }
    if spec["live"] == 1 {
        config["live"] = json!(1);
        config["harness"] = json!(kind);
        if spec["prism"] == true {
            config["prism"] = json!(true);
        }
    }
    if !spec["profiles"].is_array() {
        if spec["live"] != 1 || spec.get("profiles").is_some() {
            return Err(invalid());
        }
        config["standby"] = json!(true);
        config["profiles"] = json!({});
        config["roster"] = json!({"lead":{},"slots":[]});
        config["isolated"] = json!(false);
        config["mode"] = json!("develop");
        return Ok(config);
    }
    let mut enabled = json!({});
    for k in spec["profiles"].as_array().unwrap() {
        let k = k
            .as_str()
            .filter(|k| {
                *k != "zsh" && nekyia_session::harness::remote_kinds().any(|remote| remote == *k)
            })
            .ok_or_else(invalid)?;
        enabled[k] = json!(program(k, paths)?);
    }
    if enabled.as_object().unwrap().is_empty() {
        return Err(invalid());
    }
    config["profiles"] = enabled;
    config["mode"] = match spec.get("mode") {
        None => json!("coordinate"),
        Some(v) if v == "coordinate" || v == "develop" => v.clone(),
        _ => return Err(invalid()),
    };
    config["isolated"] = json!(spec["isolated"] == true);
    if spec["github"] == true {
        if config["isolated"] != true {
            return Err(invalid());
        }
        config["github"] = json!(true);
    }
    if let Some(roster) = spec.get("roster") {
        config["roster"] = roster.clone();
    }
    Ok(config)
}

fn update_team(spec: &Value, base: &Path) -> io::Result<()> {
    if spec["live"] != 1 {
        return Err(invalid());
    }
    let config = team_config(spec, base, &cwd(spec)?, &paths())?;
    let path = base.join(format!("s-{}", required(spec, "id")?));
    if !path.try_exists()? {
        return reply(json!({"status":"closed"}));
    }
    let out = Command::new(env::current_exe()?.with_file_name("nekyia-team"))
        .arg("update")
        .arg(config.to_string())
        .stdin(Stdio::null())
        .output()?;
    if !out.status.success() {
        return Err(invalid());
    }
    let status = std::str::from_utf8(&out.stdout)
        .map_err(|_| invalid())?
        .trim();
    reply(json!({"status":status}))
}

// Resolve every CLI on this host. No executable path or environment from
// the desktop is trusted in the remote launch specification.
fn desktop_command(spec: &Value, state: &Path, root: &Path) -> io::Result<Value> {
    let mut cmd = Command::new(env::current_exe()?.with_file_name("nekyia-team"));
    let mut profiles = json!({});
    if spec["request"]["op"] == "team_readiness" {
        cmd.env("PATH", env::join_paths(paths()).map_err(|_| invalid())?);
    }
    if spec["request"]["op"] == "swarm_start" {
        let dirs = paths();
        for kind in nekyia_session::harness::remote_kinds().filter(|k| *k != "zsh") {
            if let Ok(bin) = program(kind, &dirs) {
                profiles[kind] = json!(bin);
            }
        }
        cmd.env("PATH", env::join_paths(dirs).map_err(|_| invalid())?);
        if let Some(guide) = spec.get("guide") {
            let text = guide
                .as_str()
                .filter(|s| nekyia_session::library::valid_guide(s))
                .ok_or_else(invalid)?;
            cmd.env("NEKYIA_AGENT_GUIDE", text);
        }
    }
    let payload = json!({"request":spec["request"],"state":state,"root":root,
        "profiles":profiles,"agentAccess":spec["agentAccess"]});
    let mut child = cmd
        .arg("desktop")
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::null())
        .spawn()?;
    writeln!(child.stdin.take().ok_or_else(invalid)?, "{payload}")?;
    let out = child.wait_with_output()?;
    if !out.status.success() || out.stdout.len() > 1024 * 1024 {
        return Err(invalid());
    }
    let mut response: Value = serde_json::from_slice(&out.stdout)?;
    if spec["request"]["op"] == "bridge_status" && response.is_object() {
        let id = required(&spec["request"], "leader")?.to_ascii_lowercase();
        if !uuid(&id) {
            return Err(invalid());
        }
        response["claudeResume"] = json!(claude_history(
            root,
            state.parent().ok_or_else(invalid)?,
            &id
        ));
    }
    Ok(response)
}

fn claude_history(dir: &Path, base: &Path, id: &str) -> bool {
    let slug: String = dir
        .to_string_lossy()
        .chars()
        .map(|c| if c.is_ascii_alphanumeric() { c } else { '-' })
        .collect();
    env::var_os("CLAUDE_CONFIG_DIR")
        .map(PathBuf::from)
        .unwrap_or_else(|| base.parent().unwrap().parent().unwrap().join(".claude"))
        .join("projects")
        .join(slug)
        .join(format!("{id}.jsonl"))
        .is_file()
}

fn launch(spec: &Value, base: &Path, server: UnixListener) -> io::Result<()> {
    let dir = cwd(spec)?;
    let paths = paths();
    let kind = required(spec, "agent")?;
    let id = required(spec, "id")?.to_ascii_lowercase();
    let cli = program(kind, &paths)?;
    let binary = env::current_exe()?;
    let mut cmd = Command::new(&binary);
    if kind != "zsh"
        && let Some(guide) = spec.get("guide")
    {
        let text = guide.as_str().ok_or_else(invalid)?;
        if !nekyia_session::library::valid_guide(text) {
            return Err(invalid());
        }
        cmd.env("NEKYIA_AGENT_GUIDE", text);
    }
    if kind != "zsh" && spec.get("project").is_some() {
        cmd.env("NEKYIA_PROJECT_HOST", binary.with_file_name("nekyia-team"))
            .env(
                "NEKYIA_NOTE_ACCESS",
                if matches!(spec["agentAccess"].as_str(), Some("workspace" | "full"))
                    && spec["mode"] != "coordinate"
                {
                    "write"
                } else {
                    "read"
                },
            )
            .env("NEKYIA_ROOT", &dir)
            .env("NEKYIA_STATE", team_dir(spec, base)?)
            .env("NEKYIA_ACTOR", &id);
    }
    let lead = spec["profiles"].is_array() || spec["live"] == 1;
    if lead {
        let config = team_config(spec, base, &dir, &paths)?;
        cmd.arg(binary.with_file_name("nekyia-team"))
            .arg("lead")
            .arg(config.to_string())
            .arg(kind);
    }
    cmd.arg(cli);
    if !lead {
        if kind != "zsh" {
            nekyia_session::access::Access::read(spec)
                .and_then(|a| a.apply(&mut cmd, kind))
                .map_err(|_| invalid())?;
        }
        nekyia_session::library::apply(&mut cmd, kind, &dir)?;
    }
    match kind {
        "zsh" => {
            cmd.arg("-i");
        }
        "codex" => {
            if let Some(marker) = spec["thread"].as_str() {
                cmd.arg("resume");
                // Never guess which history matches a truncated title.
                if uuid(marker) {
                    cmd.arg(marker);
                }
            }
            cmd.args(["-c", "tui.terminal_title=[\"session-id\"]"]);
        }
        "pi" => {
            cmd.args(["--session-id", &id]);
        }
        "opencode" => {
            cmd.args(["--session", &format!("ses_{}", &id.replace('-', "")[..26])]);
        }
        "claude" => {
            cmd.args([
                if claude_history(&dir, base, &id) {
                    "--resume"
                } else {
                    "--session-id"
                },
                &id,
            ]);
        }
        "agentastic" if !lead => {
            cmd.args([
                "--no-daemon",
                "--model",
                nekyia_session::access::PARTICLE,
                "-c",
                "model_reasoning_effort=\"max\"",
            ]);
        }
        "cursor" | "agy" | "devin" | "agentastic" => {}
        _ => return Err(invalid()),
    }
    let fd: OwnedFd = server.into();
    cmd.stdin(Stdio::from(fd))
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .current_dir(dir)
        .env("TERM", "xterm-256color")
        .env("COLORTERM", "truecolor")
        .env("TERM_PROGRAM", "NEKYIA")
        .env("PATH", env::join_paths(paths).map_err(|_| invalid())?);
    unsafe {
        cmd.pre_exec(|| {
            check(libc::setsid())?;
            libc::umask(0o022);
            Ok(())
        });
    }
    cmd.spawn()?;
    Ok(())
}
fn connect(spec: &Value, base: &Path, create: bool) -> io::Result<Option<(UnixStream, bool)>> {
    let id = required(spec, "id")?;
    if !uuid(id) {
        return Err(invalid());
    }
    let path = base.join(format!("s-{id}"));
    let lock = OpenOptions::new()
        .read(true)
        .write(true)
        .create(true)
        .truncate(false)
        .mode(0o600)
        .custom_flags(libc::O_NOFOLLOW)
        .open(base.join("bind.lock"))?;
    check(unsafe { libc::flock(lock.as_raw_fd(), libc::LOCK_EX) })?;
    if let Ok(m) = fs::symlink_metadata(&path) {
        if m.uid() != unsafe { libc::geteuid() }
            || !m.file_type().is_socket()
            || m.mode() & 0o077 != 0
        {
            return Err(io::ErrorKind::PermissionDenied.into());
        }
        match UnixStream::connect(&path) {
            Ok(sock) if same_user(&sock) => return Ok(Some((sock, true))),
            Ok(_) => return Err(io::ErrorKind::PermissionDenied.into()),
            Err(e) if e.kind() == io::ErrorKind::ConnectionRefused => {
                fs::remove_file(&path)?;
            }
            Err(e) => return Err(e),
        }
    }
    if !create {
        return Ok(None);
    }
    let server = UnixListener::bind(&path)?;
    let result =
        UnixStream::connect(&path).and_then(|local| launch(spec, base, server).map(|_| local));
    if result.is_err() {
        let _ = fs::remove_file(&path);
    }
    Ok(Some((result?, false)))
}

fn reply(msg: Value) -> io::Result<()> {
    let mut stdout = io::stdout().lock();
    writeln!(stdout, "NKY1 {msg}")?;
    stdout.flush()
}

// Keep short interactive writes visible. Linux splice can hold the SSH
// output pipe while waiting for the next read from the holder.
fn relay_bytes(mut from: impl Read, mut to: impl Write) -> io::Result<()> {
    let mut bytes = [0_u8; 32768];
    loop {
        match from.read(&mut bytes) {
            Ok(0) => return Ok(()),
            Ok(n) => to.write_all(&bytes[..n])?,
            Err(e) if e.kind() == io::ErrorKind::Interrupted => continue,
            Err(e) => return Err(e),
        }
    }
}

fn session(spec: &Value, base: &Path, mut input: File) -> io::Result<()> {
    // The first attach must fit the local holder timeout even on a slow
    // link. Carry dimensions with the open request and attach on the host.
    let mut hello = [0u8; 9];
    input.read_exact(&mut hello)?;
    if hello[0] != b'A' {
        return Err(invalid());
    }
    let (mut sock, attached) =
        connect(spec, base, spec["action"] == "open")?.ok_or_else(invalid)?;
    sock.write_all(&hello)?;
    reply(json!({"attached":attached}))?;
    let mut to_pty = sock.try_clone()?;
    std::thread::spawn(move || {
        let _ = relay_bytes(input, &mut to_pty);
        let _ = to_pty.shutdown(Shutdown::Both);
    });
    let _ = relay_bytes(sock, unsafe { File::from_raw_fd(1) });
    Ok(())
}

fn upload(spec: &Value, base: &Path, mut input: File) -> io::Result<()> {
    let name = required(spec, "name")?;
    let count = spec["count"]
        .as_u64()
        .filter(|n| *n <= LIMIT)
        .ok_or_else(invalid)?;
    if name.len() > 150
        || name.starts_with('.')
        || !name
            .chars()
            .all(|c| c.is_alphanumeric() || "_-.".contains(c))
    {
        return Err(invalid());
    }
    let folder = base.join("inbox");
    directory(&folder)?;
    let dst = folder.join(name);
    let mut out = OpenOptions::new()
        .write(true)
        .create_new(true)
        .mode(0o600)
        .open(&dst)?;
    if !matches!(io::copy(&mut Read::by_ref(&mut input).take(count),&mut out),Ok(n) if n==count) {
        let _ = fs::remove_file(dst);
        return Err(io::ErrorKind::UnexpectedEof.into());
    }
    reply(json!({"file":dst,"count":count}))
}

fn download(spec: &Value) -> io::Result<()> {
    let src = PathBuf::from(required(spec, "path")?);
    let ext = src
        .extension()
        .and_then(|s| s.to_str())
        .unwrap_or("")
        .to_ascii_lowercase();
    if !matches!(
        ext.as_str(),
        "png" | "jpeg" | "jpg" | "webp" | "gif" | "avif" | "heic"
    ) || !src.starts_with("/mnt/data")
        || src.canonicalize()? != src
    {
        return Err(invalid());
    }
    let mut file = OpenOptions::new()
        .read(true)
        .custom_flags(libc::O_NOFOLLOW | libc::O_NONBLOCK)
        .open(&src)?;
    let meta = file.metadata()?;
    if !meta.is_file() || meta.len() == 0 || meta.len() > LIMIT {
        return Err(invalid());
    }
    reply(json!({"count":meta.len()}))?;
    let _ = io::copy(
        &mut Read::by_ref(&mut file).take(meta.len()),
        &mut io::stdout().lock(),
    );
    Ok(())
}

fn job_id(s: &str) -> bool {
    s.len() == 24 && s.bytes().all(|c| c.is_ascii_hexdigit())
}

fn job_rows(dir: &Path, usage: bool) -> io::Result<Vec<u8>> {
    let mut files: Vec<_> = fs::read_dir(dir)?
        .flatten()
        .filter_map(|f| {
            let name = f.file_name().into_string().ok()?;
            let id = name.strip_suffix(".json")?;
            if !job_id(id) || !f.file_type().ok()?.is_file() {
                return None;
            }
            Some((
                dir.join(format!(".live-{id}")).exists(),
                f.metadata().ok()?.modified().ok()?,
                id.to_owned(),
                f.path(),
            ))
        })
        .collect();
    files.sort_unstable_by(|a, b| b.cmp(a));
    let mut list = Vec::new();
    let mut size = 2;
    for (_, _, id, file) in files.into_iter().take(if usage { 2000 } else { 40 }) {
        let Ok(f) = OpenOptions::new()
            .read(true)
            .custom_flags(libc::O_NOFOLLOW | libc::O_NONBLOCK)
            .open(file)
        else {
            continue;
        };
        if let Ok(mut v) = serde_json::from_reader::<_, Value>(f.take(262144))
            && v["id"] == id
        {
            if !usage {
                nekyia_session::team_space::annotate_github(dir, &mut v);
            } else {
                v.as_object_mut().ok_or_else(invalid)?.retain(|k, _| {
                    matches!(
                        k.as_str(),
                        "id" | "profile"
                            | "started"
                            | "finished"
                            | "status"
                            | "leader"
                            | "thread"
                            | "model"
                            | "requestedModel"
                            | "usage"
                            | "costUSD"
                            | "samples"
                            | "interactive"
                    )
                });
                size += serde_json::to_vec(&v)?.len() + 1;
                if size > 8 * 1024 * 1024 {
                    break;
                }
            }
            list.push(v);
        }
    }
    let data = serde_json::to_vec(&list)?;
    if data.len() > 8 * 1024 * 1024 {
        return Err(invalid());
    }
    Ok(data)
}
fn answer_token(dir: &Path, leader: &str) -> Option<String> {
    let file = OpenOptions::new()
        .read(true)
        .custom_flags(libc::O_NOFOLLOW | libc::O_NONBLOCK)
        .open(dir.join(format!(".reply-{}", leader.to_ascii_lowercase())))
        .ok()?;
    let meta = file.metadata().ok()?;
    if !meta.is_file()
        || meta.mode() & 0o077 != 0
        || meta.nlink() != 1
        || meta.uid() != unsafe { libc::geteuid() }
    {
        return None;
    }
    let mut token = String::new();
    file.take(25).read_to_string(&mut token).ok()?;
    job_id(&token).then_some(token)
}

fn publish(dir: &Path, leader: Option<&str>) -> io::Result<()> {
    let mut data = job_rows(dir, false)?;
    // Only opted-in clients receive the envelope. Existing clients read an array.
    if let Some(id) = leader {
        let mut frame = br#"{"jobs":"#.to_vec();
        frame.append(&mut data);
        frame.extend_from_slice(br#","answer":"#);
        serde_json::to_writer(&mut frame, &answer_token(dir, id))?;
        frame.push(b'}');
        data = frame;
    }
    let mut out = io::stdout().lock();
    out.write_all(&(data.len() as u32).to_be_bytes())?;
    out.write_all(&data)?;
    out.flush()
}
fn watch(dir: &Path, spec: &Value) -> io::Result<()> {
    let leader = spec["replyFor"].as_str().filter(|id| uuid(id));
    use std::os::unix::ffi::OsStrExt;
    let path = std::ffi::CString::new(dir.as_os_str().as_bytes()).map_err(|_| invalid())?;
    let fd = unsafe { libc::inotify_init1(libc::IN_CLOEXEC) };
    check(fd)?;
    let mut changes = unsafe { File::from_raw_fd(fd) };
    check(unsafe {
        libc::inotify_add_watch(fd, path.as_ptr(), libc::IN_MOVED_TO | libc::IN_DELETE_SELF)
    })?;
    reply(json!({"watch":true}))?;
    loop {
        publish(dir, leader)?;
        let mut interest = [super::fd(0, libc::POLLIN), super::fd(fd, libc::POLLIN)];
        check(unsafe { libc::poll(interest.as_mut_ptr(), 2, -1) })?;
        if interest[0].revents != 0 {
            return Ok(());
        }
        std::thread::sleep(Duration::from_millis(80));
        if changes.read(&mut [0u8; 8192])? == 0 {
            return Ok(());
        }
    }
}

pub fn bridge() -> io::Result<()> {
    unsafe {
        libc::umask(0o077);
    }
    let mut input = unsafe { File::from_raw_fd(0) };
    let mut size = [0u8; 4];
    input.read_exact(&mut size)?;
    let n = u32::from_be_bytes(size);
    if n as usize > crate::skill::MAX_MANIFEST {
        return Err(invalid());
    }
    let mut data = vec![0u8; n as usize];
    input.read_exact(&mut data)?;
    let spec: Value = serde_json::from_slice(&data).map_err(|_| invalid())?;
    if spec["version"] != 1
        || (n > 32768 && spec["action"] != "library" && spec["action"] != "project_channel")
    {
        return Err(invalid());
    }
    let action = required(&spec, "action")?;
    // Browsing must not create session state, even on the first request.
    if action == "folders" {
        let data = folders::list(&spec, env::var("HOME").ok().as_deref())?;
        reply(json!({"version":1,"bytes":data.len()}))?;
        return io::stdout().write_all(&data);
    }
    // Project discovery, creation, and cloning also must not create session state.
    if matches!(
        action,
        "project_info" | "create_project" | "clone_project" | "create_github_project"
    ) {
        let search = paths();
        let shell = env::var_os("SHELL");
        let answer = match action {
            "project_info" => {
                let home = env::var("HOME").ok();
                projects::info(home.as_deref(), &search, shell.as_deref())?
            }
            "create_project" => projects::create(&spec, &search, shell.as_deref())?,
            _ => projects::clone_project(&spec, &search, shell.as_deref())?,
        };
        return reply(answer);
    }
    let base = state()?;
    match action {
        "project_channel" => {
            let state = team_dir(&spec, &base)?;
            let dir = cwd(&spec)?;
            let response = if spec["request"]["op"].as_str().is_some_and(|s| {
                s.starts_with("swarm_") || matches!(s, "bridge_status" | "team_readiness")
            }) {
                desktop_command(&spec, &state, &dir)?
            } else {
                nekyia_session::team_space::desktop_at(&state, &dir, &spec["request"])
                    .unwrap_or_else(|msg| json!({"error":msg}))
            };
            let data = serde_json::to_vec(&response)?;
            reply(json!({"bytes":data.len()}))?;
            io::stdout().write_all(&data)
        }
        "probe" => {
            let search = paths();
            let choices = projects::agents(&search, env::var_os("SHELL").as_deref());
            reply(json!({"version":1,"path":cwd(&spec)?,"agents":choices}))
        }
        "update_team" => update_team(&spec, &base),
        "watch" => watch(&team_dir(&spec, &base)?, &spec),
        "usage" => {
            let data = job_rows(&team_dir(&spec, &base)?, true)?;
            reply(json!({"bytes":data.len()}))?;
            io::stdout().write_all(&data)
        }
        "cancel" => {
            let id = required(&spec, "job")?;
            if !job_id(id) {
                return Err(invalid());
            }
            let dir = team_dir(&spec, &base)?;
            let file = OpenOptions::new()
                .read(true)
                .custom_flags(libc::O_NOFOLLOW | libc::O_NONBLOCK)
                .open(dir.join(format!("{id}.json")))?;
            let row: Value = serde_json::from_reader(file.take(262144))?;
            if (row["status"] == "running" || row["status"] == "idle") && row["id"] == id {
                OpenOptions::new()
                    .write(true)
                    .create_new(true)
                    .mode(0o600)
                    .open(dir.join(format!("{id}.cancel")))?;
            }
            reply(json!({"cancelled":true}))
        }
        "open" | "attach" => session(&spec, &base, input),
        "stop" | "handoff" => {
            if spec["action"] == "handoff" {
                let id = required(&spec, "id")?;
                if !uuid(id) {
                    return Err(invalid());
                }
                let status = Command::new(env::current_exe()?.with_file_name("nekyia-team"))
                    .arg("handoff")
                    .arg(team_dir(&spec, &base)?)
                    .arg(id)
                    .stdin(Stdio::null())
                    .stdout(Stdio::null())
                    .stderr(Stdio::null())
                    .status()?;
                if !status.success() {
                    return reply(json!({"busy":true}));
                }
            }
            if let Some((mut socket, _)) = connect(&spec, &base, false)? {
                socket.set_read_timeout(Some(Duration::from_secs(3)))?;
                socket.write_all(b"X")?;
                io::copy(&mut socket, &mut io::sink())?;
                let path = base.join(format!("s-{}", required(&spec, "id")?));
                for _ in 0..60 {
                    if !path.exists() {
                        break;
                    }
                    std::thread::sleep(Duration::from_millis(50));
                }
                if path.exists() {
                    return Err(io::ErrorKind::TimedOut.into());
                }
            }
            reply(json!({"stopped":true}))
        }
        "library" => {
            let data = serde_json::to_vec(&nekyia_session::library::response(&spec, input))?;
            reply(json!({"bytes":data.len()}))?;
            io::stdout().write_all(&data)
        }
        "skill" => match super::skill::install(&spec, input) {
            Ok(()) => reply(json!({"installed":true})),
            Err(e) if e.kind() == io::ErrorKind::AlreadyExists => reply(json!({"exists":true})),
            Err(e) => Err(e),
        },
        "upload" => upload(&spec, &base, input),
        "download" => download(&spec),
        _ => Err(invalid()),
    }
}
