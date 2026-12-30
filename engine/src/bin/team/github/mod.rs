//! Opt-in publication for ordinary orchestration. A GitHub issue is the
//! task's stable number before the first diff exists. Convert that issue to a
//! PR, keeping its discussion. Never publish prompts or raw terminal output.
mod review;
mod snapshot;
mod transport;

use super::{Result, Value, jobs, json};
pub(super) use review::{annotate, decide};
use std::path::Path;
use transport::{api, git, origin};

pub(super) fn check_origin(root: &Path) -> Result<()> {
    origin(root).map(|_| ())
}

const HELP: &str = "GitHub delivery is on. Give each task a short public title and narrow paths. Check get_result.github for the issue/PR, phase and sha. Inspect github_task diff before github_task approve then merge, or spawn a reviewer with review_of and optionally merge_on_approval. Return changes_requested to the author using revision_from. Never bypass a failed check, blocked publication or GitHub protection.";
pub(super) fn describe(team: &mut Value, cfg: &Value) {
    if cfg["github"] == true {
        team["github"] = json!(true);
        team["githubInstructions"] = json!(HELP);
    }
}

fn field<'a>(v: &'a Value, key: &str) -> Result<&'a str> {
    v[key]
        .as_str()
        .filter(|s| !s.is_empty())
        .ok_or("missing GitHub task field")
}
fn sha(s: &str) -> bool {
    s.len() == 40 && s.bytes().all(|b| b.is_ascii_hexdigit())
}
fn id(row: &Value) -> Result<&str> {
    field(row, "id").and_then(|s| {
        if jobs::safe_id(s) {
            Ok(s)
        } else {
            Err("invalid assignment")
        }
    })
}
fn number(g: &Value) -> Result<u64> {
    g["number"]
        .as_u64()
        .filter(|n| *n > 0)
        .ok_or("missing issue number")
}
fn workspace(row: &Value) -> Result<&str> {
    if row["resumedWorkspace"] == true {
        let original = field(row, "workspace")?;
        if !jobs::safe_id(original) || row["retryOf"] != original || original == id(row)? {
            return Err("invalid GitHub continuation");
        }
        Ok(original)
    } else {
        id(row)
    }
}

fn branch(row: &Value) -> Result<&str> {
    let b = field(row, "branch")?;
    let key = workspace(row)?;
    if b != format!("nekyia/{key}") {
        return Err("unexpected GitHub branch");
    }
    Ok(b)
}
fn public_title(row: &Value) -> String {
    let title = row["title"].as_str().unwrap_or_default().trim();
    let safe = !title.is_empty()
        && ![
            "token",
            "secret",
            "password",
            "://",
            "ghp_",
            "github_pat_",
            "sk-",
            "bearer ",
            "/users/",
            "/home/",
            "@",
        ]
        .iter()
        .any(|key| title.to_lowercase().contains(key));
    let title = if safe { title } else { "Worker assignment" };
    format!("[NEKYIA] {title}")
}

fn comment(dir: &Path, g: &Value, body: String) -> Result<()> {
    api(
        dir,
        field(g, "repo")?,
        "POST",
        &format!("/issues/{}/comments", number(g)?),
        Some(json!({"body":body})),
    )?;
    Ok(())
}

// A blocked first turn has created an issue and branch but never published a diff.
pub(super) fn can_continue(row: &Value) -> bool {
    let g = &row["github"];
    row["blocker"] == "limit"
        && row["turns"] == 1
        && row["id"] == row["workspace"]
        && row["retryOf"].is_null()
        && row["reviewOf"].is_null()
        && g["phase"] == "blocked"
        && g["pull"].is_null()
        && g["review"].is_null()
        && g["sha"] == row["baseCommit"]
        && g["sha"].as_str().is_some_and(sha)
        && branch(row).is_ok()
        && number(g).is_ok()
}

pub(super) fn verify_continuation(dir: &Path, row: &Value) -> Result<()> {
    let g = &row["github"];
    let repo = field(g, "repo")?;
    let previous = field(g, "sha")?;
    let reference = format!("refs/heads/{}", branch(row)?);
    if origin(dir)? != repo
        || git(dir, &["rev-parse", "HEAD"])? != previous
        || git(
            dir,
            &["ls-remote", "--exit-code", "--refs", "origin", &reference],
        )? != format!("{previous}\t{reference}")
    {
        return Err("GitHub task changed before handoff");
    }
    let n = number(g)?;
    let issue = api(dir, repo, "GET", &format!("/issues/{n}"), None)?;
    if number(&issue)? != n || issue["state"] != "open" || !issue["pull_request"].is_null() {
        return Err("GitHub issue changed before handoff");
    }
    comment(
        dir,
        g,
        format!(
            "**Task continued** · {} · same branch",
            field(row, "profile")?
        ),
    )
}

pub(super) fn configure(
    cfg: &Value,
    prior: Option<&Value>,
    state: &Path,
    args: &Value,
    row: &mut Value,
    task: &mut String,
) -> Result<()> {
    if args.get("merge_on_approval").is_some()
        && (args["merge_on_approval"].as_bool().is_none()
            || !args["review_of"].is_string()
            || cfg["github"] != true)
    {
        return Err("merge_on_approval requires a GitHub review assignment");
    }
    if cfg["github"] != true {
        return Ok(());
    }
    if cfg["isolated"] != true
        || !cfg["leader"].is_string()
        || cfg.get("swarmMinutes").is_some()
        || args.get("base_commit").is_some()
    {
        return Err("GitHub tasks require a new isolated team checkout from the remote base");
    }
    let mut g = json!({"phase":"starting"});
    if args["resume_workspace"] == true {
        let source = prior
            .filter(|r| {
                can_continue(r)
                    && r["status"] == "done"
                    && r["paths"] == row["paths"]
                    && r["workspace"] == row["workspace"]
                    && r["branch"] == row["branch"]
            })
            .ok_or("only an unpublished first-turn GitHub limit can resume the task branch")?;
        g = source["github"].clone();
        g["phase"] = json!("continuing");
        row["baseCommit"] = source["baseCommit"].clone();
    }
    if let Some(author) = row["reviewOf"].as_str() {
        let original = jobs::read(state, author)?;
        let source = &original["github"];
        if source["phase"] != "ready"
            || original["turns"] != row["reviewedTurn"]
            || original["leader"] != row["leader"]
        {
            return Err("wait for an open GitHub PR from this author");
        }
        g = source.clone();
        g["review"] = json!(true);
        g["phase"] = json!("reviewing");
        g["mergeOnApproval"] = json!(args["merge_on_approval"] == true);
        let base = field(&original, "baseCommit")?;
        if !sha(base) {
            return Err("missing PR base");
        }
        task.push_str(&format!(" Review GitHub PR #{} at commit {} against base {base}. Use git diff {base} HEAD. NEKYIA posts the verdict. Do not edit, push, or merge manually.",number(&g)?,field(&g,"sha")?));
    } else {
        task.push_str("\nNEKYIA publishes this isolated task on GitHub. Edit only the requested files. Do not stage, commit, push, change branches, or create a PR yourself. Report blockers and failed checks before finishing.");
    }
    if task.len() > jobs::MAX_TASK {
        return Err("shorten GitHub task");
    }
    row["github"] = g;
    Ok(())
}

fn fetch(root: &Path, reference: &str) -> Result<String> {
    let listing = git(root, &["ls-remote", "--refs", "origin", reference])?;
    if listing.is_empty() {
        return Err(
            "Branch missing on GitHub. Check the branch name or push the first commit to the default branch",
        );
    }
    let (commit, name) = listing.split_once('\t').ok_or("missing GitHub branch")?;
    if name != reference || !sha(commit) {
        return Err("invalid GitHub branch tip");
    }
    git(
        root,
        &[
            "fetch",
            "--no-tags",
            "--no-write-fetch-head",
            "--no-recurse-submodules",
            "origin",
            commit,
        ],
    )?;
    Ok(commit.into())
}

// Called by the job supervisor, never on the MCP request loop.
pub(super) fn begin(root: &Path, state: &Path, row: &mut Value) -> Result<()> {
    if row.get("github").is_none() {
        return Ok(());
    }
    let repo = origin(root)?;
    if row["github"]["review"] == true {
        let g = &row["github"];
        if g["repo"] != repo {
            return Err("review repository changed");
        }
        let source = jobs::read(state, field(row, "reviewOf")?)?;
        review::verify(root, &source, false)?;
        let commit = fetch(root, &format!("refs/heads/{}", branch(&source)?))?;
        if g["sha"] != commit {
            return Err("PR head changed before review");
        }
        comment(
            root,
            g,
            format!(
                "**Review started** · {} · `{}`",
                field(row, "profile")?,
                &commit[..12]
            ),
        )?;
        row["baseCommit"] = json!(commit);
    } else {
        let info = api(root, &repo, "GET", "", None)?;
        let base = field(&info, "default_branch")?;
        if !field(&info, "full_name")?.eq_ignore_ascii_case(&repo)
            || info["has_issues"] == false
            || info["archived"] == true
            || info["permissions"]["push"] == false
        {
            return Err("GitHub requires an active origin with Issues and push permission");
        }
        let reference = format!("refs/heads/{base}");
        git(root, &["check-ref-format", &reference])?;
        let commit = fetch(root, &reference)?;
        let topic = branch(row)?.to_owned();
        let result = api(
            root,
            &repo,
            "POST",
            "/issues",
            Some(json!({
                "title": public_title(row),
                "body":format!("**Task started** · {}\n\nBranch `{topic}` → `{base}`\n\nTask `{}`",field(row,"profile")?,id(row)?)
            })),
        )?;
        let n = number(&result)?;
        row["github"] = json!({"repo":repo,"base":base,"number":n,"sha":commit,"phase":"working","url":format!("https://github.com/{repo}/issues/{n}")});
        row["baseCommit"] = json!(commit);
        jobs::save(state, row)?;
        let reference = format!("refs/heads/{topic}");
        let created = api(
            root,
            &repo,
            "POST",
            "/git/refs",
            Some(json!({"ref":reference,"sha":commit})),
        )?;
        if created["ref"] != reference || created["object"]["sha"] != commit {
            return Err("GitHub did not confirm the task branch");
        }
    }
    jobs::save(state, row)
}

fn failed(row: &Value) -> bool {
    row["blocker"].is_string()
        || row["outcome"]["checks"]
            .as_array()
            .is_some_and(|checks| checks.iter().any(|c| c["status"] == "failed"))
}

fn report(dir: &Path, state: &Path, row: &mut Value) -> Result<()> {
    let g = &row["github"];
    let repo = field(g, "repo")?.to_owned();
    if origin(dir)? != repo {
        return Err("GitHub origin changed during the task");
    }
    if g["review"] == true {
        return review::submit(dir, state, row);
    }
    let n = number(g)?;
    let topic = branch(row)?.to_owned();
    let previous = field(g, "sha")?.to_owned();
    let has_pr = g["pull"] == true;
    let turn = row["turns"].as_u64().ok_or("missing task turn")?;
    if failed(row) {
        comment(
            dir,
            g,
            format!(
                "**Blocked** · turn {turn}. The worker reported a blocker or a failed check. Waiting for correction."
            ),
        )?;
        row["github"]["phase"] = json!("blocked");
        return Ok(());
    }
    if has_pr {
        review::verify(dir, row, false)?;
    }
    let commit =
        snapshot::commit_excluding(dir, &topic, &previous, &row["paths"], &row["managedPaths"])?;
    if !sha(&commit) {
        return Err("invalid snapshot");
    }
    if commit == previous && !has_pr {
        comment(
            dir,
            g,
            format!("**Completed** · turn {turn}. No file changes."),
        )?;
        api(
            dir,
            &repo,
            "PATCH",
            &format!("/issues/{n}"),
            Some(json!({"state":"closed"})),
        )?;
        row["github"]["phase"] = json!("no_changes");
        return Ok(());
    }
    if commit != previous {
        // An ordinary, explicit single-ref push. Never update the base or
        // force a divergent remote head. The commit was made on this branch.
        let reference = format!("refs/heads/{topic}");
        let tip = git(
            dir,
            &["ls-remote", "--exit-code", "--refs", "origin", &reference],
        )?;
        if tip != format!("{previous}\t{reference}") {
            return Err("GitHub task branch changed before publication");
        }
        if origin(dir)? != repo {
            return Err("GitHub destination changed");
        }
        git(
            dir,
            &[
                "push",
                "--no-follow-tags",
                "origin",
                &format!("{commit}:refs/heads/{topic}"),
            ],
        )?;
        row["github"]["sha"] = json!(commit);
    }
    if !has_pr {
        let result = api(
            dir,
            &repo,
            "POST",
            "/pulls",
            Some(json!({"issue":n,"head":topic,"base":row["github"]["base"],"draft":false})),
        )?;
        if number(&result)? != n {
            return Err("GitHub PR was not confirmed. Check the issue");
        }
        row["github"]["pull"] = json!(true);
        row["github"]["url"] = json!(format!("https://github.com/{repo}/pull/{n}"));
    }
    review::verify(dir, row, false)?;
    let checks = row["outcome"]["checks"]
        .as_array()
        .map_or(&[][..], Vec::as_slice);
    let passed = checks
        .iter()
        .filter(|check| check["status"] == "passed")
        .count();
    let summary = if checks.is_empty() {
        "No worker checks reported.".to_string()
    } else {
        format!("Worker checks passed {passed}/{}.", checks.len())
    };
    comment(
        dir,
        &row["github"],
        format!(
            "**Ready for review** · turn {turn} · {}\n\n{summary}",
            &commit[..12]
        ),
    )?;
    row["github"]["phase"] = json!("ready");
    Ok(())
}

// Keep the holder responsive while pushing. During publication the slot
// remains busy and the original answer is already durable.
pub(super) struct Publication(std::thread::JoinHandle<Value>);
impl Publication {
    pub fn start(state: &Path, row: &mut Value, managed: &Value) -> Result<Self> {
        let mut snapshot = row.clone();
        snapshot["managedPaths"] = managed.clone();
        let state = state.to_owned();
        let cwd = state.join("worktrees").join(workspace(row)?);
        row["status"] = json!("running");
        row["github"]["phase"] = json!("publishing");
        jobs::save(&state, row)?;
        Ok(Self(std::thread::spawn(move || {
            if let Err(err) = report(&cwd, &state, &mut snapshot) {
                let g = &snapshot["github"];
                if origin(&cwd).ok().as_deref() == g["repo"].as_str() {
                    let _ = comment(&cwd, g, "**Needs attention** · publication or review could not be confirmed. Check NEKYIA before retrying.".into());
                }
                snapshot["github"]["error"] = json!(err);
                snapshot["github"]["phase"] = json!("error");
            }
            snapshot["github"].take()
        })))
    }
    pub fn ready(&self) -> bool {
        self.0.is_finished()
    }
    pub fn finish(self, state: &Path, row: &mut Value) -> Result<()> {
        row["github"] = self
            .0
            .join()
            .map_err(|_| "GitHub publication interrupted")?;
        if row["github"]["phase"] == "error" {
            row["blocker"] = json!("other");
        }
        row["status"] = json!("idle");
        jobs::save(state, row)
    }
}

pub(super) fn stopped(root: &Path, row: &mut Value) {
    let g = &row["github"];
    if matches!(g["phase"].as_str(), Some("working" | "reviewing")) {
        let message = if row["status"] == "cancelled" {
            "**Cancelled**"
        } else {
            "**Worker stopped** · check NEKYIA for details."
        };
        if origin(root).ok().as_deref() == g["repo"].as_str()
            && comment(root, g, message.into()).is_ok()
        {
            row["github"]["phase"] = json!("stopped");
        }
    }
}
