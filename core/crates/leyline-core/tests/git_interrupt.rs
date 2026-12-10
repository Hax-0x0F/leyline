//! Cancelling and timing out a fetch or pull, with the git found on `PATH`
//! (fails, never skips, without it). A stand-in `ssh` that never answers
//! stands for a remote that hangs; another one runs git's server programs
//! on this computer. Nothing reaches a network.
//!
//! After an interrupted fetch or pull, the branch, the working tree and
//! the index are as they were, no merge is in progress, no lock file is
//! left, the `ssh` process is gone, and the next pull works.

use std::fs;
use std::os::unix::fs::PermissionsExt;
use std::path::{Path, PathBuf};
use std::process::Command;
use std::time::{Duration, Instant};

use leyline_core::{
    FolderSource, GitAuthor, GitCancel, GitError, GitLocal, GitSettings, GitWorkspace, Limits,
    PullResult, Workspace,
};

const HOST_KEY: &str =
    "example.com ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIHBm9gzgThkmHzSKF9aBG2fBZ4xEKkkF0r0SRt1oZpmd";
const PUBLIC_KEY: &str = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIGQ2NjYzMjE4YjJkNjVmZTQ5ZDk0NjQ5N2E0ZGM1 test@example.com\n";

fn system_git() -> PathBuf {
    let path = std::env::var_os("PATH").expect("PATH is set");
    std::env::split_paths(&path)
        .map(|dir| dir.join("git"))
        .find(|candidate| candidate.is_file())
        .expect("git must be installed for this test; it never skips")
}

fn setup_git(git: &Path, dir: &Path, args: &[&str]) -> String {
    let output = Command::new(git)
        .args(args)
        .current_dir(dir)
        .env_clear()
        .env("PATH", "/usr/bin:/bin")
        .env("GIT_CONFIG_NOSYSTEM", "1")
        .env("GIT_CONFIG_GLOBAL", "/dev/null")
        .env("GIT_AUTHOR_NAME", "Setup")
        .env("GIT_AUTHOR_EMAIL", "setup@example.com")
        .env("GIT_COMMITTER_NAME", "Setup")
        .env("GIT_COMMITTER_EMAIL", "setup@example.com")
        .output()
        .expect("run git");
    assert!(
        output.status.success(),
        "git {args:?}: {}",
        String::from_utf8_lossy(&output.stderr)
    );
    String::from_utf8_lossy(&output.stdout).trim().to_owned()
}

fn copy_tree(from: &Path, to: &Path) {
    fs::create_dir_all(to).expect("mkdir");
    for entry in fs::read_dir(from).expect("read dir") {
        let entry = entry.expect("entry");
        let target = to.join(entry.file_name());
        if entry.file_type().expect("type").is_dir() {
            copy_tree(&entry.path(), &target);
        } else {
            fs::copy(entry.path(), target).expect("copy");
        }
    }
}

fn script(path: &Path, text: &str) {
    fs::write(path, text).expect("write script");
    fs::set_permissions(path, fs::Permissions::from_mode(0o755)).expect("chmod");
}

/// An `ssh` that writes its process id and then waits forever. The file
/// appears whole, by a rename, so a reader never sees it empty.
fn hanging_ssh(dir: &Path) -> (PathBuf, PathBuf) {
    let pid = dir.join("ssh.pid");
    let path = dir.join("hanging-ssh");
    script(
        &path,
        &format!(
            "#!/bin/sh\necho $$ > '{pid}.tmp'\nmv '{pid}.tmp' '{pid}'\nexec sleep 120\n",
            pid = pid.display()
        ),
    );
    (path, pid)
}

/// An `ssh` that runs the command git asks for on this computer.
fn working_ssh(dir: &Path, exec_path: &str) -> PathBuf {
    let path = dir.join("working-ssh");
    script(
        &path,
        &format!(
            "#!/bin/sh\nwhile [ $# -gt 1 ]; do shift; done\nPATH='{exec_path}':/usr/bin:/bin\nexport PATH\nexec /bin/sh -c \"$1\"\n"
        ),
    );
    path
}

struct Setup {
    _dir: tempfile::TempDir,
    base: PathBuf,
    root: PathBuf,
    git: PathBuf,
    local: GitLocal,
}

/// A clone that is one commit behind its remote.
fn setup() -> Setup {
    let git = system_git();
    let dir = tempfile::tempdir().expect("temp dir");
    let base = fs::canonicalize(dir.path()).expect("canonical");
    let remote = base.join("remote.git");
    setup_git(
        &git,
        &base,
        &["init", "-q", "--bare", "-b", "main", "remote.git"],
    );
    let other = base.join("other");
    copy_tree(
        &Path::new(env!("CARGO_MANIFEST_DIR")).join("tests/fixtures/valid-workspace"),
        &other,
    );
    setup_git(&git, &other, &["init", "-q", "-b", "main"]);
    setup_git(&git, &other, &["add", "--all"]);
    setup_git(&git, &other, &["commit", "-q", "-m", "Seed"]);
    setup_git(
        &git,
        &other,
        &["push", "-q", &remote.display().to_string(), "main"],
    );
    setup_git(
        &git,
        &base,
        &["clone", "-q", &remote.display().to_string(), "ws"],
    );
    let root = base.join("ws");
    let url = format!("ssh://example.com{}", remote.display());
    setup_git(&git, &root, &["remote", "set-url", "origin", &url]);
    // The remote moves on.
    let note = other.join("spaces/lab/notes/router01.md");
    let text = fs::read_to_string(&note).expect("note") + "\nNewer.\n";
    fs::write(&note, text).expect("edit");
    setup_git(&git, &other, &["commit", "-q", "-a", "-m", "Newer"]);
    setup_git(
        &git,
        &other,
        &["push", "-q", &remote.display().to_string(), "main"],
    );
    let key = base.join("key.pub");
    fs::write(&key, PUBLIC_KEY).expect("key");
    let mut local = GitLocal::default();
    local
        .set_author(GitAuthor {
            name: "Ann".to_owned(),
            email: "ann@example.com".to_owned(),
        })
        .expect("author");
    local
        .bind_key(&url, &key.display().to_string())
        .expect("bind");
    let known = base.join("state/known_hosts");
    fs::create_dir_all(known.parent().expect("parent")).expect("mkdir");
    fs::write(&known, format!("{HOST_KEY}\n")).expect("known hosts");
    Setup {
        _dir: dir,
        base,
        root,
        git,
        local,
    }
}

impl Setup {
    fn open(&self, ssh: &Path) -> GitWorkspace {
        let folder = FolderSource::open(&self.root).expect("folder");
        let workspace = Workspace::read(&folder, &Limits::default());
        let settings = GitSettings {
            git: self.git.clone(),
            ssh: ssh.to_owned(),
            known_hosts: self.base.join("state/known_hosts"),
        };
        GitWorkspace::open(&settings, &workspace, &folder).expect("open")
    }

    /// Every ref, the index and the working tree's status: what an
    /// interruption must not change.
    fn snapshot(&self) -> (String, String, String) {
        (
            setup_git(
                &self.git,
                &self.root,
                &["for-each-ref", "--format=%(refname) %(objectname)"],
            ) + &setup_git(&self.git, &self.root, &["rev-parse", "HEAD"]),
            setup_git(&self.git, &self.root, &["ls-files", "-s"]),
            setup_git(&self.git, &self.root, &["status", "--porcelain=v2"]),
        )
    }

    fn assert_clean(&self) {
        assert!(
            !self.root.join(".git/MERGE_HEAD").exists(),
            "a merge was started"
        );
        let locks = setup_lock_files(&self.root.join(".git"));
        assert!(locks.is_empty(), "lock files left: {locks:?}");
    }
}

fn setup_lock_files(dir: &Path) -> Vec<PathBuf> {
    let mut found = Vec::new();
    for entry in fs::read_dir(dir).expect("read dir").flatten() {
        let path = entry.path();
        if path.is_dir() {
            found.extend(setup_lock_files(&path));
        } else if path.extension().is_some_and(|e| e == "lock") {
            found.push(path);
        }
    }
    found
}

/// Cancels as soon as the stand-in `ssh` runs, and gives its process id.
fn cancel_when_started(pid_file: PathBuf, cancel: GitCancel) -> std::thread::JoinHandle<String> {
    std::thread::spawn(move || {
        let started = Instant::now();
        loop {
            if let Ok(pid) = fs::read_to_string(&pid_file)
                && !pid.trim().is_empty()
            {
                cancel.cancel();
                return pid.trim().to_owned();
            }
            assert!(
                started.elapsed() < Duration::from_secs(30),
                "ssh never started"
            );
            std::thread::sleep(Duration::from_millis(20));
        }
    })
}

/// Waits for the process to be gone. A process that ended but was not
/// collected (a zombie) counts as gone: the stand-in `ssh` was a child of
/// git, which ended first, so it belongs to PID 1, and in a container
/// whose PID 1 is not an init that collects children (as in CI) it stays a
/// zombie for good, which `kill -0` still finds.
fn assert_gone(pid: &str) {
    let started = Instant::now();
    while running(pid) {
        assert!(
            started.elapsed() < Duration::from_secs(10),
            "ssh {pid} is still running"
        );
        std::thread::sleep(Duration::from_millis(50));
    }
}

/// Whether the process runs: on Linux, from its state in
/// `/proc/<pid>/stat`, where `Z` is a zombie and `X` is dead.
#[cfg(target_os = "linux")]
fn running(pid: &str) -> bool {
    let Ok(stat) = fs::read_to_string(format!("/proc/{pid}/stat")) else {
        return false;
    };
    // `pid (name) state …`: the name may hold spaces and parentheses.
    let state = stat
        .rsplit_once(')')
        .and_then(|(_, rest)| rest.split_whitespace().next())
        .unwrap_or("");
    !matches!(state, "Z" | "X" | "")
}

/// Whether the process runs: `kill -0` fails for one that does not exist.
/// macOS collects orphans through launchd, so no zombie stays.
#[cfg(not(target_os = "linux"))]
fn running(pid: &str) -> bool {
    Command::new("/bin/sh")
        .args(["-c", &format!("kill -0 {pid} 2>/dev/null")])
        .status()
        .expect("sh")
        .success()
}

#[test]
fn a_cancelled_fetch_changes_nothing_and_ends_ssh() {
    let s = setup();
    let (ssh, pid_file) = hanging_ssh(&s.base);
    let git = s.open(&ssh);
    let before = s.snapshot();
    let cancel = GitCancel::new();
    let watcher = cancel_when_started(pid_file, cancel.clone());
    let started = Instant::now();
    assert_eq!(git.fetch(&s.local, &cancel), Err(GitError::Cancelled));
    assert!(started.elapsed() < Duration::from_secs(20));
    assert_gone(&watcher.join().expect("watcher"));
    assert_eq!(s.snapshot(), before);
    s.assert_clean();
}

/// The limit counts from git's start, so on a loaded computer it can pass
/// before git has started the stand-in `ssh` (issue #77: the test then
/// failed on "ssh ran"). Either way the fetch ends as timed out, no sooner
/// than the limit, and changes nothing, and nothing that git started is
/// left: `spawn` kills git's whole process group after git ends, so no
/// `ssh` runs or starts after `fetch` returns. Whether the stand-in ran
/// depends on how fast processes start, so it is checked only when it did;
/// `a_cancelled_fetch_changes_nothing_and_ends_ssh` waits for it and checks
/// that the same stop ends it.
#[test]
fn a_fetch_over_its_time_limit_is_ended() {
    let s = setup();
    let (ssh, pid_file) = hanging_ssh(&s.base);
    let git = s.open(&ssh);
    let before = s.snapshot();
    let limit = Duration::from_millis(500);
    git.set_timeout(limit);
    let started = Instant::now();
    assert!(matches!(
        git.fetch(&s.local, &GitCancel::new()),
        Err(GitError::TimedOut { .. })
    ));
    assert!(started.elapsed() >= limit, "ended before its limit");
    if let Ok(pid) = fs::read_to_string(&pid_file) {
        assert_gone(pid.trim());
    }
    assert_eq!(s.snapshot(), before);
    s.assert_clean();
}

#[test]
fn a_cancelled_pull_has_not_started_its_merge_and_the_next_pull_works() {
    let s = setup();
    let (ssh, pid_file) = hanging_ssh(&s.base);
    let git = s.open(&ssh);
    let before = s.snapshot();
    let cancel = GitCancel::new();
    let watcher = cancel_when_started(pid_file, cancel.clone());
    assert_eq!(git.pull(&s.local, &cancel), Err(GitError::Cancelled));
    assert_gone(&watcher.join().expect("watcher"));
    assert_eq!(s.snapshot(), before);
    s.assert_clean();
    assert!(!git.status().expect("status").merging);

    // A pull cancelled before it starts never starts git's fetch, so no
    // `ssh` runs.
    let pid_file = s.base.join("ssh.pid");
    fs::remove_file(&pid_file).expect("remove");
    let cancelled = GitCancel::new();
    cancelled.cancel();
    assert_eq!(git.pull(&s.local, &cancelled), Err(GitError::Cancelled));
    assert!(!pid_file.exists(), "ssh ran");
    assert_eq!(s.snapshot(), before);

    // The repository is fine: the next pull moves forward.
    let exec_path = setup_git(&s.git, &s.base, &["--exec-path"]);
    let working = s.open(&working_ssh(&s.base, &exec_path));
    let pulled = working.pull(&s.local, &GitCancel::new()).expect("pull");
    assert!(
        matches!(pulled, PullResult::FastForward { .. }),
        "{pulled:?}"
    );
    s.assert_clean();
}
