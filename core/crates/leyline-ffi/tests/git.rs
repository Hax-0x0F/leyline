//! Git through the FFI: settings kept in local state, a commit and a push
//! that asks about the host key first, on a copy of the core's synthetic
//! `valid-workspace` fixture and a local bare remote. A stand-in `ssh`
//! script runs git's server programs on this computer; nothing reaches a
//! network. Fails, never skips, without git on `PATH`.

use std::collections::BTreeMap;
use std::fs;
use std::os::unix::fs::PermissionsExt;
use std::path::{Path, PathBuf};
use std::process::Command;
use std::sync::{Arc, Mutex};

use leyline_ffi::git::{GitFailure, GitPaths, PullOutcome, PushApprovalValue, git_program_version};
use leyline_ffi::logins::{HelperPaths, KeychainError, KeychainStore, open_logins};
use leyline_ffi::{default_limits, open_workspace};

const NOTE: &str = "spaces/lab/notes/router01.md";
const HOST_KEY: &str =
    "example.com ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIHBm9gzgThkmHzSKF9aBG2fBZ4xEKkkF0r0SRt1oZpmd";
const PUBLIC_KEY: &str = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIGQ2NjYzMjE4YjJkNjVmZTQ5ZDk0NjQ5N2E0ZGM1 test@example.com\n";

#[derive(Default)]
struct Memory(Mutex<BTreeMap<String, Vec<u8>>>);

impl KeychainStore for Memory {
    fn load(&self, _service: String, account: String) -> Result<Option<Vec<u8>>, KeychainError> {
        Ok(self.0.lock().expect("lock").get(&account).cloned())
    }

    fn save(
        &self,
        _service: String,
        account: String,
        _label: String,
        bytes: Vec<u8>,
    ) -> Result<(), KeychainError> {
        self.0.lock().expect("lock").insert(account, bytes);
        Ok(())
    }
}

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

/// The same stand-in as the core's `tests/git_two_people.rs`.
fn fake_ssh(dir: &Path, exec_path: &str) -> PathBuf {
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
if ! grep -qxF '{HOST_KEY}' "$known" 2>/dev/null; then
  echo 'Host key verification failed.' >&2
  exit 255
fi
PATH='{exec_path}':/usr/bin:/bin
export PATH
exec /bin/sh -c "$1"
"#
    );
    let path = dir.join("fake-ssh");
    fs::write(&path, script).expect("write");
    fs::set_permissions(&path, fs::Permissions::from_mode(0o755)).expect("chmod");
    path
}

#[test]
#[allow(clippy::too_many_lines)]
fn settings_commit_and_push_through_the_ffi() {
    let git = system_git();
    let base = tempfile::tempdir().expect("temp dir");
    let base = fs::canonicalize(base.path()).expect("canonical");
    let exec_path = setup_git(&git, &base, &["--exec-path"]);
    let ssh = fake_ssh(&base, &exec_path);
    let remote = base.join("remote.git");
    setup_git(
        &git,
        &base,
        &["init", "-q", "--bare", "-b", "main", "remote.git"],
    );
    let root = base.join("ws");
    copy_tree(
        &Path::new(env!("CARGO_MANIFEST_DIR"))
            .join("../leyline-core/tests/fixtures/valid-workspace"),
        &root,
    );
    setup_git(&git, &root, &["init", "-q", "-b", "main"]);
    setup_git(&git, &root, &["add", "--all"]);
    setup_git(&git, &root, &["commit", "-q", "-m", "Seed"]);
    setup_git(
        &git,
        &root,
        &["push", "-q", &remote.display().to_string(), "main"],
    );
    let url = format!("ssh://example.com{}", remote.display());
    setup_git(&git, &root, &["remote", "add", "origin", &url]);
    setup_git(
        &git,
        &root,
        &[
            "fetch",
            "-q",
            &remote.display().to_string(),
            "main:refs/remotes/origin/main",
        ],
    );
    setup_git(
        &git,
        &root,
        &["branch", "-q", "--set-upstream-to=origin/main", "main"],
    );
    let key = base.join("ann.pub");
    fs::write(&key, PUBLIC_KEY).expect("key");
    fs::write(base.join("private"), "stands in for a private key file\n").expect("file");

    let info = git_program_version(git.display().to_string()).expect("version");
    assert!(!info.too_old);
    assert!(info.text.starts_with("git version"));

    let workspace = open_workspace(root.display().to_string(), default_limits()).expect("open");
    let keychain = Arc::new(Memory::default());
    let logins = open_logins(
        Arc::clone(&workspace),
        root.display().to_string(),
        keychain.clone(),
        HelperPaths {
            vault_helper: "/synthetic/no-such-helper".to_owned(),
            bw_program: None,
            bw_data: base.join("bw").display().to_string(),
        },
        15,
    )
    .expect("logins");
    let paths = GitPaths {
        git: git.display().to_string(),
        ssh: ssh.display().to_string(),
        known_hosts: base.join("state/known_hosts").display().to_string(),
    };
    let repo = Arc::clone(&workspace).open_git(paths).expect("open git");
    assert_eq!(repo.version().text, info.text);

    // Settings: an author, and a key bound to the remote; a file that is
    // not a public key is refused.
    logins
        .set_git_author("Ann".to_owned(), "ann@example.com".to_owned())
        .expect("author");
    assert!(matches!(
        logins.bind_git_key(url.clone(), base.join("private").display().to_string()),
        Err(GitFailure::LocalState { .. })
    ));
    assert!(matches!(
        logins.bind_git_key(url.clone(), base.join("missing.pub").display().to_string()),
        Err(GitFailure::NotAPublicKey { .. })
    ));
    logins
        .bind_git_key(url.clone(), key.display().to_string())
        .expect("bind");
    logins
        .set_git_audience(url.clone(), Some("The lab team".to_owned()))
        .expect("audience");
    let settings = logins.git_settings();
    assert_eq!(settings.author_name.as_deref(), Some("Ann"));
    assert_eq!(settings.remotes.len(), 1);
    assert_eq!(
        settings.remotes[0].audience.as_deref(),
        Some("The lab team")
    );
    assert!(!settings.remotes[0].pushed);

    // A commit of one changed note.
    let text = fs::read_to_string(root.join(NOTE)).expect("note") + "\nChecked.\n";
    fs::write(root.join(NOTE), text).expect("edit");
    let status = repo.status().expect("status");
    assert_eq!(status.changes.len(), 1);
    assert!(status.changes[0].leyline);
    let done = repo
        .commit(
            vec![NOTE.to_owned()],
            "Check the router".to_owned(),
            Arc::clone(&logins),
        )
        .expect("commit");
    assert_eq!(done.commit.len(), 40);

    // The push sheet, a host key question and the push.
    let sheet = repo.push_info(Arc::clone(&logins)).expect("sheet");
    assert_eq!(sheet.host, "example.com");
    assert_eq!(sheet.commit_count, 1);
    assert!(!sheet.pushed_before);
    assert_eq!(sheet.audience.as_deref(), Some("The lab team"));
    assert!(sheet.key_fingerprint.is_some());
    let approval = PushApprovalValue {
        url: sheet.url.clone(),
        remote_branch: sheet.remote_branch.clone(),
        head: sheet.head.clone(),
        new_remote_confirmed: true,
    };
    let prompt = match repo.push(approval.clone(), Arc::clone(&logins)) {
        Err(GitFailure::HostKey { prompt }) => prompt,
        other => panic!("the host key is asked about first: {other:?}"),
    };
    assert_eq!(prompt.host, "example.com");
    assert_eq!(prompt.previous.len(), 0);
    repo.confirm_host_key(prompt.token).expect("confirm");
    assert_eq!(
        repo.confirm_host_key(prompt.token),
        Err(GitFailure::UnknownToken)
    );
    repo.push(approval, Arc::clone(&logins)).expect("push");
    assert_eq!(
        setup_git(&git, &remote, &["rev-parse", "refs/heads/main"]),
        sheet.head
    );
    // The push is recorded in local state, saved in the keychain.
    assert!(logins.git_settings().remotes[0].pushed);
    let saved = keychain
        .0
        .lock()
        .expect("lock")
        .values()
        .any(|bytes| String::from_utf8_lossy(bytes).contains("\"pushed\":true"));
    assert!(saved);
    let sheet = repo.push_info(Arc::clone(&logins)).expect("sheet");
    assert!(sheet.pushed_before);
    assert_eq!(sheet.commit_count, 0);

    // A cancel with nothing running does not reach the next operation.
    repo.cancel();
    repo.set_timeout_seconds(60);
    // A pull with nothing new, and the workspace read again.
    let pulled = repo.pull(Arc::clone(&logins)).expect("pull");
    assert_eq!(pulled.outcome, PullOutcome::NothingNew);
    assert!(pulled.workspace.has_document(NOTE.to_owned()));
    assert!(matches!(repo.conflicts(), Err(GitFailure::NotMerging)));
}
