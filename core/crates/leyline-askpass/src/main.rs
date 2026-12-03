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
//! makes no attempt. The prompt in its arguments is ignored. Core dumps are
//! off, and the buffer is cleared before it exits (best effort).

use std::io::{Read, Write};
use std::os::unix::net::UnixStream;
use std::process::ExitCode;
use std::time::Duration;

use zeroize::Zeroizing;

/// The variable that names the socket (`leyline_helpers::askpass::SOCKET_ENV`).
const SOCKET_ENV: &str = "LEYLINE_ASKPASS_SOCKET";

/// The longest value Leyline seals (`leyline_sealed::MAX_LEN`, 64 KiB), and
/// its line break.
const LIMIT: usize = 64 * 1024 + 1;

/// How long the app may take to answer.
const READ_TIMEOUT: Duration = Duration::from_secs(30);

fn main() -> ExitCode {
    harden();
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
