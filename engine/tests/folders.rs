// Exercise the same listing code on macOS, where --bridge is Linux-only.
#[path = "../src/remote/folders.rs"]
mod folders;

use serde_json::{Value, json};
use std::{
    fs,
    os::unix::fs::{DirBuilderExt, symlink},
    path::PathBuf,
};

struct Home(PathBuf);

impl Home {
    fn new(label: &str) -> Self {
        let path =
            std::env::temp_dir().join(format!("nekyia-folders-{}-{label}", std::process::id()));
        fs::DirBuilder::new().mode(0o700).create(&path).unwrap();
        Self(path.canonicalize().unwrap())
    }

    fn list(&self, spec: Value) -> Value {
        let bytes = folders::list(&spec, self.0.to_str()).unwrap();
        assert!(bytes.len() <= 64 * 1024);
        serde_json::from_slice(&bytes).unwrap()
    }
}

impl Drop for Home {
    fn drop(&mut self) {
        fs::remove_dir_all(&self.0).unwrap();
    }
}

#[test]
fn home_children_and_parent_are_literal_directories() {
    let home = Home::new("navigation");
    let name = "Задачи $(echo hi) '🧑‍💻'";
    let child = home.0.join(name);
    fs::create_dir(&child).unwrap();
    fs::create_dir(home.0.join(".hidden")).unwrap();
    fs::create_dir(home.0.join("bad\nname")).unwrap();
    fs::write(home.0.join("file"), []).unwrap();
    symlink(&child, home.0.join("link")).unwrap();
    symlink("missing", home.0.join("broken")).unwrap();

    let initial = home.list(json!({}));
    assert_eq!(
        initial,
        json!({"path":home.0, "names":[".hidden",name], "truncated":false})
    );
    assert_eq!(
        home.list(json!({"path":child})),
        json!({"path":child, "names":[], "truncated":false})
    );
    assert_eq!(home.list(json!({"path":child.join("..")})), initial);
    assert!(!home.0.join(".nekyia-preview").exists());
}

#[test]
fn malformed_paths_never_fall_back_to_home() {
    let home = Home::new("errors");
    fs::write(home.0.join("file"), []).unwrap();
    assert!(folders::list(&json!({}), None).is_err());
    assert!(folders::list(&json!({}), Some("relative")).is_err());
    for path in json!([
        null,
        3,
        "",
        "..",
        "~/here",
        "/bad\nname",
        home.0.join("file"),
        home.0.join("absent")
    ])
    .as_array()
    .unwrap()
    {
        assert!(folders::list(&json!({"path":path}), home.0.to_str()).is_err());
    }
}

#[test]
fn truncation_requires_an_extra_directory() {
    let home = Home::new("count");
    for i in 0..512 {
        fs::create_dir(home.0.join(i.to_string())).unwrap();
    }
    fs::write(home.0.join("file"), []).unwrap();
    assert_eq!(home.list(json!({}))["truncated"], false);
    fs::create_dir(home.0.join("extra")).unwrap();
    let response = home.list(json!({}));
    assert_eq!(response["truncated"], true);
    assert_eq!(response["names"].as_array().unwrap().len(), 512);
}

#[test]
fn escaped_json_is_bounded_without_cutting_a_name() {
    let home = Home::new("bytes");
    let suffix = "\"\\".repeat(100);
    for i in 0..200 {
        fs::create_dir(home.0.join(format!("{i}{suffix}"))).unwrap();
    }
    let response = home.list(json!({}));
    let names = response["names"].as_array().unwrap();
    assert_eq!(response["truncated"], true);
    assert!(!names.is_empty() && names.len() < 200);
    assert!(
        names
            .iter()
            .all(|name| name.as_str().unwrap().ends_with(&suffix))
    );
}
