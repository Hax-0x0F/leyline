//! Making a git workspace and cloning one (ADR 0030, section 6).
//!
//! A new repository with its first commit, a folder workspace made a
//! repository, a clone of a local bare remote, and clones refused for a
//! symbolic link, a `.gitmodules` file, a submodule entry, two names that
//! APFS takes for one file and a missing `leyline.yml`, each leaving the
//! working tree empty. Every call goes
//! through the core's runner with the git found on `PATH`, which the test
//! fails without (it never skips). The remote is reached over the SSH
//! transport through a stand-in `ssh` script, as in `git_two_people.rs`:
//! the runner itself never allows the `file` protocol. Nothing reaches a
//! network, and the key is a synthetic public key file with no private
//! key.

use std::fs;
use std::os::unix::fs::PermissionsExt;
use std::path::{Path, PathBuf};
use std::process::Command;

use leyline_core::{
    ChangeKind, CloneProblem, FolderSource, GitAuthor, GitCancel, GitError, GitLocal, GitSettings,
    GitWorkspace, Limits, MAX_GIT_COMMITS, NewRepository, NewWorkspaceFolder, PushApproval,
    SaveCommit, SaveCommitted, Workspace, create_workspace, remote_view,
};

const HOST_KEY: &str =
    "example.com ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIHBm9gzgThkmHzSKF9aBG2fBZ4xEKkkF0r0SRt1oZpmd";
const PUBLIC_KEY: &str = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIGQ2NjYzMjE4YjJkNjVmZTQ5ZDk0NjQ5N2E0ZGM1 test@example.com\n";
const WORKSPACE_FILE: &str =
    "schema: leyline/v0\nkind: workspace\nid: aaaaaaaa-0000-4000-8000-0000000000aa\nname: Team\n";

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

fn fixture() -> PathBuf {
    Path::new(env!("CARGO_MANIFEST_DIR")).join("tests/fixtures/valid-workspace")
}

/// A stand-in for `ssh`, as in `git_two_people.rs`: it answers the core's
/// probe with the host's key, refuses an unknown key as `ssh` does with
/// `StrictHostKeyChecking=yes`, and otherwise runs the command git asked
/// for on this computer.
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
  echo 'example.com: Permission denied (publickey).' >&2
  exit 255
fi
if ! grep -qxF '{HOST_KEY}' "$known" 2>/dev/null; then
  echo 'No ED25519 host key is known for example.com and you have requested strict checking.' >&2
  echo 'Host key verification failed.' >&2
  exit 255
fi
PATH='{exec_path}':/usr/bin:/bin
export PATH
exec /bin/sh -c "$1"
"#,
    );
    let path = dir.join("fake-ssh");
    fs::write(&path, script).expect("write fake ssh");
    fs::set_permissions(&path, fs::Permissions::from_mode(0o755)).expect("chmod");
    path
}

/// A temporary folder with git, the stand-in `ssh`, the settings, and a
/// key bound to the URLs the test uses.
struct Lab {
    _dir: tempfile::TempDir,
    base: PathBuf,
    git: PathBuf,
    settings: GitSettings,
    key: PathBuf,
}

impl Lab {
    fn new() -> Lab {
        let git = system_git();
        let dir = tempfile::tempdir().expect("temp dir");
        let base = fs::canonicalize(dir.path()).expect("canonical");
        let exec_path = setup_git(&git, &base, &["--exec-path"]);
        let ssh = fake_ssh(&base, &exec_path);
        let key = base.join("me.pub");
        fs::write(&key, PUBLIC_KEY).expect("key");
        Lab {
            settings: GitSettings {
                git: git.clone(),
                ssh,
                known_hosts: base.join("state").join("known_hosts"),
            },
            _dir: dir,
            base,
            git,
            key,
        }
    }

    /// Local state with an author and the key bound to `url`.
    fn local(&self, url: &str) -> GitLocal {
        let mut local = GitLocal::default();
        local
            .set_author(GitAuthor {
                name: "Ann".to_owned(),
                email: "ann@example.com".to_owned(),
            })
            .expect("author");
        local
            .bind_key(url, &self.key.display().to_string())
            .expect("bind");
        local
    }

    /// A bare remote whose default branch is `branch`, with one commit made
    /// by `fill` in a seed folder. Gives the SSH URL of the remote.
    fn remote(&self, name: &str, branch: &str, fill: impl FnOnce(&Path)) -> String {
        let remote = self.base.join(format!("{name}.git"));
        setup_git(
            &self.git,
            &self.base,
            &["init", "-q", "--bare", "-b", branch, &format!("{name}.git")],
        );
        let seed = self.base.join(format!("{name}-seed"));
        fs::create_dir_all(&seed).expect("seed");
        setup_git(&self.git, &seed, &["init", "-q", "-b", branch]);
        fill(&seed);
        setup_git(&self.git, &seed, &["add", "--all"]);
        setup_git(&self.git, &seed, &["commit", "-q", "-m", "Seed"]);
        setup_git(
            &self.git,
            &seed,
            &["push", "-q", &remote.display().to_string(), branch],
        );
        format!("ssh://example.com{}", remote.display())
    }

    /// A new folder for a clone, with `git init` run in it.
    fn new_repository(&self, name: &str) -> NewRepository {
        let parent = FolderSource::open(&self.base).expect("parent");
        NewRepository::init_in_new_folder(&self.settings, &parent, name).expect("init")
    }
}

/// Runs an operation; the first time the host key is unknown, confirms it
/// as the person would, and runs it again.
fn with_host_key<T>(
    confirm: impl Fn(&leyline_core::HostKeyQuestion),
    mut op: impl FnMut() -> Result<T, GitError>,
) -> Result<T, GitError> {
    match op() {
        Err(GitError::HostKey(question)) => {
            assert_eq!(question.host, "example.com");
            assert!(!question.changed());
            confirm(&question);
            op()
        }
        other => other,
    }
}

/// The names in a folder, sorted.
fn names(folder: &Path) -> Vec<String> {
    let mut names: Vec<String> = fs::read_dir(folder)
        .expect("list")
        .map(|e| e.expect("entry").file_name().to_string_lossy().into_owned())
        .collect();
    names.sort();
    names
}

fn workspace(path: &Path) -> (Workspace, FolderSource) {
    let folder = FolderSource::open(path).expect("folder");
    (Workspace::read(&folder, &Limits::default()), folder)
}

/// No call of the runner is `checkout`, `clone` or any other subcommand
/// that ADR 0025, section 7, never allows.
fn assert_no_forbidden(calls: &[Vec<String>]) {
    for call in calls {
        for argument in call {
            assert!(
                !matches!(
                    argument.as_str(),
                    "checkout" | "clone" | "reset" | "restore" | "switch" | "--force" | "--hard"
                ),
                "{call:?}"
            );
        }
    }
}

#[test]
#[allow(clippy::too_many_lines)]
fn a_new_repository_commits_its_workspace_file_and_gets_one_remote() {
    let lab = Lab::new();
    let parent = FolderSource::open(&lab.base).expect("parent");
    create_workspace(
        &parent,
        NewWorkspaceFolder::New("Lab"),
        "Lab",
        &Limits::default(),
    )
    .expect("workspace file");
    let root = lab.base.join("Lab");
    let (_, folder) = workspace(&root);
    let made = NewRepository::init(&lab.settings, &folder).expect("init");
    let init = made.calls().into_iter().next().expect("one call");
    assert!(
        init.contains(&"--initial-branch=main".to_owned()),
        "{init:?}"
    );
    assert!(init.contains(&"--template=".to_owned()), "{init:?}");
    assert!(
        !root.join(".git/hooks").exists(),
        "no template, so no hooks"
    );
    assert_eq!(
        NewRepository::init(&lab.settings, &folder).map(|_| ()),
        Err(GitError::AlreadyRepository)
    );

    // The workspace is read again as a repository, and its file is the
    // first commit, as a save's.
    let (read, folder) = workspace(&root);
    let git = GitWorkspace::open(&lab.settings, &read, &folder).expect("open git");
    let url = format!("ssh://example.com{}", lab.base.join("lab.git").display());
    let local = lab.local(&url);
    let paths = vec!["leyline.yml".to_owned()];
    let committed = git
        .commit_save(
            &SaveCommit {
                paths: &paths,
                message: "Add workspace Lab",
            },
            &local,
        )
        .expect("first commit");
    assert!(
        matches!(&committed, SaveCommitted::Commit { paths, .. } if paths == &["leyline.yml"]),
        "{committed:?}"
    );
    let status = git.status();
    assert_eq!(
        status.map(|s| s.branch),
        Err(GitError::NoUpstream {
            branch: "main".to_owned()
        })
    );

    // A remote: SSH or HTTPS, shown without the user name. A password in
    // the address is refused, and so is plain HTTP.
    assert!(matches!(
        remote_view("https://user:token@example.com/team.git"),
        Err(GitError::PasswordInUrl)
    ));
    assert!(matches!(
        remote_view("http://example.com/team.git"),
        Err(GitError::UnsupportedRemote { .. })
    ));
    let https = remote_view("https://ann@Example.com:8443/team.git").expect("https view");
    assert_eq!(https.host, "example.com");
    assert_eq!(https.port, Some(8443));
    assert_eq!(https.shown, "https://example.com:8443/team.git");
    let view = remote_view(&format!("ssh://git@example.com:2222{}", "/team.git")).expect("view");
    assert_eq!(view.host, "example.com");
    assert_eq!(view.port, Some(2222));
    assert!(!view.shown.contains("git@"), "{}", view.shown);
    setup_git(
        &lab.git,
        &lab.base,
        &["init", "-q", "--bare", "-b", "main", "lab.git"],
    );
    git.set_remote(&url).expect("remote");
    // The same values again are fine; another URL is never written.
    git.set_remote(&url).expect("same remote again");
    assert!(matches!(
        git.set_remote("ssh://example.com/other.git"),
        Err(GitError::RemoteExists { .. })
    ));
    let config = setup_git(&lab.git, &root, &["config", "--local", "--list"]);
    assert!(
        config.contains(&format!("remote.origin.url={url}")),
        "{config}"
    );
    assert!(config.contains("branch.main.remote=origin"), "{config}");
    assert!(
        config.contains("branch.main.merge=refs/heads/main"),
        "{config}"
    );

    // The branch is not on the remote yet: a fetch finds nothing and is
    // not an error.
    with_host_key(
        |q| git.confirm_host_key(q).expect("confirm"),
        || git.fetch(&local, &GitCancel::new()),
    )
    .expect("fetch before the first push");

    // The first push goes through the push sheet's facts.
    let info = git.push_info(&local).expect("push info");
    assert_eq!(info.remote, "origin");
    assert_eq!(info.remote_branch, "main");
    assert_eq!(info.commit_count, 1);
    assert!(!info.pushed_before);
    git.push(
        &PushApproval {
            url: info.url.clone(),
            remote_branch: info.remote_branch.clone(),
            head: info.head.clone(),
            new_remote_confirmed: true,
        },
        &local,
        &GitCancel::new(),
    )
    .expect("push");
    let remote_head = setup_git(
        &lab.git,
        &lab.base.join("lab.git"),
        &["rev-parse", "refs/heads/main"],
    );
    assert_eq!(remote_head, info.head);
    let status = git.status().expect("status");
    assert_eq!(status.not_pushed_count, 0);
    assert_no_forbidden(&git.calls());
}

#[test]
fn a_folder_workspace_made_a_repository_commits_only_leyline_files() {
    let lab = Lab::new();
    let root = lab.base.join("Old");
    copy_tree(&fixture(), &root);
    fs::write(root.join("README.txt"), "Not Leyline's.\n").expect("readme");
    let (_, folder) = workspace(&root);
    NewRepository::init(&lab.settings, &folder).expect("init");
    let (read, folder) = workspace(&root);
    let git = GitWorkspace::open(&lab.settings, &read, &folder).expect("open git");
    let local = lab.local("ssh://example.com/old.git");
    let status_before = git.status();
    assert!(matches!(status_before, Err(GitError::NoUpstream { .. })));
    // Without a remote or a commit, the changes are still listed.
    let changes = git.changes().expect("changes");
    let others: Vec<&str> = changes
        .iter()
        .filter(|c| !c.leyline)
        .map(|c| c.path.as_str())
        .collect();
    assert_eq!(others, ["README.txt"]);
    assert!(changes.iter().any(|c| c.leyline && c.path == "leyline.yml"));
    // The commit sheet's list, from git's status: Leyline's own files and
    // the others.
    let ours: Vec<String> = leyline_files(&root);
    assert!(ours.contains(&"leyline.yml".to_owned()));
    let committed = git
        .commit_save(
            &SaveCommit {
                paths: &ours,
                message: "Add workspace",
            },
            &local,
        )
        .expect("first commit");
    let SaveCommitted::Commit { paths, .. } = committed else {
        panic!("no commit");
    };
    assert_eq!(paths.len(), ours.len());
    assert!(!paths.contains(&"README.txt".to_owned()));
    let untracked = setup_git(
        &lab.git,
        &root,
        &["status", "--porcelain", "--untracked-files=all"],
    );
    assert_eq!(untracked, "?? README.txt");
}

/// Commits everything in `root`, as a tool outside Leyline would.
fn commit_all(git: &Path, root: &Path, message: &str) {
    setup_git(git, root, &["add", "--all"]);
    setup_git(git, root, &["commit", "-q", "--allow-empty", "-m", message]);
}

/// The paths and kinds of the send sheet's files.
fn sent(git: &GitWorkspace, local: &GitLocal) -> (u32, usize, Vec<(String, ChangeKind)>) {
    let info = git.push_info(local).expect("push info");
    let files = info.files.into_iter().map(|f| (f.path, f.kind)).collect();
    (info.commit_count, info.commits.len(), files)
}

#[test]
fn a_send_lists_every_file_of_every_commit_that_leaves() {
    let lab = Lab::new();
    let root = lab.base.join("Team");
    copy_tree(&fixture(), &root);
    let (_, folder) = workspace(&root);
    NewRepository::init(&lab.settings, &folder).expect("init");
    let (read, folder) = workspace(&root);
    let git = GitWorkspace::open(&lab.settings, &read, &folder).expect("open git");
    let url = format!("ssh://example.com{}/team.git", lab.base.display());
    let local = lab.local(&url);
    setup_git(&lab.git, &lab.base, &["init", "-q", "--bare", "team.git"]);
    git.set_remote(&url).expect("remote");

    // The first send, with a file that one commit adds and the next removes.
    let mut expected = leyline_files(&root);
    commit_all(&lab.git, &root, "Add workspace");
    fs::write(root.join("passing.txt"), "Here for one commit.\n").expect("write");
    commit_all(&lab.git, &root, "Add a file");
    fs::remove_file(root.join("passing.txt")).expect("remove");
    commit_all(&lab.git, &root, "Remove it");
    expected.push("passing.txt".to_owned());
    expected.sort();
    let expected: Vec<(String, ChangeKind)> = expected
        .into_iter()
        .map(|p| match p.as_str() {
            "passing.txt" => (p, ChangeKind::Deleted),
            _ => (p, ChangeKind::Added),
        })
        .collect();
    assert_eq!(sent(&git, &local), (3, 3, expected.clone()));

    // The list of commits is cut short; the list of files is not.
    for n in 0..MAX_GIT_COMMITS {
        commit_all(&lab.git, &root, &format!("Empty {n}"));
    }
    let count = u32::try_from(MAX_GIT_COMMITS).expect("count") + 3;
    assert_eq!(sent(&git, &local), (count, MAX_GIT_COMMITS, expected));

    // A later send, with a merge that writes a file neither side had.
    let info = git.push_info(&local).expect("push info");
    with_host_key(
        |q| git.confirm_host_key(q).expect("confirm"),
        || {
            git.push(
                &PushApproval {
                    url: info.url.clone(),
                    remote_branch: info.remote_branch.clone(),
                    head: info.head.clone(),
                    new_remote_confirmed: true,
                },
                &local,
                &GitCancel::new(),
            )
        },
    )
    .expect("push");
    setup_git(&lab.git, &root, &["checkout", "-q", "-b", "side"]);
    fs::write(root.join("side.txt"), "From the side.\n").expect("write");
    commit_all(&lab.git, &root, "Side");
    setup_git(&lab.git, &root, &["checkout", "-q", "main"]);
    fs::write(root.join("main.txt"), "From main.\n").expect("write");
    commit_all(&lab.git, &root, "Main");
    setup_git(
        &lab.git,
        &root,
        &["merge", "-q", "--no-ff", "--no-commit", "side"],
    );
    fs::write(root.join("resolved.txt"), "Only in the merge.\n").expect("write");
    commit_all(&lab.git, &root, "Merge");
    let files = [
        ("main.txt", ChangeKind::Added),
        ("resolved.txt", ChangeKind::Added),
        ("side.txt", ChangeKind::Added),
    ]
    .map(|(path, kind)| (path.to_owned(), kind));
    assert_eq!(sent(&git, &local), (3, 3, files.to_vec()));
    assert_no_forbidden(&git.calls());
}

/// Every file of the fixture's layout in `root`, as paths.
fn leyline_files(root: &Path) -> Vec<String> {
    let mut found = Vec::new();
    let mut stack = vec![PathBuf::new()];
    while let Some(rel) = stack.pop() {
        for entry in fs::read_dir(root.join(&rel)).expect("list") {
            let entry = entry.expect("entry");
            let path = rel.join(entry.file_name());
            if entry.file_type().expect("type").is_dir() {
                if entry.file_name() != ".git" {
                    stack.push(path);
                }
            } else if path != Path::new("README.txt") {
                found.push(path.display().to_string());
            }
        }
    }
    found.sort();
    found
}

/// The `user@host` and the `-p` port that git hands to `ssh` for `url`,
/// read by a stand-in `ssh` that only writes its arguments down.
fn ssh_target(lab: &Lab, url: &str) -> (String, Option<u16>) {
    let out = lab.base.join("ssh-arguments");
    let _ = fs::remove_file(&out);
    let script = lab.base.join("print-ssh");
    fs::write(
        &script,
        format!(
            "#!/bin/sh\nfor a in \"$@\"; do printf '%s\\n' \"$a\"; done > '{}'\nexit 1\n",
            out.display()
        ),
    )
    .expect("script");
    fs::set_permissions(&script, fs::Permissions::from_mode(0o755)).expect("chmod");
    let _ = Command::new(&lab.git)
        .args(["-c", "ssh.variant=ssh", "ls-remote", "--", url])
        .current_dir(&lab.base)
        .env_clear()
        .env("PATH", "/usr/bin:/bin")
        .env("GIT_CONFIG_NOSYSTEM", "1")
        .env("GIT_CONFIG_GLOBAL", "/dev/null")
        .env("GIT_SSH_COMMAND", &script)
        .output()
        .expect("run git");
    let text = fs::read_to_string(&out).expect("git ran ssh");
    let arguments: Vec<&str> = text.lines().collect();
    // The last argument is the command; the one before it is the target.
    let target = arguments[arguments.len() - 2].to_owned();
    let port = arguments
        .iter()
        .position(|a| *a == "-p")
        .map(|i| arguments[i + 1].parse().expect("port"));
    (target, port)
}

#[test]
fn the_host_shown_is_the_host_git_hands_to_ssh() {
    let lab = Lab::new();
    let urls = [
        "git@example.com:team/ws.git",
        "example.com:team/ws.git",
        "ssh://git@example.com/team/ws.git",
        "ssh://example.com:2222/team/ws.git",
        "git+ssh://git@[2001:db8::1]:2222/ws.git",
        "ssh://[2001:db8::1]/ws.git",
        // Git reads these another way than a split at the first `:` or
        // the last `@` would: Leyline must refuse them, not show another
        // host.
        "[git.example.com:x@attacker.example.net]:team/ws.git",
        "[git.example.com:2222]:team/ws.git",
        "git@[2001:db8::1]:ws.git",
        "ssh://x%40attacker.example.net@git.example.com/ws.git",
        "ssh://git@git.example.com%2fx/ws.git",
        "ssh://[git@git.example.com:2222]/ws.git",
        "a@attacker.example.net@git.example.com:ws.git",
    ];
    let mut shown = 0;
    for url in urls {
        let (target, port) = ssh_target(&lab, url);
        let host = target.rsplit_once('@').map_or(target.as_str(), |(_, h)| h);
        match remote_view(url) {
            Ok(view) => {
                assert_eq!(view.host, host, "{url}: git connects to {target}");
                assert_eq!(view.port, port, "{url}");
                shown += 1;
            }
            Err(error) => assert!(
                matches!(error, GitError::UnsupportedRemote { .. }),
                "{url}: {error:?}"
            ),
        }
    }
    assert_eq!(shown, 6, "the plain forms stay usable");
    for refused in &urls[6..] {
        assert!(remote_view(refused).is_err(), "{refused}");
    }
    // A password is refused before git or local state gets it.
    assert_eq!(
        remote_view("ssh://ann:Secret1@git.example.com/ws.git"),
        Err(GitError::PasswordInUrl)
    );
    let made = lab.new_repository("Password");
    let url = "ssh://ann:Secret1@example.com/ws.git";
    assert_eq!(
        made.clone_from(
            url,
            &GitLocal::default(),
            &GitCancel::new(),
            &Limits::default()
        ),
        Err(GitError::PasswordInUrl)
    );
    assert!(
        made.calls()
            .iter()
            .all(|call| !call.iter().any(|a| a.contains("Secret1")))
    );
}

#[test]
fn a_clone_is_fetched_checked_and_then_checked_out() {
    let lab = Lab::new();
    let url = lab.remote("team", "trunk", |seed| {
        copy_tree(&fixture(), seed);
        // Larger than the limit of a single file, but not a file the
        // layout reads: it counts only towards the total.
        fs::create_dir_all(seed.join("docs")).expect("docs");
        fs::write(seed.join("docs/manual.pdf"), vec![b'%'; 2 * 1024 * 1024]).expect("pdf");
    });
    let local = lab.local(&url);
    let made = lab.new_repository("Team");
    assert_eq!(names(made.path()), [".git"]);
    let cloned = with_host_key(
        |q| made.confirm_host_key(q).expect("confirm"),
        || made.clone_from(&url, &local, &GitCancel::new(), &Limits::default()),
    )
    .expect("clone");
    assert_eq!(cloned.branch, "trunk");
    assert!(made.path().join("spaces/lab/notes/router01.md").is_file());
    assert!(made.path().join("docs/manual.pdf").is_file());
    assert_no_forbidden(&made.calls());
    // Git's own path protections hold on every call, whatever git's build
    // turns on, and the fetch checks every object it receives.
    for call in made.calls() {
        for switch in [
            "core.protectHFS=true",
            "core.protectNTFS=true",
            "core.symlinks=false",
        ] {
            assert!(call.iter().any(|a| a == switch), "{switch}: {call:?}");
        }
        if call.iter().any(|a| a == "fetch") {
            assert!(
                call.iter().any(|a| a == "transfer.fsckObjects=true"),
                "{call:?}"
            );
        }
    }
    assert!(made.calls().iter().any(|c| c.iter().any(|a| a == "fetch")));

    // The clone is a workspace with its upstream: nothing to pull or push.
    let (read, folder) = workspace(made.path());
    assert!(read.document("leyline.yml").is_some());
    let git = GitWorkspace::open(&lab.settings, &read, &folder).expect("open git");
    let status = git.status().expect("status");
    assert_eq!(status.branch, "trunk");
    assert_eq!(status.remote, "origin");
    assert_eq!(status.remote_branch, "trunk");
    assert_eq!(status.head.as_deref(), Some(cloned.head.as_str()));
    assert!(status.changes.is_empty(), "{:?}", status.changes);
    assert_eq!(status.not_pulled_count + status.not_pushed_count, 0);
    git.fetch(&local, &GitCancel::new()).expect("fetch");

    // A second clone into the same repository is refused.
    assert!(matches!(
        made.clone_from(&url, &local, &GitCancel::new(), &Limits::default()),
        Err(GitError::NotEmpty { .. })
    ));
}

#[test]
fn a_branch_tip_that_is_a_tag_object_reports_its_commit() {
    let lab = Lab::new();
    let url = lab.remote("tagged", "main", |seed| {
        fs::write(seed.join("leyline.yml"), WORKSPACE_FILE).expect("file");
    });
    let remote = lab.base.join("tagged.git");
    let commit = setup_git(&lab.git, &remote, &["rev-parse", "main"]);
    setup_git(&lab.git, &remote, &["tag", "-a", "v1", "-m", "One", "main"]);
    let tag = setup_git(&lab.git, &remote, &["rev-parse", "v1"]);
    assert_ne!(tag, commit);
    // Git refuses to point a branch at a tag object, so the test writes
    // the loose ref itself, as another tool or server could.
    let branch = remote.join("refs/heads/main");
    assert!(branch.is_file(), "the remote keeps loose refs");
    fs::write(&branch, format!("{tag}\n")).expect("ref");
    let local = lab.local(&url);
    let made = lab.new_repository("Tagged");
    let cloned = with_host_key(
        |q| made.confirm_host_key(q).expect("confirm"),
        || made.clone_from(&url, &local, &GitCancel::new(), &Limits::default()),
    )
    .expect("clone");
    assert_eq!(cloned.head, commit);
    assert_eq!(
        setup_git(&lab.git, made.path(), &["rev-parse", "HEAD"]),
        commit
    );
}

#[test]
fn a_clone_of_an_empty_remote_or_into_a_taken_name_is_refused() {
    let lab = Lab::new();
    setup_git(
        &lab.git,
        &lab.base,
        &["init", "-q", "--bare", "-b", "main", "empty.git"],
    );
    let url = format!("ssh://example.com{}", lab.base.join("empty.git").display());
    let local = lab.local(&url);
    let made = lab.new_repository("Empty");
    let result = with_host_key(
        |q| made.confirm_host_key(q).expect("confirm"),
        || made.clone_from(&url, &local, &GitCancel::new(), &Limits::default()),
    );
    assert_eq!(result.map(|_| ()), Err(GitError::EmptyRemote));
    assert_eq!(names(made.path()), [".git"]);

    let parent = FolderSource::open(&lab.base).expect("parent");
    assert!(matches!(
        NewRepository::init_in_new_folder(&lab.settings, &parent, "Empty"),
        Err(GitError::NotEmpty { .. })
    ));
    assert!(matches!(
        NewRepository::init_in_new_folder(&lab.settings, &parent, "../x"),
        Err(GitError::NotEmpty { .. })
    ));
}

/// Seeds a remote with `fill`, clones it, and checks the refusal and that
/// nothing but `.git` is in the working tree.
fn refused_clone(
    lab: &Lab,
    name: &str,
    fill: impl FnOnce(&Path),
    problem: CloneProblem,
    path: &str,
) {
    let url = lab.remote(name, "main", fill);
    let local = lab.local(&url);
    let made = lab.new_repository(name);
    let result = with_host_key(
        |q| made.confirm_host_key(q).expect("confirm"),
        || made.clone_from(&url, &local, &GitCancel::new(), &Limits::default()),
    );
    let Err(GitError::CloneRefused(refusal)) = result else {
        panic!("{name}: not refused: {result:?}");
    };
    assert_eq!(refusal.problem, problem, "{name}");
    assert_eq!(refusal.path, path, "{name}");
    assert_eq!(
        names(made.path()),
        [".git"],
        "{name}: the working tree stays empty"
    );
    let head = setup_git(&lab.git, made.path(), &["symbolic-ref", "HEAD"]);
    assert!(
        head.starts_with("refs/heads/"),
        "{name}: the branch stays unborn"
    );
    let config = setup_git(&lab.git, made.path(), &["config", "--local", "--list"]);
    assert!(!config.contains("remote."), "{name}: no remote was written");
    assert_no_forbidden(&made.calls());
}

#[test]
fn clones_with_a_link_submodules_or_no_workspace_file_are_refused() {
    let lab = Lab::new();
    refused_clone(
        &lab,
        "link",
        |seed| {
            fs::write(seed.join("leyline.yml"), WORKSPACE_FILE).expect("file");
            fs::create_dir_all(seed.join("docs")).expect("docs");
            std::os::unix::fs::symlink("../../outside", seed.join("docs/link")).expect("link");
        },
        CloneProblem::SymbolicLink,
        "docs/link",
    );
    refused_clone(
        &lab,
        "modules",
        |seed| {
            fs::write(seed.join("leyline.yml"), WORKSPACE_FILE).expect("file");
            fs::write(
                seed.join(".gitmodules"),
                "[submodule \"x\"]\n\tpath = x\n\turl = ssh://example.com/x.git\n",
            )
            .expect("modules");
        },
        CloneProblem::SubmoduleFile,
        ".gitmodules",
    );
    let git = lab.git.clone();
    refused_clone(
        &lab,
        "gitlink",
        move |seed| {
            fs::write(seed.join("leyline.yml"), WORKSPACE_FILE).expect("file");
            // A submodule entry without `.gitmodules`: a commit id at a path,
            // with the empty folder of a submodule that is not checked out,
            // so the seed's `add --all` keeps it.
            fs::create_dir_all(seed.join("vendor/lib")).expect("folder");
            setup_git(
                &git,
                seed,
                &[
                    "update-index",
                    "--add",
                    "--cacheinfo",
                    "160000,0123456789abcdef0123456789abcdef01234567,vendor/lib",
                ],
            );
        },
        CloneProblem::Submodule,
        "vendor/lib",
    );
    let git = lab.git.clone();
    refused_clone(
        &lab,
        "folded",
        move |seed| {
            // Two names that APFS takes for one file. On such a disk the
            // second write replaces the first, so the seed keeps both
            // entries with `core.ignorecase` off.
            fs::write(seed.join("leyline.yml"), WORKSPACE_FILE).expect("file");
            setup_git(&git, seed, &["config", "core.ignorecase", "false"]);
            fs::write(seed.join("notes.md"), "First.\n").expect("first");
            setup_git(&git, seed, &["update-index", "--add", "--", "notes.md"]);
            fs::write(seed.join("note\u{17f}.md"), "Second.\n").expect("second");
            setup_git(
                &git,
                seed,
                &["update-index", "--add", "--", "note\u{17f}.md"],
            );
        },
        CloneProblem::SameName,
        "note\u{17f}.md",
    );
    refused_clone(
        &lab,
        "nofile",
        |seed| {
            fs::write(seed.join("README.md"), "Not a workspace.\n").expect("readme");
        },
        CloneProblem::NoWorkspaceFile,
        "leyline.yml",
    );
    refused_clone(
        &lab,
        "notworkspace",
        |seed| {
            fs::write(
                seed.join("leyline.yml"),
                "schema: leyline/v0\nkind: space\nid: aaaaaaaa-0000-4000-8000-0000000000ab\nname: X\n",
            )
            .expect("file");
        },
        CloneProblem::NotAWorkspace,
        "leyline.yml",
    );
}
