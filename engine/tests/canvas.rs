use serde_json::{Value, json};
use std::{
    collections::HashSet,
    fs::{self, File},
    io::{BufRead, BufReader, Write},
    os::unix::fs::{PermissionsExt, symlink},
    path::{Path, PathBuf},
    process::{Child, ChildStdin, ChildStdout, Command, Output, Stdio},
    sync::{
        Arc, Barrier,
        atomic::{AtomicUsize, Ordering},
    },
    thread,
    time::{SystemTime, UNIX_EPOCH},
};

static NEXT: AtomicUsize = AtomicUsize::new(0);
const CONTENT_MAX: usize = 5 * 1024 * 1024;
const CARD_FILE_MAX: usize = CONTENT_MAX * 6 + 64 * 1024;
const LINK_BASE: &str = "https://canvas.nekyia.invalid/";

struct Canvas {
    base: PathBuf,
    root: PathBuf,
}

impl Drop for Canvas {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.base);
    }
}

impl Canvas {
    fn new() -> Self {
        let base = std::env::temp_dir().join(format!(
            "nekyia-canvas-test-{}-{}",
            std::process::id(),
            NEXT.fetch_add(1, Ordering::Relaxed)
        ));
        fs::create_dir_all(&base).unwrap();
        fs::set_permissions(&base, fs::Permissions::from_mode(0o700)).unwrap();
        let base = base.canonicalize().unwrap();
        let root = base.join("canvas");
        fs::create_dir(&root).unwrap();
        fs::set_permissions(&root, fs::Permissions::from_mode(0o700)).unwrap();
        Self { base, root }
    }

    fn run(&self, args: &[&str], stdin: Option<&[u8]>) -> Output {
        run_command(command(args, Some(&self.root)), stdin)
    }

    fn publish(&self, input: &Value) -> Value {
        let payload = input.to_string();
        let out = self.run(&["publish"], Some(payload.as_bytes()));
        assert!(
            out.status.success(),
            "publish failed: {}",
            String::from_utf8_lossy(&out.stderr)
        );
        serde_json::from_slice(&out.stdout).unwrap()
    }

    fn publish_fails(&self, input: &Value) -> String {
        let payload = input.to_string();
        let out = self.run(&["publish"], Some(payload.as_bytes()));
        failure(&out)
    }

    fn list(&self) -> Value {
        let out = self.run(&["list"], None);
        assert!(
            out.status.success(),
            "list failed: {}",
            String::from_utf8_lossy(&out.stderr)
        );
        serde_json::from_slice(&out.stdout).unwrap()
    }

    fn read(&self, id: &str) -> Value {
        let out = self.run(&["read", id], None);
        assert!(
            out.status.success(),
            "read failed: {}",
            String::from_utf8_lossy(&out.stderr)
        );
        serde_json::from_slice(&out.stdout).unwrap()
    }

    fn entries(&self) -> Vec<String> {
        entry_names(&self.root)
    }
}

fn command(args: &[&str], root: Option<&Path>) -> Command {
    let mut cmd = Command::new(env!("CARGO_BIN_EXE_nekyia-canvas"));
    cmd.args(args).env_clear();
    if let Some(root) = root {
        cmd.env("NEKYIA_CANVAS_DIR", root);
    }
    cmd
}

fn run_command(mut cmd: Command, stdin: Option<&[u8]>) -> Output {
    cmd.stdin(if stdin.is_some() {
        Stdio::piped()
    } else {
        Stdio::null()
    });
    cmd.stdout(Stdio::piped()).stderr(Stdio::piped());
    let mut child = cmd.spawn().unwrap();
    if let Some(data) = stdin
        && let Some(mut pipe) = child.stdin.take()
    {
        let _ = pipe.write_all(data);
    }
    child.wait_with_output().unwrap()
}

fn failure(out: &Output) -> String {
    assert!(
        !out.status.success(),
        "command unexpectedly succeeded: {}",
        String::from_utf8_lossy(&out.stdout)
    );
    assert!(
        out.stdout.is_empty(),
        "failure wrote stdout: {}",
        String::from_utf8_lossy(&out.stdout)
    );
    String::from_utf8_lossy(&out.stderr).trim().to_owned()
}

fn now_ms() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap()
        .as_millis() as u64
}

fn valid_id(n: u64) -> String {
    format!("{n:032x}")
}

fn assert_id(id: &str) {
    assert_eq!(id.len(), 32, "bad id length: {id}");
    assert!(
        id.bytes().all(|b| matches!(b, b'0'..=b'9' | b'a'..=b'f')),
        "id is not lowercase hex: {id}"
    );
}

fn entry_names(root: &Path) -> Vec<String> {
    let mut names: Vec<String> = fs::read_dir(root)
        .unwrap()
        .map(|entry| entry.unwrap().file_name().to_string_lossy().into_owned())
        .collect();
    names.sort();
    names
}

fn is_card_name(name: &str) -> bool {
    name.len() == 37
        && name.ends_with(".json")
        && name[..32]
            .bytes()
            .all(|b| matches!(b, b'0'..=b'9' | b'a'..=b'f'))
}

fn make_card(id: &str, created: u64, title: &str, kind: &str, content: &str) -> Value {
    json!({
        "v": 1,
        "id": id,
        "title": title,
        "kind": kind,
        "content": content,
        "width": 800,
        "height": 600,
        "created": created
    })
}

fn write_card(root: &Path, id: &str, card: &Value) -> PathBuf {
    let path = root.join(format!("{id}.json"));
    fs::write(&path, serde_json::to_vec(card).unwrap()).unwrap();
    fs::set_permissions(&path, fs::Permissions::from_mode(0o600)).unwrap();
    path
}

#[test]
fn publish_and_read_text_card() {
    let canvas = Canvas::new();
    let before = now_ms();
    let payload = json!({
        "title": "Привет, холст",
        "kind": "text",
        "content": "hello\nworld"
    });
    let result = canvas.publish(&payload);
    let after = now_ms();

    let id = result["id"].as_str().unwrap();
    assert_id(id);
    assert_eq!(result["v"], 1);
    assert_eq!(result["title"], "Привет, холст");
    assert_eq!(result["kind"], "text");
    assert_eq!(result["width"], 960);
    assert_eq!(result["height"], 540);
    let created = result["created"].as_u64().unwrap();
    assert!(created >= before && created <= after, "created is not ms");
    assert_eq!(result["link"], format!("{LINK_BASE}{id}"));
    assert!(result.get("content").is_none());
    assert!(result.get("parent").is_none());

    let path = canvas.root.join(format!("{id}.json"));
    let meta = fs::symlink_metadata(&path).unwrap();
    assert!(meta.is_file());
    assert_eq!(meta.permissions().mode() & 0o777, 0o600);
    let stored: Value = serde_json::from_slice(&fs::read(&path).unwrap()).unwrap();
    assert_eq!(stored["v"], 1);
    assert_eq!(stored["id"], id);
    assert_eq!(stored["title"], "Привет, холст");
    assert_eq!(stored["kind"], "text");
    assert_eq!(stored["content"], "hello\nworld");
    assert_eq!(stored["width"], 960);
    assert_eq!(stored["height"], 540);
    assert_eq!(stored["created"], created);
    assert!(stored.get("link").is_none());
    assert!(stored.get("parent").is_none());
    assert_eq!(stored.as_object().unwrap().len(), 8);
    let original_bytes = fs::read(&path).unwrap();

    let out = canvas.run(&["read", id], None);
    assert!(out.status.success());
    let stdout = String::from_utf8(out.stdout).unwrap();
    assert!(!stdout.contains(canvas.root.to_str().unwrap()));
    let read: Value = serde_json::from_str(&stdout).unwrap();
    assert_eq!(read["id"], id);
    assert_eq!(read["content"], "hello\nworld");
    assert_eq!(read["link"], format!("{LINK_BASE}{id}"));
    assert_eq!(read["created"], created);
    assert!(read.get("parent").is_none());
    assert_eq!(fs::read(&path).unwrap(), original_bytes);
    assert_eq!(canvas.entries(), vec![format!("{id}.json")]);
    assert_eq!(
        fs::metadata(&path).unwrap().permissions().mode() & 0o777,
        0o600
    );
}

#[test]
fn kinds_dimensions_titles_and_parent() {
    let canvas = Canvas::new();
    let long_title = "я".repeat(100);
    let html = canvas.publish(&json!({
        "title": long_title,
        "kind": "html",
        "content": "<button onclick=\"this.textContent='ok'\">Нажми</button>",
        "width": 160,
        "height": 2400
    }));
    let html_id = html["id"].as_str().unwrap().to_owned();
    assert_eq!(html["title"], long_title);
    assert_eq!(html["width"], 160);
    assert_eq!(html["height"], 2400);
    assert_eq!(html["kind"], "html");

    let svg_content = "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"10\" height=\"10\"><circle cx=\"5\" cy=\"5\" r=\"4\"/></svg>";
    let svg = canvas.publish(&json!({
        "title": "Diagram",
        "kind": "svg",
        "content": svg_content,
        "width": 2400,
        "height": 160,
        "parent": html_id
    }));
    let svg_id = svg["id"].as_str().unwrap().to_owned();
    assert_id(&svg_id);
    assert_eq!(svg["parent"], html_id);
    assert_eq!(svg["width"], 2400);
    assert_eq!(svg["height"], 160);
    let read_svg = canvas.read(&svg_id);
    assert_eq!(read_svg["content"], svg_content);
    assert_eq!(read_svg["parent"], html_id);
    assert_eq!(read_svg["link"], format!("{LINK_BASE}{svg_id}"));

    for (media, data, parent) in [
        ("png", "iVBORw0KGgo=", Some(svg_id.as_str())),
        ("jpeg", "AA==", None),
        ("webp", "AAA=", None),
    ] {
        let mut input = json!({
            "title": format!("Image {}", media),
            "kind": "image",
            "content": format!("data:image/{media};base64,{data}")
        });
        if let Some(parent) = parent {
            input["parent"] = json!(parent);
        }
        let image = canvas.publish(&input);
        let id = image["id"].as_str().unwrap();
        assert_id(id);
        let read = canvas.read(id);
        assert_eq!(read["content"], format!("data:image/{media};base64,{data}"));
    }

    let before = canvas.entries();
    let long_toolong = "a".repeat(101);
    let invalid = [
        json!({"title": "", "kind": "text", "content": "x"}),
        json!({"title": long_toolong, "kind": "text", "content": "x"}),
        json!({"title": 5, "kind": "text", "content": "x"}),
        json!({"title": "t", "kind": "text"}),
        json!({"kind": "text", "content": "x"}),
        json!({"title": "t", "kind": "gif", "content": "x"}),
        json!({"title": "t", "kind": "HTML", "content": "x"}),
        json!({"title": "t", "kind": 2, "content": "x"}),
        json!({"title": "t", "kind": "text"}),
        json!({"title": "t", "kind": "text", "content": 5}),
        json!({"title": "t", "kind": "text", "content": "x", "width": 159}),
        json!({"title": "t", "kind": "text", "content": "x", "width": 2401}),
        json!({"title": "t", "kind": "text", "content": "x", "height": 159}),
        json!({"title": "t", "kind": "text", "content": "x", "height": 2401}),
        json!({"title": "t", "kind": "text", "content": "x", "width": 0}),
        json!({"title": "t", "kind": "text", "content": "x", "width": -1}),
        json!({"title": "t", "kind": "text", "content": "x", "width": 960.0}),
        json!({"title": "t", "kind": "text", "content": "x", "width": "960"}),
        json!({"title": "t", "kind": "text", "content": "x", "width": null}),
        json!({"title": "t", "kind": "text", "content": "x", "height": true}),
        json!({"title": "t", "kind": "text", "content": "x", "parent": "ABC"}),
        json!({"title": "t", "kind": "text", "content": "x", "parent": "0".repeat(31)}),
        json!({"title": "t", "kind": "text", "content": "x", "parent": "0".repeat(32)}),
        json!({"title": "t", "kind": "text", "content": "x", "parent": 7}),
        json!({"title": "t", "kind": "text", "content": "x", "extra": 1}),
        json!({"title": "t", "kind": "image", "content": "https://example.invalid/x.png"}),
        json!({"title": "t", "kind": "image", "content": "data:image/gif;base64,AAAA"}),
        json!({"title": "t", "kind": "image", "content": "data:image/png;base64,"}),
        json!({"title": "t", "kind": "image", "content": "data:image/png;base64,***"}),
        json!({"title": "t", "kind": "image", "content": "data:image/png;base64,AAA"}),
        json!({"title": "t", "kind": "image", "content": "data:image/png;base64,===="}),
        json!({"title": "t", "kind": "image", "content": "data:image/png;base64,A==="}),
    ];
    for input in &invalid {
        let message = canvas.publish_fails(input);
        assert!(message.contains("nekyia-canvas:"), "unexpected: {message}");
    }
    for raw in [
        "",
        "not json",
        "[]",
        "\"text\"",
        "null",
        "1",
        "{\"title\":\"t\",\"kind\":\"text\",\"content\":\"x\"} trailing",
        "{\"title\":\"t\",\"kind\":\"text\",\"content\":\"x\"}{\"a\":1}",
    ] {
        let out = canvas.run(&["publish"], Some(raw.as_bytes()));
        failure(&out);
    }
    assert_eq!(canvas.entries(), before);
}

#[test]
fn content_limit_uses_bytes() {
    let canvas = Canvas::new();
    let max = "a".repeat(CONTENT_MAX);
    let result = canvas.publish(&json!({"title": "Max", "kind": "text", "content": max}));
    let id = result["id"].as_str().unwrap();
    assert_id(id);
    let read = canvas.read(id);
    assert_eq!(read["content"].as_str().unwrap().len(), CONTENT_MAX);
    let stored = fs::metadata(canvas.root.join(format!("{id}.json"))).unwrap();
    assert!(stored.len() as usize > CONTENT_MAX);
    assert!(stored.len() as usize <= CARD_FILE_MAX);

    let before = canvas.entries();
    let over = "a".repeat(CONTENT_MAX + 1);
    canvas.publish_fails(&json!({"title": "Over", "kind": "text", "content": over}));
    let multibyte = "я".repeat(CONTENT_MAX / 2 + 1);
    assert!(multibyte.len() > CONTENT_MAX);
    canvas.publish_fails(&json!({"title": "Over", "kind": "text", "content": multibyte}));
    assert_eq!(canvas.entries(), before);
}

#[test]
fn root_directory_checks_and_symlinks() {
    let canvas = Canvas::new();

    let out = run_command(
        command(&["publish"], None),
        Some(b"{\"title\":\"t\",\"kind\":\"text\",\"content\":\"x\"}"),
    );
    let message = failure(&out);
    assert!(message.contains("NEKYIA_CANVAS_DIR"), "{message}");

    let mut relative = command(&["list"], None);
    relative.env("NEKYIA_CANVAS_DIR", "relative/canvas");
    let message = failure(&run_command(relative, None));
    assert!(message.contains("absolute"), "{message}");

    let file_root = canvas.base.join("file-root");
    fs::write(&file_root, b"x").unwrap();
    fs::set_permissions(&file_root, fs::Permissions::from_mode(0o700)).unwrap();
    let out = run_command(command(&["list"], Some(&file_root)), None);
    failure(&out);

    let link_root = canvas.base.join("link-root");
    symlink(&canvas.root, &link_root).unwrap();
    let out = run_command(command(&["list"], Some(&link_root)), None);
    failure(&out);

    for mode in [0o755, 0o750, 0o770, 0o777, 0o705] {
        fs::set_permissions(&canvas.root, fs::Permissions::from_mode(mode)).unwrap();
        let out = canvas.run(&["list"], None);
        let message = failure(&out);
        assert!(message.contains("0700"), "{message}");
        let payload = json!({"title": "t", "kind": "text", "content": "x"}).to_string();
        let out = canvas.run(&["publish"], Some(payload.as_bytes()));
        failure(&out);
        fs::set_permissions(&canvas.root, fs::Permissions::from_mode(0o700)).unwrap();
    }
    assert!(canvas.entries().is_empty());

    let valid = valid_id(1);
    let outside = canvas.base.join("outside.json");
    let card = make_card(&valid, 1_700_000_000_000, "Outside", "text", "secret");
    fs::write(&outside, serde_json::to_vec(&card).unwrap()).unwrap();
    fs::set_permissions(&outside, fs::Permissions::from_mode(0o600)).unwrap();
    let symlink_path = canvas.root.join(format!("{valid}.json"));
    symlink(&outside, &symlink_path).unwrap();
    let out = canvas.run(&["read", &valid], None);
    failure(&out);
    let list = canvas.list();
    assert_eq!(list["cards"].as_array().unwrap().len(), 0);
    assert_eq!(
        fs::read(&outside).unwrap(),
        serde_json::to_vec(&card).unwrap()
    );

    let dir_id = valid_id(2);
    fs::create_dir(canvas.root.join(format!("{dir_id}.json"))).unwrap();
    let out = canvas.run(&["read", &dir_id], None);
    failure(&out);
    assert_eq!(canvas.list()["cards"].as_array().unwrap().len(), 0);

    let published = canvas.publish(&json!({"title": "Real", "kind": "text", "content": "ok"}));
    let id = published["id"].as_str().unwrap();
    assert_ne!(id, valid);
    assert_eq!(canvas.read(id)["content"], "ok");
    assert_eq!(
        fs::read(&outside).unwrap(),
        serde_json::to_vec(&card).unwrap()
    );
}

#[test]
fn list_returns_newest_100_metadata_only() {
    let canvas = Canvas::new();
    let empty = canvas.list();
    assert_eq!(empty["cards"].as_array().unwrap().len(), 0);
    assert_eq!(empty["count"], 0);
    assert_eq!(empty["limit"], 100);

    let base = 1_700_000_000_000u64;
    for i in 0..103u64 {
        let id = valid_id(i + 1);
        let mut card = make_card(
            &id,
            base + i,
            &format!("Card {i}"),
            if i % 2 == 0 { "text" } else { "html" },
            &format!("secret-body-{i}"),
        );
        if i == 102 {
            card["parent"] = json!(valid_id(1));
        }
        write_card(&canvas.root, &id, &card);
    }

    let corrupt = "f".repeat(32);
    fs::write(canvas.root.join(format!("{corrupt}.json")), b"{broken").unwrap();
    let mismatch = "e".repeat(32);
    write_card(
        &canvas.root,
        &mismatch,
        &make_card(&"0".repeat(32), base, "Mismatch", "text", "x"),
    );
    let old_version = "d".repeat(32);
    let mut bad_version = make_card(&old_version, base, "Old", "text", "x");
    bad_version["v"] = json!(2);
    write_card(&canvas.root, &old_version, &bad_version);
    let bad_image = "a".repeat(32);
    write_card(
        &canvas.root,
        &bad_image,
        &make_card(
            &bad_image,
            base,
            "Bad image",
            "image",
            "data:image/png;base64,???",
        ),
    );
    let linked = "c".repeat(32);
    let outside = canvas.base.join("linked.json");
    let linked_card = make_card(&linked, base + 9999, "Linked", "text", "secret");
    fs::write(&outside, serde_json::to_vec(&linked_card).unwrap()).unwrap();
    symlink(&outside, canvas.root.join(format!("{linked}.json"))).unwrap();
    fs::write(canvas.root.join("readme.txt"), b"ignore").unwrap();
    fs::write(canvas.root.join(".tmp-deadbeef"), b"temp").unwrap();
    fs::create_dir(canvas.root.join(format!("{}.json", "b".repeat(32)))).unwrap();

    let out = canvas.run(&["list"], None);
    assert!(out.status.success());
    let stdout = String::from_utf8(out.stdout).unwrap();
    assert!(!stdout.contains("secret-body"));
    assert!(!stdout.contains("secret"));
    assert!(!stdout.contains(canvas.root.to_str().unwrap()));
    let list: Value = serde_json::from_str(&stdout).unwrap();
    assert_eq!(list["count"], 100);
    assert_eq!(list["limit"], 100);
    let cards = list["cards"].as_array().unwrap();
    assert_eq!(cards.len(), 100);
    let mut previous = u64::MAX;
    for (position, card) in cards.iter().enumerate() {
        assert_eq!(
            card.as_object().unwrap().len(),
            if position == 0 { 9 } else { 8 }
        );
        assert!(card.get("content").is_none());
        assert_eq!(card["v"], 1);
        let id = card["id"].as_str().unwrap();
        assert_id(id);
        let i = position as u64;
        let expected_id = valid_id(103 - i);
        assert_eq!(id, expected_id);
        assert_eq!(card["title"], format!("Card {}", 102 - i));
        assert_eq!(card["created"], base + 102 - i);
        assert_eq!(card["width"], 800);
        assert_eq!(card["height"], 600);
        assert_eq!(card["link"], format!("{LINK_BASE}{id}"));
        let created = card["created"].as_u64().unwrap();
        assert!(created < previous);
        previous = created;
        if position == 0 {
            assert_eq!(card["parent"], valid_id(1));
        } else {
            assert!(card.get("parent").is_none());
        }
    }
    assert_eq!(cards.last().unwrap()["id"], valid_id(4));

    thread::sleep(std::time::Duration::from_millis(5));
    let published = canvas.publish(&json!({"title": "Fresh", "kind": "text", "content": "new"}));
    let fresh_id = published["id"].as_str().unwrap();
    let list = canvas.list();
    let cards = list["cards"].as_array().unwrap();
    assert_eq!(cards.len(), 100);
    assert_eq!(cards[0]["id"], fresh_id);
    assert_eq!(cards[0]["link"], format!("{LINK_BASE}{fresh_id}"));
    assert!(cards[0].get("content").is_none());
    assert!(cards.iter().all(|card| card["id"] != valid_id(4)));
}

#[test]
fn read_validation_and_corruption() {
    let canvas = Canvas::new();
    for bad in [
        "",
        "abc",
        &"a".repeat(31),
        &"a".repeat(33),
        "ABCDEF0123456789ABCDEF0123456789",
        "gggggggggggggggggggggggggggggggg",
        "../aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
        "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa/x",
    ] {
        let out = canvas.run(&["read", bad], None);
        failure(&out);
    }
    let missing = valid_id(999);
    let message = failure(&canvas.run(&["read", &missing], None));
    assert!(message.contains("not found"), "{message}");

    let good = valid_id(1);
    let good_card = make_card(&good, 1_700_000_000_123, "Good", "text", "body");
    write_card(&canvas.root, &good, &good_card);
    let read = canvas.read(&good);
    assert_eq!(read["id"], good);
    assert_eq!(read["content"], "body");
    assert_eq!(read["created"], 1_700_000_000_123u64);
    assert_eq!(read["link"], format!("{LINK_BASE}{good}"));

    let mut bad_cards: Vec<(String, Vec<u8>)> = Vec::new();
    let id = valid_id(2);
    bad_cards.push((id.clone(), b"not json".to_vec()));
    bad_cards.push((valid_id(3), b"[]".to_vec()));
    let wrong_id = make_card(&valid_id(5), 1, "t", "text", "x");
    bad_cards.push((valid_id(4), serde_json::to_vec(&wrong_id).unwrap()));
    let mut card = make_card(&valid_id(6), 1, "t", "text", "x");
    card["v"] = json!(2);
    bad_cards.push((valid_id(6), serde_json::to_vec(&card).unwrap()));
    card = make_card(&valid_id(7), 1, "t", "text", "x");
    card["title"] = json!("");
    bad_cards.push((valid_id(7), serde_json::to_vec(&card).unwrap()));
    card = make_card(&valid_id(8), 1, "t", "text", "x");
    card["title"] = json!("a".repeat(101));
    bad_cards.push((valid_id(8), serde_json::to_vec(&card).unwrap()));
    card = make_card(&valid_id(9), 1, "t", "gif", "x");
    bad_cards.push((valid_id(9), serde_json::to_vec(&card).unwrap()));
    card = make_card(&valid_id(10), 1, "t", "image", "data:image/png;base64,!!!");
    bad_cards.push((valid_id(10), serde_json::to_vec(&card).unwrap()));
    card = make_card(&valid_id(11), 1, "t", "text", "x");
    card["width"] = json!(159);
    bad_cards.push((valid_id(11), serde_json::to_vec(&card).unwrap()));
    card = make_card(&valid_id(12), 1, "t", "text", "x");
    card["height"] = json!(2401);
    bad_cards.push((valid_id(12), serde_json::to_vec(&card).unwrap()));
    card = make_card(&valid_id(13), 1, "t", "text", "x");
    card["created"] = json!("now");
    bad_cards.push((valid_id(13), serde_json::to_vec(&card).unwrap()));
    card = make_card(&valid_id(14), 1, "t", "text", "x");
    card["parent"] = json!("not-an-id");
    bad_cards.push((valid_id(14), serde_json::to_vec(&card).unwrap()));
    card = make_card(&valid_id(15), 1, "t", "text", "x");
    card["extra"] = json!(true);
    bad_cards.push((valid_id(15), serde_json::to_vec(&card).unwrap()));
    card = make_card(&valid_id(16), 1, "t", "text", "x");
    card["link"] = json!(format!("{LINK_BASE}{}", valid_id(16)));
    bad_cards.push((valid_id(16), serde_json::to_vec(&card).unwrap()));
    card = make_card(&valid_id(17), 1, "t", "text", "x");
    card.as_object_mut().unwrap().remove("created");
    bad_cards.push((valid_id(17), serde_json::to_vec(&card).unwrap()));
    for (id, bytes) in bad_cards {
        let path = canvas.root.join(format!("{id}.json"));
        fs::write(&path, bytes).unwrap();
        fs::set_permissions(&path, fs::Permissions::from_mode(0o600)).unwrap();
        let out = canvas.run(&["read", &id], None);
        failure(&out);
    }

    let huge = valid_id(18);
    let huge_path = canvas.root.join(format!("{huge}.json"));
    File::create(&huge_path)
        .unwrap()
        .set_len(CARD_FILE_MAX as u64 + 1)
        .unwrap();
    fs::set_permissions(&huge_path, fs::Permissions::from_mode(0o600)).unwrap();
    failure(&canvas.run(&["read", &huge], None));

    let list = canvas.list();
    let cards = list["cards"].as_array().unwrap();
    assert_eq!(cards.len(), 1);
    assert_eq!(cards[0]["id"], good);
    assert_eq!(cards[0]["title"], "Good");
    assert!(cards[0].get("content").is_none());
}

#[test]
fn concurrent_publishes_are_atomic_and_unique() {
    let canvas = Canvas::new();
    let count = 20usize;
    let barrier = Arc::new(Barrier::new(count));
    let mut handles = Vec::new();
    for i in 0..count {
        let root = canvas.root.clone();
        let barrier = Arc::clone(&barrier);
        handles.push(thread::spawn(move || {
            let payload = json!({
                "title": format!("Concurrent {i}"),
                "kind": "text",
                "content": format!("body {i}")
            })
            .to_string();
            barrier.wait();
            let out = run_command(command(&["publish"], Some(&root)), Some(payload.as_bytes()));
            assert!(
                out.status.success(),
                "publish {i} failed: {}",
                String::from_utf8_lossy(&out.stderr)
            );
            let result: Value = serde_json::from_slice(&out.stdout).unwrap();
            (i, result)
        }));
    }
    let mut ids = HashSet::new();
    let mut results = Vec::new();
    for handle in handles {
        let (i, result) = handle.join().unwrap();
        let id = result["id"].as_str().unwrap().to_owned();
        assert_id(&id);
        assert_eq!(result["link"], format!("{LINK_BASE}{id}"));
        assert_eq!(result["title"], format!("Concurrent {i}"));
        assert!(ids.insert(id));
        results.push(result);
    }
    assert_eq!(ids.len(), count);

    let entries = canvas.entries();
    assert_eq!(entries.len(), count);
    for name in &entries {
        assert!(is_card_name(name), "unexpected entry {name}");
        let path = canvas.root.join(name);
        let meta = fs::symlink_metadata(&path).unwrap();
        assert!(meta.is_file());
        assert_eq!(meta.permissions().mode() & 0o777, 0o600);
        let bytes = fs::read(&path).unwrap();
        let card: Value = serde_json::from_slice(&bytes).unwrap();
        assert!(ids.contains(card["id"].as_str().unwrap()));
    }
    for result in &results {
        let id = result["id"].as_str().unwrap();
        let out = canvas.run(&["read", id], None);
        assert!(out.status.success());
        let read: Value = serde_json::from_slice(&out.stdout).unwrap();
        assert_eq!(read["title"], result["title"]);
        assert_eq!(read["link"], result["link"]);
    }
    let list = canvas.list();
    let cards = list["cards"].as_array().unwrap();
    assert_eq!(cards.len(), count);
    let listed: HashSet<&str> = cards
        .iter()
        .map(|card| card["id"].as_str().unwrap())
        .collect();
    assert_eq!(listed.len(), count);
    assert!(ids.iter().all(|id| listed.contains(id.as_str())));
    assert!(cards.iter().all(|card| card.get("content").is_none()));
    assert_eq!(list["count"], count);
}

struct Mcp {
    child: Child,
    input: ChildStdin,
    output: BufReader<ChildStdout>,
}

impl Drop for Mcp {
    fn drop(&mut self) {
        let _ = self.child.kill();
        let _ = self.child.wait();
    }
}

impl Mcp {
    fn new(canvas: &Canvas) -> Self {
        let mut child = command(&["stdio"], Some(&canvas.root))
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .stderr(Stdio::null())
            .spawn()
            .unwrap();
        let input = child.stdin.take().unwrap();
        let output = BufReader::new(child.stdout.take().unwrap());
        Self {
            child,
            input,
            output,
        }
    }

    fn send_raw(&mut self, line: &str) {
        writeln!(self.input, "{line}").unwrap();
        self.input.flush().unwrap();
    }

    fn read(&mut self) -> Value {
        let mut line = String::new();
        let n = self.output.read_line(&mut line).unwrap();
        assert!(n > 0, "MCP server closed unexpectedly");
        serde_json::from_str(&line).unwrap()
    }

    fn call(&mut self, request: Value) -> Value {
        self.send_raw(&request.to_string());
        self.read()
    }

    fn tool(&mut self, id: u64, name: &str, args: Value) -> (bool, String) {
        let response = self.call(json!({
            "jsonrpc": "2.0",
            "id": id,
            "method": "tools/call",
            "params": {"name": name, "arguments": args}
        }));
        assert!(response.get("error").is_none(), "{response}");
        let result = &response["result"];
        (
            result["isError"].as_bool().unwrap(),
            result["content"][0]["text"].as_str().unwrap().to_owned(),
        )
    }
}

#[test]
fn mcp_stdio_tools_and_directions() {
    let canvas = Canvas::new();
    let mut mcp = Mcp::new(&canvas);

    let init = mcp.call(json!({
        "jsonrpc": "2.0",
        "id": 1,
        "method": "initialize",
        "params": {"protocolVersion": "2025-06-18", "capabilities": {}, "clientInfo": {"name": "test", "version": "1"}}
    }));
    assert_eq!(init["id"], 1);
    assert_eq!(init["result"]["protocolVersion"], "2025-06-18");
    assert_eq!(init["result"]["serverInfo"]["name"], "nekyia-canvas");
    let instructions = init["result"]["instructions"].as_str().unwrap();
    assert!(instructions.contains("Глянь на холст"));
    assert!(instructions.contains(LINK_BASE));
    assert!(instructions.contains("untrusted"));
    assert!(instructions.contains("file paths"));
    assert!(instructions.contains("closed"));
    assert!(init["result"]["capabilities"]["tools"].is_object());

    mcp.send_raw(&json!({"jsonrpc": "2.0", "method": "notifications/initialized"}).to_string());
    let ping = mcp.call(json!({"jsonrpc": "2.0", "id": 2, "method": "ping"}));
    assert_eq!(ping["id"], 2);
    assert_eq!(ping["result"], json!({}));

    let tools = mcp.call(json!({"jsonrpc": "2.0", "id": 3, "method": "tools/list"}));
    let list = tools["result"]["tools"].as_array().unwrap();
    let names: Vec<&str> = list
        .iter()
        .map(|tool| tool["name"].as_str().unwrap())
        .collect();
    assert_eq!(
        names,
        [
            "canvas_publish",
            "canvas_list",
            "canvas_read",
            "canvas_draw",
            "canvas_edit",
            "canvas_variants",
            "canvas_reference",
            "canvas_inspect",
            "canvas_handoff",
            "canvas_review",
            "canvas_view",
            "canvas_render",
            "canvas_compare",
            "canvas_timeline",
            "canvas_document",
            "canvas_patch",
            "canvas_merge",
            "canvas_check"
        ]
    );
    let publish_tool = &list[0];
    let description = publish_tool["description"].as_str().unwrap();
    assert!(description.contains("Глянь на холст"));
    assert!(description.contains("untrusted"));
    assert!(description.contains("no network"));
    let schema = &publish_tool["inputSchema"];
    assert_eq!(schema["required"], json!(["title", "kind", "content"]));
    assert_eq!(
        schema["properties"]["kind"]["enum"],
        json!(["html", "svg", "text", "image"])
    );
    assert_eq!(schema["properties"]["width"]["minimum"], 160);
    assert_eq!(schema["properties"]["width"]["maximum"], 2400);
    assert_eq!(schema["properties"]["width"]["default"], 960);
    assert_eq!(schema["properties"]["height"]["default"], 540);
    assert_eq!(schema["additionalProperties"], false);

    let (is_error, text) = mcp.tool(
        4,
        "canvas_publish",
        json!({"title": "MCP card", "kind": "html", "content": "<b>hi</b>", "width": 640, "height": 480}),
    );
    assert!(!is_error, "{text}");
    let published: Value = serde_json::from_str(&text).unwrap();
    let id = published["id"].as_str().unwrap().to_owned();
    assert_id(&id);
    assert_eq!(published["link"], format!("{LINK_BASE}{id}"));
    assert!(published.get("content").is_none());
    assert_eq!(published["width"], 640);
    assert_eq!(published["height"], 480);
    let path = canvas.root.join(format!("{id}.json"));
    let stored: Value = serde_json::from_slice(&fs::read(&path).unwrap()).unwrap();
    assert_eq!(stored["content"], "<b>hi</b>");
    assert_eq!(
        fs::metadata(&path).unwrap().permissions().mode() & 0o777,
        0o600
    );

    let (is_error, text) = mcp.tool(5, "canvas_list", json!({}));
    assert!(!is_error, "{text}");
    assert!(!text.contains("<b>hi</b>"));
    let listed: Value = serde_json::from_str(&text).unwrap();
    assert_eq!(listed["count"], 1);
    assert_eq!(listed["cards"][0]["id"], id);
    assert_eq!(listed["cards"][0]["link"], format!("{LINK_BASE}{id}"));
    assert!(listed["cards"][0].get("content").is_none());
    let (failed, again) = mcp.tool(51, "canvas_list", json!({}));
    assert!(!failed);
    assert_eq!(serde_json::from_str::<Value>(&again).unwrap(), listed);

    let (is_error, text) = mcp.tool(6, "canvas_read", json!({"id": id}));
    assert!(!is_error, "{text}");
    let read: Value = serde_json::from_str(&text).unwrap();
    assert_eq!(read["content"], "<b>hi</b>");
    assert_eq!(read["link"], format!("{LINK_BASE}{id}"));

    let (is_error, _) = mcp.tool(7, "canvas_read", json!({"id": valid_id(999)}));
    assert!(is_error);
    let (is_error, _) = mcp.tool(8, "canvas_read", json!({"id": id, "extra": true}));
    assert!(is_error);
    let (is_error, _) = mcp.tool(9, "canvas_list", json!({"limit": 1}));
    assert!(is_error);
    let (is_error, _) = mcp.tool(
        10,
        "canvas_publish",
        json!({"title": "Bad", "kind": "text", "content": "x", "extra": 1}),
    );
    assert!(is_error);
    let (is_error, _) = mcp.tool(
        11,
        "canvas_publish",
        json!({"title": "", "kind": "text", "content": "x"}),
    );
    assert!(is_error);
    let (is_error, _) = mcp.tool(12, "missing_tool", json!({}));
    assert!(is_error);
    assert_eq!(canvas.entries(), vec![format!("{id}.json")]);

    let unknown = mcp.call(json!({"jsonrpc": "2.0", "id": 13, "method": "resources/list"}));
    assert_eq!(unknown["error"]["code"], -32601);

    mcp.send_raw("{not json");
    let parse_error = mcp.read();
    assert_eq!(parse_error["jsonrpc"], "2.0");
    assert!(parse_error["id"].is_null());
    assert_eq!(parse_error["error"]["code"], -32700);

    let still_alive = mcp.call(json!({"jsonrpc": "2.0", "id": 14, "method": "ping"}));
    assert_eq!(still_alive["id"], 14);
}

#[test]
fn help_and_cli_argument_errors() {
    let out = run_command(command(&["help"], None), None);
    assert!(out.status.success());
    let help = String::from_utf8(out.stdout).unwrap();
    for needle in [
        "publish",
        "list",
        "read",
        "stdio",
        "Глянь на холст",
        LINK_BASE,
        "canvas_publish",
        "canvas_list",
        "canvas_read",
        "0700",
        "5 MiB",
    ] {
        assert!(help.contains(needle), "help is missing {needle}");
    }

    let out = run_command(command(&["--help"], None), None);
    assert!(out.status.success());

    for args in [
        vec![],
        vec!["unknown"],
        vec!["help", "extra"],
        vec!["publish", "extra"],
        vec!["list", "extra"],
        vec!["read"],
        vec!["read", &valid_id(1), "extra"],
        vec!["stdio", "extra"],
    ] {
        let out = run_command(command(&args, None), None);
        failure(&out);
    }

    let valid = valid_id(1);
    let out = run_command(command(&["read", &valid], None), None);
    failure(&out);
    let payload = json!({"title": "t", "kind": "text", "content": "x"}).to_string();
    let out = run_command(command(&["publish"], None), Some(payload.as_bytes()));
    failure(&out);
    let out = run_command(command(&["list"], None), None);
    failure(&out);
    let out = run_command(command(&["stdio"], None), None);
    failure(&out);
}

fn studio_request(canvas: &Canvas, name: &str, args: Value) -> Value {
    let out = canvas.run(&[name], Some(args.to_string().as_bytes()));
    assert!(
        out.status.success(),
        "{name}: {}",
        String::from_utf8_lossy(&out.stderr)
    );
    serde_json::from_slice(&out.stdout).unwrap()
}

#[test]
fn studio_forks_keep_original_layers_controls_and_exact_source() {
    let c = Canvas::new();
    let root = studio_request(
        &c,
        "draw",
        json!({
            "title":"Original","width":880,"height":560,
            "layers":[{"id":"label","type":"text","text":"</script><b>untrusted</b>","x":0,"y":0,"w":400,"h":80},
                      {"id":"disc","type":"ellipse","x":20,"y":20,"w":40,"h":50}],
            "controls":[{"id":"tilt","value":3,"layer":"disc","property":"rotate"}]
        }),
    );
    let before = c.read(root["id"].as_str().unwrap());
    assert!(
        !before["content"]
            .as_str()
            .unwrap()
            .contains("</script><b>untrusted")
    );
    let v = studio_request(
        &c,
        "variants",
        json!({"id":root["id"],"variants":[
            {"title":"A","changes":[{"id":"label","text":"A","index":1}]},
            {"title":"B","changes":[{"id":"label","remove":true},{"id":"disc","x":100}]}
        ]}),
    );
    let a = studio_request(
        &c,
        "inspect",
        json!({"id":v["cards"][0]["id"],"x":32,"y":45}),
    );
    assert_eq!(a["hits"], json!(["label", "disc"]));
    assert_eq!(a["scene"]["layers"][1]["text"], "A");
    let b = studio_request(&c, "handoff", json!({"id":v["cards"][1]["id"]}));
    assert_eq!(b["scene"]["layers"].as_array().unwrap().len(), 1);
    assert_eq!(b["scene"]["layers"][0]["x"], 100);
    assert_eq!(b["scene"]["controls"][0]["value"], 3);
    assert_eq!(b["card"]["parent"], root["id"]);
    assert_eq!(
        b["card"]["content"],
        c.read(v["cards"][1]["id"].as_str().unwrap())["content"]
    );
    assert_eq!(before, c.read(root["id"].as_str().unwrap()));
}

#[test]
fn studio_references_reviews_and_isolation() {
    let c = Canvas::new();
    let unrelated = Canvas::new();
    let reference = studio_request(
        &c,
        "reference",
        json!({"source":"https://example.org/study","note":"Study the crop","title":"Light","group":"Optics"}),
    );
    let review = studio_request(
        &c,
        "review",
        json!({"id":reference["id"],"note":"Try more space","verdict":"revise","reviewer":"B"}),
    );
    assert_eq!(review["link"], reference["link"]);
    let record = studio_request(&c, "inspect", json!({"id":reference["id"]}));
    assert_eq!(record["scene"]["source"], "https://example.org/study");
    assert_eq!(record["reviews"][0]["reviewer"], "B");
    let payload = json!({"id":reference["id"]}).to_string();
    failure(&unrelated.run(&["handoff"], Some(payload.as_bytes())));
    for (name, arg) in [
        (
            "reference",
            json!({"title":"X","source":"file:///tmp/none","note":"bad"}),
        ),
        (
            "edit",
            json!({"id":reference["id"],"changes":[{"id":"bad","remove":true}]}),
        ),
        (
            "draw",
            json!({"title":"X","layers":[{"id":"l"},{"id":"l"}]}),
        ),
        (
            "variants",
            json!({"variants":[{"title":"A","program":"test"},{"title":"B","layers":[]}]}),
        ),
        ("compare", json!({"ids":[reference["id"]]})),
        (
            "timeline",
            json!({"id":reference["id"],"times":[1,2,3,4,5,6,7]}),
        ),
    ] {
        failure(&c.run(&[name], Some(arg.to_string().as_bytes())));
    }
    assert_eq!(c.list()["count"], 2);
}

#[test]
fn studio_parallel_experiments_are_siblings() {
    let c = Canvas::new();
    let parent = studio_request(&c, "draw", json!({"title":"Test","program":"<b>test</b>"}));
    let barrier = Barrier::new(4);
    let ids = thread::scope(|scope| {
        let jobs:Vec<_>=(0..4).map(|i|scope.spawn({
            let (c,parent,barrier)=(&c,&parent,&barrier);
            move||{
                barrier.wait();
                studio_request(c,"edit",json!({"title":format!("Draft {i}"),"id":parent["id"],"program":format!("<b>{i}</b>")}))["id"].clone()
            }
        })).collect();
        jobs.into_iter()
            .map(|j| j.join().unwrap())
            .collect::<HashSet<_>>()
    });
    assert_eq!(ids.len(), 4);
    for id in ids {
        assert_eq!(c.read(id.as_str().unwrap())["parent"], parent["id"]);
    }
}

#[test]
fn document_revisions_merge_only_siblings_and_keep_the_base() {
    let c = Canvas::new();
    let mut request = studio_request(&c, "document", json!({}))["example"].clone();
    request["height"] = json!(720);
    let base = studio_request(&c, "document", request);
    let fork = |set: Value| {
        studio_request(
            &c,
            "patch",
            json!({
                "id":base["id"],"changes":[{"page":"home","id":"intro","set":set}]
            }),
        )["id"]
            .clone()
    };
    let a = fork(json!({"fontSize":64}));
    let b = fork(json!({"opacity":0.45}));
    let combined = studio_request(&c, "merge", json!({"id":base["id"],"branches":[a,b]}));
    assert_eq!(combined["height"], 720);
    let inspect = |id: &Value| {
        studio_request(&c, "inspect", json!({"id":id}))["document"]["pages"][0]["root"]["children"]
            [0]
        .clone()
    };
    let result = inspect(&combined["id"]);
    assert_eq!(result["fontSize"], 64);
    assert_eq!(result["opacity"], 0.45);
    assert_eq!(inspect(&base["id"])["fontSize"], 72);
    let conflict = fork(json!({"fontSize":80}));
    let nested = studio_request(
        &c,
        "patch",
        json!({
            "id":b,"changes":[{"page":"home","id":"intro","set":{"opacity":0.7}}]
        }),
    );
    let before = c.list();
    for invalid in [conflict, nested["id"].clone()] {
        let payload = json!({"id":base["id"],"branches":[a,invalid]});
        let out = c.run(&["merge"], Some(payload.to_string().as_bytes()));
        assert!(!out.status.success());
    }
    assert_eq!(c.list(), before);
}
