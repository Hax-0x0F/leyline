//! What the app counts while a merge waits, on a copy of the macOS shell's
//! example workspace. A file that holds both sides of a conflict is no fault
//! of the workspace; anything else that is wrong still counts.

use std::fs;
use std::path::{Path, PathBuf};
use std::sync::Arc;

use leyline_ffi::types::{CheckReport, WorkspaceTree};
use leyline_ffi::{OpenWorkspace, default_limits, open_workspace};
use tempfile::TempDir;

const NAS: &str = "spaces/lab/resources/nas01.yml";
const ROUTER: &str = "spaces/lab/resources/router01.yml";

fn copy(from: &Path, to: &Path) {
    fs::create_dir_all(to).unwrap();
    for entry in fs::read_dir(from).unwrap() {
        let entry = entry.unwrap();
        let target = to.join(entry.file_name());
        if entry.file_type().unwrap().is_dir() {
            copy(&entry.path(), &target);
        } else {
            fs::copy(entry.path(), target).unwrap();
        }
    }
}

fn example_copy() -> TempDir {
    let dir = tempfile::tempdir().unwrap();
    let example = PathBuf::from(env!("CARGO_MANIFEST_DIR"))
        .join("../../../platform/macos/fixtures/example-workspace");
    copy(&example, dir.path());
    dir
}

fn open(dir: &TempDir) -> Arc<OpenWorkspace> {
    open_workspace(dir.path().to_str().unwrap().to_owned(), default_limits()).unwrap()
}

fn errors(report: &CheckReport) -> u32 {
    report.summary.problems.errors
}

fn lab_errors(tree: &WorkspaceTree) -> u32 {
    let lab = tree.spaces.iter().find(|s| s.folder == "lab").unwrap();
    lab.problems.errors
}

fn replace(dir: &TempDir, file: &str, from: &str, to: &str) {
    let path = dir.path().join(file);
    let text = fs::read_to_string(&path).unwrap();
    assert!(text.contains(from), "{file} has no {from:?}");
    fs::write(path, text.replace(from, to)).unwrap();
}

#[test]
fn a_waiting_conflict_is_not_counted_as_a_fault() {
    let dir = example_copy();
    let clean = errors(&open(&dir).report());

    replace(
        &dir,
        NAS,
        "address: 192.0.2.40\n",
        "<<<<<<< HEAD\naddress: 192.0.2.60\n=======\naddress: 192.0.2.50\n>>>>>>> origin/main\n",
    );
    // Without a merge the markers are a fault like any other.
    let broken = open(&dir);
    assert!(errors(&broken.report()) > clean);

    fs::create_dir(dir.path().join(".git")).unwrap();
    fs::write(dir.path().join(".git/MERGE_HEAD"), "0".repeat(40) + "\n").unwrap();
    let waiting = open(&dir);
    assert_eq!(errors(&waiting.report()), clean);
    assert_eq!(lab_errors(&waiting.tree()), 0);
    // The file's own page still says why it cannot be read.
    let page = waiting.resource(NAS.to_owned()).unwrap();
    assert_ne!(page.problems.len(), 0);

    // So does an error of the conflicted file itself, outside the conflict.
    replace(&dir, NAS, "type: device\n", "type: nonsense\n");
    let own_error = open(&dir);
    assert!(errors(&own_error.report()) > clean);
    assert!(lab_errors(&own_error.tree()) > 0);
    assert!(
        own_error
            .report()
            .problems
            .iter()
            .any(|p| p.file.as_deref() == Some(NAS))
    );
    replace(&dir, NAS, "type: nonsense\n", "type: device\n");

    // Something else that is wrong still counts and shows.
    replace(&dir, ROUTER, "address: 192.0.2.1\n", "address: [broken\n");
    let with_error = open(&dir);
    assert!(errors(&with_error.report()) > clean);
    assert!(lab_errors(&with_error.tree()) > 0);
    assert!(
        with_error
            .report()
            .problems
            .iter()
            .any(|p| p.file.as_deref() == Some(ROUTER))
    );
}
