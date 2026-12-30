use serde_json::Value;
use std::{
    collections::VecDeque,
    ffi::OsString,
    fs,
    path::{Component, Path, PathBuf},
    process::{Command, Stdio},
};

const GIT_FAILED: &str = "git command failed";
const UNSAFE_TREE: &str = "not a safe isolated worktree";
const WRONG_BRANCH: &str = "worktree is on another branch";
const WRONG_HEAD: &str = "worktree HEAD does not match the expected commit";
const INVALID_SCOPE: &str = "paths must be an array or null";
const OUTSIDE_SCOPE: &str = "changes outside declared paths";
const UNSAFE_PATH: &str = "unsafe working tree path";
const UNSAFE_LINK: &str = "symlink escapes the isolated worktree";
const SENSITIVE_FILE: &str = "sensitive key or secret file";
const GITLINK: &str = "gitlinks are not allowed";
const CONFLICT: &str = "worktree has unresolved changes";
const STAGE_FAILED: &str = "could not stage worktree changes";
const COMMIT_FAILED: &str = "could not create worktree snapshot";

struct Change {
    paths: Vec<String>,
    gitlink: bool,
    staged_delete: bool,
}

#[cfg(test)]
fn commit(cwd: &Path, branch: &str, expected: &str, paths: &Value) -> Result<String, &'static str> {
    commit_excluding(cwd, branch, expected, paths, &Value::Null)
}
pub(super) fn commit_excluding(
    cwd: &Path,
    branch: &str,
    expected: &str,
    paths: &Value,
    managed: &Value,
) -> Result<String, &'static str> {
    let root = verify_worktree(cwd, branch, expected)?;
    let allowed = declared_paths(paths)?;
    let excluded = declared_paths(managed)?.unwrap_or_default();
    let mut changes = inspect(&root)?;
    changes.retain(|change| !change.paths.iter().all(|path| scoped(path, &excluded)));
    if changes.is_empty() {
        return Ok(expected.to_owned());
    }

    for change in &changes {
        if allowed
            .as_ref()
            .is_some_and(|allowed| !change.paths.iter().all(|path| scoped(path, allowed)))
        {
            return Err(OUTSIDE_SCOPE);
        }
        if change.gitlink {
            return Err(GITLINK);
        }
        for path in &change.paths {
            let relative = relative_path(path)?;
            if sensitive(path) {
                return Err(SENSITIVE_FILE);
            }
            if is_nested_repository(&root, &relative) {
                return Err(GITLINK);
            }
            ensure_inside(&root, &relative)?;
        }
    }

    stage(&root, &changes)?;
    // Check a frozen tree. Repository hooks can reject a commit, but
    // they cannot silently expand the set of files we publish.
    let tree = text(git(&root, &["write-tree"])?)?;
    if !valid_sha(&tree) {
        return Err(STAGE_FAILED);
    }
    verify_staged(&root, &allowed, &excluded, expected, &tree)?;
    git(&root, &["commit", "-m", "NEKYIA worker changes"])?;
    let result = text(git(
        &root,
        &[
            "log",
            "-1",
            "--no-show-signature",
            "--format=%H %P %T",
            "HEAD",
            "--",
        ],
    )?)?;
    let (head, ancestry) = result.split_once(' ').ok_or(COMMIT_FAILED)?;
    if !valid_sha(head) || ancestry != format!("{expected} {tree}") {
        return Err(COMMIT_FAILED);
    }
    Ok(head.to_owned())
}

fn verify_worktree(cwd: &Path, branch: &str, expected: &str) -> Result<PathBuf, &'static str> {
    if !valid_sha(expected) || branch.is_empty() {
        return Err(UNSAFE_TREE);
    }
    let metadata = fs::symlink_metadata(cwd).map_err(|_| UNSAFE_TREE)?;
    if !metadata.is_dir() || metadata.file_type().is_symlink() {
        return Err(UNSAFE_TREE);
    }
    let root = fs::canonicalize(cwd).map_err(|_| UNSAFE_TREE)?;

    let dot_git = root.join(".git");
    let dot_git_meta = fs::symlink_metadata(&dot_git).map_err(|_| UNSAFE_TREE)?;
    if !dot_git_meta.is_file() || dot_git_meta.file_type().is_symlink() {
        return Err(UNSAFE_TREE);
    }
    if dot_git_meta.len() > 4096 {
        return Err(UNSAFE_TREE);
    }
    let pointer = fs::read_to_string(&dot_git).map_err(|_| UNSAFE_TREE)?;
    let pointer = pointer
        .strip_prefix("gitdir: ")
        .map(|path| path.trim_end_matches(['\r', '\n']))
        .ok_or(UNSAFE_TREE)?;
    let pointer = Path::new(pointer);
    if !pointer.is_absolute() {
        return Err(UNSAFE_TREE);
    }

    let rev = git(
        &root,
        &[
            "rev-parse",
            "--path-format=absolute",
            "--show-toplevel",
            "--git-common-dir",
            "--absolute-git-dir",
        ],
    )?;
    let rev = text(rev)?;
    let mut lines = rev.lines();
    let top = lines.next().ok_or(UNSAFE_TREE)?;
    let common = lines.next().ok_or(UNSAFE_TREE)?;
    let admin = lines.next().ok_or(UNSAFE_TREE)?;
    if lines.next().is_some()
        || root.to_str() != Some(top)
        || !Path::new(common).is_absolute()
        || !Path::new(admin).is_absolute()
    {
        return Err(UNSAFE_TREE);
    }
    let common = fs::canonicalize(common).map_err(|_| UNSAFE_TREE)?;
    let admin = fs::canonicalize(admin).map_err(|_| UNSAFE_TREE)?;
    let pointer = fs::canonicalize(pointer).map_err(|_| UNSAFE_TREE)?;
    if admin.parent() != Some(&common.join("worktrees")) || pointer != admin {
        return Err(UNSAFE_TREE);
    }

    let actual = git(&root, &["symbolic-ref", "--quiet", "--short", "HEAD"])
        .ok()
        .and_then(|output| text(output).ok())
        .ok_or(WRONG_BRANCH)?;
    if actual != branch {
        return Err(WRONG_BRANCH);
    }
    let head = git(&root, &["rev-parse", "--verify", "HEAD"])
        .ok()
        .and_then(|output| text(output).ok())
        .ok_or(WRONG_HEAD)?;
    if head != expected {
        return Err(WRONG_HEAD);
    }

    let listing = text(git(&root, &["worktree", "list", "--porcelain", "-z"])?)?;
    let location = format!("worktree {}", root.display());
    let reference = format!("branch refs/heads/{branch}");
    let mut found = 0usize;
    for record in listing.split("\0\0") {
        let mut same_worktree = false;
        let mut same_branch = false;
        for field in record.split('\0') {
            same_worktree |= field == location;
            same_branch |= field == reference;
        }
        if same_worktree && !same_branch {
            return Err(UNSAFE_TREE);
        }
        if same_branch && !same_worktree {
            return Err(UNSAFE_TREE);
        }
        if same_worktree {
            found += 1;
        }
    }
    if found != 1 {
        return Err(UNSAFE_TREE);
    }
    Ok(root)
}

fn valid_sha(value: &str) -> bool {
    matches!(value.len(), 40 | 64)
        && value
            .bytes()
            .all(|byte| byte.is_ascii_digit() || (b'a'..=b'f').contains(&byte))
}

fn declared_paths(paths: &Value) -> Result<Option<Vec<PathBuf>>, &'static str> {
    match paths {
        Value::Null => Ok(None),
        Value::Array(values) => {
            let mut allowed = Vec::with_capacity(values.len());
            for value in values {
                let raw = value.as_str().ok_or(INVALID_SCOPE)?;
                let path = relative_path(raw)?;
                if !allowed.contains(&path) {
                    allowed.push(path);
                }
            }
            Ok(Some(allowed))
        }
        _ => Err(INVALID_SCOPE),
    }
}

fn relative_path(raw: &str) -> Result<PathBuf, &'static str> {
    let raw = raw.strip_suffix('/').unwrap_or(raw);
    if raw.is_empty() || raw.starts_with('/') || raw.contains('\0') {
        return Err(UNSAFE_PATH);
    }
    let mut path = PathBuf::new();
    for part in raw.split('/') {
        if part.is_empty() || part == "." || part == ".." || part.eq_ignore_ascii_case(".git") {
            return Err(UNSAFE_PATH);
        }
        path.push(part);
    }
    if path.as_os_str().is_empty() {
        return Err(UNSAFE_PATH);
    }
    Ok(path)
}

fn scoped(path: &str, allowed: &[PathBuf]) -> bool {
    relative_path(path)
        .ok()
        .is_some_and(|path| allowed.iter().any(|prefix| path.starts_with(prefix)))
}

fn inspect(root: &Path) -> Result<Vec<Change>, &'static str> {
    let output = git(
        root,
        &[
            "status",
            "--porcelain=v2",
            "-z",
            "--untracked-files=all",
            "--ignored=no",
            "--ignore-submodules=none",
            "--no-renames",
        ],
    )?;
    let output = String::from_utf8(output).map_err(|_| UNSAFE_PATH)?;
    let records: Vec<&str> = output.split('\0').collect();
    let mut changes = Vec::new();
    let mut index = 0;
    while index < records.len() {
        let record = records[index];
        index += 1;
        if record.is_empty() || record.starts_with('#') {
            continue;
        }
        let kind = record.as_bytes()[0];
        match kind {
            b'1' => {
                let mut fields = record.splitn(9, ' ');
                if fields.next() != Some("1") {
                    return Err(UNSAFE_PATH);
                }
                let status = fields.next().ok_or(UNSAFE_PATH)?;
                let submodule = fields.next().ok_or(UNSAFE_PATH)?;
                let head_mode = fields.next().ok_or(UNSAFE_PATH)?;
                let index_mode = fields.next().ok_or(UNSAFE_PATH)?;
                for _ in 0..3 {
                    fields.next().ok_or(UNSAFE_PATH)?;
                }
                let path = fields.next().ok_or(UNSAFE_PATH)?;
                changes.push(Change {
                    paths: vec![path.to_owned()],
                    gitlink: submodule.starts_with('S')
                        || head_mode == "160000"
                        || index_mode == "160000",
                    staged_delete: status.starts_with('D'),
                });
            }
            b'?' => {
                let path = record.strip_prefix("? ").ok_or(UNSAFE_PATH)?;
                changes.push(Change {
                    paths: vec![path.to_owned()],
                    gitlink: false,
                    staged_delete: false,
                });
            }
            b'!' => {}
            b'u' => return Err(CONFLICT),
            _ => return Err(UNSAFE_PATH),
        }
    }
    Ok(changes)
}

fn is_nested_repository(root: &Path, relative: &Path) -> bool {
    fs::symlink_metadata(root.join(relative).join(".git")).is_ok()
}

fn ensure_inside(root: &Path, relative: &Path) -> Result<(), &'static str> {
    let mut pending = VecDeque::new();
    for component in relative.components() {
        let Component::Normal(part) = component else {
            return Err(UNSAFE_PATH);
        };
        pending.push_back(Pending::Normal(part.to_os_string()));
    }
    let mut resolved: Vec<OsString> = Vec::new();
    let mut links = 0usize;
    while let Some(part) = pending.pop_front() {
        let normal = match part {
            Pending::Parent => {
                if resolved.pop().is_none() {
                    return Err(UNSAFE_LINK);
                }
                continue;
            }
            Pending::Normal(normal) => normal,
        };
        resolved.push(normal);
        let candidate = resolved.iter().fold(root.to_path_buf(), |mut path, part| {
            path.push(part);
            path
        });
        let metadata = match fs::symlink_metadata(&candidate) {
            Ok(metadata) => metadata,
            Err(error) if error.kind() == std::io::ErrorKind::NotFound => continue,
            Err(_) => return Err(UNSAFE_PATH),
        };
        if !metadata.file_type().is_symlink() {
            continue;
        }
        links += 1;
        if links > 40 {
            return Err(UNSAFE_LINK);
        }
        resolved.pop();
        let target = fs::read_link(&candidate).map_err(|_| UNSAFE_PATH)?;
        if target.is_absolute() {
            return Err(UNSAFE_LINK);
        }
        let mut parts = VecDeque::new();
        for component in target.components() {
            match component {
                Component::CurDir => {}
                Component::ParentDir => parts.push_back(Pending::Parent),
                Component::Normal(part) => parts.push_back(Pending::Normal(part.to_os_string())),
                Component::Prefix(_) | Component::RootDir => return Err(UNSAFE_LINK),
            }
        }
        while let Some(part) = parts.pop_back() {
            pending.push_front(part);
        }
    }
    Ok(())
}

enum Pending {
    Normal(OsString),
    Parent,
}

fn sensitive(raw: &str) -> bool {
    let raw = raw.trim_end_matches('/');
    let name = raw.rsplit('/').next().unwrap_or(raw).to_ascii_lowercase();
    let template = matches!(
        name.as_str(),
        ".env.example" | ".env.sample" | ".env.template" | ".env.dist"
    );
    if name == ".env" || (name.starts_with(".env.") && !template) {
        return true;
    }
    if matches!(
        name.as_str(),
        ".npmrc"
            | ".pypirc"
            | ".netrc"
            | ".git-credentials"
            | ".htpasswd"
            | ".envrc"
            | "credentials"
            | "credentials.json"
            | "secret.json"
            | "secrets.json"
            | "secrets.yml"
            | "secrets.yaml"
            | "service-account.json"
    ) {
        return true;
    }
    if ["id_rsa", "id_dsa", "id_ecdsa", "id_ed25519"]
        .iter()
        .any(|key| {
            !name.ends_with(".pub")
                && (name == *key
                    || name
                        .strip_prefix(key)
                        .is_some_and(|tail| tail.starts_with('.')))
        })
    {
        return true;
    }
    [
        ".pem",
        ".key",
        ".p8",
        ".p12",
        ".pfx",
        ".jks",
        ".keystore",
        ".ppk",
        ".kdbx",
        ".secret",
        ".secrets",
    ]
    .iter()
    .any(|extension| name.ends_with(extension))
}

fn stage(root: &Path, changes: &[Change]) -> Result<(), &'static str> {
    let paths = changes
        .iter()
        .filter(|change| !change.staged_delete)
        .flat_map(|change| change.paths.iter())
        .collect::<std::collections::BTreeSet<_>>();
    if paths.is_empty() {
        return Ok(());
    }
    let specs: Vec<String> = paths
        .iter()
        .map(|path| format!(":(literal){path}"))
        .collect();
    let mut args = vec!["add", "-A", "--"];
    args.extend(specs.iter().map(String::as_str));
    git(root, &args).map_err(|_| STAGE_FAILED)?;
    Ok(())
}

fn verify_staged(
    root: &Path,
    allowed: &Option<Vec<PathBuf>>,
    excluded: &[PathBuf],
    expected: &str,
    tree: &str,
) -> Result<(), &'static str> {
    let output = git(
        root,
        &[
            "diff",
            "--no-ext-diff",
            "--raw",
            "-z",
            "--no-renames",
            expected,
            tree,
            "--",
        ],
    )?;
    let output = String::from_utf8(output).map_err(|_| UNSAFE_PATH)?;
    let records: Vec<&str> = output.split('\0').collect();
    let mut found = 0usize;
    let mut index = 0;
    while index < records.len() && !records[index].is_empty() {
        let metadata = records[index];
        let path = *records.get(index + 1).ok_or(UNSAFE_PATH)?;
        index += 2;
        let mut fields = metadata.split(' ');
        let old_mode = fields
            .next()
            .and_then(|field| field.strip_prefix(':'))
            .ok_or(UNSAFE_PATH)?;
        let new_mode = fields.next().ok_or(UNSAFE_PATH)?;
        if old_mode == "160000" || new_mode == "160000" {
            return Err(GITLINK);
        }
        if allowed
            .as_ref()
            .is_some_and(|allowed| !scoped(path, allowed))
        {
            return Err(OUTSIDE_SCOPE);
        }
        if sensitive(path) || scoped(path, excluded) {
            return Err(SENSITIVE_FILE);
        }
        let relative = relative_path(path)?;
        ensure_inside(root, &relative)?;
        found += 1;
    }
    if found == 0 {
        return Err(STAGE_FAILED);
    }
    Ok(())
}

fn text(output: Vec<u8>) -> Result<String, &'static str> {
    let output = String::from_utf8(output).map_err(|_| UNSAFE_TREE)?;
    Ok(output.trim_end_matches(['\r', '\n']).to_owned())
}

fn git(root: &Path, args: &[&str]) -> Result<Vec<u8>, &'static str> {
    let path = std::env::var_os("PATH").unwrap_or_else(|| OsString::from("/usr/bin:/bin"));
    let mut command = Command::new("/usr/bin/git");
    command
        .current_dir(root)
        .env_clear()
        .env("PATH", path)
        .env("LC_ALL", "C")
        .env("GIT_CONFIG_NOSYSTEM", "1")
        .env("GIT_CONFIG_GLOBAL", "/dev/null")
        .env("GIT_CONFIG_SYSTEM", "/dev/null")
        .env("GIT_TERMINAL_PROMPT", "0")
        .env("GIT_ASKPASS", "/bin/false")
        .env("GIT_NO_LAZY_FETCH", "1")
        .arg("--no-pager")
        .args([
            "-c",
            "core.fsmonitor=false",
            "-c",
            "protocol.allow=never",
            "-c",
            "user.name=NEKYIA",
            "-c",
            "user.email=nekyia@localhost",
        ])
        .args(args);
    if args.first() == Some(&"commit") {
        return super::transport::run(command, None, COMMIT_FAILED);
    }
    let output = command
        .stdin(Stdio::null())
        .output()
        .map_err(|_| GIT_FAILED)?;
    if !output.status.success() {
        return Err(GIT_FAILED);
    }
    Ok(output.stdout)
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;
    use std::{
        os::unix::fs::symlink,
        sync::atomic::{AtomicU64, Ordering},
    };

    static NEXT: AtomicU64 = AtomicU64::new(1);

    struct Fixture {
        root: PathBuf,
        checkout: PathBuf,
        base: String,
    }

    impl Fixture {
        fn new() -> Self {
            let root = std::env::temp_dir().join(format!(
                "nekyia-github-snapshot-{}-{}",
                std::process::id(),
                NEXT.fetch_add(1, Ordering::Relaxed)
            ));
            let repository = root.join("repository");
            let checkout = root.join("worktree");
            fs::create_dir_all(&repository).unwrap();
            command(&repository, &["init", "-q"]);
            command(&repository, &["checkout", "-q", "-b", "source"]);
            fs::write(repository.join("tracked.txt"), "before\n").unwrap();
            fs::write(repository.join("deleted.txt"), "remove\n").unwrap();
            command(&repository, &["add", "tracked.txt", "deleted.txt"]);
            command(
                &repository,
                &[
                    "-c",
                    "user.name=Snapshot Fixture",
                    "-c",
                    "user.email=fixture@localhost",
                    "-c",
                    "commit.gpgsign=false",
                    "commit",
                    "-q",
                    "-m",
                    "base",
                ],
            );
            let base = output(&repository, &["rev-parse", "HEAD"]);
            command(
                &repository,
                &[
                    "worktree",
                    "add",
                    "-q",
                    "-b",
                    "snapshot",
                    checkout.to_str().unwrap(),
                ],
            );
            Self {
                root,
                checkout,
                base,
            }
        }
    }

    impl Drop for Fixture {
        fn drop(&mut self) {
            let _ = fs::remove_dir_all(&self.root);
        }
    }

    fn command(directory: &Path, args: &[&str]) -> String {
        let output = Command::new("git")
            .current_dir(directory)
            .env("GIT_CONFIG_NOSYSTEM", "1")
            .env("GIT_CONFIG_GLOBAL", "/dev/null")
            .env("GIT_TERMINAL_PROMPT", "0")
            .args(args)
            .output()
            .unwrap();
        assert!(
            output.status.success(),
            "git failed: {}",
            String::from_utf8_lossy(&output.stderr)
        );
        String::from_utf8(output.stdout).unwrap()
    }

    fn output(directory: &Path, args: &[&str]) -> String {
        command(directory, args).trim().to_owned()
    }

    #[test]
    fn commits_scoped_files_deletions_and_untracked_files() {
        let fixture = Fixture::new();
        fs::write(fixture.checkout.join("tracked.txt"), "after\n").unwrap();
        fs::remove_file(fixture.checkout.join("deleted.txt")).unwrap();
        fs::create_dir_all(fixture.checkout.join("src")).unwrap();
        fs::write(fixture.checkout.join("src/new.txt"), "new\n").unwrap();

        let commit_id = commit(
            &fixture.checkout,
            "snapshot",
            &fixture.base,
            &json!(["tracked.txt", "deleted.txt", "src"]),
        )
        .unwrap();
        assert_ne!(commit_id, fixture.base);
        assert_eq!(output(&fixture.checkout, &["rev-parse", "HEAD"]), commit_id);
        assert_eq!(output(&fixture.checkout, &["status", "--porcelain"]), "");
        let tree = output(&fixture.checkout, &["ls-tree", "-r", "--name-only", "HEAD"]);
        assert!(tree.lines().any(|path| path == "src/new.txt"));
        assert!(!tree.lines().any(|path| path == "deleted.txt"));

        assert_eq!(
            commit(
                &fixture.checkout,
                "snapshot",
                &commit_id,
                &json!(["tracked.txt", "deleted.txt", "src"])
            )
            .unwrap(),
            commit_id
        );

        fs::write(fixture.checkout.join("anywhere.txt"), "allowed\n").unwrap();
        let next = commit(&fixture.checkout, "snapshot", &commit_id, &Value::Null).unwrap();
        assert_ne!(next, commit_id);
    }

    #[test]
    fn excludes_provisioned_files_and_rejects_staged_service_files() {
        let fixture = Fixture::new();
        let dir = &fixture.checkout;
        fs::create_dir_all(dir.join(".agents/skills/local")).unwrap();
        fs::write(dir.join(".agents/skills/local/SKILL.md"), "managed skill").unwrap();
        fs::write(dir.join("mcp.json"), "managed server").unwrap();
        let managed = json!(["mcp.json", ".agents/skills/local"]);
        assert_eq!(
            commit_excluding(dir, "snapshot", &fixture.base, &Value::Null, &managed),
            Ok(fixture.base.clone())
        );
        command(dir, &["rm", "deleted.txt"]);
        fs::write(dir.join("tracked.txt"), "after").unwrap();
        let head = commit_excluding(
            dir,
            "snapshot",
            &fixture.base,
            &json!(["tracked.txt", "deleted.txt"]),
            &managed,
        )
        .unwrap();
        let tree = output(dir, &["ls-tree", "-r", "--name-only", "HEAD"]);
        assert!(
            !tree.contains("mcp.json")
                && !tree.contains("SKILL.md")
                && !tree.contains("deleted.txt")
        );
        command(dir, &["add", "mcp.json"]);
        fs::write(dir.join("tracked.txt"), "more").unwrap();
        assert_eq!(
            commit_excluding(dir, "snapshot", &head, &Value::Null, &managed),
            Err(SENSITIVE_FILE)
        );
        assert_eq!(output(dir, &["rev-parse", "HEAD"]), head);
    }

    #[test]
    fn refuses_to_publish_a_commit_if_a_hook_expands_the_diff() {
        use std::os::unix::fs::PermissionsExt;
        let fixture = Fixture::new();
        let hook = fixture.root.join("repository/.git/hooks/pre-commit");
        fs::create_dir_all(hook.parent().unwrap()).unwrap();
        fs::write(
            &hook,
            "#!/bin/sh\nprintf extra > other.txt\ngit add other.txt\n",
        )
        .unwrap();
        fs::set_permissions(&hook, fs::Permissions::from_mode(0o700)).unwrap();
        fs::write(fixture.checkout.join("tracked.txt"), "new").unwrap();
        assert_eq!(
            commit(
                &fixture.checkout,
                "snapshot",
                &fixture.base,
                &json!(["tracked.txt"])
            ),
            Err(COMMIT_FAILED)
        );
    }

    #[test]
    fn rejects_outside_changes_before_staging() {
        let fixture = Fixture::new();
        fs::write(fixture.checkout.join("tracked.txt"), "after\n").unwrap();
        fs::write(fixture.checkout.join("outside.txt"), "outside\n").unwrap();
        assert_eq!(
            commit(
                &fixture.checkout,
                "snapshot",
                &fixture.base,
                &json!(["tracked.txt"])
            ),
            Err(OUTSIDE_SCOPE)
        );
        assert_eq!(
            output(&fixture.checkout, &["rev-parse", "HEAD"]),
            fixture.base
        );
        assert_eq!(
            output(&fixture.checkout, &["diff", "--cached", "--name-only"]),
            ""
        );
    }

    #[test]
    fn rejects_links_secrets_and_gitlinks() {
        let fixture = Fixture::new();
        symlink(
            fixture.root.join("outside"),
            fixture.checkout.join("escape"),
        )
        .unwrap();
        assert_eq!(
            commit(
                &fixture.checkout,
                "snapshot",
                &fixture.base,
                &json!(["escape"])
            ),
            Err(UNSAFE_LINK)
        );
        fs::remove_file(fixture.checkout.join("escape")).unwrap();

        fs::write(fixture.checkout.join("server.key"), "synthetic\n").unwrap();
        assert_eq!(
            commit(
                &fixture.checkout,
                "snapshot",
                &fixture.base,
                &json!(["server.key"])
            ),
            Err(SENSITIVE_FILE)
        );
        fs::remove_file(fixture.checkout.join("server.key")).unwrap();

        command(
            &fixture.checkout,
            &[
                "update-index",
                "--add",
                "--cacheinfo",
                &format!("160000,{},vendor", fixture.base),
            ],
        );
        assert_eq!(
            commit(
                &fixture.checkout,
                "snapshot",
                &fixture.base,
                &json!(["vendor"])
            ),
            Err(GITLINK)
        );
    }

    #[test]
    fn checks_branch_head_and_exact_worktree_layout() {
        let fixture = Fixture::new();
        assert_eq!(
            commit(&fixture.checkout, "other", &fixture.base, &Value::Null),
            Err(WRONG_BRANCH)
        );
        assert_eq!(
            commit(&fixture.checkout, "snapshot", &"0".repeat(40), &Value::Null),
            Err(WRONG_HEAD)
        );
        assert_eq!(
            commit(
                &fixture.root.join("repository"),
                "source",
                &fixture.base,
                &Value::Null
            ),
            Err(UNSAFE_TREE)
        );
    }
}
