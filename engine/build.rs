use std::{env, path::PathBuf};

fn main() {
    println!("cargo:rerun-if-changed=build.rs");
    if env::var_os("CARGO_FEATURE_ICHOR").is_none() {
        return;
    }
    println!("cargo:rerun-if-env-changed=ICHOR_LIB_DIR");
    let dir = PathBuf::from(
        env::var_os("ICHOR_LIB_DIR")
            .expect("set ICHOR_LIB_DIR to the target's libichor.a directory"),
    );
    let archive = dir.join("libichor.a");
    assert!(archive.is_file(), "missing {}", archive.display());
    println!("cargo:rerun-if-changed={}", archive.display());
    println!(
        "cargo:rustc-link-search=native={}",
        dir.canonicalize().unwrap().display()
    );
}
