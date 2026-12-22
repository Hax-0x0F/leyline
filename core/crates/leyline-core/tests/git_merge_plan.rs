//! The merge of a conflict by object and field (ADR 0033, section 10).
//!
//! Each test makes a throwaway repository from the synthetic
//! `valid-workspace` fixture, with a base commit, a commit on this
//! computer's branch and one on the remote's, and starts the merge with the
//! system git as a pull would. No remote is reached: the remote-tracking
//! ref is made by hand. Every merge here stops on a conflict that git
//! cannot resolve, which each test checks first. The tests fail without a
//! git; they never skip.

use std::fs;
use std::path::{Path, PathBuf};
use std::process::Command;

use leyline_core::{
    ChangedBy, ChoiceNeeded, DiffPlace, FolderSource, GitAuthor, GitError, GitLocal, GitSettings,
    GitWorkspace, Limits, MergePlan, PlanOutcome, PlanSide, Workspace,
};

const ROUTER: &str = "spaces/lab/resources/router01.yml";
const SERVER: &str = "spaces/lab/resources/server01.yml";
const UNKNOWN: &str = "spaces/lab/resources/unknown-192-0-2-50.yml";
const NOTE: &str = "spaces/lab/notes/router01.md";
const PROCEDURE: &str = "procedures/check-tunnel.md";

const NOTE_BASE: &str = "# Router01\nIntro line.\n## Uplink\nThe uplink is on ether1.\nIt is checked monthly.\n## Access\nUse the bastion.\nAsk before rebooting.\n";

fn system_git() -> PathBuf {
    let path = std::env::var_os("PATH").expect("PATH is set");
    std::env::split_paths(&path)
        .map(|dir| dir.join("git"))
        .find(|candidate| candidate.is_file())
        .expect("git must be installed for this test; it never skips")
}

fn run_git(git: &Path, dir: &Path, args: &[&str]) -> (bool, String) {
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
    (
        output.status.success(),
        String::from_utf8_lossy(&output.stdout).trim().to_owned(),
    )
}

fn setup(git: &Path, dir: &Path, args: &[&str]) -> String {
    let (ok, out) = run_git(git, dir, args);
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

/// A change to a file: replace `from` with `to`, or write the whole text
/// when `from` is empty, or delete the file when `to` is `None`.
struct Change {
    path: &'static str,
    from: &'static str,
    to: Option<&'static str>,
}

fn replace(path: &'static str, from: &'static str, to: &'static str) -> Change {
    Change {
        path,
        from,
        to: Some(to),
    }
}

fn write_all(path: &'static str, text: &'static str) -> Change {
    Change {
        path,
        from: "",
        to: Some(text),
    }
}

fn delete(path: &'static str) -> Change {
    Change {
        path,
        from: "",
        to: None,
    }
}

fn apply(root: &Path, changes: &[Change]) {
    for change in changes {
        let path = root.join(change.path);
        match change.to {
            None => fs::remove_file(&path).expect("delete"),
            Some(to) if change.from.is_empty() => {
                fs::create_dir_all(path.parent().expect("parent")).expect("mkdir");
                fs::write(&path, to).expect("write");
            }
            Some(to) => {
                let text = fs::read_to_string(&path).expect("read");
                assert!(
                    text.contains(change.from),
                    "{} has {:?}",
                    change.path,
                    change.from
                );
                fs::write(&path, text.replacen(change.from, to, 1)).expect("write");
            }
        }
    }
}

struct Merge {
    git: PathBuf,
    root: PathBuf,
    settings: GitSettings,
    local: GitLocal,
    /// The unmerged files as the merge left them, to see that nothing was
    /// written.
    left: Vec<(String, Option<String>)>,
    _temp: tempfile::TempDir,
}

/// A repository with a base commit, this computer's commit and the
/// remote's commit, merged with the system git. Panics unless the merge
/// stops on a conflict.
fn conflict(base: &[Change], mine: &[Change], theirs: &[Change]) -> Merge {
    let git = system_git();
    let temp = tempfile::tempdir().expect("temp");
    let root = temp.path().join("ws");
    copy_tree(
        &Path::new(env!("CARGO_MANIFEST_DIR")).join("tests/fixtures/valid-workspace"),
        &root,
    );
    setup(&git, &root, &["init", "-q", "-b", "main"]);
    apply(&root, base);
    setup(&git, &root, &["add", "-A"]);
    setup(&git, &root, &["commit", "-q", "-m", "base"]);
    setup(&git, &root, &["checkout", "-q", "-b", "theirs"]);
    apply(&root, theirs);
    setup(&git, &root, &["add", "-A"]);
    setup(&git, &root, &["commit", "-q", "-m", "theirs"]);
    let their_head = setup(&git, &root, &["rev-parse", "HEAD"]);
    setup(&git, &root, &["checkout", "-q", "main"]);
    apply(&root, mine);
    setup(&git, &root, &["add", "-A"]);
    setup(&git, &root, &["commit", "-q", "-m", "mine"]);
    setup(
        &git,
        &root,
        &["update-ref", "refs/remotes/origin/main", &their_head],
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
    let (merged, _) = run_git(
        &git,
        &root,
        &["merge", "--no-edit", "--no-ff", "refs/remotes/origin/main"],
    );
    assert!(!merged, "the merge must stop on a conflict");
    assert!(root.join(".git/MERGE_HEAD").exists());
    let mut local = GitLocal::default();
    local
        .set_author(GitAuthor {
            name: "Alice".into(),
            email: "alice@example.com".into(),
        })
        .expect("author");
    let settings = GitSettings {
        git: git.clone(),
        ssh: PathBuf::from("/usr/bin/ssh"),
        known_hosts: temp.path().join("state").join("known_hosts"),
    };
    let mut merge = Merge {
        git,
        root,
        settings,
        local,
        left: Vec::new(),
        _temp: temp,
    };
    merge.left = merge
        .unmerged()
        .into_iter()
        .map(|path| {
            let text = fs::read_to_string(merge.root.join(&path)).ok();
            (path, text)
        })
        .collect();
    merge
}

impl Merge {
    fn folder(&self) -> FolderSource {
        FolderSource::open(&self.root).expect("open folder")
    }

    fn workspace(&self) -> GitWorkspace {
        let folder = self.folder();
        let workspace = Workspace::read(&folder, &Limits::default());
        GitWorkspace::open(&self.settings, &workspace, &folder).expect("open git")
    }

    fn read(&self, path: &str) -> String {
        fs::read_to_string(self.root.join(path)).expect("read")
    }

    fn unmerged(&self) -> Vec<String> {
        let out = setup(
            &self.git,
            &self.root,
            &["diff", "--name-only", "--diff-filter=U"],
        );
        out.lines().map(str::to_owned).collect()
    }

    fn plan(&self) -> MergePlan {
        self.workspace()
            .merge_plan(&Limits::default())
            .expect("merge plan")
    }

    fn finish(&self, plan: &MergePlan, picks: &[(u32, PlanSide)]) -> Result<String, GitError> {
        self.workspace()
            .finish_merge_plan(&plan.token, picks, &self.local, &Limits::default())
    }

    /// Nothing was written: the same files are unmerged, with the text
    /// the merge left, and the merge is still going.
    fn untouched(&self, before: &[String]) {
        assert_eq!(&self.unmerged(), before);
        assert!(self.root.join(".git/MERGE_HEAD").exists());
        for (path, text) in &self.left {
            assert_eq!(
                &fs::read_to_string(self.root.join(path)).ok(),
                text,
                "{path} is as the merge left it"
            );
        }
    }

    fn merged_workspace_is_valid(&self) {
        let workspace = Workspace::read(&self.folder(), &Limits::default());
        let errors: Vec<_> = workspace
            .check()
            .problems
            .iter()
            .filter(|p| p.code.severity() == leyline_core::Severity::Error)
            .map(|p| p.message.clone())
            .collect();
        assert!(errors.is_empty(), "{errors:?}");
    }
}

fn field(place: &DiffPlace) -> Option<&str> {
    match place {
        DiffPlace::Field { field, .. } => Some(field),
        _ => None,
    }
}

fn heading(place: &DiffPlace) -> Option<&str> {
    match place {
        DiffPlace::Section { heading, .. } => Some(heading),
        _ => None,
    }
}

#[test]
fn different_fields_of_one_object_are_combined() {
    let m = conflict(
        &[],
        &[replace(
            ROUTER,
            "address: 192.0.2.1\n",
            "address: 192.0.2.7\n",
        )],
        &[replace(
            ROUTER,
            "tags: [core, edge]",
            "tags: [core, edge, lab]",
        )],
    );
    let before = m.unmerged();
    assert_eq!(before, [ROUTER]);
    let plan = m.plan();
    assert_eq!(plan.files.len(), 1);
    let file = &plan.files[0];
    assert!(file.manual.is_none());
    assert!(file.choices.is_empty(), "no choice is needed");
    let changes: Vec<(&str, ChangedBy)> = file
        .changes
        .iter()
        .map(|c| (field(&c.place).expect("a field"), c.by))
        .collect();
    assert!(changes.contains(&("address", ChangedBy::Mine)));
    assert!(changes.contains(&("tags", ChangedBy::Theirs)));
    // Reading the plan wrote nothing.
    m.untouched(&before);
    let preview = m
        .workspace()
        .merge_preview(&plan.token, &[], &Limits::default())
        .expect("preview");
    assert!(preview.can_finish(), "{preview:?}");
    m.untouched(&before);
    let PlanOutcome::Text(text) = &preview.results[0].outcome else {
        panic!("a text");
    };
    assert!(text.contains("address: 192.0.2.7\n"));
    assert!(text.contains("tags: [core, edge, lab]\n"));
    assert!(!text.contains("<<<<<<<"));

    let head = m.finish(&plan, &[]).expect("finish");
    assert!(!m.root.join(".git/MERGE_HEAD").exists());
    assert_eq!(setup(&m.git, &m.root, &["rev-parse", "HEAD"]), head);
    let result = m.read(ROUTER);
    assert!(
        result.contains("address: 192.0.2.7\n") && result.contains("tags: [core, edge, lab]\n")
    );
    // The rest of the file is exactly as it was.
    assert!(result.contains("facts:\n  interfaces: [ether1, ether2]\n"));
    m.merged_workspace_is_valid();
    // Both sides' changes are in the history of the merge commit.
    let parents = setup(
        &m.git,
        &m.root,
        &["rev-list", "--parents", "-n", "1", "HEAD"],
    );
    assert_eq!(parents.split_whitespace().count(), 3, "a merge commit");
}

#[test]
fn edits_to_two_objects_are_combined_in_one_plan() {
    let m = conflict(
        &[],
        &[
            replace(ROUTER, "address: 192.0.2.1\n", "address: 192.0.2.7\n"),
            replace(SERVER, "category: hypervisor\n", "category: server\n"),
        ],
        &[
            replace(ROUTER, "tags: [core, edge]", "tags: [core, edge, lab]"),
            replace(SERVER, "address: 192.0.2.20\n", "address: 192.0.2.21\n"),
        ],
    );
    assert_eq!(m.unmerged(), [ROUTER, SERVER]);
    let plan = m.plan();
    assert_eq!(plan.files.len(), 2);
    assert!(
        plan.files
            .iter()
            .all(|f| f.choices.is_empty() && f.manual.is_none())
    );
    assert_eq!(plan.choice_ids().len(), 0);
    m.finish(&plan, &[]).expect("finish");
    let router = m.read(ROUTER);
    assert!(router.contains("address: 192.0.2.7\n") && router.contains("[core, edge, lab]"));
    let server = m.read(SERVER);
    assert!(server.contains("category: server\n") && server.contains("address: 192.0.2.21\n"));
    m.merged_workspace_is_valid();
}

#[test]
fn the_same_field_changed_on_both_sides_needs_a_choice() {
    let edits = || {
        (
            [
                replace(ROUTER, "address: 192.0.2.1\n", "address: 192.0.2.7\n"),
                replace(ROUTER, "version: \"7.24.7\"", "version: \"7.25.0\""),
            ],
            [
                replace(ROUTER, "address: 192.0.2.1\n", "address: 192.0.2.9\n"),
                replace(ROUTER, "tags: [core, edge]", "tags: [core, edge, lab]"),
            ],
        )
    };
    for (side, address) in [
        (PlanSide::Mine, "192.0.2.7"),
        (PlanSide::Theirs, "192.0.2.9"),
    ] {
        let (mine, theirs) = edits();
        let m = conflict(&[], &mine, &theirs);
        let before = m.unmerged();
        let plan = m.plan();
        let file = &plan.files[0];
        assert_eq!(file.choices.len(), 1, "only the address");
        let choice = &file.choices[0];
        assert_eq!(field(&choice.place), Some("address"));
        assert_eq!(choice.why, ChoiceNeeded::Both);
        assert_eq!(choice.base.as_deref(), Some("address: 192.0.2.1"));
        assert_eq!(choice.mine.as_deref(), Some("address: 192.0.2.7"));
        assert_eq!(choice.theirs.as_deref(), Some("address: 192.0.2.9"));
        // The fields that do not clash are combined already.
        let by: Vec<(&str, ChangedBy)> = file
            .changes
            .iter()
            .map(|c| (field(&c.place).expect("field"), c.by))
            .collect();
        assert!(by.contains(&("version", ChangedBy::Mine)));
        assert!(by.contains(&("tags", ChangedBy::Theirs)));

        // Without the choice, nothing can finish, and nothing is written.
        let preview = m
            .workspace()
            .merge_preview(&plan.token, &[], &Limits::default())
            .expect("preview");
        assert_eq!(preview.missing, [choice.id]);
        assert!(!preview.can_finish());
        assert_eq!(preview.results[0].outcome, PlanOutcome::Open);
        match m.finish(&plan, &[]) {
            Err(GitError::ChoicesMissing { ids, paths }) => {
                assert_eq!(ids, [choice.id]);
                assert_eq!(paths, [ROUTER]);
            }
            other => panic!("{other:?}"),
        }
        m.untouched(&before);

        m.finish(&plan, &[(choice.id, side)]).expect("finish");
        let result = m.read(ROUTER);
        assert!(
            result.contains(&format!("address: {address}\n")),
            "{result}"
        );
        assert!(result.contains("version: \"7.25.0\"\n"));
        assert!(result.contains("[core, edge, lab]"));
        m.merged_workspace_is_valid();
    }
}

#[test]
fn a_note_changed_in_different_sections_is_combined() {
    // This computer edits the last line of one section; the remote adds a
    // section right after it and edits the one below. Git cannot merge the
    // first two, which touch the same place.
    let m = conflict(
        &[write_all(NOTE, NOTE_BASE)],
        &[replace(
            NOTE,
            "It is checked monthly.\n",
            "It is checked weekly.\n",
        )],
        &[
            replace(
                NOTE,
                "It is checked monthly.\n",
                "It is checked monthly.\n## Backups\nOn Friday.\n",
            ),
            replace(NOTE, "Use the bastion.\n", "Use the bastion, then ssh.\n"),
        ],
    );
    assert_eq!(m.unmerged(), [NOTE]);
    let plan = m.plan();
    let file = &plan.files[0];
    assert!(file.choices.is_empty(), "{file:?}");
    let sections: Vec<(&str, ChangedBy)> = file
        .changes
        .iter()
        .map(|c| (heading(&c.place).expect("section"), c.by))
        .collect();
    assert!(sections.contains(&("## Uplink", ChangedBy::Mine)));
    assert!(sections.contains(&("## Backups", ChangedBy::Theirs)));
    assert!(sections.contains(&("## Access", ChangedBy::Theirs)));
    m.finish(&plan, &[]).expect("finish");
    let text = m.read(NOTE);
    assert!(text.contains("It is checked weekly.\n"));
    assert!(text.contains("## Backups\nOn Friday.\n"));
    assert!(text.contains("Use the bastion, then ssh.\n"));
    // The sections keep their order, and no text is lost.
    let at = |needle: &str| text.find(needle).expect(needle);
    assert!(at("## Uplink") < at("## Backups") && at("## Backups") < at("## Access"));
}

#[test]
fn a_note_changed_in_the_same_section_needs_a_choice() {
    let m = conflict(
        &[write_all(NOTE, NOTE_BASE)],
        &[
            replace(
                NOTE,
                "The uplink is on ether1.\n",
                "The uplink is on ether2.\n",
            ),
            replace(NOTE, "Ask before rebooting.\n", "Never reboot alone.\n"),
        ],
        &[replace(
            NOTE,
            "The uplink is on ether1.\n",
            "The uplink is on sfp1.\n",
        )],
    );
    let plan = m.plan();
    let file = &plan.files[0];
    assert_eq!(file.choices.len(), 1);
    let choice = &file.choices[0];
    assert_eq!(heading(&choice.place), Some("## Uplink"));
    assert!(choice.mine.as_deref().is_some_and(|t| t.contains("ether2")));
    assert!(choice.theirs.as_deref().is_some_and(|t| t.contains("sfp1")));
    // This computer's change to the other section is combined.
    assert!(
        file.changes
            .iter()
            .any(|c| heading(&c.place) == Some("## Access"))
    );
    m.finish(&plan, &[(choice.id, PlanSide::Theirs)])
        .expect("finish");
    let text = m.read(NOTE);
    assert!(text.contains("sfp1") && !text.contains("ether2"));
    assert!(text.contains("Never reboot alone."));
    assert!(text.contains("It is checked monthly."));
}

#[test]
fn sections_added_on_both_sides_are_both_kept() {
    let m = conflict(
        &[write_all(NOTE, NOTE_BASE)],
        &[replace(
            NOTE,
            "Ask before rebooting.\n",
            "Ask before rebooting.\n\n## Backups\n\nWeekly.\n",
        )],
        &[replace(
            NOTE,
            "Ask before rebooting.\n",
            "Ask before rebooting.\n\n## Contacts\n\nCall Bob.\n",
        )],
    );
    let plan = m.plan();
    assert!(plan.files[0].choices.is_empty(), "{:?}", plan.files[0]);
    m.finish(&plan, &[]).expect("finish");
    let text = m.read(NOTE);
    assert!(text.contains("## Backups\n\nWeekly.") && text.contains("## Contacts\n\nCall Bob."));
    // No section lost its text, and the new ones are set apart by a blank line.
    assert!(text.contains("Ask before rebooting.\n\n## "));
    assert!(text.contains("## Access"));
}

#[test]
fn a_procedure_body_and_front_matter_are_combined() {
    let m = conflict(
        &[],
        &[
            replace(
                PROCEDURE,
                "title: Check a failed VPN tunnel\n",
                "title: Check a broken VPN tunnel\n",
            ),
            replace(
                PROCEDURE,
                "1. Read the state of the tunnel and its last handshake.\n",
                "1. Read the state of the tunnel and its last handshake.\n2. Compare the time on both ends.\n",
            ),
        ],
        &[
            replace(PROCEDURE, "effect: read\n", "effect: change\n"),
            replace(
                PROCEDURE,
                "The cause is known.\n",
                "The cause is known and written down.\n",
            ),
        ],
    );
    assert_eq!(m.unmerged(), [PROCEDURE]);
    let plan = m.plan();
    let file = &plan.files[0];
    assert!(file.choices.is_empty(), "{file:?}");
    assert!(
        file.changes
            .iter()
            .any(|c| field(&c.place) == Some("title"))
    );
    assert!(
        file.changes
            .iter()
            .any(|c| field(&c.place) == Some("effect"))
    );
    assert!(
        file.changes
            .iter()
            .any(|c| field(&c.place).is_some_and(|f| f.starts_with("(body) ## Steps")))
    );
    m.finish(&plan, &[]).expect("finish");
    let text = m.read(PROCEDURE);
    assert!(text.contains("title: Check a broken VPN tunnel\n"));
    assert!(text.contains("effect: change\n"));
    assert!(text.contains("2. Compare the time on both ends."));
    assert!(text.contains("The cause is known and written down."));
    assert!(text.starts_with("---\nschema: leyline/v0\n"));
    assert!(text.contains("\n---\n\n# Check a failed VPN tunnel\n"));
    m.merged_workspace_is_valid();
}

#[test]
fn a_deletion_against_a_change_needs_a_choice() {
    for (side, deleted) in [(PlanSide::Mine, true), (PlanSide::Theirs, false)] {
        let m = conflict(
            &[],
            &[delete(UNKNOWN)],
            &[replace(
                UNKNOWN,
                "address: 192.0.2.50\n",
                "address: 192.0.2.51\n",
            )],
        );
        let before = m.unmerged();
        assert_eq!(before, [UNKNOWN]);
        let plan = m.plan();
        let choice = &plan.files[0].choices[0];
        assert_eq!(choice.why, ChoiceNeeded::DeletedAndChanged);
        assert!(choice.mine.is_none(), "this computer deleted it");
        assert!(
            choice
                .theirs
                .as_deref()
                .is_some_and(|t| t.contains("192.0.2.51"))
        );
        // Never settled by itself.
        assert!(matches!(
            m.finish(&plan, &[]),
            Err(GitError::ChoicesMissing { .. })
        ));
        m.untouched(&before);
        m.finish(&plan, &[(choice.id, side)]).expect("finish");
        assert_eq!(m.root.join(UNKNOWN).exists(), !deleted);
    }
}

#[test]
fn a_failing_check_blocks_finish_and_writes_nothing() {
    // The remote changes the type to a value that no schema has; this
    // computer changes the next line. Git cannot merge the two lines, the
    // plan combines them, and the check refuses the result.
    let m = conflict(
        &[],
        &[replace(ROUTER, "category: router\n", "category: switch\n")],
        &[replace(ROUTER, "type: device\n", "type: not-a-type\n")],
    );
    let before = m.unmerged();
    assert_eq!(before, [ROUTER]);
    let plan = m.plan();
    assert_eq!(plan.files[0].choices.len(), 0);
    let preview = m
        .workspace()
        .merge_preview(&plan.token, &[], &Limits::default())
        .expect("preview");
    assert!(!preview.can_finish());
    assert_eq!(preview.missing.len(), 0);
    assert!(
        preview.problems.iter().any(|p| p.path == ROUTER),
        "{:?}",
        preview.problems
    );
    match m.finish(&plan, &[]) {
        Err(GitError::CheckFailed(problems)) => assert_ne!(problems.len(), 0),
        other => panic!("{other:?}"),
    }
    // The person can still look, choose again or abort.
    m.untouched(&before);
    m.workspace().abort_merge().expect("abort");
    assert!(!m.root.join(".git/MERGE_HEAD").exists());
}

#[test]
fn a_plan_that_is_out_of_date_is_refused() {
    let m = conflict(
        &[],
        &[replace(
            ROUTER,
            "address: 192.0.2.1\n",
            "address: 192.0.2.7\n",
        )],
        &[replace(
            ROUTER,
            "tags: [core, edge]",
            "tags: [core, edge, lab]",
        )],
    );
    let plan = m.plan();
    let before = m.unmerged();
    // The person resolved the file by hand in the meantime.
    let git = m.workspace();
    let working = m.read(ROUTER);
    assert!(working.contains("<<<<<<<"));
    let version = leyline_core::Version::of(working.as_bytes());
    git.save_resolution(
        ROUTER,
        Some(version),
        leyline_core::Resolution::Text(
            &fs::read_to_string(
                Path::new(env!("CARGO_MANIFEST_DIR"))
                    .join("tests/fixtures/valid-workspace")
                    .join(ROUTER),
            )
            .expect("fixture"),
        ),
        &Limits::default(),
    )
    .expect("resolution");
    assert_ne!(m.unmerged(), before);
    assert!(matches!(m.finish(&plan, &[]), Err(GitError::PlanChanged)));
}

#[test]
fn a_file_that_is_not_leylines_stays_to_resolve_by_hand() {
    let m = conflict(
        &[write_all("README.txt", "one\ntwo\n")],
        &[
            write_all("README.txt", "one\nmine\n"),
            replace(ROUTER, "address: 192.0.2.1\n", "address: 192.0.2.7\n"),
        ],
        &[
            write_all("README.txt", "one\ntheirs\n"),
            replace(ROUTER, "tags: [core, edge]", "tags: [core, edge, lab]"),
        ],
    );
    let plan = m.plan();
    let readme = plan
        .files
        .iter()
        .find(|f| f.path == "README.txt")
        .expect("readme");
    let manual = readme.manual.as_ref().expect("shown as before");
    assert!(!manual.leyline && manual.ours.is_some() && manual.theirs.is_some());
    assert_eq!(readme.choices.len(), 0);
    let before = m.unmerged();
    match m.finish(&plan, &[]) {
        Err(GitError::Unresolved { paths }) => assert_eq!(paths, ["README.txt"]),
        other => panic!("{other:?}"),
    }
    m.untouched(&before);
    // After it is resolved by hand, the plan is made again and finishes.
    let git = m.workspace();
    let working = m.read("README.txt");
    git.save_resolution(
        "README.txt",
        Some(leyline_core::Version::of(working.as_bytes())),
        leyline_core::Resolution::Text("one\nboth\n"),
        &Limits::default(),
    )
    .expect("resolution");
    let again = m.plan();
    assert_eq!(again.files.len(), 1);
    m.finish(&again, &[]).expect("finish");
    assert_eq!(m.read("README.txt"), "one\nboth\n");
}

#[test]
fn a_file_added_on_both_sides_is_one_choice_for_the_whole_file() {
    let m = conflict(
        &[],
        &[write_all("spaces/lab/notes/new.md", "# New\n\nMine.\n")],
        &[write_all("spaces/lab/notes/new.md", "# New\n\nTheirs.\n")],
    );
    let plan = m.plan();
    let choice = &plan.files[0].choices[0];
    assert_eq!(choice.why, ChoiceNeeded::NoBase);
    assert!(choice.base.is_none());
    m.finish(&plan, &[(choice.id, PlanSide::Mine)])
        .expect("finish");
    assert_eq!(m.read("spaces/lab/notes/new.md"), "# New\n\nMine.\n");
}

#[test]
fn a_comment_on_a_field_the_other_side_changed_needs_a_choice() {
    // A YAML comment shows in no value. The other side changed the value of
    // the same field, so taking either would drop something: a choice, also
    // when the side with the comment changed another field too.
    const COMMENT: &str = "# the management address\naddress: 192.0.2.1\n";
    let commented = || {
        [
            replace(ROUTER, "address: 192.0.2.1\n", COMMENT),
            replace(ROUTER, "tags: [core, edge]\n", "tags: [core, edge, lab]\n"),
        ]
    };
    let changed = || {
        [replace(
            ROUTER,
            "address: 192.0.2.1\n",
            "address: 192.0.2.9\n",
        )]
    };
    for mine_comments in [true, false] {
        let m = if mine_comments {
            conflict(&[], &commented(), &changed())
        } else {
            conflict(&[], &changed(), &commented())
        };
        let plan = m.plan();
        let file = &plan.files[0];
        assert_eq!(file.choices.len(), 1, "{file:?}");
        let choice = &file.choices[0];
        assert_eq!(field(&choice.place), Some("address"));
        let (with, without) = if mine_comments {
            (&choice.mine, &choice.theirs)
        } else {
            (&choice.theirs, &choice.mine)
        };
        assert_eq!(with.as_deref(), Some(COMMENT.trim_end()));
        assert_eq!(without.as_deref(), Some("address: 192.0.2.9"));
    }
}

// ---------------------------------------------------------------------------
// Changes that show in no value: comments and spelling
// ---------------------------------------------------------------------------

/// Sections to change one by one. A change to the last one and a section
/// added after it make git stop.
const NOTE_LOG: &str = "# Router01\nIntro line.\n## Uplink\nThe uplink is on ether1.\n## Access\nUse the bastion.\n## Log\nNothing yet.\n";

/// One place where a change shows in no value: a YAML comment, or spaces at
/// the end of a section's last line.
struct Hidden {
    name: &'static str,
    path: &'static str,
    from: &'static str,
    /// `from` with one hidden change, and with another one.
    one: &'static str,
    other: &'static str,
    /// The field or section of the choice; `None` for the whole file.
    place: Option<&'static str>,
}

const HIDDEN: [Hidden; 5] = [
    Hidden {
        name: "head",
        path: ROUTER,
        from: "schema: leyline/v0\n",
        one: "# ONE\nschema: leyline/v0\n",
        other: "# OTHER\nschema: leyline/v0\n",
        place: None,
    },
    Hidden {
        name: "field",
        path: ROUTER,
        from: "name: router01\n",
        one: "# ONE do not reboot\nname: router01\n",
        other: "# OTHER\nname: router01\n",
        place: Some("name"),
    },
    Hidden {
        name: "procedure field",
        path: PROCEDURE,
        from: "title: Check a failed VPN tunnel\n",
        one: "# ONE\ntitle: Check a failed VPN tunnel\n",
        other: "# OTHER\ntitle: Check a failed VPN tunnel\n",
        place: Some("title"),
    },
    Hidden {
        name: "procedure section",
        path: PROCEDURE,
        from: "The cause is known.\n",
        one: "The cause is known.  \n",
        other: "The cause is known.\t\n",
        place: Some("(body) ## Expected result"),
    },
    Hidden {
        name: "note section",
        path: NOTE,
        from: "The uplink is on ether1.\n",
        one: "The uplink is on ether1.  \n",
        other: "The uplink is on ether1.\t\n",
        place: Some("## Uplink"),
    },
];

/// The changes of values next to the hidden one, which make git stop: this
/// computer's and the remote's, as (from, to).
fn visible(path: &str) -> [(&'static str, &'static str); 2] {
    match path {
        ROUTER => [
            ("address: 192.0.2.1\n", "address: 192.0.2.7\n"),
            ("tags: [core, edge]\n", "tags: [core, edge, lab]\n"),
        ],
        PROCEDURE => [
            ("effect: read\n", "effect: change\n"),
            ("owner: Network team\n", "owner: Field team\n"),
        ],
        _ => [
            ("Nothing yet.\n", "Rebooted once.\n"),
            ("Nothing yet.\n", "Nothing yet.\n## Contacts\nCall Bob.\n"),
        ],
    }
}

/// A conflict with `mine` and `theirs` as the hidden change of each side.
fn hidden_conflict(h: &Hidden, mine: Option<&'static str>, theirs: Option<&'static str>) -> Merge {
    let [(mine_from, mine_to), (theirs_from, theirs_to)] = visible(h.path);
    let mut ours = vec![replace(h.path, mine_from, mine_to)];
    let mut remote = vec![replace(h.path, theirs_from, theirs_to)];
    ours.extend(mine.map(|to| replace(h.path, h.from, to)));
    remote.extend(theirs.map(|to| replace(h.path, h.from, to)));
    let base = if h.path == NOTE {
        vec![write_all(NOTE, NOTE_LOG)]
    } else {
        Vec::new()
    };
    conflict(&base, &ours, &remote)
}

/// Finishes a plan without a choice: the hidden change is there once, and so
/// are the changes of values of both sides.
fn keeps_all(h: &Hidden, m: &Merge) {
    let plan = m.plan();
    assert_eq!(plan.choice_ids().len(), 0, "{}: {:?}", h.name, plan.files);
    m.finish(&plan, &[]).expect(h.name);
    let text = m.read(h.path);
    assert_eq!(text.matches(h.one).count(), 1, "{}: {text}", h.name);
    let [(_, mine), (from, theirs)] = visible(h.path);
    // The remote's change of a note is what it added after the line.
    let theirs = match theirs.strip_prefix(from) {
        Some(added) if h.path == NOTE => added,
        _ => theirs,
    };
    for to in [mine, theirs] {
        assert!(text.contains(to), "{}: {to:?} in {text}", h.name);
    }
}

#[test]
fn a_hidden_change_of_the_remote_is_kept() {
    for h in &HIDDEN {
        keeps_all(h, &hidden_conflict(h, None, Some(h.one)));
    }
}

#[test]
fn a_hidden_change_of_this_computer_is_kept() {
    for h in &HIDDEN {
        keeps_all(h, &hidden_conflict(h, Some(h.one), None));
    }
}

#[test]
fn the_same_hidden_change_on_both_sides_is_kept_once() {
    for h in &HIDDEN {
        keeps_all(h, &hidden_conflict(h, Some(h.one), Some(h.one)));
    }
}

#[test]
fn different_hidden_changes_need_a_choice() {
    for h in &HIDDEN {
        for (side, kept, dropped) in [
            (PlanSide::Mine, h.one, h.other),
            (PlanSide::Theirs, h.other, h.one),
        ] {
            let m = hidden_conflict(h, Some(h.one), Some(h.other));
            let before = m.unmerged();
            let plan = m.plan();
            let choices = &plan.files[0].choices;
            assert_eq!(choices.len(), 1, "{}: {choices:?}", h.name);
            let choice = &choices[0];
            match h.place {
                None => assert!(matches!(choice.place, DiffPlace::File { .. })),
                Some(place) => assert_eq!(
                    field(&choice.place).or_else(|| heading(&choice.place)),
                    Some(place),
                    "{}",
                    h.name
                ),
            }
            assert!(matches!(
                m.finish(&plan, &[]),
                Err(GitError::ChoicesMissing { .. })
            ));
            m.untouched(&before);
            m.finish(&plan, &[(choice.id, side)]).expect(h.name);
            let text = m.read(h.path);
            assert_eq!(text.matches(kept).count(), 1, "{}: {text}", h.name);
            assert!(!text.contains(dropped), "{}: {text}", h.name);
        }
    }
}

// ---------------------------------------------------------------------------
// The order of fields and sections
// ---------------------------------------------------------------------------

/// `tags` moved above `name`.
fn tags_first() -> [Change; 2] {
    [
        replace(ROUTER, "tags: [core, edge]\n", ""),
        replace(
            ROUTER,
            "name: router01\n",
            "tags: [core, edge]\nname: router01\n",
        ),
    ]
}

fn new_address() -> [Change; 1] {
    [replace(
        ROUTER,
        "address: 192.0.2.1\n",
        "address: 192.0.2.7\n",
    )]
}

#[test]
fn an_order_that_one_side_changed_is_kept() {
    for mine_moves in [true, false] {
        let m = if mine_moves {
            conflict(&[], &tags_first(), &new_address())
        } else {
            conflict(&[], &new_address(), &tags_first())
        };
        let plan = m.plan();
        assert_eq!(plan.choice_ids().len(), 0, "{:?}", plan.files);
        m.finish(&plan, &[]).expect("finish");
        let text = m.read(ROUTER);
        assert!(
            text.contains("tags: [core, edge]\nname: router01\n"),
            "{text}"
        );
        assert_eq!(text.matches("tags:").count(), 1);
        assert!(text.contains("address: 192.0.2.7\n"));
        m.merged_workspace_is_valid();
    }
}

fn one_whole_choice(m: &Merge) -> (MergePlan, u32) {
    let plan = m.plan();
    let choices = &plan.files[0].choices;
    assert_eq!(choices.len(), 1, "{choices:?}");
    assert!(
        matches!(choices[0].place, DiffPlace::File { .. }),
        "{choices:?}"
    );
    let id = choices[0].id;
    (plan, id)
}

#[test]
fn orders_that_cannot_be_combined_are_one_choice_for_the_whole_file() {
    // Both sides moved fields, in different ways.
    let address_first = [
        replace(ROUTER, "address: 192.0.2.1\n", ""),
        replace(
            ROUTER,
            "name: router01\n",
            "address: 192.0.2.1\nname: router01\n",
        ),
    ];
    one_whole_choice(&conflict(&[], &tags_first(), &address_first));
    // One side moved a field and the other added one.
    let added = [replace(
        ROUTER,
        "address: 192.0.2.1\n",
        "address: 192.0.2.1\ndescription: Edge router\n",
    )];
    let m = conflict(&[], &added, &tags_first());
    let (plan, id) = one_whole_choice(&m);
    m.finish(&plan, &[(id, PlanSide::Theirs)]).expect("finish");
    let text = m.read(ROUTER);
    assert!(text.contains("tags: [core, edge]\nname: router01\n"));
    assert!(!text.contains("description:"));
}

#[test]
fn moved_sections_of_a_note_stay_moved() {
    const MOVED: &str = "## Log\nNothing yet.\n## Access\nUse the bastion.\n";
    // The composer sets apart a section that ended its file, so there may
    // be a blank line before "## Access".
    let m = conflict(
        &[write_all(NOTE, NOTE_LOG)],
        &[replace(NOTE, "Nothing yet.\n", "Rebooted once.\n")],
        &[replace(
            NOTE,
            "## Access\nUse the bastion.\n## Log\nNothing yet.\n",
            MOVED,
        )],
    );
    let plan = m.plan();
    assert_eq!(plan.choice_ids().len(), 0, "{:?}", plan.files);
    m.finish(&plan, &[]).expect("finish");
    let text = m.read(NOTE);
    assert!(
        text.contains("## Log\nRebooted once.\n\n## Access\nUse the bastion."),
        "{text}"
    );
    assert_eq!(text.matches("## Log").count(), 1);
}

#[test]
fn repeated_headings_that_both_sides_changed_are_one_choice() {
    const TWICE: &str = "# T\n## Step\none\n## Step\ntwo\n";
    let m = conflict(
        &[write_all(NOTE, TWICE)],
        &[replace(
            NOTE,
            "## Step\none\n",
            "## Step\nnew\n## Step\none\n",
        )],
        &[replace(NOTE, "one\n", "one, checked\n")],
    );
    one_whole_choice(&m);
}

// ---------------------------------------------------------------------------
// The text for the choices actually made
// ---------------------------------------------------------------------------

#[test]
fn choices_that_do_not_fit_together_write_nothing() {
    // The remote's text of "## B" opens a code block and never closes it,
    // which swallows "## C". With all of one side that is fine; the
    // remote's "## B" before this computer's "## C" is not.
    let m = conflict(
        &[write_all(NOTE, "# T\nintro\n## B\none\n## C\ntwo\n")],
        &[
            replace(NOTE, "one\n", "one mine\n"),
            replace(NOTE, "two\n", "two mine\n"),
        ],
        &[replace(
            NOTE,
            "one\n## C\ntwo\n",
            "one theirs\n```\ncode\n## C\ntwo theirs\n",
        )],
    );
    let before = m.unmerged();
    let plan = m.plan();
    let choices = &plan.files[0].choices;
    let id = |wanted: &str| {
        choices
            .iter()
            .find(|c| heading(&c.place) == Some(wanted))
            .expect(wanted)
            .id
    };
    let mixed = [(id("## B"), PlanSide::Theirs), (id("## C"), PlanSide::Mine)];
    let preview = m
        .workspace()
        .merge_preview(&plan.token, &mixed, &Limits::default())
        .expect("preview");
    assert_eq!(preview.unfit, [NOTE]);
    assert_eq!(preview.missing.len(), 0);
    assert_eq!(preview.results[0].outcome, PlanOutcome::Open);
    assert!(!preview.can_finish());
    match m.finish(&plan, &mixed) {
        Err(GitError::ChoicesDoNotFit { paths }) => assert_eq!(paths, [NOTE]),
        other => panic!("{other:?}"),
    }
    m.untouched(&before);
    // One side for every place fits.
    let theirs = [
        (id("## B"), PlanSide::Theirs),
        (id("## C"), PlanSide::Theirs),
    ];
    m.finish(&plan, &theirs).expect("finish");
    let text = m.read(NOTE);
    assert!(
        text.contains("one theirs") && !text.contains("two mine"),
        "{text}"
    );
}

#[test]
fn counts_say_how_many_changes_are_not_sent_and_whether_any_wait() {
    let m = conflict(
        &[],
        &[replace(
            ROUTER,
            "address: 192.0.2.1\n",
            "address: 192.0.2.7\n",
        )],
        &[replace(
            ROUTER,
            "tags: [core, edge]",
            "tags: [core, edge, lab]",
        )],
    );
    // One change here that the remote lacks, one there that this lacks.
    let counts = m.workspace().sync_counts().expect("counts");
    assert_eq!(counts.not_sent, 1);
    assert!(counts.changes_waiting);
    let plan = m.plan();
    m.finish(&plan, &[]).expect("finish");
    // The change and the merge are not sent; nothing waits any more.
    let counts = m.workspace().sync_counts().expect("counts");
    assert_eq!(counts.not_sent, 2);
    assert!(!counts.changes_waiting);
}

#[test]
fn a_list_that_is_not_indented_is_still_merged_by_field() {
    // YAML lets a list's items start in the key's column, as a person or
    // another tool may write it.
    let flat = "schema: leyline/v0\nkind: resource\nid: aaaaaaaa-0000-4000-8000-000000000021\n\
        name: server01\ntype: device\ncategory: hypervisor\naddress: 192.0.2.20\n\
        access:\n- id: ssh\n  protocol: ssh\n";
    let m = conflict(
        &[write_all(SERVER, flat)],
        &[replace(
            SERVER,
            "address: 192.0.2.20\n",
            "address: 192.0.2.21\n",
        )],
        &[replace(
            SERVER,
            "category: hypervisor\n",
            "category: server\n",
        )],
    );
    let plan = m.plan();
    let file = &plan.files[0];
    assert!(file.choices.is_empty(), "{:?}", file.choices);
    m.finish(&plan, &[]).expect("finish");
    let server = m.read(SERVER);
    assert!(
        server.contains("category: server\naddress: 192.0.2.21\n"),
        "{server}"
    );
    assert!(
        server.ends_with("access:\n- id: ssh\n  protocol: ssh\n"),
        "{server}"
    );
    m.merged_workspace_is_valid();
}

/// A conflict in one file, and a second file that git merged by itself.
fn a_conflict_and_a_merged_file() -> Merge {
    conflict(
        &[],
        &[replace(
            ROUTER,
            "address: 192.0.2.1\n",
            "address: 192.0.2.7\n",
        )],
        &[
            replace(ROUTER, "tags: [core, edge]", "tags: [core, edge, lab]"),
            replace(SERVER, "address: 192.0.2.20\n", "address: 192.0.2.21\n"),
        ],
    )
}

/// Another program changed `path` while the merge waited, without
/// `git add`: Finish names it and writes nothing.
fn finish_refuses(m: &Merge, path: &str, change: impl FnOnce(&Path)) {
    let plan = m.plan();
    let before = m.unmerged();
    change(&m.root.join(path));
    let edited = fs::read_to_string(m.root.join(path)).ok();
    let conflicted = fs::read_to_string(m.root.join(ROUTER)).ok();
    // A plan read after the change says the same: the token is not what
    // finds it.
    for plan in [plan, m.plan()] {
        let preview = m
            .workspace()
            .merge_preview(&plan.token, &[], &Limits::default())
            .expect("preview");
        assert_eq!(preview.edited, [path]);
        assert!(!preview.can_finish());
        match m.finish(&plan, &[]) {
            Err(GitError::EditedElsewhere { paths }) => assert_eq!(paths, [path]),
            other => panic!("{other:?}"),
        }
    }
    assert_eq!(m.unmerged(), before);
    assert!(m.root.join(".git/MERGE_HEAD").exists());
    assert_eq!(fs::read_to_string(m.root.join(path)).ok(), edited);
    assert_eq!(fs::read_to_string(m.root.join(ROUTER)).ok(), conflicted);
}

#[test]
fn a_conflicted_file_edited_in_another_program_is_not_written_over() {
    let m = a_conflict_and_a_merged_file();
    assert_eq!(m.unmerged(), [ROUTER]);
    finish_refuses(&m, ROUTER, |file| {
        let text = fs::read_to_string(file).expect("read");
        fs::write(file, format!("{text}# fixed by hand\n")).expect("write");
    });
}

#[test]
fn a_conflicted_file_removed_in_another_program_is_not_written_again() {
    let m = a_conflict_and_a_merged_file();
    finish_refuses(&m, ROUTER, |file| fs::remove_file(file).expect("remove"));
}

#[test]
fn a_merged_file_edited_in_another_program_stops_finish_before_it_writes() {
    let m = a_conflict_and_a_merged_file();
    finish_refuses(&m, SERVER, |file| {
        let text = fs::read_to_string(file).expect("read");
        fs::write(file, format!("{text}# fixed by hand\n")).expect("write");
    });
}

#[test]
fn a_file_that_already_holds_the_result_does_not_stop_finish() {
    let m = a_conflict_and_a_merged_file();
    let plan = m.plan();
    let preview = m
        .workspace()
        .merge_preview(&plan.token, &[], &Limits::default())
        .expect("preview");
    assert!(
        preview.edited.is_empty() && preview.can_finish(),
        "{preview:?}"
    );
    let PlanOutcome::Text(text) = &preview.results[0].outcome else {
        panic!("a text");
    };
    // As after a Finish that stopped between the write and `git add`.
    fs::write(m.root.join(ROUTER), text).expect("write");
    m.finish(&plan, &[]).expect("finish");
    assert_eq!(&m.read(ROUTER), text);
}
