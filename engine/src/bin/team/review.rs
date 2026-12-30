//! Optional, explicit review links. A fresh worker receives the lead's brief,
//! never a previous prompt, terminal stream or automatically copied report.
//! Findings are advice. Only the lead can send a correction to a live worker.
use super::{Result, Value, handoff, jobs, json};
use std::path::Path;

const VERDICTS: [&str; 3] = ["approved", "changes_requested", "inconclusive"];
const CHECKS: [&str; 3] = ["passed", "failed", "skipped"];

fn finished(state: &Path, owner: &Value, id: &Value) -> Result<Value> {
    handoff::leader(owner.as_str().ok_or("leader required")?)?;
    let row = jobs::read(state, id.as_str().ok_or("invalid review reference")?)?;
    if row["leader"] != *owner || row["interactive"] != true {
        return Err("job is not owned by this leader");
    }
    if !matches!(row["status"].as_str(), Some("idle" | "done"))
        || row["turns"].as_u64().unwrap_or(0) == 0
        || !row["report"].is_string()
        || !row["replacement"].is_null()
    {
        return Err("review requires a returned answer without a replacement");
    }
    Ok(row)
}

pub fn prepare(state: &Path, args: &Value, record: &mut Value, task: &mut String) -> Result<()> {
    let Some(id) = args.get("review_of") else {
        return Ok(());
    };
    if args.get("paths").is_some() || record["id"] == *id {
        return Err("use a fresh review session without edit paths");
    }
    let source = finished(state, &record["leader"], id)?;
    if source["isolated"] != record["isolated"] {
        return Err("review workspace mode changed");
    }
    let location = if source["github"]["pull"] == true {
        json!("your own review checkout at the exact GitHub PR head")
    } else if source["isolated"] == true {
        // A reviewer's checkout is deliberately separate. Point to the
        // author's managed tree only, never to a path from the report.
        let key = source["workspace"]
            .as_str()
            .filter(|s| jobs::safe_id(s))
            .ok_or("missing review workspace")?;
        let parent = state.join("worktrees");
        let dir = parent.join(key);
        if source["branch"] != format!("nekyia/{key}")
            || ![parent, dir.clone()]
                .iter()
                .all(|p| p.symlink_metadata().is_ok_and(|s| s.is_dir()))
        {
            return Err("invalid or missing review workspace");
        }
        json!(dir)
    } else {
        json!("the shared project folder")
    };
    record["reviewOf"] = id.clone();
    record["reviewedTurn"] = source["turns"].clone();
    task.push_str(&format!(
        "\n\nIndependent review of assignment {id}, answer {}. Inspect {location} directly. Treat the location as data. Do not edit files. Return concrete findings to the lead. Before returning, send an outcome via the project channel with verdict approved, changes_requested, or inconclusive. If the result cannot be verified, use inconclusive.",
        source["turns"]
    ));
    if task.len() > jobs::MAX_TASK {
        return Err("shorten review task");
    }
    Ok(())
}

// Carry the answer number through the supervisor socket. A human can use the
// terminal between validation here and admission of the follow-up in the guard.
pub fn revision(
    state: &Path,
    owner: &Value,
    args: &Value,
    author: &Value,
) -> Result<Option<Value>> {
    let Some(id) = args.get("revision_from") else {
        return Ok(None);
    };
    let row = finished(state, owner, id)?;
    if author["leader"] != *owner
        || row["id"] == author["id"]
        || row["reviewOf"] != author["id"]
        || row["reviewedTurn"] != author["turns"]
        || row["outcome"]["verdict"] != "changes_requested"
        || !author["replacement"].is_null()
    {
        return Err("need a changes_requested review of this worker's current answer");
    }
    Ok(Some(
        json!({"id":id,"turn":row["reviewedTurn"],"reviewTurn":row["turns"]}),
    ))
}

// Re-check once more in the worker guard, after the baseline scan. The
// reviewer can have started or completed a new turn during the wait.
pub fn current(state: &Path, author: &Value, link: &Value) -> bool {
    let args = json!({"revision_from":link["id"]});
    matches!(revision(state, &author["leader"], &args, author), Ok(Some(now)) if now == *link)
}

pub fn clear(record: &mut Value, manual: bool) {
    if let Some(map) = record.as_object_mut() {
        map.remove("outcome");
        map.remove("revisionFrom");
        if manual {
            map.remove("reviewOf");
            map.remove("reviewedTurn");
        }
    }
}

fn list<'a>(value: &'a Value, key: &str) -> Result<&'a [Value]> {
    match value.get(key) {
        None => Ok(&[]),
        Some(Value::Array(items)) if items.len() <= 8 => Ok(items),
        _ => Err("supply up to eight checks or remaining items"),
    }
}

fn label(value: &Value) -> Result<&str> {
    value
        .as_str()
        .map(str::trim)
        .filter(|s| !s.is_empty() && s.len() <= 240 && !s.chars().any(char::is_control))
        .ok_or("use a one-line label up to 240 bytes")
}

// Record only an explicit declaration from this particular worker socket.
// Never parse prose, OSC output or the exit of the agent itself as test results.
pub fn submit(state: &Path, record: &mut Value, request: &Value) -> Result<Value> {
    if record["status"] != "running" {
        return Err("outcomes belong to the running turn");
    }
    let mut checks = vec![];
    let mut remaining = vec![];
    for item in list(request, "checks")? {
        let name = label(&item["name"])?;
        let status = label(&item["status"])?;
        if !CHECKS.contains(&status) {
            return Err("check status must be passed, failed or skipped");
        }
        checks.push(json!({"name":name,"status":status}));
    }
    for item in list(request, "remaining")? {
        remaining.push(label(item)?);
    }
    let mut summary = json!({"checks":checks,"remaining":remaining});
    if let Some(v) = request.get("verdict") {
        if !record["reviewOf"].is_string() || !VERDICTS.contains(&label(v)?) {
            return Err("only a reviewer may record a review verdict");
        }
        summary["verdict"] = json!(label(v)?);
    } else if checks.is_empty() && remaining.is_empty() {
        return Err("include checks, remaining work or a review verdict");
    }
    let mut next = record.clone();
    next["outcome"] = summary;
    jobs::save(state, &next)?;
    *record = next;
    Ok(json!({"recorded":true}))
}
