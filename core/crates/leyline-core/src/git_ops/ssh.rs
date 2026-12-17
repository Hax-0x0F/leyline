//! SSH for pulls and pushes (ADR 0025, section 3).
//!
//! The person's chosen `ssh` offers one key, named by its public key file,
//! and checks the remote's host key against a known hosts file that
//! Leyline keeps in local state. An unknown or changed host key stops the
//! call; a second `ssh` run with an empty, temporary known hosts file then
//! records the key the host shows, without logging in, so the shell can
//! show its fingerprint and ask the person.

use std::ffi::OsString;
use std::fs;
use std::io::{Read, Write};
use std::os::unix::fs::OpenOptionsExt;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};

use sha2::{Digest, Sha256};

use super::parse::RemoteUrl;
use super::runner;
use super::{GitError, GitSettings, HostKeyQuestion};

/// The largest public key file or known hosts file read, in bytes.
const MAX_KEY_FILE: u64 = 16 * 1024;
const MAX_KNOWN_HOSTS: u64 = 1024 * 1024;

/// Key types of a public key file.
const KEY_TYPES: &[&str] = &[
    "ssh-ed25519",
    "ssh-rsa",
    "ecdsa-sha2-nistp256",
    "ecdsa-sha2-nistp384",
    "ecdsa-sha2-nistp521",
    // Security keys. `\u{40}` is `@`: the repository check would read the
    // name as an e-mail address.
    "sk-ssh-ed25519\u{40}openssh.com",
    "sk-ecdsa-sha2-nistp256\u{40}openssh.com",
];

/// The fingerprint (`SHA256:…`) of the public key in `path`, which must be
/// an OpenSSH public key file: one line `<type> <base64> [comment]`. A
/// file that is anything else is refused, and nothing of it is returned.
pub(crate) fn public_key_fingerprint(path: &Path) -> Result<String, GitError> {
    let (_, decoded) = public_key(path)?;
    Ok(fingerprint(&decoded))
}

/// Whether the key in the public key file at `path` is a security key
/// (`sk-…`), which asks for a touch when it signs, unless it was made
/// without that. A fetch by itself never uses one (ADR 0029, section 2).
/// A file that is not a public key counts as one, so nothing waits.
pub(crate) fn needs_touch(path: &Path) -> bool {
    public_key(path)
        .ok()
        .is_none_or(|(kind, _)| kind.starts_with("sk-"))
}

/// The type and the key of an OpenSSH public key file.
fn public_key(path: &Path) -> Result<(String, Vec<u8>), GitError> {
    let refused = || GitError::NotAPublicKey {
        path: path.display().to_string(),
    };
    // Only a `.pub` file is opened, so a private key chosen by mistake is
    // never read.
    if !path.is_absolute()
        || !path
            .extension()
            .is_some_and(|e| e.eq_ignore_ascii_case("pub"))
    {
        return Err(refused());
    }
    let file = fs::OpenOptions::new()
        .read(true)
        .custom_flags(rustix::fs::OFlags::NOFOLLOW.bits().cast_signed())
        .open(path)
        .map_err(|_| refused())?;
    if !file.metadata().map_err(|_| refused())?.is_file() {
        return Err(refused());
    }
    let mut bytes = Vec::new();
    file.take(MAX_KEY_FILE)
        .read_to_end(&mut bytes)
        .map_err(|_| refused())?;
    let text = std::str::from_utf8(&bytes).map_err(|_| refused())?;
    let line = text.lines().next().ok_or_else(refused)?;
    let mut parts = line.split_whitespace();
    let (Some(kind), Some(blob)) = (parts.next(), parts.next()) else {
        return Err(refused());
    };
    if !KEY_TYPES.contains(&kind) {
        return Err(refused());
    }
    let decoded = base64_decode(blob).ok_or_else(refused)?;
    Ok((kind.to_owned(), decoded))
}

/// `SHA256:` and the unpadded base64 of the key blob's SHA-256, as
/// `ssh-keygen -l` shows it.
pub(crate) fn fingerprint(blob: &[u8]) -> String {
    let digest = Sha256::digest(blob);
    format!("SHA256:{}", base64_encode(&digest).trim_end_matches('='))
}

const ALPHABET: &[u8; 64] = b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";

pub(crate) fn base64_encode(bytes: &[u8]) -> String {
    let mut out = String::new();
    for chunk in bytes.chunks(3) {
        let b = [
            chunk[0],
            chunk.get(1).copied().unwrap_or(0),
            chunk.get(2).copied().unwrap_or(0),
        ];
        let n = (u32::from(b[0]) << 16) | (u32::from(b[1]) << 8) | u32::from(b[2]);
        for i in 0..4 {
            if i <= chunk.len() {
                out.push(char::from(ALPHABET[((n >> (18 - 6 * i)) & 63) as usize]));
            } else {
                out.push('=');
            }
        }
    }
    out
}

pub(crate) fn base64_decode(text: &str) -> Option<Vec<u8>> {
    let text = text.trim_end_matches('=');
    let mut out = Vec::with_capacity(text.len() * 3 / 4);
    let mut buffer = 0u32;
    let mut bits = 0;
    for c in text.bytes() {
        let value = ALPHABET.iter().position(|a| *a == c)?;
        buffer = (buffer << 6) | u32::try_from(value).ok()?;
        bits += 6;
        if bits >= 8 {
            bits -= 8;
            out.push(u8::try_from((buffer >> bits) & 0xff).ok()?);
        }
    }
    (!out.is_empty()).then_some(out)
}

/// A path as one word of an `ssh -o` option: in double quotes, with `%`
/// doubled, since ssh expands `%` tokens in these options.
fn ssh_path(path: &Path) -> Result<String, GitError> {
    let text = path.to_str().ok_or(GitError::BadSetting)?;
    if !text.starts_with('/') || text.chars().any(|c| c.is_control() || c == '"') {
        return Err(GitError::BadSetting);
    }
    Ok(format!("\"{}\"", text.replace('%', "%%")))
}

/// One word for `sh`, which git runs `GIT_SSH_COMMAND` with.
fn shell_word(word: &str) -> String {
    format!("'{}'", word.replace('\'', "'\\''"))
}

/// The options of every `ssh` that git starts.
fn options(key: &Path, known_hosts: &Path) -> Result<Vec<String>, GitError> {
    Ok(vec![
        "IdentitiesOnly=yes".to_owned(),
        format!("IdentityFile {}", ssh_path(key)?),
        "BatchMode=yes".to_owned(),
        "StrictHostKeyChecking=yes".to_owned(),
        format!("UserKnownHostsFile {}", ssh_path(known_hosts)?),
        "GlobalKnownHostsFile /dev/null".to_owned(),
        "KnownHostsCommand none".to_owned(),
        "CheckHostIP=no".to_owned(),
        "UpdateHostKeys=no".to_owned(),
        "ForwardAgent=no".to_owned(),
        "ForwardX11=no".to_owned(),
        "ClearAllForwardings=yes".to_owned(),
        "PermitLocalCommand=no".to_owned(),
        // A connection master from the person's `~/.ssh/config`
        // (`ControlMaster`, `ControlPersist`) would leave its own session
        // and outlive a cancel; none is made or used.
        "ControlMaster=no".to_owned(),
        "ControlPath=none".to_owned(),
        "ConnectTimeout=30".to_owned(),
        "ServerAliveInterval=15".to_owned(),
        "ServerAliveCountMax=4".to_owned(),
    ])
}

/// `GIT_SSH_COMMAND` for a call that reaches a remote with `key`.
pub(crate) fn command(settings: &GitSettings, key: &Path) -> Result<String, GitError> {
    let program = settings.ssh.to_str().ok_or(GitError::BadSetting)?;
    if !settings.ssh.is_absolute() {
        return Err(GitError::BadSetting);
    }
    let mut words = vec![shell_word(program)];
    for option in options(key, &settings.known_hosts)? {
        words.push("-o".to_owned());
        words.push(shell_word(&option));
    }
    Ok(words.join(" "))
}

/// Whether git's error output says that `ssh` refused the host key.
pub(crate) fn host_key_refused(stderr: &str) -> bool {
    stderr.contains("Host key verification failed")
}

static PROBES: AtomicU64 = AtomicU64::new(0);

/// Asks the host of `url` for its key, without logging in, and compares it
/// with Leyline's known hosts file. `None` if the host showed no key.
pub(crate) fn probe(
    settings: &GitSettings,
    url: &RemoteUrl,
    stop: &runner::Stop,
) -> Result<HostKeyQuestion, GitError> {
    let RemoteUrl::Ssh {
        user, host, port, ..
    } = url
    else {
        return Err(GitError::NotSsh);
    };
    let folder = settings
        .known_hosts
        .parent()
        .ok_or(GitError::BadSetting)?
        .to_owned();
    fs::create_dir_all(&folder).map_err(|e| GitError::Program {
        message: e.to_string(),
    })?;
    let temporary = folder.join(format!(
        ".probe-{}-{}",
        std::process::id(),
        PROBES.fetch_add(1, Ordering::Relaxed)
    ));
    let _ = fs::remove_file(&temporary);
    fs::OpenOptions::new()
        .write(true)
        .create_new(true)
        .mode(0o600)
        .open(&temporary)
        .map_err(|e| GitError::Program {
            message: e.to_string(),
        })?;
    let result = run_probe(settings, user.as_deref(), host, *port, &temporary, stop);
    let lines = read_limited(&temporary, MAX_KNOWN_HOSTS);
    let _ = fs::remove_file(&temporary);
    result?;
    let line = lines
        .as_deref()
        .and_then(|text| text.lines().find(|l| parse_line(l).is_some()))
        .ok_or(GitError::HostKeyUnreadable)?
        .to_owned();
    let (hosts, kind, blob) = parse_line(&line).ok_or(GitError::HostKeyUnreadable)?;
    let known = read_limited(&settings.known_hosts, MAX_KNOWN_HOSTS).unwrap_or_default();
    let previous: Vec<String> = known
        .lines()
        .filter_map(parse_line)
        .filter(|(names, _, _)| names.split(',').any(|n| hosts.split(',').any(|h| h == n)))
        .map(|(_, _, b)| fingerprint(&b))
        .collect();
    Ok(HostKeyQuestion {
        host: host.clone(),
        port: port.unwrap_or(22),
        key_type: kind,
        fingerprint: fingerprint(&blob),
        previous,
        line,
    })
}

fn run_probe(
    settings: &GitSettings,
    user: Option<&str>,
    host: &str,
    port: Option<u16>,
    temporary: &Path,
    stop: &runner::Stop,
) -> Result<(), GitError> {
    let mut args: Vec<OsString> = Vec::new();
    for option in [
        "BatchMode=yes".to_owned(),
        "StrictHostKeyChecking=accept-new".to_owned(),
        format!("UserKnownHostsFile {}", ssh_path(temporary)?),
        "GlobalKnownHostsFile /dev/null".to_owned(),
        "KnownHostsCommand none".to_owned(),
        "HashKnownHosts=no".to_owned(),
        "CheckHostIP=no".to_owned(),
        "UpdateHostKeys=no".to_owned(),
        // No way to log in: the key is recorded before authentication,
        // which then fails.
        "IdentityAgent=none".to_owned(),
        "PubkeyAuthentication=no".to_owned(),
        "PasswordAuthentication=no".to_owned(),
        "KbdInteractiveAuthentication=no".to_owned(),
        "HostbasedAuthentication=no".to_owned(),
        "GSSAPIAuthentication=no".to_owned(),
        "NumberOfPasswordPrompts=0".to_owned(),
        "ForwardAgent=no".to_owned(),
        "ClearAllForwardings=yes".to_owned(),
        "PermitLocalCommand=no".to_owned(),
        // A connection master from the person's `~/.ssh/config`
        // (`ControlMaster`, `ControlPersist`) would leave its own session
        // and outlive a cancel; none is made or used.
        "ControlMaster=no".to_owned(),
        "ControlPath=none".to_owned(),
        "ConnectTimeout=30".to_owned(),
    ] {
        args.push("-o".into());
        args.push(option.into());
    }
    if let Some(port) = port {
        args.push("-p".into());
        args.push(port.to_string().into());
    }
    if let Some(user) = user {
        args.push("-l".into());
        args.push(user.into());
    }
    args.push("--".into());
    args.push(host.into());
    args.push("true".into());
    // The exit code is not looked at: logging in must fail.
    runner::spawn(&settings.ssh, &args, None, &[], None, 64 * 1024, stop).map(|_| ())
}

/// A known hosts line: its host names, key type and key blob. Hashed names
/// and markers such as `@revoked` are not read.
fn parse_line(line: &str) -> Option<(String, String, Vec<u8>)> {
    let line = line.trim();
    if line.is_empty() || line.starts_with('#') || line.starts_with('@') || line.starts_with('|') {
        return None;
    }
    let mut parts = line.split_whitespace();
    let hosts = parts.next()?;
    let kind = parts.next()?;
    let blob = base64_decode(parts.next()?)?;
    Some((hosts.to_owned(), kind.to_owned(), blob))
}

fn read_limited(path: &Path, limit: u64) -> Option<String> {
    let mut text = String::new();
    fs::File::open(path)
        .ok()?
        .take(limit)
        .read_to_string(&mut text)
        .ok()?;
    Some(text)
}

/// Keeps the key that a person confirmed for a host that Leyline did not
/// know: Leyline's known hosts file gets the line the host showed. A
/// changed key is never replaced, whatever the shell asked
/// ([`GitError::HostKeyChanged`]), and the file is read again here, so a
/// question asked before another key was kept cannot replace that key.
/// The file is written to a temporary file, readable only by this user,
/// and renamed over the old one.
pub(crate) fn confirm(settings: &GitSettings, question: &HostKeyQuestion) -> Result<(), GitError> {
    let (hosts, _, blob) = parse_line(&question.line).ok_or(GitError::HostKeyUnreadable)?;
    let names: Vec<&str> = hosts.split(',').collect();
    let known = read_limited(&settings.known_hosts, MAX_KNOWN_HOSTS).unwrap_or_default();
    let mut same = false;
    for (h, _, b) in known.lines().filter_map(parse_line) {
        if h.split(',').any(|n| names.contains(&n)) {
            if b != blob {
                return Err(GitError::HostKeyChanged {
                    host: question.host.clone(),
                });
            }
            same = true;
        }
    }
    if question.changed() {
        return Err(GitError::HostKeyChanged {
            host: question.host.clone(),
        });
    }
    if same {
        return Ok(());
    }
    let mut kept: Vec<&str> = known
        .lines()
        .filter(|line| {
            parse_line(line).is_none_or(|(h, _, _)| !h.split(',').any(|n| names.contains(&n)))
        })
        .collect();
    kept.push(question.line.trim());
    let mut text = kept.join("\n");
    text.push('\n');
    let target: PathBuf = settings.known_hosts.clone();
    let folder = target.parent().ok_or(GitError::BadSetting)?;
    fs::create_dir_all(folder).map_err(|e| GitError::Program {
        message: e.to_string(),
    })?;
    let temporary = folder.join(format!(
        ".known-hosts-{}-{}",
        std::process::id(),
        PROBES.fetch_add(1, Ordering::Relaxed)
    ));
    let written = (|| {
        let mut file = fs::OpenOptions::new()
            .write(true)
            .create_new(true)
            .mode(0o600)
            .open(&temporary)?;
        file.write_all(text.as_bytes())?;
        file.sync_all()?;
        fs::rename(&temporary, &target)
    })();
    if written.is_err() {
        let _ = fs::remove_file(&temporary);
    }
    written.map_err(|e| GitError::Program {
        message: e.to_string(),
    })
}
