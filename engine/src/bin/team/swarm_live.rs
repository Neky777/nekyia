//! Commands target just the current detached swarm. Only that process can
//! modify its roster, send to its peers or acknowledge a mutation.
use super::{Result, Value, jobs, json, save, status};
use nekyia_session::team_space::{channel, lock, read, swarm_chat, text, write};
use std::{
    collections::BTreeMap, fs, os::unix::fs::MetadataExt, path::Path, thread, time::Duration,
};

const COMMAND: &str = ".swarm-action-v1";
const MAX_ACTIONS: usize = 128;
const MAX_EVENTS: usize = 40;
const MAX_TEXT: usize = 2000;

fn request_id<'a>(a: &'a Value, row: &Value) -> Result<&'a str> {
    let id = a["id"].as_str().ok_or("missing swarm ID")?;
    if !jobs::safe_id(id) || row["id"] != id || row["status"] != "running" || row["live"] != true {
        return Err("swarm changed; refresh first");
    }
    let request = a["request"].as_str().ok_or("missing request ID")?;
    if request.len() != 36
        || !request.bytes().enumerate().all(|(i, b)| {
            if matches!(i, 8 | 13 | 18 | 23) {
                b == b'-'
            } else {
                b.is_ascii_hexdigit()
            }
        })
    {
        return Err("invalid request ID");
    }
    // A running coordinator may predate scoped chat. Never downgrade a send
    // to the old operation, whose only meaning is broadcast.
    if a["op"] == "swarm_chat" && row["chat"] != true {
        return Err("this swarm does not support chat");
    }
    Ok(request)
}

pub(super) enum Action<'a> {
    Add(&'a str),
    Chat(Chat<'a>),
}

pub(super) struct Chat<'a> {
    pub to: &'a str,
    body: &'a str,
    reply_to: Option<u64>,
}

fn retained(row: &Value, seq: u64) -> Option<&Value> {
    row["events"].as_array()?.iter().find(|e| e["seq"] == seq)
}

fn preview(parent: &Value) -> Result<String> {
    let mut quote = text(parent, "text", 2048)?
        .split_whitespace()
        .collect::<Vec<_>>()
        .join(" ");
    quote.truncate(quote.floor_char_boundary(160));
    Ok(quote)
}

fn action<'a>(a: &'a Value, row: &Value) -> Result<Action<'a>> {
    let member = |id: &str| {
        jobs::safe_id(id)
            && row["members"]
                .as_array()
                .is_some_and(|list| list.iter().any(|m| m["id"] == id))
    };
    let to = match a["op"].as_str() {
        Some("swarm_add") => {
            let id = text(a, "member", 24)?;
            if !member(id) {
                return Err("select a current swarm peer");
            }
            return Ok(Action::Add(id));
        }
        Some("swarm_message") => {
            if a.get("to").is_some_and(|to| to != "all") || a.get("replyTo").is_some() {
                return Err("use swarm_chat for a recipient or reply");
            }
            "all"
        }
        Some("swarm_chat") => a["to"]
            .as_str()
            .filter(|id| *id == "all" || member(id))
            .ok_or("select all or a current swarm peer")?,
        _ => return Err("unknown swarm action"),
    };
    let body = text(a, "text", MAX_TEXT)?;
    let reply_to = a
        .get("replyTo")
        .map(|v| v.as_u64().filter(|n| *n > 0).ok_or("invalid swarm reply"))
        .transpose()?;
    Ok(Action::Chat(Chat { to, body, reply_to }))
}

impl Chat<'_> {
    fn resolve(&self, row: &Value) -> Result<Option<(u64, String)>> {
        let Some(seq) = self.reply_to else {
            return Ok(None);
        };
        let parent = retained(row, seq).ok_or("swarm message expired; refresh first")?;
        if parent["kind"] == "user" && parent["to"] != "all" && parent["to"] != self.to {
            return Err("reply to the original recipient");
        }
        Ok(Some((seq, preview(parent)?)))
    }

    pub(super) fn deliver(&self, dir: &Path, row: &mut Value) -> Result<String> {
        let reply = self.resolve(row)?;
        let ids: Vec<_> = row["members"]
            .as_array()
            .unwrap()
            .iter()
            .filter_map(|m| m["id"].as_str())
            .filter(|id| self.to == "all" || *id == self.to)
            .collect();
        let mut entry = json!({"kind":"user","author":"user","to":self.to,"text":self.body});
        let delivered = if let Some((seq, quote)) = &reply {
            entry["replyTo"] = json!(seq);
            entry["quote"] = json!(quote);
            format!("Reply to #{seq} «{quote}»\n{}", self.body)
        } else {
            self.body.to_owned()
        };
        // Keep the full user text even when a quoted prefix would exceed
        // the inbox text limit. The inbox also carries the structured quote.
        let body = if delivered.len() <= MAX_TEXT {
            &delivered
        } else {
            self.body
        };
        swarm_chat(
            dir,
            &ids,
            body,
            reply.as_ref().map(|(seq, quote)| (*seq, quote.as_str())),
        )?;
        event(row, entry);
        Ok(delivered.replace('\t', " "))
    }
}

fn reply(row: Value, request: &str) -> Result<Value> {
    if let Some(error) = row["actions"][request].as_str() {
        return Ok(json!({"error":error}));
    }
    Ok(row)
}

pub(super) fn submit(dir: &Path, a: &Value) -> Result<Value> {
    let path = dir.join(COMMAND);
    let key;
    {
        let _guard = lock(dir, ".swarm-submit-lock")?;
        let row = status(dir)?;
        key = request_id(a, &row)?;
        let command = action(a, &row)?;
        // A replay still needs a valid recipient and payload, but its
        // original parent may have left the retained window.
        if !row["actions"][key].is_null() {
            return reply(row, key);
        }
        if let Action::Chat(chat) = command {
            chat.resolve(&row)?;
        }
        if row["actions"]
            .as_object()
            .is_some_and(|m| m.len() >= MAX_ACTIONS)
        {
            return Err("swarm command limit reached");
        }
        if let Some(bytes) = read(&path, 8192)? {
            let pending: Value =
                serde_json::from_slice(&bytes).map_err(|_| "invalid swarm command")?;
            if pending["request"] != key || pending["id"] != a["id"] {
                return Err("another swarm change is pending");
            }
        } else {
            let input = serde_json::to_vec(a).map_err(|_| "invalid swarm command")?;
            if input.len() > 8192 {
                return Err("swarm command too large");
            }
            write(&path, &input)?;
        }
    }
    // A successful response means applied, never merely queued. The caller
    // can reconnect and check status after a lost response without replay.
    for _ in 0..60 {
        thread::sleep(Duration::from_millis(80));
        if path.exists() {
            continue;
        }
        let row = status(dir)?;
        if row["id"] == a["id"] && !row["actions"][key].is_null() {
            return reply(row, key);
        }
        break;
    }
    Err("check swarm status before retrying")
}

pub(super) fn clear(dir: &Path) {
    let _ = fs::remove_file(dir.join(COMMAND));
}

pub(super) fn command(
    dir: &Path,
    row: &mut Value,
    apply: impl FnOnce(Action<'_>, &mut Value) -> Result<()>,
) -> Result<()> {
    let Some(bytes) = read(&dir.join(COMMAND), 8192)? else {
        return Ok(());
    };
    if let Ok(a) = serde_json::from_slice::<Value>(&bytes)
        && let Ok(key) = request_id(&a, row)
        && row["actions"][key].is_null()
        && row["actions"]
            .as_object()
            .is_some_and(|m| m.len() < MAX_ACTIONS)
    {
        // New peer traffic may have evicted the parent since submission.
        let result = action(&a, row).and_then(|action| apply(action, row));
        row["actions"][key] = match result {
            Ok(()) => json!(true),
            Err(err) => json!(err),
        };
        save(dir, row)?;
    }
    clear(dir);
    Ok(())
}

fn event(row: &mut Value, mut entry: Value) -> u64 {
    let seq = row["eventSeq"].as_u64().unwrap() + 1;
    row["eventSeq"] = json!(seq);
    entry["seq"] = json!(seq);
    entry["round"] = row["round"].clone();
    let events = row["events"].as_array_mut().unwrap();
    if events.len() >= MAX_EVENTS {
        events.remove(0);
    }
    events.push(entry);
    seq
}

#[derive(Default)]
pub(super) struct Feed {
    seen: u64,
    version: Option<(u64, i64, i64)>,
    // Peer help references use the project inbox sequence, not the Swarm's.
    help: BTreeMap<u64, u64>,
}
impl Feed {
    // Inbox writes are atomic replacements. Skip decoding unchanged history.
    // Never import traffic from a regular team or an earlier swarm run.
    pub(super) fn collect(&mut self, dir: &Path, row: &mut Value) -> bool {
        let Ok(info) = fs::symlink_metadata(dir.join(".inbox-v1")) else {
            return false;
        };
        let version = (info.ino(), info.mtime(), info.mtime_nsec());
        if Some(version) == self.version {
            return false;
        }
        let Ok(batch) = channel(dir, "user", &json!({"op":"inbox","after":self.seen}), true) else {
            return false;
        };
        let Some(entries) = batch["entries"].as_array() else {
            return false;
        };
        if self.seen == 0 || entries.len() < 200 {
            self.version = Some(version);
        }
        let mut changed = false;
        for msg in entries {
            self.seen = self.seen.max(msg["seq"].as_u64().unwrap_or(0));
            let peers = row["members"].as_array().unwrap();
            let Some(i) = peers.iter().position(|p| p["id"] == msg["from"]) else {
                continue;
            };
            if msg["kind"] != "message"
                || msg["type"] == "ack"
                || !(msg["to"] == "all"
                    || msg["to"] == "user"
                    || peers.iter().any(|p| p["id"] == msg["to"]))
            {
                continue;
            }
            let Ok(body) = text(msg, "text", 2048) else {
                continue;
            };
            let author = format!(
                "{} · {}",
                i + 1,
                peers[i]["profile"].as_str().unwrap_or("peer")
            );
            let mut entry = json!({"kind":"peer","author":author,"text":body,
                "member":msg["from"],"to":msg["to"]});
            if msg["type"] == "reply"
                && let Some(reference) = msg["ref"].as_u64()
                && let Some(&seq) = self.help.get(&reference)
                && let Some(parent) = retained(row, seq)
                && parent["member"] == msg["to"]
                && parent["to"] == msg["from"]
                && let Ok(quote) = preview(parent)
            {
                entry["replyTo"] = json!(seq);
                entry["quote"] = json!(quote);
            }
            let seq = event(row, entry);
            if msg["type"] == "help"
                && let Some(reference) = msg["seq"].as_u64()
            {
                self.help.insert(reference, seq);
                if self.help.len() > MAX_EVENTS {
                    self.help.pop_first();
                }
            }
            changed = true;
        }
        changed
    }
}
