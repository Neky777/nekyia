// Restart and reassignment are explicit. Terminal contents are never instructions.
use super::*;
use nekyia_session::team_space;
use std::os::unix::fs::MetadataExt;

#[path = "transfer.rs"]
mod transfer;

const MAX_OPTIONS: usize = 24;

#[path = "fallback.rs"]
mod fallback;

fn settle(record: &mut Value) {
    let replied =
        record["status"] == "idle" && record["report"].is_string() && !publication_pending(record);
    record["status"] = if replied {
        json!("done")
    } else {
        json!("interrupted")
    };
    if !replied {
        record["failure"] = json!("worker_interrupted");
    }
    record["finished"] = json!(team_space::now());
    terminal::attention::clear(record);
    if let Some(fields) = record.as_object_mut() {
        fields.remove("preview");
    }
}

pub(super) fn ended(dir: &Path, id: &str) {
    if let Ok(mut record) = read(dir, id)
        && matches!(record["status"].as_str(), Some("running" | "idle"))
    {
        settle(&mut record);
        let _ = save(dir, &record);
    }
}

// A crash can leave a lease file without its kernel lock. Never make that
// inference from a quiet terminal, a failed read, or a missing legacy lease.
pub(super) fn reconcile(dir: &Path, owner: &str) -> Result<()> {
    for entry in fs::read_dir(dir)
        .map_err(|_| "cannot list worker leases")?
        .flatten()
    {
        let name = entry.file_name();
        let Some(id) = name
            .to_str()
            .and_then(|n| n.strip_prefix(".live-"))
            .filter(|v| safe_id(v))
        else {
            continue;
        };
        let Ok(file) = OpenOptions::new()
            .read(true)
            .custom_flags(libc::O_NOFOLLOW | libc::O_NONBLOCK)
            .open(entry.path())
        else {
            continue;
        };
        let Ok(meta) = file.metadata() else { continue };
        if !meta.is_file()
            || meta.uid() != unsafe { libc::geteuid() }
            || meta.nlink() != 1
            || file.try_lock().is_err()
        {
            continue;
        }
        let Ok(mut record) = read(dir, id) else {
            continue;
        };
        if record["leader"] != owner {
            continue;
        }
        if matches!(record["status"].as_str(), Some("idle" | "running")) {
            settle(&mut record);
            save(dir, &record)?;
        }
        if entry
            .path()
            .symlink_metadata()
            .is_ok_and(|m| m.dev() == meta.dev() && m.ino() == meta.ino())
        {
            let _ = fs::remove_file(entry.path());
        }
    }
    Ok(())
}

fn owned(record: &Value, owner: &str) -> bool {
    record["leader"] == owner && record["interactive"] == true
}

// A publication writes the remote branch or PR before the local record can
// commit its phase. If its holder disappears first, replaying it could duplicate
// that external effect. Make the uncertainty visible and require manual review.
fn publication_pending(record: &Value) -> bool {
    record["github"]["phase"] == "publishing"
}

fn retryable(record: &Value) -> bool {
    !publication_pending(record)
        && (matches!(record["status"].as_str(), Some("failed" | "interrupted"))
            || (record["status"] == "done" && record["blocker"].is_string()))
}

pub(super) fn transferable(record: &Value) -> bool {
    !publication_pending(record)
        && (retryable(record) || matches!(record["status"].as_str(), Some("done" | "blocked")))
}

fn reason(record: &Value) -> &'static str {
    match record["blocker"].as_str() {
        Some("limit") => "limit",
        Some("access") => "access",
        Some("connection") => "connection",
        Some(_) => "other",
        None => match record["status"].as_str() {
            Some("failed") if record["failure"] == "cli_closed" => "cli_closed",
            Some("failed") => "worker_failed",
            Some("interrupted") => "worker_interrupted",
            Some("done") => "done",
            _ => "blocked",
        },
    }
}

impl Team {
    pub(super) fn recovery_owner(&self) -> Result<&str> {
        let owner = self.cfg["leader"]
            .as_str()
            .filter(|v| handoff::leader(v).is_ok())
            .ok_or("leader required")?;
        if self.generation != handoff::token(self.state(), owner)? {
            return Err("orchestrator is restarting");
        }
        Ok(owner)
    }

    // Only the holder knows about pending input. Never probe or release it.
    // Reaping/reconciliation removes a finished lease. Fail closed on an
    // unreadable entry or a lease still in the process of being released.
    pub(super) fn open_or_pending(&self, id: &str, record: &Value) -> bool {
        self.live.contains_key(id)
            || (!record["draft"].is_null() && record["draft"] != false)
            || !fs::symlink_metadata(handoff::lease(self.state(), id))
                .is_err_and(|e| e.kind() == io::ErrorKind::NotFound)
    }

    // Only trust this for the same interactive owner with a retryable terminal
    // record, no replacement and no live, draft or lease evidence. A stale
    // running/idle record without a lease is not retryable: reconcile settles
    // real crashes; a missing lease alone is not proof the worker is gone.
    pub(super) fn closed_for_retry(&self, id: &str, record: &Value) -> bool {
        let Some(owner) = self.cfg["leader"].as_str() else {
            return false;
        };
        owned(record, owner)
            && record["replacement"].is_null()
            && retryable(record)
            && !self.open_or_pending(id, record)
    }

    pub(super) fn reassign(&mut self, args: &Value) -> Result<Value> {
        self.replace_assignment(args, false)
    }

    pub(super) fn transfer(&mut self, args: &Value) -> Result<Value> {
        self.replace_assignment(args, true)
    }

    fn replace_assignment(&mut self, args: &Value, handoff_task: bool) -> Result<Value> {
        if args.as_object().is_none_or(|map| {
            map.keys().any(|k| {
                !(matches!(k.as_str(), "id" | "task" | "profile" | "title" | "paths")
                    || (!handoff_task && k == "base_commit")
                    || (handoff_task
                        && matches!(
                            k.as_str(),
                            "context" | "include_report" | "resume_workspace"
                        )))
            })
        }) {
            return Err(if handoff_task {
                "invalid handoff arguments"
            } else {
                "invalid reassignment"
            });
        }
        let id = args["id"]
            .as_str()
            .filter(|v| safe_id(v))
            .ok_or("invalid job ID")?;
        let owner = self.recovery_owner()?;
        // Both tools must check and publish the same link under one lock.
        let _lock = team_space::lock(self.state(), ".reassign-lock")?;
        let prior = read(self.state(), id)?;
        if !owned(&prior, owner) {
            return Err("job is not owned by this leader");
        }
        if self.open_or_pending(id, &prior) {
            return Err("worker is still open; review its progress and any draft first");
        }
        if !prior["replacement"].is_null() {
            return Err("already reassigned; inspect replacement in get_result");
        }
        if publication_pending(&prior) {
            return Err("publication was interrupted; inspect the GitHub task before retrying");
        }
        if handoff_task && !transferable(&prior) {
            return Err("only closed done, blocked, failed or interrupted jobs can be handed off");
        }
        if !handoff_task && !retryable(&prior) {
            return Err(
                "only failed, interrupted or explicitly blocked assignments can be reassigned",
            );
        }
        if args["profile"]
            .as_str()
            .is_none_or(|p| !self.roster.slots.iter().any(|s| s.id == p))
        {
            return Err("select an exact profile from get_team");
        }
        let assignment = handoff_task
            .then(|| transfer::assignment(args, &prior, self.cfg["isolated"] == true))
            .transpose()?;
        self.start_assignment(assignment.as_ref().unwrap_or(args), false, Some(prior))
    }

    // Do not expose a link to another leader, even from a malformed record.
    fn recovery_link(&self, row: &Value, key: &str, owner: &str) -> Option<String> {
        let id = row[key].as_str().filter(|v| safe_id(v))?;
        let target = read(self.state(), id).ok()?;
        owned(&target, owner).then(|| id.to_owned())
    }

    pub(super) fn recovery_options(&self) -> Result<Value> {
        let owner = self.recovery_owner()?;
        let mut recent = std::collections::BTreeMap::new();
        let mut truncated = false;
        // Bound retained data while filtering by owner before ranking. Live
        // blockers and recoverable failures take precedence over clean exits.
        for entry in fs::read_dir(self.state()).map_err(|_| "cannot list jobs")? {
            let entry = entry.map_err(|_| "cannot read job entry")?;
            let name = entry.file_name();
            let Some(id) = name
                .to_str()
                .and_then(|s| s.strip_suffix(".json"))
                .filter(|s| safe_id(s))
            else {
                continue;
            };
            let Ok(meta) = entry.metadata() else { continue };
            if !meta.is_file() || meta.nlink() != 1 {
                continue;
            }
            let Ok(row) = read(self.state(), id) else {
                continue;
            };
            if !owned(&row, owner) {
                continue;
            }
            let live_blocker = matches!(row["status"].as_str(), Some("running" | "idle"))
                && row["blocker"].is_string();
            let publication = publication_pending(&row);
            if !transferable(&row) && !live_blocker && !publication {
                continue;
            }
            let open = live_blocker || self.open_or_pending(id, &row);
            let (priority, actions, hint) = if !row["replacement"].is_null() {
                (
                    0,
                    json!([]),
                    "Already replaced. Review the successor before continuing.",
                )
            } else if publication {
                (
                    0,
                    json!([]),
                    "Publication was interrupted and may already exist. Inspect the GitHub task before starting another attempt.",
                )
            } else if open {
                (
                    3,
                    json!([]),
                    "Review get_result and any user draft. Wait while running. Only when idle and clear, use send_message to continue or stop_agent to close.",
                )
            } else if retryable(&row) {
                (
                    2,
                    json!(["reassign_agent", "handoff_agent"]),
                    "Check the blocker and prior diff. Pick an available exact profile from get_team and supply a fresh task.",
                )
            } else {
                (
                    1,
                    json!(["handoff_agent"]),
                    "Review the prior result and diff. Supply a fresh task and an exact profile from get_team.",
                )
            };
            let mut option = json!({
                "id":id, "status":row["status"], "reason":reason(&row), "open":open,
                "isolated":row["isolated"] == true, "actions":actions, "hint":hint,
            });
            for key in ["replacement", "retryOf"] {
                if let Some(link) = self.recovery_link(&row, key, owner) {
                    option[key] = json!(link);
                }
            }
            recent.insert((priority, meta.modified().ok(), id.to_owned()), option);
            if recent.len() > MAX_OPTIONS {
                recent.pop_first();
                truncated = true;
            }
        }
        let jobs: Vec<_> = recent.into_values().rev().collect();
        Ok(json!({
            "jobs":jobs,"truncated":truncated,"isolated":self.cfg["isolated"] == true,
            "hint":"Review changes first. Isolated handoffs start at HEAD by default. Set resume_workspace on handoff_agent to continue in the same worktree or shared root without copying edits. Keep the same isolation mode."
        }))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const OWNER: &str = "11111111-1111-4111-8111-111111111111";
    const OTHER: &str = "22222222-2222-4222-8222-222222222222";
    const ID: &str = "aaaaaaaaaaaaaaaaaaaaaaaa";
    const NEXT: &str = "bbbbbbbbbbbbbbbbbbbbbbbb";
    const BUSY: &str = "all parallel tasks are busy; wait for a report";

    fn fixture(test: impl FnOnce(&Path, &mut Team)) {
        let dir = env::temp_dir().join(format!("relay-{}", unique().unwrap()));
        team_space::init(&dir).unwrap();
        let cfg = json!({"state":dir, "root":dir, "leader":OWNER, "isolated":true,
        "profiles":{"pi":"/unused"}, "roster":{"lead":{}, "slots":[
            {"kind":"pi","quantity":1,"options":{"model":"test"}}
        ]}});
        // Exercise the real admission checks without ever launching a process.
        let mut roster = roster::Roster::parse(&cfg).unwrap();
        roster.limit = 0;
        let mut team = Team::new(cfg, roster).unwrap();
        test(&dir, &mut team);
        drop(team);
        fs::remove_dir_all(dir).unwrap();
    }

    fn job(id: &str, status: &str) -> Value {
        json!({"id":id,"leader":OWNER,"status":status,"interactive":true,"report":"private"})
    }

    #[test]
    fn handoff_and_reassign_gate_the_same_lineage_under_one_lock() {
        fixture(|dir, team| {
            let args = json!({"id":ID,"profile":"pi:test","task":"verify"});
            save(dir, &job(ID, "done")).unwrap();
            assert_eq!(team.transfer(&args), Err(BUSY));
            assert!(team.reassign(&args).is_err_and(|e| e != BUSY));
            let lock = team_space::lock(dir, ".reassign-lock").unwrap();
            for err in [team.transfer(&args), team.reassign(&args)] {
                assert_eq!(err, Err("another change in progress, retry shortly"));
            }
            drop(lock);
            for status in ["failed", "interrupted", "done"] {
                let mut row = job(ID, status);
                row["blocker"] = json!("limit");
                save(dir, &row).unwrap();
                assert_eq!(team.transfer(&args), Err(BUSY));
                assert_eq!(team.reassign(&args), Err(BUSY));
                assert_eq!(read(dir, ID).unwrap(), row);
                row["replacement"] = json!(NEXT);
                save(dir, &row).unwrap();
                for err in [team.transfer(&args), team.reassign(&args)] {
                    assert!(err.is_err_and(|e| e.starts_with("already reassigned")));
                }
            }
        });
    }

    #[test]
    fn rejects_unsafe_sources_and_non_exact_profiles() {
        fixture(|dir, team| {
            let args = json!({"id":ID,"profile":"pi:test","task":"verify"});
            for (field, value) in [
                ("status", json!("running")),
                ("status", json!("idle")),
                ("status", json!("cancelled")),
                ("leader", json!(OTHER)),
                ("draft", json!(true)),
                ("interactive", json!(false)),
            ] {
                let mut row = job(ID, "done");
                row[field] = value;
                save(dir, &row).unwrap();
                assert!(team.transfer(&args).is_err_and(|e| e != BUSY));
            }
            save(dir, &job(ID, "failed")).unwrap();
            for (field, value) in [
                ("profile", "pi"),
                ("id", "../invalid"),
                ("task", ""),
                ("path", "ignored"),
            ] {
                let mut invalid = args.clone();
                invalid[field] = json!(value);
                assert!(team.transfer(&invalid).is_err_and(|e| e != BUSY));
            }
            team.live.insert(ID.into(), ("pi:test".into(), None));
            assert!(team.transfer(&args).is_err_and(|e| e != BUSY));
            team.live.clear();
            let _lease = handoff::acquire(dir, ID).unwrap();
            assert!(team.transfer(&args).is_err_and(|e| e != BUSY));
        });
    }

    #[test]
    fn reassign_accepts_base_commit_but_handoff_rejects_it() {
        fixture(|dir, team| {
            save(dir, &job(ID, "failed")).unwrap();
            let commit = "0123456789abcdef0123456789abcdef01234567";
            let args = json!({"id":ID,"profile":"pi:test","task":"verify","base_commit":commit});
            assert_eq!(team.transfer(&args), Err("invalid handoff arguments"));
            assert_eq!(
                team.reassign(&args),
                Err("base_commit must name a commit in the project repository")
            );
            let mut malformed = args.clone();
            malformed["base_commit"] = json!("ABCDEF");
            assert_eq!(
                team.reassign(&malformed),
                Err("base_commit must be a full lowercase hex commit")
            );
            team.cfg["isolated"] = json!(false);
            assert_eq!(
                team.reassign(&args),
                Err("base_commit requires isolated worktrees")
            );
        });
    }

    #[test]
    fn interrupted_publication_is_not_silently_replayed() {
        fixture(|dir, team| {
            let mut row = job(ID, "running");
            row["github"] = json!({"phase":"publishing"});
            settle(&mut row);
            assert_eq!(row["status"], "interrupted");
            assert_eq!(row["github"]["phase"], "publishing");
            save(dir, &row).unwrap();

            let args = json!({"id":ID,"profile":"pi:test","task":"verify"});
            assert_eq!(
                team.reassign(&args),
                Err("publication was interrupted; inspect the GitHub task before retrying")
            );
            assert_eq!(
                team.transfer(&args),
                Err("publication was interrupted; inspect the GitHub task before retrying")
            );
            assert!(!team.closed_for_retry(ID, &row));
            let options = team.recovery_options().unwrap();
            let option = &options["jobs"][0];
            assert_eq!(option["id"], ID);
            assert_eq!(option["actions"], json!([]));
            assert!(option["hint"].as_str().unwrap().contains("GitHub task"));
        });
    }

    #[test]
    fn closed_for_retry_requires_a_settled_owner_without_open_state() {
        fixture(|dir, team| {
            save(dir, &job(ID, "failed")).unwrap();
            assert!(team.closed_for_retry(ID, &read(dir, ID).unwrap()));

            save(dir, &job(ID, "running")).unwrap();
            assert!(!team.closed_for_retry(ID, &read(dir, ID).unwrap()));

            save(dir, &job(ID, "done")).unwrap();
            assert!(!team.closed_for_retry(ID, &read(dir, ID).unwrap()));
            let mut blocked = job(ID, "done");
            blocked["blocker"] = json!("limit");
            save(dir, &blocked).unwrap();
            assert!(team.closed_for_retry(ID, &read(dir, ID).unwrap()));

            for (field, value) in [
                ("replacement", json!(NEXT)),
                ("leader", json!(OTHER)),
                ("interactive", json!(false)),
                ("draft", json!("text")),
            ] {
                let mut row = blocked.clone();
                row[field] = value;
                assert!(!team.closed_for_retry(ID, &row), "{field}");
            }
            team.live.insert(ID.into(), ("pi:test".into(), None));
            assert!(!team.closed_for_retry(ID, &blocked));
            team.live.clear();
            let _lease = handoff::acquire(dir, ID).unwrap();
            assert!(!team.closed_for_retry(ID, &blocked));
        });
    }

    #[test]
    fn a_stale_leader_cannot_recover_or_replace_jobs() {
        fixture(|dir, team| {
            save(dir, &job(ID, "interrupted")).unwrap();
            handoff::prepare(dir, OWNER).unwrap();
            let args = json!({"id":ID,"profile":"pi:test","task":"verify"});
            for result in [
                team.recovery_options(),
                team.transfer(&args),
                team.reassign(&args),
            ] {
                assert_eq!(result, Err("orchestrator is restarting"));
            }
            assert!(!dir.join(".reassign-lock").exists());
        });
    }

    #[test]
    fn options_are_owner_only_read_only_and_never_echo_arbitrary_fields() {
        fixture(|dir, team| {
            let foreign = "cccccccccccccccccccccccc";
            let mut other = job(foreign, "failed");
            other["leader"] = json!(OTHER);
            save(dir, &other).unwrap();
            let mut row = job(ID, "interrupted");
            row["replacement"] = json!(NEXT);
            row["retryOf"] = json!(foreign);
            row["blocker"] = json!("private");
            row["isolated"] = json!(true);
            save(dir, &row).unwrap();
            let mut next = job(NEXT, "done");
            next["retryOf"] = json!(ID);
            next["blocker"] = json!("connection");
            save(dir, &next).unwrap();
            let options = team.recovery_options().unwrap();
            assert_eq!(options["jobs"].as_array().unwrap().len(), 2);
            assert!(!options.to_string().contains(foreign));
            assert!(!options.to_string().contains("private"));
            let jobs = &options["jobs"];
            assert_eq!(jobs[0]["reason"], "connection");
            assert_eq!(jobs[0]["retryOf"], ID);
            assert_eq!(
                jobs[0]["actions"],
                json!(["reassign_agent", "handoff_agent"])
            );
            assert_eq!(jobs[1]["replacement"], NEXT);
            assert_eq!(jobs[1]["actions"], json!([]));
            assert_eq!(jobs[1]["isolated"], true);
            assert!(options["hint"].as_str().unwrap().contains("HEAD"));
            assert_eq!(read(dir, ID).unwrap(), row);
            assert_eq!(fs::read_dir(dir).unwrap().count(), 3);
        });
    }

    #[test]
    fn live_blockers_and_disconnects_survive_bounded_history() {
        fixture(|dir, team| {
            for i in 0..MAX_OPTIONS + 2 {
                save(dir, &job(&format!("{i:024x}"), "done")).unwrap();
            }
            let mut row = job(ID, "idle");
            row["blocker"] = json!("limit");
            save(dir, &row).unwrap();
            let _lease = handoff::acquire(dir, ID).unwrap();
            let mut failed = job(NEXT, "failed");
            failed["failure"] = json!("cli_closed");
            save(dir, &failed).unwrap();
            let options = team.recovery_options().unwrap();
            assert_eq!(options["truncated"], true);
            let jobs = options["jobs"].as_array().unwrap();
            assert_eq!(jobs.len(), MAX_OPTIONS);
            assert_eq!(jobs[0]["open"], true);
            assert_eq!(jobs[0]["reason"], "limit");
            assert_eq!(jobs[0]["actions"], json!([]));
            assert!(jobs[0]["hint"].as_str().unwrap().contains("draft"));
            assert_eq!(jobs[1]["reason"], "cli_closed");
            assert_eq!(jobs[2]["actions"], json!(["handoff_agent"]));
            assert!(handoff::running(dir, ID));
        });
    }
}
