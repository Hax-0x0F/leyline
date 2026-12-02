//! The `leyline` command on `.leyline` files: the same checks, search and
//! show as on the folder, and refusal of hostile archives. Archives are
//! built from bytes when the test runs.

#[path = "../../leyline-core/tests/zipkit/mod.rs"]
mod zipkit;

use std::path::{Path, PathBuf};
use std::process::{Command, Output};

use serde_json::Value;
use zipkit::{Item, Zip};

fn fixture(name: &str) -> PathBuf {
    PathBuf::from(env!("CARGO_MANIFEST_DIR"))
        .join("../leyline-core/tests/fixtures")
        .join(name)
}

fn run(args: &[&str]) -> Output {
    Command::new(env!("CARGO_BIN_EXE_leyline"))
        .args(args)
        .output()
        .expect("run leyline")
}

fn path(p: &Path) -> &str {
    p.to_str().expect("UTF-8 path")
}

fn json(output: &Output) -> Value {
    serde_json::from_slice(&output.stdout).expect("JSON output")
}

/// Writes an archive of a fixture, with extra items, into `dir`.
fn archive(dir: &Path, name: &str, fixture_name: &str, extra: Vec<Item>) -> PathBuf {
    let mut items = zipkit::from_folder(&fixture(fixture_name), false);
    items.extend(extra);
    let file = dir.join(name);
    std::fs::write(&file, Zip::new(items).build()).expect("write archive");
    file
}

#[test]
fn check_search_and_show_match_the_folder() {
    let dir = tempfile::tempdir().expect("temp dir");
    let valid = archive(dir.path(), "valid.leyline", "valid-workspace", vec![]);
    let output = run(&["check", path(&valid)]);
    assert_eq!(output.status.code(), Some(0));
    let text = String::from_utf8(output.stdout).expect("UTF-8");
    assert!(text.starts_with("No problems in 22 files"), "{text}");

    let report = json(&run(&["check", "--json", path(&valid)]));
    assert_eq!(report["target"], "workspace");
    assert_eq!(report["source"], "archive");
    assert_eq!(report["refused"], false);
    assert_eq!(report["read_only"], false);
    assert_eq!(report["read_only_reasons"], serde_json::json!([]));
    assert_eq!(report["workspace"]["name"], "Fixture workspace");

    let broken = archive(dir.path(), "broken.leyline", "broken-workspace", vec![]);
    let from_folder = json(&run(&[
        "check",
        "--json",
        path(&fixture("broken-workspace")),
    ]));
    let from_archive = json(&run(&["check", "--json", path(&broken)]));
    assert_eq!(from_folder["source"], "folder");
    assert_eq!(
        from_folder["read_only_reasons"],
        serde_json::json!(["newer-schema"])
    );
    // The archive also holds README.txt, which saving would lose.
    assert_eq!(
        from_archive["read_only_reasons"],
        serde_json::json!(["newer-schema", "not-read"])
    );
    assert_eq!(from_folder["summary"], from_archive["summary"]);
    let codes = |v: &Value| -> Vec<(Value, Value, Value)> {
        v["problems"]
            .as_array()
            .expect("problems")
            .iter()
            .map(|p| (p["code"].clone(), p["file"].clone(), p["line"].clone()))
            .collect()
    };
    assert_eq!(codes(&from_folder), codes(&from_archive));

    let search = |p: &Path| run(&["search", "--json", path(p), "router"]);
    let (a, b) = (search(&fixture("valid-workspace")), search(&valid));
    assert_eq!(a.status.code(), Some(0));
    assert_eq!(json(&a), json(&b));

    let inheritance = archive(dir.path(), "inheritance.leyline", "inheritance", vec![]);
    let show = |p: &Path| run(&["show", "--json", path(p), "north-server"]);
    let (a, b) = (show(&fixture("inheritance")), show(&inheritance));
    assert_eq!(a.status.code(), b.status.code());
    assert_eq!(json(&a), json(&b));
}

#[test]
fn an_unknown_file_makes_the_archive_read_only() {
    let dir = tempfile::tempdir().expect("temp dir");
    let file = archive(
        dir.path(),
        "extra.leyline",
        "valid-workspace",
        vec![Item::file("README.md", b"# Read me\n")],
    );
    let output = run(&["check", path(&file)]);
    assert_eq!(output.status.code(), Some(0));
    let text = String::from_utf8(output.stdout).expect("UTF-8");
    assert!(text.contains("not read, which saving would lose"), "{text}");
    let report = json(&run(&["check", "--json", path(&file)]));
    assert_eq!(report["read_only"], true);
    assert_eq!(report["read_only_reasons"], serde_json::json!(["not-read"]));
    assert_eq!(report["passed"], true);
}

#[test]
fn a_hostile_archive_is_refused() {
    let dir = tempfile::tempdir().expect("temp dir");
    let file = archive(
        dir.path(),
        "hostile.leyline",
        "valid-workspace",
        vec![Item::file("../\u{1b}[2Jevil.yml", b"x")],
    );
    let output = run(&["check", path(&file)]);
    assert_eq!(output.status.code(), Some(1));
    let text = String::from_utf8(output.stdout).expect("UTF-8");
    assert!(!text.contains('\u{1b}'), "{text}");
    assert!(text.contains("archive-unsafe-path"), "{text}");
    assert!(text.contains("refused as a whole"), "{text}");
    let report = json(&run(&["check", "--json", path(&file)]));
    assert_eq!(report["refused"], true);
    assert_eq!(report["read_only"], true);
    assert_eq!(report["read_only_reasons"], serde_json::json!(["refused"]));
    assert_eq!(report["workspace"], Value::Null);
    assert_eq!(report["summary"]["files"], 0);
    assert_eq!(report["problems"][0]["code"], "archive-unsafe-path");
    // Search and show have nothing to read.
    for args in [
        vec!["search", path(&file), "router"],
        vec!["show", path(&file), "router01"],
    ] {
        let output = run(&args);
        assert_eq!(output.status.code(), Some(2), "{args:?}");
        let error = String::from_utf8_lossy(&output.stderr);
        assert!(error.contains("was refused"), "{error}");
        assert!(!error.contains('\u{1b}'), "{error}");
    }
    let output = run(&["search", "--json", path(&file), "router"]);
    assert_eq!(json(&output)["format"], "leyline.error/1");
}

#[test]
fn other_files_and_broken_paths_cannot_run() {
    let dir = tempfile::tempdir().expect("temp dir");
    let zip = dir.path().join("workspace.zip");
    std::fs::write(&zip, Zip::new(vec![]).build()).expect("write");
    let output = run(&["check", path(&zip)]);
    assert_eq!(output.status.code(), Some(2));
    assert!(String::from_utf8_lossy(&output.stderr).contains(".leyline file"));
    let missing = dir.path().join("missing.leyline");
    for args in [
        vec!["check", path(&missing)],
        vec!["search", path(&missing), "x"],
        vec!["show", path(&missing), "x"],
    ] {
        assert_eq!(run(&args).status.code(), Some(2), "{args:?}");
    }
    // A folder whose name ends in .leyline is read as a folder.
    let folder = dir.path().join("folder.leyline");
    std::fs::create_dir(&folder).expect("mkdir");
    let report = json(&run(&["check", "--json", path(&folder)]));
    assert_eq!(report["source"], "folder");
}
