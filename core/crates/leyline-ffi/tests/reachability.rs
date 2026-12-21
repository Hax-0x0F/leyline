//! Reachability and the terminal's settings through the adapter (ADR 0033).
//! The core's own tests cover every rule and the connection itself; these
//! check that the adapter passes results, the off switch and the settings
//! on. No test connects to a real host: the addresses are private ones with
//! the first Connect still to come, or routes that are never checked.

use std::fs;
use std::path::Path;

use leyline_ffi::reachability::{
    LocalNetworkPolicy, ReachabilityChecker, ReachabilityMark, ReachabilityWhy, TerminalLookError,
    contrast_ratio, decode_terminal_look, default_terminal_look, encode_terminal_look,
    terminal_contrast_palettes,
};
use leyline_ffi::{default_limits, open_workspace};
use tempfile::TempDir;

const HOST: &str = "dddddddd-0000-4000-8000-000000000010";
const JUMP: &str = "dddddddd-0000-4000-8000-0000000000a2";

fn put(root: &Path, path: &str, text: &str) {
    let full = root.join(path);
    fs::create_dir_all(full.parent().unwrap()).unwrap();
    fs::write(full, text).unwrap();
}

fn checker() -> (TempDir, std::sync::Arc<ReachabilityChecker>) {
    let dir = tempfile::tempdir().unwrap();
    let root = dir.path();
    put(
        root,
        "leyline.yml",
        "schema: leyline/v0\nkind: workspace\nid: dddddddd-0000-4000-8000-000000000001\nname: Reach\n",
    );
    put(
        root,
        "spaces/lab/space.yml",
        "schema: leyline/v0\nkind: space\nid: dddddddd-0000-4000-8000-000000000002\nname: Lab\n",
    );
    put(
        root,
        "spaces/lab/routes/jump.yml",
        &format!(
            "schema: leyline/v0\nkind: route\nid: {JUMP}\nname: Jump\ntype: jump\njump: {{resource: {HOST}, access: ssh}}\n"
        ),
    );
    put(
        root,
        "spaces/lab/resources/host.yml",
        &format!(
            "schema: leyline/v0\nkind: resource\nid: {HOST}\nname: host\ntype: device\naddress: {}.1.2.3\naccess:\n  - {{id: ssh, protocol: ssh}}\n  - {{id: behind, protocol: ssh, route: {JUMP}}}\n  - {{id: mcp, protocol: mcp, connector: example}}\n",
            10 // a private address: before the first Connect nothing connects
        ),
    );
    let workspace = open_workspace(root.to_str().unwrap().to_owned(), default_limits()).unwrap();
    (dir, ReachabilityChecker::new(workspace))
}

#[test]
fn a_check_gives_a_mark_a_reason_and_a_summary_for_each_resource() {
    let (_dir, checker) = checker();
    let found = checker.check(
        vec![HOST.to_owned(), "not-a-resource".to_owned()],
        true,
        LocalNetworkPolicy::AfterFirstConnect,
    );
    assert_eq!(found.len(), 1);
    let host = &found[0];
    assert_eq!(host.resource, HOST);
    let by = |id: &str| {
        host.entries
            .iter()
            .find(|e| e.access == id)
            .unwrap()
            .result
            .clone()
    };
    // A private address before the first Connect: nothing connects.
    assert_eq!(by("ssh").mark, ReachabilityMark::Unknown);
    assert_eq!(by("ssh").why, ReachabilityWhy::UntilFirstConnect);
    assert_eq!(by("ssh").text, "Not checked until the first Connect");
    assert_eq!(by("behind").why, ReachabilityWhy::BehindJumpHost);
    assert_eq!(by("behind").text, "Not checked: behind a jump host");
    assert_eq!(by("mcp").why, ReachabilityWhy::Connector);
    assert_eq!(host.summary.mark, ReachabilityMark::Unknown);
    // The results stay in memory, until forgotten.
    assert_eq!(checker.last(vec![HOST.to_owned()], true), found);
    checker.forget();
    let none = checker.last(vec![HOST.to_owned()], true);
    assert_eq!(none.len(), 0, "{none:?}");
}

#[test]
fn off_means_checks_off_everywhere_and_drops_the_results() {
    let (_dir, checker) = checker();
    let _ = checker.check(
        vec![HOST.to_owned()],
        true,
        LocalNetworkPolicy::AfterFirstConnect,
    );
    let off = checker.check(vec![HOST.to_owned()], false, LocalNetworkPolicy::Allowed);
    assert_eq!(off[0].entries.len(), 3);
    for entry in &off[0].entries {
        assert_eq!(entry.result.mark, ReachabilityMark::Unknown);
        assert_eq!(entry.result.why, ReachabilityWhy::ChecksOff);
        assert_eq!(entry.result.text, "Checks off");
    }
    assert_eq!(off[0].summary.text, "Checks off");
    // Nothing is kept, and `last` shows "Checks off" while off.
    let none = checker.last(vec![HOST.to_owned()], true);
    assert_eq!(none.len(), 0, "{none:?}");
    assert_eq!(checker.last(vec![HOST.to_owned()], false), off);
}

#[test]
fn the_default_terminal_look_round_trips() {
    let look = default_terminal_look();
    assert_eq!(look.font, "SF Mono");
    assert!((look.size - 13.0).abs() < f64::EPSILON);
    assert_eq!(look.light.ansi.len(), 16);
    assert_eq!(look.dark.ansi.len(), 16);
    let bytes = encode_terminal_look(look.clone()).unwrap();
    assert_eq!(decode_terminal_look(bytes).unwrap(), look);

    let mut changed = look;
    changed.font = "Menlo".to_owned();
    changed.size = 16.0;
    changed.dark.background = "#000000".to_owned();
    let bytes = encode_terminal_look(changed.clone()).unwrap();
    assert_eq!(decode_terminal_look(bytes).unwrap(), changed);
}

#[test]
fn the_increase_contrast_palettes_are_separate_from_the_stored_look() {
    let palettes = terminal_contrast_palettes();
    let look = default_terminal_look();
    for (more, usual) in [(palettes.light, look.light), (palettes.dark, look.dark)] {
        assert_eq!(more.ansi.len(), 16);
        assert_ne!(more, usual);
        let ratio = contrast_ratio(more.foreground, more.background).unwrap();
        assert!(ratio >= 12.0, "{ratio}");
    }
}

#[test]
fn bad_terminal_values_are_refused() {
    let good = default_terminal_look();
    let mut look = good.clone();
    look.size = 5.0;
    assert_eq!(encode_terminal_look(look), Err(TerminalLookError::BadSize));
    let mut look = good.clone();
    look.font = String::new();
    assert_eq!(encode_terminal_look(look), Err(TerminalLookError::BadFont));
    let mut look = good.clone();
    look.light.cursor = "red".to_owned();
    assert_eq!(
        encode_terminal_look(look),
        Err(TerminalLookError::BadColour)
    );
    let mut look = good;
    look.dark.ansi.pop();
    assert_eq!(
        encode_terminal_look(look),
        Err(TerminalLookError::BadColour)
    );
    assert_eq!(
        decode_terminal_look(b"{}".to_vec()),
        Err(TerminalLookError::Damaged)
    );
    assert!(
        (contrast_ratio("#000000".to_owned(), "#ffffff".to_owned()).unwrap() - 21.0).abs() < 1e-9
    );
    assert_eq!(
        contrast_ratio("x".to_owned(), "#ffffff".to_owned()),
        Err(TerminalLookError::BadColour)
    );
}
