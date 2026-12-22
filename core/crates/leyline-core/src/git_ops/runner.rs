//! The only place in the core that starts git (ADR 0025, sections 1 and 2).
//!
//! Every call gets a cleared environment plus a fixed list, the same `-c`
//! switches, `--git-dir` and `--work-tree`, and arguments that the core
//! built. Before git starts, the arguments are checked against section 7:
//! a call with a forbidden argument is refused, and never reaches git.

use std::ffi::{OsStr, OsString};
use std::io::{Read, Write};
use std::os::unix::process::CommandExt;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

use rustix::process::{Pid, Signal, kill_process_group};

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
    "init",
    "log",
    "ls-files",
    "ls-remote",
    "ls-tree",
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

/// The options the core passes, for each subcommand. An argument before
/// `--` that starts with `-` and is not here is refused, so a name read
/// from the repository can never become an option. Values that the core
/// computes are checked by [`allowed_value`].
const OPTIONS: &[(&str, &[&str])] = &[
    ("add", &["--all"]),
    ("cat-file", &["-s"]),
    ("check-attr", &["-z"]),
    (
        "commit",
        &[
            "--no-verify",
            "--no-gpg-sign",
            "--cleanup=strip",
            "--file=-",
            "--only",
            "--no-edit",
        ],
    ),
    ("config", &["--local", "--list", "--no-includes", "-z"]),
    (
        "diff",
        &[
            "--no-ext-diff",
            "--no-textconv",
            "--no-renames",
            "--name-status",
            "--name-only",
            "-z",
            "--cached",
        ],
    ),
    (
        "diff-tree",
        &[
            "-r",
            "-M",
            "--name-status",
            "-z",
            "--no-ext-diff",
            "--no-textconv",
            "--no-commit-id",
        ],
    ),
    (
        "fetch",
        &[
            "--no-tags",
            "--no-recurse-submodules",
            "--no-write-fetch-head",
            "--quiet",
            "--refmap=",
        ],
    ),
    (
        "log",
        &[
            "--no-ext-diff",
            "--no-textconv",
            "--no-color",
            "--follow",
            "-M",
            "--topo-order",
            "--no-renames",
            "--diff-merges=combined",
            "--format=",
            "--name-status",
            "-z",
            "--format=%x00%H",
            super::parse::COMMIT_FORMAT,
        ],
    ),
    // A new repository: no template, so no sample hooks or other files
    // from the git installation, and the branch named here (ADR 0030).
    ("init", &["-q", "--template=", "--initial-branch=main"]),
    ("ls-files", &["-u", "-z"]),
    ("ls-remote", &["--symref"]),
    ("ls-tree", &["-r", "-z", "-l", "--full-tree"]),
    (
        "merge",
        &[
            "--no-edit",
            "--no-gpg-sign",
            "--no-verify",
            "--no-ff",
            "--no-log",
            "--no-stat",
            "--no-autostash",
            "--ff-only",
            "--abort",
        ],
    ),
    ("merge-base", &["--is-ancestor"]),
    (
        "push",
        &[
            "--porcelain",
            "--no-verify",
            "--recurse-submodules=no",
            "--no-follow-tags",
        ],
    ),
    ("rev-list", &["--count"]),
    ("rev-parse", &["--verify", "-q", "--symbolic-full-name"]),
    ("rm", &["-q", "--ignore-unmatch"]),
    (
        "status",
        &[
            "--porcelain=v2",
            "-z",
            "--branch",
            "--untracked-files=all",
            "--no-renames",
            "--ignore-submodules=all",
        ],
    ),
    ("symbolic-ref", &["-q"]),
];

/// Options with a value that the core computes: a count, or a commit.
fn allowed_value(sub: &str, arg: &str) -> bool {
    let digits = |v: &str| !v.is_empty() && v.bytes().all(|b| b.is_ascii_digit());
    let hex = |v: &str| !v.is_empty() && v.bytes().all(|b| b.is_ascii_hexdigit());
    match sub {
        "log" => arg.strip_prefix("--max-count=").is_some_and(digits),
        "check-attr" => arg.strip_prefix("--source=").is_some_and(hex),
        _ => false,
    }
}

fn allowed_option(sub: &str, arg: &str) -> bool {
    OPTIONS
        .iter()
        .find(|(s, _)| *s == sub)
        .is_some_and(|(_, list)| list.contains(&arg))
        || allowed_value(sub, arg)
}

/// The argument that makes a call forbidden, if any. `sub` is the
/// subcommand; `args` are its arguments. Before `--`, an argument that
/// starts with `-` must be one the core passes ([`OPTIONS`]); paths after
/// `--` are data. The repository and refspec of `fetch` and `push` follow
/// `--` too, and are still checked: a push refspec never forces or
/// deletes, and a fetch writes only remote-tracking refs.
pub(crate) fn refused_argument(sub: &str, args: &[OsString]) -> Option<String> {
    if !SUBCOMMANDS.contains(&sub) || NEVER_SUBCOMMANDS.contains(&sub) {
        return Some(sub.to_owned());
    }
    let mut options = true;
    let mut positional = 0usize;
    for arg in args {
        let Some(arg) = arg.to_str() else {
            return Some(arg.to_string_lossy().into_owned());
        };
        if options && arg == "--" {
            options = false;
            continue;
        }
        if options && arg.starts_with('-') {
            // Section 7 first, so a forbidden option is named as such;
            // then the list of options the core passes.
            if NEVER.contains(&arg)
                || NEVER_PREFIX.iter().any(|p| arg.starts_with(p))
                || (sub == "merge" && arg.starts_with("-s"))
                || !allowed_option(sub, arg)
            {
                return Some(arg.to_owned());
            }
            continue;
        }
        positional += 1;
        // The first positional of `fetch`, `push` and `ls-remote` is the
        // repository; the others are refspecs or patterns.
        let remote_call = matches!(sub, "fetch" | "push" | "ls-remote");
        let refspec = matches!(sub, "fetch" | "push") && positional > 1;
        // A `+` refspec forces; an empty source deletes.
        if sub == "push" && refspec && (arg.starts_with('+') || arg.starts_with(':')) {
            return Some(arg.to_owned());
        }
        if sub == "fetch"
            && refspec
            && !arg
                .split_once(':')
                .is_some_and(|(_, dst)| dst.starts_with("refs/remotes/"))
        {
            return Some(arg.to_owned());
        }
        if remote_call && positional == 1 && arg.starts_with('-') {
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
    /// The time limit of each call, in milliseconds.
    timeout: AtomicU64,
}

/// The time limit of one git call, unless the shell sets another: long
/// enough for a large fetch on a slow line.
pub const DEFAULT_GIT_TIMEOUT: Duration = Duration::from_secs(600);

/// One call: the subcommand, its arguments, and what it needs.
pub(crate) struct Call<'a> {
    pub(crate) sub: &'a str,
    pub(crate) args: Vec<OsString>,
    /// `GIT_SSH_COMMAND` for a call that reaches a remote; other calls get
    /// `false`, so nothing can start SSH.
    pub(crate) ssh: Option<String>,
    /// `-c` switches for this call only, such as the author.
    pub(crate) config: Vec<String>,
    /// Environment variables for this call only, on top of the fixed
    /// ones: the askpass helper and the one protocol of an HTTPS remote.
    pub(crate) env: Vec<(String, String)>,
    pub(crate) stdin: Option<Vec<u8>>,
    pub(crate) limit: usize,
    /// Whether the call may be stopped: by default after the runner's time
    /// limit.
    pub(crate) stop: CallStop,
}

/// How one call may be stopped.
#[derive(Clone, Debug)]
pub(crate) enum CallStop {
    /// After the runner's time limit.
    Timeout,
    /// After the time limit, or when the person cancels.
    Cancel(GitCancel),
    /// Never.
    Never,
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
            env: Vec::new(),
            stdin: None,
            limit: MAX_OUTPUT,
            stop: CallStop::Timeout,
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
        // Only SSH reaches a remote. A call with a token for an HTTPS
        // remote adds its own variables, which allow only `https`
        // (core/docs/git.md#credentials).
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
    // Git refuses to write a path that HFS+ or NTFS would read as `.git`
    // or `.gitmodules`. Apple's git turns `protectHFS` on by default, a
    // git built elsewhere may not: the switches pin both.
    "core.protectHFS=true",
    "core.protectNTFS=true",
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
            timeout: AtomicU64::new(
                u64::try_from(DEFAULT_GIT_TIMEOUT.as_millis()).unwrap_or(u64::MAX),
            ),
        }
    }

    pub(crate) fn set_timeout(&self, timeout: Duration) {
        self.timeout.store(
            u64::try_from(timeout.as_millis()).unwrap_or(u64::MAX),
            Ordering::SeqCst,
        );
    }

    pub(crate) fn timeout(&self) -> Duration {
        Duration::from_millis(self.timeout.load(Ordering::SeqCst))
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
        let stop = match call.stop {
            CallStop::Timeout => Stop::After(self.timeout()),
            CallStop::Cancel(cancel) => Stop::Cancel(cancel.limit(self.timeout()), cancel),
            CallStop::Never => Stop::Never,
        };
        spawn(
            &self.git,
            &full,
            Some(&ssh),
            &call.env,
            call.stdin,
            call.limit,
            &stop,
        )
    }
}

/// Runs `git --version` with the same cleared environment.
pub(crate) fn version(git: &Path) -> Result<Output, GitError> {
    spawn(
        git,
        &[OsString::from("--version")],
        Some("false"),
        &[],
        None,
        64 * 1024,
        &Stop::After(Duration::from_secs(30)),
    )
}

/// How a call may be stopped before it ends by itself.
#[derive(Clone, Debug)]
pub(crate) enum Stop {
    /// Never: a step that must finish once it started, such as the local
    /// merge, so the repository is never left halfway.
    Never,
    /// After the time limit.
    After(Duration),
    /// After the time limit, or when the person cancels.
    Cancel(Duration, GitCancel),
}

/// How long git may take to stop after `SIGTERM` before it gets `SIGKILL`.
/// Git removes its lock files on `SIGTERM`.
const GRACE: Duration = Duration::from_secs(2);

/// Starts `program` with `args` in the fixed environment, in a process group
/// of its own, and reads its output up to `limit` bytes. When `stop` says
/// so, the whole group (git and the `ssh` it started) gets `SIGTERM`, and
/// `SIGKILL` after [`GRACE`].
pub(crate) fn spawn(
    program: &Path,
    args: &[OsString],
    ssh: Option<&str>,
    env: &[(String, String)],
    stdin: Option<Vec<u8>>,
    limit: usize,
    stop: &Stop,
) -> Result<Output, GitError> {
    let mut command = Command::new(program);
    command
        .args(args)
        .env_clear()
        .envs(fixed_environment())
        .envs(env.iter().map(|(k, v)| (k, v)))
        .current_dir("/")
        .process_group(0)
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
        if ssh != "false" {
            // `ssh` never starts an askpass program, also when a key needs
            // a passphrase or a confirmation: with `BatchMode=yes` it fails
            // instead (ADR 0029, section 2).
            command.env("SSH_ASKPASS_REQUIRE", "never");
            if let Some(socket) = std::env::var_os("SSH_AUTH_SOCK") {
                command.env("SSH_AUTH_SOCK", socket);
            }
        }
    }
    if let Stop::Cancel(_, cancel) = stop
        && cancel.is_cancelled()
    {
        return Err(GitError::Cancelled);
    }
    let mut child = command.spawn().map_err(|e| GitError::Program {
        message: e.to_string(),
    })?;
    let group = Pid::from_child(&child);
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
    let overflow = Arc::new(AtomicBool::new(false));
    let output = child.stdout.take().map(|pipe| {
        let overflow = Arc::clone(&overflow);
        std::thread::spawn(move || {
            let mut stdout = Vec::new();
            let _ = pipe.take(limit as u64 + 1).read_to_end(&mut stdout);
            if stdout.len() > limit {
                overflow.store(true, Ordering::SeqCst);
            }
            stdout
        })
    });
    let (status, stopped) = wait(&mut child, group, stop, &overflow)?;
    if stopped.is_some() {
        // Whatever git started and left behind, such as `ssh`.
        let _ = kill_process_group(group, Signal::KILL);
    }
    if let Some(writer) = writer {
        let _ = writer.join();
    }
    let stdout = output.and_then(|o| o.join().ok()).unwrap_or_default();
    let stderr = errors
        .and_then(|e| e.join().ok())
        .map_or_else(String::new, |bytes| {
            String::from_utf8_lossy(&bytes).into_owned()
        });
    if let Some(reason) = stopped {
        return Err(reason);
    }
    if overflow.load(Ordering::SeqCst) {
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

/// Waits for git to end, and ends its process group when `stop` says so
/// or its output is too large. Gives the exit status and why it was ended.
fn wait(
    child: &mut std::process::Child,
    group: Pid,
    stop: &Stop,
    overflow: &AtomicBool,
) -> Result<(std::process::ExitStatus, Option<GitError>), GitError> {
    let started = Instant::now();
    let mut stopped: Option<(GitError, Instant)> = None;
    let mut wait = Duration::from_millis(2);
    loop {
        if let Some(status) = child.try_wait().map_err(|e| GitError::Program {
            message: e.to_string(),
        })? {
            return Ok((status, stopped.map(|(reason, _)| reason)));
        }
        match &stopped {
            None => {
                if let Some(reason) = stop_reason(stop, started, overflow) {
                    let _ = kill_process_group(group, Signal::TERM);
                    stopped = Some((reason, Instant::now()));
                }
            }
            Some((_, at)) if at.elapsed() > GRACE => {
                let _ = kill_process_group(group, Signal::KILL);
            }
            Some(_) => {}
        }
        std::thread::sleep(wait);
        wait = (wait * 2).min(Duration::from_millis(25));
    }
}

fn stop_reason(stop: &Stop, started: Instant, overflow: &AtomicBool) -> Option<GitError> {
    if overflow.load(Ordering::SeqCst) {
        return Some(GitError::Failed {
            message: "git gave more output than Leyline reads".to_owned(),
        });
    }
    match stop {
        Stop::Cancel(_, cancel) if cancel.is_cancelled() => Some(GitError::Cancelled),
        Stop::After(limit) | Stop::Cancel(limit, _) if started.elapsed() > *limit => {
            Some(GitError::TimedOut {
                seconds: limit.as_secs(),
            })
        }
        _ => None,
    }
}

/// A way for the person to stop a fetch, pull or push that is running. A
/// clone shares the same flag; it never clears. It may carry a shorter time
/// limit than the runner's, for a fetch that runs by itself (ADR 0029).
#[derive(Clone, Debug, Default)]
pub struct GitCancel {
    flag: Arc<AtomicBool>,
    limit: Option<Duration>,
}

impl GitCancel {
    /// A new flag, not set.
    #[must_use]
    pub fn new() -> GitCancel {
        GitCancel::default()
    }

    /// A new flag, not set, whose calls also end after `limit` when that
    /// is shorter than the runner's time limit.
    #[must_use]
    pub fn with_limit(limit: Duration) -> GitCancel {
        GitCancel {
            flag: Arc::default(),
            limit: Some(limit),
        }
    }

    /// Stops the operation: the git call that runs now is ended, and no
    /// other call that can be cancelled starts.
    pub fn cancel(&self) {
        self.flag.store(true, Ordering::SeqCst);
    }

    /// Whether `other` is this flag or a clone of it.
    #[must_use]
    pub fn same(&self, other: &GitCancel) -> bool {
        Arc::ptr_eq(&self.flag, &other.flag)
    }

    /// Whether [`GitCancel::cancel`] was called.
    #[must_use]
    pub fn is_cancelled(&self) -> bool {
        self.flag.load(Ordering::SeqCst)
    }

    /// The time limit of a call: the runner's, or this flag's if shorter.
    pub(crate) fn limit(&self, runner: Duration) -> Duration {
        self.limit.map_or(runner, |l| l.min(runner))
    }
}
