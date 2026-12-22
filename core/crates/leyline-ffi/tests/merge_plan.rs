//! The merge by object and field through the FFI (ADR 0033, section 10):
//! the plan, the preview, the confirm step (Finish) and the counts in
//! words. A throwaway repository from the core's synthetic
//! `valid-workspace` fixture with a conflict that git cannot merge; no
//! remote is reached. Fails, never skips, without git on `PATH`.

use std::collections::BTreeMap;
use std::fs;
use std::path::{Path, PathBuf};
use std::process::Command;
use std::sync::{Arc, Mutex};

use leyline_ffi::git::{GitFailure, GitPaths};
use leyline_ffi::logins::{HelperPaths, KeychainError, KeychainStore, Logins, open_logins};
use leyline_ffi::merge_plan::{
    MergeChangedBy, MergeChoiceWhy, MergePick, MergePlaceKind, MergeResultKind, MergeSide,
};
use leyline_ffi::{default_limits, open_workspace};

const ROUTER: &str = "spaces/lab/resources/router01.yml";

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

fn git_in(git: &Path, dir: &Path, args: &[&str]) -> (bool, String) {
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
    (
        output.status.success(),
        String::from_utf8_lossy(&output.stdout).trim().to_owned(),
    )
}

fn setup(git: &Path, dir: &Path, args: &[&str]) -> String {
    let (ok, out) = git_in(git, dir, args);
    assert!(ok, "git {args:?} failed");
    out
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

fn edit(root: &Path, path: &str, from: &str, to: &str) {
    let text = fs::read_to_string(root.join(path)).expect("read");
    assert!(text.contains(from));
    fs::write(root.join(path), text.replacen(from, to, 1)).expect("write");
}

struct Fixture {
    git: PathBuf,
    root: PathBuf,
    base: PathBuf,
    _temp: tempfile::TempDir,
}

/// This computer changed `address` and `version`, the remote changed
/// `address` and `tags`: a choice for the address, the rest combined.
fn merging() -> Fixture {
    let git = system_git();
    let temp = tempfile::tempdir().expect("temp");
    let base = fs::canonicalize(temp.path()).expect("canonical");
    let root = base.join("ws");
    copy_tree(
        &Path::new(env!("CARGO_MANIFEST_DIR"))
            .join("../leyline-core/tests/fixtures/valid-workspace"),
        &root,
    );
    setup(&git, &root, &["init", "-q", "-b", "main"]);
    setup(&git, &root, &["add", "-A"]);
    setup(&git, &root, &["commit", "-q", "-m", "base"]);
    setup(&git, &root, &["checkout", "-q", "-b", "theirs"]);
    edit(
        &root,
        ROUTER,
        "address: 192.0.2.1\n",
        "address: 192.0.2.9\n",
    );
    edit(
        &root,
        ROUTER,
        "tags: [core, edge]",
        "tags: [core, edge, lab]",
    );
    setup(&git, &root, &["commit", "-q", "-a", "-m", "theirs"]);
    let theirs = setup(&git, &root, &["rev-parse", "HEAD"]);
    setup(&git, &root, &["checkout", "-q", "main"]);
    edit(
        &root,
        ROUTER,
        "address: 192.0.2.1\n",
        "address: 192.0.2.7\n",
    );
    edit(&root, ROUTER, "version: \"7.24.7\"", "version: \"7.25.0\"");
    setup(&git, &root, &["commit", "-q", "-a", "-m", "mine"]);
    setup(
        &git,
        &root,
        &["update-ref", "refs/remotes/origin/main", &theirs],
    );
    setup(
        &git,
        &root,
        &["config", "remote.origin.url", "ssh://example.com/ws.git"],
    );
    setup(&git, &root, &["config", "branch.main.remote", "origin"]);
    setup(
        &git,
        &root,
        &["config", "branch.main.merge", "refs/heads/main"],
    );
    let (merged, _) = git_in(
        &git,
        &root,
        &["merge", "--no-edit", "--no-ff", "refs/remotes/origin/main"],
    );
    assert!(!merged, "the merge must stop on a conflict");
    Fixture {
        git,
        root,
        base,
        _temp: temp,
    }
}

fn open(fixture: &Fixture) -> (Arc<leyline_ffi::git::GitRepo>, Arc<Logins>) {
    let workspace = open_workspace(fixture.root.display().to_string(), default_limits())
        .expect("open workspace");
    let logins = open_logins(
        Arc::clone(&workspace),
        fixture.root.display().to_string(),
        Arc::new(Memory::default()),
        HelperPaths {
            vault_helper: "/synthetic/no-such-helper".to_owned(),
            bw_program: None,
            bw_data: fixture.base.join("bw").display().to_string(),
        },
        15,
    )
    .expect("logins");
    logins
        .set_git_author("Ann".to_owned(), "ann@example.com".to_owned())
        .expect("author");
    let repo = workspace
        .open_git(GitPaths {
            git: fixture.git.display().to_string(),
            ssh: "/usr/bin/ssh".to_owned(),
            known_hosts: fixture.base.join("state/known_hosts").display().to_string(),
        })
        .expect("open git");
    (repo, logins)
}

#[test]
fn the_plan_the_preview_and_finish_through_the_ffi() {
    let fixture = merging();
    let (repo, logins) = open(&fixture);
    let working = fs::read_to_string(fixture.root.join(ROUTER)).expect("read");
    assert!(working.contains("<<<<<<<"));

    let plan = repo.merge_plan().expect("plan");
    assert_eq!(plan.files.len(), 1);
    let file = &plan.files[0];
    assert_eq!(file.path, ROUTER);
    assert!(file.by_hand.is_none());
    let combined: Vec<(&str, MergeChangedBy)> = file
        .changes
        .iter()
        .map(|c| {
            assert_eq!(c.place.kind, MergePlaceKind::Field);
            assert!(c.place.id.is_some());
            (c.place.name.as_str(), c.by)
        })
        .collect();
    assert!(combined.contains(&("version", MergeChangedBy::Mine)));
    assert!(combined.contains(&("tags", MergeChangedBy::Theirs)));
    assert_eq!(file.choices.len(), 1);
    let choice = &file.choices[0];
    assert_eq!(choice.place.name, "address");
    assert_eq!(choice.why, MergeChoiceWhy::BothChanged);
    assert_eq!(choice.mine.as_deref(), Some("address: 192.0.2.7"));
    assert_eq!(choice.theirs.as_deref(), Some("address: 192.0.2.9"));
    // Reading the plan wrote nothing.
    assert_eq!(
        fs::read_to_string(fixture.root.join(ROUTER)).expect("read"),
        working
    );

    // Without the choice there is no Finish, and it writes nothing.
    let open_preview = repo
        .merge_preview(plan.token.clone(), Vec::new())
        .expect("preview");
    assert!(!open_preview.can_finish);
    assert_eq!(open_preview.missing, [choice.id]);
    assert_eq!(open_preview.results[0].kind, MergeResultKind::Open);
    match repo.finish_merge_plan(plan.token.clone(), Vec::new(), Arc::clone(&logins)) {
        Err(GitFailure::ChoicesMissing { paths }) => assert_eq!(paths, [ROUTER]),
        Err(other) => panic!("{other:?}"),
        Ok(_) => panic!("finished without the choice"),
    }
    assert_eq!(
        fs::read_to_string(fixture.root.join(ROUTER)).expect("read"),
        working
    );

    // The person chooses the remote's address; the preview is whole.
    let picks = vec![MergePick {
        id: choice.id,
        side: MergeSide::Theirs,
    }];
    let preview = repo
        .merge_preview(plan.token.clone(), picks.clone())
        .expect("preview");
    assert!(preview.can_finish && preview.problems.is_empty());
    let text = preview.results[0].text.as_deref().expect("text");
    assert!(text.contains("address: 192.0.2.9\n"));
    assert!(text.contains("version: \"7.25.0\"\n"));
    assert!(text.contains("[core, edge, lab]"));

    // A stale token is refused before anything is written.
    assert!(matches!(
        repo.finish_merge_plan("0".repeat(64), picks.clone(), Arc::clone(&logins)),
        Err(GitFailure::SheetOutOfDate)
    ));

    // Counts before Finish: one change here, one waiting.
    let counts = repo.sync_counts().expect("counts");
    assert_eq!(counts.not_sent, 1);
    assert!(counts.changes_waiting);

    let done = repo
        .finish_merge_plan(plan.token, picks, Arc::clone(&logins))
        .expect("finish");
    assert_eq!(done.commit.len(), 40);
    assert!(!fixture.root.join(".git/MERGE_HEAD").exists());
    let merged = fs::read_to_string(fixture.root.join(ROUTER)).expect("read");
    assert!(merged.contains("address: 192.0.2.9\n") && merged.contains("7.25.0"));
    // The commit details stay available for More › Info.
    let status = repo.status().expect("status");
    assert_eq!(status.not_pushed_count, 2);
    assert_ne!(status.not_pushed.len(), 0);
    let counts = repo.sync_counts().expect("counts");
    assert_eq!(counts.not_sent, 2);
    assert!(!counts.changes_waiting);
}

#[test]
fn a_failing_check_blocks_finish_through_the_ffi() {
    let git = system_git();
    let temp = tempfile::tempdir().expect("temp");
    let base = fs::canonicalize(temp.path()).expect("canonical");
    let root = base.join("ws");
    copy_tree(
        &Path::new(env!("CARGO_MANIFEST_DIR"))
            .join("../leyline-core/tests/fixtures/valid-workspace"),
        &root,
    );
    setup(&git, &root, &["init", "-q", "-b", "main"]);
    setup(&git, &root, &["add", "-A"]);
    setup(&git, &root, &["commit", "-q", "-m", "base"]);
    setup(&git, &root, &["checkout", "-q", "-b", "theirs"]);
    edit(&root, ROUTER, "type: device\n", "type: not-a-type\n");
    setup(&git, &root, &["commit", "-q", "-a", "-m", "theirs"]);
    let theirs = setup(&git, &root, &["rev-parse", "HEAD"]);
    setup(&git, &root, &["checkout", "-q", "main"]);
    edit(&root, ROUTER, "category: router\n", "category: switch\n");
    setup(&git, &root, &["commit", "-q", "-a", "-m", "mine"]);
    setup(
        &git,
        &root,
        &["update-ref", "refs/remotes/origin/main", &theirs],
    );
    setup(
        &git,
        &root,
        &["config", "remote.origin.url", "ssh://example.com/ws.git"],
    );
    setup(&git, &root, &["config", "branch.main.remote", "origin"]);
    setup(
        &git,
        &root,
        &["config", "branch.main.merge", "refs/heads/main"],
    );
    let (merged, _) = git_in(
        &git,
        &root,
        &["merge", "--no-edit", "--no-ff", "refs/remotes/origin/main"],
    );
    assert!(!merged);
    let fixture = Fixture {
        git,
        root,
        base,
        _temp: temp,
    };
    let (repo, logins) = open(&fixture);
    let working = fs::read_to_string(fixture.root.join(ROUTER)).expect("read");
    let plan = repo.merge_plan().expect("plan");
    assert_eq!(plan.files[0].choices.len(), 0);
    let preview = repo
        .merge_preview(plan.token.clone(), Vec::new())
        .expect("preview");
    assert!(!preview.can_finish);
    assert!(preview.problems.iter().any(|p| p.path == ROUTER));
    match repo.finish_merge_plan(plan.token, Vec::new(), logins) {
        Err(GitFailure::CheckFailed { problems }) => {
            assert!(problems.iter().any(|p| p.path == ROUTER));
        }
        Err(other) => panic!("{other:?}"),
        Ok(_) => panic!("a failing check must block Finish"),
    }
    assert_eq!(
        fs::read_to_string(fixture.root.join(ROUTER)).expect("read"),
        working,
        "nothing was written"
    );
    assert!(fixture.root.join(".git/MERGE_HEAD").exists());
}

/// The remote's text of "## B" opens a code block and never closes it, which
/// swallows "## C": the remote's "## B" before this computer's "## C" is not
/// a note that reads back.
#[test]
fn choices_that_do_not_fit_are_their_own_failure_through_the_ffi() {
    const NOTE: &str = "spaces/lab/notes/fit.md";
    let git = system_git();
    let temp = tempfile::tempdir().expect("temp");
    let base = fs::canonicalize(temp.path()).expect("canonical");
    let root = base.join("ws");
    copy_tree(
        &Path::new(env!("CARGO_MANIFEST_DIR"))
            .join("../leyline-core/tests/fixtures/valid-workspace"),
        &root,
    );
    setup(&git, &root, &["init", "-q", "-b", "main"]);
    fs::create_dir_all(root.join("spaces/lab/notes")).expect("mkdir");
    fs::write(root.join(NOTE), "# T\nintro\n## B\none\n## C\ntwo\n").expect("write");
    setup(&git, &root, &["add", "-A"]);
    setup(&git, &root, &["commit", "-q", "-m", "base"]);
    setup(&git, &root, &["checkout", "-q", "-b", "theirs"]);
    edit(
        &root,
        NOTE,
        "one\n## C\ntwo\n",
        "one theirs\n```\ncode\n## C\ntwo theirs\n",
    );
    setup(&git, &root, &["commit", "-q", "-a", "-m", "theirs"]);
    let theirs = setup(&git, &root, &["rev-parse", "HEAD"]);
    setup(&git, &root, &["checkout", "-q", "main"]);
    edit(&root, NOTE, "one\n", "one mine\n");
    edit(&root, NOTE, "two\n", "two mine\n");
    setup(&git, &root, &["commit", "-q", "-a", "-m", "mine"]);
    setup(
        &git,
        &root,
        &["update-ref", "refs/remotes/origin/main", &theirs],
    );
    setup(
        &git,
        &root,
        &["config", "remote.origin.url", "ssh://example.com/ws.git"],
    );
    setup(&git, &root, &["config", "branch.main.remote", "origin"]);
    setup(
        &git,
        &root,
        &["config", "branch.main.merge", "refs/heads/main"],
    );
    let (merged, _) = git_in(
        &git,
        &root,
        &["merge", "--no-edit", "--no-ff", "refs/remotes/origin/main"],
    );
    assert!(!merged);
    let fixture = Fixture {
        git,
        root,
        base,
        _temp: temp,
    };
    let (repo, logins) = open(&fixture);
    let working = fs::read_to_string(fixture.root.join(NOTE)).expect("read");
    let plan = repo.merge_plan().expect("plan");
    let id = |heading: &str| {
        plan.files[0]
            .choices
            .iter()
            .find(|c| c.place.name.ends_with(heading))
            .expect(heading)
            .id
    };
    let picks = vec![
        MergePick {
            id: id("## B"),
            side: MergeSide::Theirs,
        },
        MergePick {
            id: id("## C"),
            side: MergeSide::Mine,
        },
    ];
    let preview = repo
        .merge_preview(plan.token.clone(), picks.clone())
        .expect("preview");
    assert_eq!(preview.unfit, [NOTE]);
    assert!(!preview.can_finish);
    match repo.finish_merge_plan(plan.token, picks, logins) {
        Err(GitFailure::ChoicesDoNotFit { paths }) => assert_eq!(paths, [NOTE]),
        Err(other) => panic!("{other:?}"),
        Ok(_) => panic!("finished with choices that do not fit"),
    }
    assert_eq!(
        fs::read_to_string(fixture.root.join(NOTE)).expect("read"),
        working,
        "nothing was written"
    );
}
