//! The only place in the core that starts git (ADR 0025, sections 1 and 2).
//!
//! Every call gets a cleared environment plus a fixed list, the same `-c`
//! switches, `--git-dir` and `--work-tree`, and arguments that the core
//! built. Before git starts, the arguments are checked against section 7:
//! a call with a forbidden argument is refused, and never reaches git.

use std::ffi::{OsStr, OsString};
use std::io::{Read, Write};
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::sync::Mutex;

use super::GitError;

/// The most bytes read from git's standard output for one call. More stops
/// the call: no answer the core asks for is this large.
pub(crate) const MAX_OUTPUT: usize = 64 * 1024 * 1024;

/// The most bytes kept of git's error output.
const MAX_ERRORS: usize = 64 * 1024;

/// The subcommands the core runs. Anything else is refused.
const SUBCOMMANDS: &[&str] = &[
    "add",
    "cat-file",
    "check-attr",
    "commit",
    "config",
    "diff",
    "diff-tree",
    "fetch",
    "log",
    "ls-files",
    "merge",
    "merge-base",
    "push",
    "rev-list",
    "rev-parse",
    "rm",
    "status",
    "symbolic-ref",
];

/// Arguments that ADR 0025, section 7, never allows, in any subcommand:
/// force pushes, deletes and mirrors, hard resets, resolving a conflict by
/// a strategy, and rewriting a commit.
const NEVER: &[&str] = &[
    "--force",
    "-f",
    "--force-if-includes",
    "--delete",
    "-d",
    "-D",
    "--mirror",
    "--hard",
    "--amend",
    "--prune",
    "-X",
    "--onto",
    "--autostash",
    "--rebase",
];

/// Prefixes of arguments that section 7 never allows.
const NEVER_PREFIX: &[&str] = &[
    "--force-with-lease",
    "--strategy",
    "--strategy-option",
    "-X",
    "--rebase=",
];

/// Subcommands that section 7 never allows; not on [`SUBCOMMANDS`] either,
/// listed so the test can name them.
pub(crate) const NEVER_SUBCOMMANDS: &[&str] = &[
    "reset",
    "checkout",
    "restore",
    "clean",
    "stash",
    "rebase",
    "cherry-pick",
    "revert",
    "filter-branch",
    "update-ref",
    "branch",
    "tag",
    "switch",
    "pull",
    "clone",
    "submodule",
    "gc",
];

/// The argument that makes a call forbidden, if any. `sub` is the
/// subcommand; `args` are its arguments. Paths after `--` are data, not
/// arguments, and are not looked at.
pub(crate) fn refused_argument(sub: &str, args: &[OsString]) -> Option<String> {
    if !SUBCOMMANDS.contains(&sub) || NEVER_SUBCOMMANDS.contains(&sub) {
        return Some(sub.to_owned());
    }
    for arg in args {
        let Some(arg) = arg.to_str() else {
            return Some(arg.to_string_lossy().into_owned());
        };
        if arg == "--" {
            break;
        }
        if NEVER.contains(&arg) || NEVER_PREFIX.iter().any(|p| arg.starts_with(p)) {
            return Some(arg.to_owned());
        }
        // A `+` refspec forces; an empty source deletes.
        if sub == "push" && !arg.starts_with('-') && (arg.starts_with('+') || arg.starts_with(':'))
        {
            return Some(arg.to_owned());
        }
        // `-s` chooses a merge strategy; elsewhere (`cat-file -s`) it does
        // not.
        if sub == "merge" && arg.starts_with("-s") {
            return Some(arg.to_owned());
        }
    }
    None
}

/// The program and the repository that every call goes to.
#[derive(Debug)]
pub(crate) struct Runner {
    git: PathBuf,
    work_tree: PathBuf,
    git_dir: PathBuf,
    log: Mutex<Vec<Vec<String>>>,
}

/// One call: the subcommand, its arguments, and what it needs.
pub(crate) struct Call<'a> {
    pub(crate) sub: &'a str,
    pub(crate) args: Vec<OsString>,
    /// `GIT_SSH_COMMAND` for a call that reaches a remote; other calls get
    /// `false`, so nothing can start SSH.
    pub(crate) ssh: Option<String>,
    /// `-c` switches for this call only, such as the author.
    pub(crate) config: Vec<String>,
    pub(crate) stdin: Option<Vec<u8>>,
    pub(crate) limit: usize,
}

impl<'a> Call<'a> {
    pub(crate) fn new<I, S>(sub: &'a str, args: I) -> Call<'a>
    where
        I: IntoIterator<Item = S>,
        S: AsRef<OsStr>,
    {
        Call {
            sub,
            args: args.into_iter().map(|a| a.as_ref().to_owned()).collect(),
            ssh: None,
            config: Vec::new(),
            stdin: None,
            limit: MAX_OUTPUT,
        }
    }
}

/// What git gave back.
#[derive(Debug)]
pub(crate) struct Output {
    /// The exit code, `None` if git was killed by a signal.
    pub(crate) code: Option<i32>,
    pub(crate) stdout: Vec<u8>,
    pub(crate) stderr: String,
}

impl Output {
    pub(crate) fn ok(&self) -> bool {
        self.code == Some(0)
    }

    pub(crate) fn text(&self) -> String {
        String::from_utf8_lossy(&self.stdout).into_owned()
    }

    /// The call as an error, with git's own words.
    pub(crate) fn failed(&self) -> GitError {
        if self.stderr.contains("detected dubious ownership") {
            return GitError::NotSafe;
        }
        GitError::Failed {
            message: self.message(),
        }
    }

    /// Git's error output, trimmed and short, for a person to read.
    pub(crate) fn message(&self) -> String {
        let text = self.stderr.trim();
        let mut lines: Vec<&str> = text.lines().filter(|l| !l.trim().is_empty()).collect();
        if lines.len() > 20 {
            lines.drain(..lines.len() - 20);
        }
        lines.join("\n")
    }
}

/// The environment of every call, after it is cleared (ADR 0025,
/// section 2). `HOME` is not set: no file in it is read.
fn fixed_environment() -> Vec<(&'static str, &'static str)> {
    vec![
        ("PATH", "/usr/bin:/bin"),
        ("LC_ALL", "C"),
        ("LANG", "C"),
        ("GIT_CONFIG_NOSYSTEM", "1"),
        ("GIT_CONFIG_GLOBAL", "/dev/null"),
        ("GIT_CONFIG_SYSTEM", "/dev/null"),
        ("GIT_TERMINAL_PROMPT", "0"),
        ("GIT_EDITOR", "true"),
        ("GIT_SEQUENCE_EDITOR", "true"),
        ("GIT_PAGER", "cat"),
        ("PAGER", "cat"),
        // Only SSH reaches a remote; HTTPS waits for Leyline's credential
        // helper (core/docs/git.md#credentials).
        ("GIT_ALLOW_PROTOCOL", "ssh"),
        // A partial clone would fetch missing objects from its remote while
        // reading, outside a pull.
        ("GIT_NO_LAZY_FETCH", "1"),
        ("GIT_NO_REPLACE_OBJECTS", "1"),
        ("GIT_OPTIONAL_LOCKS", "0"),
        ("GIT_ADVICE", "0"),
        // Paths are paths, never patterns.
        ("GIT_LITERAL_PATHSPECS", "1"),
    ]
}

/// The `-c` switches of every call (ADR 0025, section 2).
const SWITCHES: &[&str] = &[
    "core.hooksPath=/dev/null",
    "core.fsmonitor=false",
    "core.attributesFile=/dev/null",
    "core.askPass=",
    "core.symlinks=false",
    "core.pager=cat",
    "ssh.variant=ssh",
    "submodule.recurse=false",
    "fetch.recurseSubmodules=false",
    "push.recurseSubmodules=no",
    "credential.helper=",
    "http.followRedirects=false",
    "merge.conflictStyle=merge",
    "commit.gpgSign=false",
    "tag.gpgSign=false",
    "gc.auto=0",
    "maintenance.auto=false",
    "color.ui=false",
    "user.useConfigOnly=true",
];

impl Runner {
    pub(crate) fn new(git: &Path, work_tree: &Path) -> Runner {
        Runner {
            git: git.to_owned(),
            work_tree: work_tree.to_owned(),
            git_dir: work_tree.join(".git"),
            log: Mutex::new(Vec::new()),
        }
    }

    /// The arguments of every call so far, in order, as text.
    pub(crate) fn log(&self) -> Vec<Vec<String>> {
        self.log.lock().map_or_else(|_| Vec::new(), |l| l.clone())
    }

    /// Runs one call in the repository.
    pub(crate) fn run(&self, call: Call<'_>) -> Result<Output, GitError> {
        if let Some(argument) = refused_argument(call.sub, &call.args) {
            debug_assert!(false, "the core built a forbidden git call: {argument}");
            return Err(GitError::Forbidden { argument });
        }
        let mut full: Vec<OsString> = Vec::new();
        let mut git_dir = OsString::from("--git-dir=");
        git_dir.push(&self.git_dir);
        let mut work_tree = OsString::from("--work-tree=");
        work_tree.push(&self.work_tree);
        full.push(git_dir);
        full.push(work_tree);
        for switch in SWITCHES
            .iter()
            .copied()
            .map(str::to_owned)
            .chain(call.config)
        {
            full.push("-c".into());
            full.push(switch.into());
        }
        full.push(call.sub.into());
        full.extend(call.args);
        if let Ok(mut log) = self.log.lock() {
            log.push(
                full.iter()
                    .map(|a| a.to_string_lossy().into_owned())
                    .collect(),
            );
        }
        let ssh = call.ssh.unwrap_or_else(|| "false".to_owned());
        spawn(&self.git, &full, Some(&ssh), call.stdin, call.limit)
    }
}

/// Runs `git --version` with the same cleared environment.
pub(crate) fn version(git: &Path) -> Result<Output, GitError> {
    spawn(
        git,
        &[OsString::from("--version")],
        Some("false"),
        None,
        64 * 1024,
    )
}

/// Starts `program` with `args` in the fixed environment, and reads its
/// output up to `limit` bytes.
pub(crate) fn spawn(
    program: &Path,
    args: &[OsString],
    ssh: Option<&str>,
    stdin: Option<Vec<u8>>,
    limit: usize,
) -> Result<Output, GitError> {
    let mut command = Command::new(program);
    command
        .args(args)
        .env_clear()
        .envs(fixed_environment())
        .current_dir("/")
        .stdin(if stdin.is_some() {
            Stdio::piped()
        } else {
            Stdio::null()
        })
        .stdout(Stdio::piped())
        .stderr(Stdio::piped());
    if let Some(ssh) = ssh {
        command.env("GIT_SSH_COMMAND", ssh);
        // The agent that holds the key: the only variable taken from the
        // app's own environment, and only its socket's path.
        if ssh != "false"
            && let Some(socket) = std::env::var_os("SSH_AUTH_SOCK")
        {
            command.env("SSH_AUTH_SOCK", socket);
        }
    }
    let mut child = command.spawn().map_err(|e| GitError::Program {
        message: e.to_string(),
    })?;
    let writer = match (child.stdin.take(), stdin) {
        (Some(mut pipe), Some(bytes)) => Some(std::thread::spawn(move || {
            let _ = pipe.write_all(&bytes);
        })),
        _ => None,
    };
    let errors = child.stderr.take().map(|pipe| {
        std::thread::spawn(move || {
            // Read to the end, so git never waits on a full pipe, and keep
            // the start.
            let mut pipe = pipe;
            let mut kept = Vec::new();
            let mut buffer = [0u8; 8192];
            while let Ok(n) = pipe.read(&mut buffer) {
                if n == 0 {
                    break;
                }
                let room = MAX_ERRORS.saturating_sub(kept.len());
                kept.extend_from_slice(&buffer[..n.min(room)]);
            }
            kept
        })
    });
    let mut stdout = Vec::new();
    let mut too_much = false;
    if let Some(pipe) = child.stdout.take() {
        let mut limited = pipe.take(limit as u64 + 1);
        let _ = limited.read_to_end(&mut stdout);
        if stdout.len() > limit {
            too_much = true;
            let _ = child.kill();
        }
    }
    let status = child.wait().map_err(|e| GitError::Program {
        message: e.to_string(),
    })?;
    if let Some(writer) = writer {
        let _ = writer.join();
    }
    let stderr = errors
        .and_then(|e| e.join().ok())
        .map_or_else(String::new, |bytes| {
            String::from_utf8_lossy(&bytes).into_owned()
        });
    if too_much {
        return Err(GitError::Failed {
            message: "git gave more output than Leyline reads".to_owned(),
        });
    }
    Ok(Output {
        code: status.code(),
        stdout,
        stderr,
    })
}
