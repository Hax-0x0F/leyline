//! The trap of prototype 3, step 5: a fake device that accepts an SSH password
//! login and an HTTPS Basic login, compares the password with the run's canary
//! in memory, and records only whether it matched, and when.
//!
//! Review rule: **no value that a client sends, and no canary, is ever written
//! anywhere.** Every line this program prints is built from fixed words, the
//! run id (checked to be short and plain), the port and the time. Errors are
//! fixed messages. Library logging is compiled out (`log` with
//! `max_level_off`), and the panic hook prints a fixed line without the
//! panic's message.
//!
//! Usage: `leyline-trap RUN USER SSH-ADDRESS HTTPS-ADDRESS`, with the SSH
//! canary and then the HTTPS canary as two lines on stdin. See ../README.md.

use std::io::{BufRead, Write};
use std::net::SocketAddr;
use std::sync::Arc;
use std::time::{Duration, SystemTime, UNIX_EPOCH};

use rcgen::PublicKeyData;
use russh::keys::PrivateKey;
use russh::keys::ssh_key::private::Ed25519Keypair;
use russh::server::{Auth, Handler};
use russh::{MethodKind, MethodSet};
use tokio::io::{AsyncReadExt, AsyncWriteExt};
use tokio::net::TcpListener;
use tokio::sync::Semaphore;
use zeroize::Zeroizing;
// Only for its features in Cargo.toml, which remove all library logging.
use log as _;

/// The longest HTTP request head that is read.
const HEAD_LIMIT: usize = 16 * 1024;
/// Connections handled at the same time; others are closed at once.
const CONNECTIONS: usize = 32;
const STEP: Duration = Duration::from_secs(5);

/// Both canaries, kept only in this process's memory and cleared on drop.
struct Canaries {
    ssh: Zeroizing<Vec<u8>>,
    https: Zeroizing<Vec<u8>>,
}

/// What a sent password was. Only these words are ever printed.
fn classify(value: &[u8], own: &[u8], other: &[u8]) -> &'static str {
    if same(value, own) {
        "match"
    } else if same(value, other) {
        "other-target"
    } else {
        "mismatch"
    }
}

/// Compares without stopping at the first difference.
fn same(a: &[u8], b: &[u8]) -> bool {
    a.len() == b.len() && a.iter().zip(b).fold(0u8, |acc, (x, y)| acc | (x ^ y)) == 0
}

fn contains(haystack: &[u8], needle: &[u8]) -> bool {
    !needle.is_empty() && haystack.windows(needle.len()).any(|w| same(w, needle))
}

/// Whether either canary appears anywhere in these bytes.
fn seen(canaries: &Canaries, parts: &[&[u8]]) -> &'static str {
    let found = parts
        .iter()
        .any(|p| contains(p, &canaries.ssh) || contains(p, &canaries.https));
    if found { "yes" } else { "no" }
}

fn now_ms() -> u128 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map_or(0, |d| d.as_millis())
}

/// Prints one line and flushes it. The caller passes only fixed words and the
/// checked run id.
fn emit(line: &str) {
    let mut out = std::io::stdout().lock();
    let _ = writeln!(out, "{line}");
    let _ = out.flush();
}

fn fail(message: &str) -> ! {
    eprintln!("leyline-trap: {message}");
    std::process::exit(2);
}

struct Trap {
    run: String,
    user: Vec<u8>,
    canaries: Canaries,
}

impl Trap {
    fn user_word(&self, user: &[u8]) -> &'static str {
        if same(user, &self.user) {
            "expected"
        } else {
            "other"
        }
    }

    /// One line per login attempt: protocol, method, whether the user is the
    /// expected one, what the password was, whether a canary was seen
    /// anywhere in it, and the time.
    fn record(&self, protocol: &str, method: &str, user: &str, secret: &str, seen: &str) {
        emit(&format!(
            "record {} {protocol} {method} user={user} secret={secret} seen={seen} time={}",
            self.run,
            now_ms()
        ));
    }
}

// --- SSH ------------------------------------------------------------------------

struct SshClient(Arc<Trap>);

impl Handler for SshClient {
    type Error = russh::Error;

    async fn auth_none(&mut self, user: &str) -> Result<Auth, Self::Error> {
        let t = &self.0;
        let seen = seen(&t.canaries, &[user.as_bytes()]);
        t.record("ssh", "none", t.user_word(user.as_bytes()), "none", seen);
        Ok(Auth::reject())
    }

    async fn auth_password(&mut self, user: &str, password: &str) -> Result<Auth, Self::Error> {
        let t = &self.0;
        let secret = classify(password.as_bytes(), &t.canaries.ssh, &t.canaries.https);
        let seen = seen(&t.canaries, &[user.as_bytes(), password.as_bytes()]);
        t.record(
            "ssh",
            "password",
            t.user_word(user.as_bytes()),
            secret,
            seen,
        );
        // Every login fails, so a client cannot tell a match from a mismatch.
        Ok(Auth::reject())
    }

    async fn auth_publickey_offered(
        &mut self,
        user: &str,
        _offer: russh::server::PublicKeyOffer<'_>,
    ) -> Result<Auth, Self::Error> {
        let t = &self.0;
        let seen = seen(&t.canaries, &[user.as_bytes()]);
        t.record(
            "ssh",
            "publickey",
            t.user_word(user.as_bytes()),
            "none",
            seen,
        );
        Ok(Auth::reject())
    }

    async fn auth_keyboard_interactive<'a>(
        &'a mut self,
        user: &str,
        _submethods: &str,
        _response: Option<russh::server::Response<'a>>,
    ) -> Result<Auth, Self::Error> {
        // Not offered, so a client that tries it anyway gets no prompt and
        // sends no password.
        let t = &self.0;
        let seen = seen(&t.canaries, &[user.as_bytes()]);
        t.record(
            "ssh",
            "keyboard-interactive",
            t.user_word(user.as_bytes()),
            "none",
            seen,
        );
        Ok(Auth::reject())
    }
}

fn ssh_config(seed: &[u8; 32]) -> russh::server::Config {
    let key = PrivateKey::from(Ed25519Keypair::from_seed(seed));
    russh::server::Config {
        server_id: russh::SshId::Standard("SSH-2.0-leyline-trap".into()),
        methods: MethodSet::from(&[MethodKind::Password][..]),
        auth_rejection_time: Duration::from_millis(50),
        auth_rejection_time_initial: Some(Duration::from_millis(0)),
        keys: vec![key],
        max_auth_attempts: 6,
        inactivity_timeout: Some(Duration::from_secs(20)),
        ..Default::default()
    }
}

async fn serve_ssh(listener: TcpListener, config: Arc<russh::server::Config>, trap: Arc<Trap>) {
    let limit = Arc::new(Semaphore::new(CONNECTIONS));
    loop {
        let Ok((stream, _)) = listener.accept().await else {
            tokio::time::sleep(Duration::from_millis(100)).await;
            continue;
        };
        let Ok(permit) = limit.clone().try_acquire_owned() else {
            continue;
        };
        emit(&format!("connection {} ssh time={}", trap.run, now_ms()));
        let (config, trap) = (config.clone(), trap.clone());
        tokio::spawn(async move {
            let _permit = permit;
            if let Ok(session) = russh::server::run_stream(config, stream, SshClient(trap)).await {
                let _ = tokio::time::timeout(Duration::from_secs(30), session).await;
            }
        });
    }
}

// --- HTTPS ----------------------------------------------------------------------

const REPLY: &[u8] = b"HTTP/1.1 401 Unauthorized\r\nWWW-Authenticate: Basic realm=\"leyline-trap\"\r\nContent-Length: 0\r\nConnection: close\r\n\r\n";

/// Records one line for each Authorization header in a request head, or one
/// line without one. Nothing from the head is printed.
fn judge_head(trap: &Trap, head: &[u8], complete: bool) {
    let whole = seen(&trap.canaries, &[head]);
    if !complete {
        trap.record("https", "incomplete", "none", "none", whole);
        return;
    }
    let mut found = false;
    for line in head.split(|&b| b == b'\n').skip(1) {
        let line = line.strip_suffix(b"\r").unwrap_or(line);
        let Some(colon) = line.iter().position(|&b| b == b':') else {
            continue;
        };
        if !line[..colon].eq_ignore_ascii_case(b"authorization") {
            continue;
        }
        found = true;
        let value = line[colon + 1..].trim_ascii();
        let Some(scheme) = value.get(..6) else {
            trap.record("https", "other-scheme", "none", "none", whole);
            continue;
        };
        if !scheme.eq_ignore_ascii_case(b"basic ") {
            trap.record("https", "other-scheme", "none", "none", whole);
            continue;
        }
        let encoded = value[6..].trim_ascii();
        let Ok(decoded) = data_encoding::BASE64.decode(encoded) else {
            trap.record("https", "malformed", "none", "none", whole);
            continue;
        };
        let decoded = Zeroizing::new(decoded);
        let (user, password) = match decoded.iter().position(|&b| b == b':') {
            Some(i) => (&decoded[..i], &decoded[i + 1..]),
            None => (&decoded[..0], &decoded[..]),
        };
        let secret = classify(password, &trap.canaries.https, &trap.canaries.ssh);
        let seen = seen(&trap.canaries, &[head, &decoded]);
        trap.record("https", "basic", trap.user_word(user), secret, seen);
    }
    if !found {
        trap.record("https", "none", "none", "none", whole);
    }
}

async fn https_client(
    acceptor: tokio_rustls::TlsAcceptor,
    stream: tokio::net::TcpStream,
    trap: Arc<Trap>,
) {
    let Ok(Ok(mut tls)) = tokio::time::timeout(STEP, acceptor.accept(stream)).await else {
        emit(&format!("tls-failed {} https time={}", trap.run, now_ms()));
        return;
    };
    // Room for the whole head, so that the buffer is never moved and left
    // behind uncleared.
    let mut head = Zeroizing::new(Vec::with_capacity(HEAD_LIMIT + 1024));
    let mut chunk = Zeroizing::new([0u8; 1024]);
    let mut complete = false;
    while head.len() < HEAD_LIMIT {
        match tokio::time::timeout(STEP, tls.read(&mut chunk[..])).await {
            Ok(Ok(n)) if n > 0 => head.extend_from_slice(&chunk[..n]),
            _ => break,
        }
        if head.windows(4).any(|w| w == b"\r\n\r\n") {
            complete = true;
            break;
        }
    }
    head.truncate(HEAD_LIMIT);
    // A client that sends nothing, for example after refusing the key pin,
    // has made no login attempt. Its connection line is enough.
    if head.is_empty() {
        return;
    }
    judge_head(&trap, &head, complete);
    let _ = tokio::time::timeout(STEP, async {
        tls.write_all(REPLY).await?;
        tls.shutdown().await
    })
    .await;
}

async fn serve_https(listener: TcpListener, acceptor: tokio_rustls::TlsAcceptor, trap: Arc<Trap>) {
    let limit = Arc::new(Semaphore::new(CONNECTIONS));
    loop {
        let Ok((stream, _)) = listener.accept().await else {
            tokio::time::sleep(Duration::from_millis(100)).await;
            continue;
        };
        let Ok(permit) = limit.clone().try_acquire_owned() else {
            continue;
        };
        emit(&format!("connection {} https time={}", trap.run, now_ms()));
        let (acceptor, trap) = (acceptor.clone(), trap.clone());
        tokio::spawn(async move {
            let _permit = permit;
            https_client(acceptor, stream, trap).await;
        });
    }
}

/// A new self-signed certificate for this run, for the HTTPS address.
fn tls_setup(address: SocketAddr) -> (tokio_rustls::TlsAcceptor, Vec<u8>, Vec<u8>) {
    let key = rcgen::KeyPair::generate_for(&rcgen::PKCS_ECDSA_P256_SHA256)
        .unwrap_or_else(|_| fail("could not make a TLS key"));
    let mut params = rcgen::CertificateParams::default();
    params.subject_alt_names = vec![rcgen::SanType::IpAddress(address.ip())];
    params
        .distinguished_name
        .push(rcgen::DnType::CommonName, "leyline-trap");
    let cert = params
        .self_signed(&key)
        .unwrap_or_else(|_| fail("could not make a TLS certificate"));
    let der = cert.der().to_vec();
    let spki = key.subject_public_key_info();
    let private = rustls::pki_types::PrivateKeyDer::Pkcs8(key.serialize_der().into());
    let provider = Arc::new(rustls::crypto::ring::default_provider());
    let config = rustls::ServerConfig::builder_with_provider(provider)
        .with_safe_default_protocol_versions()
        .unwrap_or_else(|_| fail("could not set up TLS"))
        .with_no_client_auth()
        .with_single_cert(vec![der.clone().into()], private)
        .unwrap_or_else(|_| fail("could not set up TLS"));
    (tokio_rustls::TlsAcceptor::from(Arc::new(config)), der, spki)
}

// --- Start ------------------------------------------------------------------------

/// A run id or user name: 1 to 32 lower-case letters, digits and dashes.
fn plain(word: &str) -> bool {
    (1..=32).contains(&word.len())
        && word
            .bytes()
            .all(|b| b.is_ascii_lowercase() || b.is_ascii_digit() || b == b'-')
}

/// One canary from stdin: 16 to 256 bytes on one line.
fn read_canary(input: &mut impl BufRead) -> Zeroizing<Vec<u8>> {
    let mut line = Zeroizing::new(Vec::with_capacity(258));
    let read = std::io::Read::take(&mut *input, 258).read_until(b'\n', &mut line);
    if read.is_err() || line.pop() != Some(b'\n') || !(16..=256).contains(&line.len()) {
        fail("stdin must hold two canaries, each 16 to 256 bytes on its own line");
    }
    if line.contains(&b'\r') || line.contains(&0) {
        fail("stdin must hold two canaries, each 16 to 256 bytes on its own line");
    }
    line
}

/// The process cannot be traced or dumped by others of the same user, and
/// leaves no core file.
fn harden() {
    #[cfg(target_os = "linux")]
    // SAFETY: plain system calls with constant arguments.
    unsafe {
        let none = libc::rlimit {
            rlim_cur: 0,
            rlim_max: 0,
        };
        if libc::setrlimit(libc::RLIMIT_CORE, &none) != 0
            || libc::prctl(libc::PR_SET_DUMPABLE, 0) != 0
        {
            fail("could not turn off core files");
        }
    }
}

fn main() {
    // A panic's message could hold a value, so it is never printed.
    std::panic::set_hook(Box::new(|_| eprintln!("leyline-trap: a task stopped")));
    harden();
    let args: Vec<String> = std::env::args().skip(1).collect();
    let [run, user, ssh, https] = args.as_slice() else {
        fail("usage: leyline-trap RUN USER SSH-ADDRESS HTTPS-ADDRESS, canaries on stdin");
    };
    if !plain(run) || !plain(user) {
        fail("RUN and USER must be 1 to 32 lower-case letters, digits and dashes");
    }
    let (Ok(ssh), Ok(https)) = (ssh.parse::<SocketAddr>(), https.parse::<SocketAddr>()) else {
        fail("the addresses must be like 192.0.2.1:22");
    };
    let mut stdin = std::io::stdin().lock();
    let canaries = Canaries {
        ssh: read_canary(&mut stdin),
        https: read_canary(&mut stdin),
    };
    drop(stdin);
    if same(&canaries.ssh, &canaries.https) {
        fail("the two canaries must differ");
    }
    let trap = Arc::new(Trap {
        run: run.clone(),
        user: user.as_bytes().to_vec(),
        canaries,
    });

    let rng = ring::rand::SystemRandom::new();
    let mut seed = Zeroizing::new([0u8; 32]);
    ring::rand::SecureRandom::fill(&rng, &mut seed[..])
        .unwrap_or_else(|_| fail("no random numbers"));
    let config = Arc::new(ssh_config(&seed));
    drop(seed);
    let host_key = config.keys[0]
        .public_key()
        .to_openssh()
        .unwrap_or_else(|_| fail("could not encode the host key"));
    let (acceptor, cert, spki) = tls_setup(https);
    let spki_hash = ring::digest::digest(&ring::digest::SHA256, &spki);

    let runtime = tokio::runtime::Builder::new_current_thread()
        .enable_io()
        .enable_time()
        .build()
        .unwrap_or_else(|_| fail("could not start"));
    runtime.block_on(async move {
        let ssh_listener = TcpListener::bind(ssh)
            .await
            .unwrap_or_else(|_| fail("could not listen on the SSH address"));
        let https_listener = TcpListener::bind(https)
            .await
            .unwrap_or_else(|_| fail("could not listen on the HTTPS address"));
        let run = &trap.run;
        let b64 = |b: &[u8]| data_encoding::BASE64.encode(b);
        emit(&format!("ready {run} ssh-host-key {host_key}"));
        emit(&format!("ready {run} tls-cert-der {}", b64(&cert)));
        emit(&format!(
            "ready {run} tls-spki-sha256 {}",
            b64(spki_hash.as_ref())
        ));
        emit(&format!(
            "listening {run} ssh {} https {}",
            ssh.port(),
            https.port()
        ));
        tokio::join!(
            serve_ssh(ssh_listener, config, trap.clone()),
            serve_https(https_listener, acceptor, trap.clone())
        );
    });
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn compares_whole_values() {
        assert!(same(b"abc", b"abc"));
        assert!(!same(b"abc", b"abx"));
        assert!(!same(b"abc", b"abcd"));
        assert_eq!(
            classify(b"own-canary-0000000", b"own-canary-0000000", b"x"),
            "match"
        );
        assert_eq!(classify(b"x", b"own", b"x"), "other-target");
        assert_eq!(classify(b"own-", b"own", b"x"), "mismatch");
        assert!(contains(b"--own--", b"own"));
        assert!(!contains(b"--own--", b""));
    }

    #[test]
    fn plain_words_only() {
        assert!(plain("run-1a2b"));
        assert!(!plain(""));
        assert!(!plain("Run"));
        assert!(!plain("a b"));
        assert!(!plain(&"a".repeat(33)));
    }

    #[test]
    fn reads_canaries() {
        let mut input = &b"0123456789abcdef\nfedcba9876543210\n"[..];
        assert_eq!(&read_canary(&mut input)[..], b"0123456789abcdef");
        assert_eq!(&read_canary(&mut input)[..], b"fedcba9876543210");
    }
}
