//! The check that other users of this computer cannot change a program
//! that Leyline starts: the `bw` program of a Vaultwarden vault and the
//! program its `#!` line runs ([ADR 0004](../../../../docs/adr/0004-secrets.md)).
//!
//! It is a crate of its own so that both sides apply one rule: the vault
//! helper (`leyline-vault`) before it starts `bw`, and the app (`leyline-ffi`)
//! before its settings suggest a path. It reads file metadata, ACLs and a
//! script's first line, holds no secret and never runs the program it
//! checks.

use std::fs;
use std::io::Read;
use std::os::unix::fs::PermissionsExt;
use std::path::{Path, PathBuf};
#[cfg(target_os = "macos")]
use std::process::{Command, Stdio};

/// Why a program was refused.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum ProgramProblem {
    /// Other users can change it, a folder on its path or its interpreter,
    /// or it is no executable file.
    Unsafe,
    /// It, or a folder on its path, cannot be read.
    Io(std::io::ErrorKind),
}

/// Checks a program before it is started, here the `bw` program (decided
/// on 2026-12-02):
/// other users must not be able to change it, or the program it runs
/// with. Both the path as given and the file it links to are checked, from
/// `/` down:
///
/// - every folder and the file are owned by this user or root;
/// - none can be written by its group or others, except a folder owned by
///   root with the sticky bit, such as `/tmp`;
/// - none has an access control list that lets anyone write it (macOS; on
///   Linux the group bits show the mask of a POSIX ACL, so the mode check
///   covers it);
/// - below a folder that its group and others cannot enter (no `x`, and
///   no ACL that lets anyone in), such as a home folder of mode 0700,
///   nothing is reachable by other users, so the write bits there are not
///   checked;
/// - the file is an executable regular file;
/// - if it is a script, its interpreter passes the same checks: the
///   program on its `#!` line, and for `/usr/bin/env name`, the `name` that
///   `env` finds in `bw`'s own `PATH` (its folder, then `/usr/bin:/bin`).
///
/// Leyline keeps no hash, so updates need no action (O4). The JavaScript
/// files `bw` loads are not checked.
///
/// # Errors
///
/// [`ProgramProblem::Unsafe`], or [`ProgramProblem::Io`] if it cannot be
/// read.
pub fn check_program(path: &Path) -> Result<(), ProgramProblem> {
    check_program_at(path, 0)
}

/// How many interpreters deep the check goes.
const MAX_INTERPRETERS: usize = 3;

fn check_program_at(path: &Path, depth: usize) -> Result<(), ProgramProblem> {
    if depth > MAX_INTERPRETERS {
        return Err(ProgramProblem::Unsafe);
    }
    let real = check_file_and_folders(path)?;
    if let Some(interpreter) = interpreter(path, &real)? {
        check_program_at(&interpreter, depth + 1)?;
    }
    Ok(())
}

/// Checks who owns and can change one program and its folders, and returns
/// the file it links to.
fn check_file_and_folders(path: &Path) -> Result<PathBuf, ProgramProblem> {
    use std::os::unix::fs::MetadataExt;
    if !path.is_absolute() {
        return Err(ProgramProblem::Unsafe);
    }
    let me = rustix::process::getuid().as_raw();
    let real = fs::canonicalize(path).map_err(|e| ProgramProblem::Io(e.kind()))?;
    let file = fs::metadata(&real).map_err(|e| ProgramProblem::Io(e.kind()))?;
    if !file.is_file() || file.permissions().mode() & 0o111 == 0 {
        return Err(ProgramProblem::Unsafe);
    }
    for start in [path, real.as_path()] {
        let mut chain: Vec<&Path> = start.ancestors().collect();
        chain.reverse();
        for (i, step) in chain.iter().enumerate() {
            // `symlink_metadata` for the path as given, so a link itself is
            // checked where it sits; its target is the second chain.
            let meta = if i + 1 == chain.len() {
                fs::symlink_metadata(step)
            } else {
                fs::metadata(step)
            }
            .map_err(|e| ProgramProblem::Io(e.kind()))?;
            let mode = meta.permissions().mode();
            if meta.uid() != me && meta.uid() != 0 {
                return Err(ProgramProblem::Unsafe);
            }
            let sticky_root = meta.is_dir() && mode & 0o1000 != 0 && meta.uid() == 0;
            let link = meta.file_type().is_symlink();
            if !link && mode & 0o022 != 0 && !sticky_root {
                return Err(ProgramProblem::Unsafe);
            }
            let acl = if link { Acl::default() } else { acl(step)? };
            if acl.lets_others_write && !sticky_root {
                return Err(ProgramProblem::Unsafe);
            }
            if meta.is_dir() && mode & 0o011 == 0 && !acl.lets_others_in {
                // Nobody else can enter: what is below is this user's.
                break;
            }
        }
    }
    Ok(real)
}

/// What an access control list allows others.
#[derive(Clone, Copy, Debug, Default)]
struct Acl {
    /// An `allow` entry with any permission that changes the file or
    /// folder.
    lets_others_write: bool,
    /// Any `allow` entry.
    lets_others_in: bool,
}

/// The permissions of a macOS ACL entry that change a file or folder.
#[cfg(target_os = "macos")]
const ACL_WRITES: &[&str] = &[
    "write",
    "append",
    "add_file",
    "add_subdirectory",
    "delete",
    "delete_child",
    "writeattr",
    "writeextattr",
    "writesecurity",
    "chown",
];

/// The ACL of `path`, from `/bin/ls -lde`: macOS keeps ACLs where `stat`
/// does not show them, and a library call would need unsafe code. Each
/// entry is a line `N: principal [inherited] allow|deny perm,perm`. An
/// output that cannot be read is treated as unsafe.
#[cfg(target_os = "macos")]
fn acl(path: &Path) -> Result<Acl, ProgramProblem> {
    let output = Command::new("/bin/ls")
        .env_clear()
        .env("LANG", "C")
        .arg("-lde")
        .arg("--")
        .arg(path)
        .stdin(Stdio::null())
        .stderr(Stdio::null())
        .output()
        .map_err(|e| ProgramProblem::Io(e.kind()))?;
    if !output.status.success() {
        return Err(ProgramProblem::Unsafe);
    }
    let text = String::from_utf8(output.stdout).map_err(|_| ProgramProblem::Unsafe)?;
    parse_acl(&text)
}

#[cfg(target_os = "macos")]
fn parse_acl(text: &str) -> Result<Acl, ProgramProblem> {
    let mut acl = Acl::default();
    for line in text.lines().skip(1) {
        let line = line.trim();
        if line.is_empty() {
            continue;
        }
        let (number, entry) = line.split_once(": ").ok_or(ProgramProblem::Unsafe)?;
        if number.is_empty() || !number.bytes().all(|b| b.is_ascii_digit()) {
            return Err(ProgramProblem::Unsafe);
        }
        let words: Vec<&str> = entry.split_whitespace().collect();
        let (kind, perms) = match words.as_slice() {
            [_, kind, perms] | [_, "inherited", kind, perms] => (*kind, *perms),
            _ => return Err(ProgramProblem::Unsafe),
        };
        match kind {
            "deny" => {}
            "allow" => {
                acl.lets_others_in = true;
                if perms.split(',').any(|p| ACL_WRITES.contains(&p)) {
                    acl.lets_others_write = true;
                }
            }
            _ => return Err(ProgramProblem::Unsafe),
        }
    }
    Ok(acl)
}

/// On Linux the group bits of a file with a POSIX ACL show its mask, so a
/// named entry can never allow more than the mode check sees.
#[cfg(not(target_os = "macos"))]
#[allow(clippy::unnecessary_wraps)]
fn acl(_: &Path) -> Result<Acl, ProgramProblem> {
    Ok(Acl::default())
}

/// The interpreter a script runs with: the program on its `#!` line, or
/// for `env`, the program `env` finds in `bw`'s `PATH`. `None` for a
/// program that is not a script.
fn interpreter(given: &Path, real: &Path) -> Result<Option<PathBuf>, ProgramProblem> {
    let mut head = [0u8; 256];
    let mut file = fs::File::open(real).map_err(|e| ProgramProblem::Io(e.kind()))?;
    let n = file
        .read(&mut head)
        .map_err(|e| ProgramProblem::Io(e.kind()))?;
    let head = &head[..n];
    let Some(line) = head.strip_prefix(b"#!") else {
        return Ok(None);
    };
    let line = line.split(|&b| b == b'\n').next().unwrap_or_default();
    if line.len() + 2 == head.len() && n == 256 {
        // The `#!` line is longer than what was read.
        return Err(ProgramProblem::Unsafe);
    }
    let line = std::str::from_utf8(line).map_err(|_| ProgramProblem::Unsafe)?;
    let mut words = line.split_whitespace();
    let program = PathBuf::from(words.next().ok_or(ProgramProblem::Unsafe)?);
    if program.file_name().and_then(|n| n.to_str()) != Some("env") {
        return Ok(Some(program));
    }
    // `env` itself must be safe, and so must what it starts.
    check_file_and_folders(&program)?;
    let name = words
        .find(|w| !w.starts_with('-'))
        .ok_or(ProgramProblem::Unsafe)?;
    if name.contains('/') {
        return Ok(Some(PathBuf::from(name)));
    }
    let folders = given
        .parent()
        .into_iter()
        .chain([Path::new("/usr/bin"), Path::new("/bin")]);
    for folder in folders {
        let candidate = folder.join(name);
        if candidate.is_file() {
            return Ok(Some(candidate));
        }
    }
    Err(ProgramProblem::Unsafe)
}

#[cfg(all(test, target_os = "macos"))]
mod acl_tests {
    use super::parse_acl;

    #[test]
    fn acl_entries_are_read_and_unknown_lines_refused() {
        let head = "drwx------@ 3 someone  staff  96 Dec  2 23:44 /tmp/x\n";
        let acl = parse_acl(&format!("{head} 0: group:everyone deny delete\n")).expect("ok");
        assert!(!acl.lets_others_in && !acl.lets_others_write);
        let acl = parse_acl(&format!(
            "{head} 0: user:nobody inherited allow list,search\n"
        ))
        .expect("ok");
        assert!(acl.lets_others_in && !acl.lets_others_write);
        let acl = parse_acl(&format!("{head} 0: user:nobody allow read,add_file\n")).expect("ok");
        assert!(acl.lets_others_write);
        assert!(parse_acl(&format!("{head} something else\n")).is_err());
        assert!(parse_acl(&format!("{head} 0: user:nobody permit write\n")).is_err());
    }
}
