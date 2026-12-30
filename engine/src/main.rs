//! One process owns exactly one PTY. The Mac app passes a private, bound
//! Unix listener as fd 0. No agent data or terminal history goes to disk.
mod pty;
#[cfg(target_os = "linux")]
mod remote;
use nekyia_session::skill;
mod worker_input;

use pty::{Pty, Size, check, flush};
use std::{
    collections::VecDeque,
    fs,
    io::{self, Read, Write},
    os::{
        fd::{AsRawFd, FromRawFd, RawFd},
        unix::{
            fs::MetadataExt,
            net::{UnixListener, UnixStream},
            process::ExitStatusExt,
        },
    },
    path::PathBuf,
    sync::atomic::{AtomicI32, Ordering},
    time::Duration,
};

const MAX_OUTPUT: usize = 8 << 20;
const MAX_INPUT: usize = 1 << 20;
const READ: i16 = libc::POLLIN;
const WRITE: i16 = libc::POLLOUT;
const BROKEN: i16 = libc::POLLERR | libc::POLLHUP | libc::POLLNVAL;

struct SocketPath(PathBuf, u64);
impl Drop for SocketPath {
    fn drop(&mut self) {
        if fs::symlink_metadata(&self.0).is_ok_and(|m| m.ino() == self.1) {
            let _ = fs::remove_file(&self.0);
        }
    }
}

#[cfg(not(target_os = "linux"))]
fn same_user(stream: &UnixStream) -> bool {
    let (mut uid, mut gid) = (0, 0);
    unsafe {
        libc::getpeereid(stream.as_raw_fd(), &mut uid, &mut gid) == 0 && uid == libc::geteuid()
    }
}

#[cfg(target_os = "linux")]
fn same_user(stream: &UnixStream) -> bool {
    unsafe {
        let mut creds = std::mem::zeroed::<libc::ucred>();
        let mut size = std::mem::size_of::<libc::ucred>() as libc::socklen_t;
        libc::getsockopt(
            stream.as_raw_fd(),
            libc::SOL_SOCKET,
            libc::SO_PEERCRED,
            (&mut creds as *mut libc::ucred).cast(),
            &mut size,
        ) == 0
            && size as usize == std::mem::size_of::<libc::ucred>()
            && creds.uid == libc::geteuid()
    }
}

// Wake poll for child exit even when another job inherited the slave.
// The handler only uses an atomic and an async-signal-safe write.
static WAKE: AtomicI32 = AtomicI32::new(-1);
extern "C" fn wake(sig: i32) {
    let byte = sig as u8;
    unsafe {
        libc::write(WAKE.load(Ordering::Relaxed), (&byte as *const u8).cast(), 1);
    }
}

fn signals() -> io::Result<(UnixStream, UnixStream)> {
    let (rx, tx) = UnixStream::pair()?;
    tx.set_nonblocking(true)?;
    WAKE.store(tx.as_raw_fd(), Ordering::Relaxed);
    unsafe {
        for sig in [libc::SIGCHLD, libc::SIGTERM, libc::SIGINT] {
            if libc::signal(sig, wake as *const () as _) == libc::SIG_ERR {
                return Err(io::Error::last_os_error());
            }
        }
        libc::signal(libc::SIGHUP, libc::SIG_IGN);
    }
    Ok((rx, tx))
}

fn fd(raw: RawFd, events: i16) -> libc::pollfd {
    libc::pollfd {
        fd: raw,
        events,
        revents: 0,
    }
}

#[derive(Default)]
struct Link {
    stream: Option<UnixStream>,
    incoming: Vec<u8>,
    queue: VecDeque<u8>,
    attached: bool,
}

impl Link {
    fn disconnect(&mut self) {
        *self = Self::default();
    }
    fn watch(&self, can_read: bool) -> libc::pollfd {
        let mut events = if can_read { READ } else { 0 };
        if !self.queue.is_empty() {
            events |= WRITE;
        }
        fd(self.stream.as_ref().map_or(-1, AsRawFd::as_raw_fd), events)
    }
    fn packet(&mut self, kind: u8, value: u32) {
        self.queue.push_back(kind);
        self.queue.extend(value.to_be_bytes());
    }
    fn output(&mut self, data: &[u8]) {
        if !self.attached || data.is_empty() {
            return;
        }
        // A stalled window must never stop the agent. A new attachment gets a
        // fresh screen instead of an incomplete tail of the old stream.
        if self.queue.len() + data.len() + 5 > MAX_OUTPUT {
            self.disconnect();
            return;
        }
        self.packet(b'D', data.len() as u32);
        self.queue.extend(data);
    }
    fn read(&mut self) -> io::Result<()> {
        let mut bytes = [0u8; 32768];
        match self.stream.as_mut().unwrap().read(&mut bytes) {
            Ok(0) => return Err(io::ErrorKind::UnexpectedEof.into()),
            Ok(n) => self.incoming.extend_from_slice(&bytes[..n]),
            Err(e)
                if e.kind() == io::ErrorKind::WouldBlock
                    || e.kind() == io::ErrorKind::Interrupted => {}
            Err(e) => return Err(e),
        }
        Ok(())
    }
    fn write(&mut self) {
        if let Some(socket) = &mut self.stream
            && flush(socket, &mut self.queue).is_err()
        {
            self.disconnect();
        }
    }

    fn finish(&mut self, code: i32) -> io::Result<()> {
        self.packet(b'E', code as u32);
        if let Some(mut s) = self.stream.take() {
            s.set_nonblocking(false)?;
            s.set_write_timeout(Some(Duration::from_millis(400)))?;
            s.write_all(self.queue.make_contiguous())?;
        }
        Ok(())
    }

    // v1: A + winsize (four big-endian UInt16), R + winsize, I + u16 + input, X = stop.
    fn consume(&mut self, pty: &mut Pty, input: &mut VecDeque<u8>) -> io::Result<bool> {
        let mut offset = 0;
        while offset < self.incoming.len() {
            let bytes = &self.incoming[offset..];
            match bytes[0] {
                b'X' => return Ok(true),
                b'A' if !self.attached => {
                    if bytes.len() < 9 {
                        break;
                    }
                    pty.resize(Size::decode(&bytes[1..9])?)?;
                    self.attached = true;
                    self.packet(b'H', pty.child.id());
                    let screen = pty.snapshot();
                    self.output(&screen);
                    if !self.attached {
                        return Err(io::ErrorKind::InvalidData.into());
                    }
                    pty.repaint();
                    offset += 9;
                }
                b'R' if self.attached => {
                    if bytes.len() < 9 {
                        break;
                    }
                    pty.resize(Size::decode(&bytes[1..9])?)?;
                    offset += 9;
                }
                b'I' if self.attached => {
                    if bytes.len() < 3 {
                        break;
                    }
                    let count = u16::from_be_bytes([bytes[1], bytes[2]]) as usize;
                    if bytes.len() < count + 3 {
                        break;
                    }
                    input.extend(&bytes[3..3 + count]);
                    offset += 3 + count;
                }
                _ => return Err(io::ErrorKind::InvalidData.into()),
            }
        }
        self.incoming.drain(..offset);
        Ok(false)
    }
}

fn relay(
    listener: UnixListener,
    mut active: Link,
    mut pty: Pty,
    mut wakeup: UnixStream,
    mut worker: Option<worker_input::Control>,
) -> io::Result<()> {
    let mut next = Link::default();
    let mut input = VecDeque::new();
    let mut exit = None;
    let mut pty_closed = false;
    let mut buf = [0u8; 65536];
    loop {
        let mut interests = [
            fd(listener.as_raw_fd(), READ),
            fd(
                if pty_closed {
                    -1
                } else {
                    pty.master.as_raw_fd()
                },
                READ | if input.is_empty() { 0 } else { WRITE },
            ),
            active.watch(input.len() < MAX_INPUT),
            next.watch(true),
            fd(wakeup.as_raw_fd(), READ),
            fd(worker.as_ref().map_or(-1, worker_input::Control::fd), READ),
        ];
        let n = unsafe {
            libc::poll(
                interests.as_mut_ptr(),
                interests.len() as _,
                if exit.is_some() { 10 } else { -1 },
            )
        };
        if n < 0 && io::Error::last_os_error().kind() == io::ErrorKind::Interrupted {
            continue;
        }
        check(n)?;
        let [server, master, current, pending, signal, control] = interests.map(|p| p.revents);
        if signal & READ != 0 {
            let n = wakeup.read(&mut buf)?;
            if buf[..n].iter().any(|&b| b != libc::SIGCHLD as u8) {
                return Ok(());
            }
            exit = pty.child.try_wait()?;
        }
        let before = input.len();
        if current & READ != 0 {
            match active
                .read()
                .and_then(|_| active.consume(&mut pty, &mut input))
            {
                Ok(true) => {
                    // An explicit stop can come from a one-shot controller
                    // while the previous app is already closing its stream.
                    let _ = active.finish(0);
                    return Ok(());
                }
                Err(_) => active.disconnect(),
                _ => {}
            }
        }
        if current & BROKEN != 0 {
            active.disconnect();
        }
        if pending & READ != 0 {
            match next.read().and_then(|_| next.consume(&mut pty, &mut input)) {
                Ok(true) => {
                    // An explicit stop can come from a one-shot controller
                    // while the previous app is already closing its stream.
                    let _ = active.finish(0);
                    return Ok(());
                }
                Ok(false) if next.attached => active = std::mem::take(&mut next),
                Err(_) => next.disconnect(),
                _ => {}
            }
        }
        if pending & BROKEN != 0 {
            next.disconnect();
        }
        if let Some(worker) = &mut worker {
            if input.len() > before {
                worker.observe(&input.make_contiguous()[before..]);
            }
            // The guard owns the only writer. Losing it also ends the worker.
            if control & BROKEN != 0 {
                return Ok(());
            }
            if control & READ != 0 {
                worker.receive(&mut input, |request| pty.agent_frame(request))?;
                // Check the retained window on registration, then only after PTY output.
                worker.check_watch(&pty)?;
            }
        }
        if server & READ != 0
            && let Ok((stream, _)) = listener.accept()
            && same_user(&stream)
            && stream.set_nonblocking(true).is_ok()
        {
            next = Link {
                stream: Some(stream),
                ..Link::default()
            };
        }
        // No POLLOUT was requested for an empty queue. Try the new bytes
        // once on the nonblocking master. Backpressure keeps them queued.
        let fresh_input = before == 0 && !input.is_empty() && !pty_closed && exit.is_none();
        if master & WRITE != 0 || (fresh_input && master & BROKEN == 0) {
            flush(&mut pty.master, &mut input)?;
        }
        let mut finished = exit.is_some();
        if master & (READ | BROKEN) != 0 {
            match pty.master.read(&mut buf) {
                Ok(0) => finished = true,
                Ok(n) => {
                    // Forward before updating the in-memory replica.
                    active.output(&buf[..n]);
                    active.write();
                    pty.process(&buf[..n]);
                    if let Some(worker) = &mut worker {
                        worker.output(&buf[..n], active.attached, &mut input);
                        worker.check_watch(&pty)?;
                    }
                    finished = false;
                }
                Err(e) if e.kind() == io::ErrorKind::Interrupted => continue,
                Err(e) if e.kind() == io::ErrorKind::WouldBlock => finished |= master & BROKEN != 0,
                Err(e) if e.raw_os_error() == Some(libc::EIO) => finished = true,
                Err(e) => return Err(e),
            }
        } else if current & WRITE != 0 {
            active.write();
        }
        if finished {
            // Darwin can deliver PTY hangup before SIGCHLD. Stop polling
            // the hung-up fd, keeping the control socket and the signal
            // pipe active until we know the actual exit status.
            let Some(status) = pty.child.try_wait()? else {
                pty_closed = true;
                continue;
            };
            let code = status.code().unwrap_or(128 + status.signal().unwrap_or(0));
            return active.finish(code);
        }
    }
}

fn run() -> io::Result<()> {
    // The launcher has already connected and sent A before passing fd 0.
    let listener = unsafe { UnixListener::from_raw_fd(0) };
    let addr = listener.local_addr()?;
    let path = addr
        .as_pathname()
        .ok_or(io::ErrorKind::InvalidInput)?
        .to_owned();
    let _cleanup = SocketPath(path.clone(), fs::symlink_metadata(path)?.ino());
    unsafe {
        check(libc::fcntl(0, libc::F_SETFD, libc::FD_CLOEXEC))?;
    }
    let mut args = std::env::args_os().skip(1);
    let program = args.next().ok_or(io::ErrorKind::InvalidInput)?;
    if program == "--worker" || program == "--worker-frames" {
        let frames = program == "--worker-frames";
        // An orchestrator can start a terminal before the desktop attaches.
        // Its private control channel is never exposed to ordinary sessions.
        let program = args.next().ok_or(io::ErrorKind::InvalidInput)?;
        listener.set_nonblocking(true)?;
        let (rx, _tx) = signals()?;
        let size = Size::decode(&[0, 32, 0, 100, 0, 0, 0, 0])?;
        let pty = Pty::launch(size, program, args.collect())?;
        let control = worker_input::Control::new(unsafe { UnixStream::from_raw_fd(1) }, frames)?;
        return relay(listener, Link::default(), pty, rx, Some(control));
    }
    let (mut client, _) = listener.accept()?;
    if !same_user(&client) {
        return Err(io::ErrorKind::PermissionDenied.into());
    }
    client.set_read_timeout(Some(Duration::from_secs(1)))?;
    let mut hello = [0u8; 9];
    client.read_exact(&mut hello)?;
    if hello[0] != b'A' {
        return Err(io::ErrorKind::InvalidData.into());
    }
    let size = Size::decode(&hello[1..])?;
    listener.set_nonblocking(true)?;
    client.set_nonblocking(true)?;
    let (rx, _tx) = signals()?;
    let pty = Pty::launch(size, program, args.collect())?;
    let mut active = Link {
        stream: Some(client),
        attached: true,
        ..Link::default()
    };
    active.packet(b'H', pty.child.id());
    relay(listener, active, pty, rx, None)
}

fn main() {
    if std::env::args_os().nth(1).is_some_and(|s| s == "--library") {
        if nekyia_session::library::local().is_err() {
            std::process::exit(1);
        }
        return;
    }
    if std::env::args_os()
        .nth(1)
        .is_some_and(|s| s == "--install-skill")
    {
        if let Err(e) = skill::local() {
            std::process::exit(if e.kind() == io::ErrorKind::AlreadyExists {
                2
            } else {
                1
            });
        }
        return;
    }
    #[cfg(target_os = "linux")]
    if std::env::args_os().nth(1).is_some_and(|s| s == "--bridge") {
        if let Err(e) = remote::bridge() {
            println!("NKY1 {{\"error\":\"{:?}\"}}", e.kind());
            std::process::exit(1);
        }
        return;
    }
    if let Err(e) = run() {
        eprintln!("Session initialization or transfer failed ({:?})", e.kind());
        std::process::exit(1);
    }
}
