use std::{
    io::{Read, Write},
    os::{
        fd::OwnedFd,
        unix::net::{UnixListener, UnixStream},
    },
    path::PathBuf,
    process::{Child, Command, Stdio},
    sync::atomic::{AtomicU32, Ordering},
    time::{Duration, Instant},
};

const ATTACH: &[u8] = b"A\0\x18\0\x50\0\0\0\0";
static NEXT: AtomicU32 = AtomicU32::new(0);
struct Fixture {
    path: PathBuf,
    process: Child,
}
impl Drop for Fixture {
    fn drop(&mut self) {
        let _ = self.process.kill();
        let _ = self.process.wait();
        let _ = std::fs::remove_file(&self.path);
        let _ = std::fs::remove_dir(self.path.parent().unwrap());
    }
}
fn attach(path: &PathBuf) -> UnixStream {
    let mut client = UnixStream::connect(path).unwrap();
    client
        .set_read_timeout(Some(Duration::from_secs(3)))
        .unwrap();
    client.write_all(ATTACH).unwrap();
    client
}
fn start(script: &str) -> (Fixture, UnixStream, u32) {
    use std::os::unix::fs::DirBuilderExt;
    let base = PathBuf::from(format!(
        "/tmp/nekyia-check-{}-{}",
        std::process::id(),
        NEXT.fetch_add(1, Ordering::Relaxed)
    ));
    std::fs::DirBuilder::new()
        .mode(0o700)
        .create(&base)
        .unwrap();
    let path = base.join("session");
    let listener = UnixListener::bind(&path).unwrap();
    let mut client = attach(&path);
    let process = Command::new(env!("CARGO_BIN_EXE_nekyia-session"))
        .stdin(Stdio::from(OwnedFd::from(listener)))
        .args(["/bin/sh", "-c", script])
        .env_clear()
        .env("PATH", "/bin:/usr/bin")
        .spawn()
        .unwrap();
    let fixture = Fixture { path, process };
    let pid = header(&mut client, b'H');
    (fixture, client, pid)
}
fn header(s: &mut UnixStream, tag: u8) -> u32 {
    let mut bytes = [0u8; 5];
    s.read_exact(&mut bytes).unwrap();
    assert_eq!(bytes[0], tag);
    u32::from_be_bytes(bytes[1..].try_into().unwrap())
}
fn until(s: &mut UnixStream, needle: &str) -> String {
    let mut all = Vec::new();
    loop {
        let n = header(s, b'D') as usize;
        assert!(n <= 8 << 20);
        let mut data = vec![0; n];
        s.read_exact(&mut data).unwrap();
        all.extend(data);
        let snapshot = String::from_utf8_lossy(&all);
        if snapshot.contains(needle) {
            return snapshot.into_owned();
        }
        assert!(all.len() < 8 << 20);
    }
}
fn exited(f: &mut Fixture) {
    let start = Instant::now();
    loop {
        if let Some(s) = f.process.try_wait().unwrap() {
            assert!(s.success());
            break;
        }
        assert!(start.elapsed() < Duration::from_secs(3));
        std::thread::sleep(Duration::from_millis(10));
    }
    assert!(!f.path.exists());
}
#[test]
fn detach_background_output_draft_and_job_control() {
    let (mut f, mut client, pid) = start(
        r#"printf 'ID=%s\n' "$$"; sleep 0.15; printf '\033]52;c;aGk=\007offline\n'; read -r value; stty size; echo "value=$value"; exit 7"#,
    );
    until(&mut client, &format!("ID={pid}"));
    client.write_all(b"I\0\x04keep").unwrap();
    until(&mut client, "keep");
    drop(client);
    std::thread::sleep(Duration::from_millis(300));
    let mut second = attach(&f.path);
    assert_eq!(header(&mut second, b'H'), pid);
    let screen = until(&mut second, "offline");
    assert!(screen.contains("keep") && !screen.contains("]52;") && !screen.contains('\x07'));
    second
        .write_all(b"R\0\x20\0\x60\0\0\0\0I\0\x02!\n")
        .unwrap();
    let result = until(&mut second, "value=keep!");
    assert!(result.contains("32 96"));
    assert_eq!(header(&mut second, b'E'), 7);
    exited(&mut f);
}
#[test]
fn new_controller_revokes_old_and_stop_cleans_up() {
    let (mut f, mut first, pid) = start("stty raw -echo; echo READY; exec cat");
    until(&mut first, "READY");
    let mut second = attach(&f.path);
    assert_eq!(header(&mut second, b'H'), pid);
    until(&mut second, "READY");
    assert_eq!(first.read(&mut [0u8; 1]).unwrap(), 0);
    second.write_all(b"I\0").unwrap();
    second.write_all(b"\x03abc").unwrap();
    until(&mut second, "abc");
    drop(second);
    let mut control = UnixStream::connect(&f.path).unwrap();
    control.write_all(b"X").unwrap();
    exited(&mut f);
    assert_eq!(unsafe { libc::kill(pid as i32, 0) }, -1);
}
#[test]
fn detached_output_drains_past_socket_capacity() {
    let (mut f, mut client, pid) = start(
        "echo READY; read -r _; yes 'abcdef1234567' | head -n 50000; echo COMPLETE; read -r _",
    );
    until(&mut client, "READY");
    client.write_all(b"I\0\x01\n").unwrap();
    drop(client);
    let deadline = Instant::now() + Duration::from_secs(7);
    loop {
        std::thread::sleep(Duration::from_millis(150));
        let mut s = attach(&f.path);
        assert_eq!(header(&mut s, b'H'), pid);
        let snap = until(&mut s, "\x1b");
        if snap.contains("COMPLETE") {
            s.write_all(b"X").unwrap();
            break;
        }
        assert!(Instant::now() < deadline);
    }
    exited(&mut f);
}

#[test]
fn explicit_stop_reports_completion_and_releases_tty() {
    let (mut f, mut client, _) =
        start("trap 'yes shutdown | head -n 50000' HUP; echo ready; read -r _");
    until(&mut client, "ready");
    let mut close = UnixStream::connect(&f.path).unwrap();
    close.write_all(b"X").unwrap();
    assert_eq!(header(&mut client, b'E'), 0);
    exited(&mut f);
}

#[test]
fn invalid_resize_does_not_claim_the_session() {
    let (mut f, mut original, pid) = start("echo ready; exec cat");
    until(&mut original, "ready");
    let mut bad = UnixStream::connect(&f.path).unwrap();
    bad.write_all(b"A\0\0\0\x50\0\0\0\0").unwrap();
    bad.set_read_timeout(Some(Duration::from_secs(1))).unwrap();
    assert_eq!(bad.read(&mut [0u8; 1]).unwrap(), 0);
    original.write_all(b"I\0\x03OK\n").unwrap();
    until(&mut original, "OK");
    let mut again = attach(&f.path);
    assert_eq!(header(&mut again, b'H'), pid);
    again.write_all(b"X").unwrap();
    exited(&mut f);
}

#[test]
fn redraw_alt_screen_with_utf8_and_paste_mode() {
    let (mut f, mut c, pid) =
        start(r#"printf '\033[?1049h\033[?2004h\033[31mКурсор\033[0m'; read -r _"#);
    until(&mut c, "Курсор");
    drop(c);
    let mut resumed = attach(&f.path);
    assert_eq!(header(&mut resumed, b'H'), pid);
    let snap = until(&mut resumed, "Курсор");
    assert!(snap.contains("\x1b[?1049h") && snap.contains("\x1b[?2004h"));
    resumed.write_all(b"X").unwrap();
    exited(&mut f);
}

#[test]
fn slave_hangup_does_not_invent_a_success_status() {
    let (mut f, mut client, _) =
        start(r#"trap '' HUP; echo READY; exec 0</dev/null 1>/dev/null 2>&1; sleep 0.15; exit 19"#);
    until(&mut client, "READY");
    assert_eq!(header(&mut client, b'E'), 19);
    exited(&mut f);
}

#[test]
fn delayed_reader_receives_the_original_stream_in_order() {
    use std::fmt::Write as _;
    const ROWS: usize = 16_000;
    let line = "京 café \x1b[31mпривет\x1b[0m 🧪";
    // Keep the peer alive until we acknowledge the last byte. This isolates
    // backpressure from the separate deadline for flushing a child on exit.
    let script = format!(
        r#"stty -echo -opost; printf 'READY\n'; read -r _;
           i=0; while [ "$i" -lt {ROWS} ]; do
             printf '%s %s\n' "$i" '{line}'; i=$((i+1))
           done
           read -r _; exit 7"#
    );
    let mut expected = String::new();
    for i in 0..ROWS {
        writeln!(&mut expected, "{i} {line}").unwrap();
    }
    let (mut fixture, mut client, _) = start(&script);
    assert_eq!(until(&mut client, "READY\n"), "READY\n");
    client.write_all(b"I\0\x01\n").unwrap();
    std::thread::sleep(Duration::from_millis(100));

    // A D frame can end in the middle of a Unicode scalar or an escape sequence.
    let mut buffer = Vec::new();
    let mut offset = 0;
    while offset < expected.len() {
        let n = header(&mut client, b'D') as usize;
        assert!((1..=expected.len() - offset).contains(&n));
        buffer.resize(n, 0);
        client.read_exact(&mut buffer).unwrap();
        assert!(
            buffer[..] == expected.as_bytes()[offset..offset + n],
            "output mismatch in {n} bytes at offset {offset}"
        );
        offset += n;
    }
    client.write_all(b"I\0\x01\n").unwrap();
    assert_eq!(header(&mut client, b'E'), 7);
    exited(&mut fixture);
}
