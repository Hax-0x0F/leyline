//! Races between the check and the change, made with hooks between the
//! steps of a write. The integration tests in `tests/write.rs` cover the
//! public rules.

use std::cell::Cell;
use std::fs;
use std::path::Path;

use tempfile::TempDir;

use super::{Base, ConflictKind, NoteChange, SecretCheck, Step, Version, WriteError};
use crate::limits::Limits;
use crate::source::FolderSource;
use crate::workspace::Workspace;

thread_local! {
    /// Makes renames with flags fail as on a file system without them.
    pub(super) static NO_FLAGS: Cell<bool> = const { Cell::new(false) };
}

const NOTE: &str = "spaces/lab/notes/a.md";
const OLD: &str = "# A\n\nold\n";

fn setup() -> (TempDir, FolderSource, Workspace) {
    let dir = tempfile::tempdir().expect("temp dir");
    let root = dir.path();
    fs::write(
        root.join("leyline.yml"),
        "schema: leyline/v0\nkind: workspace\nid: eeeeeeee-0000-4000-8000-000000000001\nname: Races\n",
    )
    .expect("write");
    fs::create_dir_all(root.join("spaces/lab/notes")).expect("mkdir");
    fs::write(
        root.join("spaces/lab/space.yml"),
        "schema: leyline/v0\nkind: space\nid: eeeeeeee-0000-4000-8000-000000000002\nname: Lab\n",
    )
    .expect("write");
    fs::write(root.join(NOTE), OLD).expect("write");
    let folder = FolderSource::open(root).expect("open");
    let workspace = Workspace::read(&folder, &Limits::default());
    (dir, folder, workspace)
}

fn change(text: &str, base: Base) -> NoteChange<'_> {
    NoteChange {
        path: NOTE,
        text,
        base,
        secrets: SecretCheck::Look,
    }
}

fn base() -> Base {
    Base::Read(Version::of(OLD.as_bytes()))
}

/// Every name in the notes folder, so a test can see that no temporary
/// file is left.
fn names(root: &Path) -> Vec<String> {
    let mut names: Vec<String> = fs::read_dir(root.join("spaces/lab/notes"))
        .expect("list")
        .map(|e| e.expect("entry").file_name().to_string_lossy().into_owned())
        .collect();
    names.sort();
    names
}

fn conflict(result: Result<Version, WriteError>) -> super::Conflict {
    match result {
        Err(WriteError::Conflict(conflict)) => conflict,
        other => panic!("expected a conflict, got {other:?}"),
    }
}

fn both_ways(test: impl Fn()) {
    for no_flags in [false, true] {
        NO_FLAGS.with(|f| f.set(no_flags));
        test();
    }
    NO_FLAGS.with(|f| f.set(false));
}

#[test]
fn a_change_just_before_the_exchange_is_put_back() {
    let (dir, folder, workspace) = setup();
    let root = dir.path();
    let theirs = "# A\n\ntheirs\n";
    let result = workspace.save_note_with(
        &folder,
        &change("# A\n\nmine\n", base()),
        &Limits::default(),
        &mut |step| {
            if step == Step::Commit {
                fs::write(root.join(NOTE), theirs).expect("write");
            }
        },
    );
    let conflict = conflict(result);
    assert_eq!(conflict.kind, ConflictKind::Changed);
    assert_eq!(conflict.current, Some(Version::of(theirs.as_bytes())));
    assert_eq!(conflict.kept, None);
    assert_eq!(fs::read_to_string(root.join(NOTE)).expect("read"), theirs);
    assert_eq!(names(root), ["a.md"]);
}

#[test]
fn without_an_exchange_the_last_check_finds_the_change() {
    NO_FLAGS.with(|f| f.set(true));
    let (dir, folder, workspace) = setup();
    let root = dir.path();
    let result = workspace.save_note_with(
        &folder,
        &change("mine", base()),
        &Limits::default(),
        &mut |step| {
            if step == Step::Commit {
                fs::write(root.join(NOTE), "theirs").expect("write");
            }
        },
    );
    NO_FLAGS.with(|f| f.set(false));
    assert_eq!(conflict(result).kind, ConflictKind::Changed);
    assert_eq!(fs::read_to_string(root.join(NOTE)).expect("read"), "theirs");
    assert_eq!(names(root), ["a.md"]);
}

#[test]
fn a_link_swapped_in_is_never_written_through() {
    both_ways(|| {
        let (dir, folder, workspace) = setup();
        let root = dir.path();
        let outside = tempfile::tempdir().expect("temp dir");
        let target = outside.path().join("target.md");
        fs::write(&target, OLD).expect("write");
        let result = workspace.save_note_with(
            &folder,
            &change("mine", base()),
            &Limits::default(),
            &mut |step| {
                if step == Step::Commit {
                    fs::remove_file(root.join(NOTE)).expect("remove");
                    std::os::unix::fs::symlink(&target, root.join(NOTE)).expect("link");
                }
            },
        );
        assert!(
            matches!(result, Err(WriteError::Unsafe(super::Unsafe::Link))),
            "{result:?}"
        );
        assert!(
            fs::symlink_metadata(root.join(NOTE))
                .expect("stat")
                .is_symlink()
        );
        assert_eq!(fs::read_to_string(&target).expect("read"), OLD);
        assert_eq!(names(root), ["a.md"]);
    });
}

#[test]
fn a_note_removed_just_before_the_change_stays_removed() {
    both_ways(|| {
        let (dir, folder, workspace) = setup();
        let root = dir.path();
        let result = workspace.save_note_with(
            &folder,
            &change("mine", base()),
            &Limits::default(),
            &mut |step| {
                if step == Step::Commit {
                    fs::remove_file(root.join(NOTE)).expect("remove");
                }
            },
        );
        assert_eq!(conflict(result).kind, ConflictKind::Removed);
        assert_eq!(names(root), Vec::<String>::new());
    });
}

#[test]
fn a_file_that_appears_before_a_new_note_is_kept() {
    both_ways(|| {
        let (dir, folder, workspace) = setup();
        let root = dir.path();
        let path = "spaces/lab/notes/new.md";
        let result = workspace.save_note_with(
            &folder,
            &NoteChange {
                path,
                text: "mine",
                base: Base::New,
                secrets: SecretCheck::Look,
            },
            &Limits::default(),
            &mut |step| {
                if step == Step::Commit {
                    fs::write(root.join(path), "theirs").expect("write");
                }
            },
        );
        let conflict = conflict(result);
        assert_eq!(conflict.kind, ConflictKind::Exists);
        assert_eq!(conflict.current, Some(Version::of(b"theirs")));
        assert_eq!(fs::read_to_string(root.join(path)).expect("read"), "theirs");
        assert_eq!(names(root), ["a.md", "new.md"]);
    });
}

#[test]
fn a_third_change_during_the_exchange_back_is_kept() {
    let (dir, folder, workspace) = setup();
    let root = dir.path();
    let result = workspace.save_note_with(
        &folder,
        &change("mine", base()),
        &Limits::default(),
        &mut |step| match step {
            Step::Commit => fs::write(root.join(NOTE), "second").expect("write"),
            Step::ExchangeBack => fs::write(root.join(NOTE), "third").expect("write"),
            _ => {}
        },
    );
    let conflict = conflict(result);
    assert_eq!(conflict.kind, ConflictKind::Changed);
    assert_eq!(conflict.current, Some(Version::of(b"second")));
    let kept = conflict.kept.expect("a kept file");
    assert!(kept.starts_with("spaces/lab/notes/.leyline-"), "{kept}");
    assert_eq!(fs::read_to_string(root.join(NOTE)).expect("read"), "second");
    assert_eq!(fs::read_to_string(root.join(&kept)).expect("read"), "third");
}

/// When the exchange back fails, the new text stays in place: the conflict
/// says so, and names what is at the path and where the other version is.
#[test]
fn a_failed_exchange_back_says_that_the_text_was_written() {
    use std::os::unix::fs::PermissionsExt;
    let (dir, folder, workspace) = setup();
    let root = dir.path();
    let notes = root.join("spaces/lab/notes");
    // A process that may write anywhere (root, as in a CI container) is not
    // stopped by the folder's mode, so the failure cannot be made here.
    fs::set_permissions(&notes, fs::Permissions::from_mode(0o555)).expect("chmod");
    let ignores_mode = fs::write(notes.join(".probe"), "").is_ok();
    fs::set_permissions(&notes, fs::Permissions::from_mode(0o755)).expect("chmod");
    if ignores_mode {
        eprintln!("skipped: this process can write to a read-only folder");
        return;
    }
    let result = workspace.save_note_with(
        &folder,
        &change("mine", base()),
        &Limits::default(),
        &mut |step| match step {
            Step::Commit => fs::write(root.join(NOTE), "second").expect("write"),
            // A folder that cannot be written makes the exchange back fail.
            Step::ExchangeBack => {
                fs::set_permissions(&notes, fs::Permissions::from_mode(0o555)).expect("chmod");
            }
            _ => {}
        },
    );
    fs::set_permissions(&notes, fs::Permissions::from_mode(0o755)).expect("chmod");
    let conflict = conflict(result);
    assert_eq!(conflict.kind, ConflictKind::Changed);
    assert!(conflict.written);
    assert_eq!(conflict.current, Some(Version::of(b"mine")));
    let kept = conflict.kept.expect("a kept file");
    assert_eq!(fs::read_to_string(root.join(NOTE)).expect("read"), "mine");
    assert_eq!(fs::read_to_string(root.join(kept)).expect("read"), "second");
}

#[test]
fn ordinary_conflicts_were_not_written() {
    let (dir, folder, workspace) = setup();
    let root = dir.path();
    let result = workspace.save_note_with(
        &folder,
        &change("mine", base()),
        &Limits::default(),
        &mut |step| {
            if step == Step::Commit {
                fs::write(root.join(NOTE), "theirs").expect("write");
            }
        },
    );
    assert!(!conflict(result).written);
}

#[test]
fn a_delete_never_removes_a_changed_note() {
    both_ways(|| {
        let (dir, folder, workspace) = setup();
        let root = dir.path();
        let result = workspace.delete_note_with(
            &folder,
            NOTE,
            Version::of(OLD.as_bytes()),
            &Limits::default(),
            &mut |step| {
                if step == Step::Move {
                    fs::write(root.join(NOTE), "theirs").expect("write");
                }
            },
        );
        match result {
            Err(WriteError::Conflict(c)) => {
                assert_eq!(c.kind, ConflictKind::Changed);
                assert_eq!(c.kept, None);
            }
            other => panic!("expected a conflict, got {other:?}"),
        }
        assert_eq!(fs::read_to_string(root.join(NOTE)).expect("read"), "theirs");
        assert_eq!(names(root), ["a.md"]);
    });
}

#[test]
fn a_delete_keeps_a_changed_note_when_a_new_one_took_its_place() {
    both_ways(|| {
        let (dir, folder, workspace) = setup();
        let root = dir.path();
        let result = workspace.delete_note_with(
            &folder,
            NOTE,
            Version::of(OLD.as_bytes()),
            &Limits::default(),
            &mut |step| match step {
                Step::Move => fs::write(root.join(NOTE), "changed").expect("write"),
                Step::Remove => fs::write(root.join(NOTE), "new").expect("write"),
                _ => {}
            },
        );
        let kept = match result {
            Err(WriteError::Conflict(c)) => c.kept.expect("a kept file"),
            other => panic!("expected a conflict, got {other:?}"),
        };
        assert_eq!(fs::read_to_string(root.join(NOTE)).expect("read"), "new");
        assert_eq!(
            fs::read_to_string(root.join(kept)).expect("read"),
            "changed"
        );
    });
}

#[test]
fn a_note_removed_before_a_delete_is_a_conflict() {
    let (dir, folder, workspace) = setup();
    let root = dir.path();
    let result = workspace.delete_note_with(
        &folder,
        NOTE,
        Version::of(OLD.as_bytes()),
        &Limits::default(),
        &mut |step| {
            if step == Step::Move {
                fs::remove_file(root.join(NOTE)).expect("remove");
            }
        },
    );
    assert!(matches!(
        result,
        Err(WriteError::Conflict(c)) if c.kind == ConflictKind::Removed
    ));
    assert_eq!(names(root), Vec::<String>::new());
}

#[test]
fn without_renames_with_flags_writes_still_work() {
    NO_FLAGS.with(|f| f.set(true));
    let (dir, folder, workspace) = setup();
    let root = dir.path();
    let limits = Limits::default();
    let saved = workspace
        .save_note_with(&folder, &change("mine", base()), &limits, &mut |_| {})
        .expect("save");
    assert_eq!(saved, Version::of(b"mine"));
    let path = "spaces/lab/notes/b.md";
    workspace
        .save_note_with(
            &folder,
            &NoteChange {
                path,
                text: "b",
                base: Base::New,
                secrets: SecretCheck::Look,
            },
            &limits,
            &mut |_| {},
        )
        .expect("new");
    NO_FLAGS.with(|f| f.set(false));
    assert_eq!(fs::read_to_string(root.join(NOTE)).expect("read"), "mine");
    assert_eq!(names(root), ["a.md", "b.md"]);
}

#[test]
fn versions_round_trip() {
    let version = Version::of(b"abc");
    let text = version.to_string();
    assert_eq!(
        text,
        "sha256:ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
    );
    assert_eq!(Version::parse(&text), Some(version));
    assert_eq!(Version::parse(&text.to_uppercase()), None);
    assert_eq!(Version::parse("sha256:ba78"), None);
    assert_eq!(Version::parse(&text.replace("sha256:", "md5:")), None);
    assert_eq!(Version::parse(&format!("{text}0")), None);
}

#[test]
fn line_breaks() {
    use super::{Breaks, breaks, to_crlf};
    assert_eq!(breaks(b"a\r\nb\r\n"), Breaks::CrLf);
    assert_eq!(breaks(b"a\r\nb\n"), Breaks::Other);
    assert_eq!(breaks(b"a\rb"), Breaks::Other);
    assert_eq!(breaks(b"no breaks"), Breaks::Other);
    assert_eq!(to_crlf("a\nb\r\nc\rd\n"), "a\r\nb\r\nc\rd\r\n");
}

#[test]
fn new_names() {
    use super::{clean_name, good_new_name};
    assert!(good_new_name("Zażółć gęślą jaźń.md"));
    assert!(good_new_name("ネットワーク.md"));
    for bad in [
        ".hidden.md",
        " lead.md",
        "trail.md ",
        "a:b.md",
        "a\u{202e}dm.exe.md",
        "a\u{200b}b.md",
        "tab\there.md",
        "q?.md",
    ] {
        assert!(!good_new_name(bad), "{bad:?}");
    }
    assert!(!good_new_name(&format!("{}.md", "x".repeat(253))));
    assert_eq!(clean_name("  VPN: site A/B  "), "VPN- site A-B");
    assert_eq!(clean_name("...hidden"), "hidden");
    assert_eq!(clean_name("notes.md"), "notes");
    assert_eq!(clean_name("\u{202e}"), "Note");
    assert_eq!(clean_name(""), "Note");
    for reserved in ["CON.md", "con.txt.md", "LPT1.md", "a. .md", "a..md", "nul"] {
        assert!(!good_new_name(reserved), "{reserved:?}");
    }
    assert!(good_new_name("Console.md"));
    assert!(good_new_name("~$a.md"));
    assert_eq!(clean_name("CON"), "CON note");
    assert_eq!(clean_name("aux.txt"), "aux.txt note");
}

#[test]
fn a_move_never_replaces_a_file_with_or_without_flags() {
    both_ways(|| {
        let (dir, folder, workspace) = setup();
        let version = Version::of(OLD.as_bytes());
        let limits = Limits::default();
        fs::write(dir.path().join("spaces/lab/notes/b.md"), "other\n").expect("write");
        let taken =
            workspace.move_note_file(&folder, NOTE, "spaces/lab/notes/b.md", version, &limits);
        assert!(matches!(
            taken,
            Err(WriteError::Conflict(c)) if c.kind == ConflictKind::Exists
        ));
        assert_eq!(names(dir.path()), vec!["a.md", "b.md"]);
        workspace
            .move_note_file(&folder, NOTE, "spaces/lab/notes/sub/c.md", version, &limits)
            .expect("moved");
        assert_eq!(
            fs::read_to_string(dir.path().join("spaces/lab/notes/sub/c.md")).expect("read"),
            OLD
        );
        assert_eq!(names(dir.path()), vec!["b.md", "sub"]);
    });
}

#[test]
fn a_move_refuses_a_protected_note_and_a_similar_name() {
    use std::os::unix::fs::PermissionsExt;
    let (dir, folder, workspace) = setup();
    let version = Version::of(OLD.as_bytes());
    let limits = Limits::default();
    // Only the case differs: some systems would see the same file.
    assert!(matches!(
        workspace.move_note_file(&folder, NOTE, "spaces/lab/notes/A.md", version, &limits),
        Err(WriteError::Conflict(c)) if c.kind == ConflictKind::SimilarName
    ));
    let path = dir.path().join(NOTE);
    fs::set_permissions(&path, fs::Permissions::from_mode(0o444)).expect("chmod");
    assert!(matches!(
        workspace.move_note_file(&folder, NOTE, "spaces/lab/notes/d.md", version, &limits),
        Err(WriteError::Unsafe(super::Unsafe::ReadOnlyFile))
    ));
    assert_eq!(names(dir.path()), vec!["a.md"]);
}

#[test]
fn a_resource_changed_just_before_the_exchange_is_put_back() {
    both_ways(|| {
        let (dir, folder, _) = setup();
        let root = dir.path();
        let path = "spaces/lab/resources/r.yml";
        let old = "schema: leyline/v0\nkind: resource\nid: eeeeeeee-0000-4000-8000-000000000003\nname: r\ntype: device\n";
        fs::create_dir_all(root.join("spaces/lab/resources")).expect("mkdir");
        fs::write(root.join(path), old).expect("write");
        let workspace = Workspace::read(&folder, &Limits::default());
        let Some(crate::model::Object::Resource(resource)) =
            workspace.document(path).and_then(|d| d.object())
        else {
            panic!("no resource");
        };
        let mut form = super::ResourceForm::of(resource);
        form.name = "mine".to_owned();
        let theirs = old.replace("name: r", "name: theirs");
        let result = workspace.save_object_with(
            &folder,
            &super::ObjectChange {
                path,
                form: super::ObjectForm::Resource(&form),
                base: Base::Read(Version::of(old.as_bytes())),
                secrets: SecretCheck::Look,
            },
            &Limits::default(),
            &mut |step| {
                if step == Step::Commit {
                    fs::write(root.join(path), &theirs).expect("write");
                }
            },
        );
        match result {
            Err(WriteError::Conflict(conflict)) => assert_eq!(conflict.kind, ConflictKind::Changed),
            other => panic!("expected a conflict, got {other:?}"),
        }
        assert_eq!(fs::read_to_string(root.join(path)).expect("read"), theirs);
    });
}
