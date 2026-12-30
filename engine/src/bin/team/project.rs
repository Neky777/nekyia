use super::{Result, Value, json};
use std::{
    ffi::{CStr, CString},
    fs::File,
    io::{Read, Seek, SeekFrom},
    os::{
        fd::{AsRawFd, FromRawFd, IntoRawFd},
        unix::ffi::OsStrExt,
    },
    path::{Component, Path},
};

fn blocked(name: &str) -> bool {
    let lower = name.to_ascii_lowercase();
    matches!(
        lower.as_str(),
        ".git"
            | ".ssh"
            | ".aws"
            | ".gnupg"
            | ".npmrc"
            | ".netrc"
            | "credentials"
            | "credentials.json"
            | "auth.json"
            | "id_rsa"
            | "id_ed25519"
    ) || lower.starts_with(".env")
        || lower.ends_with(".pem")
        || lower.ends_with(".key")
}

// Walk from an open project directory, never following a link in any component.
fn open(root: &Path, path: &str) -> Result<File> {
    let mut file = File::open(root).map_err(|_| "cannot open project")?;
    for part in Path::new(path).components() {
        if part == Component::CurDir {
            continue;
        }
        let Component::Normal(name) = part else {
            return Err("use a relative project path");
        };
        if blocked(&name.to_string_lossy()) {
            return Err("private file");
        }
        let name = CString::new(name.as_bytes()).map_err(|_| "invalid path")?;
        let fd = unsafe {
            libc::openat(
                file.as_raw_fd(),
                name.as_ptr(),
                libc::O_RDONLY
                    | libc::O_CLOEXEC
                    | libc::O_NONBLOCK
                    | libc::O_NOFOLLOW
                    | libc::O_NOCTTY,
            )
        };
        if fd < 0 {
            return Err("cannot open project path");
        }
        file = unsafe { File::from_raw_fd(fd) };
    }
    Ok(file)
}

pub fn read(root: &Path, name: &str, args: &Value) -> Result<Value> {
    let path = args["path"].as_str().ok_or("path required")?;
    let mut file = open(root, path)?;
    let meta = file.metadata().map_err(|_| "stat failed")?;
    if name == "list_files" {
        if !meta.is_dir() {
            return Err("not a directory");
        }
        let dir = unsafe { libc::fdopendir(file.as_raw_fd()) };
        if dir.is_null() {
            return Err("cannot list directory");
        }
        let _ = file.into_raw_fd(); // owned by DIR until closedir
        let mut names = vec![];
        while names.len() < 512 {
            let entry = unsafe { libc::readdir(dir) };
            if entry.is_null() {
                break;
            }
            let n = unsafe { CStr::from_ptr((*entry).d_name.as_ptr()) }.to_string_lossy();
            if n == "." || n == ".." || blocked(&n) || unsafe { (*entry).d_type } == libc::DT_LNK {
                continue;
            }
            names.push(n.into_owned());
        }
        unsafe { libc::closedir(dir) };
        names.sort();
        return Ok(json!({"entries":names,"limit":512}));
    }
    if !meta.is_file() {
        return Err("not a regular file");
    }
    let offset = args["offset"].as_u64().unwrap_or(0);
    file.seek(SeekFrom::Start(offset))
        .map_err(|_| "invalid offset")?;
    let mut bytes = vec![];
    file.take(32768)
        .read_to_end(&mut bytes)
        .map_err(|_| "read failed")?;
    let text = match std::str::from_utf8(&bytes) {
        Ok(s) => s,
        Err(e) if e.valid_up_to() > 0 && e.error_len().is_none() => {
            std::str::from_utf8(&bytes[..e.valid_up_to()]).unwrap()
        }
        Err(_) => return Err("invalid UTF-8 or offset"),
    };
    Ok(json!({"text":text,"next":offset+text.len() as u64, "size":meta.len()}))
}
