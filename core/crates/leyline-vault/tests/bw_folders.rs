//! The `bw` folders that no mapped account uses, on synthetic folders in a
//! temporary folder. Nothing here runs `bw`.

use std::collections::BTreeSet;
use std::fs;
use std::os::unix::fs::{PermissionsExt, symlink};
use std::path::Path;

use leyline_vault::bw_folders::{
    BwFolderName, FolderError, FolderProblem, SHARED_NAME, remove_bw_folder, unused_bw_folders,
};

/// A synthetic account folder name: 64 hexadecimal characters.
fn digest(c: char) -> String {
    std::iter::repeat_n(c, 64).collect()
}

/// An account folder as `bw` leaves it: home, tmp and data with a cache.
fn account(root: &Path, name: &str, cache: &[u8]) {
    let dir = root.join(name);
    for part in ["home", "tmp", "data"] {
        fs::create_dir_all(dir.join(part)).expect("mkdir");
    }
    fs::write(dir.join("data/data.json"), cache).expect("write");
}

fn set(names: &[&str]) -> BTreeSet<String> {
    names.iter().map(|&n| n.to_owned()).collect()
}

fn none() -> BTreeSet<String> {
    BTreeSet::new()
}

fn listed(root: &Path, in_use: &BTreeSet<String>, unlocked: &BTreeSet<String>) -> Vec<String> {
    unused_bw_folders(root, in_use, unlocked)
        .expect("list")
        .iter()
        .map(|f| f.name.as_str().to_owned())
        .collect()
}

#[test]
fn a_folder_in_use_is_kept_and_one_not_in_use_is_listed_with_its_size() {
    let dir = tempfile::tempdir().expect("tempdir");
    let (used, old) = (digest('a'), digest('b'));
    account(dir.path(), &used, b"used");
    account(dir.path(), &old, b"0123456789");
    let in_use = set(&[&used]);
    let found = unused_bw_folders(dir.path(), &in_use, &none()).expect("list");
    assert_eq!(found.len(), 1, "{found:?}");
    assert_eq!(found[0].name, BwFolderName::Account(old.clone()));
    assert_eq!(found[0].bytes, 10);
    assert!(found[0].modified.is_some());
    assert_eq!(found[0].problem, None);

    assert_eq!(
        remove_bw_folder(dir.path(), &used, &in_use, &none()),
        Err(FolderError::InUse)
    );
    remove_bw_folder(dir.path(), &old, &in_use, &none()).expect("remove");
    assert!(!dir.path().join(&old).exists());
    assert!(dir.path().join(&used).join("data/data.json").exists());
    assert_eq!(listed(dir.path(), &in_use, &none()), Vec::<String>::new());
}

#[test]
fn a_folder_of_an_unlocked_vault_is_never_listed_or_removed() {
    let dir = tempfile::tempdir().expect("tempdir");
    let open = digest('c');
    account(dir.path(), &open, b"cache");
    let unlocked = set(&[&open]);
    assert_eq!(listed(dir.path(), &none(), &unlocked), Vec::<String>::new());
    assert_eq!(
        remove_bw_folder(dir.path(), &open, &none(), &unlocked),
        Err(FolderError::Unlocked)
    );
    assert!(dir.path().join(&open).join("data/data.json").exists());
}

#[test]
fn the_earlier_shared_folder_is_listed_and_removed_as_one() {
    let dir = tempfile::tempdir().expect("tempdir");
    for part in ["home", "data"] {
        fs::create_dir(dir.path().join(part)).expect("mkdir");
    }
    fs::write(dir.path().join("data/data.json"), b"shared").expect("write");
    let keep = digest('d');
    account(dir.path(), &keep, b"k");
    let found = unused_bw_folders(dir.path(), &set(&[&keep]), &none()).expect("list");
    assert_eq!(found.len(), 1);
    assert_eq!(found[0].name, BwFolderName::Shared);
    assert_eq!(found[0].bytes, 6);

    remove_bw_folder(dir.path(), SHARED_NAME, &set(&[&keep]), &none()).expect("remove");
    assert!(!dir.path().join("home").exists());
    assert!(!dir.path().join("data").exists());
    assert!(dir.path().join(&keep).exists(), "an account folder stays");
}

#[test]
fn other_entries_are_not_leylines_and_are_left_alone() {
    let dir = tempfile::tempdir().expect("tempdir");
    fs::create_dir(dir.path().join("notes")).expect("mkdir");
    fs::create_dir(dir.path().join(digest('A'))).expect("mkdir");
    fs::write(dir.path().join("readme.txt"), b"x").expect("write");
    assert_eq!(listed(dir.path(), &none(), &none()), Vec::<String>::new());
    for name in ["notes", "readme.txt", "..", "../x", "", &digest('A')] {
        assert_eq!(
            remove_bw_folder(dir.path(), name, &none(), &none()),
            Err(FolderError::NotABwFolder),
            "{name}"
        );
    }
    assert!(dir.path().join("notes").exists());
}

#[test]
fn a_link_is_listed_but_never_followed_or_removed() {
    let dir = tempfile::tempdir().expect("tempdir");
    let outside = tempfile::tempdir().expect("tempdir");
    fs::write(outside.path().join("keep.txt"), b"outside").expect("write");
    let root = dir.path().join("bw");
    fs::create_dir(&root).expect("mkdir");

    // A link in place of an account folder.
    let top = digest('e');
    symlink(outside.path(), root.join(&top)).expect("symlink");
    // A link inside an account folder, next to a file that would go first.
    let inner = digest('f');
    account(&root, &inner, b"cache");
    symlink(outside.path(), root.join(&inner).join("data/link")).expect("symlink");

    let found = unused_bw_folders(&root, &none(), &none()).expect("list");
    let problems: Vec<_> = found.iter().map(|f| (f.name.as_str(), f.problem)).collect();
    assert_eq!(
        problems,
        vec![
            (top.as_str(), Some(FolderProblem::Link)),
            (inner.as_str(), Some(FolderProblem::Link)),
        ]
    );
    for name in [&top, &inner] {
        assert_eq!(
            remove_bw_folder(&root, name, &none(), &none()),
            Err(FolderError::Refused(FolderProblem::Link))
        );
    }
    assert!(outside.path().join("keep.txt").exists());
    assert!(
        root.join(&inner).join("data/data.json").exists(),
        "checked whole before anything is removed"
    );

    // Leyline's own folder given as a link is refused.
    let linked = dir.path().join("linked");
    symlink(&root, &linked).expect("symlink");
    assert_eq!(
        unused_bw_folders(&linked, &none(), &none()),
        Err(FolderError::RootNotPlain)
    );
    assert_eq!(
        remove_bw_folder(&linked, &digest('9'), &none(), &none()),
        Err(FolderError::RootNotPlain)
    );
}

#[test]
fn a_file_where_a_folder_belongs_is_never_removed() {
    let dir = tempfile::tempdir().expect("tempdir");
    let name = digest('1');
    fs::write(dir.path().join(&name), b"not a folder").expect("write");
    fs::write(dir.path().join("tmp"), b"not a folder either").expect("write");
    let found = unused_bw_folders(dir.path(), &none(), &none()).expect("list");
    assert_eq!(found.len(), 2);
    assert!(
        found
            .iter()
            .all(|f| f.problem == Some(FolderProblem::NotPlain))
    );
    assert_eq!(
        remove_bw_folder(dir.path(), &name, &none(), &none()),
        Err(FolderError::Refused(FolderProblem::NotPlain))
    );
    assert_eq!(
        remove_bw_folder(dir.path(), SHARED_NAME, &none(), &none()),
        Err(FolderError::Refused(FolderProblem::NotPlain))
    );
    assert!(dir.path().join(&name).is_file());
    assert!(dir.path().join("tmp").is_file());
}

#[test]
fn a_failure_part_of_the_way_stops_and_the_folder_is_listed_again() {
    let dir = tempfile::tempdir().expect("tempdir");
    let name = digest('2');
    account(dir.path(), &name, b"cache");
    fs::write(dir.path().join(&name).join("home/config"), b"c").expect("write");
    // `home` cannot be written, so its file cannot be removed.
    let home = dir.path().join(&name).join("home");
    fs::set_permissions(&home, fs::Permissions::from_mode(0o500)).expect("chmod");

    let result = remove_bw_folder(dir.path(), &name, &none(), &none());
    fs::set_permissions(&home, fs::Permissions::from_mode(0o700)).expect("chmod");
    assert_eq!(
        result,
        Err(FolderError::Io(std::io::ErrorKind::PermissionDenied))
    );
    assert!(home.join("config").exists(), "the rest stays");
    assert_eq!(listed(dir.path(), &none(), &none()), vec![name.clone()]);

    remove_bw_folder(dir.path(), &name, &none(), &none()).expect("remove");
    assert!(!dir.path().join(&name).exists());
}

#[test]
fn a_missing_folder_has_nothing_to_list_or_remove() {
    let dir = tempfile::tempdir().expect("tempdir");
    let root = dir.path().join("bw");
    assert_eq!(listed(&root, &none(), &none()), Vec::<String>::new());
    assert_eq!(
        remove_bw_folder(&root, &digest('3'), &none(), &none()),
        Err(FolderError::Missing)
    );
    fs::create_dir(&root).expect("mkdir");
    assert_eq!(
        remove_bw_folder(&root, SHARED_NAME, &none(), &none()),
        Err(FolderError::Missing)
    );
}

/// Settings check the `bw` program in a folder of its own inside Leyline's
/// `bw` folder (`bw_program_version` in the FFI). Starting a vault there
/// must not make the earlier shared folder, which is offered for removal.
#[test]
fn a_program_check_folder_is_not_listed_as_the_earlier_shared_folder() {
    use leyline_sealed::TargetId;
    use leyline_vault::bw::{BwConfig, BwVault};

    let tmp = tempfile::tempdir().expect("tmp");
    let root = tmp.path().join("bw");
    let start = |folder: &Path| {
        BwVault::new(BwConfig {
            program: "/bin/sh".into(),
            root: folder.to_owned(),
            ca_file: None,
            timeout: std::time::Duration::from_secs(1),
            unlock_target: TargetId::from_digest([1; 32]),
            session_target: TargetId::from_digest([2; 32]),
        })
        .expect("vault");
    };
    start(&root.join("program-check"));
    assert_eq!(listed(&root, &none(), &none()), Vec::<String>::new());
    // Started at the root itself, as the check did before, it is.
    start(&root);
    assert_eq!(
        listed(&root, &none(), &none()),
        vec![SHARED_NAME.to_owned()]
    );
}
