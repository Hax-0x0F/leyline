//! The two-person conflict test of ADR 0025, section 8.
//!
//! Two clones of one bare remote, A and B, with a copy of the synthetic
//! `valid-workspace` fixture. Every commit, pull and push goes through the
//! core's git runner with the git found on `PATH`, which the test fails
//! without (it never skips). The remote is reached over the SSH transport,
//! through a stand-in `ssh` script that the test writes: it checks the host
//! key against Leyline's known hosts file as `ssh` does, and runs git's
//! own server programs on the local bare repository. Nothing reaches a
//! network, and the key is a synthetic public key file with no private
//! key.

use std::fs;
use std::os::unix::fs::PermissionsExt;
use std::path::{Path, PathBuf};
use std::process::Command;

use leyline_core::{
    Base, Drafts, FolderSource, GitAuthor, GitCancel, GitError, GitLocal, GitOperation,
    GitSettings, GitWorkspace, Limits, NoteChange, PullResult, PushApproval, Resolution,
    SecretCheck, Workspace, WriteError,
};

const NOTE: &str = "spaces/lab/notes/router01.md";
const OTHER_NOTE: &str = "spaces/lab/notes/howto/backup.md";
const RESOURCE: &str = "spaces/lab/resources/router01.yml";
const HOST_KEY: &str =
    "example.com ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIHBm9gzgThkmHzSKF9aBG2fBZ4xEKkkF0r0SRt1oZpmd";
const PUBLIC_KEY: &str = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIGQ2NjYzMjE4YjJkNjVmZTQ5ZDk0NjQ5N2E0ZGM1 test@example.com\n";

/// The git on `PATH`. The test fails without one: both CI jobs have git.
fn system_git() -> PathBuf {
    let path = std::env::var_os("PATH").expect("PATH is set");
    std::env::split_paths(&path)
        .map(|dir| dir.join("git"))
        .find(|candidate| candidate.is_file())
        .expect("git must be installed for this test; it never skips")
}

/// Runs the system git for the test's own setup and checks, with an
/// isolated config, never through the core.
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

/// A stand-in for `ssh`: it logs its arguments, answers the core's probe by
/// writing the host's key to the temporary known hosts file, refuses an
/// unknown key as `ssh` does with `StrictHostKeyChecking=yes`, and
/// otherwise runs the command git asked for on this computer.
fn fake_ssh(dir: &Path, exec_path: &str) -> PathBuf {
    let script = format!(
        r#"#!/bin/sh
log='{log}'
printf '%s\n' "$*" >> "$log"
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
  printf '%s\n' '{host_key}' >> "$known"
  echo 'example.com: Permission denied (publickey).' >&2
  exit 255
fi
if ! grep -qxF '{host_key}' "$known" 2>/dev/null; then
  echo 'No ED25519 host key is known for example.com and you have requested strict checking.' >&2
  echo 'Host key verification failed.' >&2
  exit 255
fi
PATH='{exec_path}':/usr/bin:/bin
export PATH
exec /bin/sh -c "$1"
"#,
        log = dir.join("ssh.log").display(),
        host_key = HOST_KEY,
        exec_path = exec_path,
    );
    let path = dir.join("fake-ssh");
    fs::write(&path, script).expect("write fake ssh");
    fs::set_permissions(&path, fs::Permissions::from_mode(0o755)).expect("chmod");
    path
}

struct Person {
    root: PathBuf,
    settings: GitSettings,
    local: GitLocal,
    url: String,
}

impl Person {
    fn new(base: &Path, name: &str, git: &Path, ssh: &Path, remote: &Path) -> Person {
        let root = base.join(name);
        setup_git(
            git,
            base,
            &["clone", "-q", &remote.display().to_string(), name],
        );
        let url = format!("ssh://example.com{}", remote.display());
        setup_git(git, &root, &["remote", "set-url", "origin", &url]);
        let key = base.join(format!("{name}.pub"));
        fs::write(&key, PUBLIC_KEY).expect("key");
        let mut local = GitLocal::default();
        local
            .set_author(GitAuthor {
                name: name.to_owned(),
                email: format!("{}@example.com", name.to_lowercase()),
            })
            .expect("author");
        local
            .bind_key(&url, &key.display().to_string())
            .expect("bind");
        Person {
            settings: GitSettings {
                git: git.to_owned(),
                ssh: ssh.to_owned(),
                known_hosts: base.join(format!("{name}-state")).join("known_hosts"),
            },
            root,
            local,
            url,
        }
    }

    fn folder(&self) -> FolderSource {
        FolderSource::open(&self.root).expect("open folder")
    }

    fn workspace(&self) -> Workspace {
        Workspace::read(&self.folder(), &Limits::default())
    }

    fn git(&self) -> GitWorkspace {
        GitWorkspace::open(&self.settings, &self.workspace(), &self.folder()).expect("open git")
    }

    fn read(&self, path: &str) -> String {
        fs::read_to_string(self.root.join(path)).expect("read")
    }

    fn write(&self, path: &str, text: &str) {
        fs::write(self.root.join(path), text).expect("write");
    }

    /// Saves a note through the core, as the app does.
    fn save_note(&self, path: &str, text: &str) -> Result<(), WriteError> {
        let workspace = self.workspace();
        let version = workspace.document(path).expect("note").version;
        workspace
            .save_note(
                &self.folder(),
                &NoteChange {
                    path,
                    text,
                    base: Base::Read(version),
                    secrets: SecretCheck::Look,
                },
                &Limits::default(),
            )
            .map(|_| ())
    }
}

/// Runs a network operation; the first time a host key is unknown, checks
/// the question, confirms it as the person would and tries again.
fn with_host_key<T>(
    git: &GitWorkspace,
    mut op: impl FnMut() -> Result<T, GitError>,
) -> Result<T, GitError> {
    match op() {
        Err(GitError::HostKey(question)) => {
            assert_eq!(question.host, "example.com");
            assert_eq!(question.key_type, "ssh-ed25519");
            assert!(question.fingerprint.starts_with("SHA256:"));
            assert!(!question.changed(), "the host was unknown");
            git.confirm_host_key(&question).expect("confirm host key");
            op()
        }
        other => other,
    }
}

fn push(person: &Person, git: &GitWorkspace) -> Result<(), GitError> {
    let info = git.push_info(&person.local).expect("push info");
    assert_eq!(info.host, "example.com");
    assert!(!info.shown_url.contains('@'));
    assert!(info.key_fingerprint.is_some());
    let approval = PushApproval {
        url: info.url.clone(),
        remote_branch: info.remote_branch.clone(),
        head: info.head.clone(),
        new_remote_confirmed: !info.pushed_before,
    };
    with_host_key(git, || {
        git.push(&approval, &person.local, &GitCancel::new())
    })
}

/// Section 7, written out again so the test does not trust the runner's
/// own list. `sub` is the call's subcommand.
fn forbidden(sub: &str, argument: &str) -> bool {
    matches!(
        argument,
        "--force"
            | "-f"
            | "--force-if-includes"
            | "--delete"
            | "-d"
            | "--mirror"
            | "--hard"
            | "reset"
            | "checkout"
            | "restore"
            | "clean"
            | "stash"
            | "rebase"
            | "--amend"
            | "-X"
            | "ours"
            | "theirs"
    ) || (sub == "merge" && argument.starts_with("-s"))
        || argument.starts_with("--force-with-lease")
        || argument.starts_with("--strategy")
        || argument.starts_with("-X")
        || (argument.starts_with('+') && argument.contains(':'))
        // Options that a name from `.git/config` could smuggle in (review
        // of #56, B2).
        || argument.starts_with("--upload-pack")
        || argument.starts_with("--receive-pack")
        || argument.starts_with("--exec")
        || argument == "--update-head-ok"
        || (argument.starts_with("--refmap=") && argument != "--refmap=")
}

fn assert_calls_allowed(calls: &[Vec<String>]) {
    assert_ne!(calls.len(), 0);
    for call in calls {
        // Paths after `--` are data.
        let end = call.iter().position(|a| a == "--").unwrap_or(call.len());
        // The subcommand follows `--git-dir`, `--work-tree` and the `-c`
        // pairs.
        let mut index = 2;
        while call.get(index).is_some_and(|a| a == "-c") {
            index += 2;
        }
        let sub = call.get(index).map_or("", String::as_str);
        assert!(!sub.is_empty(), "{call:?}");
        for argument in &call[index..end] {
            assert!(
                !forbidden(sub, argument),
                "forbidden argument {argument} in {call:?}"
            );
        }
        // A fetch or push names the URL after `--`, never a remote: only
        // options come before it (review of #56, B1 and B2).
        if sub == "fetch" || sub == "push" {
            assert!(
                call[index + 1..end].iter().all(|a| a.starts_with('-')),
                "{call:?}"
            );
            let rest = &call[end..];
            assert_eq!(rest.len(), 3, "--, the URL and one refspec: {call:?}");
            assert!(rest[1].starts_with("ssh://"), "{call:?}");
            let refspec = &rest[2];
            if sub == "push" {
                assert!(
                    !refspec.starts_with('+') && !refspec.starts_with(':'),
                    "{call:?}"
                );
            } else {
                assert!(
                    refspec
                        .split_once(':')
                        .is_some_and(|(_, dst)| dst.starts_with("refs/remotes/")),
                    "{call:?}"
                );
            }
        }
        assert!(
            call.iter().any(|a| a == "core.hooksPath=/dev/null"),
            "{call:?}"
        );
        assert!(call.iter().any(|a| a == "credential.helper="), "{call:?}");
    }
}

fn remote_head(git: &Path, remote: &Path) -> String {
    setup_git(git, remote, &["rev-parse", "refs/heads/main"])
}

fn is_ancestor(git: &Path, remote: &Path, older: &str, newer: &str) -> bool {
    Command::new(git)
        .args(["merge-base", "--is-ancestor", older, newer])
        .current_dir(remote)
        .env_clear()
        .env("GIT_CONFIG_NOSYSTEM", "1")
        .env("GIT_CONFIG_GLOBAL", "/dev/null")
        .status()
        .expect("merge-base")
        .success()
}

#[test]
#[allow(clippy::too_many_lines)]
fn two_people_edit_one_workspace_and_nothing_is_lost() {
    let git = system_git();
    let base = tempfile::tempdir().expect("temp dir");
    let base = fs::canonicalize(base.path()).expect("canonical");
    let base = base.as_path();
    let exec_path = setup_git(&git, base, &["--exec-path"]);
    let ssh = fake_ssh(base, &exec_path);

    // 1. The bare remote refuses anything but a fast-forward.
    let remote = base.join("remote.git");
    setup_git(
        &git,
        base,
        &["init", "-q", "--bare", "-b", "main", "remote.git"],
    );
    setup_git(
        &git,
        &remote,
        &["config", "receive.denyNonFastForwards", "true"],
    );
    let seed = base.join("seed");
    copy_tree(
        &Path::new(env!("CARGO_MANIFEST_DIR")).join("tests/fixtures/valid-workspace"),
        &seed,
    );
    setup_git(&git, &seed, &["init", "-q", "-b", "main"]);
    setup_git(&git, &seed, &["add", "--all"]);
    setup_git(&git, &seed, &["commit", "-q", "-m", "Seed"]);
    setup_git(
        &git,
        &seed,
        &["push", "-q", &remote.display().to_string(), "main"],
    );
    let mut heads = vec![remote_head(&git, &remote)];

    let mut a = Person::new(base, "Ann", &git, &ssh, &remote);
    let mut b = Person::new(base, "Bo", &git, &ssh, &remote);
    let a_git = a.git();
    let b_git = b.git();
    assert!(a_git.version().number >= leyline_core::GIT_MINIMUM);

    let original_note = a.read(NOTE);
    let original_line = "The uplink is on ether1. Ask before rebooting the router.";
    assert!(original_note.contains(original_line));

    // 2. A changes a line of the note and one field of the resource,
    // commits and pushes.
    let a_note = original_note.replace(original_line, "The uplink is on ether2 since the move.");
    a.save_note(NOTE, &a_note).expect("A saves the note");
    let a_resource = a
        .read(RESOURCE)
        .replace("address: 192.0.2.1", "address: 192.0.2.2");
    a.write(RESOURCE, &a_resource);
    let status = a_git.status().expect("A status");
    let changed: Vec<&str> = status.changes.iter().map(|c| c.path.as_str()).collect();
    assert_eq!(changed, vec![NOTE, RESOURCE]);
    assert!(status.changes.iter().all(|c| c.leyline && c.tracked));
    let paths = vec![NOTE.to_owned(), RESOURCE.to_owned()];
    a_git
        .commit(
            &leyline_core::GitCommitRequest {
                paths: &paths,
                message: "Move the uplink",
            },
            &a.local,
        )
        .expect("A commits");
    // A first push needs the second confirmation.
    let info = a_git.push_info(&a.local).expect("A push info");
    assert!(!info.pushed_before);
    assert_eq!(info.commit_count, 1);
    assert_eq!(info.commits[0].message, "Move the uplink");
    assert_eq!(info.commits[0].author, "Ann");
    let files: Vec<&str> = info.files.iter().map(|f| f.path.as_str()).collect();
    assert_eq!(files, vec![NOTE, RESOURCE]);
    let unconfirmed = PushApproval {
        url: info.url.clone(),
        remote_branch: info.remote_branch.clone(),
        head: info.head.clone(),
        new_remote_confirmed: false,
    };
    assert_eq!(
        a_git.push(&unconfirmed, &a.local, &GitCancel::new()),
        Err(GitError::NewRemoteNotConfirmed)
    );
    push(&a, &a_git).expect("A pushes");
    a.local.record_push(&a.url);
    assert!(a.local.pushed_before(&a.url));
    heads.push(remote_head(&git, &remote));
    assert_ne!(heads[1], heads[0]);

    // 3. B changes the same line and another field, and commits. The push
    // is refused, and the remote is unchanged.
    let b_note = original_note.replace(original_line, "Never reboot the router during backups.");
    b.save_note(NOTE, &b_note).expect("B saves the note");
    let b_resource = b
        .read(RESOURCE)
        .replace("management-vlan: 10", "management-vlan: 20");
    b.write(RESOURCE, &b_resource);
    b_git
        .commit(
            &leyline_core::GitCommitRequest {
                paths: &paths,
                message: "Note the backups",
            },
            &b.local,
        )
        .expect("B commits");
    match push(&b, &b_git) {
        Err(GitError::PushRejected { reason }) => {
            assert!(
                reason.contains("fetch first") || reason.contains("non-fast-forward"),
                "{reason}"
            );
        }
        other => panic!("B's push must be rejected: {other:?}"),
    }
    assert_eq!(remote_head(&git, &remote), heads[1]);

    // 4. B keeps an unsaved draft of another note, and pulls.
    let drafts_dir = base.join("Bo-drafts");
    let drafts = Drafts::open(&drafts_dir).expect("drafts");
    let b_drafts = drafts
        .for_workspace(&b.folder(), &b.root, Some("draft"))
        .expect("drafts of B");
    let draft_text = "# Backups\n\nUnsaved: check the tapes.\n";
    b_drafts.save(OTHER_NOTE, None, draft_text).expect("draft");
    let other_before = b.read(OTHER_NOTE);
    let pulled =
        with_host_key(&b_git, || b_git.pull(&b.local, &GitCancel::new())).expect("B pulls");
    assert_eq!(pulled, PullResult::Conflicts(vec![NOTE.to_owned()]));
    // The resource merged without a conflict.
    let merged_resource = b.read(RESOURCE);
    assert!(merged_resource.contains("address: 192.0.2.2"));
    assert!(merged_resource.contains("management-vlan: 20"));
    // While the merge runs, an ordinary save is refused.
    assert!(matches!(
        b.save_note(OTHER_NOTE, "# Backups\n\nchanged\n"),
        Err(WriteError::GitOperation(GitOperation::Merge))
    ));
    assert_eq!(b.read(OTHER_NOTE), other_before);
    assert_eq!(
        b_drafts.load(OTHER_NOTE).expect("draft kept").text,
        draft_text
    );
    assert!(b_git.status().expect("status").merging);
    // Nothing else may push or pull until it ends.
    assert_eq!(
        b_git.pull(&b.local, &GitCancel::new()),
        Err(GitError::Merging)
    );

    // 5. The three versions match the base, B's text and A's text.
    let limits = Limits::default();
    let conflicts = b_git.conflicts(&limits).expect("conflicts");
    assert_eq!(conflicts.len(), 1);
    let file = &conflicts[0];
    assert_eq!(file.path, NOTE);
    assert!(file.leyline);
    let text = |side: &Option<leyline_core::ConflictSide>| {
        side.as_ref().and_then(|s| s.text.clone()).expect("text")
    };
    assert_eq!(text(&file.base), original_note);
    assert_eq!(text(&file.ours), b_note);
    assert_eq!(text(&file.theirs), a_note);
    let working = text(&file.working);
    assert!(leyline_core::conflict_markers(&working).is_some());

    // Finishing before the file is resolved, or resolving with markers
    // left, is refused.
    assert!(matches!(
        b_git.finish_merge(&b.local, &limits),
        Err(GitError::Unresolved { .. })
    ));
    assert!(matches!(
        b_git.save_resolution(
            NOTE,
            file.working_version,
            Resolution::Text(&working),
            &limits
        ),
        Err(GitError::MarkersRemain { .. })
    ));
    // B keeps both lines.
    let resolved = original_note.replace(
        original_line,
        "The uplink is on ether2 since the move.\nNever reboot the router during backups.",
    );
    b_git
        .save_resolution(
            NOTE,
            file.working_version,
            Resolution::Text(&resolved),
            &limits,
        )
        .expect("resolution");
    b_git.finish_merge(&b.local, &limits).expect("finish");
    assert!(!b_git.status().expect("status").merging);
    push(&b, &b_git).expect("B pushes");
    b.local.record_push(&b.url);
    heads.push(remote_head(&git, &remote));

    // A pulls by fast-forward.
    let pulled = a_git.pull(&a.local, &GitCancel::new()).expect("A pulls");
    assert!(
        matches!(pulled, PullResult::FastForward { .. }),
        "{pulled:?}"
    );

    // Pass: the same commit, both lines and fields, every commit in its
    // history, the remote only moved forward, no forbidden argument, and
    // the draft unchanged.
    let a_head = setup_git(&git, &a.root, &["rev-parse", "HEAD"]);
    let b_head = setup_git(&git, &b.root, &["rev-parse", "HEAD"]);
    assert_eq!(a_head, b_head);
    assert_eq!(a_head, *heads.last().expect("head"));
    for person in [&a, &b] {
        let note = person.read(NOTE);
        assert!(note.contains("The uplink is on ether2 since the move."));
        assert!(note.contains("Never reboot the router during backups."));
        let resource = person.read(RESOURCE);
        assert!(resource.contains("address: 192.0.2.2"));
        assert!(resource.contains("management-vlan: 20"));
    }
    let count = setup_git(&git, &a.root, &["rev-list", "--count", "HEAD"]);
    assert_eq!(count, "4", "seed, A's commit, B's commit and the merge");
    let subjects = setup_git(&git, &a.root, &["log", "--format=%s"]);
    assert!(subjects.contains("Move the uplink") && subjects.contains("Note the backups"));
    for pair in heads.windows(2) {
        assert!(
            is_ancestor(&git, &remote, &pair[0], &pair[1]),
            "the remote moved back"
        );
    }
    assert_calls_allowed(&a_git.calls());
    assert_calls_allowed(&b_git.calls());
    assert_eq!(
        b_drafts.load(OTHER_NOTE).expect("draft kept").text,
        draft_text
    );

    // Each person confirmed the host key once, into Leyline's own file.
    for person in [&a, &b] {
        let known = fs::read_to_string(&person.settings.known_hosts).expect("known hosts");
        assert_eq!(known.trim(), HOST_KEY);
    }

    // The stand-in ssh got only the bound key, with the host key checked.
    let log = fs::read_to_string(base.join("ssh.log")).expect("ssh log");
    let pushes: Vec<&str> = log
        .lines()
        .filter(|l| l.contains("git-receive-pack"))
        .collect();
    assert_ne!(pushes.len(), 0);
    for line in log.lines().filter(|l| l.contains("git-")) {
        assert!(line.contains("IdentitiesOnly=yes"), "{line}");
        assert!(line.contains("BatchMode=yes"), "{line}");
        assert!(line.contains("StrictHostKeyChecking=yes"), "{line}");
        assert!(line.contains(".pub"), "{line}");
    }
}

#[test]
fn https_remotes_and_unsafe_config_are_refused() {
    let git = system_git();
    let base = tempfile::tempdir().expect("temp dir");
    let base = fs::canonicalize(base.path()).expect("canonical");
    let root = base.join("ws");
    copy_tree(
        &Path::new(env!("CARGO_MANIFEST_DIR")).join("tests/fixtures/valid-workspace"),
        &root,
    );
    setup_git(&git, &root, &["init", "-q", "-b", "main"]);
    setup_git(&git, &root, &["add", "--all"]);
    setup_git(&git, &root, &["commit", "-q", "-m", "Seed"]);
    let settings = GitSettings {
        git: git.clone(),
        ssh: PathBuf::from("/usr/bin/ssh"),
        known_hosts: base.join("state/known_hosts"),
    };
    let open = || {
        let folder = FolderSource::open(&root).expect("folder");
        let workspace = Workspace::read(&folder, &Limits::default());
        GitWorkspace::open(&settings, &workspace, &folder)
    };
    // No upstream yet: it opens, so its saves are committed (ADR 0029),
    // and every operation that needs the remote refuses it.
    assert!(matches!(
        open().expect("opens without an upstream").status(),
        Err(GitError::NoUpstream { .. })
    ));
    setup_git(
        &git,
        &root,
        &[
            "remote",
            "add",
            "origin",
            "https://user:token@example.com/x.git",
        ],
    );
    setup_git(&git, &root, &["config", "branch.main.remote", "origin"]);
    setup_git(
        &git,
        &root,
        &["config", "branch.main.merge", "refs/heads/main"],
    );
    let git_ws = open().expect("opens");
    let mut local = GitLocal::default();
    local
        .set_author(GitAuthor {
            name: "Ann".to_owned(),
            email: "ann@example.com".to_owned(),
        })
        .expect("author");
    match git_ws.fetch(&local, &GitCancel::new()) {
        Err(GitError::HttpsNotYet { url }) => {
            assert_eq!(url, "https://example.com/x.git");
        }
        other => panic!("https is refused: {other:?}"),
    }
    // A key outside the allow list turns git operations off, naming it.
    setup_git(
        &git,
        &root,
        &["config", "filter.lfs.smudge", "git-lfs smudge %f"],
    );
    assert_eq!(
        open().err(),
        Some(GitError::ConfigKey {
            key: "filter.lfs.smudge".to_owned(),
            file: ".git/config".to_owned(),
        })
    );
    setup_git(&git, &root, &["config", "--unset", "filter.lfs.smudge"]);
    // `user.name` and `user.email` are allowed (decided on 2026-12-08);
    // `user.signingKey` is not.
    setup_git(&git, &root, &["config", "user.name", "Ann"]);
    setup_git(&git, &root, &["config", "user.email", "ann@example.com"]);
    open().expect("user.name and user.email are allowed");
    setup_git(&git, &root, &["config", "user.signingKey", "x"]);
    assert!(matches!(open(), Err(GitError::ConfigKey { key, .. }) if key == "user.signingkey"));
    setup_git(&git, &root, &["config", "--unset", "user.signingKey"]);
    setup_git(&git, &root, &["config", "core.hooksPath", ".githooks"]);
    assert!(matches!(open(), Err(GitError::ConfigKey { .. })));
    setup_git(&git, &root, &["config", "--unset", "core.hooksPath"]);
    open().expect("opens again");
    // Submodules turn them off too.
    fs::write(root.join(".gitmodules"), "").expect("gitmodules");
    assert_eq!(open().err(), Some(GitError::Submodules));
    fs::remove_file(root.join(".gitmodules")).expect("rm");
    // A detached HEAD has no branch.
    setup_git(&git, &root, &["checkout", "-q", "--detach"]);
    assert_eq!(open().err(), Some(GitError::Detached));
    setup_git(&git, &root, &["checkout", "-q", "main"]);
    // A workspace inside a repository above it gets no git operations.
    let outer = base.join("outer");
    copy_tree(
        &Path::new(env!("CARGO_MANIFEST_DIR")).join("tests/fixtures/valid-workspace"),
        &outer.join("inner"),
    );
    setup_git(&git, &outer, &["init", "-q", "-b", "main"]);
    let folder = FolderSource::open(&outer.join("inner")).expect("inner");
    let workspace = Workspace::read(&folder, &Limits::default());
    assert_eq!(
        GitWorkspace::open(&settings, &workspace, &folder).err(),
        Some(GitError::NotAtTop)
    );
}

#[test]
fn a_hook_in_the_repository_never_runs() {
    let git = system_git();
    let base = tempfile::tempdir().expect("temp dir");
    let base = fs::canonicalize(base.path()).expect("canonical");
    let root = base.join("ws");
    copy_tree(
        &Path::new(env!("CARGO_MANIFEST_DIR")).join("tests/fixtures/valid-workspace"),
        &root,
    );
    setup_git(&git, &root, &["init", "-q", "-b", "main"]);
    setup_git(&git, &root, &["add", "--all"]);
    setup_git(&git, &root, &["commit", "-q", "-m", "Seed"]);
    setup_git(
        &git,
        &root,
        &["remote", "add", "origin", "git@example.com:x.git"],
    );
    setup_git(&git, &root, &["config", "branch.main.remote", "origin"]);
    setup_git(
        &git,
        &root,
        &["config", "branch.main.merge", "refs/heads/main"],
    );
    // The repository names its own author; the commit still carries the
    // one from local state.
    setup_git(&git, &root, &["config", "user.name", "Someone Else"]);
    setup_git(&git, &root, &["config", "user.email", "else@example.com"]);
    let marker = base.join("hook-ran");
    let hook = root.join(".git/hooks/pre-commit");
    fs::write(&hook, format!("#!/bin/sh\ntouch '{}'\n", marker.display())).expect("hook");
    fs::set_permissions(&hook, fs::Permissions::from_mode(0o755)).expect("chmod");
    // A filter named by .gitattributes, without a definition in config.
    fs::write(root.join(".gitattributes"), "*.md filter=evil\n").expect("attributes");
    let settings = GitSettings {
        git: git.clone(),
        ssh: PathBuf::from("/usr/bin/ssh"),
        known_hosts: base.join("state/known_hosts"),
    };
    let folder = FolderSource::open(&root).expect("folder");
    let workspace = Workspace::read(&folder, &Limits::default());
    let git_ws = GitWorkspace::open(&settings, &workspace, &folder).expect("open");
    let mut local = GitLocal::default();
    local
        .set_author(GitAuthor {
            name: "Ann".to_owned(),
            email: "ann@example.com".to_owned(),
        })
        .expect("author");
    let text = fs::read_to_string(root.join(NOTE)).expect("note") + "\nMore.\n";
    fs::write(root.join(NOTE), text).expect("edit");
    let paths = vec![NOTE.to_owned()];
    // Without an author there is no commit.
    assert_eq!(
        git_ws.commit(
            &leyline_core::GitCommitRequest {
                paths: &paths,
                message: "Edit"
            },
            &GitLocal::default()
        ),
        Err(GitError::NoAuthor)
    );
    // A path that did not change is refused.
    assert!(matches!(
        git_ws.commit(
            &leyline_core::GitCommitRequest {
                paths: &[RESOURCE.to_owned()],
                message: "Edit"
            },
            &local
        ),
        Err(GitError::NotChanged { .. })
    ));
    git_ws
        .commit(
            &leyline_core::GitCommitRequest {
                paths: &paths,
                message: "Edit",
            },
            &local,
        )
        .expect("commit");
    assert!(!marker.exists(), "the repository's hook ran");
    let author = setup_git(&git, &root, &["log", "-1", "--format=%an <%ae>"]);
    assert_eq!(author, "Ann <ann@example.com>");
    // .gitattributes stays uncommitted: only the named path was committed.
    let status = git_ws.status().expect("status");
    assert!(
        status
            .changes
            .iter()
            .any(|c| c.path == ".gitattributes" && !c.leyline && !c.tracked)
    );
}
