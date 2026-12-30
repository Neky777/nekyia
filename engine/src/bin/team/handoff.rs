//! A settings change restarts the leader CLI to replace its native permissions.
//! Rotate a marker only for this project and this conversation. An ordinary
//! pipe close (quit, cancellation, crash) must still cancel a running worker.
use super::{Result, Value, jobs};
use std::{
    fs::{self, File, OpenOptions},
    io::{self, Read, Write},
    os::unix::fs::{MetadataExt, OpenOptionsExt},
    path::{Path, PathBuf},
};

pub fn leader(id: &str) -> Result<&str> {
    if id.len() == 36
        && id.bytes().enumerate().all(|(i, c)| match i {
            8 | 13 | 18 | 23 => c == b'-',
            _ => c.is_ascii_hexdigit(),
        })
    {
        Ok(id)
    } else {
        Err("invalid leader ID")
    }
}

fn marker(dir: &Path, id: &str) -> PathBuf {
    dir.join(format!(".handoff-{}", id.to_ascii_lowercase()))
}

pub fn prepare(dir: &Path, id: &str) -> Result<()> {
    let dest = marker(dir, leader(id)?);
    let meta = dir.symlink_metadata().map_err(|_| "missing state")?;
    if !dir.is_absolute()
        || !meta.is_dir()
        || meta.uid() != unsafe { libc::geteuid() }
        || meta.mode() & 0o077 != 0
    {
        return Err("invalid team state");
    }
    // Preview 13 guards always cancel on EOF. Never silently interrupt one.
    for entry in fs::read_dir(dir).map_err(|_| "cannot list jobs")? {
        let name = entry.map_err(|_| "cannot read job")?.file_name();
        if let Some(job) = name.to_str().and_then(|s| s.strip_suffix(".json"))
            && jobs::safe_id(job)
        {
            let record = jobs::read(dir, job)?;
            if record["status"] == "running" && record["leader"].is_null() {
                return Err("legacy worker still running");
            }
        }
    }
    let token = jobs::unique()?;
    let tmp = dir.join(format!(".switch-{token}"));
    let mut f = OpenOptions::new()
        .write(true)
        .create_new(true)
        .mode(0o600)
        .open(&tmp)
        .map_err(|_| "cannot prepare handoff")?;
    if f.write_all(token.as_bytes())
        .and_then(|_| fs::rename(&tmp, dest))
        .is_err()
    {
        let _ = fs::remove_file(tmp);
        return Err("cannot signal handoff");
    }
    Ok(())
}

pub fn token(dir: &Path, id: &str) -> Result<String> {
    let f = match OpenOptions::new()
        .read(true)
        .custom_flags(libc::O_NONBLOCK | libc::O_NOFOLLOW)
        .open(marker(dir, id))
    {
        Ok(f) => f,
        Err(e) if e.kind() == io::ErrorKind::NotFound => return Ok(String::new()),
        Err(_) => return Err("unavailable handoff state"),
    };
    let mut value = String::new();
    f.take(24)
        .read_to_string(&mut value)
        .map_err(|_| "invalid handoff")?;
    if jobs::safe_id(&value) {
        Ok(value)
    } else {
        Err("invalid handoff")
    }
}

// The first 24 bytes identify the handoff. Mark it as claimed only after the
// replacement bridge holds the lock. The OS releases the lock even on SIGKILL.
// A subsequent intentional restart atomically replaces the entire file.
pub fn claim(dir: &Path, owner: &str) -> Result<File> {
    let f = OpenOptions::new()
        .read(true)
        .write(true)
        .custom_flags(libc::O_NOFOLLOW | libc::O_NONBLOCK)
        .open(marker(dir, owner))
        .map_err(|_| "missing handoff")?;
    f.lock_shared().map_err(|_| "cannot hold handoff")?;
    let meta = f.metadata().map_err(|_| "unavailable handoff")?;
    if !meta.is_file() || meta.nlink() != 1 || !(24..=25).contains(&meta.len()) {
        return Err("invalid handoff");
    }
    f.set_len(25).map_err(|_| "cannot claim handoff")?;
    Ok(f)
}

pub fn pending_or_owned(dir: &Path, owner: &str) -> bool {
    let Ok(f) = OpenOptions::new()
        .read(true)
        .custom_flags(libc::O_NOFOLLOW | libc::O_NONBLOCK)
        .open(marker(dir, owner))
    else {
        return false;
    };
    f.metadata().is_ok_and(|meta| meta.len() == 24)
        || matches!(f.try_lock(), Err(fs::TryLockError::WouldBlock))
}

pub fn changed(dir: &Path, owner: &Value, previous: &Value) -> bool {
    owner
        .as_str()
        .zip(previous.as_str())
        .is_some_and(|(id, old)| {
            token(dir, id).is_ok_and(|value| !value.is_empty() && value != old)
        })
}

// The guard inherits this otherwise unused descriptor. A kernel lock lets the
// next bridge distinguish a live worker from an abandoned "running" report.
pub fn lease(dir: &Path, job: &str) -> PathBuf {
    dir.join(format!(".live-{job}"))
}
pub fn acquire(dir: &Path, job: &str) -> io::Result<File> {
    let f = OpenOptions::new()
        .create_new(true)
        .write(true)
        .mode(0o600)
        .open(lease(dir, job))?;
    f.try_lock()?;
    Ok(f)
}
pub fn running(dir: &Path, job: &str) -> bool {
    OpenOptions::new()
        .read(true)
        .custom_flags(libc::O_NOFOLLOW | libc::O_NONBLOCK)
        .open(lease(dir, job))
        .is_ok_and(|file| matches!(file.try_lock(), Err(fs::TryLockError::WouldBlock)))
}
pub fn inherited(dir: &Path, owner: &str) -> Result<Vec<String>> {
    let mut ids = vec![];
    for e in fs::read_dir(dir).map_err(|_| "cannot list live jobs")? {
        let e = e.map_err(|_| "cannot list live jobs")?;
        let name = e.file_name();
        if let Some(id) = name.to_str().and_then(|s| s.strip_prefix(".live-"))
            && jobs::safe_id(id)
            && running(dir, id)
        {
            let row = jobs::read(dir, id)?;
            if row["leader"] == owner && (row["status"] == "running" || row["status"] == "idle") {
                ids.push(id.to_owned());
            }
        }
    }
    Ok(ids)
}

pub fn cancel(dir: &Path, id: &str) -> Result<()> {
    let file = dir.join(format!("{id}.cancel"));
    match OpenOptions::new()
        .write(true)
        .create_new(true)
        .mode(0o600)
        .open(file)
    {
        Ok(_) => Ok(()),
        Err(e) if e.kind() == io::ErrorKind::AlreadyExists => Ok(()),
        Err(_) => Err("cannot cancel worker"),
    }
}
