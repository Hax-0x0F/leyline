//! OpenSSH's askpass helper for Leyline (ADR 0004, prototype 5).
//!
//! The macOS shell starts `ssh` with `SSH_ASKPASS` naming this program,
//! `SSH_ASKPASS_REQUIRE=force`, and `LEYLINE_ASKPASS_SOCKET` naming a
//! private unix socket that the app made for one approved attempt. When
//! `ssh` asks for the password, this program connects once, reads the value
//! and a line break, and writes them to its standard output, which `ssh`
//! reads. The password is never an argument or an environment value of
//! `ssh` or of this program.
//!
//! It prints nothing else, and nothing at all on any failure (no socket, a
//! value that is too long or not ended), so `ssh` gets no password and
//! makes no attempt. It answers only a prompt that asks for a password
//! ([`asks_for_password`]): for any other question, such as a one-time
//! code from a keyboard-interactive server, it does not connect, and the
//! value stays with the app. Core dumps are off, and the buffer is cleared
//! before it exits (best effort).
//!
//! **Git mode** (ADR 0033, section 10): the app starts git over HTTPS with
//! `GIT_ASKPASS` naming this program and [`GIT_HOST_ENV`] naming the one
//! host that the token is for. Git asks `Username for 'https://host': ` and
//! `Password for 'https://host': `. The program answers only when the
//! prompt names exactly that host over HTTPS: the user name comes from
//! [`GIT_USER_ENV`] (not secret), the password from the socket as above. A
//! prompt for any other host, such as the one a redirect leads to, gets
//! nothing and does not touch the socket, so the token never goes to
//! another host.

use std::ffi::OsString;
use std::io::{Read, Write};
use std::os::unix::net::UnixStream;
use std::process::ExitCode;
use std::time::Duration;

use zeroize::Zeroizing;

/// The variable that names the socket (`leyline_helpers::askpass::SOCKET_ENV`).
const SOCKET_ENV: &str = "LEYLINE_ASKPASS_SOCKET";

/// The variable that OpenSSH sets when it asks for a confirmation (`confirm`)
/// or shows a notice (`none`) through askpass, never for a password
/// (`readpass.c`, OpenSSH 10.5p1; the name is in `/usr/bin/ssh`, checked on
/// 2026-12-14).
const PROMPT_KIND_ENV: &str = "SSH_ASKPASS_PROMPT";

/// The variable that makes this program answer git instead of `ssh`: the one
/// host, written as in the remote's URL (`host` or `host:port`), that the
/// token is for. Not secret.
const GIT_HOST_ENV: &str = "LEYLINE_ASKPASS_GIT_HOST";

/// The user name that git sends with the token. Not secret.
const GIT_USER_ENV: &str = "LEYLINE_ASKPASS_GIT_USER";

/// The longest value Leyline seals (`leyline_sealed::MAX_LEN`, 64 KiB), and
/// its line break.
const LIMIT: usize = 64 * 1024 + 1;

/// How long the app may take to answer.
const READ_TIMEOUT: Duration = Duration::from_secs(30);

fn main() -> ExitCode {
    harden();
    let prompt = std::env::args_os().nth(1).unwrap_or_default();
    if let Some(host) = std::env::var_os(GIT_HOST_ENV) {
        return match git_prompt(&prompt, &host) {
            Some(GitPrompt::Username) => answer_user(),
            Some(GitPrompt::Password) => answer_from_socket(),
            None => ExitCode::FAILURE,
        };
    }
    if std::env::var_os(PROMPT_KIND_ENV).is_some() || !asks_for_password(&prompt) {
        return ExitCode::FAILURE;
    }
    answer_from_socket()
}

/// Writes the user name that git sends with the token, if there is one that
/// is plain text on one line.
fn answer_user() -> ExitCode {
    let Some(user) = std::env::var_os(GIT_USER_ENV).and_then(|u| u.into_string().ok()) else {
        return ExitCode::FAILURE;
    };
    if user.is_empty() || user.chars().any(char::is_control) {
        return ExitCode::FAILURE;
    }
    let mut out = std::io::stdout().lock();
    if out
        .write_all(user.as_bytes())
        .and_then(|()| out.write_all(b"\n"))
        .and_then(|()| out.flush())
        .is_err()
    {
        return ExitCode::FAILURE;
    }
    ExitCode::SUCCESS
}

/// Reads the one value from the app's socket and writes it, with its line
/// break, to standard output.
fn answer_from_socket() -> ExitCode {
    let Some(path) = std::env::var_os(SOCKET_ENV) else {
        return ExitCode::FAILURE;
    };
    let Ok(stream) = UnixStream::connect(path) else {
        return ExitCode::FAILURE;
    };
    if stream.set_read_timeout(Some(READ_TIMEOUT)).is_err() {
        return ExitCode::FAILURE;
    }
    // Room for the whole value up front, so the buffer never grows and
    // leaves an uncleared copy behind.
    let mut value = Zeroizing::new(Vec::with_capacity(LIMIT + 1));
    let read = stream
        .take(u64::try_from(LIMIT + 1).unwrap_or(u64::MAX))
        .read_to_end(&mut value);
    if read.is_err() || value.len() > LIMIT || value.last() != Some(&b'\n') {
        return ExitCode::FAILURE;
    }
    let mut out = std::io::stdout().lock();
    if out.write_all(&value).and_then(|()| out.flush()).is_err() {
        return ExitCode::FAILURE;
    }
    ExitCode::SUCCESS
}

/// Whether OpenSSH's prompt asks for the account's password, so the one
/// password may answer it. OpenSSH 10.5p1 asks `user@host's password: ` for
/// the `password` method, and for keyboard-interactive puts `(user@host) `
/// before the server's own prompt, such as PAM's `Password: ` or a one-time
/// code's `Verification code: ` (seen against a PAM server on 2026-12-14).
///
/// Only three forms count, in English, case ignored, with or without a
/// colon: `Password`, `Password for <name>` and `<name>'s password`, where
/// the name is one word, such as `alice@example.com`. Anything more, such as
/// a one-time, new or current password, a code or a token, does not. A
/// server whose prompt is in another language is refused too: the value
/// never answers a question that Leyline cannot read.
fn asks_for_password(prompt: &OsString) -> bool {
    let Some(prompt) = prompt.to_str() else {
        return false;
    };
    let mut text = prompt.trim();
    // OpenSSH's `(user@host) ` before a keyboard-interactive prompt. A user
    // name or host with `(`, `)` or a space never reaches OpenSSH
    // (`SSHCommand` in the macOS shell).
    if let Some(rest) = text.strip_prefix('(') {
        match rest.split_once(") ") {
            Some((_, server)) => text = server.trim(),
            None => return false,
        }
    }
    // A prompt that holds a URL is git's, which only git mode answers.
    if text.contains("://") {
        return false;
    }
    let text = text.to_lowercase();
    let text = text.strip_suffix(':').unwrap_or(&text).trim_end();
    let one_word = |name: &str| !name.is_empty() && !name.contains(char::is_whitespace);
    text == "password"
        || text.strip_prefix("password for ").is_some_and(one_word)
        || text.strip_suffix("'s password").is_some_and(one_word)
}

/// What git asks for.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum GitPrompt {
    Username,
    Password,
}

/// Reads git's prompt (`Username for 'https://host': `,
/// `Password for 'https://user@host': `, from `credential.c`: the kind, then
/// the URL in single quotes) and says what it asks for, only if it names
/// exactly `host` over HTTPS. The host is compared without case, with its
/// port if the URL has one. A user name in the prompt's URL, and a path,
/// do not matter. Anything else, such as another host after a redirect, a
/// plain `http://` URL or a different question, is `None`.
fn git_prompt(prompt: &OsString, host: &std::ffi::OsStr) -> Option<GitPrompt> {
    let (prompt, host) = (prompt.to_str()?, host.to_str()?);
    if host.is_empty() || host.contains(['@', '/', '\'']) || host.contains(char::is_whitespace) {
        return None;
    }
    let text = prompt.trim_end().strip_suffix(':')?;
    let (kind, rest) = match text.split_once(" for ") {
        Some(("Username", rest)) => (GitPrompt::Username, rest),
        Some(("Password", rest)) => (GitPrompt::Password, rest),
        _ => return None,
    };
    let url = rest.strip_prefix('\'')?.strip_suffix('\'')?;
    let after = url.strip_prefix("https://")?;
    let authority = after.split('/').next()?;
    let named = authority.rsplit_once('@').map_or(authority, |(_, h)| h);
    named.eq_ignore_ascii_case(host).then_some(kind)
}

/// No core dump can hold the value.
fn harden() {
    use rustix::process::{Resource, Rlimit, setrlimit};
    let _ = setrlimit(
        Resource::Core,
        Rlimit {
            current: Some(0),
            maximum: Some(0),
        },
    );
}

#[cfg(test)]
mod tests {
    use super::{GitPrompt, asks_for_password, git_prompt};

    fn asks(prompt: &str) -> bool {
        asks_for_password(&prompt.into())
    }

    #[test]
    fn password_prompts_are_answered() {
        // OpenSSH's own, for the password method.
        assert!(asks("alice@192.0.2.10's password: "));
        assert!(asks("code-server@token.example.com's password: "));
        // Keyboard-interactive: PAM's prompt after OpenSSH's prefix.
        assert!(asks("(alice@192.0.2.10) Password: "));
        assert!(asks("(alice@192.0.2.10) password:"));
        assert!(asks("(alice@192.0.2.10) Password for alice@EXAMPLE.COM: "));
        assert!(asks("Password:"));
    }

    #[test]
    fn other_questions_are_not() {
        for prompt in [
            "(alice@192.0.2.10) Verification code: ",
            "(alice@192.0.2.10) One-time password (OATH) for `alice': ",
            "(alice@192.0.2.10) Enter one-time password: ",
            "(alice@192.0.2.10) Current password: ",
            "(alice@192.0.2.10) New password: ",
            "(alice@192.0.2.10) Retype new password: ",
            "(alice@192.0.2.10) Password and token: ",
            "(alice@192.0.2.10) PASSCODE: ",
            "(alice@192.0.2.10) Hasło: ",
            "(alice@192.0.2.10) ",
            "(alice@192.0.2.10 Password: ",
            "Enter passphrase for key '/tmp/k': ",
            "Are you sure you want to continue connecting (yes/no/[fingerprint])? ",
            "",
        ] {
            assert!(!asks(prompt), "{prompt:?}");
        }
    }

    fn git(prompt: &str, host: &str) -> Option<GitPrompt> {
        git_prompt(&prompt.into(), std::ffi::OsStr::new(host))
    }

    #[test]
    fn git_prompts_for_the_bound_host_are_answered() {
        assert_eq!(
            git("Username for 'https://example.com': ", "example.com"),
            Some(GitPrompt::Username)
        );
        assert_eq!(
            git("Password for 'https://example.com': ", "example.com"),
            Some(GitPrompt::Password)
        );
        // A user name in the URL, a path, and the case of the host.
        assert_eq!(
            git(
                "Password for 'https://ann@Example.COM/team/repo.git': ",
                "example.com"
            ),
            Some(GitPrompt::Password)
        );
        assert_eq!(
            git(
                "Password for 'https://example.com:8443': ",
                "example.com:8443"
            ),
            Some(GitPrompt::Password)
        );
    }

    #[test]
    fn git_prompts_for_any_other_host_or_question_are_not() {
        for (prompt, host) in [
            ("Password for 'https://example.org': ", "example.com"),
            (
                "Password for 'https://example.com.evil.example': ",
                "example.com",
            ),
            (
                "Password for 'https://evil.example/example.com': ",
                "example.com",
            ),
            (
                concat!("Password for 'https://example.com", "@", "evil.example': "),
                "example.com",
            ),
            ("Password for 'https://example.com:8443': ", "example.com"),
            ("Password for 'https://example.com': ", "example.com:8443"),
            ("Password for 'http://example.com': ", "example.com"),
            ("Password for 'ssh://example.com': ", "example.com"),
            ("Passphrase for 'https://example.com': ", "example.com"),
            ("Password for https://example.com: ", "example.com"),
            (
                "Verification code for 'https://example.com': ",
                "example.com",
            ),
            ("Password for 'https://example.com': ", ""),
            ("Password for 'https://example.com': ", "example.com/x"),
            ("alice@example.com's password: ", "example.com"),
            ("", "example.com"),
        ] {
            assert_eq!(git(prompt, host), None, "{prompt:?} for {host:?}");
        }
    }

    #[test]
    fn ssh_mode_never_answers_a_git_prompt() {
        assert!(!asks("Password for 'https://example.com': "));
        assert!(!asks("Password for 'https://ann@example.com': "));
    }

    #[test]
    fn a_prompt_that_is_not_text_is_not() {
        use std::os::unix::ffi::OsStringExt;
        assert!(!asks_for_password(&std::ffi::OsString::from_vec(
            b"Password\xff:".to_vec()
        )));
    }
}
