//! A reviewer shares the user's GitHub identity. Record the agent verdict
//! as a comment. Native protection rules and the merge API remain authoritative.
use super::*;
use nekyia_session::team_space;
use std::os::unix::fs::DirBuilderExt;

fn decisions(state: &Path) -> Result<std::path::PathBuf> {
    let p = state.join("github-decisions");
    if !p.exists() {
        std::fs::DirBuilder::new()
            .mode(0o700)
            .create(&p)
            .or_else(|e| {
                if e.kind() == std::io::ErrorKind::AlreadyExists {
                    Ok(())
                } else {
                    Err(e)
                }
            })
            .map_err(|_| "cannot create decision directory")?;
    }
    if !p.symlink_metadata().is_ok_and(|m| m.is_dir()) {
        return Err("invalid decision directory");
    }
    Ok(p)
}
pub(crate) use team_space::annotate_github as annotate;

fn readiness(pull: &Value) -> &'static str {
    match (
        pull["mergeable"].as_bool(),
        pull["mergeable_state"].as_str(),
    ) {
        (Some(false), _) | (_, Some("dirty")) => "conflict",
        (Some(true), Some("clean")) => "clean",
        (_, Some("behind")) => "behind",
        (None, _) | (_, Some("unknown")) => "pending",
        _ => "blocked",
    }
}

fn current_pull(dir: &Path, row: &Value) -> Result<Value> {
    let g = &row["github"];
    let repo = field(g, "repo")?;
    if origin(dir)? != repo || !sha(field(g, "sha")?) {
        return Err("GitHub assignment repository or SHA changed");
    }
    let n = number(g)?;
    let pull = api(dir, repo, "GET", &format!("/pulls/{n}"), None)?;
    if pull["number"] != n
        || pull["state"] != "open"
        || pull["merged"] == true
        || pull["draft"] == true
        || pull["head"]["sha"] != g["sha"]
        || pull["base"]["ref"] != g["base"]
        || pull["head"]["ref"] != branch(row)?
        || !pull["head"]["repo"]["full_name"]
            .as_str()
            .is_some_and(|s| s.eq_ignore_ascii_case(repo))
    {
        return Err("GitHub PR is closed, a draft, or its branch or commit changed");
    }
    Ok(pull)
}
pub(super) fn verify(dir: &Path, row: &Value, merge: bool) -> Result<Value> {
    let mut pull = current_pull(dir, row)?;
    if merge {
        // A sibling merge temporarily invalidates GitHub's computed status.
        // Retry only reads and revalidate the repository and exact head each time.
        for ms in [450, 1200, 2400] {
            if readiness(&pull) != "pending" {
                break;
            }
            std::thread::sleep(std::time::Duration::from_millis(ms));
            pull = current_pull(dir, row)?;
        }
        match readiness(&pull) {
            "clean" => (),
            "conflict" => {
                return Err(
                    "GitHub conflict. Use status and diff. Request changes and assign reconciliation on the latest default branch. Never force push.",
                );
            }
            "behind" => {
                return Err(
                    "GitHub requires an up-to-date base. Reconcile and review the new head.",
                );
            }
            "pending" => return Err("GitHub is computing mergeability. Check status later."),
            _ => return Err("GitHub merge unavailable. Check CI and required reviews"),
        }
    }
    Ok(pull)
}

fn author(state: &Path, leader: &Value, key: &str) -> Result<Value> {
    let mut row = jobs::read(state, key)?;
    if !leader.is_string()
        || row["leader"] != *leader
        || !row["replacement"].is_null()
        || row["github"]["review"] == true
        || row["github"]["phase"] != "ready"
        || failed(&row)
        || !matches!(row["status"].as_str(), Some("idle" | "done"))
    {
        return Err("need a finished GitHub assignment owned by this lead");
    }
    annotate(state, &mut row);
    if row["github"]["phase"] == "merged" {
        return Err("this task is already merged");
    }
    Ok(row)
}

fn record(state: &Path, row: &Value, decision: &str) -> Result<()> {
    jobs::save(
        &decisions(state)?,
        &json!({"id":id(row)?,"leader":row["leader"],"turn":row["turns"],
        "sha":row["github"]["sha"],"decision":decision}),
    )?;
    // Our macOS and Linux watchers subscribe to the parent, not the ledger.
    // Wake them without racing the author by rewriting their job report.
    // The decision is already durable, so a dropped notification cannot turn
    // a confirmed merge into a retry.
    let _ = team_space::write(&state.join(".github-update"), id(row)?.as_bytes());
    Ok(())
}
fn verdict(dir: &Path, state: &Path, row: &Value, action: &str, role: &str) -> Result<()> {
    let g = &row["github"];
    verify(dir, row, false)?;
    let head = field(g, "sha")?;
    // Revoke an earlier approval before a new review, even if GitHub
    // cannot confirm whether the comment was posted.
    record(state, row, "reviewing")?;
    comment(
        dir,
        g,
        format!("**{}** · {role} · `{head}`", action.replace('_', " ")),
    )?;
    record(state, row, action)
}

fn merge(dir: &Path, state: &Path, row: &Value) -> Result<Value> {
    let g = &row["github"];
    if g["decision"] != "approved" {
        return Err("approval required for this turn and exact PR head");
    }
    verify(dir, row, true)?;
    let fresh = author(state, &row["leader"], id(row)?)?;
    if fresh["turns"] != row["turns"] || fresh["github"] != *g {
        return Err("assignment changed during review");
    }
    let n = number(g)?;
    let result = api(
        dir,
        field(g, "repo")?,
        "PUT",
        &format!("/pulls/{n}/merge"),
        Some(json!({"sha":g["sha"]})),
    )?;
    if result["merged"] != true {
        return Err("GitHub did not confirm the merge");
    }
    record(state, row, "merged")?;
    Ok(json!({"url":g["url"],"merged":true,"sha":result["sha"]}))
}

pub(crate) fn decide(cfg: &Value, args: &Value) -> Result<Value> {
    if cfg["github"] != true || cfg["isolated"] != true {
        return Err("enable GitHub in the team roster first");
    }
    let state = Path::new(field(cfg, "state")?);
    let root = Path::new(field(cfg, "root")?);
    let key = id(args)?;
    let _lock = team_space::lock(state, &format!(".pr-{key}"))?;
    let row = author(state, &cfg["leader"], key)?;
    let g = &row["github"];
    if g["sha"] != field(args, "sha")? {
        return Err("review the current PR head before deciding");
    }
    let action = field(args, "action")?;
    match action {
        "status" => {
            let pull = verify(root, &row, false)?;
            let base = pull["base"]["sha"].as_str().filter(|value| sha(value));
            let status = readiness(&pull);
            Ok(
                json!({"url":g["url"],"sha":g["sha"],"decision":g["decision"],
                "assignmentBase":row["baseCommit"],"currentBase":base,"status":status,
                "canMerge":status=="clean" && g["decision"]=="approved"}),
            )
        }
        "diff" => {
            // Coordinate-only leads cannot run a shell. Show the actual
            // assignment diff by SHA, never the author's mutable checkout.
            verify(root, &row, false)?;
            let base = field(&row, "baseCommit")?;
            if !sha(base) {
                return Err("missing assignment base");
            }
            let head = field(g, "sha")?;
            let patch = git(
                root,
                &[
                    "diff",
                    "--no-color",
                    "--no-ext-diff",
                    "--no-textconv",
                    base,
                    head,
                    "--",
                ],
            )?;
            let start = match args.get("offset") {
                Some(offset) => offset
                    .as_u64()
                    .and_then(|v| usize::try_from(v).ok())
                    .ok_or("invalid diff offset")?,
                None => 0,
            };
            if !patch.is_char_boundary(start) {
                return Err("invalid diff offset");
            }
            let end = patch.floor_char_boundary(patch.len().min(start + 16384));
            Ok(
                json!({"sha":head,"baseCommit":base,"diff":&patch[start..end],"nextOffset":(end<patch.len()).then_some(end)}),
            )
        }
        "approve" | "changes_requested" => {
            let decision = if action == "approve" {
                "approved"
            } else {
                action
            };
            verdict(root, state, &row, decision, "orchestrator")?;
            Ok(json!({"decision":decision,"sha":g["sha"],"url":g["url"]}))
        }
        "merge" => merge(root, state, &row),
        _ => Err("unsupported GitHub decision"),
    }
}

pub(super) fn submit(dir: &Path, state: &Path, row: &mut Value) -> Result<()> {
    let author_id = field(row, "reviewOf")?.to_owned();
    let key = author_id.as_str();
    if !jobs::safe_id(key) || key == id(row)? {
        return Err("invalid reviewer");
    }
    let _lock = team_space::lock(state, &format!(".pr-{key}"))?;
    let source = author(state, &row["leader"], key)?;
    if source["turns"] != row["reviewedTurn"]
        || source["github"]["sha"] != row["github"]["sha"]
        || source["github"]["number"] != row["github"]["number"]
    {
        return Err("author updated the PR. Request a fresh review");
    }
    let action = match row["outcome"]["verdict"].as_str() {
        Some("approved") if !failed(row) => "approved",
        Some("changes_requested") => "changes_requested",
        _ => "inconclusive",
    };
    verdict(
        dir,
        state,
        &source,
        action,
        &format!("{} reviewer", field(row, "profile")?),
    )?;
    row["github"]["phase"] = json!(action);
    if action == "approved" && row["github"]["mergeOnApproval"] == true {
        let current = author(state, &row["leader"], key)?;
        merge(dir, state, &current)?;
        row["github"]["phase"] = json!("merged");
    }
    Ok(())
}
