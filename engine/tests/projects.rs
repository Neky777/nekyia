// Exercise the project bridge helpers on macOS, where --bridge is Linux-only.
#[path = "../src/remote/projects.rs"]
mod projects;

use serde_json::{Value, json};
use std::{
    ffi::OsStr,
    fs,
    os::unix::fs::{DirBuilderExt, MetadataExt, PermissionsExt, symlink},
    path::{Path, PathBuf},
    sync::atomic::{AtomicU32, Ordering},
};

static NEXT: AtomicU32 = AtomicU32::new(0);

struct Root(PathBuf);

impl Root {
    fn new(label: &str) -> Self {
        let path = std::env::temp_dir().join(format!(
            "nekyia-projects-{}-{}-{label}",
            std::process::id(),
            NEXT.fetch_add(1, Ordering::Relaxed)
        ));
        fs::DirBuilder::new().mode(0o700).create(&path).unwrap();
        Self(path.canonicalize().unwrap())
    }

    fn dir(&self, rel: &str, mode: u32) -> PathBuf {
        let path = self.0.join(rel);
        fs::DirBuilder::new().mode(0o755).create(&path).unwrap();
        fs::set_permissions(&path, fs::Permissions::from_mode(mode)).unwrap();
        path
    }

    fn file(&self, rel: &str, mode: u32) -> PathBuf {
        let path = self.0.join(rel);
        if let Some(parent) = path.parent() {
            fs::create_dir_all(parent).unwrap();
        }
        fs::write(&path, b"#!/bin/sh\nexit 0\n").unwrap();
        fs::set_permissions(&path, fs::Permissions::from_mode(mode)).unwrap();
        path
    }

    fn executable(&self, rel: &str) -> PathBuf {
        self.file(rel, 0o755)
    }
}

fn restore_permissions(dir: &Path) {
    let _ = fs::set_permissions(dir, fs::Permissions::from_mode(0o700));
    if let Ok(entries) = fs::read_dir(dir) {
        for entry in entries.flatten() {
            let Ok(ft) = entry.file_type() else { continue };
            if ft.is_dir() {
                restore_permissions(&entry.path());
            } else if !ft.is_symlink() {
                let _ = fs::set_permissions(entry.path(), fs::Permissions::from_mode(0o600));
            }
        }
    }
}

impl Drop for Root {
    fn drop(&mut self) {
        restore_permissions(&self.0);
        let _ = fs::remove_dir_all(&self.0);
    }
}

fn path_str(path: &Path) -> &str {
    path.to_str().unwrap()
}

fn spec(parent: &Path, name: &str, agent: &str) -> Value {
    json!({"parent":path_str(parent), "name":name, "agent":agent})
}

#[test]
fn project_info_canonicalizes_home_and_matches_probe_detection() {
    let root = Root::new("info");
    let home = root.dir("home", 0o700);
    let link = root.0.join("home-link");
    symlink(&home, &link).unwrap();
    let bin = root.dir("bin", 0o755);
    let shell = root.executable("shell/bin/zsh");
    for name in ["codex", "cursor-agent", "pi"] {
        root.executable(&format!("bin/{name}"));
    }
    // Directories and non-executable files are not installed agents.
    fs::create_dir(bin.join("opencode")).unwrap();
    root.file("bin/claude", 0o644);
    let paths = vec![
        bin.clone(),
        PathBuf::from("relative-bin"),
        root.0.join("missing-bin"),
    ];

    let before = fs::read_dir(&home).unwrap().count();
    let reply = projects::info(Some(path_str(&link)), &paths, Some(shell.as_os_str())).unwrap();
    assert_eq!(
        reply,
        json!({
            "version": 1,
            "path": path_str(&home),
            "agents": ["zsh", "codex", "pi", "cursor"],
            "canCreatePrivate": false
        })
    );
    assert_eq!(fs::read_dir(&home).unwrap().count(), before);
    assert!(!home.join(".nekyia-preview").exists());
    assert_eq!(
        projects::info(Some(path_str(&home)), &paths, Some(shell.as_os_str())).unwrap(),
        reply
    );
    // The shell fallback and explicit SHELL behavior match the probe.
    root.executable("bin/zsh");
    let without_shell = projects::info(Some(path_str(&home)), &paths, None).unwrap();
    assert!(
        !without_shell["agents"]
            .as_array()
            .unwrap()
            .iter()
            .any(|v| v == "zsh")
    );
    let fallback = projects::info(
        Some(path_str(&home)),
        &paths,
        Some(OsStr::new("/no/such/shell")),
    )
    .unwrap();
    assert_eq!(fallback["agents"][0], "zsh");
}

#[test]
fn project_info_rejects_bad_homes_without_mutation() {
    let root = Root::new("info-errors");
    let home = root.dir("home", 0o700);
    let file = root.file("file", 0o644);
    let paths = vec![root.0.join("no-bin")];
    for bad in [
        None,
        Some(""),
        Some("relative"),
        Some("/definitely/absent/nekyia-home"),
        Some(path_str(&file)),
        Some("/bad\nhome"),
        Some("/bad\0home"),
        Some("/bad\u{7f}home"),
    ] {
        assert!(projects::info(bad, &paths, None).is_err(), "home={bad:?}");
    }
    // A home that canonicalizes to a file is rejected too.
    let link = root.0.join("file-link");
    symlink(&file, &link).unwrap();
    assert!(projects::info(Some(path_str(&link)), &paths, None).is_err());
    assert_eq!(fs::read_dir(&home).unwrap().count(), 0);
    assert!(!home.join(".nekyia-preview").exists());
}

#[test]
fn create_project_makes_exact_private_child_with_unicode() {
    let root = Root::new("create");
    let parent = root.dir("parent", 0o755);
    let bin = root.dir("bin", 0o755);
    let shell = root.executable("shell/zsh");
    root.executable("bin/codex");
    let paths = vec![bin];

    let name = "Проект 🚀";
    let reply = projects::create(
        &spec(&parent, name, "codex"),
        &paths,
        Some(shell.as_os_str()),
    )
    .unwrap();
    let expected = format!("{}/{}", path_str(&parent), name);
    assert_eq!(
        reply,
        json!({"version":1,"path":expected,"agents":["zsh","codex"]})
    );
    let created = PathBuf::from(&expected);
    let meta = fs::symlink_metadata(&created).unwrap();
    assert!(meta.is_dir() && !meta.file_type().is_symlink());
    assert_eq!(meta.mode() & 0o7777, 0o700);
    assert_eq!(meta.uid(), unsafe { libc::geteuid() });
    assert_eq!(fs::read_dir(&created).unwrap().count(), 0);
    assert_eq!(fs::read_dir(&parent).unwrap().count(), 1);

    // Exactly 255 UTF-8 bytes is accepted.
    let boundary = format!("{}a", "é".repeat(127));
    assert_eq!(boundary.len(), 255);
    let reply = projects::create(
        &spec(&parent, &boundary, "zsh"),
        &paths,
        Some(shell.as_os_str()),
    )
    .unwrap();
    let expected = format!("{}/{}", path_str(&parent), boundary);
    assert_eq!(reply["path"], expected);
    assert_eq!(
        fs::symlink_metadata(&expected).unwrap().mode() & 0o7777,
        0o700
    );
    assert_eq!(fs::read_dir(&parent).unwrap().count(), 2);
}

#[test]
fn create_project_refuses_duplicates_and_symlink_substitution() {
    let root = Root::new("conflicts");
    let parent = root.dir("parent", 0o755);
    let outside = root.dir("outside", 0o755);
    let bin = root.dir("bin", 0o755);
    let shell = root.executable("shell/zsh");
    root.executable("bin/codex");
    let paths = vec![bin];
    let call = |parent: &str, name: &str| {
        projects::create(
            &json!({"parent":parent, "name":name, "agent":"codex"}),
            &paths,
            Some(shell.as_os_str()),
        )
        .unwrap()
    };

    fs::create_dir(parent.join("existing")).unwrap();
    fs::write(parent.join("existing/keep"), b"x").unwrap();
    assert_eq!(
        call(path_str(&parent), "existing"),
        json!({"version":1,"issue":"exists"})
    );
    assert_eq!(fs::read(parent.join("existing/keep")).unwrap(), b"x");

    fs::write(parent.join("file"), b"x").unwrap();
    assert_eq!(
        call(path_str(&parent), "file"),
        json!({"version":1,"issue":"exists"})
    );

    symlink(&outside, parent.join("link")).unwrap();
    assert_eq!(
        call(path_str(&parent), "link"),
        json!({"version":1,"issue":"exists"})
    );
    assert!(
        fs::symlink_metadata(parent.join("link"))
            .unwrap()
            .file_type()
            .is_symlink()
    );
    assert_eq!(fs::read_dir(&outside).unwrap().count(), 0);

    symlink(root.0.join("missing-target"), parent.join("dangling")).unwrap();
    assert_eq!(
        call(path_str(&parent), "dangling"),
        json!({"version":1,"issue":"exists"})
    );
    assert!(
        fs::symlink_metadata(parent.join("dangling"))
            .unwrap()
            .file_type()
            .is_symlink()
    );

    // A symlink anywhere in the parent path is rejected, not followed.
    let alias = root.0.join("parent-link");
    symlink(&parent, &alias).unwrap();
    assert_eq!(
        call(path_str(&alias), "via-link"),
        json!({"version":1,"issue":"parent"})
    );
    assert!(!parent.join("via-link").exists());
    root.dir("a", 0o755);
    let nested = root.dir("a/b", 0o755);
    let nested_alias = root.0.join("a-link");
    symlink(root.0.join("a"), &nested_alias).unwrap();
    assert_eq!(
        call(path_str(&nested_alias.join("b")), "via-nested"),
        json!({"version":1,"issue":"parent"})
    );
    assert_eq!(fs::read_dir(&nested).unwrap().count(), 0);

    // Parent forms a canonical picker never returns.
    let with_dotdot = format!("{}/../parent", path_str(&parent));
    let trailing = format!("{}/", path_str(&parent));
    let double = format!("{}//parent", path_str(&root.0));
    let with_dot = format!("{}/./parent", path_str(&root.0));
    for bad in [&with_dotdot, &trailing, &double, &with_dot] {
        assert_eq!(
            call(bad, "bad-parent"),
            json!({"version":1,"issue":"parent"})
        );
    }
    assert_eq!(
        call("parent", "bad-parent"),
        json!({"version":1,"issue":"parent"})
    );
    assert_eq!(
        call("/bad\nparent", "bad-parent"),
        json!({"version":1,"issue":"parent"})
    );
    assert_eq!(
        call("/bad\0parent", "bad-parent"),
        json!({"version":1,"issue":"parent"})
    );
    let huge = format!("/{}", "a".repeat(4095));
    assert_eq!(
        call(&huge, "too-long-parent"),
        json!({"version":1,"issue":"parent"})
    );
    let long_component = format!("/{}/parent", "a".repeat(256));
    assert_eq!(
        call(&long_component, "component-too-long"),
        json!({"version":1,"issue":"parent"})
    );
}

#[test]
fn create_project_validates_names_and_errors() {
    let root = Root::new("names");
    let parent = root.dir("parent", 0o755);
    let bin = root.dir("bin", 0o755);
    let shell = root.executable("shell/zsh");
    root.executable("bin/codex");
    let paths = vec![bin];
    let call = |name: Value| {
        projects::create(
            &json!({"parent":path_str(&parent), "name":name, "agent":"codex"}),
            &paths,
            Some(shell.as_os_str()),
        )
        .unwrap()
    };

    for name in [
        json!(null),
        json!(3),
        json!(""),
        json!(" "),
        json!("."),
        json!(".."),
        json!("a/b"),
        json!("a\\b"),
        json!("a\0b"),
        json!("a\nb"),
        json!("a\u{7f}b"),
        json!(" lead"),
        json!("trail "),
        json!("tab\t"),
        json!("line\n"),
        json!("a".repeat(256)),
        json!("é".repeat(128)),
        json!(format!("{} ", "a".repeat(254))),
    ] {
        assert_eq!(
            call(name.clone()),
            json!({"version":1,"issue":"name"}),
            "name={name:?}"
        );
    }
    assert_eq!(fs::read_dir(&parent).unwrap().count(), 0);

    // Missing fields map to their own issues.
    let call_spec = |s: Value| projects::create(&s, &paths, Some(shell.as_os_str())).unwrap();
    assert_eq!(
        call_spec(json!({"name":"x", "agent":"codex"})),
        json!({"version":1,"issue":"parent"})
    );
    assert_eq!(
        call_spec(json!({"parent":path_str(&parent), "agent":"codex"})),
        json!({"version":1,"issue":"name"})
    );
    assert_eq!(
        call_spec(json!({"parent":path_str(&parent), "name":"x"})),
        json!({"version":1,"issue":"agent"})
    );
    assert_eq!(
        call_spec(json!({"parent":3, "name":"x", "agent":"codex"})),
        json!({"version":1,"issue":"parent"})
    );
    assert_eq!(
        call_spec(json!({"parent":path_str(&parent), "name":3, "agent":"codex"})),
        json!({"version":1,"issue":"name"})
    );
    assert_eq!(fs::read_dir(&parent).unwrap().count(), 0);

    // The longest legal ASCII component still succeeds.
    let longest = "a".repeat(255);
    let reply = call(json!(longest));
    assert_eq!(reply["path"], format!("{}/{}", path_str(&parent), longest));
    assert_eq!(fs::read_dir(&parent).unwrap().count(), 1);
}

#[test]
fn create_project_rechecks_agent_before_mkdir() {
    let root = Root::new("agents");
    let parent = root.dir("parent", 0o755);
    let bin = root.dir("bin", 0o755);
    let shell = root.executable("shell/zsh");
    let codex = root.executable("bin/codex");
    root.file("bin/opencode", 0o644);
    let paths = vec![bin];
    let call = |agent: Value| {
        projects::create(
            &json!({"parent":path_str(&parent), "name":"project", "agent":agent}),
            &paths,
            Some(shell.as_os_str()),
        )
        .unwrap()
    };

    for agent in [
        json!(null),
        json!(1),
        json!(""),
        json!("bash"),
        json!("Codex"),
    ] {
        assert_eq!(
            call(agent.clone()),
            json!({"version":1,"issue":"agent"}),
            "agent={agent:?}"
        );
    }
    // Known kind that is not installed, including a non-executable binary.
    assert_eq!(call(json!("pi")), json!({"version":1,"issue":"agent"}));
    assert_eq!(
        call(json!("opencode")),
        json!({"version":1,"issue":"agent"})
    );
    // zsh needs an executable SHELL or zsh on PATH.
    let no_zsh = projects::create(
        &spec(&parent, "project", "zsh"),
        &paths,
        Some(OsStr::new("/no/such/zsh")),
    )
    .unwrap();
    assert_eq!(no_zsh, json!({"version":1,"issue":"agent"}));
    assert_eq!(fs::read_dir(&parent).unwrap().count(), 0);

    let listed = projects::info(Some(path_str(&root.0)), &paths, Some(shell.as_os_str())).unwrap();
    assert!(
        listed["agents"]
            .as_array()
            .unwrap()
            .iter()
            .any(|v| v == "codex")
    );
    fs::remove_file(&codex).unwrap();
    assert_eq!(call(json!("codex")), json!({"version":1,"issue":"agent"}));
    assert!(!parent.join("project").exists());

    root.executable("bin/codex");
    let created = call(json!("codex"));
    assert_eq!(created["path"], format!("{}/project", path_str(&parent)));
    let created_zsh = projects::create(
        &spec(&parent, "shell-project", "zsh"),
        &paths,
        Some(shell.as_os_str()),
    )
    .unwrap();
    assert_eq!(
        created_zsh["path"],
        format!("{}/shell-project", path_str(&parent))
    );
    assert!(
        created_zsh["agents"]
            .as_array()
            .unwrap()
            .iter()
            .any(|v| v == "zsh")
    );
}

#[test]
fn create_project_reports_parent_and_permission_issues() {
    let root = Root::new("errors");
    let parent = root.dir("parent", 0o755);
    let bin = root.dir("bin", 0o755);
    let shell = root.executable("shell/zsh");
    root.executable("bin/codex");
    let paths = vec![bin];
    let call = |parent: &str, name: &str| {
        projects::create(
            &json!({"parent":parent, "name":name, "agent":"codex"}),
            &paths,
            Some(shell.as_os_str()),
        )
        .unwrap()
    };

    let missing = root.0.join("missing/child");
    assert_eq!(
        call(path_str(&missing), "project"),
        json!({"version":1,"issue":"parent"})
    );
    assert!(!root.0.join("missing").exists());

    let file = root.file("file", 0o644);
    assert_eq!(
        call(path_str(&file), "project"),
        json!({"version":1,"issue":"parent"})
    );
    assert_eq!(call("", "project"), json!({"version":1,"issue":"parent"}));

    if unsafe { libc::geteuid() } != 0 {
        let readonly = root.dir("readonly", 0o555);
        assert_eq!(
            call(path_str(&readonly), "project"),
            json!({"version":1,"issue":"permission"})
        );
        assert_eq!(fs::read_dir(&readonly).unwrap().count(), 0);
        fs::set_permissions(&readonly, fs::Permissions::from_mode(0o755)).unwrap();

        let closed = root.dir("closed", 0o000);
        assert_eq!(
            call(path_str(&closed), "project"),
            json!({"version":1,"issue":"permission"})
        );
        fs::set_permissions(&closed, fs::Permissions::from_mode(0o755)).unwrap();
    }
    assert_eq!(fs::read_dir(&parent).unwrap().count(), 0);
}
