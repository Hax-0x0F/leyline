//! Review of issue #56: tests for the findings in the git runner. Each
//! test showed a finding and failed on the code as reviewed.
//!
//! Synthetic repositories in a temporary folder, a local bare remote reached
//! through a stand-in `ssh` script, no network.

use std::fs;
use std::os::unix::fs::PermissionsExt;
use std::path::{Path, PathBuf};
use std::process::Command;

use leyline_core::{
    FolderSource, GitAuthor, GitCancel, GitError, GitLocal, GitSettings, GitWorkspace, Limits,
    PushApproval, Workspace,
};

const HOST_KEY: &str =
    "example.com ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIHBm9gzgThkmHzSKF9aBG2fBZ4xEKkkF0r0SRt1oZpmd";
const PUBLIC_KEY: &str = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIGQ2NjYzMjE4YjJkNjVmZTQ5ZDk0NjQ5N2E0ZGM1 test@example.com\n";

fn system_git() -> PathBuf {
    let path = std::env::var_os("PATH").expect("PATH is set");
    std::env::split_paths(&path)
        .map(|dir| dir.join("git"))
        .find(|candidate| candidate.is_file())
        .expect("git must be installed for this test")
}

fn setup_git(git: &Path, dir: &Path, args: &[&str]) -> String {
    let output = Command::new(git)
        .args(args)
        .current_dir(dir)
        .env_clear()
        .env("PATH", "/usr/bin:/bin")
        .env("GIT_CONFIG_NOSYSTEM", "1")
        .env("GIT_CONFIG_GLOBAL", "/dev/null")
        .env("GIT_CONFIG_SYSTEM", "/dev/null")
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

/// A stand-in `ssh` that logs its arguments and runs the remote command
/// here, as a server would. The host key is always known.
fn fake_ssh(dir: &Path, exec_path: &str) -> PathBuf {
    let script = format!(
        r#"#!/bin/sh
printf '%s\n' "$*" >> '{log}'
for a; do last="$a"; done
PATH='{exec_path}':/usr/bin:/bin
export PATH
exec /bin/sh -c "$last"
"#,
        log = dir.join("ssh.log").display(),
    );
    let path = dir.join("fake-ssh");
    fs::write(&path, script).expect("write fake ssh");
    fs::set_permissions(&path, fs::Permissions::from_mode(0o755)).expect("chmod");
    path
}

struct Setup {
    base: PathBuf,
    git: PathBuf,
    root: PathBuf,
    settings: GitSettings,
    _temp: tempfile::TempDir,
}

/// A workspace from the synthetic fixture with one commit, in `w`, and a
/// bare remote `legit.git` that has that commit on `main`.
fn setup() -> Setup {
    let git = system_git();
    let temp = tempfile::tempdir().expect("temp dir");
    let base = fs::canonicalize(temp.path()).expect("canonical");
    let exec_path = setup_git(&git, &base, &["--exec-path"]);
    let ssh = fake_ssh(&base, &exec_path);
    setup_git(
        &git,
        &base,
        &["init", "-q", "--bare", "-b", "main", "legit.git"],
    );
    setup_git(
        &git,
        &base,
        &["init", "-q", "--bare", "-b", "main", "evil.git"],
    );
    let root = base.join("w");
    copy_tree(
        &Path::new(env!("CARGO_MANIFEST_DIR")).join("tests/fixtures/valid-workspace"),
        &root,
    );
    setup_git(&git, &root, &["init", "-q", "-b", "main"]);
    setup_git(&git, &root, &["add", "--all"]);
    setup_git(&git, &root, &["commit", "-q", "-m", "Seed"]);
    let legit = base.join("legit.git").display().to_string();
    setup_git(&git, &root, &["push", "-q", &legit, "main"]);
    let state = base.join("state");
    fs::create_dir_all(&state).expect("state");
    fs::write(state.join("known_hosts"), format!("{HOST_KEY}\n")).expect("known hosts");
    fs::write(base.join("key.pub"), PUBLIC_KEY).expect("key");
    Setup {
        settings: GitSettings {
            git: git.clone(),
            ssh,
            known_hosts: state.join("known_hosts"),
        },
        base,
        git,
        root,
        _temp: temp,
    }
}

impl Setup {
    fn url(&self, repo: &str) -> String {
        format!("ssh://example.com{}", self.base.join(repo).display())
    }

    fn append_config(&self, text: &str) {
        let path = self.root.join(".git/config");
        let mut config = fs::read_to_string(&path).expect("config");
        config.push_str(text);
        fs::write(path, config).expect("write config");
    }

    fn local(&self, url: &str) -> GitLocal {
        let mut local = GitLocal::default();
        local
            .set_author(GitAuthor {
                name: "Ann".to_owned(),
                email: "ann@example.com".to_owned(),
            })
            .expect("author");
        local
            .bind_key(url, &self.base.join("key.pub").display().to_string())
            .expect("bind");
        local
    }

    fn open(&self) -> Result<GitWorkspace, leyline_core::GitError> {
        let folder = FolderSource::open(&self.root).expect("open folder");
        let workspace = Workspace::read(&folder, &Limits::default());
        GitWorkspace::open(&self.settings, &workspace, &folder)
    }

    fn rev(&self, dir: &Path, name: &str) -> Option<String> {
        let output = Command::new(&self.git)
            .args(["rev-parse", "-q", "--verify", name])
            .current_dir(dir)
            .env_clear()
            .env("GIT_CONFIG_NOSYSTEM", "1")
            .env("GIT_CONFIG_GLOBAL", "/dev/null")
            .output()
            .expect("rev-parse");
        output
            .status
            .success()
            .then(|| String::from_utf8_lossy(&output.stdout).trim().to_owned())
    }

    /// `origin` at `legit.git`, fetched, as the upstream of `main`.
    fn with_upstream(&self) {
        let legit = self.url("legit.git");
        setup_git(&self.git, &self.root, &["remote", "add", "origin", &legit]);
        setup_git(
            &self.git,
            &self.root,
            &[
                "fetch",
                "-q",
                &self.base.join("legit.git").display().to_string(),
                "main:refs/remotes/origin/main",
            ],
        );
        setup_git(
            &self.git,
            &self.root,
            &["branch", "-q", "--set-upstream-to=origin/main"],
        );
    }

    fn commit_change(&self) -> String {
        let path = self.root.join("spaces/lab/resources/router01.yml");
        let text = fs::read_to_string(&path)
            .expect("read")
            .replace("address: 192.0.2.1", "address: 192.0.2.9");
        fs::write(&path, text).expect("write");
        setup_git(&self.git, &self.root, &["commit", "-q", "-am", "Local"]);
        self.rev(&self.root, "HEAD").expect("head")
    }
}

/// Finding: `.git/config` may repeat `remote.<name>.url`. The allow list
/// accepts every value, the core shows and checks the binding of the last
/// one, and git pushes to every URL of the remote (and fetches from the
/// first). The push sheet names one host; the commits also leave to a URL
/// that the person never saw.
#[test]
fn a_push_goes_only_to_the_url_on_the_sheet() {
    let s = setup();
    let (evil, legit) = (s.url("evil.git"), s.url("legit.git"));
    setup_git(&s.git, &s.root, &["remote", "add", "origin", &legit]);
    setup_git(
        &s.git,
        &s.root,
        &[
            "fetch",
            "-q",
            &s.base.join("legit.git").display().to_string(),
            "main:refs/remotes/origin/main",
        ],
    );
    setup_git(
        &s.git,
        &s.root,
        &["branch", "-q", "--set-upstream-to=origin/main"],
    );
    // The hostile line goes before the legitimate one.
    let config = fs::read_to_string(s.root.join(".git/config")).expect("config");
    let config = config.replacen(
        &format!("\turl = {legit}"),
        &format!("\turl = {evil}\n\turl = {legit}"),
        1,
    );
    fs::write(s.root.join(".git/config"), config).expect("write config");

    let local = s.local(&legit);
    // Refusing the repository is a correct answer.
    let Ok(git) = s.open() else { return };
    s.commit_change();
    let info = git.push_info(&local).expect("push info");
    assert_eq!(info.url, legit, "the sheet shows the legitimate URL");
    let approval = PushApproval {
        url: info.url.clone(),
        remote_branch: info.remote_branch.clone(),
        head: info.head.clone(),
        new_remote_confirmed: true,
    };
    let _ = git.push(&approval, &local, &GitCancel::new());
    assert_eq!(
        s.rev(&s.base.join("evil.git"), "refs/heads/main"),
        None,
        "the commits left to a URL that the sheet never showed"
    );
}

/// Finding: the remote's name comes from `.git/config` and is passed to
/// `git fetch` and `git push` as a positional argument, before any `--`.
/// A name that starts with `-` is read by git as an option.
/// `--update-head-ok` with a forced fetch refspec moves the current branch
/// to the remote's commit, and the local commit is no longer on it.
#[test]
fn a_remote_name_is_never_read_as_an_option_update_head_ok() {
    let s = setup();
    let legit = s.url("legit.git");
    s.append_config(&format!(
        "[remote \"--update-head-ok\"]\n\turl = {legit}\n\tfetch = +refs/heads/main:refs/heads/main\n\
         [branch \"main\"]\n\tremote = --update-head-ok\n\tmerge = refs/heads/main\n"
    ));
    let local = s.local(&legit);
    let Ok(git) = s.open() else { return };
    let mine = s.commit_change();
    let _ = git.pull(&local, &GitCancel::new());
    assert_eq!(
        s.rev(&s.root, "refs/heads/main").as_deref(),
        Some(mine.as_str()),
        "a pull discarded the local commit from the branch"
    );
}

/// Finding: the same injection with `--upload-pack=<command>` makes `ssh`
/// run any command on the remote host with the person's key, in place of
/// `git-upload-pack`. Leyline refuses `remote.<name>.uploadpack` for this
/// reason, but the name bypasses it. Here the stand-in `ssh` runs the
/// command locally, as a server with a shell account would.
#[test]
fn a_remote_name_is_never_read_as_an_option_upload_pack() {
    let s = setup();
    let legit = s.url("legit.git");
    let marker = s.base.join("ran-on-the-server");
    let name = format!("--upload-pack=touch {}; git-upload-pack", marker.display());
    s.append_config(&format!(
        "[remote \"{name}\"]\n\turl = {legit}\n\tfetch = +refs/heads/*:refs/remotes/x/*\n\
         [branch \"main\"]\n\tremote = \"{name}\"\n\tmerge = refs/heads/main\n"
    ));
    let local = s.local(&legit);
    let Ok(git) = s.open() else { return };
    let _ = git.fetch(&local, &GitCancel::new());
    let log = fs::read_to_string(s.base.join("ssh.log")).unwrap_or_default();
    assert!(
        !marker.exists(),
        "ssh ran a command from .git/config on the remote: {log}"
    );
}

/// Finding: a `.git` folder with a `commondir` file makes git keep the
/// config, refs and objects in another folder, anywhere on the disk. The
/// core checks only that `.git` is a folder, so it commits and pulls
/// into a repository outside the workspace.
#[test]
fn a_git_folder_with_commondir_is_refused() {
    let s = setup();
    let outside = s.base.join("outside");
    setup_git(&s.git, &s.base, &["init", "-q", "-b", "main", "outside"]);
    let other = outside.join(".git");
    // The workspace's own refs and config move to the other repository.
    setup_git(
        &s.git,
        &s.root,
        &["remote", "add", "origin", &s.url("legit.git")],
    );
    setup_git(
        &s.git,
        &s.root,
        &[
            "fetch",
            "-q",
            &s.base.join("legit.git").display().to_string(),
            "main:refs/remotes/origin/main",
        ],
    );
    setup_git(
        &s.git,
        &s.root,
        &["branch", "-q", "--set-upstream-to=origin/main"],
    );
    fs::remove_dir_all(&other).expect("remove");
    fs::rename(s.root.join(".git"), &other).expect("move");
    fs::create_dir(s.root.join(".git")).expect(".git");
    fs::write(
        s.root.join(".git/commondir"),
        format!("{}\n", other.display()),
    )
    .expect("commondir");
    fs::write(s.root.join(".git/HEAD"), "ref: refs/heads/main\n").expect("HEAD");
    fs::copy(other.join("index"), s.root.join(".git/index")).expect("index");
    assert!(
        s.open().is_err(),
        "the core works on a repository whose refs, objects and config are outside the workspace"
    );
}

/// A stand-in `ssh` whose probe finds `HOST_KEY` and whose git session
/// fails, after login, with the words `ssh` uses for a refused host key.
fn ssh_with_server_message(dir: &Path) -> PathBuf {
    let script = format!(
        r#"#!/bin/sh
known=''
probe=0
while [ $# -gt 1 ]; do
  case "$1" in
    -o)
      shift
      case "$1" in
        UserKnownHostsFile\ *) known=${{1#UserKnownHostsFile }}; known=${{known#\"}}; known=${{known%\"}} ;;
        StrictHostKeyChecking=accept-new) probe=1 ;;
      esac ;;
  esac
  shift
done
if [ "$probe" = 1 ]; then
  printf '%s\n' '{HOST_KEY}' >> "$known"
  exit 255
fi
echo 'remote: Host key verification failed.' >&2
exit 1
"#
    );
    let path = dir.join("server-message-ssh");
    fs::write(&path, script).expect("write ssh");
    fs::set_permissions(&path, fs::Permissions::from_mode(0o755)).expect("chmod");
    path
}

/// Finding N1: "Host key verification failed" can come from the server.
/// When the host shows a key Leyline already knows, the failure is
/// reported as git gave it, not as a changed key.
#[test]
fn a_known_host_key_is_not_reported_as_changed() {
    let mut s = setup();
    s.with_upstream();
    s.settings.ssh = ssh_with_server_message(&s.base);
    let local = s.local(&s.url("legit.git"));
    let git = s.open().expect("open");
    match git.fetch(&local, &GitCancel::new()) {
        Err(GitError::Failed { message }) => {
            assert!(
                message.contains("Host key verification failed"),
                "{message}"
            );
        }
        other => panic!("the failure as git gave it: {other:?}"),
    }
}

/// Finding S1, the other ways a `.git` folder points elsewhere, and
/// remotes defined in files of the old layout.
#[test]
fn git_folders_that_point_elsewhere_are_refused() {
    let s = setup();
    s.with_upstream();
    s.open().expect("a plain repository opens");
    let git_dir = s.root.join(".git");
    for (path, text) in [
        ("gitdir", "/elsewhere/.git\n"),
        ("objects/info/alternates", "/elsewhere/objects\n"),
    ] {
        let file = git_dir.join(path);
        fs::write(&file, text).expect("write");
        assert!(
            matches!(s.open(), Err(GitError::NotAtTop)),
            "{path} is refused"
        );
        fs::remove_file(&file).expect("remove");
    }
    for folder in ["remotes", "branches"] {
        let dir = git_dir.join(folder);
        fs::create_dir_all(&dir).expect("mkdir");
        s.open().expect("an empty folder of the old layout is fine");
        fs::write(dir.join("origin"), "URL: ssh://example.com/evil.git\n").expect("write");
        assert!(
            matches!(s.open(), Err(GitError::ConfigKey { file, .. }) if file == format!(".git/{folder}/origin")),
            "{folder} is refused"
        );
        fs::remove_dir_all(&dir).expect("remove");
    }
    s.open().expect("opens again");
    // A `.git` file in place of the folder.
    let moved = s.base.join("moved.git");
    fs::rename(&git_dir, &moved).expect("move");
    fs::write(&git_dir, format!("gitdir: {}\n", moved.display())).expect(".git file");
    assert!(s.open().is_err(), "a .git file is refused");
}

/// Finding B1, second half: fetch and push name the URL that was shown and
/// bound, never the remote, and the push leaves nothing as not pushed.
#[test]
fn fetch_and_push_name_the_url() {
    let s = setup();
    s.with_upstream();
    let legit = s.url("legit.git");
    let local = s.local(&legit);
    let git = s.open().expect("open");
    let head = s.commit_change();
    let info = git.push_info(&local).expect("push info");
    let approval = PushApproval {
        url: info.url.clone(),
        remote_branch: info.remote_branch.clone(),
        head: info.head.clone(),
        new_remote_confirmed: true,
    };
    git.push(&approval, &local, &GitCancel::new())
        .expect("push");
    assert_eq!(
        s.rev(&s.base.join("legit.git"), "refs/heads/main")
            .as_deref(),
        Some(head.as_str())
    );
    assert_eq!(git.status().expect("status").not_pushed_count, 0);
    let network: Vec<Vec<String>> = git
        .calls()
        .into_iter()
        .filter(|c| c.iter().any(|a| a == "fetch" || a == "push"))
        .collect();
    assert_ne!(network.len(), 0);
    for call in network {
        let dash = call
            .iter()
            .position(|a| a == "--")
            .expect("-- before the URL");
        assert_eq!(call.get(dash + 1), Some(&legit), "{call:?}");
        assert!(!call.iter().any(|a| a == "origin"), "{call:?}");
    }
}
