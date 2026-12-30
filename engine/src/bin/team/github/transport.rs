//! Bound both the runtime and the amount of client output. Keep CLI diagnostics,
//! environment and repository contents out of worker reports.
use super::{Result, Value};
use std::io::{Read, Write};
use std::os::unix::process::CommandExt;
use std::path::Path;
use std::process::{Command, Stdio};
use std::time::{Duration, Instant};

pub(super) fn run(
    mut command: Command,
    input: Option<&Value>,
    error: &'static str,
) -> Result<Vec<u8>> {
    const CAP: u64 = 1024 * 1024;
    command
        .env("GIT_TERMINAL_PROMPT", "0")
        .env("GH_PROMPT_DISABLED", "1")
        .env("GH_NO_UPDATE_NOTIFIER", "1")
        .env("GH_HOST", "github.com")
        .env_remove("GH_REPO")
        .stdin(if input.is_some() {
            Stdio::piped()
        } else {
            Stdio::null()
        })
        .stdout(Stdio::piped())
        .stderr(Stdio::null())
        .process_group(0);
    let mut child = command.spawn().map_err(|_| error)?;
    if let Some(body) = input {
        // Request bodies are small, generated metadata, never a transcript.
        if child
            .stdin
            .take()
            .unwrap()
            .write_all(body.to_string().as_bytes())
            .is_err()
        {
            let _ = child.kill();
            let _ = child.wait();
            return Err(error);
        }
    }
    let out = child.stdout.take().unwrap();
    let (tx, rx) = std::sync::mpsc::channel();
    std::thread::spawn(move || {
        let mut data = Vec::new();
        if out.take(CAP + 1).read_to_end(&mut data).is_ok() && data.len() <= CAP as usize {
            let _ = tx.send(data);
        }
    });
    let start = Instant::now();
    loop {
        match child.try_wait() {
            Ok(Some(status)) if status.success() => {
                return rx.recv_timeout(Duration::from_secs(1)).map_err(|_| error);
            }
            Ok(Some(_)) => return Err(error),
            Ok(None) if start.elapsed() < Duration::from_secs(35) => {
                std::thread::sleep(Duration::from_millis(25))
            }
            _ => {
                // This command owns a process group separate from the terminal.
                unsafe {
                    libc::killpg(child.id() as i32, libc::SIGKILL);
                }
                let _ = child.wait();
                return Err(
                    "GitHub operation timed out. Check the issue and branch before retrying",
                );
            }
        }
    }
}

pub(super) fn git(dir: &Path, args: &[&str]) -> Result<String> {
    let mut c = Command::new("/usr/bin/git");
    c.current_dir(dir).args([
        "-c",
        "push.followTags=false",
        "-c",
        "push.recurseSubmodules=no",
    ]);
    if matches!(args.first(), Some(&("ls-remote" | "fetch" | "push"))) {
        // gh already authenticates the GitHub API calls. Use that same host
        // sign-in for HTTPS without modifying the user's Git configuration.
        c.args([
            "-c",
            "credential.https://github.com.helper=!gh auth git-credential",
        ]);
    }
    c.args(args);
    let bytes = run(
        c,
        None,
        "GitHub Git operation failed. Check origin, permissions and branch history",
    )?;
    Ok(String::from_utf8(bytes)
        .map_err(|_| "invalid Git output")?
        .trim()
        .into())
}

fn repository(url: &str) -> Result<&str> {
    const INVALID: &str = "GitHub teams require a single github.com origin (HTTPS or SSH)";
    let path = [
        "https://github.com/",
        "git@github.com:",
        "ssh://git@github.com/",
    ]
    .iter()
    .find_map(|prefix| url.strip_prefix(prefix))
    .ok_or(INVALID)?;
    let slug = path.strip_suffix(".git").unwrap_or(path);
    let (owner, repo) = slug.split_once('/').ok_or(INVALID)?;
    if [owner, repo].iter().any(|v| {
        v.is_empty()
            || v.len() > 100
            || matches!(*v, "." | "..")
            || !v
                .bytes()
                .all(|b| b.is_ascii_alphanumeric() || b"-_.".contains(&b))
    }) {
        return Err(INVALID);
    }
    Ok(slug)
}

pub(super) fn origin(dir: &Path) -> Result<String> {
    let url = git(dir, &["remote", "get-url", "--all", "origin"])
        .map_err(|_| "Connect this project to GitHub as origin or open a clone of the repository before starting workers")?;
    let push = git(dir, &["remote", "get-url", "--push", "--all", "origin"])
        .map_err(|_| "Check the GitHub push URL for origin on the project host")?;
    let repo = repository(&url)?;
    if repository(&push)? != repo {
        return Err("GitHub push and fetch destinations differ");
    }
    Ok(repo.to_owned())
}

pub(super) fn api(
    dir: &Path,
    repo: &str,
    method: &str,
    suffix: &str,
    body: Option<Value>,
) -> Result<Value> {
    if repository(&format!("https://github.com/{repo}.git"))? != repo {
        return Err("invalid repository");
    }
    let mut c = Command::new("gh");
    c.current_dir(dir).args([
        "api",
        "--hostname",
        "github.com",
        "--method",
        method,
        &format!("repos/{repo}{suffix}"),
    ]);
    if body.is_some() {
        c.args(["--input", "-"]);
    }
    let output = run(
        c,
        body.as_ref(),
        "GitHub request failed. Check gh authentication and permissions on the project host",
    )?;
    serde_json::from_slice(&output).map_err(|_| "unconfirmed GitHub response")
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn only_unambiguous_github_origins() {
        for origin in [
            "https://github.com/acme/app.git",
            "git@github.com:acme/app",
            "ssh://git@github.com/acme/app.git",
        ] {
            assert_eq!(repository(origin), Ok("acme/app"));
        }
        for origin in [
            "https://token@github.com/acme/app",
            "https://github.com/../app",
            "git@github.com:a/b/c",
            "file:///tmp/x",
            "https://github.com/a/b\nhttps://github.com/c/d",
            "https://github.com.example/a/b",
            "https://github.com/a/repo?x",
        ] {
            assert!(repository(origin).is_err());
        }
    }
}
