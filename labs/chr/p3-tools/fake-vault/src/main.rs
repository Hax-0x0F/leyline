//! The fake vault of prototype 3, step 5: makes a synthetic KDBX file at run
//! time, and reads one entry by UUID for the stand-in, recording each read by
//! the entry's id, never its value.
//!
//! Review rule: **a value goes only to stdout of `read`, and only into a pipe.**
//! Values come in on stdin of `make`. Every other line, and every error, is
//! built from fixed words, UUIDs, plain names and the time.
//!
//! ```text
//! leyline-fake-vault make VAULT KEY-FILE      entries on stdin
//! leyline-fake-vault ids VAULT KEY-FILE       one line per entry, no values
//! leyline-fake-vault read VAULT KEY-FILE UUID READ-LOG RUN [--curl-user USER]
//! ```
//!
//! For `make`, each entry is two lines on stdin: `entry UUID TITLE USERNAME`,
//! then the password. See ../README.md.

use std::fs::{File, OpenOptions};
use std::io::{BufRead, IsTerminal, Read, Write};
use std::os::unix::fs::OpenOptionsExt;
use std::time::{SystemTime, UNIX_EPOCH};

use keepass::config::KdfConfig;
use keepass::db::{EntryId, fields};
use keepass::{Database, DatabaseKey};
use uuid::Uuid;
use zeroize::Zeroizing;

fn fail(message: &str) -> ! {
    eprintln!("leyline-fake-vault: {message}");
    std::process::exit(2);
}

fn now_ms() -> u128 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map_or(0, |d| d.as_millis())
}

/// 1 to 64 letters, digits, dots, dashes and underscores.
fn name(word: &str) -> bool {
    (1..=64).contains(&word.len())
        && word
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || b"._-".contains(&b))
}

/// A run id or user name: 1 to 32 lower-case letters, digits and dashes.
fn plain(word: &str) -> bool {
    (1..=32).contains(&word.len())
        && word
            .bytes()
            .all(|b| b.is_ascii_lowercase() || b.is_ascii_digit() || b == b'-')
}

/// A new file that only its owner can read. An existing one is never replaced.
fn create(path: &str) -> File {
    OpenOptions::new()
        .write(true)
        .create_new(true)
        .mode(0o600)
        .open(path)
        .unwrap_or_else(|_| fail("could not create a new file; it must not exist yet"))
}

fn key(path: &str) -> DatabaseKey {
    let mut file = File::open(path).unwrap_or_else(|_| fail("could not open the key file"));
    DatabaseKey::new()
        .with_keyfile(&mut file)
        .unwrap_or_else(|_| fail("could not read the key file"))
}

fn open(vault: &str, key_file: &str) -> Database {
    let mut file = File::open(vault).unwrap_or_else(|_| fail("could not open the vault"));
    Database::open(&mut file, key(key_file))
        .unwrap_or_else(|_| fail("could not open the vault with this key file"))
}

/// One line from stdin, without its line break. None at the end of input.
fn line(input: &mut impl BufRead, limit: u64) -> Option<Zeroizing<Vec<u8>>> {
    let mut buf = Zeroizing::new(Vec::new());
    let n = Read::take(&mut *input, limit + 1)
        .read_until(b'\n', &mut buf)
        .unwrap_or_else(|_| fail("could not read stdin"));
    if n == 0 {
        return None;
    }
    if buf.pop() != Some(b'\n') {
        fail("every line on stdin must end with a line break and fit the limit");
    }
    Some(buf)
}

fn make(vault: &str, key_file: &str) {
    let mut db = Database::new();
    // The default names the Argon2 version, which keepass-rs takes from
    // another crate.
    let KdfConfig::Argon2 { version, .. } = db.config.kdf_config else {
        fail("keepass-rs has another default KDF");
    };
    // Small, so that each read in the guest is quick. The file is synthetic.
    db.config.kdf_config = KdfConfig::Argon2id {
        iterations: 2,
        memory: 8 * 1024 * 1024,
        parallelism: 1,
        version,
    };
    let mut stdin = std::io::stdin().lock();
    let mut count = 0;
    while let Some(header) = line(&mut stdin, 256) {
        let header = String::from_utf8(header.to_vec())
            .unwrap_or_else(|_| fail("an entry line is not valid"));
        let words: Vec<&str> = header.split(' ').collect();
        let ["entry", id, title, user] = words.as_slice() else {
            fail("each entry starts with: entry UUID TITLE USERNAME");
        };
        let Ok(id) = Uuid::parse_str(id) else {
            fail("an entry has no valid UUID");
        };
        if !name(title) || !name(user) {
            fail("titles and user names are 1 to 64 letters, digits, dots, dashes and underscores");
        }
        let value = line(&mut stdin, 256).unwrap_or_else(|| fail("an entry has no password line"));
        if value.is_empty() || value.contains(&0) || value.contains(&b'\r') {
            fail("a password must be 1 to 256 bytes without NUL or CR");
        }
        let value = Zeroizing::new(
            String::from_utf8(value.to_vec())
                .unwrap_or_else(|_| fail("a password is not valid UTF-8")),
        );
        let mut root = db.root_mut();
        let mut entry = root
            .add_entry_with_id(EntryId::from(id))
            .unwrap_or_else(|_| fail("two entries have the same UUID"));
        entry.set_unprotected(fields::TITLE, *title);
        entry.set_unprotected(fields::USERNAME, *user);
        entry.set_protected(fields::PASSWORD, value.as_str());
        count += 1;
    }
    if count == 0 {
        fail("stdin held no entry");
    }
    // A new random key file of 32 bytes, which KeePass reads as a raw key.
    let mut raw = Zeroizing::new([0u8; 32]);
    getrandom::fill(&mut raw[..]).unwrap_or_else(|_| fail("no random numbers"));
    let mut key_out = create(key_file);
    key_out
        .write_all(&raw[..])
        .and_then(|()| key_out.sync_all())
        .unwrap_or_else(|_| fail("could not write the key file"));
    drop(key_out);
    let mut bytes = Zeroizing::new(Vec::new());
    db.save(&mut *bytes, key(key_file))
        .unwrap_or_else(|_| fail("could not save the vault"));
    let mut out = create(vault);
    out.write_all(&bytes)
        .and_then(|()| out.sync_all())
        .unwrap_or_else(|_| fail("could not write the vault"));
    println!("made {count} entries");
}

fn ids(vault: &str, key_file: &str) {
    let db = open(vault, key_file);
    for entry in db.iter_all_entries() {
        let title = entry.get_title().filter(|t| name(t)).unwrap_or("-");
        let user = entry.get_username().filter(|u| name(u)).unwrap_or("-");
        println!("entry {} {title} {user}", entry.id().uuid());
    }
}

/// curl's config syntax: a quoted string with \ and " escaped.
fn curl_quoted(text: &str) -> Zeroizing<String> {
    let mut out = Zeroizing::new(String::with_capacity(text.len() + 2));
    out.push('"');
    for c in text.chars() {
        if c == '"' || c == '\\' {
            out.push('\\');
        }
        out.push(c);
    }
    out.push('"');
    out
}

fn read(args: &[String]) {
    let (vault, key_file, id, log, run, curl_user) = match args {
        [v, k, i, l, r] => (v, k, i, l, r, None),
        [v, k, i, l, r, flag, u] if flag == "--curl-user" => (v, k, i, l, r, Some(u)),
        _ => fail("usage: read VAULT KEY-FILE UUID READ-LOG RUN [--curl-user USER]"),
    };
    // A value must never reach a terminal, where it would be seen or kept.
    if std::io::stdout().is_terminal() {
        fail("stdout is a terminal; read writes only into a pipe or a file");
    }
    let Ok(id) = Uuid::parse_str(id) else {
        fail("the entry id is not a valid UUID");
    };
    if !plain(run) || curl_user.is_some_and(|u| !plain(u)) {
        fail("RUN and USER must be 1 to 32 lower-case letters, digits and dashes");
    }
    let db = open(vault, key_file);
    let password = db
        .entry(EntryId::from(id))
        .and_then(|e| e.get_password().map(|p| Zeroizing::new(p.to_string())));
    // The read is recorded before the value leaves this process. If it cannot
    // be recorded, the value is not released.
    let outcome = if password.is_some() { "ok" } else { "missing" };
    let mut record = OpenOptions::new()
        .append(true)
        .create(true)
        .mode(0o600)
        .open(log)
        .unwrap_or_else(|_| fail("could not open the read log, so nothing was read"));
    writeln!(record, "read {run} {id} {outcome} time={}", now_ms())
        .and_then(|()| record.sync_all())
        .unwrap_or_else(|_| fail("could not write the read log, so nothing was read"));
    let Some(password) = password else {
        fail("there is no entry with this UUID");
    };
    let text = match curl_user {
        None => Zeroizing::new(format!("{}\n", password.as_str())),
        Some(user) => {
            let quoted = curl_quoted(&format!("{user}:{}", password.as_str()));
            Zeroizing::new(format!("user = {}\n", quoted.as_str()))
        }
    };
    let mut out = std::io::stdout().lock();
    if out
        .write_all(text.as_bytes())
        .and_then(|()| out.flush())
        .is_err()
    {
        fail("could not write the value");
    }
}

fn main() {
    std::panic::set_hook(Box::new(|_| eprintln!("leyline-fake-vault: stopped")));
    let args: Vec<String> = std::env::args().skip(1).collect();
    match args.split_first() {
        Some((command, [vault, key_file])) if command == "make" => make(vault, key_file),
        Some((command, [vault, key_file])) if command == "ids" => ids(vault, key_file),
        Some((command, rest)) if command == "read" => read(rest),
        _ => fail(
            "usage: make VAULT KEY-FILE | ids VAULT KEY-FILE | read VAULT KEY-FILE UUID READ-LOG RUN [--curl-user USER]",
        ),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn quotes_for_curl() {
        assert_eq!(curl_quoted(r#"a"b\c"#).as_str(), r#""a\"b\\c""#);
    }

    #[test]
    fn names() {
        assert!(name("ssh-trap_1.x"));
        assert!(!name("a b"));
        assert!(!name(""));
        assert!(plain("probe"));
        assert!(!plain("Probe"));
    }
}
