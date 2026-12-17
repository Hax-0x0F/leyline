//! The askpass helper through the real binary, with the app's side from
//! `leyline_helpers::askpass`: a value goes once, and only for its target.

use std::os::unix::fs::PermissionsExt;
use std::path::{Path, PathBuf};
use std::process::{Command, Output, Stdio};
use std::time::Duration;

use leyline_helpers::askpass::{AskpassHandoff, DEFAULT_WAIT, SOCKET_ENV};
use leyline_sealed::{Delivery, Outcome, PermitIssuer, Sealed, TargetId};

const TARGET: TargetId = TargetId::from_digest([0x41; 32]);
const OTHER: TargetId = TargetId::from_digest([0x42; 32]);

/// A short private parent, as the app's temporary folder.
fn parent() -> PathBuf {
    let dir = std::env::temp_dir().join(format!("lat-{}", std::process::id()));
    std::fs::create_dir_all(&dir).expect("parent");
    std::fs::set_permissions(&dir, std::fs::Permissions::from_mode(0o700)).expect("mode");
    dir
}

fn delivery(issuer: &mut PermitIssuer, target: TargetId, value: &[u8]) -> Delivery {
    Delivery::seal(issuer.issue(target), Sealed::from_vec(value.to_vec()))
}

/// Runs the helper as `ssh` would for the password method, with only the
/// socket in its environment.
fn ask(socket: Option<&Path>) -> Output {
    ask_with(socket, "alice@192.0.2.10's password: ", None)
}

/// Runs the helper with OpenSSH's prompt and, if given, the kind of prompt
/// that OpenSSH names in `SSH_ASKPASS_PROMPT`.
fn ask_with(socket: Option<&Path>, prompt: &str, kind: Option<&str>) -> Output {
    let mut command = Command::new(env!("CARGO_BIN_EXE_leyline-askpass"));
    command.env_clear().arg(prompt).stdin(Stdio::null());
    if let Some(socket) = socket {
        command.env(SOCKET_ENV, socket);
    }
    if let Some(kind) = kind {
        command.env("SSH_ASKPASS_PROMPT", kind);
    }
    command.output().expect("run")
}

#[test]
fn the_value_goes_once() {
    let mut issuer = PermitIssuer::new();
    let handoff = AskpassHandoff::start(
        &parent(),
        TARGET,
        delivery(&mut issuer, TARGET, b"fake-askpass-value"),
        DEFAULT_WAIT,
    )
    .expect("start");
    let socket = handoff.socket_path().to_owned();
    let folder = socket.parent().expect("folder").to_owned();
    let mode = |p: &Path| std::fs::metadata(p).expect("meta").permissions().mode() & 0o777;
    assert_eq!(mode(&folder), 0o700);
    assert_eq!(mode(&socket), 0o600);

    let first = ask(Some(&socket));
    assert!(first.status.success());
    assert_eq!(first.stdout, b"fake-askpass-value\n");
    assert_eq!(first.stderr, b"");
    // A second ask finds no socket and gets nothing.
    let second = ask(Some(&socket));
    assert!(!second.status.success());
    assert_eq!(second.stdout, b"");

    let receipt = handoff.finish();
    assert_eq!(receipt.outcome(), Outcome::Delivered);
    assert!(issuer.settle(receipt).is_ok());
    assert!(!folder.exists(), "the folder is removed");
}

#[test]
fn nothing_goes_when_ssh_never_asks() {
    let mut issuer = PermitIssuer::new();
    let handoff = AskpassHandoff::start(
        &parent(),
        TARGET,
        delivery(&mut issuer, TARGET, b"fake-askpass-value"),
        DEFAULT_WAIT,
    )
    .expect("start");
    let folder = handoff.socket_path().parent().expect("folder").to_owned();
    let receipt = handoff.finish();
    assert_eq!(receipt.outcome(), Outcome::NotSent);
    assert!(!folder.exists());
}

#[test]
fn the_wait_ends() {
    let mut issuer = PermitIssuer::new();
    let handoff = AskpassHandoff::start(
        &parent(),
        TARGET,
        delivery(&mut issuer, TARGET, b"fake-askpass-value"),
        Duration::from_millis(50),
    )
    .expect("start");
    let socket = handoff.socket_path().to_owned();
    std::thread::sleep(Duration::from_millis(400));
    let late = ask(Some(&socket));
    assert_eq!(late.stdout, b"");
    assert_eq!(handoff.finish().outcome(), Outcome::NotSent);
}

#[test]
fn a_value_for_another_target_never_reaches_the_helper() {
    let mut issuer = PermitIssuer::new();
    let handoff = AskpassHandoff::start(
        &parent(),
        TARGET,
        delivery(&mut issuer, OTHER, b"fake-askpass-value"),
        DEFAULT_WAIT,
    )
    .expect("start");
    let out = ask(Some(handoff.socket_path()));
    assert!(!out.status.success());
    assert_eq!(out.stdout, b"");
    assert_eq!(
        handoff.finish().outcome(),
        Outcome::WrongTarget { sink: TARGET }
    );
}

#[test]
fn a_value_that_ssh_would_cut_is_refused() {
    for value in [&b"fake\nsecond-line"[..], b"fake\rvalue", b"fake\0value"] {
        let mut issuer = PermitIssuer::new();
        let handoff = AskpassHandoff::start(
            &parent(),
            TARGET,
            delivery(&mut issuer, TARGET, value),
            DEFAULT_WAIT,
        )
        .expect("start");
        let out = ask(Some(handoff.socket_path()));
        assert!(!out.status.success());
        assert_eq!(out.stdout, b"");
        assert_eq!(
            handoff.finish().outcome(),
            Outcome::Failed(std::io::ErrorKind::InvalidData)
        );
    }
}

#[test]
fn without_a_socket_the_helper_prints_nothing() {
    let out = ask(None);
    assert!(!out.status.success());
    assert_eq!(out.stdout, b"");
    let out = ask(Some(Path::new("/nonexistent/leyline/socket")));
    assert!(!out.status.success());
    assert_eq!(out.stdout, b"");
}

#[test]
fn a_parent_that_cannot_hold_the_socket_cancels_the_delivery() {
    let mut issuer = PermitIssuer::new();
    let missing = parent().join("no-such-folder");
    let error = AskpassHandoff::start(
        &missing,
        TARGET,
        delivery(&mut issuer, TARGET, b"fake-askpass-value"),
        DEFAULT_WAIT,
    )
    .expect_err("no folder");
    assert_eq!(error.receipt.outcome(), Outcome::NotSent);
}

#[test]
fn a_keyboard_interactive_password_prompt_gets_the_value() {
    let mut issuer = PermitIssuer::new();
    let handoff = AskpassHandoff::start(
        &parent(),
        TARGET,
        delivery(&mut issuer, TARGET, b"fake-askpass-value"),
        DEFAULT_WAIT,
    )
    .expect("start");
    let out = ask_with(
        Some(handoff.socket_path()),
        "(alice@192.0.2.10) Password: ",
        None,
    );
    assert!(out.status.success());
    assert_eq!(out.stdout, b"fake-askpass-value\n");
    assert_eq!(handoff.finish().outcome(), Outcome::Delivered);
}

#[test]
fn another_question_leaves_the_value_with_the_app() {
    for (prompt, kind) in [
        ("(alice@192.0.2.10) Verification code: ", None),
        ("(alice@192.0.2.10) New password: ", None),
        ("Allow use of key?", Some("confirm")),
        ("alice@192.0.2.10's password: ", Some("none")),
    ] {
        let mut issuer = PermitIssuer::new();
        let handoff = AskpassHandoff::start(
            &parent(),
            TARGET,
            delivery(&mut issuer, TARGET, b"fake-askpass-value"),
            DEFAULT_WAIT,
        )
        .expect("start");
        let out = ask_with(Some(handoff.socket_path()), prompt, kind);
        assert!(!out.status.success(), "{prompt:?}");
        assert_eq!(out.stdout, b"", "{prompt:?}");
        // The helper never connected: the next ask, for the password,
        // would still find the value.
        assert!(handoff.socket_path().exists(), "{prompt:?}");
        assert_eq!(handoff.finish().outcome(), Outcome::NotSent, "{prompt:?}");
    }
}

// ---------------------------------------------------------------------------
// Git mode (ADR 0033, section 10): a token for one host over HTTPS
// ---------------------------------------------------------------------------

/// Runs the helper as git does with `GIT_ASKPASS`: the prompt as the only
/// argument, the host the token is for and the user name in the
/// environment, and the socket if there is one.
fn ask_git(socket: Option<&Path>, host: &str, prompt: &str) -> Output {
    let mut command = Command::new(env!("CARGO_BIN_EXE_leyline-askpass"));
    command
        .env_clear()
        .env("LEYLINE_ASKPASS_GIT_HOST", host)
        .env("LEYLINE_ASKPASS_GIT_USER", "ann")
        .arg(prompt)
        .stdin(Stdio::null());
    if let Some(socket) = socket {
        command.env(SOCKET_ENV, socket);
    }
    command.output().expect("run")
}

#[test]
fn git_mode_gives_the_token_only_to_the_host_it_is_for() {
    let mut issuer = PermitIssuer::new();
    let handoff = AskpassHandoff::start(
        &parent(),
        TARGET,
        delivery(&mut issuer, TARGET, b"fake-token-value"),
        DEFAULT_WAIT,
    )
    .expect("start");
    let socket = handoff.socket_path().to_owned();

    // A redirect, a look-alike host, a plain HTTP URL and another port get
    // nothing, and the socket stays unused.
    for prompt in [
        "Password for 'https://example.org': ",
        "Password for 'https://example.com.evil.example': ",
        concat!("Password for 'https://example.com", "@", "evil.example': "),
        "Password for 'https://example.com:8443': ",
        "Password for 'http://example.com': ",
    ] {
        let out = ask_git(Some(&socket), "example.com", prompt);
        assert!(!out.status.success(), "{prompt}");
        assert!(out.stdout.is_empty(), "{prompt}");
    }
    // The user name never needs the socket, and another host's prompt for
    // it gets nothing.
    let user = ask_git(None, "example.com", "Username for 'https://example.com': ");
    assert!(user.status.success());
    assert_eq!(user.stdout, b"ann\n");
    let other = ask_git(None, "example.com", "Username for 'https://example.org': ");
    assert!(!other.status.success() && other.stdout.is_empty());

    // The host it is for gets the token, once.
    let out = ask_git(
        Some(&socket),
        "example.com",
        "Password for 'https://example.com': ",
    );
    assert!(out.status.success());
    assert_eq!(out.stdout, b"fake-token-value\n");
    let again = ask_git(
        Some(&socket),
        "example.com",
        "Password for 'https://example.com': ",
    );
    assert!(!again.status.success() && again.stdout.is_empty());
    assert_eq!(handoff.finish().outcome(), Outcome::Delivered);
}

#[test]
fn ssh_mode_gives_nothing_to_a_git_prompt() {
    let mut issuer = PermitIssuer::new();
    let handoff = AskpassHandoff::start(
        &parent(),
        TARGET,
        delivery(&mut issuer, TARGET, b"fake-token-value"),
        DEFAULT_WAIT,
    )
    .expect("start");
    let out = ask_with(
        Some(handoff.socket_path()),
        "Password for 'https://example.com': ",
        None,
    );
    assert!(!out.status.success() && out.stdout.is_empty());
    assert_eq!(handoff.finish().outcome(), Outcome::NotSent);
}
