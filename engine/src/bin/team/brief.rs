//! Pure, compact, paginated view of one persisted worker record.
//!
//! The caller fetches and validates the record and wires this helper behind a
//! read-only tool. `get_result` remains the full-record endpoint. This module
//! reads only the supplied JSON values: it performs no file lookups, terminal
//! reads, shell expansion or environment access.
//!
//! Output fields are an explicit allowlist. The report itself is sliced by
//! Unicode scalar values with a bounded page size. Error/recovery notes are
//! emitted only when the record explicitly carries compact `error`/`recovery`
//! values; they are never guessed from report text or terminal output.

use serde_json::{Map, Value, json};

const DEFAULT_LIMIT: usize = 600;
const MAX_LIMIT: usize = 3000;
const MAX_TITLE_CHARS: usize = 72;
const MAX_PROFILE_CHARS: usize = 64;
const MAX_NOTE_CHARS: usize = 160;
const MAX_CODE_CHARS: usize = 64;
const MAX_ARTIFACTS: usize = 12;
const MAX_ARTIFACT_CHARS: usize = 120;
const MAX_ARTIFACT_BYTES: usize = 192;

/// Return one compact page of a validated worker record.
///
/// Arguments are restricted to `id`, optional non-negative integer `offset`,
/// optional integer `limit` in `1..=3000` (default 600), and optional
/// `version` copied from an earlier page. A mismatched version fails with
/// `report changed; reload`, preventing pages from different report or
/// follow-up revisions from being mixed.
pub fn page(
    record: &serde_json::Value,
    args: &serde_json::Value,
) -> crate::Result<serde_json::Value> {
    let fields = args.as_object().ok_or("invalid brief arguments")?;
    if fields
        .keys()
        .any(|key| !matches!(key.as_str(), "id" | "offset" | "limit" | "version"))
    {
        return Err("invalid brief arguments");
    }
    let arg_id = args
        .get("id")
        .and_then(Value::as_str)
        .ok_or("missing worker ID")?;
    let offset = match args.get("offset") {
        None => 0,
        Some(value) => value
            .as_u64()
            .and_then(|n| usize::try_from(n).ok())
            .ok_or("invalid offset")?,
    };
    let limit = match args.get("limit") {
        None => DEFAULT_LIMIT,
        Some(value) => value
            .as_u64()
            .and_then(|n| usize::try_from(n).ok())
            .filter(|n| (1..=MAX_LIMIT).contains(n))
            .ok_or("limit must be 1..3000")?,
    };
    let expected_version = match args.get("version") {
        None => None,
        Some(value) => Some(value.as_str().ok_or("invalid version")?),
    };

    let rec = record.as_object().ok_or("invalid job record")?;
    let id = rec
        .get("id")
        .and_then(Value::as_str)
        .ok_or("invalid job ID")?;
    if !safe_id(id) {
        return Err("invalid job ID");
    }
    if id != arg_id {
        return Err("job mismatch");
    }
    let status = rec
        .get("status")
        .and_then(Value::as_str)
        .filter(|status| {
            matches!(
                *status,
                "running" | "idle" | "done" | "cancelled" | "failed" | "interrupted" | "cancelling"
            )
        })
        .ok_or("invalid job status")?;
    let report = match rec.get("report") {
        None | Some(Value::Null) => "",
        Some(Value::String(text)) => text.as_str(),
        Some(_) => return Err("invalid report"),
    };
    let title_source = rec.get("title").and_then(Value::as_str).unwrap_or("");
    let title = clean_label(title_source, MAX_TITLE_CHARS);
    let profile_source = rec
        .get("profile")
        .and_then(Value::as_str)
        .or_else(|| rec.get("slot").and_then(Value::as_str))
        .unwrap_or("");
    let profile = clean_label(profile_source, MAX_PROFILE_CHARS);
    let finished = rec
        .get("finished")
        .filter(|value| value.is_number())
        .filter(|value| value.as_f64().is_some_and(f64::is_finite))
        .cloned();
    let error = compact_note(rec, "error");
    let recovery = compact_note(rec, "recovery");

    let artifacts = artifacts(rec, report);
    // A page cursor only detects revisions. It never authenticates a record.
    use std::hash::{DefaultHasher, Hash, Hasher};
    let mut hash = DefaultHasher::new();
    (
        id, status, &title, &profile, &finished, report, &artifacts, &error, &recovery,
    )
        .hash(&mut hash);
    for field in [
        "turns",
        "lastTurn",
        "followup",
        "failure",
        "blocker",
        "replacement",
        "retryOf",
    ] {
        rec.get(field).hash(&mut hash);
    }
    let version = format!("v1:{:016x}", hash.finish());
    if expected_version.is_some_and(|expected| expected != version) {
        return Err("report changed; reload");
    }

    let total = report.chars().count();
    let chunk: String = if offset < total {
        report.chars().skip(offset).take(limit).collect()
    } else {
        String::new()
    };
    let used = chunk.chars().count();
    let has_more = offset.saturating_add(used) < total;
    let next_offset = has_more.then(|| offset + used);

    let mut out = Map::new();
    out.insert("id".into(), json!(id));
    out.insert("status".into(), json!(status));
    out.insert("title".into(), json!(title));
    out.insert("profile".into(), json!(profile));
    if let Some(finished) = finished {
        out.insert("finished".into(), finished);
    }
    out.insert("report".into(), json!(chunk));
    out.insert("offset".into(), json!(offset));
    out.insert("total".into(), json!(total));
    out.insert(
        "next_offset".into(),
        next_offset.map_or(Value::Null, |next| json!(next)),
    );
    out.insert("has_more".into(), json!(has_more));
    out.insert("version".into(), json!(version));
    out.insert("artifacts".into(), json!(artifacts));
    for key in ["failure", "blocker", "retryOf", "replacement"] {
        if let Some(v) = rec.get(key).and_then(Value::as_str) {
            out.insert(key.into(), json!(clean_label(v, MAX_CODE_CHARS)));
        }
    }
    if let Some(error) = error {
        out.insert("error".into(), error);
    }
    if let Some(recovery) = recovery {
        out.insert("recovery".into(), recovery);
    }
    Ok(Value::Object(out))
}

fn safe_id(id: &str) -> bool {
    !id.is_empty()
        && id.len() <= 64
        && id
            .bytes()
            .all(|byte| byte.is_ascii_alphanumeric() || matches!(byte, b'-' | b'_'))
}

fn clean_label(raw: &str, max: usize) -> String {
    raw.chars()
        .filter(|ch| !ch.is_control())
        .take(max)
        .collect()
}

// Compact notes stay single-line and bounded. Only explicit structured fields
// are accepted; arbitrary objects cannot smuggle extra or oversized data.
fn compact_note(record: &Map<String, Value>, key: &str) -> Option<Value> {
    match record.get(key)? {
        Value::String(text) => {
            let text = clean_note(text, MAX_NOTE_CHARS);
            (!text.is_empty()).then_some(Value::String(text))
        }
        Value::Object(map) => {
            let mut out = Map::new();
            if let Some(code) = map
                .get("code")
                .and_then(Value::as_str)
                .map(|text| clean_note(text, MAX_CODE_CHARS))
                .filter(|text| !text.is_empty())
            {
                out.insert("code".into(), json!(code));
            }
            if let Some(message) = map
                .get("message")
                .and_then(Value::as_str)
                .map(|text| clean_note(text, MAX_NOTE_CHARS))
                .filter(|text| !text.is_empty())
            {
                out.insert("message".into(), json!(message));
            }
            (!out.is_empty()).then_some(Value::Object(out))
        }
        _ => None,
    }
}

fn clean_note(raw: &str, max: usize) -> String {
    let mut out = String::new();
    let mut scalars = 0;
    let mut space = false;
    for ch in raw.chars() {
        if scalars >= max {
            break;
        }
        let ch = if ch.is_control() { ' ' } else { ch };
        if ch == ' ' {
            if space {
                continue;
            }
            space = true;
        } else {
            space = false;
        }
        out.push(ch);
        scalars += 1;
    }
    out.trim().to_owned()
}

fn artifacts(record: &Map<String, Value>, report: &str) -> Vec<String> {
    let mut found = Vec::new();
    if let Some(list) = record.get("artifacts").and_then(Value::as_array) {
        for item in list {
            if found.len() >= MAX_ARTIFACTS {
                break;
            }
            if let Some(path) = item.as_str().and_then(|raw| safe_artifact(raw, false)) {
                push_unique(&mut found, path);
            }
        }
    }
    if found.len() < MAX_ARTIFACTS {
        scan_code_spans(report, |span| {
            if let Some(path) = safe_artifact(span, true) {
                push_unique(&mut found, path);
            }
            found.len() < MAX_ARTIFACTS
        });
    }
    found
}

fn push_unique(found: &mut Vec<String>, path: String) {
    if found.len() < MAX_ARTIFACTS && !found.iter().any(|existing| existing == &path) {
        found.push(path);
    }
}

// Inline Markdown code spans only. Fenced blocks and prose are not scanned;
// span contents still must pass the strict relative-path check below.
fn scan_code_spans(text: &str, mut visit: impl FnMut(&str) -> bool) {
    let bytes = text.as_bytes();
    let mut i = 0;
    while i < bytes.len() {
        if bytes[i] != b'`' {
            i += 1;
            continue;
        }
        let open = i;
        while i < bytes.len() && bytes[i] == b'`' {
            i += 1;
        }
        let ticks = i - open;
        let mut j = i;
        let mut close = None;
        while j < bytes.len() {
            if bytes[j] == b'`' {
                let start = j;
                while j < bytes.len() && bytes[j] == b'`' {
                    j += 1;
                }
                if j - start == ticks {
                    close = Some((start, j));
                    break;
                }
            } else {
                j += 1;
            }
        }
        if let Some((start, end)) = close {
            if !visit(&text[i..start]) {
                return;
            }
            i = end;
        }
    }
}

fn safe_artifact(raw: &str, from_report: bool) -> Option<String> {
    let path = raw.trim();
    if path.is_empty()
        || path.len() > MAX_ARTIFACT_BYTES
        || path.chars().count() > MAX_ARTIFACT_CHARS
    {
        return None;
    }
    if from_report && !looks_like_path(path) {
        return None;
    }
    if path.starts_with(['/', '~', '-']) || path.contains(['\\', ':']) {
        return None;
    }
    if !path
        .chars()
        .all(|ch| ch.is_alphanumeric() || matches!(ch, '/' | '.' | '_' | '-' | '@' | '+'))
    {
        return None;
    }
    if path.split('/').any(|segment| {
        segment.is_empty()
            || segment.starts_with('-')
            || segment.chars().all(|ch| ch == '.')
            || segment.chars().any(char::is_whitespace)
    }) {
        return None;
    }
    Some(path.to_owned())
}

fn looks_like_path(text: &str) -> bool {
    if text.contains('/') {
        return true;
    }
    let Some((stem, extension)) = text.rsplit_once('.') else {
        return false;
    };
    !stem.is_empty()
        && !extension.is_empty()
        && !stem.chars().all(|ch| ch == '.')
        && !extension.chars().all(|ch| ch == '.')
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    const ID: &str = "0123456789abcdef01234567";

    fn record(status: &str, report: &str) -> Value {
        json!({
            "id": ID,
            "status": status,
            "title": "Night brief",
            "profile": "opencode",
            "slot": "opencode:model#high",
            "report": report,
        })
    }

    #[test]
    fn paginates_unicode_scalars_and_bounds() {
        let report = "A😀БéZ";
        let value = record("idle", report);
        let first = page(&value, &json!({"id": ID, "limit": 2})).unwrap();
        assert_eq!(first["id"], ID);
        assert_eq!(first["status"], "idle");
        assert_eq!(first["title"], "Night brief");
        assert_eq!(first["profile"], "opencode");
        assert!(first.get("finished").is_none());
        assert_eq!(first["report"], "A😀");
        assert_eq!(first["offset"], 0);
        assert_eq!(first["total"], 5);
        assert_eq!(first["next_offset"], 2);
        assert_eq!(first["has_more"], true);
        let version = first["version"].clone();
        assert!(version.as_str().unwrap().starts_with("v1:"));

        let second = page(
            &value,
            &json!({"id": ID, "offset": 2, "limit": 2, "version": version}),
        )
        .unwrap();
        assert_eq!(second["report"], "Бé");
        assert_eq!(second["next_offset"], 4);
        assert_eq!(second["has_more"], true);

        let last = page(&value, &json!({"id": ID, "offset": 4, "limit": 2})).unwrap();
        assert_eq!(last["report"], "Z");
        assert_eq!(last["total"], 5);
        assert_eq!(last["next_offset"], Value::Null);
        assert_eq!(last["has_more"], false);
        assert_eq!(last["version"], version);

        let past = page(&value, &json!({"id": ID, "offset": 5})).unwrap();
        assert_eq!(past["report"], "");
        assert_eq!(past["next_offset"], Value::Null);
        assert_eq!(past["has_more"], false);
        let way_past = page(&value, &json!({"id": ID, "offset": 999})).unwrap();
        assert_eq!(way_past["report"], "");
        assert_eq!(way_past["has_more"], false);

        let empty = page(&record("running", ""), &json!({"id": ID})).unwrap();
        assert_eq!(empty["report"], "");
        assert_eq!(empty["total"], 0);
        assert_eq!(empty["next_offset"], Value::Null);
        assert_eq!(empty["has_more"], false);
        assert_eq!(empty["offset"], 0);

        let default = page(&record("done", &"я".repeat(601)), &json!({"id": ID})).unwrap();
        assert_eq!(default["report"].as_str().unwrap().chars().count(), 600);
        assert_eq!(default["total"], 601);
        assert_eq!(default["next_offset"], 600);
        assert_eq!(default["has_more"], true);
        let tail = page(
            &record("done", &"я".repeat(601)),
            &json!({"id": ID, "offset": 600}),
        )
        .unwrap();
        assert_eq!(tail["report"], "я");
        assert_eq!(tail["has_more"], false);

        let capped = page(
            &record("done", &"x".repeat(3500)),
            &json!({"id": ID, "limit": 3000}),
        )
        .unwrap();
        assert_eq!(capped["report"].as_str().unwrap().len(), 3000);
        assert_eq!(capped["next_offset"], 3000);
        for bad in [
            json!({"id": ID, "limit": 0}),
            json!({"id": ID, "limit": 3001}),
            json!({"id": ID, "limit": -1}),
            json!({"id": ID, "limit": 1.5}),
            json!({"id": ID, "limit": "10"}),
            json!({"id": ID, "offset": -1}),
            json!({"id": ID, "offset": 1.5}),
            json!({"id": ID, "offset": "0"}),
        ] {
            assert!(page(&value, &bad).is_err(), "{bad}");
        }
    }

    #[test]
    fn validates_arguments_and_record_shape() {
        let value = record("done", "ok");
        assert!(page(&value, &json!({"id": ID})).is_ok());
        assert!(page(&value, &json!({"id": ID, "extra": true})).is_err());
        assert!(page(&value, &json!({"id": ID, "version": 1})).is_err());
        assert!(page(&value, &json!({"offset": 0})).is_err());
        assert!(page(&value, &json!({"id": 7})).is_err());
        assert!(page(&value, &json!(["id"])).is_err());
        assert!(page(&value, &json!({"id": "other"})).is_err());
        assert!(page(&value, &json!({"id": "0123456789abcdef01234568"})).is_err());
        assert!(page(&json!([]), &json!({"id": ID})).is_err());
        assert!(page(&json!({"status": "done"}), &json!({"id": ID})).is_err());
        assert!(
            page(
                &json!({"id": "bad id", "status": "done"}),
                &json!({"id": "bad id"})
            )
            .is_err()
        );
        assert!(page(&json!({"id": ID}), &json!({"id": ID})).is_err());
        assert!(page(&json!({"id": ID, "status": "mystery"}), &json!({"id": ID})).is_err());
        assert!(
            page(
                &json!({"id": ID, "status": "done", "report": 3}),
                &json!({"id": ID})
            )
            .is_err()
        );
        assert!(page(&json!({"id": ID, "status": "done"}), &json!({"id": ID})).is_ok());
        assert!(
            page(
                &json!({"id": ID, "status": "failed", "report": null, "finished": 123}),
                &json!({"id": ID})
            )
            .is_ok()
        );
    }

    #[test]
    fn content_version_tracks_content_and_followups() {
        let mut value = record("done", "same report");
        value["turns"] = json!(1);
        value["lastTurn"] = json!("turn-1");
        let base = page(&value, &json!({"id": ID})).unwrap()["version"].clone();
        let page2 =
            page(&value, &json!({"id": ID, "offset": 4, "limit": 2})).unwrap()["version"].clone();
        assert_eq!(base, page2);

        let mut changed = value.clone();
        changed["report"] = json!("other report");
        let other = page(&changed, &json!({"id": ID})).unwrap()["version"].clone();
        assert_ne!(base, other);
        assert_eq!(
            page(&changed, &json!({"id": ID, "version": base}),),
            Err("report changed; reload")
        );

        let mut followup = value.clone();
        followup["turns"] = json!(2);
        let after_turn = page(&followup, &json!({"id": ID})).unwrap()["version"].clone();
        assert_ne!(base, after_turn);
        assert_eq!(
            page(&followup, &json!({"id": ID, "offset": 4, "version": base}),),
            Err("report changed; reload")
        );

        let mut same_text = value.clone();
        same_text["turns"] = json!(2);
        same_text["lastTurn"] = json!("turn-2");
        let same_text_version = page(&same_text, &json!({"id": ID})).unwrap()["version"].clone();
        assert_ne!(base, same_text_version);
        assert_ne!(after_turn, same_text_version);

        let mut explicit = value.clone();
        explicit["followup"] = json!("second assignment");
        assert_ne!(
            base,
            page(&explicit, &json!({"id": ID})).unwrap()["version"]
        );
        explicit["followup"] = json!("different assignment");
        assert_ne!(
            page(&value, &json!({"id": ID})).unwrap()["version"],
            page(&explicit, &json!({"id": ID})).unwrap()["version"]
        );

        let mut status = value.clone();
        status["status"] = json!("running");
        assert_ne!(base, page(&status, &json!({"id": ID})).unwrap()["version"]);

        let mut finished = value.clone();
        finished["finished"] = json!(1000.5);
        assert_ne!(
            base,
            page(&finished, &json!({"id": ID})).unwrap()["version"]
        );

        let mut title = value.clone();
        title["title"] = json!("Another title");
        assert_ne!(base, page(&title, &json!({"id": ID})).unwrap()["version"]);

        let mut artifacts = value.clone();
        artifacts["artifacts"] = json!(["out/report.txt"]);
        assert_ne!(
            base,
            page(&artifacts, &json!({"id": ID})).unwrap()["version"]
        );
    }

    #[test]
    fn extracts_only_safe_short_artifact_references() {
        let report = concat!(
            "Changed `src/main.rs`, `README.md`, `tests/team.rs`, and `src/main.rs` again.\n",
            "Commands such as `cargo test --all`, `rm -rf /`, and `cat src/main.rs` are not paths.\n",
            "Unsafe mentions: `/etc/passwd`, `../secret.txt`, `a/../../b`, `https://example.invalid/x`, `C:\\\\secret`.\n",
            "Prose path plain.txt is outside code spans. Double span ``docs/guide.md`` works.\n",
            "Fence:\n```sh\nrm -rf /\n/tmp/escape\nsrc/inside.txt\n```\n",
            "Also `pkg/model@v1+tag`, `build/out.tar.gz`, and `foo()`.\n"
        );
        let long = format!("deep/{}", "x".repeat(250));
        let mut value = record("done", report);
        value["artifacts"] = json!([
            "out/report.txt",
            "Makefile",
            "out/report.txt",
            "/absolute/file.txt",
            "../escape.txt",
            "bad path.txt",
            "bad;command",
            long,
            "src/main.rs"
        ]);
        value["thread"] = json!("thread-secret-marker");
        value["preview"] = json!("shell-preview-secret-marker");
        value["task"] = json!("full-prompt-secret-marker");
        value["terminal"] = json!("terminal-secret-marker");
        value["usage"] = json!({"input": 999});
        value["samples"] = json!([1, 2, 3]);

        let result = page(&value, &json!({"id": ID})).unwrap();
        assert_eq!(
            result["artifacts"],
            json!([
                "out/report.txt",
                "Makefile",
                "src/main.rs",
                "README.md",
                "tests/team.rs",
                "docs/guide.md",
                "pkg/model@v1+tag",
                "build/out.tar.gz"
            ])
        );
        let found = result["artifacts"].to_string();
        for unsafe_path in [
            "plain.txt",
            "/etc/passwd",
            "secret.txt",
            "rm -rf",
            "cargo test",
            "cat src/main.rs",
            "foo()",
            "src/inside.txt",
            "deep/",
            "bad;command",
            "bad path.txt",
        ] {
            assert!(
                !found.contains(unsafe_path),
                "unsafe {unsafe_path}: {found}"
            );
        }
        let serialized = result.to_string();
        for secret in [
            "shell-preview-secret-marker",
            "thread-secret-marker",
            "full-prompt-secret-marker",
            "terminal-secret-marker",
        ] {
            assert!(
                !serialized.contains(secret),
                "leaked {secret}: {serialized}"
            );
        }
    }

    #[test]
    fn caps_artifact_count_and_ignores_malformed_explicit_items() {
        let report = (0..20)
            .map(|index| format!("`src/file{index}.rs`"))
            .collect::<Vec<_>>()
            .join(" ");
        let mut value = record("done", &report);
        value["artifacts"] = json!([1, null, {"path": "src/hidden.rs"}, "out/a.txt"]);
        let result = page(&value, &json!({"id": ID})).unwrap();
        let artifacts = result["artifacts"].as_array().unwrap();
        assert_eq!(artifacts.len(), MAX_ARTIFACTS);
        assert_eq!(artifacts[0], "out/a.txt");
        assert_eq!(artifacts[1], "src/file0.rs");
        assert!(!result.to_string().contains("hidden.rs"));
    }

    #[test]
    fn error_and_recovery_are_explicit_and_bounded() {
        let mut value = record(
            "failed",
            "provider quota exceeded; login failed in terminal",
        );
        value["preview"] = json!("rate limit: provider failure");
        let result = page(&value, &json!({"id": ID})).unwrap();
        assert_eq!(result["status"], "failed");
        assert!(result.get("error").is_none());
        assert!(result.get("recovery").is_none());

        let mut explicit = value.clone();
        explicit["error"] = json!("  worker\tfailed\nretry later  ");
        explicit["recovery"] = json!({
            "code": "respawn",
            "message": "Start a new assignment after checking the login.",
            "secret": "must-not-leak"
        });
        let result = page(&explicit, &json!({"id": ID})).unwrap();
        assert_eq!(result["error"], "worker failed retry later");
        assert_eq!(result["recovery"]["code"], "respawn");
        assert_eq!(
            result["recovery"]["message"],
            "Start a new assignment after checking the login."
        );
        assert!(result["recovery"].get("secret").is_none());
        assert!(!result.to_string().contains("must-not-leak"));

        let mut huge = record("failed", "");
        huge["error"] = json!("x".repeat(1000));
        huge["recovery"] = json!({"message": "y".repeat(1000), "code": "z".repeat(500)});
        let result = page(&huge, &json!({"id": ID})).unwrap();
        assert_eq!(
            result["error"].as_str().unwrap().chars().count(),
            MAX_NOTE_CHARS
        );
        assert_eq!(
            result["recovery"]["message"]
                .as_str()
                .unwrap()
                .chars()
                .count(),
            MAX_NOTE_CHARS
        );
        assert_eq!(
            result["recovery"]["code"].as_str().unwrap().chars().count(),
            MAX_CODE_CHARS
        );

        let mut ignored = record("failed", "");
        ignored["error"] = json!({"unexpected": "secret"});
        ignored["recovery"] = json!(42);
        let result = page(&ignored, &json!({"id": ID})).unwrap();
        assert!(result.get("error").is_none());
        assert!(result.get("recovery").is_none());
        assert!(!result.to_string().contains("secret"));
    }

    #[test]
    fn output_is_compact_and_whitelisted() {
        let mut value = record("done", "ok");
        value["title"] = json!(format!("{}\n{}", "t".repeat(500), "hidden"));
        value["profile"] = json!(format!("{}\u{0007}{}", "p".repeat(500), "hidden"));
        value["finished"] = json!(1700000000.25);
        value["thread"] = json!("thread-secret");
        value["task"] = json!("prompt-secret");
        value["preview"] = json!("preview-secret");
        value["samples"] = json!([1, 2, 3]);
        value["usage"] = json!({"input": 5});
        let result = page(&value, &json!({"id": ID})).unwrap();
        assert_eq!(result["finished"], json!(1700000000.25));
        assert_eq!(
            result["title"].as_str().unwrap().chars().count(),
            MAX_TITLE_CHARS
        );
        assert_eq!(
            result["profile"].as_str().unwrap().chars().count(),
            MAX_PROFILE_CHARS
        );
        assert!(!result["title"].as_str().unwrap().contains('\n'));
        assert!(!result["profile"].as_str().unwrap().contains('\u{0007}'));
        for forbidden in [
            "thread", "task", "prompt", "preview", "samples", "usage", "terminal", "shell",
            "leader",
        ] {
            assert!(result.get(forbidden).is_none(), "{forbidden}");
        }
        let serialized = result.to_string();
        for secret in ["thread-secret", "prompt-secret", "preview-secret", "hidden"] {
            assert!(!serialized.contains(secret), "{secret}");
        }
        assert!(serialized.len() < 2048);

        let mut odd_finished = record("done", "ok");
        odd_finished["finished"] = json!("soon");
        assert!(
            page(&odd_finished, &json!({"id": ID}))
                .unwrap()
                .get("finished")
                .is_none()
        );
        odd_finished["finished"] = Value::Null;
        assert!(
            page(&odd_finished, &json!({"id": ID}))
                .unwrap()
                .get("finished")
                .is_none()
        );
    }
}
