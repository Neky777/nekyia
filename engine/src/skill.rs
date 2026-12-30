//! Install one reviewed GitHub skill, identically on Mac and Linux. Never
//! execute files or replace an existing directory. All paths below the
//! project are relative to directory descriptors, including the final move.
use serde_json::Value;
use std::collections::HashSet;
use std::ffi::CString;
use std::fs::File;
use std::io::{self, Read, Write};
use std::os::fd::{AsRawFd, FromRawFd};
use std::path::Path;

fn invalid() -> io::Error {
    io::ErrorKind::InvalidInput.into()
}
fn component(s: &str) -> bool {
    !s.is_empty()
        && s.len() <= 120
        && !s.starts_with('.')
        && s.bytes()
            .all(|c| c.is_ascii_alphanumeric() || b"_.-".contains(&c))
}
fn string(s: &str) -> io::Result<CString> {
    CString::new(s).map_err(|_| invalid())
}
fn subdir(parent: &File, name: &str, exclusive: bool) -> io::Result<File> {
    let leaf = string(name)?;
    let fd = parent.as_raw_fd();
    if unsafe { libc::mkdirat(fd, leaf.as_ptr(), 0o700) } < 0 {
        let e = io::Error::last_os_error();
        if exclusive || e.kind() != io::ErrorKind::AlreadyExists {
            return Err(e);
        }
    }
    let sub = unsafe {
        libc::openat(
            fd,
            leaf.as_ptr(),
            libc::O_DIRECTORY | libc::O_RDONLY | libc::O_NOFOLLOW | libc::O_CLOEXEC,
        )
    };
    if sub < 0 {
        return Err(io::Error::last_os_error());
    }
    Ok(unsafe { File::from_raw_fd(sub) })
}

pub(crate) fn publish(parent: &File, from: &str, to: &str) -> io::Result<()> {
    let fd = parent.as_raw_fd();
    let (a, b) = (string(from)?, string(to)?);
    #[cfg(target_os = "linux")]
    let status = unsafe {
        libc::syscall(
            libc::SYS_renameat2,
            fd,
            a.as_ptr(),
            fd,
            b.as_ptr(),
            libc::RENAME_NOREPLACE,
        )
    };
    #[cfg(target_os = "macos")]
    let status = unsafe { libc::renameatx_np(fd, a.as_ptr(), fd, b.as_ptr(), libc::RENAME_EXCL) };
    if status < 0 {
        return Err(io::Error::last_os_error());
    }
    Ok(())
}

pub const MAX_FILES: usize = 512;
pub const MAX_MANIFEST: usize = 160 * 1024;

pub fn install(spec: &Value, mut data: impl Read) -> io::Result<()> {
    let base = spec["path"].as_str().ok_or_else(invalid)?;
    let source = Path::new(base);
    if !source.is_absolute() || source.canonicalize()? != source {
        return Err(invalid());
    }
    let dest = spec["dest"].as_str().ok_or_else(invalid)?;
    if !matches!(
        dest,
        ".agents" | ".claude" | ".opencode" | ".cursor" | ".pi"
    ) {
        return Err(invalid());
    }
    let name = spec["name"]
        .as_str()
        .filter(|s| component(s) && s.len() <= 64)
        .ok_or_else(invalid)?;
    let list = spec["files"]
        .as_array()
        .filter(|list| list.len() <= MAX_FILES)
        .ok_or_else(invalid)?;
    let mut entries = Vec::new();
    let mut unique = HashSet::new();
    let mut remaining = 8 * 1024 * 1024;
    for row in list {
        let path = row["path"].as_str().ok_or_else(invalid)?;
        let len = row["bytes"]
            .as_u64()
            .filter(|n| *n <= remaining)
            .ok_or_else(invalid)?;
        remaining -= len;
        let parts: Vec<&str> = path.split('/').collect();
        if parts.len() > 9
            || path.len() > 200
            || !parts.iter().all(|p| component(p))
            || !unique.insert(path.to_ascii_lowercase())
        {
            return Err(invalid());
        }
        let mut body = vec![0; len as usize];
        data.read_exact(&mut body)?;
        entries.push((parts, body));
    }
    if !entries
        .iter()
        .any(|(p, b)| p.as_slice() == ["SKILL.md"] && !b.is_empty())
    {
        return Err(invalid());
    }
    let project = File::open(source)?;
    let folder = subdir(&subdir(&project, dest, false)?, "skills", false)?;
    let mut bytes = [0; 12];
    File::open("/dev/urandom")?.read_exact(&mut bytes)?;
    let stage = format!(
        ".nekyia-{}",
        bytes.iter().map(|b| format!("{b:02x}")).collect::<String>()
    );
    let tmp = subdir(&folder, &stage, true)?;
    let mut created = Vec::new();
    let mut dirs = Vec::new();
    let result = (|| {
        for (parts, body) in entries {
            let (leaf, path) = parts.split_last().unwrap();
            let mut dir = tmp.try_clone()?;
            for part in path {
                let next = subdir(&dir, part, false)?;
                dirs.push((dir, string(part)?));
                dir = next;
            }
            let file = string(leaf)?;
            let flags =
                libc::O_CREAT | libc::O_EXCL | libc::O_NOFOLLOW | libc::O_WRONLY | libc::O_CLOEXEC;
            let fd = unsafe {
                libc::openat(dir.as_raw_fd(), file.as_ptr(), flags, 0o600 as libc::c_int)
            };
            if fd < 0 {
                return Err(io::Error::last_os_error());
            }
            created.push((dir, file));
            let mut handle = unsafe { File::from_raw_fd(fd) };
            handle.write_all(&body)?;
            handle.sync_all()?;
        }
        publish(&folder, &stage, name)
    })();
    if result.is_err() {
        for (parent, leaf) in created {
            unsafe {
                libc::unlinkat(parent.as_raw_fd(), leaf.as_ptr(), 0);
            }
        }
        for (parent, leaf) in dirs.into_iter().rev() {
            unsafe {
                libc::unlinkat(parent.as_raw_fd(), leaf.as_ptr(), libc::AT_REMOVEDIR);
            }
        }
        unsafe {
            libc::unlinkat(
                folder.as_raw_fd(),
                string(&stage)?.as_ptr(),
                libc::AT_REMOVEDIR,
            );
        }
    }
    result
}

pub fn local() -> io::Result<()> {
    let mut input = io::stdin().lock();
    let mut bytes = [0; 4];
    input.read_exact(&mut bytes)?;
    let n = u32::from_be_bytes(bytes);
    if n > 32768 {
        return Err(invalid());
    }
    let mut buf = vec![0; n as usize];
    input.read_exact(&mut buf)?;
    let spec: Value = serde_json::from_slice(&buf)?;
    install(&spec, input)
}
#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;
    use std::fs;
    #[test]
    fn private_install_rejects_overwrite_escape_and_links() {
        let base = std::env::temp_dir()
            .canonicalize()
            .unwrap()
            .join(format!("skill-fixture-{}", std::process::id()));
        fs::create_dir(&base).unwrap();
        let mut spec = json!({"path":base,"dest":".agents","name":"test","files":[{"path":"SKILL.md","bytes":2},{"path":"scripts/one.py","bytes":2}]});
        install(&spec, b"ok42".as_slice()).unwrap();
        assert!(install(&spec, b"no00".as_slice()).is_err());
        assert_eq!(
            fs::read(base.join(".agents/skills/test/SKILL.md")).unwrap(),
            b"ok"
        );
        assert_eq!(
            fs::read_dir(base.join(".agents/skills")).unwrap().count(),
            1
        );
        spec["files"][1]["path"] = json!("../oops");
        assert!(install(&spec, b"ok42".as_slice()).is_err());
        spec["files"][1]["path"] = json!("more");
        spec["dest"] = json!(".pi");
        std::os::unix::fs::symlink(&base, base.join(".pi")).unwrap();
        assert!(install(&spec, b"ok42".as_slice()).is_err());
        assert!(!base.join("skills").exists());
        fs::remove_dir_all(base).unwrap();
    }
}
