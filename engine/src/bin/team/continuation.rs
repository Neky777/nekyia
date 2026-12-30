//! Opt-in continuation reuses the checkout, never the prior terminal or job ID.
use super::*;
use nekyia_session::team_space;
use std::os::unix::fs::MetadataExt;

const INVALID: &str = "missing or unsafe managed worktree";
const MISMATCH: &str = "worktree repository or branch changed";
const CONFLICT: &str = "worktree is active or has conflicting assignments";

fn directory(path: &Path) -> Result<()> {
    if !path.is_absolute() || !path.is_dir() || path.canonicalize().ok().as_deref() != Some(path) {
        return Err(INVALID);
    }
    Ok(())
}

fn workspace(row: &Value) -> Result<&str> {
    let key = row["workspace"]
        .as_str()
        .filter(|s| safe_id(s))
        .ok_or(INVALID)?;
    if row["isolated"] == true {
        if row["branch"] != format!("nekyia/{key}") {
            return Err(MISMATCH);
        }
    } else if row["isolated"] != false || !row["branch"].is_null() || row["id"] != key {
        return Err(INVALID);
    }
    Ok(key)
}

impl Team {
    // Called with .reassign-lock held. A workspace can have many past jobs,
    // but they must form one closed, reciprocal chain back to its creator.
    fn check_lineage(&self, source: &Value, key: &str) -> Result<()> {
        let mut links = HashMap::new();
        let branch = format!("nekyia/{key}");
        for entry in fs::read_dir(self.state()).map_err(|_| CONFLICT)? {
            let entry = entry.map_err(|_| CONFLICT)?;
            let name = entry.file_name();
            let Some(id) = name
                .to_str()
                .and_then(|s| s.strip_suffix(".json"))
                .filter(|s| safe_id(s))
            else {
                continue;
            };
            let meta = entry.metadata().map_err(|_| CONFLICT)?;
            if !meta.is_file() || meta.nlink() != 1 || meta.uid() != unsafe { libc::geteuid() } {
                return Err(CONFLICT);
            }
            let row = read(self.state(), id).map_err(|_| CONFLICT)?;
            if !id.eq_ignore_ascii_case(key)
                && !row["workspace"]
                    .as_str()
                    .is_some_and(|w| w.eq_ignore_ascii_case(key))
                && !row["branch"]
                    .as_str()
                    .is_some_and(|b| b.eq_ignore_ascii_case(&branch))
            {
                continue;
            }
            if row["leader"] != source["leader"]
                || row["interactive"] != true
                || row["isolated"] != true
                || workspace(&row)? != key
                || !recovery::transferable(&row)
                || self.open_or_pending(id, &row)
                || (id != key && row["resumedWorkspace"] != true)
            {
                return Err(CONFLICT);
            }
            links.insert(
                id.to_owned(),
                (row["retryOf"].clone(), row["replacement"].clone()),
            );
        }
        let mut current = source["id"].clone();
        let mut next = Value::Null;
        loop {
            let (previous, replacement) = links
                .remove(current.as_str().ok_or(CONFLICT)?)
                .ok_or(CONFLICT)?;
            if replacement != next {
                return Err(CONFLICT);
            }
            if current == key {
                return if links.is_empty() {
                    Ok(())
                } else {
                    Err(CONFLICT)
                };
            }
            next = current;
            current = previous;
        }
    }

    pub(super) fn resume_workspace<'a>(&self, prior: &'a Value) -> Result<Option<&'a str>> {
        let key = workspace(prior)?;
        directory(self.root())?;
        directory(self.state())?;
        if prior["isolated"] == false {
            // Shared assignments always use the project root and distinct IDs.
            return Ok(None);
        }
        self.check_lineage(prior, key)?;
        verify_worktree(self.root(), self.state(), key)?;
        Ok(Some(key))
    }
}

// Recheck the actual checkout in the guard after publication and before
// starting the terminal. A missing checkout must never become a fresh one.
pub(super) fn verify_launch(job: &Value, record: &Value) -> Result<()> {
    let root = Path::new(job["root"].as_str().ok_or(INVALID)?);
    let state = Path::new(job["state"].as_str().ok_or(INVALID)?);
    let cwd = Path::new(job["cwd"].as_str().ok_or(INVALID)?);
    directory(root)?;
    directory(state)?;
    team_space::private(state)?;
    let prior = read(state, record["retryOf"].as_str().ok_or(CONFLICT)?)?;
    if prior["replacement"] != record["id"]
        || prior["leader"] != record["leader"]
        || prior["interactive"] != true
        || !recovery::transferable(&prior)
        || prior["isolated"] != record["isolated"]
    {
        return Err(CONFLICT);
    }
    let key = workspace(record)?;
    if record["isolated"] == true {
        if workspace(&prior)? != key || cwd != state.join("worktrees").join(key) {
            return Err(INVALID);
        }
        verify_worktree(root, state, key)?;
    } else if cwd != root {
        return Err(INVALID);
    }
    Ok(())
}

fn probe(dir: &Path, args: &[&str]) -> Result<String> {
    // Inherited Git overrides must not redirect either side of the comparison.
    const LIMIT: u64 = 1024 * 1024;
    let mut cmd = Command::new("/usr/bin/git");
    cmd.current_dir(dir)
        .env_clear()
        .env("GIT_CONFIG_NOSYSTEM", "1")
        .env("GIT_CONFIG_GLOBAL", "/dev/null")
        .env("GIT_OPTIONAL_LOCKS", "0")
        .env("GIT_NO_LAZY_FETCH", "1")
        .env("GIT_TERMINAL_PROMPT", "0")
        .args(args);
    let (ok, output) = git_output(&mut cmd, None, LIMIT)?;
    if !ok || output.len() >= LIMIT as usize || output.contains('\u{fffd}') {
        return Err(MISMATCH);
    }
    Ok(output)
}

fn verify_worktree(root: &Path, state: &Path, key: &str) -> Result<()> {
    let parent = state.join("worktrees");
    let dir = parent.join(key);
    if root == dir {
        return Err(INVALID);
    }
    directory(&dir)?;
    for path in [&parent, &dir] {
        let m = path.symlink_metadata().map_err(|_| INVALID)?;
        if !m.is_dir() || m.uid() != unsafe { libc::geteuid() } || m.mode() & 0o022 != 0 {
            return Err(INVALID);
        }
    }
    let dot_git = dir.join(".git");
    let pointer = team_space::read(&dot_git, 4096)?.ok_or(INVALID)?;
    let root_git = root.join(".git").symlink_metadata().map_err(|_| INVALID)?;
    if !root_git.is_dir() && !root_git.is_file() {
        return Err(INVALID);
    }
    let rev = [
        "rev-parse",
        "--path-format=absolute",
        "--show-toplevel",
        "--git-common-dir",
    ];
    let project = probe(root, &rev)?;
    let mut lines = project.lines();
    if lines.next() != root.to_str() {
        return Err(MISMATCH);
    }
    let common = Path::new(lines.next().ok_or(MISMATCH)?);
    directory(common)?;
    let mut args = rev.to_vec();
    args.extend(["--absolute-git-dir", "--symbolic-full-name", "HEAD"]);
    let info = probe(&dir, &args)?;
    let mut fields = info.lines();
    if fields.next() != dir.to_str() || fields.next() != common.to_str() {
        return Err(MISMATCH);
    }
    let admin = Path::new(fields.next().ok_or(MISMATCH)?);
    let branch = format!("refs/heads/nekyia/{key}");
    if fields.next() != Some(&branch)
        || fields.next().is_some()
        || admin.parent() != Some(&common.join("worktrees"))
        || pointer != format!("gitdir: {}\n", admin.display()).as_bytes()
    {
        return Err(MISMATCH);
    }
    directory(admin)?;
    for file in ["HEAD", "commondir", "gitdir"] {
        if !admin
            .join(file)
            .symlink_metadata()
            .is_ok_and(|m| m.is_file() && m.nlink() == 1)
        {
            return Err(INVALID);
        }
    }
    // A copied .git pointer can pass rev-parse. Require a unique reverse
    // registration of both this checkout and its branch in the project.
    let listing = probe(root, &["worktree", "list", "--porcelain", "-z"])?;
    let location = format!("worktree {}", dir.display());
    let reference = format!("branch {branch}");
    let mut found = false;
    for item in listing.split("\0\0") {
        let mut fields = item.split('\0');
        let same_dir = fields.next() == Some(&location);
        let same_branch = fields.any(|field| field == reference);
        if same_dir != same_branch || (same_dir && found) {
            return Err(MISMATCH);
        }
        found |= same_dir;
    }
    if !found {
        return Err(MISMATCH);
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::os::unix::fs::symlink;

    const SOURCE: &str = "aaaaaaaaaaaaaaaaaaaaaaaa";
    const NEXT: &str = "bbbbbbbbbbbbbbbbbbbbbbbb";
    const OWNER: &str = "11111111-1111-4111-8111-111111111111";
    const BUSY: &str = "all parallel tasks are busy; wait for a report";

    struct Fixture {
        team: Team,
        source: Value,
        args: Value,
        base: PathBuf,
        dir: PathBuf,
    }

    impl Drop for Fixture {
        fn drop(&mut self) {
            self.team.live.clear();
            let _ = fs::remove_dir_all(&self.base);
        }
    }

    // Only synthetic data in a disposable repository. No user configuration,
    // hooks, checkout, worker CLI, or provider credentials are involved.
    fn git(at: &Path, args: &[&str], input: &str) -> String {
        let mut cmd = Command::new("/usr/bin/git")
            .env_clear()
            .env("GIT_CONFIG_NOSYSTEM", "1")
            .env("GIT_CONFIG_GLOBAL", "/dev/null")
            .current_dir(at)
            .args(args)
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .stderr(Stdio::null())
            .spawn()
            .unwrap();
        cmd.stdin
            .take()
            .unwrap()
            .write_all(input.as_bytes())
            .unwrap();
        let out = cmd.wait_with_output().unwrap();
        assert!(out.status.success(), "git {args:?}");
        String::from_utf8(out.stdout).unwrap().trim().into()
    }

    fn fixture(isolated: bool) -> Fixture {
        let base = env::temp_dir()
            .canonicalize()
            .unwrap()
            .join(format!("resume {}", unique().unwrap()));
        let state = base.join("reports");
        let root = base.join("project");
        team_space::init(&state).unwrap();
        fs::create_dir(&root).unwrap();
        let dir = state.join("worktrees").join(SOURCE);
        let mut source = json!({"id":SOURCE,"workspace":SOURCE,"isolated":isolated,
            "leader":OWNER,"status":"done","profile":"pi","interactive":true});
        if isolated {
            let branch = format!("nekyia/{SOURCE}");
            source["branch"] = json!(branch);
            git(&root, &["init", "-q"], "");
            let blob = git(&root, &["hash-object", "-w", "--stdin"], "initial");
            let tree = git(
                &root,
                &["mktree"],
                &format!("100644 blob {blob}\ttracked\n"),
            );
            let actor = "Test <test@example.invalid> 1000000000 +0000";
            let head = git(
                &root,
                &["hash-object", "-w", "-t", "commit", "--stdin"],
                &format!("tree {tree}\nauthor {actor}\ncommitter {actor}\n\nfixture\n"),
            );
            git(&root, &["update-ref", "HEAD", &head], "");
            git(
                &root,
                &[
                    "worktree",
                    "add",
                    "-b",
                    &branch,
                    dir.to_str().unwrap(),
                    "HEAD",
                ],
                "",
            );
        }
        save(&state, &source).unwrap();
        let cfg = json!({"root":root,"state":state,"leader":OWNER,"isolated":isolated,"profiles":{"pi":"/unused"}});
        let mut roster = roster::Roster::parse(&cfg).unwrap();
        roster.limit = 0; // Admission is the last gate reached. Never launch a worker.
        let team = Team::new(cfg, roster).unwrap();
        let args = json!({"id":SOURCE,"task":"continue","profile":"pi","resume_workspace":true});
        Fixture {
            team,
            source,
            args,
            base,
            dir,
        }
    }

    #[test]
    fn resume_workspace_is_handoff_only_and_shared_uses_the_same_root() {
        let mut f = fixture(false);
        for tool in ["reassign_agent", "spawn_agent", "send_message"] {
            assert!(f.team.call(tool, &f.args).is_err_and(|e| e != BUSY));
        }
        assert_eq!(f.team.transfer(&f.args), Err(BUSY));
        assert_eq!(read(f.team.state(), SOURCE).unwrap(), f.source);
        f.team.cfg["isolated"] = json!(true);
        assert!(f.team.transfer(&f.args).is_err_and(|e| e != BUSY));
        f.args["resume_workspace"] = json!(false);
        assert_eq!(f.team.transfer(&f.args), Err(BUSY));
    }

    #[test]
    fn resume_workspace_keeps_dirty_checkout_and_accepts_only_closed_reciprocal_history() {
        let mut f = fixture(true);
        let state = f.team.state().to_owned();
        let admin = f.team.root().join(".git/worktrees").join(SOURCE);
        fs::write(f.dir.join("tracked"), "edits").unwrap();
        fs::write(f.dir.join("extra"), "untracked").unwrap();
        fs::write(f.dir.join(".gitignore"), "ignored\n").unwrap();
        fs::write(f.dir.join("ignored"), "ignored edits").unwrap();
        let index = fs::read(admin.join("index")).unwrap();
        let head = fs::read(admin.join("HEAD")).unwrap();
        assert_eq!(f.team.transfer(&f.args), Err(BUSY));
        assert_eq!(read(&state, SOURCE).unwrap(), f.source);
        let mut next = f.source.clone();
        next["id"] = json!(NEXT);
        next["retryOf"] = json!(SOURCE);
        next["resumedWorkspace"] = json!(true);
        for status in ["idle", "running", "done"] {
            next["status"] = json!(status);
            save(&state, &next).unwrap();
            assert_eq!(f.team.transfer(&f.args), Err(CONFLICT));
        }
        f.source["replacement"] = json!(NEXT);
        save(&state, &f.source).unwrap();
        assert!(
            f.team
                .transfer(&f.args)
                .is_err_and(|e| e.starts_with("already reassigned"))
        );
        f.args["id"] = json!(NEXT);
        assert_eq!(f.team.transfer(&f.args), Err(BUSY));
        assert_eq!(f.team.resume_workspace(&next), Ok(Some(SOURCE)));
        let job = json!({"root":f.team.root(),"state":state,"cwd":f.dir});
        assert_eq!(verify_launch(&job, &next), Ok(()));
        let _lease = handoff::acquire(&state, SOURCE).unwrap();
        assert_eq!(f.team.transfer(&f.args), Err(CONFLICT));
        assert_eq!(fs::read(admin.join("index")).unwrap(), index);
        assert_eq!(fs::read(admin.join("HEAD")).unwrap(), head);
        for (name, contents) in [
            ("tracked", "edits"),
            ("extra", "untracked"),
            ("ignored", "ignored edits"),
        ] {
            assert_eq!(fs::read_to_string(f.dir.join(name)).unwrap(), contents);
        }
    }

    #[test]
    fn resume_workspace_rejects_forged_metadata_wrong_repo_and_branch() {
        let mut f = fixture(true);
        let state = f.team.state().to_owned();
        for (field, value) in [
            ("workspace", json!("../escape")),
            ("workspace", json!(NEXT)),
            ("branch", json!("main")),
            ("isolated", Value::Null),
            ("leader", json!("other")),
            ("draft", json!(true)),
            ("interactive", json!(false)),
        ] {
            let mut bad = f.source.clone();
            bad[field] = value;
            save(&state, &bad).unwrap();
            assert!(
                f.team.transfer(&f.args).is_err_and(|e| e != BUSY),
                "{field}"
            );
            assert_eq!(read(&state, SOURCE).unwrap(), bad);
        }
        save(&state, &f.source).unwrap();
        let other = f.base.join("other");
        fs::create_dir(&other).unwrap();
        git(&other, &["init", "-q"], "");
        assert_eq!(verify_worktree(&other, &state, SOURCE), Err(MISMATCH));
        git(&f.dir, &["branch", "-m", "unrelated"], "");
        assert_eq!(f.team.transfer(&f.args), Err(MISMATCH));
        assert_eq!(read(&state, SOURCE).unwrap(), f.source);
        git(&f.dir, &["checkout", "--detach", "-q"], "");
        assert_eq!(f.team.transfer(&f.args), Err(MISMATCH));
    }

    #[test]
    fn resume_workspace_refuses_missing_symlinked_and_copied_worktrees() {
        let mut f = fixture(true);
        let moved = f.base.join("moved");
        let dot_git = f.dir.join(".git");
        for path in [&dot_git, &f.dir, &f.team.state().join("worktrees")] {
            fs::rename(path, &moved).unwrap();
            assert!(f.team.transfer(&f.args).is_err_and(|e| e != BUSY));
            symlink(&moved, path).unwrap();
            assert!(f.team.transfer(&f.args).is_err_and(|e| e != BUSY));
            fs::remove_file(path).unwrap();
            fs::rename(&moved, path).unwrap();
        }
        git(
            f.team.root(),
            &[
                "worktree",
                "move",
                f.dir.to_str().unwrap(),
                moved.to_str().unwrap(),
            ],
            "",
        );
        fs::create_dir(&f.dir).unwrap();
        fs::copy(moved.join(".git"), dot_git).unwrap();
        assert_eq!(f.team.transfer(&f.args), Err(MISMATCH));
        assert_eq!(read(f.team.state(), SOURCE).unwrap(), f.source);
    }
}
