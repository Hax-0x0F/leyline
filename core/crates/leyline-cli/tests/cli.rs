//! The `leyline` command: exit codes, text and JSON output.

use std::path::{Path, PathBuf};
use std::process::{Command, Output};

use leyline_core::{Limits, check_file};
use serde_json::Value;

fn repo() -> PathBuf {
    PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../../..")
}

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

#[test]
fn check_passes_on_a_valid_workspace() {
    let output = run(&["check", path(&fixture("valid-workspace"))]);
    assert_eq!(output.status.code(), Some(0));
    let text = String::from_utf8(output.stdout).expect("UTF-8");
    assert!(text.starts_with("No problems in 22 files"), "{text}");
}

#[test]
fn check_json_shape() {
    let output = run(&["check", "--json", path(&fixture("broken-workspace"))]);
    assert_eq!(output.status.code(), Some(1));
    let report = json(&output);
    assert_eq!(report["format"], "leyline.check/1");
    assert_eq!(report["target"], "workspace");
    assert_eq!(report["workspace"]["name"], "Broken fixture workspace");
    assert_eq!(report["passed"], false);
    assert_eq!(report["read_only"], true);
    assert_eq!(report["summary"]["errors"], 18);
    assert_eq!(report["summary"]["warnings"], 2);
    let problems = report["problems"].as_array().expect("problems");
    let missing = problems
        .iter()
        .find(|p| p["code"] == "missing-reference")
        .expect("missing-reference");
    assert_eq!(missing["severity"], "error");
    assert_eq!(missing["file"], "spaces/a/resources/missing-parent.yml");
    assert_eq!(missing["line"], 6);
    assert_eq!(missing["field"], "parent");
    assert_eq!(missing["pointer"], "/parent");
    assert!(missing["message"].as_str().is_some_and(|m| !m.is_empty()));
    assert!(missing["hint"].as_str().is_some_and(|m| !m.is_empty()));
    let duplicate = problems
        .iter()
        .find(|p| p["code"] == "duplicate-id")
        .expect("duplicate-id");
    assert_eq!(
        duplicate["related"][0]["file"],
        "spaces/a/resources/dup-2.yml"
    );
    let missing_space = problems
        .iter()
        .find(|p| p["code"] == "space-file-missing")
        .expect("space");
    assert_eq!(missing_space["line"], Value::Null);
}

#[test]
fn check_on_every_schema_example() {
    for (kind, exit) in [("valid", 0), ("invalid", 1)] {
        let dir = repo().join("schema/v0/examples").join(kind);
        for entry in std::fs::read_dir(&dir).expect("examples") {
            let file = entry.expect("entry").path();
            let output = run(&["check", "--json", path(&file)]);
            assert_eq!(output.status.code(), Some(exit), "{}", file.display());
            let report = json(&output);
            assert_eq!(report["target"], "file");
            let codes: Vec<&str> = report["problems"]
                .as_array()
                .expect("problems")
                .iter()
                .filter_map(|p| p["code"].as_str())
                .collect();
            let name = path(&file);
            let expected = check_file(
                name,
                std::fs::read(&file).expect("read"),
                &Limits::default(),
            );
            let expected: Vec<&str> = expected.problems.iter().map(|p| p.code.as_str()).collect();
            assert_eq!(codes, expected, "{}", file.display());
            assert_eq!(codes.is_empty(), exit == 0, "{}", file.display());
        }
    }
}

#[test]
fn check_cannot_run() {
    let missing = run(&["check", "/nonexistent-leyline-path"]);
    assert_eq!(missing.status.code(), Some(2));
    assert!(String::from_utf8_lossy(&missing.stderr).starts_with("leyline: cannot open"));
    let as_json = run(&["check", "--json", "/nonexistent-leyline-path"]);
    assert_eq!(as_json.status.code(), Some(2));
    assert_eq!(json(&as_json)["format"], "leyline.error/1");
    let readme = repo().join("README.md");
    assert_eq!(
        run(&["check", path(&readme.with_extension("txt"))])
            .status
            .code(),
        Some(2)
    );
    assert_eq!(run(&["check"]).status.code(), Some(2));
    assert_eq!(run(&["frobnicate"]).status.code(), Some(2));
}

#[test]
fn search_exit_codes_and_json() {
    let workspace = fixture("valid-workspace");
    let found = run(&["search", "--json", path(&workspace), "router01"]);
    assert_eq!(found.status.code(), Some(0));
    let results = json(&found);
    assert_eq!(results["format"], "leyline.search/1");
    assert_eq!(results["query"], "router01");
    assert_eq!(results["truncated"], false);
    assert_eq!(results["problems"]["errors"], 0);
    let first = &results["matches"][0];
    for key in [
        "file", "line", "space", "kind", "id", "name", "field", "text",
    ] {
        assert!(first.get(key).is_some(), "missing {key}");
    }
    let none = run(&["search", path(&workspace), "no-such-text-anywhere"]);
    assert_eq!(none.status.code(), Some(1));
    assert_eq!(String::from_utf8_lossy(&none.stdout), "No matches.\n");
    assert_eq!(
        run(&["search", path(&workspace), " "]).status.code(),
        Some(2)
    );
    let limited = run(&["search", "--json", "--limit", "2", path(&workspace), "e"]);
    assert_eq!(json(&limited)["truncated"], true);
}

#[test]
fn text_output_cannot_control_the_terminal() {
    let dir = tempfile::tempdir().expect("temp dir");
    std::fs::write(
        dir.path().join("leyline.yml"),
        "schema: leyline/v0\nkind: workspace\nid: eeeeeeee-0000-4000-8000-000000000001\nname: \"Bad \\e[31mname\"\nextra\\e]0;title\\a: 1\n",
    )
    .expect("write");
    let output = run(&["check", path(dir.path())]);
    assert_eq!(output.status.code(), Some(1));
    assert!(
        !output.stdout.contains(&0x1b),
        "{}",
        String::from_utf8_lossy(&output.stdout)
    );
    let found = run(&["search", path(dir.path()), "bad"]);
    assert!(!found.stdout.contains(&0x1b));
    assert!(String::from_utf8_lossy(&found.stdout).contains("Bad \u{fffd}[31mname"));
}
