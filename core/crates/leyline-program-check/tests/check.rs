//! The program check: owner, write bits, links, ACLs and interpreters,
//! on programs made in `/tmp`, which every user can reach, when the test
//! runs. Moved from leyline-vault's `tests/bw.rs` with the rule.

use std::fs;
use std::os::unix::fs::PermissionsExt;
use std::path::{Path, PathBuf};

use leyline_program_check::{ProgramProblem, check_program};

#[test]
fn a_bw_that_other_users_can_change_is_refused() {
    // Decided on 2026-12-02 (Q4). /tmp is reachable by every user, so the
    // folder and file modes there matter.
    let dir = tempfile::Builder::new()
        .prefix("leyline-bw-check")
        .tempdir_in("/tmp")
        .expect("tempdir");
    let folder = dir.path().join("bin");
    fs::create_dir(&folder).expect("mkdir");
    let mode = |path: &Path, mode: u32| {
        fs::set_permissions(path, fs::Permissions::from_mode(mode)).expect("chmod");
    };
    mode(dir.path(), 0o755);
    mode(&folder, 0o755);
    let program = folder.join("bw");
    fs::write(&program, "#!/bin/sh\n").expect("write");
    mode(&program, 0o755);
    assert_eq!(check_program(&program), Ok(()));
    mode(&program, 0o775);
    assert_eq!(
        check_program(&program),
        Err(ProgramProblem::Unsafe),
        "group-writable file"
    );
    mode(&program, 0o757);
    assert_eq!(
        check_program(&program),
        Err(ProgramProblem::Unsafe),
        "world-writable file"
    );
    mode(&program, 0o755);
    mode(&folder, 0o777);
    assert_eq!(
        check_program(&program),
        Err(ProgramProblem::Unsafe),
        "writable folder"
    );
    mode(&folder, 0o755);
    // A link in a safe folder to a file in a writable one.
    let open = dir.path().join("open");
    fs::create_dir(&open).expect("mkdir");
    mode(&open, 0o777);
    let target = open.join("bw");
    fs::copy(&program, &target).expect("copy");
    mode(&target, 0o755);
    let link = folder.join("bw-link");
    std::os::unix::fs::symlink(&target, &link).expect("link");
    assert_eq!(
        check_program(&link),
        Err(ProgramProblem::Unsafe),
        "link target"
    );
    mode(&program, 0o644);
    assert_eq!(
        check_program(&program),
        Err(ProgramProblem::Unsafe),
        "not executable"
    );
    assert_eq!(
        check_program(Path::new("relative/bw")),
        Err(ProgramProblem::Unsafe)
    );
}

/// A folder in `/tmp`, which every user can reach, so modes and ACLs there
/// matter.
fn reachable_folder() -> tempfile::TempDir {
    let dir = tempfile::Builder::new()
        .prefix("leyline-bw-check")
        .tempdir_in("/tmp")
        .expect("tempdir");
    fs::set_permissions(dir.path(), fs::Permissions::from_mode(0o755)).expect("chmod");
    dir
}

fn program_in(folder: &Path, name: &str, text: &str) -> PathBuf {
    let path = folder.join(name);
    fs::write(&path, text).expect("write");
    fs::set_permissions(&path, fs::Permissions::from_mode(0o755)).expect("chmod");
    path
}

#[test]
fn the_interpreter_of_bw_is_checked_like_bw() {
    // Decided on 2026-12-02: `bw` runs with `node`, which must be as safe.
    let dir = reachable_folder();
    let bin = dir.path().join("bin");
    fs::create_dir(&bin).expect("mkdir");
    fs::set_permissions(&bin, fs::Permissions::from_mode(0o755)).expect("chmod");
    let open = dir.path().join("open");
    fs::create_dir(&open).expect("mkdir");
    fs::set_permissions(&open, fs::Permissions::from_mode(0o777)).expect("chmod");
    // An interpreter by its full path, in a folder anyone can write.
    let node = program_in(&open, "node", "#!/bin/sh\n");
    let bw = program_in(&bin, "bw", &format!("#!{}\n", node.display()));
    assert_eq!(check_program(&bw), Err(ProgramProblem::Unsafe));
    // Through `env`: the `node` beside `bw` is what `env` finds first.
    let bw = program_in(&bin, "bw", "#!/usr/bin/env node\n");
    let beside = program_in(&bin, "node", "#!/bin/sh\n");
    assert_eq!(check_program(&bw), Ok(()));
    fs::set_permissions(&beside, fs::Permissions::from_mode(0o775)).expect("chmod");
    assert_eq!(
        check_program(&bw),
        Err(ProgramProblem::Unsafe),
        "group-writable node beside bw"
    );
    fs::remove_file(&beside).expect("remove");
    // Nothing called `node` where `env` looks: refused, never guessed.
    let bw = program_in(&bin, "bw", "#!/usr/bin/env leyline-no-such-interpreter\n");
    assert_eq!(check_program(&bw), Err(ProgramProblem::Unsafe));
    // A program that is not a script has no interpreter to check.
    let binary = bin.join("binary");
    fs::copy("/bin/sh", &binary).expect("copy");
    assert_eq!(check_program(&binary), Ok(()));
}

#[cfg(target_os = "macos")]
fn chmod_acl(args: &[&str], path: &Path) {
    let status = std::process::Command::new("/bin/chmod")
        .args(args)
        .arg(path)
        .status()
        .expect("chmod");
    assert!(status.success());
}

#[cfg(target_os = "macos")]
#[test]
fn an_acl_that_lets_others_write_is_refused() {
    // Decided on 2026-12-02: mode bits are not the whole story on macOS.
    let dir = reachable_folder();
    let bin = dir.path().join("bin");
    fs::create_dir(&bin).expect("mkdir");
    fs::set_permissions(&bin, fs::Permissions::from_mode(0o755)).expect("chmod");
    let bw = program_in(&bin, "bw", "#!/bin/sh\n");
    assert_eq!(check_program(&bw), Ok(()));
    chmod_acl(&["+a", "user:nobody allow write,append"], &bw);
    assert_eq!(
        check_program(&bw),
        Err(ProgramProblem::Unsafe),
        "ACL on the file"
    );
    chmod_acl(&["-N"], &bw);
    assert_eq!(check_program(&bw), Ok(()));
    chmod_acl(&["+a", "user:nobody allow add_file,delete_child"], &bin);
    assert_eq!(
        check_program(&bw),
        Err(ProgramProblem::Unsafe),
        "ACL on the folder"
    );
    chmod_acl(&["-N"], &bin);
    // An entry that only denies changes nothing.
    chmod_acl(&["+a", "user:nobody deny write"], &bw);
    assert_eq!(check_program(&bw), Ok(()));
    chmod_acl(&["-N"], &bw);
    // A folder of mode 0700 hides what is below it, unless an ACL lets
    // others in.
    let private = dir.path().join("private");
    fs::create_dir(&private).expect("mkdir");
    fs::set_permissions(&private, fs::Permissions::from_mode(0o700)).expect("chmod");
    let open = private.join("open");
    fs::create_dir(&open).expect("mkdir");
    fs::set_permissions(&open, fs::Permissions::from_mode(0o777)).expect("chmod");
    let hidden = program_in(&open, "bw", "#!/bin/sh\n");
    assert_eq!(check_program(&hidden), Ok(()));
    chmod_acl(&["+a", "user:nobody allow search"], &private);
    assert_eq!(
        check_program(&hidden),
        Err(ProgramProblem::Unsafe),
        "an ACL lets others into the 0700 folder"
    );
    chmod_acl(&["-N"], &private);
}
