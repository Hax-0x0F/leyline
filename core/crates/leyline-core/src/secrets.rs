//! A best-effort look for secrets in a note before it is saved (ADR 0018).
//!
//! Notes are not for secrets. Before each save, the core looks for text that
//! looks like one, and a write is refused until the person has seen what was
//! found and chosen to save anyway ([`crate::SecretCheck`]). **This is best
//! effort:** it finds common forms, misses others and can raise false alarms.
//! It never sends anything anywhere, and it never returns the text it found,
//! only where it is and what it looks like.

use std::sync::OnceLock;

use regex::Regex;

/// What a suspected secret looks like.
#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord, Hash)]
#[non_exhaustive]
pub enum SecretKind {
    /// The start of a private key, such as `-----BEGIN OPENSSH PRIVATE KEY-----`.
    PrivateKey,
    /// A word such as `password`, `token` or `secret`, followed by `:` or
    /// `=` and a value.
    Assignment,
    /// A user name and password inside an address, such as
    /// `https://user:password@host`.
    UrlCredentials,
    /// A token in a well-known form, such as a cloud access key id, a
    /// personal access token of a code host, or a JSON Web Token.
    Token,
}

impl SecretKind {
    /// The stable text form: `private-key`, `assignment`, `url-credentials`
    /// or `token`.
    #[must_use]
    pub fn as_str(self) -> &'static str {
        match self {
            SecretKind::PrivateKey => "private-key",
            SecretKind::Assignment => "assignment",
            SecretKind::UrlCredentials => "url-credentials",
            SecretKind::Token => "token",
        }
    }
}

/// One place in a text that looks like a secret.
#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord, Hash)]
pub struct SuspectedSecret {
    /// The line, from 1. Lines end at LF, CR LF or a bare CR.
    pub line: u32,
    /// What it looks like.
    pub kind: SecretKind,
}

/// At most this many places are reported, so that a long note full of false
/// alarms still gives a short answer.
pub const MAX_SUSPECTED: usize = 50;

struct Patterns {
    list: Vec<(SecretKind, Regex)>,
}

fn patterns() -> &'static Patterns {
    static PATTERNS: OnceLock<Patterns> = OnceLock::new();
    PATTERNS.get_or_init(|| {
        // Fixed patterns, written here, never from a workspace. A pattern that
        // does not compile is a bug that every test of this module finds.
        let list = [
            (
                SecretKind::PrivateKey,
                r"-----BEGIN [A-Z0-9 ]*PRIVATE KEY(?: BLOCK)?-----",
            ),
            (
                SecretKind::Assignment,
                r"(?i)(?:^|\W)(?:password|passwd|passphrase|pass|pwd|secret|client[_ -]?secret|api[_ -]?key|access[_ -]?key|secret[_ -]?key|private[_ -]?key|auth[_ -]?token|token|pre[_ -]?shared[_ -]?key|psk|wpa[_ -]?key|community|hasło|haslo)[\x22'`]?[ \t]*[:=][ \t]*[\x22'`]?[^\s\x22'`]{4,}",
            ),
            (
                SecretKind::UrlCredentials,
                r"(?i)\b[a-z][a-z0-9+.-]*://[^\s/:@]+:[^\s/@]+@",
            ),
            (
                SecretKind::Token,
                r"\b(?:(?:AKIA|ASIA)[0-9A-Z]{16}|gh[pousr]_[A-Za-z0-9]{36,}|github_pat_[A-Za-z0-9_]{40,}|glpat-[A-Za-z0-9_-]{20,}|xox[abposr]-[A-Za-z0-9-]{10,}|sk-ant-[A-Za-z0-9_-]{20,}|sk-[A-Za-z0-9]{32,}|AIza[0-9A-Za-z_-]{35}|eyJ[A-Za-z0-9_-]{8,}\.eyJ[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,})",
            ),
        ]
        .into_iter()
        .filter_map(|(kind, pattern)| Regex::new(pattern).ok().map(|regex| (kind, regex)))
        .collect();
        Patterns { list }
    })
}

/// Places in `text` that look like secrets, by line and then kind, at most
/// [`MAX_SUSPECTED`]. Each kind is reported once per line.
#[must_use]
pub fn suspected_secrets(text: &str) -> Vec<SuspectedSecret> {
    let patterns = patterns();
    let mut found = Vec::new();
    for (index, line) in lines(text).enumerate() {
        let number = u32::try_from(index.saturating_add(1)).unwrap_or(u32::MAX);
        for (kind, regex) in &patterns.list {
            if regex.is_match(line) {
                found.push(SuspectedSecret {
                    line: number,
                    kind: *kind,
                });
                if found.len() >= MAX_SUSPECTED {
                    return found;
                }
            }
        }
    }
    found
}

/// Lines that end at LF, CR LF or a bare CR, as a reader of the note sees
/// them.
fn lines(text: &str) -> impl Iterator<Item = &str> {
    let mut rest = Some(text);
    std::iter::from_fn(move || {
        let current = rest?;
        let Some(end) = current.find(['\n', '\r']) else {
            rest = None;
            return Some(current);
        };
        let skip = if current[end..].starts_with("\r\n") {
            2
        } else {
            1
        };
        rest = Some(&current[end + skip..]);
        Some(&current[..end])
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    fn kinds(text: &str) -> Vec<(u32, SecretKind)> {
        suspected_secrets(text)
            .into_iter()
            .map(|s| (s.line, s.kind))
            .collect()
    }

    #[test]
    fn every_pattern_compiles() {
        assert_eq!(patterns().list.len(), 4);
    }

    #[test]
    fn finds_common_forms() {
        assert_eq!(
            kinds("intro\n-----BEGIN OPENSSH PRIVATE KEY-----\nabc"),
            vec![(2, SecretKind::PrivateKey)]
        );
        assert_eq!(
            kinds("-----BEGIN PGP PRIVATE KEY BLOCK-----"),
            vec![(1, SecretKind::PrivateKey)]
        );
        assert_eq!(
            kinds("admin password: Tr0ub4dor&3"),
            vec![(1, SecretKind::Assignment)]
        );
        assert_eq!(kinds("API_KEY=abcd1234"), vec![(1, SecretKind::Assignment)]);
        assert_eq!(
            kinds("\"token\": \"abcdefgh\""),
            vec![(1, SecretKind::Assignment)]
        );
        assert_eq!(kinds("Hasło: zaq12wsx"), vec![(1, SecretKind::Assignment)]);
        assert_eq!(
            kinds("see https://admin:hunter22@router.example.com/"),
            vec![(1, SecretKind::UrlCredentials)]
        );
        // Made-up tokens are put together when the test runs, so that the
        // repository's own secret scan does not find them in the source.
        assert_eq!(
            kinds(&format!("key {}{} here", "AKIA", "ABCDEFGHIJKLMNOP")),
            vec![(1, SecretKind::Token)]
        );
        assert_eq!(
            kinds("ghp_0123456789abcdefghijklmnopqrstuvwxyz"),
            vec![(1, SecretKind::Token)]
        );
        assert_eq!(
            kinds(
                &[
                    "eyJhbGciOiJIUzI1NiJ9",
                    "eyJzdWIiOiIxMjM0NTY3ODkwIn0",
                    "abcdefghijk"
                ]
                .join(".")
            ),
            vec![(1, SecretKind::Token)]
        );
    }

    #[test]
    fn line_numbers_follow_every_line_ending() {
        assert_eq!(
            kinds("a\r\nb\rpassword=abcdef\nc"),
            vec![(3, SecretKind::Assignment)]
        );
    }

    #[test]
    fn ordinary_text_is_quiet() {
        let text = "# Backups\n\nThe password is in the vault, item \"Router admin\".\n\
                    Rotate the token every month.\nhttps://router.example.com/\n\
                    Reset the password: ask the site admin.\nssh admin@192.0.2.1\n";
        let none: Vec<(u32, SecretKind)> = Vec::new();
        assert_eq!(kinds(text), none);
        assert_eq!(kinds("password:\npassword = \n"), none);
        assert_eq!(kinds("passwords are not stored here"), none);
        // A false alarm that the person can save anyway.
        assert_eq!(
            kinds("password: unknown"),
            vec![(1, SecretKind::Assignment)]
        );
    }

    #[test]
    fn one_kind_once_per_line_and_a_limit() {
        assert_eq!(
            kinds("password=abcdef token=ghijklmn"),
            vec![(1, SecretKind::Assignment)]
        );
        let many = "password=abcdef\n".repeat(200);
        assert_eq!(suspected_secrets(&many).len(), MAX_SUSPECTED);
    }
}
