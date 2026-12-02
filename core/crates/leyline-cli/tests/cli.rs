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
fn search_takes_several_words() {
    let workspace = fixture("valid-workspace");
    // Words as separate arguments are the same as one quoted argument.
    let apart = run(&["search", "--json", path(&workspace), "router01", "EDGE"]);
    let quoted = run(&["search", "--json", path(&workspace), "router01 edge"]);
    assert_eq!(apart.status.code(), Some(0));
    let apart = json(&apart);
    assert_eq!(apart["query"], "router01 EDGE");
    assert_eq!(apart["matches"], json(&quoted)["matches"]);
    // Every match is in the one file that has both words.
    let matches = apart["matches"].as_array().expect("matches");
    assert_ne!(matches.len(), 0);
    assert!(
        matches
            .iter()
            .all(|m| m["file"] == "spaces/lab/resources/router01.yml")
    );
    // A word that no file has with the others finds nothing.
    let none = run(&["search", path(&workspace), "router01", "no-such-word"]);
    assert_eq!(none.status.code(), Some(1));
    // No words is an error of the arguments.
    assert_eq!(run(&["search", path(&workspace)]).status.code(), Some(2));
    // More than 32 different words cannot run.
    let words: Vec<String> = (0..33).map(|i| format!("w{i}")).collect();
    let mut args = vec!["search", "--json", path(&workspace)];
    args.extend(words.iter().map(String::as_str));
    let refused = run(&args);
    assert_eq!(refused.status.code(), Some(2));
    assert_eq!(json(&refused)["format"], "leyline.error/1");
    args.pop();
    assert_eq!(run(&args).status.code(), Some(1));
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

#[test]
fn show_text_names_each_source() {
    let output = run(&["show", path(&fixture("inheritance")), "north-server"]);
    assert_eq!(output.status.code(), Some(0));
    let text = String::from_utf8(output.stdout).expect("UTF-8");
    assert!(
        text.starts_with("north-server (dddddddd-0000-4000-8000-000000000031)\n"),
        "{text}"
    );
    for line in [
        "  space     `Site` (spaces/site/space.yml)",
        "  port      2202\n            from the defaults of location `North`, spaces/site/locations/north.yml:7",
        "  login     shared account, user `deploy`, key in local slot `deploy-key`\n            from the defaults of location `North`, spaces/site/locations/north.yml:8",
        "  route     `Local network` (dddddddd-0000-4000-8000-000000000021, spaces/site/routes/local.yml)\n            from the defaults of space `Site`, spaces/site/space.yml:8",
        "  host      192.0.2.31\n            from the resource's address, spaces/site/resources/north-server.yml:7",
        "Access entry `ssh-emergency`, ssh, emergency access: Break glass",
        "  login     shared account, user `root`, secret in KeePass database `site`, entry dddddddd-0000-4000-8000-0000000000f2\n            from this access entry, spaces/site/resources/north-server.yml:16",
        "Access entry `panel`, web\n  url       https://north-server.example.com/\n  route     ",
        "Access entry `assistant`, mcp\n  connector site-inventory\n",
        "  port      not set",
    ] {
        assert!(text.contains(line), "missing {line:?} in\n{text}");
    }
    assert!(!text.contains("unknown"), "{text}");
    assert_eq!(String::from_utf8_lossy(&output.stderr), "");
}

#[test]
fn show_json_shape() {
    let output = run(&[
        "show",
        "--json",
        path(&fixture("inheritance")),
        "north-server",
    ]);
    assert_eq!(output.status.code(), Some(0));
    let shown = json(&output);
    assert_eq!(shown["format"], "leyline.show/1");
    assert_eq!(shown["complete"], true);
    assert_eq!(shown["problems"]["errors"], 0);
    let resource = &shown["resource"];
    assert_eq!(resource["id"], "dddddddd-0000-4000-8000-000000000031");
    assert_eq!(resource["name"], "north-server");
    assert_eq!(resource["file"], "spaces/site/resources/north-server.yml");
    assert_eq!(resource["space"]["folder"], "site");
    assert_eq!(resource["space"]["name"], "Site");
    assert_eq!(resource["space"]["problem"], Value::Null);
    assert_eq!(resource["location"]["name"], "North");
    assert_eq!(resource["location"]["problem"], Value::Null);

    let access = shown["access"].as_array().expect("access");
    assert_eq!(access.len(), 7);
    let ssh = &access[0];
    for key in [
        "id",
        "label",
        "protocol",
        "emergency",
        "host",
        "port",
        "route",
        "login",
        "url",
        "connector",
        "identity",
    ] {
        assert!(ssh.get(key).is_some(), "missing {key}");
    }
    assert_eq!(ssh["protocol"], "ssh");
    assert_eq!(ssh["port"]["state"], "set");
    assert_eq!(ssh["port"]["value"], 2202);
    assert_eq!(ssh["port"]["level"], "location");
    let from = &ssh["port"]["from"];
    assert_eq!(from["level"], "location");
    assert_eq!(from["id"], "dddddddd-0000-4000-8000-000000000011");
    assert_eq!(from["file"], "spaces/site/locations/north.yml");
    assert_eq!(from["line"], 7);
    assert_eq!(from["field"], "defaults.ssh.port");
    assert_eq!(from["pointer"], "/defaults/ssh/port");
    assert_eq!(ssh["route"]["value"]["name"], "Local network");
    assert_eq!(ssh["route"]["value"]["problem"], Value::Null);
    assert_eq!(
        ssh["login"]["value"],
        serde_json::json!({
            "account": "shared",
            "user": "deploy",
            "secret": null,
            "key": {"provider": "local", "slot": "deploy-key"},
        })
    );
    assert_eq!(
        access[1]["login"]["value"]["secret"],
        serde_json::json!({
            "provider": "keepass",
            "database": "site",
            "entry": "dddddddd-0000-4000-8000-0000000000f2",
            "field": null,
        })
    );
    assert_eq!(access[2]["emergency"], true);
    assert_eq!(access[2]["label"], "Break glass");
    assert_eq!(
        access[2]["login"]["value"]["secret"],
        serde_json::json!({
            "provider": "vaultwarden",
            "item": "dddddddd-0000-4000-8000-0000000000f3",
            "field": null,
        })
    );
    let winbox = &access[4];
    assert_eq!(
        winbox["login"],
        serde_json::json!({"state": "not-set", "value": null, "level": null, "from": null})
    );
    let panel = &access[5];
    assert_eq!(panel["url"], "https://north-server.example.com/");
    assert_eq!(panel["host"]["state"], "not-set");
    assert_eq!(panel["route"]["level"], "location");
    assert_eq!(access[6]["connector"], "site-inventory");
}

#[test]
fn show_json_keys_and_methods() {
    let lab = run(&[
        "show",
        "--json",
        path(&fixture("valid-workspace")),
        "router01",
    ]);
    let router = json(&lab);
    assert_eq!(
        router["access"][0]["login"]["value"]["key"]["provider"],
        "ssh-agent"
    );
    assert_eq!(
        router["access"][2]["identity"]["tls_spki"][0],
        "sha256/AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA="
    );
    let server = json(&run(&[
        "show",
        "--json",
        path(&fixture("valid-workspace")),
        "server01",
    ]));
    assert_eq!(
        server["access"][1]["login"]["value"],
        serde_json::json!({"account": "personal", "slot": "admin", "method": "kerberos"})
    );
    assert_eq!(server["access"][0]["login"]["value"]["method"], Value::Null);
}

#[test]
fn show_marks_unknown_values_and_broken_references() {
    let workspace = fixture("inheritance-broken");
    let output = run(&["show", "--json", path(&workspace), "missing-location"]);
    assert_eq!(output.status.code(), Some(1));
    let shown = json(&output);
    assert_eq!(shown["complete"], false);
    assert_eq!(shown["resource"]["location"]["problem"], "not-found");
    assert_eq!(
        shown["access"][0]["port"],
        serde_json::json!({"state": "unknown", "value": null, "level": "location", "from": null})
    );
    assert!(shown["problems"]["errors"].as_u64().is_some_and(|n| n > 0));

    let text = String::from_utf8(run(&["show", path(&workspace), "location-is-route"]).stdout)
        .expect("UTF-8");
    assert!(
        text.contains("  port      unknown, because the location does not resolve: the object with this id is of another kind"),
        "{text}"
    );

    let routes = json(&run(&["show", "--json", path(&workspace), "route-missing"]));
    assert_eq!(routes["access"][0]["route"]["state"], "set");
    assert_eq!(
        routes["access"][0]["route"]["value"]["problem"],
        "not-found"
    );
    assert_eq!(
        routes["access"][1]["route"]["value"]["problem"],
        "file-has-errors"
    );

    let space = run(&["show", path(&workspace), "no-space-file"]);
    assert_eq!(space.status.code(), Some(1));
    let text = String::from_utf8(space.stdout).expect("UTF-8");
    assert!(
        text.contains("  space     folder `c`, whose defaults cannot be read (spaces/c/space.yml: the file does not exist)"),
        "{text}"
    );
    assert!(
        text.contains(
            "  port      unknown, because spaces/c/space.yml cannot be read: the file does not exist"
        ),
        "{text}"
    );
    assert!(text.contains("Some values are unknown"), "{text}");
    assert!(String::from_utf8_lossy(&space.stderr).starts_with("Note: the workspace has"));
}

#[test]
fn show_cannot_run() {
    let inheritance = fixture("inheritance");
    for (query, message) in [
        ("twin", "`twin` matches 2 resources"),
        (
            "no-such-resource",
            "no resource has the id or name `no-such-resource`",
        ),
        (
            "dddddddd-0000-4000-8000-000000000021",
            "dddddddd-0000-4000-8000-000000000021 is a route (spaces/site/routes/local.yml), not a resource",
        ),
    ] {
        let output = run(&["show", path(&inheritance), query]);
        assert_eq!(output.status.code(), Some(2), "{query}");
        let error = String::from_utf8_lossy(&output.stderr);
        assert!(error.starts_with(&format!("leyline: {message}")), "{error}");
        assert_eq!(String::from_utf8_lossy(&output.stdout), "");
        let as_json = run(&["show", "--json", path(&inheritance), query]);
        assert_eq!(as_json.status.code(), Some(2));
        assert_eq!(json(&as_json)["format"], "leyline.error/1");
    }
    let broken = fixture("inheritance-broken");
    for query in ["broken-resource", "dup-resource-one"] {
        let output = run(&["show", path(&broken), query]);
        assert_eq!(output.status.code(), Some(2), "{query}");
        assert!(String::from_utf8_lossy(&output.stderr).contains("leyline check"));
    }
    assert_eq!(
        run(&["show", "/nonexistent-leyline-path", "x"])
            .status
            .code(),
        Some(2)
    );
    assert_eq!(run(&["show", path(&inheritance)]).status.code(), Some(2));
}

#[test]
fn show_cannot_control_the_terminal() {
    let dir = tempfile::tempdir().expect("temp dir");
    let space = dir.path().join("spaces/lab");
    std::fs::create_dir_all(space.join("resources")).expect("folders");
    std::fs::write(
        dir.path().join("leyline.yml"),
        "schema: leyline/v0\nkind: workspace\nid: eeeeeeee-0000-4000-8000-000000000001\nname: W\n",
    )
    .expect("write");
    std::fs::write(
        space.join("space.yml"),
        "schema: leyline/v0\nkind: space\nid: eeeeeeee-0000-4000-8000-000000000002\nname: \"Lab \\e[31m\"\n",
    )
    .expect("write");
    std::fs::write(
        space.join("resources/r.yml"),
        "schema: leyline/v0\nkind: resource\nid: eeeeeeee-0000-4000-8000-000000000003\nname: \"Bad \\e[31mname\"\ntype: device\naccess:\n  - {id: a, protocol: ssh, label: \"x\\e]0;title\\a\", login: {account: shared, user: \"u\\e[2J\"}}\n",
    )
    .expect("write");
    let output = run(&[
        "show",
        path(dir.path()),
        "eeeeeeee-0000-4000-8000-000000000003",
    ]);
    assert_eq!(output.status.code(), Some(0));
    let text = String::from_utf8_lossy(&output.stdout);
    assert!(!output.stdout.contains(&0x1b), "{text}");
    assert!(!output.stdout.contains(&0x07), "{text}");
    assert!(text.contains("Bad \u{fffd}[31mname"), "{text}");
    let missing = run(&["show", path(dir.path()), "\u{1b}[31m"]);
    assert_eq!(missing.status.code(), Some(2));
    assert!(!missing.stderr.contains(&0x1b));
}
