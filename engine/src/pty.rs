use nekyia_session::worker_frame::{EXTENDED_ENV, FrameRequest, WATCH_ENV};
use std::{
    ffi::OsString,
    fs::File,
    io::{self, Write},
    num::NonZeroU16,
    os::{
        fd::{AsRawFd, FromRawFd, RawFd},
        unix::process::CommandExt,
    },
    process::{Child, Command},
    ptr,
    time::{Duration, Instant},
};

#[cfg(feature = "ichor")]
#[path = "ichor.rs"]
mod ichor;
#[cfg(feature = "ichor")]
use ichor::Terminal as Parser;
#[cfg(not(feature = "ichor"))]
use vt100::Parser;

#[derive(Copy, Clone)]
pub struct Size(pub libc::winsize);

impl Size {
    pub fn decode(bytes: &[u8]) -> io::Result<Self> {
        let n = |i: usize| u16::from_be_bytes([bytes[i], bytes[i + 1]]);
        if bytes.len() != 8 || !(1..=512).contains(&n(0)) || !(1..=1024).contains(&n(2)) {
            return Err(io::ErrorKind::InvalidData.into());
        }
        Ok(Self(libc::winsize {
            ws_row: n(0),
            ws_col: n(2),
            ws_xpixel: n(4),
            ws_ypixel: n(6),
        }))
    }
    fn grid(self) -> (NonZeroU16, NonZeroU16) {
        (
            self.0.ws_row.try_into().unwrap(),
            self.0.ws_col.try_into().unwrap(),
        )
    }
}

pub fn check(code: i32) -> io::Result<()> {
    if code < 0 {
        Err(io::Error::last_os_error())
    } else {
        Ok(())
    }
}

pub struct Pty {
    pub master: File,
    pub child: Child,
    screen: Parser,
    size: Size,
}

impl Pty {
    pub fn launch(size: Size, program: OsString, args: Vec<OsString>) -> io::Result<Self> {
        let (mut m, mut s) = (-1, -1);
        // No shell between the holder and the selected executable. The slave is
        // the controlling terminal of a new session, including its job control.
        unsafe {
            check(libc::openpty(
                &mut m,
                &mut s,
                ptr::null_mut(),
                ptr::null_mut(),
                #[cfg(target_os = "macos")]
                &mut { size.0 },
                #[cfg(not(target_os = "macos"))]
                &size.0,
            ))?;
        }
        let master = unsafe { File::from_raw_fd(m) };
        let slave = unsafe { File::from_raw_fd(s) };
        unsafe {
            check(libc::fcntl(m, libc::F_SETFD, libc::FD_CLOEXEC))?;
            check(libc::fcntl(s, libc::F_SETFD, libc::FD_CLOEXEC))?;
            check(libc::fcntl(m, libc::F_SETFL, libc::O_NONBLOCK))?;
        }
        let mut cmd = Command::new(program);
        cmd.env_remove(EXTENDED_ENV).env_remove(WATCH_ENV);
        if let Some(kind) = std::env::var_os("NEKYIA_SOLO_AGENT") {
            cmd.env_remove("NEKYIA_SOLO_AGENT");
            nekyia_session::library::apply(
                &mut cmd,
                kind.to_str().unwrap_or(""),
                &std::env::current_dir()?,
            )?;
        }
        cmd.args(args)
            .stdin(slave.try_clone()?)
            .stdout(slave.try_clone()?)
            .stderr(slave);
        unsafe {
            cmd.pre_exec(|| {
                check(libc::setsid())?;
                check(libc::ioctl(0, libc::TIOCSCTTY as _, 0))?;
                for sig in [
                    libc::SIGHUP,
                    libc::SIGINT,
                    libc::SIGTERM,
                    libc::SIGQUIT,
                    libc::SIGPIPE,
                    libc::SIGTSTP,
                    libc::SIGTTIN,
                    libc::SIGTTOU,
                    libc::SIGCHLD,
                ] {
                    libc::signal(sig, libc::SIG_DFL);
                }
                let mut mask = std::mem::zeroed();
                libc::sigemptyset(&mut mask);
                check(libc::sigprocmask(libc::SIG_SETMASK, &mask, ptr::null_mut()))
            });
        }
        let (rows, cols) = size.grid();
        #[cfg(feature = "ichor")]
        let screen = Parser::new(rows, cols)?;
        #[cfg(not(feature = "ichor"))]
        let screen = Parser::new(rows, cols, 1200);
        let child = cmd.spawn()?;
        Ok(Self {
            master,
            child,
            screen,
            size,
        })
    }

    pub fn process(&mut self, bytes: &[u8]) {
        self.screen.process(bytes);
    }

    #[cfg(feature = "ichor")]
    pub fn snapshot(&mut self) -> Vec<u8> {
        self.screen.checkpoint()
    }

    #[cfg(not(feature = "ichor"))]
    pub fn snapshot(&mut self) -> Vec<u8> {
        snapshot(self.screen.screen_mut())
    }

    #[cfg(feature = "ichor")]
    pub fn agent_frame(&mut self, request: FrameRequest) -> serde_json::Value {
        self.screen.agent_frame(request)
    }

    #[cfg(not(feature = "ichor"))]
    pub fn agent_frame(&mut self, _request: FrameRequest) -> serde_json::Value {
        serde_json::json!({"error": "ichor_unavailable"})
    }

    #[cfg(feature = "ichor")]
    pub fn command_ready(&self, after: u64) -> bool {
        self.screen.command_ready(after)
    }

    #[cfg(not(feature = "ichor"))]
    pub fn command_ready(&self, _after: u64) -> bool {
        false
    }

    pub fn resize(&mut self, size: Size) -> io::Result<()> {
        unsafe {
            check(libc::ioctl(
                self.master.as_raw_fd(),
                libc::TIOCSWINSZ,
                &size.0,
            ))?;
        }
        if self.size.grid() != size.grid() {
            let (rows, cols) = size.grid();
            #[cfg(feature = "ichor")]
            self.screen.set_size(rows, cols)?;
            #[cfg(not(feature = "ichor"))]
            self.screen.set_size(rows, cols);
        }
        self.size = size;
        Ok(())
    }

    pub fn repaint(&self) {
        signal_foreground(self.master.as_raw_fd(), libc::SIGWINCH);
    }
}

// Reconstruct a screen from cells. Replaying historical PTY bytes would
// resend terminal queries, notifications, and clipboard instructions.
#[cfg(not(feature = "ichor"))]
fn snapshot(screen: &mut vt100::Screen) -> Vec<u8> {
    let mut result = String::from("\x1bc");
    if screen.alternate_screen() {
        result.push_str("\x1b[?1049h");
    } else {
        let (height, width) = screen.size();
        let mut left = screen.scrollback_len();
        while left > 0 {
            let count = left.min(height.get() as usize);
            screen.set_scrollback(left);
            for line in screen.rows(0, width.get()).take(count) {
                result.push_str(&line);
                result.push_str("\r\n");
            }
            left -= count;
        }
        screen.set_scrollback(0);
        if screen.scrollback_len() > 0 {
            for _ in 1..height.get() {
                result.push_str("\r\n");
            }
        }
    }
    result.push_str(&screen.state_formatted());
    result.into_bytes()
}

fn signal_foreground(master: RawFd, signal: i32) {
    unsafe {
        let group = libc::tcgetpgrp(master);
        if group > 1 {
            libc::killpg(group, signal);
        }
    }
}

impl Drop for Pty {
    fn drop(&mut self) {
        if let Ok(Some(_)) = self.child.try_wait() {
            return;
        }
        let pid = self.child.id() as i32;
        let foreground = unsafe { libc::tcgetpgrp(self.master.as_raw_fd()) };
        signal_foreground(self.master.as_raw_fd(), libc::SIGHUP);
        unsafe {
            libc::killpg(pid, libc::SIGHUP);
        }
        // Darwin can wait for the slave's final writes during exit. Release
        // the PTY master before waiting, or a TUI restoring its terminal can
        // deadlock with us, even after receiving SIGKILL.
        if let Ok(null) = File::open("/dev/null") {
            self.master = null;
        }
        let until = Instant::now() + Duration::from_millis(500);
        while Instant::now() < until {
            if let Ok(Some(_)) = self.child.try_wait() {
                return;
            }
            std::thread::sleep(Duration::from_millis(10));
        }
        unsafe {
            if foreground > 1 && foreground != pid && libc::getsid(foreground) == pid {
                libc::killpg(foreground, libc::SIGKILL);
            }
            libc::killpg(pid, libc::SIGKILL);
        }
        let _ = self.child.kill();
        let deadline = Instant::now() + Duration::from_millis(500);
        while Instant::now() < deadline {
            if let Ok(Some(_)) = self.child.try_wait() {
                return;
            }
            std::thread::sleep(Duration::from_millis(10));
        }
    }
}

pub fn flush(
    writer: &mut impl Write,
    queue: &mut std::collections::VecDeque<u8>,
) -> io::Result<()> {
    if !queue.is_empty() {
        match writer.write(queue.as_slices().0) {
            Ok(0) => return Err(io::ErrorKind::WriteZero.into()),
            Ok(n) => {
                queue.drain(..n);
            }
            Err(e)
                if matches!(
                    e.kind(),
                    io::ErrorKind::WouldBlock | io::ErrorKind::Interrupted
                ) => {}
            Err(e) => return Err(e),
        }
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::worker_input::Control;
    use std::{collections::VecDeque, io::Read, os::unix::net::UnixStream};

    #[test]
    fn reading_a_worker_frame_leaves_the_pty_and_checkpoint_untouched() {
        let size = Size::decode(&[0, 4, 0, 40, 0, 0, 0, 0]).unwrap();
        let mut pty = Pty::launch(size, "/bin/cat".into(), Vec::new()).unwrap();
        pty.process(b"\x1b[?2004h\x1b[31mvisible\x1b[m\x1b[6n");
        let before = pty.snapshot();
        let (socket, mut guard) = UnixStream::pair().unwrap();
        let mut control = Control::new(socket, true).unwrap();
        let mut input = VecDeque::new();
        guard.write_all(b"\xff\xff\0\0\0\0\0\0\0\0").unwrap();
        control
            .receive(&mut input, |request| pty.agent_frame(request))
            .unwrap();
        let mut header = [0; 5];
        guard.read_exact(&mut header).unwrap();
        assert_eq!(header[0], b'S');
        let len = u32::from_be_bytes(header[1..].try_into().unwrap()) as usize;
        assert!((1..=48 * 1024).contains(&len));
        let mut reply = vec![0; len];
        guard.read_exact(&mut reply).unwrap();
        let frame: serde_json::Value = serde_json::from_slice(&reply).unwrap();
        #[cfg(feature = "ichor")]
        assert_eq!(frame["lines"][0]["text"], "visible");
        #[cfg(not(feature = "ichor"))]
        assert_eq!(frame, serde_json::json!({"error": "ichor_unavailable"}));
        assert!(input.is_empty());
        assert_eq!(before, pty.snapshot());
        assert_eq!(
            pty.master.read(&mut [0; 1]).unwrap_err().kind(),
            io::ErrorKind::WouldBlock
        );
    }
}
