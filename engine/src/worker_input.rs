//! Private full-duplex socket between a worker's guard and its PTY holder.
//! A follow-up never takes over the desktop's channel or restarts the CLI.
use nekyia_session::worker_frame::{
    EXTENDED_ENV, EXTENDED_MARKER, EXTENDED_READY, FRAME_MARKER, FrameRequest, MAX_FRAME, UNWATCH,
    WATCH, WATCH_ENV, WATCH_READY,
};
use std::{
    collections::VecDeque,
    io::{self, Read, Write},
    os::{
        fd::{AsRawFd, RawFd},
        unix::net::UnixStream,
    },
    time::Duration,
};

#[derive(Clone, Copy, PartialEq, Eq)]
enum Mode {
    Input,
    Frames,
    Compact,
    Watch,
}

pub struct Control {
    socket: UnixStream,
    mode: Mode,
    after: Option<u64>,
    draft: bool,
    pasting: bool,
    query: usize,
    escape: Vec<u8>,
}

impl Control {
    pub fn new(socket: UnixStream, frames: bool) -> io::Result<Self> {
        let mode = if !frames {
            Mode::Input
        } else if std::env::var(EXTENDED_ENV).as_deref() == Ok("1") {
            if cfg!(feature = "ichor") && std::env::var(WATCH_ENV).as_deref() == Ok("1") {
                Mode::Watch
            } else {
                Mode::Compact
            }
        } else {
            Mode::Frames
        };
        Self::start(socket, mode)
    }

    fn start(mut socket: UnixStream, mode: Mode) -> io::Result<Self> {
        socket.set_read_timeout(Some(Duration::from_secs(1)))?;
        socket.set_write_timeout(Some(Duration::from_secs(1)))?;
        // Older guards expect exactly S. Advertise the new marker only to
        // a guard that explicitly requested it when launching this holder.
        let ready = match mode {
            Mode::Watch => WATCH_READY,
            Mode::Compact => EXTENDED_READY,
            _ => b'S',
        };
        socket.write_all(&[ready])?;
        Ok(Self {
            socket,
            mode,
            after: None,
            draft: false,
            pasting: false,
            query: 0,
            escape: Vec::new(),
        })
    }
    pub fn fd(&self) -> RawFd {
        self.socket.as_raw_fd()
    }

    // Track local editing conservatively. Never append a delegation to a
    // user's unsent line. ANSI replies from the emulator aren't keystrokes.
    pub fn observe(&mut self, bytes: &[u8]) {
        // One terminal reply can span socket reads. Conversely the next key
        // may be in the same read as the terminator of an OSC or DCS reply.
        for &b in bytes {
            if self.escape.is_empty() {
                if b == 27 {
                    self.escape.push(b);
                    continue;
                }
            } else {
                self.escape.push(b);
                if self.escape.len() > 512 {
                    self.draft = true;
                    self.escape.clear();
                    continue;
                }
                match self.escape[1] {
                    b'[' => {
                        if self.escape.len() == 2 {
                            continue;
                        }
                        if (0x20..=0x3f).contains(&b) {
                            continue;
                        }
                        if (0x40..=0x7e).contains(&b) {
                            match self.escape.as_slice() {
                                b"\x1b[200~" => {
                                    self.pasting = true;
                                    self.draft = true;
                                }
                                b"\x1b[201~" => self.pasting = false,
                                _ => {}
                            }
                            self.escape.clear();
                            continue;
                        }
                    }
                    // OSC, DCS and APC replies (such as a graphics
                    // capability reply) can span several socket reads.
                    b']' | b'P' | b'_' => {
                        if b == 7 || self.escape.ends_with(b"\x1b\\") {
                            self.escape.clear();
                        }
                        continue;
                    }
                    _ => {}
                }
                self.escape.clear();
            }
            if !self.pasting {
                match b {
                    b'\r' | 3 | 21 => self.draft = false,
                    32..=126 | 128.. => self.draft = true,
                    _ => {}
                }
            }
        }
    }

    // One byte per subscription, including cancellation. The guard drains
    // it before issuing any other request, even if a wake raced cancellation.
    fn wake(&mut self) -> io::Result<()> {
        if self.after.take().is_some() {
            let sent =
                unsafe { libc::send(self.fd(), b"E".as_ptr().cast(), 1, libc::MSG_DONTWAIT) };
            if sent != 1 {
                return Err(io::Error::last_os_error());
            }
        }
        Ok(())
    }

    pub fn check_watch(&mut self, pty: &crate::Pty) -> io::Result<()> {
        if self.after.is_some_and(|after| pty.command_ready(after)) {
            self.wake()?;
        }
        Ok(())
    }

    pub fn receive(
        &mut self,
        input: &mut VecDeque<u8>,
        screen: impl FnOnce(FrameRequest) -> serde_json::Value,
    ) -> io::Result<()> {
        let mut len = [0; 2];
        self.socket.read_exact(&mut len)?;
        // Only a new guard starts a holder in frame mode. A screen read
        // never joins the input queue, even while the user has a draft.
        let len = u16::from_be_bytes(len);
        if self.mode == Mode::Watch {
            if len == WATCH {
                let mut cursor = [0; 8];
                self.socket.read_exact(&mut cursor)?;
                self.after = Some(u64::from_be_bytes(cursor));
                return Ok(());
            }
            if len == UNWATCH {
                return self.wake();
            }
        }
        if (self.mode != Mode::Input && len == FRAME_MARKER)
            || (matches!(self.mode, Mode::Compact | Mode::Watch) && len == EXTENDED_MARKER)
        {
            let request = FrameRequest::read_from(len, &mut self.socket)?;
            let mut frame = serde_json::to_vec(&screen(request))?;
            if frame.len() > MAX_FRAME {
                frame = br#"{"error":"terminal frame exceeds 48 KiB"}"#.to_vec();
            }
            self.socket.write_all(&(frame.len() as u32).to_be_bytes())?;
            return self.socket.write_all(&frame);
        }
        let mut text = vec![0; len as usize];
        self.socket.read_exact(&mut text)?;
        if self.draft
            || self.escape.len() > 1
            || self.pasting
            || !input.is_empty()
            || text.iter().any(|&b| (b < 32 && b != b'\n') || b == 127)
        {
            return self.socket.write_all(b"N");
        }
        // A zero-length frame asks whether the leader may release this
        // terminal. Only the user's own stop button can discard a draft.
        if !text.is_empty() {
            input.extend(b"\x1b[200~NEKYIA: ");
            input.extend(text);
            input.extend(b"\x1b[201~\r");
        }
        self.socket.write_all(b"Y")
    }

    // A hidden TUI can query the cursor at startup. Answer DSR only when
    // there is no renderer, including a query split across two PTY reads.
    pub fn output(&mut self, bytes: &[u8], attached: bool, input: &mut VecDeque<u8>) {
        const DSR: &[u8] = b"\x1b[6n";
        if attached {
            self.query = 0;
            return;
        }
        for &b in bytes {
            self.query = if b == DSR[self.query] {
                self.query + 1
            } else {
                usize::from(b == 27)
            };
            if self.query == DSR.len() {
                if input.len() < super::MAX_INPUT {
                    input.extend(b"\x1b[1;1R");
                }
                self.query = 0;
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn frames_are_read_only_with_an_unsent_draft() {
        let (socket, mut guard) = UnixStream::pair().unwrap();
        let mut c = Control::start(socket, Mode::Compact).unwrap();
        c.observe(b"draft");
        let mut queue = VecDeque::from(*b"x");
        guard.write_all(&u16::MAX.to_be_bytes()).unwrap();
        guard.write_all(&17u64.to_be_bytes()).unwrap();
        c.receive(&mut queue, |req| serde_json::json!({"base":req.since}))
            .unwrap();
        let mut header = [0; 5];
        guard.read_exact(&mut header).unwrap();
        assert_eq!(header[0], EXTENDED_READY);
        let mut reply = vec![0; u32::from_be_bytes(header[1..].try_into().unwrap()) as usize];
        guard.read_exact(&mut reply).unwrap();
        assert_eq!(reply, br#"{"base":17}"#);
        assert!(c.draft && queue == *b"x");
        c.observe(b"\x1b[200~paste\x1b[");
        let options = serde_json::json!({"region":{"start":1,"count":3},"events_since":u64::MAX});
        let request = FrameRequest::options(19, &options).unwrap();
        request.write_to(&mut guard).unwrap();
        c.receive(&mut queue, |req| {
            assert_eq!(req, request);
            serde_json::json!({})
        })
        .unwrap();
        let mut response = [0; 6];
        guard.read_exact(&mut response).unwrap();
        assert_eq!(&response, b"\0\0\0\x02{}");
        assert!(c.draft && c.pasting && c.escape == b"\x1b[" && queue == *b"x");
        guard.write_all(&[0, 0]).unwrap();
        c.receive(&mut queue, |_| unreachable!()).unwrap();
        let mut ack = [0];
        guard.read_exact(&mut ack).unwrap();
        assert_eq!(ack, *b"N");
    }
    #[test]
    fn partial_terminal_answers_do_not_turn_into_drafts_or_hide_typing() {
        let (a, _peer) = UnixStream::pair().unwrap();
        let mut c = Control::new(a, false).unwrap();
        for b in b"\x1b[12;123R\x1b]10;rgb:aaaa/aaaa/aaaa\x1b\\\x1bP>|term\x1b\\" {
            c.observe(&[*b]);
        }
        c.observe(b"\x1b_Gi=1;");
        c.observe(b"OK\x1b\\");
        assert!(!c.draft && c.escape.is_empty());
        c.observe(b"\x1b]11;rgb:0000/0000/0000\x07draft");
        assert!(c.draft);
        c.observe(b"\r\x1b[2");
        c.observe(b"00~a\rb\x1b[20");
        assert!(c.draft && c.pasting);
        c.observe(b"1~");
        assert!(c.draft && !c.pasting);
        c.observe(b"\r");
        assert!(!c.draft);
    }
}
