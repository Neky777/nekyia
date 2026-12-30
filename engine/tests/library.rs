use nekyia_session::library::run;
use serde_json::{Value, json};
use std::{
    fs,
    os::unix::fs::{MetadataExt, symlink},
    path::PathBuf,
};
struct Fixture(PathBuf);
impl Fixture {
    fn new() -> Self {
        let root = std::env::temp_dir().join(format!(
            "nk-lib-{}-{:?}",
            std::process::id(),
            std::thread::current().id()
        ));
        fs::create_dir(&root).unwrap();
        fs::create_dir(root.join("project")).unwrap();
        Self(root.canonicalize().unwrap())
    }
    fn put(&self, spec: &Value, files: &[u8]) -> Value {
        run(&self.0, spec, files).unwrap()["entry"].clone()
    }
    fn call(&self, row: &Value, op: &str) -> Value {
        self.put(
            &json!({"op":op,"id":row["id"],"revision":row["revision"]}),
            &[],
        )
    }
    fn intact(&self) -> bool {
        run(&self.0, &json!({"op":"check"}), &[][..]).unwrap()["items"][0]["intact"] == true
    }
}
impl Drop for Fixture {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.0);
    }
}

#[test]
fn install_update_disable_enable_without_redownloading_and_refuse_manual_edits() {
    let f = Fixture::new();
    let dir = f.0.join("project");
    let mut s = json!({"op":"put","root":dir,"kind":"skill","agents":["codex","pi","agy"],"name":"art","files":[{"path":"SKILL.md","bytes":3}],"repo":"team/art","commit":"a".repeat(40)});
    let first = f.put(&s, b"one");
    let path = dir.join(".agents/skills/art/SKILL.md");
    let pi = dir.join(".pi/skills/art/SKILL.md");
    assert!(f.intact());
    assert!(!f.0.join(".agents").exists());
    s["id"] = first["id"].clone();
    s["revision"] = first["revision"].clone();
    s["commit"] = json!("b".repeat(40));
    fs::write(&pi, b"xxx").unwrap();
    assert!(!f.intact());
    assert!(run(&f.0, &s, &b"two"[..]).is_err());
    assert_eq!(fs::read(&path).unwrap(), b"one");
    assert_eq!(fs::read(&pi).unwrap(), b"xxx");
    fs::write(&pi, b"one").unwrap();
    let next = f.put(&s, b"two");
    assert!(run(&f.0, &s, &b"old"[..]).is_err());
    assert_eq!(fs::read(&path).unwrap(), b"two");
    let off = f.call(&next, "disable");
    assert!(!path.exists());
    assert!(!pi.exists());
    let on = f.call(&off, "enable");
    assert_eq!(fs::read(&pi).unwrap(), b"two");
    f.call(&on, "remove");
    assert!(!path.exists());
}
#[test]
fn desktop_defaults_install_check_and_remove_with_no_team_only_clients() {
    let f = Fixture::new();
    let agents: Vec<_> = nekyia_session::harness::extension_clients().collect();
    assert_eq!(
        agents,
        ["codex", "pi", "opencode", "agy", "claude", "cursor"]
    );
    let mut spec = json!({"op":"put","kind":"skill","root":null,"name":"art",
        "repo":"team/art","commit":"a".repeat(40),"agents":agents,"files":[{"path":"SKILL.md","bytes":3}]});
    let files = [
        ".agents",
        ".pi/agent",
        ".config/opencode",
        ".gemini/config",
        ".claude",
        ".cursor",
    ]
    .map(|dir| f.0.join(dir).join("skills/art/SKILL.md"));
    for unexpected in ["daimon", "agentastic", "devin", "other", "codex"] {
        spec["agents"] = json!(["codex", unexpected]);
        assert!(run(&f.0, &spec, &b"one"[..]).is_err());
        assert!(!files.iter().any(|file| file.exists()));
    }
    spec["agents"] = json!(agents);
    let installed = f.put(&spec, b"one");
    assert!(f.intact());
    for file in &files {
        assert_eq!(fs::read(file).unwrap(), b"one");
    }
    f.call(&installed, "remove");
    assert!(!files.iter().any(|file| file.exists()));
}

#[test]
fn native_servers_keep_unrelated_keys_and_conflicts_are_atomic() {
    let f = Fixture::new();
    let p = f.0.join(".pi/agent");
    fs::create_dir_all(&p).unwrap();
    let before = json!({"existing":true,"mcpServers":{"user":{"command":"kept"}}});
    let file = p.join("mcp.json");
    fs::write(&file, before.to_string()).unwrap();
    let spec = json!({"op":"put","root":null,"kind":"mcp","name":"tools","agents":["pi","cursor","agy","claude","codex","opencode"],"server":{"command":"my-cli","args":["--stdio"]}});
    let row = f.put(&spec, &[]);
    assert!(row.get("server").is_none());
    assert!(f.intact());
    assert_eq!(file.metadata().unwrap().mode() & 0o777, 0o600);
    let cursor = f.0.join(".cursor/mcp.json");
    let prior = fs::read(&cursor).unwrap();
    fs::write(&cursor, b"{}").unwrap();
    assert!(!f.intact());
    let mut remove = row.clone();
    remove["op"] = json!("remove");
    assert!(run(&f.0, &remove, &[][..]).is_err());
    assert!(fs::read_to_string(&file).unwrap().contains("my-cli"));
    fs::write(cursor, prior).unwrap();
    f.call(&row, "remove");
    assert_eq!(
        serde_json::from_slice::<Value>(&fs::read(file).unwrap()).unwrap(),
        before
    );
}
#[test]
fn rejects_links_secret_maps_and_ambiguous_scopes() {
    let f = Fixture::new();
    let project = f.0.join("project");
    let mut spec =
        json!({"op":"put","kind":"mcp","name":"tool","agents":["pi"],"server":{"command":"test"}});
    assert!(run(&f.0, &spec, &[][..]).is_err());
    spec["root"] = json!(project);
    for transport in [
        json!({"command":"test","env":{"TOKEN":"hidden"}}),
        json!({"url":"http://localhost:88.example.com/"}),
        json!({"url":"https://example.com/#secret"}),
    ] {
        spec["server"] = transport;
        assert!(run(&f.0, &spec, &[][..]).is_err());
    }
    spec["server"] = json!({"url":"http://localhost:3000/mcp"});
    symlink(&f.0, project.join(".pi")).unwrap();
    assert!(run(&f.0, &spec, &[][..]).is_err());
    assert!(!f.0.join("mcp.json").exists());
}
