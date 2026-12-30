//! Assignment-local edit intentions. Paths are lexical metadata only. They
//! may name files that do not exist yet and never grant access or reserve files.
use super::{MAX_OPEN, Result, Team, Value, json, read, safe_id};
use nekyia_session::team_space;
use std::path::Path;

const MAX_PATHS: usize = 16;
const MAX_BYTES: usize = 240;
const INVALID_PATH: &str = "use literal project-relative paths of 1..240 bytes";

fn paths(args: &Value) -> Result<Option<Vec<&str>>> {
    let Some(raw) = args.get("paths") else {
        return Ok(None);
    };
    let items = raw
        .as_array()
        .filter(|v| (1..=MAX_PATHS).contains(&v.len()))
        .ok_or("paths must be an array of 1..16 files or directories")?;
    let mut result = Vec::with_capacity(items.len());
    for item in items {
        let raw = item.as_str().ok_or(INVALID_PATH)?;
        let path = raw.strip_suffix('/').unwrap_or(raw);
        if raw.len() > MAX_BYTES
            || path.split('/').any(|part| {
                part.is_empty()
                    || part.trim() != part
                    || part.starts_with('-')
                    || part.chars().all(|c| c == '.')
                    || part.eq_ignore_ascii_case(".git")
                    || !part.chars().all(|c| {
                        c.is_alphanumeric() || matches!(c, '.' | '_' | '-' | '@' | '+' | ' ')
                    })
            })
        {
            return Err(INVALID_PATH);
        }
        if !result.contains(&path) {
            result.push(path);
        }
    }
    Ok(Some(result))
}

pub(crate) fn parse(args: &Value) -> Result<Option<Value>> {
    Ok(paths(args)?.map(|p| json!(p)))
}

// An explicit [] clears the declaration only on a follow-up.
pub(super) fn assignment(args: &Value, follow: bool) -> Result<Option<Value>> {
    if follow && args["paths"].as_array().is_some_and(Vec::is_empty) {
        return Ok(None);
    }
    parse(args)
}

pub(crate) fn set(record: &mut Value, paths: Option<Value>) {
    if let Some(paths) = paths {
        record["paths"] = paths;
    } else if let Some(fields) = record.as_object_mut() {
        fields.remove("paths");
    }
}

// Shared jobs each have a distinct workspace ID even though they edit the
// same root. Reused terminals keep their original isolation policy.
fn same_area(a: &Value, b: &Value) -> bool {
    match (a["isolated"].as_bool(), b["isolated"].as_bool()) {
        (Some(false), Some(false)) => true,
        (Some(true), Some(true)) => a["workspace"]
            .as_str()
            .is_some_and(|s| !s.is_empty() && b["workspace"] == s),
        _ => false,
    }
}

fn overlap<'a>(left: &[&'a str], right: &[&'a str]) -> Option<&'a str> {
    for &a in left {
        for &b in right {
            // Path compares components, so src/lib does not match src/library.
            if Path::new(a).starts_with(b) {
                return Some(a);
            }
            if Path::new(b).starts_with(a) {
                return Some(b);
            }
        }
    }
    None
}

fn post(dir: &Path, to: &str, text: String) -> bool {
    team_space::channel(
        dir,
        "lead",
        &json!({"op":"message","to":to,"text":text}),
        false,
    )
    .is_ok()
}

// Call only after successful launch/acceptance. Warnings belong to the reply,
// never to a saved job. A busy or unavailable inbox cannot fail the assignment.
pub(super) fn advise(team: &Team, record: &mut Value) {
    let (Some(id), Ok(Some(ours))) = (
        record["id"].as_str().filter(|id| safe_id(id)),
        paths(record),
    ) else {
        return;
    };
    if record["status"] != "running" || record["leader"] != team.cfg["leader"] {
        return;
    }
    let mut peers: Vec<_> = team
        .live
        .keys()
        .map(String::as_str)
        .filter(|&p| p != id)
        .collect();
    peers.sort_unstable();
    let mut matches = Vec::new();
    for peer in peers.into_iter().take(MAX_OPEN) {
        let Ok(row) = read(team.state(), peer) else {
            continue;
        };
        if row["status"] != "running"
            || !row["finished"].is_null()
            || row["leader"] != record["leader"]
            || !same_area(record, &row)
        {
            continue;
        }
        if let Ok(Some(theirs)) = paths(&row)
            && let Some(path) = overlap(&ours, &theirs)
        {
            matches.push((peer, path.to_owned()));
        }
    }
    let Some((_, example)) = matches.first() else {
        return;
    };
    let area = if record["isolated"] == true {
        "isolated"
    } else {
        "shared"
    };
    // One inbox entry reaches the new worker even when more than a page of
    // peers overlap. MAX_OPEN job IDs and one example fit in 2048 bytes.
    let ids = matches
        .iter()
        .map(|(peer, _)| *peer)
        .collect::<Vec<_>>()
        .join(", ");
    let posted = post(
        team.state(),
        id,
        format!(
            "Planned edits overlap in the {area} workspace, including `{example}`. Coordinate with {ids} before editing."
        ),
    );
    let mut warnings = Vec::with_capacity(matches.len());
    for (peer, path) in matches {
        let peer_posted = post(
            team.state(),
            peer,
            format!(
                "Planned edits overlap at `{path}` in the {area} workspace. Coordinate with {id} before editing."
            ),
        );
        warnings.push(
            json!({"kind":"path_overlap", "peer":peer, "path":path, "area":area,
            "workerPosted":posted, "peerPosted":peer_posted}),
        );
    }
    record["warnings"] = Value::Array(warnings);
}

#[cfg(test)]
mod tests {
    use super::super::{handoff, roster, save, terminal, unique};
    use super::*;
    use std::{
        fs,
        io::{Read, Write},
        os::unix::net::UnixStream,
    };

    const OWNER: &str = "11111111-1111-4111-8111-111111111111";
    const NEW: &str = "aaaaaaaaaaaaaaaaaaaaaaaa";
    const PEER: &str = "bbbbbbbbbbbbbbbbbbbbbbbb";

    fn fixture(test: impl FnOnce(&Path, &mut Team)) {
        let dir = std::env::temp_dir().join(format!("nekyia-scopes-{}", unique().unwrap()));
        team_space::init(&dir).unwrap();
        let cfg = json!({"leader":OWNER, "root":dir, "state":dir,
            "isolated":false, "profiles":{"pi":"/unused"}});
        let mut roster = roster::Roster::parse(&cfg).unwrap();
        roster.limit = 0; // No fixture can launch a worker.
        let mut team = Team::new(cfg, roster).unwrap();
        test(&dir, &mut team);
        team.live.clear();
        drop(team);
        fs::remove_dir_all(dir).unwrap();
    }

    fn job(id: &str) -> Value {
        json!({"id":id,"status":"running","leader":OWNER,"interactive":true,
            "workspace":id,"isolated":false,"paths":["src"],"profile":"pi"})
    }

    #[test]
    fn literal_paths_are_optional_bounded_and_deduplicated() {
        assert_eq!(parse(&json!({})), Ok(None));
        assert_eq!(
            parse(&json!({"paths":["src/","src","Тест 1/a+b.rs",".github"]})),
            Ok(Some(json!(["src", "Тест 1/a+b.rs", ".github"])))
        );
        for bad in [
            Value::Null,
            json!([]),
            json!("src"),
            json!([3]),
            json!(vec!["a"; MAX_PATHS + 1]),
        ] {
            assert!(parse(&json!({"paths":bad})).is_err());
        }
        assert!(parse(&json!({"paths":vec!["x".repeat(MAX_BYTES);MAX_PATHS]})).is_ok());
        assert!(parse(&json!({"paths":["я".repeat(MAX_BYTES/2+1)]})).is_err());
        for bad in [
            "",
            "/",
            "/etc/passwd",
            "~/x",
            "../a",
            "x/../a",
            "src/./a",
            ".",
            "a//b",
            "src//",
            "a\\x",
            "C:/b",
            "a\nplot",
            "a\0b",
            "src/*",
            "file://a",
            ".Git/config",
            "a/ b",
        ] {
            assert_eq!(parse(&json!({"paths":["valid",bad]})), Err(INVALID_PATH));
        }
    }

    #[test]
    fn all_assignment_routes_validate_before_starting_or_linking() {
        fixture(|dir, team| {
            let mut prior = job(PEER);
            prior["status"] = json!("failed");
            save(dir, &prior).unwrap();
            let args = json!({"id":PEER,"task":"check","profile":"pi","paths":["../bad"]});
            for tool in ["spawn_agent", "handoff_agent", "reassign_agent"] {
                assert_eq!(team.call(tool, &args), Err(INVALID_PATH), "{tool}");
            }
            let follow = json!({"id":PEER,"message":"check","paths":["../bad"]});
            assert_eq!(team.call("send_message", &follow), Err(INVALID_PATH));
            assert_eq!(read(dir, PEER).unwrap(), prior);
            assert!(!dir.join(".inbox-v1").exists());
        });
    }

    #[test]
    fn only_component_overlap_in_the_same_area_counts() {
        assert_eq!(overlap(&["src/a"], &["src/a"]), Some("src/a"));
        assert_eq!(overlap(&["src"], &["src/a"]), Some("src/a"));
        assert_eq!(overlap(&["src/a"], &["src"]), Some("src/a"));
        assert_eq!(overlap(&["src/a"], &["src/ab", "src/b", "src2"]), None);
        let (mut a, mut b) = (job(NEW), job(PEER));
        assert!(same_area(&a, &b));
        a["isolated"] = json!(true);
        assert!(!same_area(&a, &b) && !same_area(&b, &a));
        b["isolated"] = json!(true);
        assert!(!same_area(&a, &b));
        b["workspace"] = a["workspace"].clone();
        assert!(same_area(&a, &b));
    }

    #[test]
    fn only_active_owned_peers_get_one_advisory_per_assignment() {
        fixture(|dir, team| {
            let _new = handoff::acquire(dir, NEW).unwrap();
            let _peer = handoff::acquire(dir, PEER).unwrap();
            for id in [NEW, PEER] {
                team.live.insert(id.into(), ("pi".into(), None));
            }
            let mut reply = job(NEW);
            reply["paths"] = json!(["src/a", "src/b"]);
            save(dir, &reply).unwrap();
            for (key, value) in [
                ("status", json!("idle")),
                ("status", json!("done")),
                ("finished", json!(1)),
                ("isolated", json!(true)),
                ("leader", json!("other")),
                ("paths", json!(["src2"])),
                ("paths", json!(["../src"])),
                ("paths", Value::Null),
            ] {
                let mut row = job(PEER);
                row[key] = value;
                save(dir, &row).unwrap();
                advise(team, &mut reply);
                assert!(reply.get("warnings").is_none());
            }
            assert!(!dir.join(".inbox-v1").exists());
            save(dir, &job(PEER)).unwrap();
            advise(team, &mut reply);
            assert_eq!(
                reply["warnings"],
                json!([{"kind":"path_overlap","peer":PEER,
                "path":"src/a","area":"shared","workerPosted":true,"peerPosted":true}])
            );
            for (to, other) in [(NEW, PEER), (PEER, NEW)] {
                let inbox = team_space::channel(dir, to, &json!({"op":"inbox"}), false).unwrap();
                let rows = inbox["entries"].as_array().unwrap();
                assert_eq!(rows.len(), 1);
                assert_eq!(rows[0]["from"], "lead");
                assert_eq!(rows[0]["to"], to);
                assert!(rows[0]["text"].as_str().unwrap().contains(other));
                assert!(read(dir, to).unwrap().get("warnings").is_none());
            }
            let _busy = team_space::lock(dir, ".inbox-lock").unwrap();
            let mut reply = job(NEW);
            advise(team, &mut reply);
            assert_eq!(reply["warnings"][0]["workerPosted"], false);
            assert_eq!(reply["warnings"][0]["peerPosted"], false);
        });
    }

    #[test]
    fn accepted_follow_replaces_or_clears_paths_without_sending_metadata_to_holder() {
        assert_eq!(assignment(&json!({"paths":[]}), true).unwrap(), None);
        assert!(assignment(&json!({"paths":null}), true).is_err());
        assert!(assignment(&json!({"paths":[]}), false).is_err());
        let (mut guard, mut holder) = UnixStream::pair().unwrap();
        guard.set_nonblocking(true).unwrap();
        holder.set_nonblocking(true).unwrap();
        let mut row = json!({"status":"idle","paths":["old"]});
        let invalid = json!({"follow":"hi","paths":["../bad"]});
        assert!(!terminal::receive_follow(&mut guard, &mut row, &invalid).unwrap());
        let mut extra = [0];
        assert_eq!(
            holder.read(&mut extra).unwrap_err().kind(),
            std::io::ErrorKind::WouldBlock
        );
        let scoped = json!({"follow":"hi","paths":["new/"]});
        for (ack, event) in [
            (b'N', scoped.clone()),
            (b'Y', scoped),
            (b'Y', json!({"follow":"hi"})),
        ] {
            row["status"] = json!("idle");
            holder.write_all(&[ack]).unwrap();
            assert_eq!(
                terminal::receive_follow(&mut guard, &mut row, &event).unwrap(),
                ack == b'Y'
            );
            let mut frame = [0; 4];
            holder.read_exact(&mut frame).unwrap();
            assert_eq!(&frame, b"\x00\x02hi");
            assert_eq!(
                holder.read(&mut extra).unwrap_err().kind(),
                std::io::ErrorKind::WouldBlock
            );
            if ack == b'N' {
                assert_eq!(row, json!({"status":"idle","paths":["old"]}));
            } else if event.get("paths").is_some() {
                assert_eq!(row["paths"], json!(["new"]));
            } else {
                assert!(row.get("paths").is_none());
            }
        }
    }
}
