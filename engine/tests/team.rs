use serde_json::{Value, json};
use std::{
    fs,
    io::{BufRead, BufReader, Write},
    os::unix::fs::{PermissionsExt, symlink},
    path::PathBuf,
    process::{Child, ChildStdout, Command, Stdio},
    sync::atomic::{AtomicUsize, Ordering},
    time::Duration,
};

static NEXT: AtomicUsize = AtomicUsize::new(0);
const LEADER: &str = "a3257f40-0d04-40a3-8433-05c84a992ada";

struct Bridge {
    base: PathBuf,
    process: Child,
    lines: BufReader<ChildStdout>,
    cfg: Value,
}
impl Drop for Bridge {
    fn drop(&mut self) {
        drop(self.process.stdin.take());
        let _ = self.process.wait();
        let _ = fs::remove_dir_all(&self.base);
    }
}
impl Bridge {
    fn new(isolated: bool, profiles: &[&str]) -> Self {
        Self::configured(isolated, profiles, None)
    }
    fn configured(isolated: bool, profiles: &[&str], mode: Option<&str>) -> Self {
        let base = std::env::temp_dir().join(format!(
            "nekyia test {} {}",
            std::process::id(),
            NEXT.fetch_add(1, Ordering::Relaxed)
        ));
        fs::create_dir(&base).unwrap();
        fs::set_permissions(&base, fs::Permissions::from_mode(0o700)).unwrap();
        let base = base.canonicalize().unwrap();
        let root = base.join("project");
        let state = base.join("reports");
        fs::create_dir(&root).unwrap();
        fs::create_dir(&state).unwrap();
        fs::set_permissions(&state, fs::Permissions::from_mode(0o700)).unwrap();
        fs::write(root.join("normal"), "Привет").unwrap();
        fs::write(base.join("outside"), "secret").unwrap();
        fs::write(root.join(".env"), "private").unwrap();
        symlink(&base, root.join("escape")).unwrap();
        if isolated {
            for args in [
                vec!["init", "-q"],
                vec!["add", "normal"],
                vec![
                    "-c",
                    "user.name=Test",
                    "-c",
                    "user.email=test@example.invalid",
                    "commit",
                    "-qm",
                    "base",
                ],
            ] {
                assert!(
                    Command::new("/usr/bin/git")
                        .current_dir(&root)
                        .env_clear()
                        .env("HOME", &base)
                        .args(args)
                        .status()
                        .unwrap()
                        .success()
                );
            }
        }
        let worker = base.join("fixture");
        fs::write(
            &worker,
            r#"#!/bin/sh
[ -z "$CODEX_THREAD_ID" ] || exit 3
[ -t 0 ] && [ -t 1 ] && [ -t 2 ] || exit 7
stty -echo

case "$*" in
    *group-gate*)
        n=0
        while [ ! -f "$HOME/start-group" ]; do
            n=$((n+1)); [ "$n" -lt 300 ] || exit 2
            sleep 0.1
        done ;;
esac
case "$*" in
    *author-fixture*)
        printf edited > normal
        printf new > untracked
        echo written | "$NEKYIA_WORKER_HOST" report ;;
    *successor-fixture*)
        test "$(cat normal)" = edited && test "$(cat untracked)" = new || exit 6
        echo kept | "$NEKYIA_WORKER_HOST" report ;;
    *review-fixture*)
        echo '{"op":"outcome","checks":[{"name":"fixture diff","status":"failed"}],"remaining":["fix first line"],"verdict":"changes_requested"}' | "$NEKYIA_PROJECT_HOST" channel >/dev/null
        echo found-issue | "$NEKYIA_WORKER_HOST" report ;;
    *outcome-fixture*)
        echo '{"op":"outcome","checks":[{"name":"build","status":"passed"}],"remaining":["live run"]}' | "$NEKYIA_PROJECT_HOST" channel >/dev/null
        echo '{"op":"outcome","verdict":"approved"}' | "$NEKYIA_PROJECT_HOST" channel >/dev/null
        echo submitted | "$NEKYIA_WORKER_HOST" report ;;
    *handoff-task*) echo $$ >> original.pid; n=0; while [ ! -f finish ]; do n=$((n+1)); [ "$n" -lt 120 ] || exit 2; sleep 0.1; done; echo finished | "$NEKYIA_WORKER_HOST" report ;;
    *login-monitor-fixture*)
        printf 'Select login method:\r\n1. Claude account with subscription\r\n2. Anthropic Console account\r\nSECRET-PROMPT\r\n'
        IFS= read -r line || exit 1
        echo finished | "$NEKYIA_WORKER_HOST" report ;;
    *route-fixture*)
        if [ -f untracked ]; then
            test "$(cat normal)" = edited && test "$(cat untracked)" = new || exit 6
            echo kept | "$NEKYIA_WORKER_HOST" report
        else
            printf edited > normal
            printf new > untracked
            echo '{"op":"blocked","reason":"limit","text":"quota reached"}' | "$NEKYIA_PROJECT_HOST" channel >/dev/null
            echo "partial" | "$NEKYIA_WORKER_HOST" report
        fi ;;
    *quota-task*) echo '{"op":"blocked","reason":"limit","text":"test limit"}' | "$NEKYIA_PROJECT_HOST" channel >/dev/null; echo "partial" | "$NEKYIA_WORKER_HOST" report ;;
    *channel-task*) echo '{"op":"resource","text":"need visual review"}' | "$NEKYIA_PROJECT_HOST" channel | "$NEKYIA_WORKER_HOST" report ;;
    *swarm-guidance-fixture*|*swarm-chat-fixture*)
        n=0
        while [ ! -f finish-round ]; do
            n=$((n+1)); [ "$n" -lt 200 ] || exit 2
            sleep 0.1
        done
        case "$*" in
            *swarm-chat-fixture*)
                # Keep long lines intact and make the digest fill its budget.
                stty -icanon
                printf '%04096d' 0 | "$NEKYIA_WORKER_HOST" report || exit 1
                while IFS= read -r line; do
                    case "$line" in *"Compare these previous reports"*) break ;; esac
                    printf '%s\n' "$line"
                done > "turn-$$"
                echo "turn-$$" | "$NEKYIA_WORKER_HOST" report || exit 1
                exec /bin/sleep 20 ;;
        esac
        echo 'First round complete' | "$NEKYIA_WORKER_HOST" report || exit 1
        # The simulated CLI reads only its next prompt, never its inbox.
        while IFS= read -r line; do
            case "$line" in
                *offline*) printf '%s\n' "$line" | "$NEKYIA_WORKER_HOST" report ;;
            esac
        done ;;
    *swarm-inbox-fixture*)
        case "$*" in
            *"--model speaker"*)
                echo '{"op":"message","to":"all","text":"Готов / Ready"}' | "$NEKYIA_PROJECT_HOST" channel >/dev/null ;;
        esac
        # Read once, after the desktop retries its send. Publish only complete JSON.
        n=0
        while [ ! -f read-inbox ]; do
            n=$((n+1)); [ "$n" -lt 200 ] || exit 2
            sleep 0.1
        done
        echo '{"op":"inbox","after":0}' | "$NEKYIA_PROJECT_HOST" channel > "pending-$$" || exit 3
        mv "pending-$$" "inbox-$$"
        exec /bin/sleep 20 ;;
    *decision-slow*)
        n=0
        while [ ! -f slow-go ]; do n=$((n+1)); [ "$n" -lt 300 ] || exit 2; sleep 0.05; done
        echo finished | "$NEKYIA_WORKER_HOST" report ;;
    *long-task*) echo $$ >> worker.pids; exec /bin/sleep 30 ;;
    *wait-task*)
        [ -z "$NEKYIA_WORKER_WATCH" ] || exit 9
        mkfifo steps || exit 1
        echo ready | "$NEKYIA_WORKER_HOST" report
        IFS= read -r line || exit 1
        while IFS= read -r step; do
            case "$step" in
                finish) printf '\033]133;C\007result\033]133;D;7\007\033]133;A\007' ;;
                block) echo '{"op":"blocked","reason":"access","text":"missing access"}' | "$NEKYIA_PROJECT_HOST" channel >/dev/null ;;
                ask) echo '{"op":"message","to":"user","text":"private question"}' | "$NEKYIA_PROJECT_HOST" channel >/dev/null ;;
                return) echo complete | "$NEKYIA_WORKER_HOST" report ;;
                stop) exit 1 ;;
            esac
        done < steps ;;
    *frame-task*)
        [ -z "$NEKYIA_WORKER_COMPACT_FRAMES" ] || exit 9
        printf '\033]133;C\007\033[2J\033[HFrame one Привет\033[8mhidden\033[0m'
        echo ready | "$NEKYIA_WORKER_HOST" report
        IFS= read -r line || exit 1
        printf '\r\033[2KFrame two\033]133;D;3\007\033]133;C\007\033]133;D;7\007'
        echo changed | "$NEKYIA_WORKER_HOST" report ;;
    *live-task*) echo "private_payload"; sleep 8 ;;
    *intentional-error*) exit 1 ;;
    *large-result*) /usr/bin/yes x | /usr/bin/tr -d '\n' | /usr/bin/head -c 65000 | "$NEKYIA_WORKER_HOST" report ;;
    *) printf '%s\n%s\n%s\n' "$PWD" "$*" "$OPENCODE_CONFIG_CONTENT" | "$NEKYIA_WORKER_HOST" report ;;
esac
while IFS= read -r line; do
    case "$line" in *github-revision-fixture*) printf corrected > normal ;; esac
    printf '%s\n' "$line" | "$NEKYIA_WORKER_HOST" report
done
"#,
        )
        .unwrap();
        fs::set_permissions(&worker, fs::Permissions::from_mode(0o700)).unwrap();
        let mut roster = json!({});
        for k in profiles {
            roster[k] = json!(&worker)
        }
        let mut cfg = json!({"root":root,"state":state,"profiles":roster,"isolated":isolated});
        if let Some(mode) = mode {
            cfg["mode"] = json!(mode);
            cfg["leader"] = json!(LEADER);
        }
        let (process, lines) = Self::start(&base, &cfg);
        Self {
            base,
            process,
            lines,
            cfg,
        }
    }
    fn start(base: &std::path::Path, cfg: &Value) -> (Child, BufReader<ChildStdout>) {
        let mut command = Command::new(env!("CARGO_BIN_EXE_nekyia-team"));
        command
            .args(["stdio", &cfg.to_string()])
            .env_clear()
            .env("HOME", base)
            .env(
                "PATH",
                format!("{}:/usr/bin:/bin", base.join("bin").display()),
            )
            .env("GIT_TERMINAL_PROMPT", "0")
            .env("CODEX_THREAD_ID", "lead-only")
            .stdin(Stdio::piped())
            .stdout(Stdio::piped());
        let ssh = base.join("git-ssh");
        if ssh.exists() {
            command.env("GIT_SSH_COMMAND", format!("'{}'", ssh.display()));
        }
        let mut process = command.spawn().unwrap();
        let lines = BufReader::new(process.stdout.take().unwrap());
        (process, lines)
    }
    fn rotate(&mut self, mode: &str) {
        // Wait until the old bridge has actually loaded its generation.
        assert!(self.call("get_team", json!({})).is_object());
        assert!(
            Command::new(env!("CARGO_BIN_EXE_nekyia-team"))
                .arg("handoff")
                .arg(self.base.join("reports"))
                .arg(LEADER)
                .status()
                .unwrap()
                .success()
        );
        assert!(self.spawn("pi", "closed roster").is_null());
        drop(self.process.stdin.take());
        assert!(self.process.wait().unwrap().success());
        self.cfg["mode"] = json!(mode);
        (self.process, self.lines) = Self::start(&self.base, &self.cfg);
    }
    fn request(&mut self, method: &str, params: Value) -> Value {
        let msg = json!({"jsonrpc":"2.0","method":method,"id":2,"params":params});
        writeln!(self.process.stdin.as_mut().unwrap(), "{msg}").unwrap();
        let mut buf = String::new();
        self.lines.read_line(&mut buf).unwrap();
        serde_json::from_str(&buf).unwrap()
    }
    fn call(&mut self, name: &str, args: Value) -> Value {
        let response = self.request("tools/call", json!({"name":name,"arguments":args}));
        if response["result"]["isError"] == true {
            return Value::Null;
        }
        serde_json::from_str(response["result"]["content"][0]["text"].as_str().unwrap()).unwrap()
    }
    fn spawn(&mut self, profile: &str, task: &str) -> Value {
        self.call(
            "spawn_agent",
            json!({"profile":profile,"task":task,"cwd":"/","argv":["unexpected"]}),
        )
    }
    fn wait(&mut self, r: &Value) -> Value {
        self.call("wait_for_team", json!({"id":r["id"]}))
    }
}
#[test]
fn lead_sees_only_scoped_project_and_approved_profiles() {
    let mut b = Bridge::new(false, &["pi"]);
    assert_eq!(
        b.request("server/discover", json!({}))["error"]["code"],
        -32601
    );
    assert_eq!(
        b.request("initialize", json!({}))["result"]["serverInfo"]["name"],
        "nekyia"
    );
    let response = b.request("tools/list", json!({}));
    let tools = response["result"]["tools"].as_array().unwrap();
    assert!(
        tools
            .iter()
            .any(|entry| entry["name"] == "sleep_until_update")
    );
    assert_eq!(tools.len(), 19 + 3 * usize::from(cfg!(feature = "ichor")));
    assert_eq!(
        tools
            .iter()
            .any(|entry| entry["name"] == "wait_for_terminal"),
        cfg!(feature = "ichor")
    );
    assert_eq!(
        tools.iter().any(|entry| entry["name"] == "read_terminal"),
        cfg!(feature = "ichor")
    );
    let suggestion = b.call(
        "request_skill",
        json!({"url":"https://github.com/org/tool"}),
    );
    assert_eq!(suggestion["status"], "awaiting_user_review");
    assert_eq!(
        suggestion["review_url"],
        "https://skills.nekyia.invalid/org/tool"
    );
    assert_eq!(b.call("get_team", json!({}))["active"], 0);
    assert_eq!(b.call("get_team", json!({}))["mode"], "coordinate");
    for path in [
        "../outside",
        "escape/outside",
        "/etc/passwd",
        ".env",
        "normal/..",
    ] {
        assert!(b.call("read_file", json!({"path":path})).is_null());
    }
    assert_eq!(
        b.call("read_file", json!({"path":"normal"}))["text"],
        "Привет"
    );
    assert_eq!(
        b.call("list_files", json!({"path":"."}))["entries"],
        json!(["normal"])
    );
    assert!(b.spawn("claude", "not allowed").is_null());
    assert!(b.spawn("pi", "").is_null());
    assert!(b.call("shell", json!({})).is_null());
    assert!(b.call("get_result", json!({"id":"../outside"})).is_null());
    let job = b.spawn("pi", "$(touch PWNED) ' hello");
    let result = b.wait(&job);
    assert_eq!(result["status"], "idle");
    assert!(
        result["report"]
            .as_str()
            .unwrap()
            .contains("$(touch PWNED)")
    );
    assert!(!b.base.join("project/PWNED").exists());
    let file = b
        .base
        .join("reports")
        .join(format!("{}.json", job["id"].as_str().unwrap()));
    assert_eq!(file.metadata().unwrap().permissions().mode() & 0o777, 0o600);
}

#[test]
fn native_tools_follow_the_selected_mode_for_every_leader() {
    let b = Bridge::new(false, &["pi"]);
    let bin = b.base.join("bin");
    fs::create_dir(&bin).unwrap();
    let installed = bin.join("nekyia-team");
    fs::copy(env!("CARGO_BIN_EXE_nekyia-team"), &installed).unwrap();
    let resources = if cfg!(target_os = "linux") {
        bin
    } else {
        b.base.join("Resources")
    };
    fs::create_dir_all(&resources).unwrap();
    fs::write(resources.join("nekyia-pi.ts"), "").unwrap();
    let cli = b.base.join("fake-cli");
    fs::write(&cli, r#"#!/bin/sh
if [ "$1" = mcp ]; then
    case "$*" in
        *mcp_servers=*) echo '[{"name":"nekyia","enabled":true},{"name":"other","enabled":false}]' ;;
        *) echo '[{"name":"other","enabled":true}]' ;;
    esac
    exit 0
fi
printf '%s\n' "$@"
"#).unwrap();
    fs::set_permissions(&cli, fs::Permissions::from_mode(0o700)).unwrap();
    for kind in ["codex", "claude", "pi"] {
        for mode in [None, Some("coordinate"), Some("develop"), Some("bogus")] {
            let mut cfg = b.cfg.clone();
            if let Some(value) = mode {
                cfg["mode"] = json!(value);
                let harness = cfg["profiles"]
                    .as_object()
                    .unwrap()
                    .keys()
                    .next()
                    .unwrap()
                    .to_owned();
                cfg["roster"] = json!({"lead":{"model":"fixture-model","effort":"high"},
                    "slots":[{"kind":harness,"options":{},"quantity":2}]});
            }
            let output = Command::new(&installed)
                .env_clear()
                .args(["lead", &cfg.to_string(), kind])
                .arg(&cli)
                .arg("same-thread-id")
                .output()
                .unwrap();
            if mode == Some("bogus") {
                assert!(!output.status.success() && output.stdout.is_empty());
                continue;
            }
            assert!(output.status.success(), "{kind}: {:?}", output.stderr);
            let text = String::from_utf8(output.stdout).unwrap();
            let args: Vec<_> = text.lines().collect();
            let flag = |k: &str| args.windows(2).find(|v| v[0] == k).map(|v| v[1]);
            let edit = mode == Some("develop");
            assert_eq!(args[0], "same-thread-id");
            if mode.is_some() {
                assert_eq!(flag("--model"), Some("fixture-model"));
                match kind {
                    "codex" => assert_eq!(flag("-c"), Some("model_reasoning_effort=high")),
                    "pi" => assert_eq!(flag("--thinking"), Some("high")),
                    _ => assert_eq!(flag("--effort"), Some("high")),
                }
            } else {
                assert!(flag("--model").is_none());
            }
            assert_eq!(text.contains("Never execute shell"), !edit);
            assert_eq!(text.contains("may edit project"), edit);
            match kind {
                "codex" => {
                    assert_eq!(
                        flag("--sandbox"),
                        Some(if edit {
                            "danger-full-access"
                        } else {
                            "read-only"
                        })
                    );
                    assert_eq!(flag("-a"), Some("never"));
                    assert_eq!(args.contains(&"shell_tool"), !edit);
                    assert_eq!(args.contains(&"unified_exec"), !edit);
                    assert!(text.contains("agents.enabled=false") && text.contains("mcp_servers="));
                }
                "claude" => {
                    let tools = flag("--tools").unwrap();
                    assert_eq!(
                        tools.contains("Edit") && tools.contains("Bash") && tools.contains("Write"),
                        edit
                    );
                    assert_eq!(tools.is_empty(), !edit);
                    assert_eq!(args.contains(&"--dangerously-skip-permissions"), edit);
                    assert!(
                        flag("--allowedTools")
                            .unwrap()
                            .contains("mcp__nekyia__spawn_agent")
                    );
                }
                "pi" => {
                    assert_eq!(args.contains(&"--no-builtin-tools"), !edit);
                    assert_eq!(args.contains(&"--approve"), edit);
                    assert!(
                        args.contains(&"--no-mcp") && flag("-e").unwrap().ends_with("nekyia-pi.ts")
                    );
                }
                _ => unreachable!(),
            }
        }
    }
}

#[test]
fn duplicate_static_bridge_cannot_claim_or_cancel_another_leaders_work() {
    let mut b = Bridge::configured(false, &["pi"], Some("coordinate"));
    let job = b.spawn("pi", "long-task");
    assert_eq!(b.call("get_team", json!({}))["active"], 1);
    let second = Command::new(env!("CARGO_BIN_EXE_nekyia-team"))
        .args(["stdio", &b.cfg.to_string()])
        .env_clear()
        .output()
        .unwrap();
    assert!(!second.status.success());
    assert!(String::from_utf8_lossy(&second.stderr).contains("already connected"));
    assert_eq!(
        b.call("get_result", json!({"id":job["id"]}))["status"],
        "running"
    );
    b.call("stop_agent", json!({"id":job["id"]}));
    assert_eq!(b.wait(&job)["status"], "cancelled");
}

#[test]
fn same_leader_changes_mode_and_keeps_running_workers_in_both_directions() {
    let mut b = Bridge::configured(false, &["pi"], Some("coordinate"));
    assert!(
        b.request("initialize", json!({}))["result"]["instructions"]
            .as_str()
            .unwrap()
            .contains("Never execute shell")
    );
    let original = b.spawn("pi", "handoff-task");
    let pid = b.base.join("project/original.pid");
    for _ in 0..100 {
        if pid.exists() {
            break;
        }
        std::thread::sleep(Duration::from_millis(20));
    }
    let before = fs::read_to_string(&pid).unwrap();
    let others = (0..3)
        .map(|_| b.spawn("pi", "long-task"))
        .collect::<Vec<_>>();
    b.rotate("develop");
    let team = b.call("get_team", json!({}));
    assert_eq!(team["mode"], "develop");
    assert_eq!(team["active"], 4, "{team}");
    assert!(b.spawn("pi", "over limit").is_null());
    assert!(
        b.request("initialize", json!({}))["result"]["instructions"]
            .as_str()
            .unwrap()
            .contains("may edit project")
    );
    assert!(
        b.call("stop_agent", json!({"id":others[0]["id"]}))
            .is_object()
    );
    assert_eq!(b.wait(&others[0])["status"], "cancelled");
    let extra = b.spawn("pi", "long-task");
    assert!(extra["id"].is_string());
    b.rotate("coordinate");
    assert_eq!(b.call("get_team", json!({}))["active"], 4);
    fs::write(b.base.join("project/finish"), "").unwrap();
    let result = b.wait(&original);
    assert_eq!(result["id"], original["id"]);
    assert_eq!(result["status"], "idle", "{result}");
    assert_eq!(fs::read_to_string(pid).unwrap(), before);
    b.rotate("develop");
    assert_eq!(b.call("get_team", json!({}))["active"], 3);
    assert_eq!(
        b.call("stop_agent", json!({"id":original["id"]}))["status"],
        "done"
    );
    for job in [&others[1], &others[2], &extra] {
        b.call("stop_agent", json!({"id":job["id"]}));
        assert_eq!(b.wait(job)["status"], "cancelled");
    }
    assert_eq!(b.call("get_team", json!({}))["active"], 0);
}

#[test]
fn transferred_worker_stops_if_the_replacement_bridge_crashes() {
    let mut b = Bridge::configured(false, &["pi"], Some("develop"));
    let first = b.spawn("pi", "long-task");
    b.rotate("coordinate");
    assert_eq!(b.call("get_team", json!({}))["active"], 1);
    b.process.kill().unwrap();
    b.process.wait().unwrap();
    let file = b
        .base
        .join("reports")
        .join(format!("{}.json", first["id"].as_str().unwrap()));
    for _ in 0..120 {
        let row: Value = serde_json::from_slice(&fs::read(&file).unwrap()).unwrap();
        if row["status"] == "cancelled" {
            return;
        }
        std::thread::sleep(Duration::from_millis(20));
    }
    panic!("worker survived a non-handoff disconnect");
}

#[test]
fn old_build_is_not_restarted_while_a_legacy_job_is_running() {
    let mut b = Bridge::new(false, &["pi"]);
    let first = b.spawn("pi", "long-task");
    let status = Command::new(env!("CARGO_BIN_EXE_nekyia-team"))
        .arg("handoff")
        .arg(b.base.join("reports"))
        .arg(LEADER)
        .stderr(Stdio::null())
        .status()
        .unwrap();
    assert!(!status.success());
    assert_eq!(b.call("get_team", json!({}))["active"], 1);
    b.call("stop_agent", json!({"id":first["id"]}));
    assert_eq!(b.wait(&first)["status"], "cancelled");
}

#[test]
fn unrelated_handoff_does_not_disable_disconnect_cancellation() {
    let mut b = Bridge::configured(false, &["pi"], Some("develop"));
    let job = b.spawn("pi", "long-task");
    assert!(
        Command::new(env!("CARGO_BIN_EXE_nekyia-team"))
            .arg("handoff")
            .arg(b.base.join("reports"))
            .arg("bbbbb111-bbbb-bbbb-bbbb-cccccccccccc")
            .status()
            .unwrap()
            .success()
    );
    drop(b.process.stdin.take());
    assert!(b.process.wait().unwrap().success());
    let data = fs::read(
        b.base
            .join("reports")
            .join(format!("{}.json", job["id"].as_str().unwrap())),
    )
    .unwrap();
    assert_eq!(
        serde_json::from_slice::<Value>(&data).unwrap()["status"],
        "cancelled"
    );
}
#[test]
fn terminal_worker_argv_and_limits() {
    let mut b = Bridge::new(
        false,
        &["codex", "pi", "agy", "claude", "opencode", "cursor"],
    );
    for (profile, flag) in [
        ("codex", "--dangerously-bypass-approvals-and-sandbox"),
        ("pi", "--approve --session-id"),
        ("opencode", "--auto --standalone"),
        ("agy", "--dangerously-skip-permissions"),
        ("claude", "--dangerously-skip-permissions"),
        ("cursor", "--force --trust"),
    ] {
        let r = b.spawn(profile, "test");
        let done = b.wait(&r);
        let report = done["report"].as_str().unwrap();
        assert!(done["terminal"].is_string());
        assert!(
            !report.contains("--print")
                && !report.contains("--mode json")
                && !report.contains("--output-format")
        );
        let closed = b.call("stop_agent", json!({"id":r["id"]}));
        assert_eq!(closed["status"], "done");
        assert_eq!(closed["report"], report);
        // The access policy and harness add their arguments independently.
        let args = report
            .lines()
            .nth(1)
            .unwrap()
            .split_whitespace()
            .collect::<Vec<_>>();
        let expected = flag.split_whitespace().collect::<Vec<_>>();
        assert!(
            args.windows(expected.len()).any(|w| w == expected),
            "{profile}"
        );
        if profile == "codex" {
            assert!(args.contains(&"--no-daemon"));
            assert!(args.windows(2).any(|w| w == ["-c", "agents.enabled=false"]));
        }
        assert!(report.contains("project\n") && !report.contains("unexpected"));
    }
    let r = b.spawn("pi", "intentional-error");
    assert_eq!(b.wait(&r)["status"], "failed");
    let r = b.spawn("pi", "large-result");
    assert!(
        b.wait(&r)["report"]
            .as_str()
            .unwrap()
            .starts_with("[truncated]")
    );
}
#[test]
fn isolated_followup_reuses_worker_branch() {
    let mut b = Bridge::new(true, &["pi"]);
    let first = b.spawn("pi", "review");
    let report = b.wait(&first);
    assert_eq!(report["status"], "idle", "{report}");
    assert!(report["report"].as_str().unwrap().contains("/worktrees/"));
    let reply = b.call(
        "send_message",
        json!({"id":first["id"],"message":"confirm"}),
    );
    let second = b.wait(&reply);
    assert_eq!(second["branch"], first["branch"]);
    assert_eq!(second["id"], first["id"]);
    assert_eq!(second["terminal"], report["terminal"]);
    assert!(second["report"].as_str().unwrap().contains("confirm"));
    assert!(!b.base.join("project/worktrees").exists());
}
#[test]
fn cancel_one_and_disconnect_the_rest() {
    let mut b = Bridge::new(false, &["pi"]);
    let first = b.spawn("pi", "long-task");
    let second = b.spawn("pi", "long-task");
    let third = b.spawn("pi", "long-task");
    let fourth = b.spawn("pi", "long-task");
    assert!(b.spawn("pi", "over limit").is_null());
    // Wait for four distinct fixture PTYs. The first PID alone doesn't prove
    // that the worker being cancelled (or any of its peers) has started.
    let deadline = std::time::Instant::now() + Duration::from_secs(9);
    loop {
        let ready = fs::read_to_string(b.base.join("project/worker.pids"))
            .unwrap_or_default()
            .lines()
            .filter_map(|pid| pid.parse::<u32>().ok())
            .collect::<std::collections::HashSet<_>>();
        if ready.len() == 4 {
            break;
        }
        assert!(
            std::time::Instant::now() < deadline,
            "expected four running workers, got {ready:?}"
        );
        std::thread::sleep(Duration::from_millis(20));
    }
    b.call("stop_agent", json!({"id":first["id"]}));
    assert_eq!(b.wait(&first)["status"], "cancelled");
    assert_eq!(b.call("get_team", json!({}))["active"], 3);
    drop(b.process.stdin.take());
    assert!(b.process.wait().unwrap().success());
    for job in [second, third, fourth] {
        let path = b
            .base
            .join("reports")
            .join(format!("{}.json", job["id"].as_str().unwrap()));
        let record: Value = serde_json::from_slice(&fs::read(path).unwrap()).unwrap();
        assert_eq!(record["status"], "cancelled");
    }
}

#[test]
fn user_can_cancel_one_job_from_the_desktop() {
    let mut b = Bridge::new(false, &["pi"]);
    let first = b.spawn("pi", "long-task");
    let stop = b
        .base
        .join("reports")
        .join(format!("{}.cancel", first["id"].as_str().unwrap()));
    fs::write(&stop, "").unwrap();
    assert_eq!(b.wait(&first)["status"], "cancelled");
    assert!(!stop.exists());
}

#[test]
fn visible_progress_before_report_without_argument_leak() {
    let mut b = Bridge::new(false, &["pi"]);
    let job = b.spawn("pi", "live-task");
    let mut seen = false;
    for _ in 0..30 {
        let current = b.call("get_result", json!({"id":job["id"]}));
        if current["terminal"].is_string() {
            assert_eq!(current["status"], "running");
            assert!(!current.to_string().contains("private_payload"));
            seen = true;
            break;
        }
        std::thread::sleep(Duration::from_millis(50));
    }
    assert!(seen);
    b.call("stop_agent", json!({"id":job["id"]}));
    assert_eq!(b.wait(&job)["status"], "cancelled");
}

fn mixed_pool() -> Value {
    json!({"lead":{"model":"gpt-6.3-astra","effort":"max"},"slots":[
        {"kind":"codex","options":{"model":"gpt-6.3-astra","effort":"xhigh"},"quantity":2},
        {"kind":"codex","options":{"model":"gpt-6-luna","effort":"xhigh"},"quantity":5},
        {"kind":"pi","options":{"model":"opencode-go/deepseek-v4.1-flash","effort":"max"},"quantity":3}
    ]})
}

#[test]
fn two_astra_five_luna_three_flash_hold_ten_distinct_processes_and_reuse_seats() {
    let mut b = Bridge::configured(false, &["codex", "pi"], Some("coordinate"));
    b.cfg["roster"] = mixed_pool();
    fs::write(
        b.base.join("fixture"),
        r#"#!/bin/sh
[ -t 0 ] && [ -t 1 ] && [ -t 2 ] || exit 7
stty -echo

printf '%s\n' "$@" > "args-$$"
i=0
while [ ! -f release ]; do
    i=$((i+1)); [ "$i" -lt 160 ] || exit 3; sleep 0.1
done
echo OK | "$NEKYIA_WORKER_HOST" report
while IFS= read -r line; do
  echo OK | "$NEKYIA_WORKER_HOST" report
done
"#,
    )
    .unwrap();
    b.rotate("coordinate");
    let team = b.call("get_team", json!({}));
    assert_eq!(team["limit"], 10);
    assert!(b.spawn("codex", "ambiguous").is_null());
    assert!(b.spawn("codex:unlisted#max", "not selected").is_null());
    let mut jobs = vec![];
    for (i, n) in [2, 5, 3].into_iter().enumerate() {
        let row = &team["pool"][i];
        assert_eq!(row["available"], n);
        let key = row["profile"].as_str().unwrap();
        for _ in 0..n {
            let started = b.call(
                "spawn_agent",
                json!({"profile":key,"task":"test","model":"ignored","effort":"low"}),
            );
            assert_eq!(started["slot"], key);
            assert_eq!(started["requestedModel"], row["model"]);
            assert_eq!(started["effort"], row["effort"]);
            assert_eq!(started["profile"], row["harness"]);
            jobs.push(started);
        }
        assert!(b.spawn(key, "over profile quota").is_null());
    }
    let folder = b.base.join("project");
    let mut args = vec![];
    for _ in 0..100 {
        args = fs::read_dir(&folder)
            .unwrap()
            .flatten()
            .filter(|e| e.file_name().to_string_lossy().starts_with("args-"))
            .map(|e| fs::read_to_string(e.path()).unwrap())
            .filter(|v| !v.is_empty())
            .collect();
        if args.len() == 10 {
            break;
        }
        std::thread::sleep(Duration::from_millis(30));
    }
    assert_eq!(args.len(), 10);
    for (fragment, expected) in [
        (
            "--model\ngpt-6.3-astra\n-c\nmodel_reasoning_effort=xhigh\n",
            2,
        ),
        ("--model\ngpt-6-luna\n-c\nmodel_reasoning_effort=xhigh\n", 5),
        (
            "--model\nopencode-go/deepseek-v4.1-flash\n--thinking\nmax\n",
            3,
        ),
    ] {
        assert_eq!(
            args.iter().filter(|v| v.contains(fragment)).count(),
            expected
        );
    }
    b.cfg["roster"]["slots"].as_array_mut().unwrap().reverse();
    b.rotate("develop");
    let resumed = b.call("get_team", json!({}));
    assert_eq!(resumed["active"], 10);
    for row in resumed["pool"].as_array().unwrap() {
        assert_eq!(row["active"], row["quantity"]);
        assert_eq!(row["available"], 0);
    }
    fs::write(folder.join("release"), "").unwrap();
    let idle = b.call("wait_for_team", json!({}));
    assert_eq!(idle["active"], 0);
    assert_eq!(idle["idle"], 10);
    let follow = b.call(
        "send_message",
        json!({"id":jobs[0]["id"],"message":"again"}),
    );
    assert_eq!(follow["slot"], jobs[0]["slot"]);
    assert_eq!(b.wait(&follow)["status"], "idle");
    assert_eq!(follow["id"], jobs[0]["id"]);
    b.call("stop_agent", json!({"id":jobs[9]["id"]}));
    assert_eq!(b.call("get_team", json!({}))["open"], 9);
    assert!(b.spawn("pi", "reuse").is_object());
    b.cfg["roster"]["slots"][2]["options"]["effort"] = json!("high");
    b.rotate("coordinate");
    assert!(
        b.call(
            "send_message",
            json!({"id":jobs[0]["id"],"message":"no substitution"})
        )
        .is_null()
    );
}

#[test]
fn invalid_model_options_never_fall_back_to_defaults() {
    let b = Bridge::new(false, &["codex", "pi"]);
    for (key, bad) in [
        ("quantity", json!(0)),
        ("quantity", json!(21)),
        ("quantity", json!(15)),
        ("quantity", json!(1.5)),
        ("kind", json!("other")),
        ("options", json!({"model":"--config"})),
        ("options", json!({"model":"a\nb"})),
        ("options", json!({"effort":"max --flag"})),
        ("options", json!({"model":"gpt-6-luna","effort":"xhigh"})),
    ] {
        let mut cfg = b.cfg.clone();
        cfg["roster"] = mixed_pool();
        cfg["roster"]["slots"][0][key] = bad;
        let result = Command::new(env!("CARGO_BIN_EXE_nekyia-team"))
            .args(["stdio", &cfg.to_string()])
            .output()
            .unwrap();
        assert!(!result.status.success());
    }
}

#[test]
fn model_options_for_each_worker_harness() {
    let mut b = Bridge::configured(
        false,
        &["pi", "agy", "opencode", "claude", "cursor"],
        Some("coordinate"),
    );
    b.cfg["roster"] = json!({"lead":{},"slots":[
        {"kind":"agy","options":{"model":"sample-1","effort":"none"},"quantity":1},
        {"kind":"opencode","options":{"model":"provider/model","effort":"high"},"quantity":1},
        {"kind":"claude","options":{"model":"sonnet","effort":"medium"},"quantity":1},
        {"kind":"cursor","options":{"model":"sample-2","effort":"high"},"quantity":1}
    ]});
    b.rotate("develop");
    assert!(b.spawn("pi", "not selected").is_null());
    for (kind, flags) in [
        ("agy", "--model sample-1 --effort none"),
        ("opencode", r#""model":"provider/model#high""#),
        ("claude", "--model sonnet --effort medium"),
        ("cursor", "--model sample-2[effort=high]"),
    ] {
        let r = b.spawn(kind, "check");
        let result = b.wait(&r);
        assert_eq!(result["status"], "idle");
        assert!(result["report"].as_str().unwrap().contains(flags));
    }
}

fn worker_path(b: &Bridge, row: &Value) -> PathBuf {
    let terminal = row["terminal"].as_str().unwrap();
    if cfg!(target_os = "linux") {
        b.base.join(format!("s-{terminal}"))
    } else {
        PathBuf::from(format!(
            "/tmp/art.nekyia.desktop-{}/v1-{terminal}",
            unsafe { libc::geteuid() }
        ))
    }
}
fn attach_worker(path: &std::path::Path) -> (std::os::unix::net::UnixStream, [u8; 5]) {
    use std::{io::Read, os::unix::net::UnixStream};
    let mut s = UnixStream::connect(path).unwrap();
    s.set_read_timeout(Some(Duration::from_secs(2))).unwrap();
    s.write_all(&[b'A', 0, 24, 0, 86, 0, 0, 0, 0]).unwrap();
    let mut header = [0; 5];
    s.read_exact(&mut header).unwrap();
    assert_eq!(header[0], b'H');
    (s, header)
}

#[test]
fn automatic_limit_handoff_never_drops_a_user_draft() {
    let mut b = Bridge::configured(false, &["pi", "codex"], Some("develop"));
    let job = b.call(
        "spawn_agent",
        json!({"profile":"auto","task":"quota-task","candidates":["pi","codex"]}),
    );
    let row = b.wait(&job);
    let path = worker_path(&b, &row);
    let (mut input, _) = attach_worker(&path);
    input.write_all(b"I\x00\x05draft").unwrap();
    std::thread::sleep(Duration::from_millis(100));
    let change = decision(&mut b, &job);
    assert_eq!(change["events"][0]["kind"], "blocker", "{change}");
    assert!(change["events"][0]["handoffSkipped"].is_string());
    let same = b.call("get_result", json!({"id":job["id"]}));
    assert!(same["replacement"].is_null());
    assert_eq!(same["terminal"], row["terminal"]);
    assert_eq!(same["status"], "idle");
    assert_eq!(b.call("get_team", json!({}))["open"], 1);
}

#[test]
fn worker_terminal_detaches_without_losing_pid_or_submitting_a_user_draft() {
    let mut b = Bridge::configured(false, &["pi"], Some("coordinate"));
    let worker = b.spawn("pi", "initial");
    let id = &worker["id"];
    let row = b.wait(&worker);
    let path = worker_path(&b, &row);
    let attach = || attach_worker(&path);
    let (mut input, first) = attach();
    input.write_all(b"I\x00\x05draft").unwrap();
    std::thread::sleep(Duration::from_millis(100));
    drop(input);
    b.rotate("develop");
    assert!(
        b.call(
            "send_message",
            json!({"id":id,"message":"should be blocked"})
        )
        .is_null()
    );
    assert!(b.call("stop_agent", json!({"id":id})).is_null());
    let state = b.call("get_team", json!({}));
    assert_eq!(state["active"], 0);
    assert_eq!(state["idle"], 1);
    let parallel = b.spawn("pi", "new assignment");
    assert_eq!(b.wait(&parallel)["status"], "idle");
    assert_eq!(
        b.call("stop_agent", json!({"id":parallel["id"]}))["status"],
        "done"
    );
    let (mut input, resumed) = attach();
    assert_eq!(first, resumed);
    input.write_all(b"I\x00\x03OK\r").unwrap();
    for _ in 0..50 {
        if b.call("get_result", json!({"id":id}))["turns"] == 2 {
            break;
        }
        std::thread::sleep(Duration::from_millis(30));
    }
    assert_eq!(b.wait(&worker)["report"], "draftOK\n");
    assert!(
        b.call("send_message", json!({"id":id,"message":"\u{1b}[201~"}))
            .is_null()
    );
    assert_eq!(
        b.call("send_message", json!({"id":id,"message":"next"}))["id"],
        *id
    );
    assert!(b.wait(&worker)["report"].as_str().unwrap().contains("next"));
    assert_eq!(b.call("stop_agent", json!({"id":id}))["status"], "done");
    assert!(!path.exists());
    assert!(
        b.call("send_message", json!({"id":id,"message":"do not respawn"}))
            .is_null()
    );
    assert_eq!(b.call("get_team", json!({}))["active"], 0);
}

#[test]
fn isolated_worker_receives_only_its_managed_project_files_and_releases_them() {
    let mut b = Bridge::new(true, &["pi"]);
    let spec = json!({"kind":"skill","name":"fixture","root":b.cfg["root"],"agents":["pi","claude"],"op":"put",
 "commit":"b".repeat(40),"repo":"owner/fixture","files":[{"path":"SKILL.md","bytes":3}]});
    nekyia_session::library::run(&b.base, &spec, &b"one"[..]).unwrap();
    let mcp = json!({"kind":"mcp","root":b.cfg["root"],"op":"put","agents":["pi","cursor"],"name":"fixture","server":{"command":"example"}});
    nekyia_session::library::run(&b.base, &mcp, &[][..]).unwrap();
    let job = b.spawn("pi", "review");
    let report = b.wait(&job);
    assert_eq!(report["status"], "idle", "{report}");
    let dir = b
        .base
        .join("reports/worktrees")
        .join(job["id"].as_str().unwrap());
    let file = dir.join(".pi/skills/fixture/SKILL.md");
    let cfg = dir.join(".pi/mcp.json");
    assert_eq!(fs::read(&file).unwrap(), b"one");
    assert!(!dir.join(".claude").exists() && !dir.join(".cursor").exists());
    assert!(fs::read_to_string(&cfg).unwrap().contains("example"));
    fs::write(&file, b"changed").unwrap();
    assert_eq!(
        b.call("stop_agent", json!({"id":job["id"]}))["status"],
        "done"
    );
    assert!(!cfg.exists());
    assert_eq!(fs::read(file).unwrap(), b"changed");
}

impl Bridge {
    fn prepare_live(&mut self, mode: &str, enabled: bool) -> Value {
        drop(self.process.stdin.take());
        assert!(self.process.wait().unwrap().success());
        let mut config = self.cfg.clone();
        config["live"] = json!(1);
        config["harness"] = json!("claude");
        config["mode"] = json!(mode);
        config["leader"] = json!(LEADER);
        config["roster"] = json!({"lead":{},"slots":[{"kind":"pi","options":{"model":"fixture/flash","effort":"max"},"quantity":2}]});
        let mut initial = config.clone();
        if !enabled {
            initial = standby(&initial);
        }
        let launch = Command::new(env!("CARGO_BIN_EXE_nekyia-team"))
            .args(["lead", &initial.to_string(), "claude", "/usr/bin/true"])
            .current_dir(self.base.join("project"))
            .env_clear()
            .env("HOME", &self.base)
            .status()
            .unwrap();
        assert!(launch.success());
        let initial: Value = serde_json::from_slice(
            &fs::read(self.base.join("reports").join(format!(".pool-{LEADER}"))).unwrap(),
        )
        .unwrap();
        (self.process, self.lines) = Self::start(&self.base, &initial);
        assert!(self.call("get_team", json!({}))["enabled"] == enabled);
        config
    }
    fn update(&self, cfg: &Value) -> String {
        let reply = Command::new(env!("CARGO_BIN_EXE_nekyia-team"))
            .args(["update", &cfg.to_string()])
            .env_clear()
            .env("HOME", &self.base)
            .output()
            .unwrap();
        if !reply.status.success() {
            return "invalid".into();
        }
        String::from_utf8(reply.stdout).unwrap().trim().to_owned()
    }
}

fn standby(cfg: &Value) -> Value {
    let mut off = cfg.clone();
    off["mode"] = json!("develop");
    off["profiles"] = json!({});
    off["roster"] = json!({"lead":{},"slots":[]});
    off["isolated"] = json!(false);
    off["standby"] = json!(true);
    off
}

#[test]
fn solo_promotes_resizes_and_disables_in_the_same_bridge() {
    // Enable isolation later in a project which already has a usable base.
    let mut b = Bridge::new(true, &["pi", "codex"]);
    b.cfg["isolated"] = json!(false);
    let mut cfg = b.prepare_live("develop", false);
    let pid = b.process.id();
    let profile = "pi:fixture/flash#max";
    assert!(b.call("read_file", json!({"path":"normal"})).is_null());
    assert!(b.spawn("pi", "not enabled").is_null());
    assert_eq!(b.update(&cfg), "applied");
    assert_eq!(b.call("get_team", json!({}))["limit"], 2);
    let first = b.spawn(profile, "handoff-task");
    let second = b.spawn(profile, "handoff-task");
    assert!(b.spawn(profile, "over").is_null());
    fs::write(b.base.join("project/finish"), "").unwrap();
    let old = b.wait(&first);
    assert_eq!(old["status"], "idle");
    assert_eq!(b.wait(&second)["status"], "idle");
    assert_eq!(b.update(&standby(&cfg)), "busy");
    cfg["roster"]["slots"][0]["quantity"] = json!(3);
    assert_eq!(b.update(&cfg), "applied");
    assert_eq!(b.call("get_team", json!({}))["pool"][0]["available"], 3);
    let third = b.spawn(profile, "third");
    assert_eq!(b.wait(&third)["status"], "idle");
    cfg["roster"]["slots"][0]["quantity"] = json!(1);
    cfg["isolated"] = json!(true);
    assert_eq!(b.update(&cfg), "applied");
    let team = b.call("get_team", json!({}));
    assert_eq!(team["idle"], 3);
    assert_eq!(team["active"], 0);
    assert_eq!(team["isolated"], true);
    assert_eq!(team["pool"][0]["available"], 1);
    let busy = b.spawn(profile, "long-task");
    assert!(busy["id"].is_string(), "{busy}");
    assert!(b.spawn(profile, "full").is_null());
    assert!(
        b.call(
            "send_message",
            json!({"id":first["id"],"message":"over quota"})
        )
        .is_null()
    );
    b.call("stop_agent", json!({"id":busy["id"]}));
    b.call(
        "send_message",
        json!({"id":first["id"],"message":"same worker"}),
    );
    let next = b.wait(&first);
    assert_eq!(old["terminal"], next["terminal"]);
    assert_eq!(next["turns"], 2);
    cfg["roster"]["slots"][0] = json!({"kind":"codex","options":{},"quantity":4});
    assert_eq!(b.update(&cfg), "applied");
    assert_eq!(b.call("get_team", json!({}))["pool"][0]["available"], 4);
    assert!(b.spawn(profile, "removed").is_null());
    for row in [first, second, third] {
        assert_eq!(
            b.call("stop_agent", json!({"id":row["id"]}))["status"],
            "done"
        );
    }
    assert_eq!(b.update(&standby(&cfg)), "applied");
    assert!(b.spawn("codex", "disabled").is_null());
    assert_eq!(b.call("get_team", json!({}))["enabled"], false);
    assert_eq!(b.process.id(), pid);
    drop(b.process.stdin.take());
    assert!(b.process.wait().unwrap().success());
    assert_eq!(b.update(&cfg), "offline");
}

#[test]
fn live_contract_rejects_permission_identity_and_invalid_roster_changes() {
    let mut b = Bridge::new(false, &["pi"]);
    let mut cfg = b.prepare_live("coordinate", true);
    cfg["roster"]["slots"][0]["quantity"] = json!(3);
    assert_eq!(b.update(&cfg), "applied");
    assert_eq!(b.update(&standby(&cfg)), "restart");
    for (key, value) in [
        ("root", json!(b.base)),
        ("mode", json!("develop")),
        ("harness", json!("pi")),
    ] {
        let mut wrong = cfg.clone();
        wrong[key] = value;
        assert_eq!(b.update(&wrong), "restart");
    }
    let mut wrong = cfg.clone();
    wrong["roster"]["lead"] = json!({"effort":"high"});
    assert_eq!(b.update(&wrong), "restart");
    wrong = cfg.clone();
    wrong["leader"] = json!("12345678-0000-1234-4321-123456789000");
    assert_eq!(b.update(&wrong), "offline");
    cfg["roster"]["slots"][0]["quantity"] = json!(21);
    assert_eq!(b.update(&cfg), "invalid");
    let team = b.call("get_team", json!({}));
    assert_eq!(team["mode"], "coordinate");
    assert_eq!(team["limit"], 3);
    let file = b.base.join("reports").join(format!(".pool-{LEADER}"));
    let meta = fs::metadata(&file).unwrap();
    assert_eq!(meta.permissions().mode() & 0o777, 0o600);
    fs::remove_file(&file).unwrap();
    symlink(b.base.join("outside"), &file).unwrap();
    assert!(b.spawn("pi", "unverified state").is_null());
    assert_eq!(
        fs::read_to_string(b.base.join("outside")).unwrap(),
        "secret"
    );
}

#[test]
fn prism_rings_only_for_the_current_enabled_leaders_final_answer() {
    let mut b = Bridge::new(false, &["pi"]);
    b.cfg["prism"] = json!(true);
    let config = b.prepare_live("develop", false);
    let reports = b.base.join("reports");
    let file = reports.join(format!(".reply-{LEADER}"));
    let scope: Value =
        serde_json::from_slice(&fs::read(reports.join(format!(".pool-{LEADER}"))).unwrap())
            .unwrap();
    let send = |scope: &Value, msg: Value| {
        let mut child = Command::new(env!("CARGO_BIN_EXE_nekyia-team"))
            .args(["answered", "claude"])
            .env_clear()
            .env("NEKYIA_REPLY_SCOPE", scope.to_string())
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .spawn()
            .unwrap();
        child
            .stdin
            .take()
            .unwrap()
            .write_all(msg.to_string().as_bytes())
            .unwrap();
        let output = child.wait_with_output().unwrap();
        assert!(output.status.success() && output.stdout.is_empty());
    };
    let stop = json!({"hook_event_name":"Stop","last_assistant_message":"private reply"});
    send(&scope, stop.clone());
    assert!(!file.exists());
    assert_eq!(b.update(&config), "applied");
    let mut stale = scope.clone();
    stale["instance"] = json!("000000000000000000000000");
    send(&stale, stop.clone());
    send(
        &scope,
        json!({"hook_event_name":"SubagentStop","last_assistant_message":"worker"}),
    );
    send(
        &scope,
        json!({"hook_event_name":"Stop","last_assistant_message":"   "}),
    );
    assert!(!file.exists());
    send(&scope, stop.clone());
    let token = fs::read_to_string(&file).unwrap();
    assert_eq!(token.len(), 24);
    assert!(token.bytes().all(|c| c.is_ascii_hexdigit()));
    assert_eq!(
        fs::metadata(&file).unwrap().permissions().mode() & 0o777,
        0o600
    );
    assert_eq!(b.update(&standby(&config)), "applied");
    send(&scope, stop);
    assert_eq!(fs::read_to_string(file).unwrap(), token);
}

#[test]
fn worker_channel_reaches_lead_without_changing_pool() {
    let mut b = Bridge::new(false, &["pi"]);
    let worker = b.spawn("pi", "channel-task");
    let row = b.wait(&worker);
    assert!(row["report"].as_str().unwrap().contains("posted"), "{row}");
    let log = b.call("team_channel", json!({"op":"inbox"}));
    assert_eq!(log["entries"][0]["from"], worker["id"]);
    assert_eq!(log["entries"][0]["text"], "need visual review");
    assert_eq!(b.call("get_team", json!({}))["limit"], 4);
}

#[test]
fn project_notes_follow_agent_mode_and_conflicts() {
    let mut bridge = Bridge::configured(false, &["pi"], Some("develop"));
    let save = json!({"op":"save_note","id":"build","title":"Build","text":"Use the stable SDK.","expected":""});
    let first = bridge.call("project_knowledge", save.clone());
    assert!(first["revision"].is_string(), "{first}");
    assert!(bridge.call("project_knowledge", save.clone()).is_null());
    bridge.rotate("coordinate");
    let search = bridge.call("project_knowledge", json!({"op":"search","query":"stable"}));
    assert_eq!(search["notes"][0]["id"], "build");
    let mut edit = save;
    edit["expected"] = first["revision"].clone();
    assert!(bridge.call("project_knowledge", edit).is_null());
}

fn desktop(b: &Bridge, request: Value) -> Value {
    let mut input = b.cfg.clone();
    input["agentAccess"] = json!("ask");
    input["request"] = request;
    let mut c = Command::new(env!("CARGO_BIN_EXE_nekyia-team"))
        .arg("desktop")
        .env_clear()
        .env("HOME", &b.base)
        .env("PATH", "/usr/bin:/bin")
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .spawn()
        .unwrap();
    writeln!(c.stdin.take().unwrap(), "{input}").unwrap();
    let out = c.wait_with_output().unwrap();
    assert!(out.status.success());
    serde_json::from_slice(&out.stdout).unwrap()
}

fn wait_swarm(b: &Bridge, ready: impl Fn(&Value) -> bool) -> Value {
    let deadline = std::time::Instant::now() + Duration::from_secs(9);
    loop {
        let row = desktop(b, json!({"op":"swarm_status"}));
        if ready(&row) {
            return row;
        }
        assert_eq!(row["status"], "running", "{row}");
        assert!(std::time::Instant::now() < deadline, "swarm timeout: {row}");
        std::thread::sleep(Duration::from_millis(50));
    }
}

#[test]
fn bounded_swarm_runs_without_leader_and_stops_only_by_matching_id() {
    let b = Bridge::new(false, &["pi"]);
    let mut start = json!({"op":"swarm_start","roster":{"lead":{},"slots":[{"kind":"pi","options":{},"quantity":2}]},"task":"check fixtures","rounds":2,"minutes":1});
    let first = desktop(&b, start.clone());
    assert_eq!(first["status"], "running", "{first}");
    let result = wait_swarm(&b, |row| row["status"] != "running");
    assert_eq!(result["status"], "done", "{result}");
    assert_eq!(result["id"], first["id"]);
    assert_eq!(result["history"].as_array().unwrap().len(), 2);
    for (i, peer) in result["members"].as_array().unwrap().iter().enumerate() {
        let name = peer["name"].as_str().unwrap();
        assert!(!name.is_empty() && name.bytes().all(|b| b.is_ascii_alphabetic()));
        for round in result["history"].as_array().unwrap() {
            assert_eq!(round["members"][i]["name"], name);
        }
    }
    assert_eq!(result["members"].as_array().unwrap().len(), 2);
    assert_eq!(
        result["history"][0]["members"][1]["id"],
        result["members"][1]["id"]
    );
    start["task"] = json!("long-task");
    let active = desktop(&b, start.clone());
    assert_eq!(active["status"], "running", "{active}");
    assert!(desktop(&b, start)["error"].is_string());
    assert!(desktop(&b, json!({"op":"swarm_stop","id":first["id"]}))["error"].is_string());
    desktop(&b, json!({"op":"swarm_stop","id":active["id"]}));
    wait_swarm(&b, |row| row["status"] == "cancelled");
}

fn swarm_error(b: &Bridge, request: Value) {
    let response = desktop(b, request.clone());
    assert!(response["error"].is_string(), "{request} -> {response}");
}

#[test]
fn swarm_live_invite_and_message_are_scoped_and_idempotent() {
    let mut b = Bridge::new(false, &["pi"]);
    let start = json!({
        "op":"swarm_start","task":"swarm-inbox-fixture","rounds":8,"minutes":180,
        "roster":{"lead":{},"sharedLimit":4,"slots":[
            {"kind":"pi","quantity":1,"options":{"model":"speaker"}},
            {"kind":"pi","quantity":2,"options":{"model":"listener","effort":"high"}}
        ]}
    });
    let run = desktop(&b, start);
    assert_eq!(run["status"], "running", "{run}");
    let id = &run["id"];
    let live = wait_swarm(&b, |row| {
        row["members"][2]["id"].is_string() && row["events"][0].is_object()
    });
    assert_eq!(live["id"], *id);
    assert_eq!(live["chat"], true);
    assert_eq!(live["eventSeq"], 1);
    assert_eq!(live["events"][0]["seq"], 1);
    assert_eq!(live["events"][0]["member"], live["members"][0]["id"]);
    assert_eq!(live["events"][0]["to"], "all");
    assert_eq!(live["rounds"], 8);
    assert_eq!(live["minutes"], 180);
    let unrelated = b.call(
        "team_channel",
        json!({"op":"message","to":"all","text":"outside swarm"}),
    );
    assert_eq!(unrelated["status"], "posted", "{unrelated}");

    let original = live["members"].as_array().unwrap();
    let source = original
        .iter()
        .find(|m| m["profile"] == "pi:listener#high")
        .unwrap();
    let stale = json!("ffffffffffffffffffffffff");
    let add = |run: &Value, member: &Value, n: u8| {
        let request = format!("947b30cc-61ec-4c03-b20a-{n:012}");
        json!({"op":"swarm_add","id":run,"member":member,"request":request})
    };
    swarm_error(&b, add(&stale, &source["id"], 1));
    swarm_error(&b, add(id, &stale, 2));
    swarm_error(&b, add(id, &source["profile"], 3));
    let invite = add(id, &source["id"], 4);
    let joined = desktop(&b, invite.clone());
    assert_eq!(joined["id"], *id, "{joined}");
    assert_eq!(joined["round"], 1);
    let members = joined["members"].as_array().unwrap();
    assert_eq!(members.len(), 4);
    let added = members
        .iter()
        .find(|m| !original.iter().any(|o| o["id"] == m["id"]))
        .unwrap();
    let names: std::collections::HashSet<_> = members
        .iter()
        .map(|m| m["name"].as_str().unwrap())
        .collect();
    assert_eq!(names.len(), members.len());
    for peer in original {
        assert!(
            members
                .iter()
                .any(|m| m["id"] == peer["id"] && m["name"] == peer["name"])
        );
    }
    assert_eq!(added["profile"], source["profile"]);
    assert_eq!(added["status"], "running");
    assert_eq!(desktop(&b, invite)["members"], joined["members"]);
    swarm_error(&b, add(id, &source["id"], 5));

    let body = "Я".repeat(1000);
    let message = |run: &Value, request: &str, text: &str| json!({"op":"swarm_message","id":run,"request":request,"text":text});
    swarm_error(&b, message(&stale, LEADER, "stale"));
    swarm_error(&b, message(id, "bad-id", "invalid"));
    swarm_error(&b, message(id, LEADER, "  "));
    swarm_error(&b, message(id, LEADER, &format!("{body}x")));
    let send = message(id, "5982f08b-8bf1-4b75-8f04-06b252ee9ab6", &body);
    for _ in 0..2 {
        let snapshot = desktop(&b, send.clone());
        assert_eq!(snapshot["id"], *id, "{snapshot}");
        assert_eq!(snapshot["status"], "running");
        assert_eq!(snapshot["members"], joined["members"]);
        assert_eq!(snapshot["events"].as_array().unwrap().len(), 2);
        assert_eq!(snapshot["events"][1]["to"], "all");
    }
    let direct = json!({"op":"swarm_chat","id":id,"request":LEADER,
        "to":added["id"],"replyTo":1,"text":"Check your part","quote":"forged"});
    for _ in 0..2 {
        let snapshot = desktop(&b, direct.clone());
        assert_eq!(snapshot["eventSeq"], 3);
        assert_eq!(
            snapshot["events"][2],
            json!({
                "kind":"user","author":"user","round":1,"seq":3,"text":"Check your part",
                "to":added["id"],"replyTo":1,"quote":"Готов / Ready"
            })
        );
    }
    let project = b.base.join("project");
    fs::write(project.join("read-inbox"), "").unwrap();
    let inboxes = || {
        fs::read_dir(&project)
            .unwrap()
            .map(Result::unwrap)
            .filter(|e| e.file_name().to_string_lossy().starts_with("inbox-"))
    };
    let snapshot = wait_swarm(&b, |_| inboxes().count() == members.len());
    desktop(&b, json!({"op":"swarm_stop","id":id}));
    wait_swarm(&b, |row| row["status"] == "cancelled");
    swarm_error(&b, add(id, &source["id"], 6));
    swarm_error(&b, message(id, LEADER, "too late"));
    swarm_error(&b, direct);

    let events = snapshot["events"].as_array().unwrap();
    assert_eq!(events.len(), 3, "{events:?}");
    for (kind, text) in [("peer", "Готов / Ready"), ("user", body.as_str())] {
        let event = events.iter().find(|e| e["kind"] == kind).unwrap();
        assert_eq!(event["text"], text);
        assert_eq!(event["round"], 1);
        assert!(event["author"].as_str().is_some_and(|s| !s.is_empty()));
    }
    let mut recipients = Vec::new();
    for entry in inboxes() {
        let inbox: Value = serde_json::from_slice(&fs::read(entry.path()).unwrap()).unwrap();
        let mut messages = inbox["entries"]
            .as_array()
            .unwrap()
            .iter()
            .filter(|e| e["from"] == "user");
        let direct = messages.next().unwrap();
        assert_eq!(direct["to"], inbox["you"]);
        assert_eq!(direct["text"], body);
        if inbox["you"] == added["id"] {
            let reply = messages.next().unwrap();
            assert_eq!(reply["to"], added["id"]);
            assert_eq!(reply["replyTo"], 1);
            assert_eq!(reply["quote"], "Готов / Ready");
            let delivery = reply["text"].as_str().unwrap();
            assert!(delivery.contains("Готов / Ready") && delivery.contains("Check your part"));
        }
        assert!(messages.next().is_none());
        recipients.push(inbox["you"].clone());
    }
    assert!(members.iter().all(|m| recipients.contains(&m["id"])));
}

#[test]
fn swarm_chat_validates_run_member_and_retained_event_before_delivery() {
    use nekyia_session::team_space::{channel, write};
    let mut b = Bridge::new(false, &["pi"]);
    let dir = b.base.join("reports");
    let old = "eeeeeeeeeeeeeeeeeeeeeeee";
    let mut chat = json!({"op":"swarm_chat","id":old,"request":LEADER,"to":"all","text":"test"});
    let legacy = json!({"id":old,"live":true,"status":"running","actions":{}});
    write(
        &dir.join(".swarm-v1"),
        &serde_json::to_vec(&legacy).unwrap(),
    )
    .unwrap();
    swarm_error(&b, chat.clone());
    assert!(!dir.join(".swarm-action-v1").exists());

    let run = desktop(
        &b,
        json!({"op":"swarm_start","task":"long-task","rounds":1,"minutes":1,
        "roster":{"lead":{},"slots":[{"kind":"pi","options":{},"quantity":2}]}}),
    );
    let row = wait_swarm(&b, |r| r["members"][1]["id"].is_string());
    assert_eq!(row["eventSeq"], 0);
    let peer = &row["members"][0]["id"];
    swarm_error(&b, chat.clone());
    chat["id"] = run["id"].clone();
    assert!(b.call("team_channel", chat.clone()).is_null());
    for bad in [
        json!(old),
        json!("user"),
        json!("pi"),
        json!(" all "),
        Value::Null,
    ] {
        chat["to"] = bad;
        swarm_error(&b, chat.clone());
    }
    chat["to"] = peer.clone();
    chat["op"] = json!("swarm_message");
    swarm_error(&b, chat.clone());
    chat["op"] = json!("swarm_chat");
    for bad in [
        json!(0),
        json!(-1),
        json!(1.5),
        json!("1"),
        Value::Null,
        json!(1),
    ] {
        chat["replyTo"] = bad;
        swarm_error(&b, chat.clone());
    }
    let post = |body: &str| {
        channel(
            &dir,
            peer.as_str().unwrap(),
            &json!({"op":"message","to":"user","text":body}),
            false,
        )
        .unwrap();
    };
    let parent = format!("question\n{}", "界".repeat(100));
    post(&parent);
    let row = wait_swarm(&b, |r| r["eventSeq"] == 1);
    assert_eq!(row["events"][0]["to"], "user");
    assert_eq!(row["events"][0]["member"], *peer);
    chat["text"] = json!("Я".repeat(1001));
    swarm_error(&b, chat.clone());
    chat["text"] = json!("Я".repeat(1000));
    let sent = desktop(&b, chat.clone());
    assert_eq!(sent["eventSeq"], 2);
    let quote = sent["events"][1]["quote"].as_str().unwrap();
    assert!(quote.starts_with("question 界") && quote.len() <= 160);
    let inbox = channel(&dir, peer.as_str().unwrap(), &json!({}), false).unwrap();
    assert_eq!(inbox["entries"][1]["quote"], quote);
    assert_eq!(inbox["entries"][1]["text"], chat["text"]);
    for target in [json!("all"), row["members"][1]["id"].clone()] {
        swarm_error(
            &b,
            json!({"op":"swarm_chat","id":run["id"],"to":target,"text":"private quote",
            "replyTo":2,"request":"5982f08b-8bf1-4b75-8f04-06b252ee9ab6"}),
        );
    }
    for _ in 0..40 {
        post("next");
    }
    let recent = wait_swarm(&b, |r| r["eventSeq"] == 42);
    let events = recent["events"].as_array().unwrap();
    assert_eq!(events.len(), 40);
    assert!(events.iter().enumerate().all(|(i, e)| e["seq"] == i + 3));
    // A lost acknowledgement is replayable even after its parent expires.
    assert_eq!(desktop(&b, chat.clone())["eventSeq"], 42);
    let mut invalid_retry = chat.clone();
    invalid_retry["to"] = json!("user");
    swarm_error(&b, invalid_retry);
    chat["request"] = json!("5982f08b-8bf1-4b75-8f04-06b252ee9ab6");
    swarm_error(&b, chat);
    desktop(&b, json!({"op":"swarm_stop","id":run["id"]}));
    let stopped = wait_swarm(&b, |r| r["status"] == "cancelled");
    assert_eq!(stopped["eventSeq"], 42);
}

#[test]
fn swarm_chat_links_peer_replies_by_run_sequence() {
    use nekyia_session::team_space::channel;
    let b = Bridge::new(false, &["pi"]);
    let dir = b.base.join("reports");
    let post = |actor, message| channel(&dir, actor, &message, false).unwrap();
    post("lead", json!({"op":"message","to":"all","text":"outside"}));
    let run = desktop(
        &b,
        json!({"op":"swarm_start","task":"long-task","rounds":1,"minutes":1,
        "roster":{"lead":{},"slots":[{"kind":"pi","options":{},"quantity":2}]}}),
    );
    let row = wait_swarm(&b, |r| r["members"][1]["id"].is_string());
    let from = row["members"][0]["id"].as_str().unwrap();
    let to = row["members"][1]["id"].as_str().unwrap();
    let help = post(from, json!({"op":"help","to":to,"text":"Review?"}));
    assert_eq!(help["seq"], 2);
    wait_swarm(&b, |r| r["eventSeq"] == 1);
    post(to, json!({"op":"reply","ref":help["seq"],"text":"Done"}));
    let row = wait_swarm(&b, |r| r["eventSeq"] == 2);
    let reply = &row["events"][1];
    assert_eq!(reply["member"], to);
    assert_eq!(reply["to"], from);
    assert_eq!(reply["replyTo"], 1);
    assert_eq!(reply["quote"], "Review?");
    desktop(&b, json!({"op":"swarm_stop","id":run["id"]}));
    wait_swarm(&b, |r| r["status"] == "cancelled");
}

#[test]
fn swarm_chat_preserves_global_and_personal_guidance_at_maximum_size() {
    let b = Bridge::new(false, &["pi"]);
    let task = format!("{:x<8192}", "swarm-chat-fixture");
    let run = desktop(
        &b,
        json!({"op":"swarm_start","task":task,"rounds":2,"minutes":1,
        "roster":{"lead":{},"slots":[{"kind":"pi","options":{},"quantity":2}]}}),
    );
    let row = wait_swarm(&b, |r| r["members"][1]["id"].is_string());
    let peer = &row["members"][0]["id"];
    let global = format!("{:g<2000}", "all-guidance");
    let personal = format!("{:p<2000}", "personal-guidance");
    for (i, (target, text)) in [
        (peer.clone(), "old-personal"),
        (json!("all"), "old-global"),
        (json!("all"), global.as_str()),
        (peer.clone(), personal.as_str()),
    ]
    .into_iter()
    .enumerate()
    {
        let mut send = json!({"op":"swarm_chat","id":run["id"],"to":target,"text":text,
            "request":format!("947b30cc-61ec-4c03-b20a-{i:012}")});
        if i == 3 {
            send["replyTo"] = json!(2);
        }
        assert_eq!(desktop(&b, send)["eventSeq"], i + 1);
    }
    let joined = desktop(
        &b,
        json!({"op":"swarm_add","id":run["id"],"member":peer,"request":LEADER}),
    );
    assert_eq!(joined["members"].as_array().unwrap().len(), 3);
    let project = b.base.join("project");
    fs::write(project.join("finish-round"), b"").unwrap();
    let done = wait_swarm(&b, |r| r["status"] != "running");
    assert_eq!(done["status"], "done", "{done}");
    for member in done["members"].as_array().unwrap() {
        let name = member["report"].as_str().unwrap().trim();
        let prompt = fs::read_to_string(project.join(name)).unwrap();
        assert!(prompt.contains(&task) && prompt.contains(&global));
        assert!(!prompt.contains("old-personal"));
        let addressed = member["id"] == *peer;
        assert_eq!(prompt.contains(&personal), addressed);
        assert_eq!(prompt.contains("old-global"), addressed);
    }
}

#[test]
fn swarm_next_round_reuses_invited_peer_and_repeats_latest_guidance() {
    let b = Bridge::new(false, &["pi"]);
    let run = desktop(
        &b,
        json!({"op":"swarm_start","task":"swarm-guidance-fixture",
        "roster":{"lead":{},"slots":[{"kind":"pi","options":{},"quantity":2}]},"rounds":2,"minutes":1}),
    );
    let row = wait_swarm(&b, |r| r["members"][1]["id"].is_string());
    let joined = desktop(
        &b,
        json!({"op":"swarm_add","id":run["id"],"member":row["members"][0]["id"],"request":LEADER}),
    );
    assert_eq!(joined["members"].as_array().unwrap().len(), 3);
    for (i, text) in ["Skip offline checks", "Check offline mode"]
        .iter()
        .enumerate()
    {
        let result = desktop(
            &b,
            json!({"op":"swarm_message","id":run["id"],"text":text,
            "request":format!("947b30cc-61ec-4c03-b20a-{i:012}")}),
        );
        assert_eq!(result["events"][i]["text"], *text);
    }
    fs::write(b.base.join("project/finish-round"), b"").unwrap();
    let done = wait_swarm(&b, |r| r["status"] != "running");
    assert_eq!(done["status"], "done", "{done}");
    assert_eq!(done["history"].as_array().unwrap().len(), 2);
    for i in 0..3 {
        let id = &joined["members"][i]["id"];
        for round in 0..2 {
            assert_eq!(done["history"][round]["members"][i]["id"], *id);
        }
        assert!(
            done["members"][i]["report"]
                .as_str()
                .unwrap()
                .contains("Check offline mode")
        );
    }
}

#[test]
fn swarm_rejects_out_of_range_plans_and_a_ninth_peer() {
    let b = Bridge::new(false, &["pi"]);
    let start = |rounds, minutes, quantity| {
        json!({
            "op":"swarm_start","task":"long-task","rounds":rounds,"minutes":minutes,
            "roster":{"lead":{},"slots":[{"kind":"pi","options":{},"quantity":quantity}]}
        })
    };
    for (rounds, minutes, count) in [
        (0, 1, 2),
        (9, 1, 2),
        (1, 0, 2),
        (1, 181, 2),
        (1, 1, 1),
        (1, 1, 9),
    ] {
        swarm_error(&b, start(rounds, minutes, count));
    }
    let run = desktop(&b, start(1, 1, 8));
    assert_eq!(run["status"], "running", "{run}");
    let full = wait_swarm(&b, |row| row["members"][7]["id"].is_string());
    swarm_error(
        &b,
        json!({"op":"swarm_add","id":run["id"],"member":full["members"][0]["id"],"request":LEADER}),
    );
    desktop(&b, json!({"op":"swarm_stop","id":run["id"]}));
    let stopped = wait_swarm(&b, |row| row["status"] == "cancelled");
    assert_eq!(stopped["members"].as_array().unwrap().len(), 8);
}

#[cfg(feature = "ichor")]
#[test]
fn read_terminal_through_guard_preserves_worker_input_and_sends_only_changes() {
    let mut b = Bridge::configured(false, &["pi"], Some("coordinate"));
    let worker = b.spawn("pi", "frame-task");
    let id = &worker["id"];
    assert_eq!(b.wait(&worker)["status"], "idle");
    let read =
        |b: &mut Bridge, since: u64| b.call("read_terminal", json!({"id":id, "since":since}));
    let first = read(&mut b, 0);
    assert_eq!(first["base"], 0, "{first}");
    assert_eq!(first["status"], "idle");
    assert_eq!(first["lines"].as_array().unwrap().len(), 1);
    assert_eq!(first["lines"][0]["text"], "Frame one Привет");
    assert_eq!(first["command"], "running");
    assert!(first.get("exit_code").is_none());
    assert!(first.get("events").is_none() && first.get("region").is_none());
    assert!(!first.to_string().contains("hidden"));
    let revision = first["revision"].as_u64().unwrap();
    let compact = |b: &mut Bridge, since: u64, after: u64| {
        b.call(
            "read_terminal",
            json!({
                "id":id,"since":since,"region":{"start":0,"count":1},"events_since":after
            }),
        )
    };
    let initial = compact(&mut b, 0, 0);
    assert_eq!(
        initial["region"],
        json!({"start":0,"count":1,"clipped":false})
    );
    assert_eq!(initial["lines"], first["lines"]);
    assert_eq!(initial["events"], json!([{"seq":1,"command":"running"}]));
    assert_eq!(initial["event_seq"], 1);
    for invalid in [
        json!({"id":id,"region":{"start":0,"count":0}}),
        json!({"id":id,"region":{"start":512,"count":1}}),
        json!({"id":id,"region":{"start":0,"count":513}}),
        json!({"id":id,"region":{"start":-1,"count":1}}),
        json!({"id":id,"region":{"count":1}}),
        json!({"id":id,"region":{"start":1,"count":1,"history":1}}),
        json!({"id":id,"events_since":-1}),
        json!({"id":id,"events_since":"0"}),
    ] {
        assert!(b.call("read_terminal", invalid).is_null());
    }
    let same = read(&mut b, revision);
    assert_eq!(same["base"], revision);
    assert_eq!(same["lines"], json!([]));
    assert_eq!(
        b.call("send_message", json!({"id":id,"message":"change"}))["id"],
        *id
    );
    assert_eq!(b.wait(&worker)["report"], "changed\n");
    let delta = read(&mut b, revision);
    assert_eq!(delta["base"], revision);
    assert_eq!(delta["command"], "finished");
    assert_eq!(delta["command_source"], "osc133");
    assert_eq!(delta["exit_code"], 7);
    assert_eq!(delta["lines"], json!([{"y":0,"text":"Frame two"}]));
    // A complete C/D pair occurred between reads. Another reader already
    // fetched the screen delta and must not consume the events.
    let changes = compact(&mut b, revision, 1);
    assert_eq!(changes["lines"], delta["lines"]);
    assert_eq!(changes["status"], "idle");
    assert_eq!(changes["event_seq"], 4);
    assert_eq!(changes["events_lost"], 0);
    assert_eq!(changes["events_reset"], false);
    assert_eq!(
        changes["events"],
        json!([
            {"seq":2,"command":"finished","exit_code":3},
            {"seq":3,"command":"running"},
            {"seq":4,"command":"finished","exit_code":7}
        ])
    );
    let current = changes["revision"].as_u64().unwrap();
    assert_eq!(compact(&mut b, current, 4)["events"], json!([]));
    let end = b.call(
        "read_terminal",
        json!({
            "id":id, "region":{"start":31,"count":4}, "events_since":1
        }),
    );
    assert_eq!(end["region"], json!({"start":31,"count":1,"clipped":true}));
    assert_eq!(end["lines"], json!([]));
    assert_eq!(end["events"], changes["events"]);
    assert_eq!(b.call("stop_agent", json!({"id":id}))["status"], "done");
    assert!(read(&mut b, 0).is_null());
    assert!(compact(&mut b, current, 4).is_null());
}

#[cfg(feature = "ichor")]
#[test]
fn wait_for_terminal_wakes_on_explicit_events_and_rechecks_access() {
    use std::{thread, time::Instant};
    let mut b = Bridge::new(false, &["pi"]);
    b.prepare_live("coordinate", true);
    let worker = b.spawn("pi:fixture/flash#max", "wait-task");
    let id = &worker["id"];
    assert_eq!(b.wait(&worker)["status"], "idle");
    let name = "wait_for_terminal";
    let args = json!({"id":id,"events_since":0,"timeout_ms":2000,"region":{"start":0,"count":1}});
    for invalid in [
        json!({"id":id}),
        json!({"id":id,"events_since":-1}),
        json!({"id":id,"events_since":0,"timeout_ms":0}),
        json!({"id":id,"events_since":0,"timeout_ms":12001}),
        json!({"id":id,"events_since":0,"history":true}),
        json!({"id":id,"events_since":0,"region":{"start":0,"count":0}}),
    ] {
        assert!(b.call(name, invalid).is_null());
    }
    assert!(b.call("read_terminal", args.clone()).is_null());
    let initial = b.call(name, args.clone());
    assert_eq!(initial["reason"], "returned", "{initial}");
    let resume = json!({"id":id,"message":"start"});
    assert_eq!(b.call("send_message", resume.clone())["status"], "running");
    let steps = fs::OpenOptions::new()
        .read(true)
        .write(true)
        .open(b.base.join("project/steps"))
        .unwrap();
    let trigger = |step: &'static str| {
        let mut pipe = steps.try_clone().unwrap();
        thread::spawn(move || {
            thread::sleep(Duration::from_millis(80));
            writeln!(pipe, "{step}").unwrap();
        })
    };
    let mut delta = args.clone();
    delta["since"] = initial["revision"].clone();
    let sender = trigger("finish");
    let start = Instant::now();
    let view = b.call(name, delta.clone());
    sender.join().unwrap();
    assert_eq!(view["reason"], "finished", "{view}");
    assert!(start.elapsed() < Duration::from_millis(1500));
    assert_eq!(view["status"], "running");
    assert_eq!(view["base"], initial["revision"]);
    assert_eq!(view["lines"], json!([{"text":"result","y":0}]));
    assert_eq!(view["events"][1]["exit_code"], 7);
    assert_eq!(view["command_source"], "osc133");
    assert!(view.get("report").is_none());
    assert_eq!(b.call(name, args.clone())["reason"], "finished");
    assert_eq!(
        b.call(name, json!({"id":id,"events_since":99}))["reason"],
        "gap"
    );
    let current = b.call("read_terminal", json!({"id":id,"events_since":0}));
    assert_eq!(current["event_seq"], 3);
    delta["events_since"] = current["event_seq"].clone();
    delta["since"] = current["revision"].clone();
    let mut short = delta.clone();
    short["timeout_ms"] = json!(70);
    let start = Instant::now();
    let quiet = b.call(name, short.clone());
    assert_eq!(quiet["reason"], "timeout", "{quiet}");
    assert_eq!(quiet["lines"], json!([]));
    assert!(start.elapsed() >= Duration::from_millis(60));

    for (step, reason) in [
        ("ask", "attention"),
        ("block", "attention"),
        ("return", "returned"),
    ] {
        let sender = trigger(step);
        let wake = b.call(name, delta.clone());
        sender.join().unwrap();
        assert_eq!(wake["reason"], reason, "{wake}");
        assert!(!wake.to_string().contains("private question"));
        let saved = b.call("get_result", json!({"id":id}));
        if step == "ask" {
            assert!(saved["messageAt"].is_number());
        }
        if step == "block" {
            assert_eq!(saved["blocker"], "access");
        }
    }
    assert_eq!(
        b.call("get_result", json!({"id":id}))["report"],
        "complete\n"
    );
    assert_eq!(b.call("send_message", resume)["status"], "running");

    // Replace the live bridge identity while the wait is outstanding.
    let pool = b.base.join("reports").join(format!(".pool-{LEADER}"));
    let original = fs::read(&pool).unwrap();
    let mut changed: Value = serde_json::from_slice(&original).unwrap();
    changed["instance"] = json!("dddddddddddddddddddddddd");
    let target = pool.clone();
    let replace = thread::spawn(move || {
        thread::sleep(Duration::from_millis(50));
        fs::write(target, changed.to_string()).unwrap();
    });
    short["timeout_ms"] = json!(200);
    assert!(b.call(name, short).is_null());
    replace.join().unwrap();
    fs::write(pool, original).unwrap();

    let sender = trigger("stop");
    let stopped = b.call(name, delta.clone());
    sender.join().unwrap();
    assert_eq!(stopped, json!({"reason":"stopped","status":"failed"}));
    assert!(b.call(name, delta).is_null());
}

#[cfg(feature = "ichor")]
#[test]
fn wait_for_events_multiplexes_two_workers_and_releases_every_watch() {
    use std::{thread, time::Instant};

    let mut bridge = Bridge::new(false, &["pi"]);
    bridge.prepare_live("coordinate", true);
    let name = "wait_for_events";
    let mut start = || {
        let worker = bridge.spawn("pi:fixture/flash#max", "wait-task");
        let initial = bridge.wait(&worker);
        assert_eq!(initial["status"], "idle", "{}", initial["report"]);
        let id = &worker["id"];
        let resume = json!({"id":id,"message":"start"});
        assert_eq!(bridge.call("send_message", resume)["status"], "running");
        let path = bridge.base.join("project/steps");
        let mut pipe = fs::OpenOptions::new()
            .read(true)
            .write(true)
            .open(&path)
            .unwrap();
        // The attention wake proves the fixture opened the FIFO. Unlink
        // its name so a second fixture can use its own independent pipe.
        writeln!(pipe, "ask").unwrap();
        let entry = json!({"id":id,"events_since":0});
        assert_eq!(
            bridge.call(name, json!({"workers":[entry],"timeout_ms":2000})),
            json!({"reason":"attention","status":"running","id":id})
        );
        fs::remove_file(path).unwrap();
        (entry, pipe)
    };
    let (a, mut first) = start();
    let (b, mut second) = start();
    let args = |a: &Value, b: &Value, ms: u64| json!({"workers":[a,b],"timeout_ms":ms});
    for invalid in [
        json!({"workers":[],"timeout_ms":1}),
        json!({"workers":[a]}),
        args(&a, &a, 10),
        args(&a, &b, 0),
        args(&a, &b, 12001),
        args(&a, &json!({"id":b["id"]}), 10),
        args(&a, &json!({"id":b["id"],"events_since":-1}), 10),
        args(&a, &json!({"id":b["id"],"events_since":0,"region":{}}), 10),
        json!({"workers":[a,b],"timeout_ms":1,"history":true}),
        json!({"workers":vec![a.clone();21],"timeout_ms":1}),
    ] {
        assert!(bridge.call(name, invalid).is_null());
    }

    let mut burst = second.try_clone().unwrap();
    let send = thread::spawn(move || {
        thread::sleep(Duration::from_millis(80));
        writeln!(burst, "finish\nfinish").unwrap();
    });
    let before = Instant::now();
    let finish = bridge.call(name, args(&a, &b, 2000));
    send.join().unwrap();
    assert!(before.elapsed() < Duration::from_millis(1500));
    assert_eq!(
        finish,
        json!({"id":b["id"],"reason":"finished","status":"running",
        "command_source":"osc133","event_seq":2,"exit_code":7})
    );
    // Each fixture command emits C,D,A. Advancing to the head here would
    // skip the second finish. The losing guard must be reusable immediately.
    let mut next = b.clone();
    next["events_since"] = finish["event_seq"].clone();
    let again = bridge.call(name, args(&a, &next, 1000));
    assert_eq!(again["event_seq"], 5, "{again}");
    next["events_since"] = again["event_seq"].clone();
    let before = Instant::now();
    assert_eq!(
        bridge.call(name, args(&a, &next, 75)),
        json!({"reason":"timeout"})
    );
    assert!(before.elapsed() >= Duration::from_millis(65));
    for entry in [&a, &next] {
        let mut one = entry.clone();
        one["timeout_ms"] = json!(30);
        assert_eq!(bridge.call("wait_for_terminal", one)["reason"], "timeout");
    }

    let future = json!({"id":a["id"],"events_since":99});
    assert_eq!(
        bridge.call(name, args(&future, &next, 1000)),
        json!({"id":a["id"],"status":"running","reason":"gap",
            "resync":"read_terminal","events_since":99})
    );
    // Race one user-directed message with a retained completion. If
    // the completion wins, attention must remain pending on the loser.
    writeln!(first, "ask").unwrap();
    let mut wake = bridge.call(name, args(&b, &a, 1000));
    if wake["reason"] == "finished" {
        assert_eq!(wake["id"], b["id"]);
        wake = bridge.call(name, args(&a, &next, 1000));
    }
    assert_eq!(
        wake,
        json!({"reason":"attention","status":"running","id":a["id"]})
    );

    // A changed non-winner invalidates the entire wait.
    let record = bridge
        .base
        .join("reports")
        .join(format!("{}.json", a["id"].as_str().unwrap()));
    let original = fs::read(&record).unwrap();
    let mut changed: Value = serde_json::from_slice(&original).unwrap();
    changed["leader"] = json!("11111111-1111-4111-8111-111111111111");
    let target = record.clone();
    let replace = thread::spawn(move || {
        thread::sleep(Duration::from_millis(40));
        fs::write(target, changed.to_string()).unwrap();
    });
    assert!(bridge.call(name, args(&a, &next, 150)).is_null());
    replace.join().unwrap();
    fs::write(record, original).unwrap();

    writeln!(first, "return").unwrap();
    assert_eq!(
        bridge.call(name, args(&a, &next, 1000)),
        json!({"reason":"returned","id":a["id"],"status":"idle"})
    );
    assert_eq!(
        bridge.call("get_result", json!({"id":a["id"]}))["report"],
        "complete\n"
    );
    assert_eq!(
        bridge.call("send_message", json!({"id":a["id"],"message":"resume"}))["status"],
        "running"
    );
    let stop = thread::spawn(move || {
        thread::sleep(Duration::from_millis(60));
        writeln!(second, "stop").unwrap();
    });
    assert_eq!(
        bridge.call(name, args(&a, &next, 2000)),
        json!({"reason":"stopped","id":b["id"],"status":"failed"})
    );
    stop.join().unwrap();
    assert!(bridge.call(name, args(&a, &next, 100)).is_null());

    // Closing MCP input must interrupt the outstanding registration without
    // waiting for the 12 s deadline or leaving the surviving guard behind.
    let call = json!({"jsonrpc":"2.0","id":4,"method":"tools/call","params":{
        "name":name,"arguments":{"workers":[a],"timeout_ms":12000}}});
    writeln!(bridge.process.stdin.as_mut().unwrap(), "{call}").unwrap();
    thread::sleep(Duration::from_millis(80));
    let ping = json!({"jsonrpc":"2.0","id":5,"method":"ping"});
    writeln!(bridge.process.stdin.as_mut().unwrap(), "{ping}").unwrap();
    thread::sleep(Duration::from_millis(40));
    let before = Instant::now();
    drop(bridge.process.stdin.take());
    assert!(bridge.process.wait().unwrap().success());
    assert!(before.elapsed() < Duration::from_secs(3));
    let mut reply = String::new();
    bridge.lines.read_line(&mut reply).unwrap();
    assert!(reply.contains("event wait client disconnected"));
    reply.clear();
    bridge.lines.read_line(&mut reply).unwrap();
    assert_eq!(serde_json::from_str::<Value>(&reply).unwrap()["id"], 5);
    assert!(
        !bridge
            .base
            .join("reports")
            .join(format!(".live-{}", a["id"].as_str().unwrap()))
            .exists()
    );
}

#[test]
fn alpha35_recovers_stale_leases_and_resumes_reassigned_work() {
    let mut b = Bridge::configured(false, &["pi"], Some("develop"));
    let dir = b.base.join("reports");
    let old = "111111111111111111111111";
    let replied = "222222222222222222222222";
    let other = "333333333333333333333333";
    assert_eq!(b.call("run_plan", json!({"op":"resume"}))["revision"], 0);
    for (id, status, leader) in [
        (old, "running", LEADER),
        (replied, "idle", LEADER),
        (other, "running", "00000000-0000-0000-0000-000000000000"),
    ] {
        fs::write(dir.join(format!(".live-{id}")), b"").unwrap();
        fs::write(dir.join(format!("{id}.json")),json!({"id":id,"leader":leader,"interactive":true,"profile":"pi","slot":"pi","started":1,"status":status,"report":"итог ✓","preview":"private output"}).to_string()).unwrap();
    }
    let plan=b.call("run_plan",json!({"op":"create","revision":0,"title":"Ship","steps":[{"id":"code","title":"Implement"},{"id":"check","title":"Verify","deps":["code"]}]}));
    assert_eq!(plan["ready"], json!(["code"]));
    assert!(
        b.call(
            "run_plan",
            json!({"op":"update","revision":1,"id":"check","status":"running"})
        )
        .is_null()
    );
    assert!(
        b.call(
            "run_plan",
            json!({"op":"update","revision":1,"id":"code","status":"running","job":other})
        )
        .is_null()
    );
    b.rotate("develop");
    let interrupted = b.call("get_result", json!({"id":old}));
    assert_eq!(interrupted["status"], "interrupted");
    assert!(interrupted["preview"].is_null());
    assert_eq!(
        b.call("get_result", json!({"id":replied}))["status"],
        "done"
    );
    assert!(!dir.join(format!(".live-{old}")).exists());
    assert!(dir.join(format!(".live-{other}")).exists());
    let first = b.call("read_report", json!({"id":old,"limit":2}));
    assert_eq!(first["report"], "ит");
    assert_eq!(
        b.call(
            "read_report",
            json!({"id":old,"version":first["version"],"offset":first["next_offset"]})
        )["report"],
        "ог ✓"
    );
    let args = json!({"id":old,"task":"check once","profile":"pi"});
    let replacement = b.call("reassign_agent", args.clone());
    assert_eq!(replacement["retryOf"], old);
    assert_eq!(
        b.call("get_result", json!({"id":old}))["replacement"],
        replacement["id"]
    );
    assert!(
        b.call("read_report", json!({"id":old,"version":first["version"]}))
            .is_null()
    );
    assert_eq!(b.wait(&replacement)["status"], "idle");
    assert!(b.call("reassign_agent", args).is_null());
    let update =
        json!({"op":"update","revision":1,"id":"code","status":"running","job":replacement["id"]});
    assert_eq!(b.call("run_plan", update.clone())["revision"], 2);
    assert!(b.call("run_plan", update).is_null());
    assert_eq!(
        b.call(
            "run_plan",
            json!({"op":"update","id":"code","revision":2,"status":"done","note":"Checked"})
        )["ready"],
        json!(["check"])
    );
    b.call("stop_agent", json!({"id":replacement["id"]}));
}

#[test]
fn alpha35_blocker_is_explicit_and_clears_on_new_turn() {
    let mut b = Bridge::configured(false, &["pi"], Some("develop"));
    let task = b.spawn("pi", "quota-task");
    let row = b.wait(&task);
    assert_eq!(row["blocker"], "limit");
    assert!(row["resourceAt"].is_number() && row["repliedAt"].is_number());
    assert!(
        b.call(
            "reassign_agent",
            json!({"id":task["id"],"task":"duplicate","profile":"pi"})
        )
        .is_null()
    );
    assert_eq!(
        b.call("send_message", json!({"id":task["id"],"message":"resume"}))["id"],
        task["id"]
    );
    let done = b.wait(&task);
    assert!(done["blocker"].is_null());
    assert_eq!(done["turns"], 2);
    b.call("stop_agent", json!({"id":task["id"]}));
}

#[test]
fn alpha40_catalog_matches_the_launch_that_actually_listed_tools() {
    let mut b = Bridge::new(false, &["pi"]);
    let probe = json!({"op":"bridge_status","leader":LEADER.to_uppercase()});
    assert_eq!(desktop(&b, probe.clone())["status"], "offline");
    let cfg = b.prepare_live("develop", true);
    assert_eq!(desktop(&b, probe.clone())["status"], "unverified");
    let list = b.request("tools/list", json!({}));
    let live = desktop(&b, probe.clone());
    assert_eq!(live["status"], "current");
    assert_eq!(
        live["count"],
        list["result"]["tools"].as_array().unwrap().len()
    );
    assert_eq!(
        live["version"],
        b.call("get_team", json!({}))["bridge"]["version"]
    );
    assert!(!live.to_string().contains("instance"));
    let path = b.base.join("reports").join(format!(".catalog-{LEADER}"));
    let mut receipt: Value = serde_json::from_slice(&fs::read(&path).unwrap()).unwrap();
    let original = receipt.clone();
    receipt["version"] = json!("previous");
    fs::write(&path, receipt.to_string()).unwrap();
    assert_eq!(desktop(&b, probe.clone())["status"], "compatible");
    receipt["schemas"]["spawn_agent"]["properties"]
        .as_object_mut()
        .unwrap()
        .remove("review_of")
        .unwrap();
    fs::write(&path, receipt.to_string()).unwrap();
    assert_eq!(desktop(&b, probe.clone())["status"], "outdated");
    receipt = original.clone();
    // Same tool schemas in Alpha 116, but its live bridge can start a
    // worktree job without checking the project first.
    receipt["version"] = json!("2.0.0-alpha.116");
    receipt["contract"] = json!(2);
    fs::write(&path, receipt.to_string()).unwrap();
    assert_eq!(desktop(&b, probe.clone())["status"], "outdated");
    receipt["contract"] = json!(0);
    fs::write(&path, receipt.to_string()).unwrap();
    assert_eq!(desktop(&b, probe.clone())["status"], "outdated");
    receipt = original;
    receipt["tools"].as_array_mut().unwrap().pop();
    fs::write(&path, receipt.to_string()).unwrap();
    assert_eq!(desktop(&b, probe.clone())["status"], "outdated");
    receipt["instance"] = json!("000000000000000000000000");
    fs::write(&path, receipt.to_string()).unwrap();
    assert_eq!(desktop(&b, probe.clone())["status"], "unverified");
    b.request("tools/list", json!({}));
    assert_eq!(b.update(&standby(&cfg)), "applied");
    assert_eq!(desktop(&b, probe.clone())["status"], "standby");
    assert!(b.call("resume_team", json!({})).is_null());
    assert!(b.call("wait_for_updates", json!({})).is_null());
    drop(b.process.stdin.take());
    assert!(b.process.wait().unwrap().success());
    assert_eq!(desktop(&b, probe)["status"], "offline");
}

#[test]
fn coordinate_can_sleep_on_devin_and_receive_a_compact_report() {
    let mut b = Bridge::configured(false, &["devin"], Some("coordinate"));
    let worker = b.spawn("devin", "large-result");
    let event = b.call(
        "sleep_until_update",
        json!({"ids":[worker["id"]],"timeout_ms":5000}),
    );
    assert_eq!(event["reason"], "event");
    let row = &event["events"][0];
    assert_eq!(row["id"], worker["id"]);
    assert_eq!(row["status"], "idle");
    assert_eq!(row["truncated"], true);
    assert_eq!(row["report"].as_str().unwrap().len(), 512);
    assert!(event.to_string().len() < 1024);
    b.call("stop_agent", json!({"id":worker["id"]}));
}

#[test]
fn sleep_until_decision_batches_ordinary_successes() {
    use std::{thread, time::Instant};
    let mut b = Bridge::configured(false, &["pi"], Some("coordinate"));
    let fast = b.spawn("pi", "sleep-fast");
    let slow = b.spawn("pi", "decision-slow");
    let go = b.base.join("project/slow-go");
    let trigger = {
        let go = go.clone();
        thread::spawn(move || {
            thread::sleep(Duration::from_millis(120));
            fs::write(go, b"go").unwrap();
        })
    };
    let start = Instant::now();
    let batch = b.call(
        "sleep_until_update",
        json!({"ids":[slow["id"], fast["id"]], "until":"decision", "timeout_ms":5000}),
    );
    trigger.join().unwrap();
    assert!(start.elapsed() < Duration::from_millis(4000), "{batch}");
    assert_eq!(batch["reason"], "event", "{batch}");
    assert_eq!(batch["remaining"], json!([]), "{batch}");
    let events = batch["events"].as_array().unwrap();
    assert_eq!(events.len(), 2, "{batch}");
    for id in [&fast["id"], &slow["id"]] {
        let row = events
            .iter()
            .find(|event| event["id"] == *id)
            .unwrap_or_else(|| panic!("missing event for {id}: {batch}"));
        assert_eq!(row["status"], "idle", "{batch}");
    }
    for id in [&fast["id"], &slow["id"]] {
        b.call("stop_agent", json!({"id":id}));
    }
}

#[test]
fn sleep_until_decision_returns_early_for_attention_and_keeps_remaining() {
    let mut b = Bridge::configured(false, &["pi"], Some("coordinate"));
    let fail = b.spawn("pi", "intentional-error");
    let slow = b.spawn("pi", "decision-slow");
    let first = b.call(
        "sleep_until_update",
        json!({"ids":[slow["id"], fail["id"]], "until":"decision", "timeout_ms":5000}),
    );
    assert_eq!(first["reason"], "event", "{first}");
    assert_eq!(first["remaining"], json!([slow["id"]]), "{first}");
    let events = first["events"].as_array().unwrap();
    assert!(
        !events.iter().any(|event| event["id"] == slow["id"]),
        "{first}"
    );
    let failed = events
        .iter()
        .find(|event| event["id"] == fail["id"])
        .unwrap_or_else(|| panic!("missing failure event: {first}"));
    assert_eq!(failed["status"], "failed", "{first}");
    assert_eq!(failed["attention"], true, "{first}");
    fs::write(b.base.join("project/slow-go"), b"go").unwrap();
    let second = b.call(
        "sleep_until_update",
        json!({"ids":[slow["id"]], "until":"decision", "cursor":first["cursor"], "timeout_ms":5000}),
    );
    assert_eq!(second["reason"], "event", "{second}");
    assert_eq!(second["remaining"], json!([]), "{second}");
    let events = second["events"].as_array().unwrap();
    assert_eq!(events.len(), 1, "{second}");
    assert_eq!(events[0]["id"], slow["id"], "{second}");
    assert_eq!(events[0]["status"], "idle", "{second}");
    b.call("stop_agent", json!({"id":slow["id"]}));
}

#[test]
fn sleep_until_decision_timeout_and_interrupt_return_finished_and_remaining() {
    use std::{thread, time::Instant};
    let mut b = Bridge::configured(false, &["pi"], Some("coordinate"));
    let fast = b.spawn("pi", "sleep-fast");
    assert_eq!(b.wait(&fast)["status"], "idle");
    let slow = b.spawn("pi", "decision-slow");
    let start = Instant::now();
    let timed = b.call(
        "sleep_until_update",
        json!({"ids":[slow["id"], fast["id"]], "until":"decision", "timeout_ms":150}),
    );
    assert!(start.elapsed() >= Duration::from_millis(100), "{timed}");
    assert_eq!(timed["reason"], "timeout", "{timed}");
    assert_eq!(timed["remaining"], json!([slow["id"]]), "{timed}");
    let events = timed["events"].as_array().unwrap();
    assert_eq!(events.len(), 1, "{timed}");
    assert_eq!(events[0]["id"], fast["id"], "{timed}");
    assert_eq!(events[0]["status"], "idle", "{timed}");

    let request = json!({"jsonrpc":"2.0","id":41,"method":"tools/call","params":{
        "name":"sleep_until_update",
        "arguments":{"ids":[slow["id"], fast["id"]],"until":"decision","timeout_ms":5000}}});
    writeln!(b.process.stdin.as_mut().unwrap(), "{request}").unwrap();
    thread::sleep(Duration::from_millis(80));
    let ping = json!({"jsonrpc":"2.0","id":42,"method":"ping"});
    writeln!(b.process.stdin.as_mut().unwrap(), "{ping}").unwrap();
    let mut line = String::new();
    b.lines.read_line(&mut line).unwrap();
    let reply: Value = serde_json::from_str(&line).unwrap();
    assert_eq!(reply["id"], 41);
    let interrupted: Value =
        serde_json::from_str(reply["result"]["content"][0]["text"].as_str().unwrap()).unwrap();
    assert_eq!(interrupted["reason"], "interrupted", "{interrupted}");
    assert_eq!(
        interrupted["remaining"],
        json!([slow["id"]]),
        "{interrupted}"
    );
    let events = interrupted["events"].as_array().unwrap();
    assert_eq!(events.len(), 1, "{interrupted}");
    assert_eq!(events[0]["id"], fast["id"], "{interrupted}");
    assert_eq!(events[0]["status"], "idle", "{interrupted}");
    line.clear();
    b.lines.read_line(&mut line).unwrap();
    assert_eq!(serde_json::from_str::<Value>(&line).unwrap()["id"], 42);
    for id in [&fast["id"], &slow["id"]] {
        b.call("stop_agent", json!({"id":id}));
    }
}

#[test]
fn sleep_until_any_stays_legacy_first_event() {
    use std::time::Instant;
    let mut b = Bridge::configured(false, &["pi"], Some("coordinate"));
    let fast = b.spawn("pi", "sleep-fast");
    let slow = b.spawn("pi", "decision-slow");
    assert!(
        b.call(
            "sleep_until_update",
            json!({"ids":[fast["id"]],"until":"later"})
        )
        .is_null()
    );
    let start = Instant::now();
    let first = b.call(
        "sleep_until_update",
        json!({"ids":[slow["id"], fast["id"]], "until":"any", "timeout_ms":5000}),
    );
    assert!(start.elapsed() < Duration::from_millis(3000), "{first}");
    assert_eq!(first["reason"], "event", "{first}");
    assert_eq!(first["remaining"], json!([slow["id"]]), "{first}");
    let events = first["events"].as_array().unwrap();
    assert_eq!(events.len(), 1, "{first}");
    assert_eq!(events[0]["id"], fast["id"], "{first}");
    assert_eq!(events[0]["status"], "idle", "{first}");
    for id in [&fast["id"], &slow["id"]] {
        b.call("stop_agent", json!({"id":id}));
    }
}

#[test]
fn alpha40_desktop_and_lead_resume_and_transfer_without_duplicate_work() {
    let mut b = Bridge::configured(false, &["pi", "codex"], Some("develop"));
    let seed = b.call(
        "run_plan",
        json!({"op":"create","revision":0,"title":"Release","steps":[{"id":"mac","title":"Mac"}]}),
    );
    assert_eq!(desktop(&b, json!({"op":"plan_resume"})), seed);
    let baseline = b.call("wait_for_updates", json!({}));
    assert_eq!(baseline["cursor"].as_str().unwrap().len(), 24);
    let original = b.spawn("pi", "quota-task");
    let marker = json!({"id":original["id"]});
    let transfer = json!({"id":original["id"],"profile":"codex","task":"review changes",
                          "context":"Check the build","include_report":true});
    let row = b.wait(&original);
    let events = b.call(
        "wait_for_updates",
        json!({"cursor":baseline["cursor"],"timeout_ms":1000}),
    );
    assert!(
        events["events"]
            .as_array()
            .unwrap()
            .iter()
            .any(|e| e["kind"] == "blocker" && e["id"] == original["id"] && e["reason"] == "limit")
    );
    assert!(!events.to_string().contains("partial"));
    assert_eq!(row["blocker"], "limit");
    assert_eq!(
        b.call(
            "run_plan",
            json!({"op":"update","revision":1,"id":"mac","status":"running","job":original["id"]})
        )["revision"],
        2
    );
    let blocked = desktop(
        &b,
        json!({"op":"plan_update","revision":2,"id":"mac","status":"blocked","note":"Check limit"}),
    );
    assert_eq!(blocked["revision"], 3);
    assert!(
        desktop(
            &b,
            json!({"op":"plan_update","revision":2,"id":"mac","status":"running"})
        )["error"]
            .is_string()
    );
    let head = b.call("resume_team", json!({}));
    assert_eq!(head["plan"], blocked);
    assert_eq!(head["workers"][0]["blocker"], "limit");
    assert_eq!(head["workers"][0]["open"], true);
    assert!(!head.to_string().contains("partial"));
    assert!(b.call("handoff_agent", transfer.clone()).is_null());
    b.call("stop_agent", marker.clone());
    let next = b.call("handoff_agent", transfer.clone());
    assert_eq!(next["retryOf"], original["id"]);
    assert_eq!(b.call("get_result", marker)["replacement"], next["id"]);
    let report = b.wait(&next);
    let text = report["report"].as_str().unwrap();
    assert!(text.contains("partial") && text.contains("Check the build"));
    assert!(!text.contains("quota-task"));
    assert!(b.call("handoff_agent", transfer).is_null());
    assert_eq!(
        b.call(
            "run_plan",
            json!({"op":"update","revision":3,"id":"mac","status":"running","job":next["id"]})
        )["revision"],
        4
    );
    let detail = desktop(&b, json!({"op":"plan_detail","id":"mac"}));
    assert_eq!(detail["step"]["job"], next["id"]);
    assert_eq!(detail["step"]["checkpoints"][1]["job"], original["id"]);
    b.call("stop_agent", json!({"id":next["id"]}));
}

#[test]
fn alpha45_routes_only_approved_work_and_reports_shared_files() {
    let mut b = Bridge::configured(false, &["codex", "pi"], Some("develop"));
    b.cfg["roster"] = json!({"lead":{},"slots":[
        {"kind":"pi","options":{"effort":"low"},"quantity":1},
        {"kind":"codex","options":{"effort":"xhigh"},"quantity":1}
    ]});
    b.rotate("develop");
    let preview = b.call("get_team", json!({"workload":"routine","compact":true}));
    assert_eq!(preview["recommendation"]["profile"], "pi#low");
    assert_eq!(preview["free"], 2);
    assert!(preview["jobs"].as_array().unwrap().is_empty());
    assert!(
        b.call(
            "spawn_agent",
            json!({"profile":"auto","task":"test",
        "candidates":["pi#low","new-profile"]})
        )
        .is_null()
    );
    let job = b.call(
        "spawn_agent",
        json!({"profile":"auto", "workload":"complex",
        "task":"handoff-task","paths":["src/a"]}),
    );
    assert_eq!(job["selection"]["profile"], "codex#xhigh");
    assert_eq!(job["slot"], "codex#xhigh");
    let second = b.call(
        "spawn_agent",
        json!({"profile":"auto","workload":"complex",
        "task":"quota-task","paths":["src/a/main.rs"]}),
    );
    assert_eq!(second["slot"], "pi#low");
    assert_eq!(second["warnings"][0]["peer"], job["id"]);
    assert_eq!(second["warnings"][0]["peerPosted"], true);
    assert_eq!(b.wait(&second)["blocker"], "limit");
    let summary = b.call("get_team", json!({"workload":"routine","compact":true}));
    assert_eq!(summary["pool"][0]["idle"], 1);
    assert_eq!(summary["pool"][0]["blockers"]["limit"], 1);
    assert_eq!(summary["free"], 1);
    assert_eq!(summary["recommendation"]["reason"], "reported_blocker");
    assert!(!summary.to_string().contains("quota-task"));
    assert!(b.spawn("auto", "blocked").is_null());
    fs::write(b.base.join("project/finish"), "").unwrap();
    assert_eq!(b.wait(&job)["status"], "idle");
    let restricted = json!({"profile":"auto","candidates":["pi#low"],"task":"test"});
    assert!(b.call("spawn_agent", restricted).is_null());
    let updated = b.call(
        "send_message",
        json!({"id":second["id"],"message":"resume","paths":["docs"]}),
    );
    assert_eq!(updated["paths"], json!(["docs"]));
    assert_eq!(b.wait(&second)["status"], "idle");
    let again = b.call("send_message", json!({"id":second["id"],"message":"check"}));
    assert_eq!(again["paths"], json!(["docs"]));
    assert_eq!(b.wait(&second)["status"], "idle");
    let clear = b.call(
        "send_message",
        json!({"id":second["id"],"message":"read","paths":[]}),
    );
    assert!(clear.get("paths").is_none());
    assert_eq!(b.wait(&second)["status"], "idle");
    b.call("stop_agent", json!({"id":second["id"]}));
    let next = b.call("handoff_agent",json!({"profile":"auto","id":second["id"],
        "workload":"routine","candidates":["codex#xhigh","pi#low"],"task":"verify","paths":["tests"]}));
    assert_eq!(next["slot"], "codex#xhigh");
    assert_eq!(next["paths"], json!(["tests"]));
    assert_eq!(next["retryOf"], second["id"]);
    assert_eq!(b.wait(&next)["status"], "idle");
    for row in [next, job] {
        b.call("stop_agent", json!({"id":row["id"]}));
    }
    let empty = b.call("get_team", json!({"compact":true}));
    assert_eq!(empty["jobs"], json!([]));
    assert_eq!(empty["free"], 2);
}

#[test]
fn alpha49_independent_review_links_one_answer_and_returns_only_explicit_changes() {
    let mut b = Bridge::configured(false, &["pi"], Some("develop"));
    let author = b.spawn("pi", "outcome-fixture");
    let first = b.wait(&author);
    assert_eq!(first["outcome"]["checks"][0]["status"], "passed");
    assert_eq!(first["outcome"]["remaining"][0], "live run");
    assert!(first["outcome"]["verdict"].is_null());
    let review = json!({"review_of":author["id"],"task":"review-fixture","profile":"pi"});
    let mut invalid = review.clone();
    invalid["paths"] = json!(["wrong"]);
    assert!(b.call("spawn_agent", invalid).is_null());
    let second = b.call("spawn_agent", review);
    assert_ne!(second["id"], author["id"]);
    let result = b.wait(&second);
    assert_eq!(result["reviewOf"], author["id"]);
    assert_eq!(result["reviewedTurn"], 1);
    assert_eq!(result["outcome"]["verdict"], "changes_requested");
    assert_eq!(b.call("get_result", json!({"id":author["id"]}))["turns"], 1);
    let revise = json!({"id":author["id"],"revision_from":second["id"],"message":"explicit-fix"});
    let mut wrong = revise.clone();
    wrong["revision_from"] = author["id"].clone();
    assert!(b.call("send_message", wrong).is_null());
    let next = b.call("send_message", revise.clone());
    assert_eq!(next["revisionFrom"], second["id"]);
    let fixed = b.wait(&author);
    let echoed = fixed["report"].as_str().unwrap();
    assert!(echoed.contains("explicit-fix") && !echoed.contains("found-issue"));
    assert!(fixed["outcome"].is_null());
    assert_eq!(fixed["turns"], 2);
    assert!(b.call("send_message", revise).is_null());
    for row in [author, second] {
        b.call("stop_agent", json!({"id":row["id"]}));
    }
}

#[test]
fn alpha48_closed_checkout_keeps_tracked_and_untracked_changes_in_a_new_session() {
    let mut b = Bridge::configured(true, &["pi"], Some("develop"));
    let first = b.spawn("pi", "author-fixture");
    let mut transfer =
        json!({"id":first["id"],"resume_workspace":true,"task":"successor-fixture","profile":"pi"});
    let written = b.wait(&first);
    assert_eq!(written["status"], "idle");
    let paths = written["evidence"]["files"].as_array().unwrap();
    assert!(paths.contains(&json!("normal")) && paths.contains(&json!("untracked")));
    assert!(b.call("handoff_agent", transfer.clone()).is_null());
    for _ in 0..2 {
        let source = transfer["id"].clone();
        assert_eq!(b.call("stop_agent", json!({"id":source}))["status"], "done");
        let next = b.call("handoff_agent", transfer.clone());
        assert_ne!(next["id"], source);
        assert_eq!(next["workspace"], first["workspace"]);
        assert_eq!(next["branch"], first["branch"]);
        let result = b.wait(&next);
        assert_eq!(result["report"].as_str().map(str::trim), Some("kept"));
        assert!(b.call("handoff_agent", transfer.clone()).is_null());
        transfer["id"] = next["id"].clone();
    }
    assert_eq!(
        fs::read_to_string(b.base.join("project/normal")).unwrap(),
        "Привет"
    );
    assert!(!b.base.join("project/untracked").exists());
}

#[test]
fn isolated_spawn_can_start_from_an_exact_commit() {
    let mut b = Bridge::new(true, &["pi"]);
    let root = b.base.join("project");
    let git = |args: &[&str]| {
        let out = Command::new("/usr/bin/git")
            .current_dir(&root)
            .env_clear()
            .env("HOME", &b.base)
            .args([
                "-c",
                "user.name=Test",
                "-c",
                "user.email=test@example.invalid",
            ])
            .args(args)
            .output()
            .unwrap();
        assert!(out.status.success(), "{args:?}");
        String::from_utf8(out.stdout).unwrap().trim().to_owned()
    };
    fs::write(root.join("normal"), "second").unwrap();
    git(&["commit", "-qam", "second"]);
    let head = git(&["rev-parse", "HEAD"]);
    let base = git(&["rev-parse", "HEAD~1"]);
    let tree = git(&["rev-parse", "HEAD^{tree}"]);
    git(&["tag", "release-tag", &head]);

    let list = b.request("tools/list", json!({}));
    let spawn = list["result"]["tools"]
        .as_array()
        .unwrap()
        .iter()
        .find(|tool| tool["name"] == "spawn_agent")
        .unwrap();
    assert!(spawn["inputSchema"]["properties"]["base_commit"].is_object());
    assert_eq!(b.call("get_team", json!({}))["baseCommit"], true);

    for invalid in [
        json!("release-tag"),
        json!("--all"),
        json!(base[..10].to_owned()),
        json!(tree),
        json!(head.to_uppercase()),
        json!("0".repeat(40)),
        json!(42),
    ] {
        assert!(
            b.call(
                "spawn_agent",
                json!({"profile":"pi","task":"invalid base","base_commit":invalid})
            )
            .is_null()
        );
    }
    let mut shared = Bridge::new(false, &["pi"]);
    assert!(
        shared
            .call(
                "spawn_agent",
                json!({"profile":"pi","task":"shared base","base_commit":base})
            )
            .is_null()
    );

    let job = b.call(
        "spawn_agent",
        json!({"profile":"pi","task":"base-commit-fixture","base_commit":base}),
    );
    assert_eq!(job["baseCommit"], base);
    let result = b.wait(&job);
    assert_eq!(result["status"], "idle");
    let pwd = result["report"]
        .as_str()
        .unwrap()
        .lines()
        .next()
        .unwrap()
        .to_owned();
    assert_eq!(
        fs::read_to_string(std::path::Path::new(&pwd).join("normal")).unwrap(),
        "Привет"
    );
    let checked_out = Command::new("/usr/bin/git")
        .current_dir(&pwd)
        .args(["rev-parse", "HEAD"])
        .output()
        .unwrap();
    assert_eq!(String::from_utf8(checked_out.stdout).unwrap().trim(), base);
    assert!(
        b.call(
            "send_message",
            json!({"id":job["id"],"message":"again","base_commit":base})
        )
        .is_null()
    );
    assert_eq!(
        b.call("send_message", json!({"id":job["id"],"message":"again"}))["id"],
        job["id"]
    );
    assert_eq!(b.wait(&job)["status"], "idle");
}
#[test]
fn every_advertised_lead_mode_starts_the_same_team_and_waits_for_a_worker() {
    use nekyia_session::harness::can_lead;
    let catalog: Value = serde_json::from_str(include_str!("../harnesses.json")).unwrap();
    for entry in catalog.as_array().unwrap() {
        let kind = entry["kind"].as_str().unwrap();
        for mode in ["coordinate", "develop"] {
            let mut b = Bridge::new(false, &["pi"]);
            drop(b.process.stdin.take());
            assert!(b.process.wait().unwrap().success());
            let bin = b.base.join("bin");
            fs::create_dir(&bin).unwrap();
            let installed = bin.join("nekyia-team");
            fs::copy(env!("CARGO_BIN_EXE_nekyia-team"), &installed).unwrap();
            let resources = if cfg!(target_os = "linux") {
                bin
            } else {
                b.base.join("Resources")
            };
            fs::create_dir_all(&resources).unwrap();
            fs::write(resources.join("nekyia-pi.ts"), "").unwrap();
            let cli = b.base.join("fake-cli");
            fs::write(&cli,r#"#!/bin/sh
if [ "$1" = --config ] && [ "$5" = mcp ]; then
    sed 's/^{"mcpServers":{"nekyia":{/[{"name":"nekyia","enabled":true,/;s/}}}$/}]/' "$XDG_CONFIG_HOME/devin/mcp_config.json"
    exit 0
fi
if [ "$1" = mcp ]; then
    case "$*" in
      *mcp_servers*nekyia*) echo '[{"name":"nekyia","enabled":true}]' ;;
      *) echo '[]' ;;
    esac
    exit 0
fi
case " $* " in
    *" --help "*)
        printf '%s\n' '--mode plan --print --output-format text --sandbox --access read --resume --effort [run] --model'
        exit 0 ;;
esac
printf '%s\n' "$@" "$OPENCODE_CONFIG_CONTENT" "$NEKYIA_TEAM_HOST" "$MCP_TOOL_TIMEOUT"
"#).unwrap();
            fs::set_permissions(&cli, fs::Permissions::from_mode(0o700)).unwrap();
            let mut cfg = b.cfg.clone();
            cfg["leader"] = json!(LEADER);
            cfg["live"] = json!(1);
            cfg["harness"] = json!(kind);
            cfg["mode"] = json!(mode);
            cfg["roster"] = json!({"lead":{},"slots":[{"kind":"pi","quantity":1,"options":{}}]});
            let output = Command::new(&installed)
                .args(["lead", &cfg.to_string(), kind])
                .arg(&cli)
                .env_clear()
                .env("HOME", &b.base)
                .env("PATH", "/usr/bin:/bin")
                .current_dir(b.base.join("project"))
                .output()
                .unwrap();
            if !can_lead(kind, mode) {
                assert!(
                    !output.status.success() && output.stdout.is_empty(),
                    "{kind} {mode}"
                );
                assert!(!b.base.join(format!("reports/.pool-{LEADER}")).exists());
                continue;
            }
            assert!(
                output.status.success(),
                "{kind} {mode}: {:?}",
                output.stderr
            );
            let args = String::from_utf8(output.stdout).unwrap();
            if mode == "coordinate" {
                assert!(
                    !args.lines().any(|v| v.starts_with("--dangerously")
                        || v == "--auto"
                        || v == "--approve")
                );
            }
            match kind {
                "codex" | "agentastic" => {
                    assert!(args.contains("tool_timeout_sec=28830"));
                    if kind == "agentastic" {
                        assert_eq!(args.lines().filter(|v| *v == "--model").count(), 1);
                        assert!(
                            args.contains("agentastic:particle")
                                && args.contains("model_reasoning_effort=max")
                        );
                    }
                    if mode == "coordinate" {
                        assert!(args.contains("read-only") && args.contains("shell_tool"));
                    }
                }
                "claude" => assert!(args.contains("28830000")),
                "pi" => assert!(args.contains("nekyia-pi.ts")),
                "opencode" => {
                    assert!(args.contains("--standalone") && args.contains("nekyia-team"))
                }
                "devin" => assert!(args.contains("--process-model")),
                "agy" | "cursor" | "daimon" => {
                    assert!(
                        args.contains(&format!("NEKYIA · {kind} · {mode}")),
                        "{kind} {mode}: {args}"
                    );
                }
                _ => panic!("add a native launch assertion for {kind}"),
            }
            let active: Value = serde_json::from_slice(
                &fs::read(b.base.join(format!("reports/.pool-{LEADER}"))).unwrap(),
            )
            .unwrap();
            (b.process, b.lines) = Bridge::start(&b.base, &active);
            let team = b.call("get_team", json!({"compact":true}));
            assert_eq!(team["enabled"], true);
            assert_eq!(team["decisionWait"], true);
            let job = b.spawn("pi", "brief");
            let event = b.call(
                "sleep_until_update",
                json!({"ids":[job["id"]],"until":"decision","timeout_ms":5000}),
            );
            assert_eq!(event["reason"], "event", "{kind} {mode} {event}");
            assert_eq!(event["remaining"], json!([]));
            assert_eq!(
                b.call("stop_agent", json!({"id":job["id"]}))["status"],
                "done"
            );
        }
    }
}

#[test]
fn advertised_lead_relay_console_round_trip() {
    for kind in ["agy", "cursor", "daimon"] {
        for mode in ["coordinate", "develop"] {
            let mut b = Bridge::new(false, &["pi"]);
            drop(b.process.stdin.take());
            assert!(b.process.wait().unwrap().success());
            let bin = b.base.join("bin");
            fs::create_dir(&bin).unwrap();
            let installed = bin.join("nekyia-team");
            fs::copy(env!("CARGO_BIN_EXE_nekyia-team"), &installed).unwrap();
            let resources = if cfg!(target_os = "linux") {
                bin
            } else {
                b.base.join("Resources")
            };
            fs::create_dir_all(&resources).unwrap();
            fs::write(resources.join("nekyia-pi.ts"), "").unwrap();
            let cli = b.base.join("relay-cli");
            fs::write(
                &cli,
                r#"#!/bin/sh
printf '%s\n' "$*" >> "$HOME/relay-calls"
case " $* " in
    *" --help "*)
        printf '%s\n' '--mode plan --print --output-format text --sandbox --access read --resume --effort [run] --model'
        exit 0 ;;
esac
input=$(cat)
case "$input" in
    *'"user":"simulate disconnect"'*) exit 1 ;;
esac
case " $* " in
    *" run "*)
        printf '%s\n' '{"event":"session","id":"0123456789abcdef0123456789abcdef"}'
        case "$input" in
            *'"tool":"get_team"'*)
                printf '%s\n' '{"event":"final","text":"READY"}' ;;
            *)
                printf '%s\n' '{"event":"final","text":"{\"nekyia\":\"get_team\",\"arguments\":{}}"}' ;;
        esac ;;
    *)
        case "$input" in
            *'"tool":"get_team"'*)
                printf 'READY\n' ;;
            *)
                printf '%s\n' '{"nekyia":"get_team","arguments":{}}' ;;
        esac ;;
esac
"#,
            )
            .unwrap();
            fs::set_permissions(&cli, fs::Permissions::from_mode(0o700)).unwrap();
            let mut cfg = b.cfg.clone();
            cfg["leader"] = json!(LEADER);
            cfg["live"] = json!(1);
            cfg["harness"] = json!(kind);
            cfg["mode"] = json!(mode);
            cfg["agentAccess"] = json!("ask");
            cfg["roster"] = json!({"lead":{},"slots":[{"kind":"pi","quantity":1,"options":{}}]});
            let mut child = Command::new(&installed)
                .args(["lead", &cfg.to_string(), kind])
                .arg(&cli)
                .env_clear()
                .env("HOME", &b.base)
                .env("PATH", "/usr/bin:/bin")
                .current_dir(b.base.join("project"))
                .stdin(Stdio::piped())
                .stdout(Stdio::piped())
                .stderr(Stdio::piped())
                .spawn()
                .unwrap();
            writeln!(
                child.stdin.as_mut().unwrap(),
                "simulate disconnect\nhello lead"
            )
            .unwrap();
            drop(child.stdin.take());
            let output = child.wait_with_output().unwrap();
            let stdout = String::from_utf8_lossy(&output.stdout);
            let stderr = String::from_utf8_lossy(&output.stderr);
            assert!(output.status.success(), "{kind} {mode}: {stderr}");
            assert!(
                stdout.contains(&format!("NEKYIA · {kind} · {mode}")),
                "{kind} {mode}: {stdout}"
            );
            assert!(
                stderr.contains("lead turn failed"),
                "{kind} {mode}: {stderr}"
            );
            assert!(stdout.contains("· get_team"), "{kind} {mode}: {stdout}");
            assert!(stdout.contains("READY"), "{kind} {mode}: {stdout}");
            let calls = fs::read_to_string(b.base.join("relay-calls")).unwrap();
            assert!(calls.contains("--help"), "{kind} {mode}: {calls}");
            for bad in [
                "--dangerously",
                "--force",
                "--trust",
                "--auto",
                "--approve",
                "--full-auto",
                "--yolo",
                "--access full",
            ] {
                assert!(!calls.contains(bad), "{kind} {mode}: {bad} in {calls}");
            }
            if mode == "coordinate" {
                match kind {
                    "agy" => assert!(calls.contains("--mode plan") && calls.contains("--sandbox")),
                    "cursor" => assert!(calls.contains("--mode plan")),
                    "daimon" => assert!(calls.contains("--access read")),
                    _ => unreachable!(),
                }
            }
        }
    }
}

#[test]
fn daimon_worker_delivers_only_final_answers_and_resumes_the_same_chat() {
    use std::os::unix::net::UnixListener;
    let b = Bridge::new(false, &["daimon"]);
    let socket = b.base.join("answers");
    let listener = UnixListener::bind(&socket).unwrap();
    listener.set_nonblocking(true).unwrap();
    let cli = b.base.join("daimon-fixture");
    fs::write(
        &cli,
        r#"#!/bin/sh
set -eu
task=$(cat)
case "$*" in
    'run --access read') test "$task" = first ;;
    'run --access read --resume 0123456789abcdef0123456789abcdef') test "$task" = second ;;
    *) exit 4 ;;
esac
echo '{"event":"session","id":"0123456789abcdef0123456789abcdef"}'
echo '{"event":"delta","text":"ignore this"}'
printf '{"event":"final","text":"%s"}\n' "$task"
"#,
    )
    .unwrap();
    fs::set_permissions(&cli, fs::Permissions::from_mode(0o700)).unwrap();
    let mut child = Command::new(env!("CARGO_BIN_EXE_nekyia-team"))
        .arg("daimon-worker")
        .arg(&cli)
        .args(["--access", "read", "first"])
        .env_clear()
        .env("NEKYIA_WORKER_SOCKET", &socket)
        .env("PATH", "/usr/bin:/bin")
        .env("HOME", &b.base)
        .current_dir(&b.base)
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .spawn()
        .unwrap();
    child
        .stdin
        .take()
        .unwrap()
        .write_all(b"\x1b[200~second\x1b[201~\r\n")
        .unwrap();
    for expected in ["first", "second"] {
        let start = std::time::Instant::now();
        let mut stream = loop {
            match listener.accept() {
                Ok((s, _)) => break s,
                Err(err) if err.kind() == std::io::ErrorKind::WouldBlock => {
                    assert_eq!(child.try_wait().unwrap(), None);
                    assert!(start.elapsed() < Duration::from_secs(5));
                    std::thread::sleep(Duration::from_millis(10));
                }
                Err(err) => panic!("{err}"),
            }
        };
        stream
            .set_read_timeout(Some(Duration::from_secs(2)))
            .unwrap();
        let mut line = String::new();
        BufReader::new(&stream).read_line(&mut line).unwrap();
        assert_eq!(
            serde_json::from_str::<Value>(&line).unwrap(),
            json!({"answer":expected})
        );
        stream.write_all(b"Y").unwrap();
    }
    let result = child.wait_with_output().unwrap();
    assert!(result.status.success());
    assert_eq!(result.stdout, b"first\nsecond\n");
}

// A project without a Git base must be actionable at the first request.
// No worker, task branch, GitHub issue or error report should be created.
#[test]
fn isolated_preflight_keeps_slots_free_until_the_project_is_ready() {
    let mut b = Bridge::new(true, &["pi"]);
    let root = PathBuf::from(b.cfg["root"].as_str().unwrap());
    let reject = |b: &mut Bridge, hint: &str| {
        let response = b.request(
            "tools/call",
            json!({"name":"spawn_agent","arguments":{"profile":"pi","task":"preflight"}}),
        );
        let text = response["result"]["content"][0]["text"].as_str().unwrap();
        assert!(
            response["result"]["isError"] == true && text.contains(hint),
            "{response}"
        );
        assert!(!text.contains("private-token") && !text.contains(&*root.to_string_lossy()));
        let team = b.call("get_team", json!({"compact":true}));
        assert_eq!(team["free"], team["limit"], "{team}");
        assert_eq!(team["jobs"], json!([]), "{team}");
        assert!(!b.base.join("reports/worktrees").exists());
    };
    let home = b.base.clone();
    let git = |args: &[&str]| {
        assert!(
            Command::new("/usr/bin/git")
                .current_dir(&root)
                .env_clear()
                .env("HOME", &home)
                .args(args)
                .status()
                .unwrap()
                .success()
        );
    };
    let probe =
        |b: &Bridge, github: bool| desktop(b, json!({"op":"team_readiness","github":github}));
    assert_eq!(probe(&b, false), json!({"requirement":"ready"}));
    fs::rename(root.join(".git"), b.base.join("base.git")).unwrap();
    assert_eq!(probe(&b, false), json!({"requirement":"repository"}));
    reject(&mut b, "Git repository root");
    git(&["init", "-q"]);
    assert_eq!(probe(&b, false), json!({"requirement":"commit"}));
    reject(&mut b, "first commit");
    fs::rename(root.join(".git"), b.base.join("empty.git")).unwrap();
    fs::rename(b.base.join("base.git"), root.join(".git")).unwrap();

    b.cfg["github"] = json!(true);
    b.cfg["leader"] = json!(LEADER);
    drop(b.process.stdin.take());
    assert!(b.process.wait().unwrap().success());
    (b.process, b.lines) = Bridge::start(&b.base, &b.cfg);
    reject(&mut b, "origin");
    git(&[
        "remote",
        "add",
        "origin",
        "https://private-token@github.com/test/repo.git",
    ]);
    assert_eq!(probe(&b, true), json!({"requirement":"origin"}));
    reject(&mut b, "github.com origin");
    git(&[
        "remote",
        "set-url",
        "origin",
        "https://github.com/test/repo.git",
    ]);
    git(&[
        "remote",
        "set-url",
        "--push",
        "origin",
        "git@github.com:test/another.git",
    ]);
    assert_eq!(probe(&b, true), json!({"requirement":"origin"}));
    reject(&mut b, "destinations differ");
    fs::rename(root.join(".git"), b.base.join("invalid.git")).unwrap();
    reject(&mut b, "Git repository root");
}

fn github_bridge() -> Bridge {
    let mut b = Bridge::new(true, &["pi", "codex"]);
    let base = b.base.clone();
    let root = PathBuf::from(b.cfg["root"].as_str().unwrap());
    let bare = base.join("remote.git");
    let bin = base.join("bin");
    fs::create_dir(&bin).unwrap();

    let ssh = base.join("git-ssh");
    fs::write(
        &ssh,
        r#"#!/bin/sh
set -eu
host=""
last=""
for arg in "$@"; do
    case "$arg" in *github.com*) host=1 ;; esac
    last="$arg"
done
[ "${host:-}" = 1 ] || exit 1
case "$last" in
    *git-upload-pack*test/repo.git*) exec /usr/bin/git-upload-pack '__BARE__' ;;
    *git-receive-pack*test/repo.git*) exec /usr/bin/git-receive-pack '__BARE__' ;;
    *) exit 1 ;;
esac
"#
        .replace("__BARE__", &bare.display().to_string()),
    )
    .unwrap();
    fs::set_permissions(&ssh, fs::Permissions::from_mode(0o700)).unwrap();

    let gh = bin.join("gh");
    fs::write(
        &gh,
        r#"#!/bin/sh
set -eu
root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
bare='__BARE__'
method=""
endpoint=""
input=""
while [ "$#" -gt 0 ]; do
    case "$1" in
        --hostname)
            shift
            [ "$#" -gt 0 ] || exit 64
            [ "$1" = "github.com" ] || exit 64
            ;;
        --method|-X)
            shift
            [ "$#" -gt 0 ] || exit 64
            method="$1"
            ;;
        --input)
            shift
            [ "$#" -gt 0 ] || exit 64
            if [ "$1" = "-" ]; then
                input=$(cat)
            else
                input=$(cat "$1")
            fi
            ;;
        --header|-H|--jq)
            shift
            [ "$#" -gt 0 ] || exit 64
            ;;
        --paginate|--silent)
            ;;
        -*)
            ;;
        *)
            endpoint="$1"
            ;;
    esac
    shift
done
[ -n "$method" ] || method=GET
printf '%s %s\n' "$method" "$endpoint" >> "$root/gh-calls"
printf '%s %s %s\n' "$method" "$endpoint" "$input" >> "$root/gh-bodies"
case "$method $endpoint" in
    "GET repos/test/repo")
        printf '%s\n' '{"full_name":"test/repo","default_branch":"main","has_issues":true}' ;;
    "POST repos/test/repo/issues")
        printf '%s\n' '{"number":7,"state":"open","html_url":"https://github.com/test/repo/issues/7"}' ;;
    "POST repos/test/repo/git/refs")
        ref=$(printf '%s' "$input" | sed -n 's/.*"ref":"\([^"]*\)".*/\1/p')
        sha=$(printf '%s' "$input" | sed -n 's/.*"sha":"\([0-9a-f]*\)".*/\1/p')
        case "$ref" in refs/heads/nekyia/*) ;; *) exit 65 ;; esac
        /usr/bin/git --git-dir="$bare" update-ref "$ref" "$sha" ""
        printf '{"ref":"%s","object":{"sha":"%s"}}\n' "$ref" "$sha" ;;
    "PATCH repos/test/repo/issues/7")
        printf '%s\n' '{"state":"closed","number":7}' ;;
    "POST repos/test/repo/pulls")
        sha=$(/usr/bin/git --git-dir="$bare" for-each-ref --format='%(refname:short) %(objectname)' refs/heads |
            /usr/bin/awk '$1 != "main" {print $2; exit}')
        [ -n "$sha" ] || { echo 'missing worker branch' >&2; exit 65; }
        printf '%s\n' "$sha" > "$root/pr-sha"
        printf '{"number":7,"state":"open","html_url":"https://github.com/test/repo/pull/7","head":{"sha":"%s"},"base":{"ref":"main"}}\n' "$sha" ;;
    "GET repos/test/repo/pulls/7")
        [ -f "$root/pr-sha" ] || { echo 'pull request has not been created' >&2; exit 65; }
        sha=$(/usr/bin/git --git-dir="$bare" for-each-ref --format='%(objectname)' refs/heads/nekyia | head -1)
        if [ -f "$root/stale" ]; then sha=$(cat "$root/stale"); fi
        branch=$(/usr/bin/git --git-dir="$bare" for-each-ref --format='%(refname:short)' refs/heads/nekyia | head -1)
        checks=clean
        if [ -e "$root/block" ]; then checks=blocked; fi
        if [ -e "$root/conflict" ]; then checks=dirty; fi
        if [ -e "$root/pending" ]; then checks=unknown; rm "$root/pending"; fi
        printf '{"number":7,"state":"open","mergeable":true,"mergeable_state":"%s","merged":false,"head":{"sha":"%s","ref":"%s","repo":{"full_name":"test/repo"}},"base":{"ref":"main"}}\n' "$checks" "$sha" "$branch" ;;
    "PUT repos/test/repo/pulls/7/merge")
        [ -f "$root/pr-sha" ] || exit 65
        sha=$(/usr/bin/git --git-dir="$bare" for-each-ref --format='%(objectname)' refs/heads/nekyia | head -1)
        if [ -f "$root/stale" ]; then sha=$(cat "$root/stale"); fi
        if ! printf '%s' "$input" | /usr/bin/grep -E "\"sha\"[[:space:]]*:[[:space:]]*\"$sha\"" >/dev/null; then
            echo 'merge sha does not match the pull request head' >&2
            exit 22
        fi
        /usr/bin/git --git-dir="$bare" update-ref refs/heads/main "$sha"
        printf '{"sha":"%s","merged":true,"message":"Pull Request successfully merged"}\n' "$sha" ;;
    "POST repos/test/repo/issues/7/comments")
        printf '%s\n' '{"id":1,"body":"recorded"}' ;;
    "GET repos/test/repo/issues/7")
        printf '%s\n' '{"number":7,"state":"open"}' ;;
    *)
        printf 'unexpected fake GitHub request: %s %s\n' "$method" "$endpoint" >&2
        exit 66 ;;
esac
"#
        .replace("__BARE__", &bare.display().to_string()),
    )
    .unwrap();
    fs::set_permissions(&gh, fs::Permissions::from_mode(0o700)).unwrap();

    let git = |cwd: &std::path::Path, args: &[&str]| {
        let output = Command::new("/usr/bin/git")
            .current_dir(cwd)
            .env_clear()
            .env("HOME", &base)
            .env("GIT_SSH_COMMAND", format!("'{}'", ssh.display()))
            .env("GIT_TERMINAL_PROMPT", "0")
            .args(args)
            .output()
            .unwrap();
        assert!(
            output.status.success(),
            "git {args:?}: {}",
            String::from_utf8_lossy(&output.stderr)
        );
    };
    git(&base, &["init", "--bare", bare.to_str().unwrap()]);
    git(&bare, &["symbolic-ref", "HEAD", "refs/heads/main"]);
    git(&root, &["branch", "-M", "main"]);
    git(
        &root,
        &["remote", "add", "origin", "git@github.com:test/repo.git"],
    );
    git(&root, &["push", "-u", "origin", "main"]);

    b.cfg["github"] = json!(true);
    b.cfg["leader"] = json!(LEADER);
    drop(b.process.stdin.take());
    assert!(b.process.wait().unwrap().success());
    (b.process, b.lines) = Bridge::start(&b.base, &b.cfg);

    b
}

#[test]
fn github_reviewer_can_merge_only_an_approved_working_revision() {
    let mut b = github_bridge();
    let job = b.spawn("pi", "author-fixture");
    b.wait(&job);
    let result = b.call("get_result", json!({"id":job["id"]}));
    assert_eq!(result["github"]["phase"], "ready", "{result}");
    for (task, phase) in [
        ("review-fixture", "changes_requested"),
        ("outcome-fixture", "merged"),
    ] {
        let review = b.call(
            "spawn_agent",
            json!({"profile":"pi","task":task,"review_of":job["id"],"merge_on_approval":true}),
        );
        assert!(review["id"].is_string(), "{review}");
        b.wait(&review);
        let rr = b.call("get_result", json!({"id":review["id"]}));
        assert_eq!(rr["github"]["phase"], phase, "{rr}");
        let updated = b.call("get_result", json!({"id":job["id"]}));
        assert_eq!(updated["github"]["decision"], phase, "{updated}");
        if phase == "changes_requested" {
            let next=b.call("send_message",json!({"id":job["id"],"message":"github-revision-fixture","revision_from":review["id"]}));
            assert_eq!(next["revisionFrom"], review["id"], "{next}");
            b.wait(&job);
            let fixed = b.call("get_result", json!({"id":job["id"]}));
            assert_eq!(fixed["github"]["phase"], "ready", "{fixed}");
            assert_eq!(fixed["github"]["number"], 7);
            assert_ne!(fixed["github"]["sha"], result["github"]["sha"]);
            assert!(fixed["github"]["decision"].is_null());
            assert!(
                b.call(
                    "github_task",
                    json!({"id":job["id"],"action":"approve","sha":result["github"]["sha"]})
                )
                .is_null()
            );
        }
    }
    let calls = fs::read_to_string(b.base.join("gh-calls")).unwrap();
    assert_eq!(calls.matches("POST repos/test/repo/issues\n").count(), 1);
    assert_eq!(calls.matches("POST repos/test/repo/pulls\n").count(), 1);
    assert_eq!(
        calls.matches("PUT repos/test/repo/pulls/7/merge").count(),
        1
    );
}

#[test]
fn github_empty_remote_offers_a_first_commit_without_posting() {
    let mut b = github_bridge();
    assert!(
        Command::new("/usr/bin/git")
            .args(["update-ref", "-d", "refs/heads/main"])
            .current_dir(b.base.join("remote.git"))
            .status()
            .unwrap()
            .success()
    );
    let job = b.spawn("pi", "author-fixture");
    b.wait(&job);
    let result = b.call("get_result", json!({"id":job["id"]}));
    assert_eq!(result["status"], "failed", "{result}");
    assert!(result.to_string().contains("first commit"), "{result}");
    assert!(
        !fs::read_to_string(b.base.join("gh-calls"))
            .unwrap()
            .contains("POST")
    );
    assert!(!b.base.join("reports/worktrees").exists());
}

#[test]
fn github_missing_origin_never_runs_the_worker() {
    let mut b = github_bridge();
    assert!(
        Command::new("/usr/bin/git")
            .args(["remote", "remove", "origin"])
            .current_dir(b.cfg["root"].as_str().unwrap())
            .status()
            .unwrap()
            .success()
    );
    let response = b.request(
        "tools/call",
        json!({"name":"spawn_agent","arguments":{"profile":"pi","task":"author-fixture"}}),
    );
    let text = response["result"]["content"][0]["text"].as_str().unwrap();
    assert!(
        response["result"]["isError"] == true && text.contains("origin"),
        "{response}"
    );
    assert!(!b.base.join("gh-calls").exists());
    let team = b.call("get_team", json!({"compact":true}));
    assert_eq!(team["jobs"], json!([]));
    assert!(!b.base.join("reports/worktrees").exists());
}

#[test]
fn github_worker_requires_approval_before_merging_the_issue_pull_request() {
    let mut b = github_bridge();
    let base = b.base.clone();
    let job = b.spawn("pi", "author-fixture");
    assert!(job["id"].is_string(), "{job}");
    b.wait(&job);
    let result = b.call("get_result", json!({"id":job["id"]}));
    assert_eq!(result["github"]["phase"], "ready", "{result}");
    assert_eq!(result["github"]["number"], 7, "{result}");
    let sha = result["github"]["sha"]
        .as_str()
        .expect("ready GitHub result must include a commit sha")
        .to_owned();
    assert!(!sha.is_empty());

    let read = b.call(
        "github_task",
        json!({"id":job["id"],"action":"diff","sha":sha}),
    );
    assert!(read["diff"].as_str().unwrap().contains("+edited"), "{read}");
    assert!(read["nextOffset"].is_null());
    let merge = json!({"id":job["id"],"action":"merge","sha":sha});
    let approve = json!({"id":job["id"],"action":"approve","sha":sha});
    assert!(
        b.call("github_task", merge.clone()).is_null(),
        "merge must be rejected before approval"
    );
    let calls = fs::read_to_string(base.join("gh-calls")).unwrap_or_default();
    assert!(
        !calls.contains("PUT repos/test/repo/pulls/7/merge"),
        "{calls}"
    );
    assert!(!b.call("github_task", approve.clone()).is_null());
    let repeat = b.call(
        "send_message",
        json!({"id":job["id"],"message":"recheck only"}),
    );
    assert!(!repeat.is_null());
    b.wait(&job);
    let later = b.call("get_result", json!({"id":job["id"]}));
    assert_eq!(later["turns"], 2);
    assert_eq!(later["github"]["sha"], sha);
    assert!(later["github"]["decision"].is_null());
    assert!(b.call("github_task", merge.clone()).is_null());
    assert!(!b.call("github_task", approve).is_null());
    fs::write(base.join("stale"), "a".repeat(40)).unwrap();
    assert!(b.call("github_task", merge.clone()).is_null());
    fs::remove_file(base.join("stale")).unwrap();
    fs::write(base.join("block"), "").unwrap();
    assert!(b.call("github_task", merge.clone()).is_null());
    let mut status = merge.clone();
    status["action"] = json!("status");
    assert_eq!(b.call("github_task", status.clone())["status"], "blocked");
    fs::remove_file(base.join("block")).unwrap();
    fs::write(base.join("conflict"), "").unwrap();
    let conflict = b.call("github_task", status.clone());
    assert_eq!(conflict["status"], "conflict");
    assert_eq!(conflict["canMerge"], false);
    assert!(b.call("github_task", merge.clone()).is_null());
    fs::remove_file(base.join("conflict")).unwrap();
    assert_eq!(b.call("github_task", status)["canMerge"], true);
    fs::write(base.join("pending"), "").unwrap();
    assert!(!b.call("github_task", merge.clone()).is_null());
    assert!(b.call("github_task", merge).is_null());

    let calls = fs::read_to_string(base.join("gh-calls")).unwrap();
    for expected in [
        "GET repos/test/repo",
        "POST repos/test/repo/issues",
        "POST repos/test/repo/git/refs",
        "POST repos/test/repo/pulls",
        "GET repos/test/repo/pulls/7",
        "PUT repos/test/repo/pulls/7/merge",
        "POST repos/test/repo/issues/7/comments",
    ] {
        assert!(calls.lines().any(|line| line == expected), "{calls}");
    }
    assert_eq!(
        calls
            .lines()
            .filter(|line| *line == "PUT repos/test/repo/pulls/7/merge")
            .count(),
        1,
        "{calls}"
    );
    let bodies = fs::read_to_string(base.join("gh-bodies")).unwrap();
    assert!(!bodies.contains("author-fixture"));
    assert!(
        bodies.lines().any(|line| {
            line.starts_with("POST repos/test/repo/pulls ")
                && (line.contains("\"issue\":7") || line.contains("#7"))
        }),
        "{bodies}"
    );
}

#[test]
fn github_empty_or_blocked_work_does_not_open_a_pr() {
    for (task, phase) in [("outcome-fixture", "no_changes"), ("quota-task", "blocked")] {
        let mut b = github_bridge();
        let j = b.spawn("pi", task);
        b.wait(&j);
        let result = b.call("get_result", json!({"id":j["id"]}));
        assert_eq!(result["github"]["phase"], phase, "{result}");
        let calls = fs::read_to_string(b.base.join("gh-calls")).unwrap();
        assert!(calls.contains("POST repos/test/repo/git/refs"));
        assert!(!calls.contains("POST repos/test/repo/pulls"));
        assert_eq!(
            calls.contains("PATCH repos/test/repo/issues/7"),
            phase == "no_changes"
        );
    }
}

#[test]
fn github_push_rejection_keeps_the_issue_and_never_opens_a_pr() {
    let mut b = github_bridge();
    let hook = b.base.join("project/.git/hooks/pre-push");
    fs::create_dir_all(hook.parent().unwrap()).unwrap();
    fs::write(&hook, "#!/bin/sh\nexit 1\n").unwrap();
    fs::set_permissions(&hook, fs::Permissions::from_mode(0o700)).unwrap();
    let j = b.spawn("pi", "author-fixture");
    b.wait(&j);
    let result = b.call("get_result", json!({"id":j["id"]}));
    assert_eq!(result["github"]["phase"], "error", "{result}");
    assert_eq!(result["blocker"], "other");
    assert_eq!(
        result["github"]["url"],
        "https://github.com/test/repo/issues/7"
    );
    let calls = fs::read_to_string(b.base.join("gh-calls")).unwrap();
    assert!(calls.contains("POST repos/test/repo/issues/7/comments"));
    assert!(!calls.contains("POST repos/test/repo/pulls"));
    assert!(
        b.call(
            "send_message",
            json!({"id":j["id"],"message":"no blind retry"})
        )
        .is_null()
    );
}

#[test]
fn seven_workers_one_leader_preserve_all_results_after_one_handoff() {
    let mut b = Bridge::configured(true, &["pi", "codex"], Some("coordinate"));
    b.cfg["roster"] = json!({"lead":{},"slots":[
        {"kind":"pi","quantity":6,"options":{}},
        {"kind":"codex","quantity":1,"options":{}}
    ]});
    b.rotate("coordinate");
    let mut ids = Vec::new();
    for n in 0..7 {
        let job = if n == 0 {
            b.call("spawn_agent",json!({"profile":"auto","task":"group-gate route-fixture","candidates":["pi","codex"]}))
        } else {
            b.spawn(
                if n == 6 { "codex" } else { "pi" },
                "group-gate author-fixture",
            )
        };
        assert!(job["id"].is_string(), "{job}");
        ids.push(job["id"].clone());
    }
    assert_eq!(b.call("get_team", json!({}))["active"], 7);
    fs::write(b.base.join("start-group"), "").unwrap();
    for id in &ids[1..] {
        assert_eq!(b.wait(&json!({"id":id}))["status"], "idle");
    }
    let change = b.call(
        "sleep_until_update",
        json!({"ids":ids,"until":"decision","timeout_ms":15000}),
    );
    let events = change["events"].as_array().unwrap();
    assert_eq!(
        events.iter().filter(|e| e["kind"] == "job_status").count(),
        6,
        "{change}"
    );
    let handoff = events.iter().find(|e| e["kind"] == "handoff").unwrap();
    assert_eq!(change["remaining"], json!([handoff["replacement"]]));
    let last = b.call(
        "sleep_until_update",
        json!({"ids":change["remaining"],"until":"decision",
        "cursor":change["cursor"],"timeout_ms":10000}),
    );
    assert_eq!(last["remaining"], json!([]), "{last}");
    assert_eq!(last["attention"], false, "{last}");
    assert_eq!(last["events"][0]["report"].as_str().unwrap().trim(), "kept");
    let team = b.call("get_team", json!({"compact":true}));
    assert_eq!(team["active"], 0);
    assert_eq!(team["open"], 7);
    let active = team["jobs"].as_array().unwrap();
    assert_eq!(active.iter().filter(|j| j["retryOf"] == ids[0]).count(), 1);
    assert!(
        active
            .iter()
            .any(|j| j["id"] == handoff["replacement"] && j["retryOf"] == ids[0])
    );
    let history = b.call("get_team", json!({}));
    let original = history["jobs"]
        .as_array()
        .unwrap()
        .iter()
        .find(|j| j["id"] == ids[0])
        .unwrap();
    assert_eq!(original["open"], false);
    assert_eq!(original["replacement"], handoff["replacement"]);
}

fn decision(b: &mut Bridge, job: &Value) -> Value {
    b.call(
        "sleep_until_update",
        json!({"ids":[job["id"]],"until":"decision","timeout_ms":10000}),
    )
}

#[cfg(feature = "ichor")]
#[test]
fn login_screen_wakes_the_leader_without_leaking_text_or_reassigning() {
    let mut b = Bridge::configured(false, &["pi", "codex"], Some("develop"));
    let job = b.spawn("auto", "login-monitor-fixture");
    let change = decision(&mut b, &job);
    assert_eq!(change["events"][0]["kind"], "terminal_hint", "{change}");
    assert_eq!(change["events"][0]["reason"], "login");
    assert_eq!(change["remaining"], json!([job["id"]]));
    let summary = b.call("get_team", json!({"compact":true}));
    assert_eq!(summary["jobs"][0]["terminalHint"], "login");
    assert!(summary["jobs"][0]["blocker"].is_null());
    assert!(!summary.to_string().contains("SECRET-PROMPT"));
    assert!(!change.to_string().contains("SECRET-PROMPT"));
    assert!(b.call("stop_agent", json!({"id":job["id"]}))["terminalHint"].is_null());
}

#[test]
fn automatic_limit_handoff_preserves_branch_scope_and_dirty_files() {
    for github in [false, true] {
        let mut b = if github {
            github_bridge()
        } else {
            Bridge::configured(true, &["pi", "codex"], Some("develop"))
        };
        let job = b.call(
            "spawn_agent",
            json!({"profile":"auto","task":"route-fixture",
            "candidates":["pi","codex"],"paths":["normal","untracked"],"title":"Retain edits"}),
        );
        assert_eq!(job["profile"], "pi", "{job}");
        let change = decision(&mut b, &job);
        let event = &change["events"][0];
        assert_eq!(event["kind"], "handoff", "{change}");
        assert_eq!(change["remaining"], json!([event["replacement"]]));
        let original = b.call("get_result", json!({"id":job["id"]}));
        assert_eq!(original["status"], "done");
        assert_eq!(original["replacement"], event["replacement"]);
        let next = b.wait(&json!({"id":event["replacement"]}));
        assert_eq!(next["profile"], "codex", "{next}");
        assert_eq!(next["retryOf"], job["id"]);
        assert_eq!(next["paths"], job["paths"]);
        assert_eq!(next["branch"], job["branch"]);
        assert_eq!(next["report"].as_str().unwrap().trim(), "kept", "{next}");
        if github {
            assert_eq!(next["github"]["phase"], "ready", "{next}");
            assert_eq!(original["github"]["number"], next["github"]["number"]);
            let calls = fs::read_to_string(b.base.join("gh-calls")).unwrap();
            for endpoint in ["issues", "pulls", "git/refs"] {
                assert_eq!(
                    calls
                        .lines()
                        .filter(|s| *s == format!("POST repos/test/repo/{endpoint}"))
                        .count(),
                    1
                );
            }
        }
    }
}

#[test]
fn github_limit_handoff_stops_before_launch_if_the_remote_branch_changed() {
    let mut b = github_bridge();
    let job = b.call(
        "spawn_agent",
        json!({"profile":"auto","task":"route-fixture",
        "candidates":["pi","codex"],"paths":["normal","untracked"]}),
    );
    let blocked = b.wait(&job);
    assert_eq!(blocked["github"]["phase"], "blocked", "{blocked}");
    // Simulate a concurrent push to the fixture remote only.
    let git = |args: &[&str]| {
        let output = Command::new("/usr/bin/git")
            .current_dir(b.base.join("remote.git"))
            .env_clear()
            .env("HOME", &b.base)
            .env("GIT_AUTHOR_NAME", "Test")
            .env("GIT_AUTHOR_EMAIL", "test@example.com")
            .env("GIT_COMMITTER_NAME", "Test")
            .env("GIT_COMMITTER_EMAIL", "test@example.com")
            .args(args)
            .output()
            .unwrap();
        assert!(
            output.status.success(),
            "{}",
            String::from_utf8_lossy(&output.stderr)
        );
        String::from_utf8(output.stdout).unwrap().trim().to_owned()
    };
    let reference = format!("refs/heads/{}", blocked["branch"].as_str().unwrap());
    let sha = blocked["github"]["sha"].as_str().unwrap();
    let new = git(&[
        "commit-tree",
        &format!("{sha}^{{tree}}"),
        "-p",
        sha,
        "-m",
        "Another change",
    ]);
    git(&["update-ref", &reference, &new, sha]);
    let before = fs::read_to_string(b.base.join("gh-calls")).unwrap();
    let change = decision(&mut b, &job);
    let next = b.wait(&json!({"id":change["remaining"][0]}));
    assert_eq!(next["status"], "failed", "{next}");
    assert_eq!(next["report"], "GitHub task changed before handoff");
    assert!(next["terminal"].is_null());
    assert_eq!(fs::read_to_string(b.base.join("gh-calls")).unwrap(), before);
}

#[test]
fn fixed_profiles_shortlists_and_second_limits_are_never_retried() {
    for settings in [
        json!({"profile":"pi"}),
        json!({"profile":"auto","candidates":["pi"]}),
        json!({"profile":"auto","candidates":["pi","codex"]}),
    ] {
        let mut b = Bridge::configured(false, &["pi", "codex"], Some("develop"));
        let mut args = settings.clone();
        args["task"] = json!("quota-task");
        let mut job = b.call("spawn_agent", args);
        let mut result = decision(&mut b, &job);
        if settings["candidates"] == json!(["pi", "codex"]) {
            assert_eq!(result["events"][0]["kind"], "handoff", "{result}");
            job = json!({"id":result["remaining"][0]});
            result = decision(&mut b, &job);
        }
        assert_eq!(result["events"][0]["kind"], "blocker", "{result}");
        assert!(b.call("get_result", job)["replacement"].is_null());
    }
}
