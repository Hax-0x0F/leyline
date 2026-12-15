//! A commit for each save, and a fetch and fast-forward by themselves
//! (ADR 0029).
//!
//! Clones of one bare remote with a copy of the synthetic `valid-workspace`
//! fixture, worked on through the core's runner with the git found on
//! `PATH`, which the test fails without. The remote is reached over the SSH
//! transport through a stand-in `ssh` script, as in `git_two_people.rs`; a
//! file next to it says whether it answers, refuses the key as `ssh` does
//! with `BatchMode=yes`, or hangs as `ssh` does while an agent waits for a
//! confirmation. Nothing reaches a network, and the key is a synthetic
//! public key file with no private key.

use std::fs;
use std::os::unix::fs::PermissionsExt;
use std::path::{Path, PathBuf};
use std::process::Command;
use std::time::{Duration, Instant};

use leyline_core::{
    Base, DeleteTarget, FolderSource, GitAuthor, GitCancel, GitError, GitLocal, GitSettings,
    GitWorkspace, Limits, NoteChange, PushApproval, SaveCommit, SaveCommitted, SavedChange,
    SecretCheck, SyncResult, Workspace,
};

const NOTE: &str = "spaces/lab/notes/router01.md";
const OTHER_NOTE: &str = "spaces/lab/notes/howto/backup.md";
const RESOURCE: &str = "spaces/lab/resources/router01.yml";
const HOST_KEY: &str =
    "example.com ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIHBm9gzgThkmHzSKF9aBG2fBZ4xEKkkF0r0SRt1oZpmd";
const PUBLIC_KEY: &str = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIGQ2NjYzMjE4YjJkNjVmZTQ5ZDk0NjQ5N2E0ZGM1 test@example.com\n";
const SECURITY_KEY: &str = "sk-ssh-ed25519@openssh.com AAAAGnNrLXNzaC1lZDI1NTE5QG9wZW5zc2guY29tAAAAIGQ2NjYzMjE4YjJkNjVmZTQ5ZDk0NjQ5N2E0ZGM1AAAABHNzaDo= test@example.com\n";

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

/// A stand-in for `ssh`. It logs its arguments and the variables that
/// could make `ssh` ask the person, answers the core's probe of the host
/// key, refuses an unknown key as `ssh` does with `StrictHostKeyChecking`,
/// and then does what `ssh.mode` says: `ok` runs the command git asked for
/// on this computer, `denied` refuses the key as `ssh` does with
/// `BatchMode=yes` when it would need a passphrase, `hang` waits as `ssh`
/// does while an agent waits for a confirmation.
fn fake_ssh(dir: &Path, exec_path: &str) -> PathBuf {
    let script = format!(
        r#"#!/bin/sh
log='{log}'
printf '%s\n' "$*" >> "$log"
printf 'env askpass=%s require=%s display=%s\n' "${{SSH_ASKPASS-}}" "${{SSH_ASKPASS_REQUIRE-}}" "${{DISPLAY-}}" >> "$log"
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
mode=$(cat '{mode}' 2>/dev/null || echo ok)
case "$mode" in
  denied)
    echo 'git@example.com: Permission denied (publickey).' >&2
    exit 255 ;;
  hang)
    sleep 30
    exit 255 ;;
esac
PATH='{exec_path}':/usr/bin:/bin
export PATH
exec /bin/sh -c "$1"
"#,
        log = dir.join("ssh.log").display(),
        mode = dir.join("ssh.mode").display(),
        host_key = HOST_KEY,
        exec_path = exec_path,
    );
    let path = dir.join("fake-ssh");
    fs::write(&path, script).expect("write fake ssh");
    fs::set_permissions(&path, fs::Permissions::from_mode(0o755)).expect("chmod");
    path
}

/// A stand-in that says `version` and runs the real git. The git on a test
/// computer may lack the security fix (Apple's 2.54.0 does), which turns a
/// fetch by itself off; the tests of that fetch need one that has it.
fn git_saying(dir: &Path, git: &Path, name: &str, version: &str) -> PathBuf {
    let script = format!(
        "#!/bin/sh\nif [ \"$1\" = --version ]; then echo 'git version {version}'; exit 0; fi\nexec '{}' \"$@\"\n",
        git.display()
    );
    let path = dir.join(name);
    fs::write(&path, script).expect("write git stand-in");
    fs::set_permissions(&path, fs::Permissions::from_mode(0o755)).expect("chmod");
    path
}

struct World {
    _temp: tempfile::TempDir,
    base: PathBuf,
    git: PathBuf,
    /// The same git, saying a version with the security fix.
    fixed_git: PathBuf,
    ssh: PathBuf,
    remote: PathBuf,
}

impl World {
    /// A bare remote with the fixture as its first commit.
    fn new() -> World {
        let git = system_git();
        let temp = tempfile::tempdir().expect("temp dir");
        let base = fs::canonicalize(temp.path()).expect("canonical");
        let exec_path = setup_git(&git, &base, &["--exec-path"]);
        let ssh = fake_ssh(&base, &exec_path);
        let remote = base.join("remote.git");
        setup_git(
            &git,
            &base,
            &["init", "-q", "--bare", "-b", "main", "remote.git"],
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
        let fixed_git = git_saying(&base, &git, "fixed-git", "2.56.1");
        World {
            _temp: temp,
            base,
            git,
            fixed_git,
            ssh,
            remote,
        }
    }

    fn mode(&self, mode: &str) {
        fs::write(self.base.join("ssh.mode"), mode).expect("mode");
    }

    fn ssh_log(&self) -> String {
        fs::read_to_string(self.base.join("ssh.log")).unwrap_or_default()
    }

    fn person(&self, name: &str) -> Person {
        let root = self.base.join(name);
        setup_git(
            &self.git,
            &self.base,
            &["clone", "-q", &self.remote.display().to_string(), name],
        );
        let url = format!("ssh://example.com{}", self.remote.display());
        setup_git(&self.git, &root, &["remote", "set-url", "origin", &url]);
        let key = self.base.join(format!("{name}.pub"));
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
        let known_hosts = self.base.join(format!("{name}-state")).join("known_hosts");
        fs::create_dir_all(known_hosts.parent().expect("parent")).expect("state");
        // The host key was confirmed before, as the person would by hand.
        fs::write(&known_hosts, format!("{HOST_KEY}\n")).expect("known hosts");
        Person {
            settings: GitSettings {
                git: self.fixed_git.clone(),
                ssh: self.ssh.clone(),
                known_hosts,
            },
            root,
            local,
            url,
        }
    }
}

struct Person {
    root: PathBuf,
    settings: GitSettings,
    local: GitLocal,
    url: String,
}

impl Person {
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

    fn run(&self, git: &Path, args: &[&str]) -> String {
        setup_git(git, &self.root, args)
    }

    /// Saves a note through the core, as the app does, and gives the paths
    /// the save reports.
    fn save_note(&self, path: &str, text: &str) -> SavedChange {
        let workspace = self.workspace();
        let version = workspace.document(path).expect("note").version;
        let saved = workspace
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
            .expect("save note");
        SavedChange::new(
            leyline_core::SaveAction::Change,
            None,
            vec!["Router".to_owned()],
            [saved.path],
        )
    }

    /// Commits a save as the shell does after it.
    fn commit(&self, git: &GitWorkspace, change: &SavedChange, message: &str) -> SaveCommitted {
        git.commit_save(
            &SaveCommit {
                paths: &change.paths,
                message,
            },
            &self.local,
        )
        .expect("commit the save")
    }

    fn push(&self, git: &GitWorkspace) {
        let info = git.push_info(&self.local).expect("push info");
        git.push(
            &PushApproval {
                url: info.url,
                remote_branch: info.remote_branch,
                head: info.head,
                new_remote_confirmed: true,
            },
            &self.local,
            &GitCancel::new(),
        )
        .expect("push");
    }
}

fn files_of(person: &Person, git: &Path, commit: &str) -> Vec<String> {
    let out = person.run(
        git,
        &[
            "show",
            "--no-renames",
            "--name-only",
            "--format=",
            commit,
            "--",
        ],
    );
    out.lines()
        .filter(|l| !l.is_empty())
        .map(str::to_owned)
        .collect()
}

/// The subcommand of a call in the runner's log, after `--git-dir`,
/// `--work-tree` and the `-c` switches.
fn subcommand(call: &[String]) -> &str {
    let mut args = call.iter().skip(2);
    while let Some(arg) = args.next() {
        if arg == "-c" {
            args.next();
        } else {
            return arg;
        }
    }
    ""
}

fn porcelain(person: &Person, git: &Path) -> Vec<String> {
    person
        .run(git, &["status", "--porcelain", "--untracked-files=all"])
        .lines()
        .map(str::to_owned)
        .collect()
}

#[test]
fn each_save_is_one_commit_of_only_the_paths_it_wrote() {
    let world = World::new();
    let ann = world.person("Ann");
    let git = ann.git();
    let head_before = ann.run(&world.git, &["rev-parse", "HEAD"]);

    // Another change in the working tree, made outside Leyline, and a file
    // Leyline does not know.
    fs::write(
        ann.root.join(OTHER_NOTE),
        ann.read(OTHER_NOTE) + "\nChanged by another tool.\n",
    )
    .expect("other change");
    fs::write(ann.root.join("notes.txt"), "not Leyline's\n").expect("other file");
    // A change that another tool staged.
    fs::write(ann.root.join("STAGED.md"), "Staged by another tool.\n").expect("staged change");
    ann.run(&world.git, &["add", "STAGED.md"]);

    let note = ann.read(NOTE).replace("ether1", "ether2");
    let change = ann.save_note(NOTE, &note);
    assert_eq!(change.paths, [NOTE]);
    let SaveCommitted::Commit { id, paths } = ann.commit(&git, &change, "Change note Router 01")
    else {
        panic!("the save was not committed");
    };
    assert_eq!(paths, [NOTE]);
    assert_eq!(files_of(&ann, &world.git, &id), [NOTE]);
    assert_eq!(
        ann.run(&world.git, &["rev-parse", "HEAD~1"]),
        head_before,
        "one commit on top, nothing rewritten"
    );
    // One line, no body, as the author in local state.
    assert_eq!(
        ann.run(&world.git, &["log", "-1", "--format=%B"]),
        "Change note Router 01"
    );
    assert_eq!(
        ann.run(&world.git, &["log", "-1", "--format=%an <%ae>"]),
        "Ann <ann@example.com>"
    );
    // The other changes are still there and not committed.
    let left = porcelain(&ann, &world.git);
    assert!(left.iter().any(|l| l.ends_with(OTHER_NOTE)), "{left:?}");
    assert!(left.iter().any(|l| l.ends_with("notes.txt")), "{left:?}");
    assert!(
        left.contains(&"A  STAGED.md".to_owned()),
        "still staged: {left:?}"
    );
    assert!(!left.iter().any(|l| l.ends_with(NOTE)), "{left:?}");

    // A folder stands for the tracked files below it that changed, never
    // for an untracked one: Leyline did not write that.
    fs::write(
        ann.root.join("spaces/lab/resources/scratch.txt"),
        "not Leyline's\n",
    )
    .expect("untracked file");
    fs::write(ann.root.join(RESOURCE), ann.read(RESOURCE) + "# changed\n").expect("change");
    let folder = SavedChange::new(
        leyline_core::SaveAction::Delete,
        None,
        vec![],
        ["spaces/lab/resources".to_owned()],
    );
    let SaveCommitted::Commit { paths, .. } = ann.commit(&git, &folder, "Change resources") else {
        panic!("the folder's tracked change was not committed");
    };
    assert_eq!(paths, [RESOURCE]);
    assert!(
        porcelain(&ann, &world.git).contains(&"?? spaces/lab/resources/scratch.txt".to_owned()),
        "the untracked file stays out"
    );

    // A save of the same text: nothing to commit.
    let again = ann.save_note(NOTE, &note);
    assert_eq!(
        ann.commit(&git, &again, "Change note Router 01"),
        SaveCommitted::NothingChanged
    );

    // A message of more than one line is refused, and so is a save without
    // an author: the change stays written and waits.
    let note = note.replace("ether2", "ether3");
    let change = ann.save_note(NOTE, &note);
    assert_eq!(
        git.commit_save(
            &SaveCommit {
                paths: &change.paths,
                message: "Change note\n\nWith a body",
            },
            &ann.local,
        ),
        Err(GitError::BadMessage)
    );
    assert_eq!(
        git.commit_save(
            &SaveCommit {
                paths: &change.paths,
                message: "Change note Router 01",
            },
            &GitLocal::default(),
        ),
        Err(GitError::NoAuthor)
    );
    assert!(ann.read(NOTE).contains("ether3"));
    assert!(
        porcelain(&ann, &world.git)
            .iter()
            .any(|l| l.ends_with(NOTE))
    );
    // Once the author is there, the waiting save is committed.
    assert!(matches!(
        ann.commit(&git, &change, "Change note Router 01"),
        SaveCommitted::Commit { .. }
    ));
}

#[test]
fn a_name_in_another_unicode_form_is_committed_and_an_unseen_file_is_an_error() {
    let world = World::new();
    let ann = world.person("Ann");
    let git = ann.git();

    // "Zażół" with its marks as separate characters (NFD), as another tool
    // or a sync tool can leave it on disk. Git on macOS lists it in NFC.
    let nfd = "spaces/lab/notes/Zaz\u{307}o\u{301}\u{142}.md";
    fs::write(ann.root.join(nfd), "# Za\u{17c}\u{f3}\u{142}\n").expect("note");
    let change = SavedChange::new(
        leyline_core::SaveAction::Add,
        None,
        vec![],
        [nfd.to_owned()],
    );
    let SaveCommitted::Commit { id, paths } = ann.commit(&git, &change, "Add note Zażół") else {
        panic!("the note was not committed");
    };
    assert_eq!(paths.len(), 1);
    assert_eq!(files_of(&ann, &world.git, &id).len(), 1);
    assert_eq!(porcelain(&ann, &world.git), [] as [String; 0]);

    // A file that the repository's .gitignore leaves out is not committed,
    // and the save says so instead of nothing.
    fs::write(ann.root.join(".gitignore"), "ignored.md\n").expect("ignore");
    ann.run(&world.git, &["add", ".gitignore"]);
    ann.run(&world.git, &["commit", "-q", "-m", "Ignore"]);
    let ignored = "spaces/lab/notes/ignored.md";
    fs::write(ann.root.join(ignored), "# Ignored\n").expect("note");
    let change = SavedChange::new(
        leyline_core::SaveAction::Add,
        None,
        vec![],
        [ignored.to_owned()],
    );
    assert_eq!(
        git.commit_save(
            &SaveCommit {
                paths: &change.paths,
                message: "Add note Ignored",
            },
            &ann.local,
        ),
        Err(GitError::Unseen {
            path: ignored.to_owned()
        })
    );
    // A save of a tracked file's same text is still nothing to commit.
    let same = SavedChange::new(
        leyline_core::SaveAction::Change,
        None,
        vec![],
        [NOTE.to_owned()],
    );
    assert_eq!(
        ann.commit(&git, &same, "Change note Router 01"),
        SaveCommitted::NothingChanged
    );
}

#[test]
fn undo_is_a_new_commit_and_nothing_is_rewritten() {
    let world = World::new();
    let ann = world.person("Ann");
    let git = ann.git();
    let first = ann.run(&world.git, &["rev-parse", "HEAD"]);
    let original = ann.read(NOTE);

    // A save, then Undo, which writes the previous text and commits it.
    let change = ann.save_note(NOTE, &original.replace("ether1", "ether9"));
    let SaveCommitted::Commit { id: saved, .. } = ann.commit(&git, &change, "Change note") else {
        panic!("not committed");
    };
    let undo = ann.save_note(NOTE, &original);
    let SaveCommitted::Commit { id: undone, .. } = ann.commit(&git, &undo, "Change note") else {
        panic!("Undo was not committed");
    };
    assert_eq!(ann.run(&world.git, &["rev-parse", "HEAD~1"]), saved);
    assert_eq!(ann.run(&world.git, &["rev-parse", "HEAD~2"]), first);
    assert_eq!(ann.read(NOTE), original);
    let tree = |c: &str| ann.run(&world.git, &["rev-parse", &format!("{c}^{{tree}}")]);
    assert_eq!(tree(&undone), tree(&first));

    // A deletion with the references it clears is one commit; its Undo
    // puts the files back and is another.
    let folder = ann.folder();
    let workspace = ann.workspace();
    let limits = Limits::default();
    let plan = workspace
        .plan_deletion(&folder, DeleteTarget::Object(RESOURCE), &limits)
        .expect("plan");
    let check = workspace
        .start_deletion(&folder, &plan, &limits)
        .expect("start");
    let trash = world.base.join("Trash");
    fs::create_dir_all(&trash).expect("trash");
    let mut moved = Vec::new();
    for (n, item) in check.items.iter().enumerate() {
        let target = trash.join(format!("{n}"));
        fs::rename(&item.location, &target).expect("move to the Trash");
        moved.push((item.location.clone(), target));
    }
    workspace
        .finish_deletion(&folder, check, &limits)
        .expect("finish");
    let deletion = SavedChange::deletion(&plan);
    assert!(deletion.paths.contains(&RESOURCE.to_owned()));
    let SaveCommitted::Commit { id: deleted, paths } =
        ann.commit(&git, &deletion, "Delete resource router01")
    else {
        panic!("the deletion was not committed");
    };
    assert!(paths.contains(&RESOURCE.to_owned()));
    assert!(
        paths.iter().all(|p| deletion.paths.contains(p)),
        "{paths:?}"
    );
    assert!(
        porcelain(&ann, &world.git).is_empty(),
        "the deletion left nothing behind"
    );

    for (from, to) in moved.iter().rev() {
        fs::rename(to, from).expect("put back");
    }
    let workspace = ann.workspace();
    workspace
        .restore_references(&folder, &plan, &limits)
        .expect("restore");
    let restored = SavedChange::restored(&plan);
    let SaveCommitted::Commit { id: back, .. } =
        ann.commit(&git, &restored, "Restore resource router01")
    else {
        panic!("Undo of the deletion was not committed");
    };
    assert_eq!(ann.run(&world.git, &["rev-parse", "HEAD~1"]), deleted);
    assert_eq!(tree(&back), tree(&first));
    assert_eq!(porcelain(&ann, &world.git), [] as [std::string::String; 0]);
}

#[test]
fn undo_of_a_space_deletion_commits_no_file_leyline_did_not_write() {
    let world = World::new();
    let ann = world.person("Ann");
    let git = ann.git();
    let first = ann.run(&world.git, &["rev-parse", "HEAD"]);
    // Files in the space's folder that Leyline does not read and git does
    // not track: they go to the Trash with the folder and come back.
    let others = ["spaces/lab/scratch.txt", "spaces/lab/.DS_Store"];
    for other in others {
        fs::write(ann.root.join(other), "not Leyline's\n").expect("other file");
    }

    let folder = ann.folder();
    let workspace = ann.workspace();
    let limits = Limits::default();
    let plan = workspace
        .plan_deletion(&folder, DeleteTarget::Space("lab"), &limits)
        .expect("plan");
    let check = workspace
        .start_deletion(&folder, &plan, &limits)
        .expect("start");
    let trash = world.base.join("Trash");
    fs::create_dir_all(&trash).expect("trash");
    let mut moved = Vec::new();
    for (n, item) in check.items.iter().enumerate() {
        let target = trash.join(format!("{n}"));
        fs::rename(&item.location, &target).expect("move to the Trash");
        moved.push((item.location.clone(), target));
    }
    workspace
        .finish_deletion(&folder, check, &limits)
        .expect("finish");
    let SaveCommitted::Commit { paths, .. } =
        ann.commit(&git, &SavedChange::deletion(&plan), "Delete space Lab")
    else {
        panic!("the deletion was not committed");
    };
    assert!(paths.contains(&"spaces/lab/space.yml".to_owned()));
    assert_eq!(porcelain(&ann, &world.git), [] as [String; 0]);

    // Undo: the folder comes back with the other files. Its commit takes
    // the files Leyline read and the references it put back, and leaves
    // the other files untracked, as they were.
    for (from, to) in moved.iter().rev() {
        fs::rename(to, from).expect("put back");
    }
    ann.workspace()
        .restore_references(&folder, &plan, &limits)
        .expect("restore");
    let restored = SavedChange::restored(&plan);
    assert!(!restored.paths.contains(&"spaces/lab".to_owned()));
    let SaveCommitted::Commit { id: back, paths } =
        ann.commit(&git, &restored, "Restore space Lab")
    else {
        panic!("Undo was not committed");
    };
    assert!(
        paths.iter().all(|p| !others.contains(&p.as_str())),
        "{paths:?}"
    );
    assert_eq!(files_of(&ann, &world.git, &back), paths);
    let tree = |c: &str| ann.run(&world.git, &["rev-parse", &format!("{c}^{{tree}}")]);
    assert_eq!(tree(&back), tree(&first));
    let mut left = porcelain(&ann, &world.git);
    left.sort();
    assert_eq!(
        left,
        ["?? spaces/lab/.DS_Store", "?? spaces/lab/scratch.txt"]
    );
}

#[test]
fn a_fetch_by_itself_moves_forward_and_leaves_a_diverged_branch_alone() {
    let world = World::new();
    let ann = world.person("Ann");
    let bo = world.person("Bo");
    let ann_git = ann.git();
    let bo_git = bo.git();

    // Nothing new.
    assert_eq!(
        bo_git.sync(&bo.local, &GitCancel::new()),
        Ok(SyncResult::NothingNew)
    );

    // Ann saves and pushes; Bo moves forward by himself.
    let change = ann.save_note(NOTE, &ann.read(NOTE).replace("ether1", "ether2"));
    ann.commit(&ann_git, &change, "Change note Router 01");
    ann.push(&ann_git);
    let ann_head = ann.run(&world.git, &["rev-parse", "HEAD"]);
    let logged = bo_git.calls().len();
    assert_eq!(
        bo_git.sync(&bo.local, &GitCancel::new()),
        Ok(SyncResult::FastForward {
            head: ann_head.clone()
        })
    );
    let forward_calls = bo_git.calls().split_off(logged);
    assert!(bo.read(NOTE).contains("ether2"));

    // Ann pushes again while Bo has an uncommitted change in a tracked
    // file: nothing moves.
    let change = ann.save_note(OTHER_NOTE, &(ann.read(OTHER_NOTE) + "\nMore.\n"));
    ann.commit(&ann_git, &change, "Change note Backup");
    ann.push(&ann_git);
    fs::write(
        bo.root.join(RESOURCE),
        bo.read(RESOURCE) + "# Bo's own edit\n",
    )
    .expect("Bo edits");
    assert_eq!(
        bo_git.sync(&bo.local, &GitCancel::new()),
        Ok(SyncResult::Waiting {
            paths: vec![RESOURCE.to_owned()]
        })
    );
    assert_eq!(bo.run(&world.git, &["rev-parse", "HEAD"]), ann_head);

    // Bo commits a save of his own: the branches diverged, and nothing is
    // merged by itself. The working tree and HEAD stay as they were.
    let bo_change = SavedChange::new(
        leyline_core::SaveAction::Change,
        None,
        vec![],
        [RESOURCE.to_owned()],
    );
    let SaveCommitted::Commit { id: bo_head, .. } =
        bo.commit(&bo_git, &bo_change, "Change resource router01")
    else {
        panic!("Bo's save was not committed");
    };
    let resource = bo.read(RESOURCE);
    assert_eq!(
        bo_git.sync(&bo.local, &GitCancel::new()),
        Ok(SyncResult::Diverged)
    );
    assert_eq!(bo.run(&world.git, &["rev-parse", "HEAD"]), bo_head);
    assert_eq!(bo.read(RESOURCE), resource);
    assert!(!bo.read(OTHER_NOTE).contains("More."));
    assert!(!bo.root.join(".git/MERGE_HEAD").exists());
    // The fetch happened: the remote's commit shows as not pulled.
    assert_eq!(bo_git.status().expect("status").not_pulled_count, 1);

    // The fast-forward by itself ran only these subcommands, and its one
    // merge was `--ff-only` (ADR 0029, section 2). The runner refuses a
    // forbidden argument before it logs a call, so the log shows only
    // which calls ran.
    let allowed = [
        "config",
        "fetch",
        "merge",
        "merge-base",
        "rev-list",
        "rev-parse",
        "status",
        "symbolic-ref",
    ];
    let mut merges = 0;
    for call in &forward_calls {
        let sub = subcommand(call);
        assert!(allowed.contains(&sub), "an unexpected call: {call:?}");
        if sub == "merge" {
            merges += 1;
            assert!(call.iter().any(|a| a == "--ff-only"), "{call:?}");
        }
    }
    assert_eq!(merges, 1, "{forward_calls:?}");
}

#[test]
fn a_fetch_by_itself_changes_nothing_and_never_holds_a_save() {
    let world = World::new();
    let ann = world.person("Ann");
    let bo = world.person("Bo");
    let ann_git = ann.git();
    let bo_git = bo.git();
    let change = ann.save_note(NOTE, &ann.read(NOTE).replace("ether1", "ether2"));
    ann.commit(&ann_git, &change, "Change note Router 01");
    ann.push(&ann_git);

    // The fetch alone changes no file, the index or the branch.
    let head = bo.run(&world.git, &["rev-parse", "HEAD"]);
    bo_git
        .fetch_by_itself(&bo.local, &GitCancel::new())
        .expect("fetch");
    assert_eq!(bo.run(&world.git, &["rev-parse", "HEAD"]), head);
    assert!(!bo.read(NOTE).contains("ether2"));
    assert_eq!(bo_git.status().expect("status").not_pulled_count, 1);
    // The fast-forward then needs no remote.
    world.mode("denied");
    assert!(matches!(
        bo_git.fast_forward_if_clean(),
        Ok(SyncResult::FastForward { .. })
    ));
    assert!(bo.read(NOTE).contains("ether2"));

    // A remote that does not answer: a save is committed while the fetch
    // waits, on the same repository.
    world.mode("hang");
    let started = Instant::now();
    std::thread::scope(|scope| {
        let fetch = scope.spawn(|| {
            bo_git.fetch_by_itself(&bo.local, &GitCancel::with_limit(Duration::from_secs(8)))
        });
        while !world.ssh_log().contains("upload-pack") {
            assert!(
                started.elapsed() < Duration::from_secs(8),
                "ssh never started"
            );
            std::thread::yield_now();
        }
        let save = bo.save_note(OTHER_NOTE, &(bo.read(OTHER_NOTE) + "\nMeanwhile.\n"));
        assert!(matches!(
            bo.commit(&bo_git, &save, "Change note Backup"),
            SaveCommitted::Commit { .. }
        ));
        assert!(!fetch.is_finished(), "the save waited for the fetch");
        assert!(fetch.join().expect("fetch thread").is_err());
    });
}

#[test]
fn a_fetch_by_itself_stops_instead_of_asking() {
    let world = World::new();
    let ann = world.person("Ann");
    let git = ann.git();
    let head = ann.run(&world.git, &["rev-parse", "HEAD"]);

    // A key that needs a passphrase or an agent's confirmation: `ssh`
    // refuses it in batch mode, and nothing could ask.
    world.mode("denied");
    let refused = git.sync(&ann.local, &GitCancel::new());
    assert!(
        matches!(refused, Err(GitError::KeyRefused { .. })),
        "{refused:?}"
    );
    let log = world.ssh_log();
    assert!(log.contains("BatchMode=yes"), "{log}");
    assert!(
        log.contains("env askpass= require=never display=\n"),
        "{log}"
    );

    // An agent that waits for a confirmation: the fetch ends at its own
    // time limit.
    world.mode("hang");
    let started = Instant::now();
    let waited = git.sync(&ann.local, &GitCancel::with_limit(Duration::from_secs(2)));
    assert!(
        matches!(waited, Err(GitError::TimedOut { .. })),
        "{waited:?}"
    );
    assert!(started.elapsed() < Duration::from_secs(15));
    world.mode("ok");

    // An unknown host key is a question for a fetch by hand; nothing is
    // kept.
    let mut stranger = ann.settings.clone();
    stranger.known_hosts = world.base.join("stranger").join("known_hosts");
    fs::create_dir_all(stranger.known_hosts.parent().expect("parent")).expect("state");
    let unknown = GitWorkspace::open(&stranger, &ann.workspace(), &ann.folder())
        .expect("open")
        .sync(&ann.local, &GitCancel::new());
    assert!(matches!(unknown, Err(GitError::HostKey(_))), "{unknown:?}");
    assert!(!stranger.known_hosts.exists());

    // A security key needs a touch: `ssh` is not even started.
    let before = world.ssh_log().len();
    let mut touchy = ann.local.clone();
    let key = world.base.join("touch.pub");
    fs::write(&key, SECURITY_KEY).expect("key");
    touchy
        .bind_key(&ann.url, &key.display().to_string())
        .expect("bind");
    assert_eq!(
        git.sync(&touchy, &GitCancel::new()),
        Err(GitError::NeedsTouch)
    );
    assert_eq!(world.ssh_log().len(), before);

    // A git that may lack the security fix pulls nothing by itself.
    let mut old = ann.settings.clone();
    old.git = git_saying(&world.base, &world.git, "old-git", "2.54.0");
    let off = GitWorkspace::open(&old, &ann.workspace(), &ann.folder())
        .expect("open")
        .sync(&ann.local, &GitCancel::new());
    assert!(matches!(off, Err(GitError::AutoPullOff { .. })), "{off:?}");
    assert_eq!(world.ssh_log().len(), before);

    assert_eq!(ann.run(&world.git, &["rev-parse", "HEAD"]), head);
}

#[test]
fn a_repository_without_a_remote_gets_its_commits() {
    let world = World::new();
    let root = world.base.join("alone");
    copy_tree(
        &Path::new(env!("CARGO_MANIFEST_DIR")).join("tests/fixtures/valid-workspace"),
        &root,
    );
    setup_git(&world.git, &root, &["init", "-q", "-b", "main"]);
    let person = Person {
        settings: GitSettings {
            git: world.git.clone(),
            ssh: world.ssh.clone(),
            known_hosts: world.base.join("alone-state/known_hosts"),
        },
        local: {
            let mut local = GitLocal::default();
            local
                .set_author(GitAuthor {
                    name: "Cy".to_owned(),
                    email: "cy@example.com".to_owned(),
                })
                .expect("author");
            local
        },
        url: String::new(),
        root,
    };
    let git = person.git();
    // The first commit, as a new repository's (#96): every file named.
    let all: Vec<String> = person
        .run(&world.git, &["ls-files", "--others", "--exclude-standard"])
        .lines()
        .map(str::to_owned)
        .collect();
    let change = SavedChange::new(leyline_core::SaveAction::Add, None, vec![], all);
    assert!(matches!(
        person.commit(&git, &change, "Add workspace"),
        SaveCommitted::Commit { .. }
    ));
    assert_eq!(
        porcelain(&person, &world.git),
        [] as [std::string::String; 0]
    );
    // Fetch and push refuse it, as before.
    assert!(matches!(
        git.sync(&person.local, &GitCancel::new()),
        Err(GitError::NoUpstream { .. })
    ));
}
