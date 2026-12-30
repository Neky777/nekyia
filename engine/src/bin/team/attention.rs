//! Visible terminal content is untrusted. It can suggest an inspection, never
//! authorize a retry, stop, input, quota cooldown or change to the job status.
//! Retain only a fingerprint in the guard and an allowlisted hint in the job.
use super::*;
use std::hash::{DefaultHasher, Hash, Hasher};

const INTERVAL: Duration = Duration::from_secs(3);
const QUIET: Duration = Duration::from_secs(300);

fn prompt(text: &str) -> Option<&'static str> {
    let has = |s: &str| text.contains(s);
    if (has("select login method") && (has("claude account") || has("anthropic console")))
        || (has("sign in with chatgpt") && (has("api key") || has("device code")))
        || (has("open this url") && has("paste code here"))
        || (has("not logged in") && (has("/login") || has("auth login")))
        || (has("authentication required") && (has("sign in") || has("log in")))
    {
        Some("login")
    } else if (has("choose the text style") && (has("/theme") || has("auto (match terminal)")))
        || (has("let's get started") && has("choose a theme"))
    {
        Some("setup")
    } else if ((has("do you trust") || has("trust this folder") || has("trust the files"))
        && (has("yes, i trust") || has("yes, proceed") || has("enter to confirm")))
        || ((has("allow once") || has("allow always")) && (has("reject") || has("deny")))
        || ((has("would you like to run") || has("do you want to proceed"))
            && (has("yes, proceed") || has("esc to cancel")))
    {
        Some("permission")
    } else if ((has("usage limit") || has("you've hit your limit") || has("rate limit reached"))
        && (has("resets") || has("try again") || has("upgrade")))
        || (has("quota exceeded") && (has("retry") || has("billing")))
    {
        Some("possible_limit")
    } else {
        None
    }
}

// Ignore common repaint noise. Timers, cursors, animated braille spinners
// and progress bars alone must not keep a silent worker looking productive.
fn signature(frame: &Value) -> (u64, Option<&'static str>) {
    let mut hash = DefaultHasher::new();
    let mut text = String::new();
    for line in frame["lines"].as_array().into_iter().flatten() {
        let row = line["text"].as_str().unwrap_or_default();
        text.push_str(row);
        text.push(' ');
        for word in row.split_whitespace() {
            let word = word.trim_matches(|c: char| !c.is_alphanumeric());
            if word.is_empty() || word.starts_with(|c: char| c.is_ascii_digit()) {
                continue;
            }
            word.hash(&mut hash);
        }
    }
    (hash.finish(), prompt(&text.to_ascii_lowercase()))
}

pub(super) struct Monitor {
    next: Instant,
    changed: Instant,
    last: Option<u64>,
    candidate: Option<&'static str>,
}

impl Monitor {
    pub(super) fn new(now: Instant) -> Self {
        Self {
            next: now,
            changed: now,
            last: None,
            candidate: None,
        }
    }

    fn observe(&mut self, now: Instant, frame: &Value) -> Option<&'static str> {
        let (hash, hint) = signature(frame);
        if self.last.replace(hash) != Some(hash) {
            self.changed = now;
        }
        let previous = self.candidate;
        self.candidate = hint;
        if hint.is_some() && hint == previous {
            hint
        } else if now.duration_since(self.changed) >= QUIET {
            Some("quiet")
        } else {
            None
        }
    }

    pub(super) fn poll(&mut self, holder: &mut Holder<'_>, state: &Path, row: &mut Value) {
        let now = Instant::now();
        if !holder.extended || row["status"] != "running" || !row["blocker"].is_null() {
            *self = Self::new(now);
            return;
        }
        if now < self.next {
            return;
        }
        self.next = now + INTERVAL;
        let request = FrameRequest::default();
        let Ok(frame) = query_frame(&mut holder.control, request) else {
            return;
        };
        if !valid_frame(&frame, request) {
            return;
        }
        let hint = self.observe(now, &frame);
        if row["terminalHint"].as_str() == hint {
            return;
        }
        clear(row);
        if let Some(hint) = hint {
            row["terminalHint"] = json!(hint);
            row["hintAt"] = json!(nekyia_session::team_space::now());
        }
        let _ = jobs::save(state, row);
    }
}

pub(crate) fn clear(row: &mut Value) {
    if let Some(fields) = row.as_object_mut() {
        fields.remove("terminalHint");
        fields.remove("hintAt");
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn frame(text: &str) -> Value {
        json!({"lines":[{"text":text}]})
    }

    #[test]
    fn require_stable_specific_prompts_and_clear_as_soon_as_work_resumes() {
        let t = Instant::now();
        for (text, hint) in [
            (
                "Let's get started. Choose the text style that looks best with your terminal. Auto (match terminal)",
                "setup",
            ),
            (
                "Select login method: Claude account with subscription | Anthropic Console account",
                "login",
            ),
            ("Sign in with ChatGPT or provide an API key", "login"),
            (
                "Permission required: Allow once | Allow always | Reject",
                "permission",
            ),
            ("You've hit your limit · resets 2am", "possible_limit"),
        ] {
            let mut m = Monitor::new(t);
            assert_eq!(m.observe(t, &frame(text)), None);
            assert_eq!(m.observe(t + INTERVAL, &frame(text)), Some(hint));
            assert_eq!(
                m.observe(
                    t + INTERVAL,
                    &frame("Testing login /theme rate limit permission")
                ),
                None
            );
        }
    }

    #[test]
    fn spinner_is_quiet_but_real_output_resets_the_clock() {
        let t = Instant::now();
        let mut m = Monitor::new(t);
        for (s, text, expected) in [
            (0, "⠹ Thinking 2s", None),
            (299, "⡆ Thinking 4m 59s", None),
            (300, "⠙ Thinking 5m 00s", Some("quiet")),
            (301, "Reading src/main.rs", None),
            (599, "Writing tests", None),
        ] {
            assert_eq!(
                m.observe(t + Duration::from_secs(s), &frame(text)),
                expected
            );
        }
    }
}
