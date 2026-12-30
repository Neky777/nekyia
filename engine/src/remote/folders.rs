//! Read-only folder picker. The bridge runs in its install directory, so
//! only an omitted path selects HOME, never the process working directory.
use serde_json::{Value, json};
use std::{fs, io, path::Path};

const MAX_SCANNED: usize = 8192;
const MAX_NAMES: usize = 512;
const MAX_BYTES: usize = 64 * 1024;

pub(super) fn list(spec: &Value, home: Option<&str>) -> io::Result<Vec<u8>> {
    let requested = match spec.get("path") {
        None => home,
        Some(value) => value.as_str(),
    }
    .filter(|s| Path::new(s).is_absolute() && !s.chars().any(char::is_control))
    .ok_or(io::ErrorKind::InvalidInput)?;
    let dir = fs::canonicalize(requested)?;
    let path = dir
        .to_str()
        .filter(|s| !s.chars().any(char::is_control))
        .ok_or(io::ErrorKind::InvalidData)?;

    // Budget the escaped JSON strings, commas and fixed envelope separately.
    let mut bytes = 64 + serde_json::to_vec(path)?.len();
    if bytes > MAX_BYTES {
        return Err(io::ErrorKind::InvalidData.into());
    }
    let mut names = Vec::new();
    let mut truncated = false;
    for (i, entry) in fs::read_dir(&dir)?.enumerate() {
        if i == MAX_SCANNED {
            truncated = true;
            break;
        }
        let entry = entry?;
        if !entry.file_type()?.is_dir() {
            continue;
        }
        let Ok(name) = entry.file_name().into_string() else {
            continue;
        };
        if name.chars().any(char::is_control) {
            continue;
        }
        bytes += serde_json::to_vec(&name)?.len() + 1;
        if names.len() == MAX_NAMES || bytes > MAX_BYTES {
            truncated = true;
            break;
        }
        names.push(name);
    }
    names.sort_unstable();
    Ok(serde_json::to_vec(&json!({
        "path": path, "names": names, "truncated": truncated
    }))?)
}
