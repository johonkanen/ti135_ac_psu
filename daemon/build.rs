//! The commit psud is built from, for the face panel: PSUD_GIT_HASH (7 digits, "unknown" outside git) and
//! PSUD_GIT_DIRTY ("1" when tracked files differ from it).

use std::process::Command;

fn git(args: &[&str]) -> Option<String> {
    let out = Command::new("git").args(args).output().ok()?;
    out.status.success().then(|| String::from_utf8_lossy(&out.stdout).trim().to_string())
}

fn main() {
    let hash = git(&["rev-parse", "--short=7", "HEAD"]).unwrap_or_else(|| "unknown".into());
    let dirty = git(&["status", "--porcelain", "--untracked-files=no", "--ignore-submodules=untracked"])
        .is_some_and(|s| !s.is_empty());
    println!("cargo:rustc-env=PSUD_GIT_HASH={hash}");
    println!("cargo:rustc-env=PSUD_GIT_DIRTY={}", if dirty { "1" } else { "0" });
    if let Some(dir) = git(&["rev-parse", "--absolute-git-dir"]) {
        for f in ["HEAD", "index", "logs/HEAD"] {
            println!("cargo:rerun-if-changed={dir}/{f}");
        }
    }
    println!("cargo:rerun-if-changed=src");
}
