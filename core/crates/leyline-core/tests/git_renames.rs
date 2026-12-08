//! Rename suggestions for broken note links from git's history (issue
//! #54, ADR 0025, section 10), with the git found on `PATH`. The test
//! fails, never skips, without git.

use std::fs;
use std::path::{Path, PathBuf};
use std::process::Command;

use leyline_core::{FolderSource, GitSettings, GitWorkspace, Limits, LinkState, Workspace};

fn system_git() -> PathBuf {
    let path = std::env::var_os("PATH").expect("PATH is set");
    std::env::split_paths(&path)
        .map(|dir| dir.join("git"))
        .find(|candidate| candidate.is_file())
        .expect("git must be installed for this test; it never skips")
}

fn setup_git(git: &Path, dir: &Path, args: &[&str]) {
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

const LINKING: &str = "spaces/lab/notes/links.md";

#[test]
#[allow(clippy::too_many_lines)]
fn a_renamed_note_is_suggested_first() {
    let git = system_git();
    let base = tempfile::tempdir().expect("temp dir");
    let base = fs::canonicalize(base.path()).expect("canonical");
    let root = base.join("ws");
    copy_tree(
        &Path::new(env!("CARGO_MANIFEST_DIR")).join("tests/fixtures/valid-workspace"),
        &root,
    );
    fs::write(
        root.join(LINKING),
        "# Links\n\nSee [the router](router01.md) and [backups](howto/backup.md).\n",
    )
    .expect("note");
    // Another note with the same file name as the old one, elsewhere.
    fs::create_dir_all(root.join("spaces/hosting/notes")).expect("mkdir");
    fs::write(root.join("spaces/hosting/notes/router01.md"), "# Other\n").expect("note");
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
    // Renamed twice outside Leyline, in two commits, and once more, so
    // the chain is followed to the note that is there now.
    setup_git(
        &git,
        &root,
        &[
            "mv",
            "spaces/lab/notes/router01.md",
            "spaces/lab/notes/edge.md",
        ],
    );
    setup_git(&git, &root, &["commit", "-q", "-m", "Rename"]);
    setup_git(
        &git,
        &root,
        &[
            "mv",
            "spaces/lab/notes/edge.md",
            "spaces/lab/notes/howto/edge-router.md",
        ],
    );
    setup_git(&git, &root, &["commit", "-q", "-m", "Move"]);

    let folder = FolderSource::open(&root).expect("folder");
    let workspace = Workspace::read(&folder, &Limits::default());
    let settings = GitSettings {
        git: git.clone(),
        ssh: PathBuf::from("/usr/bin/ssh"),
        known_hosts: base.join("state/known_hosts"),
    };
    let git_ws = GitWorkspace::open(&settings, &workspace, &folder).expect("open");
    let missing = "spaces/lab/notes/router01.md";
    assert_eq!(
        git_ws.renamed(missing).expect("renamed").as_deref(),
        Some("spaces/lab/notes/howto/edge-router.md")
    );
    // The broken link still has the same-name suggestion from memory.
    let links = workspace.links(LINKING).expect("links");
    let LinkState::Broken { suggestions, .. } = &links[0].state else {
        panic!("the link is broken: {:?}", links[0].state);
    };
    assert_eq!(
        suggestions,
        &vec!["spaces/hosting/notes/router01.md".to_owned()]
    );
    // With git, the rename comes first.
    assert_eq!(
        workspace.note_suggestions(LINKING, missing, Some(&git_ws)),
        vec![
            "spaces/lab/notes/howto/edge-router.md".to_owned(),
            "spaces/hosting/notes/router01.md".to_owned(),
        ]
    );
    // Without git, only the same name.
    assert_eq!(
        workspace.note_suggestions(LINKING, missing, None),
        vec!["spaces/hosting/notes/router01.md".to_owned()]
    );
    // A path git never had, and one that was only deleted.
    assert_eq!(
        git_ws.renamed("spaces/lab/notes/never.md").expect("never"),
        None
    );
    setup_git(
        &git,
        &root,
        &["rm", "-q", "spaces/lab/notes/howto/backup.md"],
    );
    setup_git(&git, &root, &["commit", "-q", "-m", "Remove"]);
    assert_eq!(
        git_ws
            .renamed("spaces/lab/notes/howto/backup.md")
            .expect("deleted"),
        None
    );
    // A path that is not in the workspace is refused before git runs.
    assert!(git_ws.renamed("../outside.md").is_err());
    let calls = git_ws.calls();
    assert!(calls.iter().any(|c| c.iter().any(|a| a == "--follow")));
    assert!(
        calls
            .iter()
            .filter(|c| c.iter().any(|a| a == "log" || a == "diff-tree"))
            .all(|c| c.iter().any(|a| a == "--no-textconv")
                && c.iter().any(|a| a == "--no-ext-diff"))
    );
}
