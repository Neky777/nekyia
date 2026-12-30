use super::Result;
use serde_json::{Value, json};
use std::{
    fs::{self, OpenOptions},
    io::Write,
    os::unix::fs::OpenOptionsExt,
    path::Path,
};

fn review_url(source: &str) -> Result<String> {
    const INVALID: &str = "Expected a public GitHub repository, tree or SKILL.md URL";
    let tail = source
        .strip_prefix("https://github.com/")
        .ok_or(INVALID)?
        .trim_end_matches('/');
    let parts: Vec<_> = tail.split('/').collect();
    if tail.len() > 640
        || parts.iter().any(|part| {
            part.is_empty()
                || part.starts_with('.')
                || part.len() > 120
                || !part
                    .bytes()
                    .all(|b| b.is_ascii_alphanumeric() || b"-_.".contains(&b))
        })
        || !matches!(
            parts.as_slice(),
            [_, _] | [_, _, "tree", _, ..] | [_, _, "blob", _, .., "SKILL.md"]
        )
    {
        return Err(INVALID);
    }
    Ok(format!("https://skills.nekyia.invalid/{tail}"))
}

// The desktop already watches this private, per-project directory. Atomically
// offer one link without overwriting a pending request or touching a project.
fn queue(link: &str) -> Option<()> {
    let canvas = nekyia_session::library::canvas()?;
    let dir = Path::new(canvas["env"]["NEKYIA_CANVAS_DIR"].as_str()?);
    let tmp = dir.join(format!(".skill-tmp-{}", std::process::id()));
    let mut f = OpenOptions::new()
        .write(true)
        .create_new(true)
        .mode(0o600)
        .open(&tmp)
        .ok()?;
    let queued = f
        .write_all(link.as_bytes())
        .and_then(|_| fs::hard_link(&tmp, dir.join(".skill-review-v1")));
    let _ = fs::remove_file(tmp);
    queued.ok()
}

pub(super) fn request(args: &Value) -> Result<Value> {
    let url = review_url(args["url"].as_str().ok_or("Missing GitHub URL")?)?;
    Ok(json!({"review_url":url,"queued":queue(&url).is_some(),
        "status":"awaiting_user_review",
        "message":"Show the user this clickable review_url. Nothing was installed. Only the user can confirm in NEKYIA."}))
}

#[test]
fn review_is_a_link_only() {
    assert_eq!(
        review_url("https://github.com/org/repo/tree/main/a").unwrap(),
        "https://skills.nekyia.invalid/org/repo/tree/main/a"
    );
    for input in [
        "file:///tmp/x",
        "https://github.com/x/y?secret",
        "https://github.com/x/y/tree/main/../any",
        "https://github.com.evil/x/y",
        "https://github.com/a/b/blob/main/config",
    ] {
        assert!(review_url(input).is_err());
    }
}
