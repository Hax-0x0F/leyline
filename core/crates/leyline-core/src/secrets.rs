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
    /// The start of a private key, such as `-----BEGIN OPENSSH PRIVATE KEY-----`,
    /// or of a `PuTTY` key file.
    PrivateKey,
    /// A word such as `password`, `token` or `secret`, followed by `:` or
    /// `=` and a value, also after a few words (`hasło do routera: …`); or a
    /// line of device configuration such as `enable secret …`,
    /// `snmp-server community …` or `pre-shared-key ascii-text …`.
    Assignment,
    /// A user name and password inside an address, such as
    /// `https://user:password@host`.
    UrlCredentials,
    /// A token in a well-known form, such as a cloud access key id, a
    /// personal access token of a code host, a JSON Web Token, or a bearer
    /// token in an `Authorization` header.
    Token,
    /// A password hash in crypt form (`$1$`, `$5$`, `$6$`, `$2b$`, `$y$` and
    /// the like), or a Cisco "type 7" password, which can be decoded.
    PasswordHash,
}

impl SecretKind {
    /// The stable text form: `private-key`, `assignment`, `url-credentials`,
    /// `token` or `password-hash`.
    #[must_use]
    pub fn as_str(self) -> &'static str {
        match self {
            SecretKind::PrivateKey => "private-key",
            SecretKind::Assignment => "assignment",
            SecretKind::UrlCredentials => "url-credentials",
            SecretKind::Token => "token",
            SecretKind::PasswordHash => "password-hash",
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

/// The patterns, fixed here and never taken from a workspace. Each line of
/// device configuration that they match is written in lower case, as the
/// devices write it, so that ordinary sentences, which start with a capital
/// letter, rarely match.
const PATTERNS: [(SecretKind, &str); 11] = [
    (
        SecretKind::PrivateKey,
        r"-----BEGIN [A-Z0-9 ]*PRIVATE KEY(?: BLOCK)?-----",
    ),
    (SecretKind::PrivateKey, r"PuTTY-User-Key-File-[0-9]+:"),
    (
        SecretKind::Assignment,
        r"(?i)(?:^|\W)(?:password|passwd|passphrase|pass|pwd|secret|client[_ -]?secret|api[_ -]?key|access[_ -]?key|secret[_ -]?key|private[_ -]?key|auth[_ -]?token|token|pre[_ -]?shared[_ -]?key|psk|wpa[_ -]?key|community|hasło|haslo)[\x22'`]?[ \t]*[:=][ \t]*[\x22'`]?[^\s\x22'`]{4,}",
    ),
    // A keyword, one to three more words, then `:` and a value on the same
    // line: `hasło do routera: …`, `password for the NAS: …`.
    (
        SecretKind::Assignment,
        r"(?i)(?:^|\W)(?:password|passwd|passphrase|secret|token|psk|hasło|haslo)(?:[ \t]+[\w-]+){1,3}[ \t]*:[ \t]*[\x22'`]?[^\s\x22'`]{4,}",
    ),
    // Device configuration that starts with the keyword: `password 7 …`,
    // `secret 5 …`, `key-string …`.
    (
        SecretKind::Assignment,
        r"^[ \t]*(?:enable[ \t]+)?(?:secret|password|community|pre-shared-key|key-string|encrypted-password)[ \t]+(?:[0-9][ \t]+)?(?:ascii-text[ \t]+)?[\x22']?[^\s\x22']{4,}",
    ),
    // Device configuration with the keyword later in the line:
    // `username admin privilege 15 password 7 …`, `snmp-server community …`,
    // `set system login user ops authentication encrypted-password …`.
    (
        SecretKind::Assignment,
        r"^[ \t]*(?:username|snmp-server|set|user|wireless|wifi|crypto|ppp|interface)\b.*[ \t](?:secret|password|community|pre-shared-key|key-string|encrypted-password)[ \t]+(?:[0-9][ \t]+)?(?:ascii-text[ \t]+)?[\x22']?[^\s\x22']{4,}",
    ),
    (
        SecretKind::UrlCredentials,
        r"(?i)\b[a-z][a-z0-9+.-]*://[^\s/:@]+:[^\s/@]+@",
    ),
    (
        SecretKind::Token,
        r"\b(?:(?:AKIA|ASIA)[0-9A-Z]{16}|gh[pousr]_[A-Za-z0-9]{36,}|github_pat_[A-Za-z0-9_]{40,}|glpat-[A-Za-z0-9_-]{20,}|xox[abposr]-[A-Za-z0-9-]{10,}|sk-ant-[A-Za-z0-9_-]{20,}|sk-[A-Za-z0-9]{32,}|AIza[0-9A-Za-z_-]{35}|eyJ[A-Za-z0-9_-]{8,}\.eyJ[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,})",
    ),
    (
        SecretKind::Token,
        r"(?i)\bbearer[ \t]+[A-Za-z0-9._~+/-]{16,}=*",
    ),
    // Crypt hashes: MD5, SHA-256, SHA-512, bcrypt, yescrypt, scrypt.
    (
        SecretKind::PasswordHash,
        r"\$(?:1|2[aby]|5|6|7|y)\$[./A-Za-z0-9$]{4,}",
    ),
    // Cisco "type 7": a password that can be decoded.
    (
        SecretKind::PasswordHash,
        r"\bpassword[ \t]+7[ \t]+[0-9A-Fa-f]{8,}\b",
    ),
];

struct Patterns {
    list: Vec<(SecretKind, Regex)>,
}

fn patterns() -> &'static Patterns {
    static COMPILED: OnceLock<Patterns> = OnceLock::new();
    COMPILED.get_or_init(|| {
        // A pattern that does not compile is a bug that every test of this
        // module finds (`every_pattern_compiles`).
        let list = PATTERNS
            .iter()
            .filter_map(|(kind, pattern)| Regex::new(pattern).ok().map(|regex| (*kind, regex)))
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
        let first = found.len();
        for (kind, regex) in &patterns.list {
            let reported = found[first..]
                .iter()
                .any(|f: &SuspectedSecret| f.kind == *kind);
            if !reported && regex.is_match(line) {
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
        assert_eq!(patterns().list.len(), PATTERNS.len());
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

    /// Forms from device configuration and other places where secrets are
    /// pasted. Every value is made up, and put together when the test runs
    /// so that the repository's own secret scan does not find it.
    #[test]
    fn finds_device_configuration_and_other_forms() {
        let fake = "EXAMPLE-not-a-secret";
        let cases: Vec<(String, Vec<SecretKind>)> = vec![
            (
                format!(
                    "enable secret 5 {}1{}abcd{}{}",
                    "$", "$", "$", "EXAMPLEEXAMPLE"
                ),
                vec![SecretKind::Assignment, SecretKind::PasswordHash],
            ),
            (
                format!("username admin privilege 15 password 7 {}", "0822455D0A16"),
                vec![SecretKind::Assignment, SecretKind::PasswordHash],
            ),
            (
                format!("snmp-server community {fake} RO"),
                vec![SecretKind::Assignment],
            ),
            (
                format!(
                    "set system login user ops authentication encrypted-password \"{}6{}example{}abcdefgh\"",
                    "$", "$", "$"
                ),
                vec![SecretKind::Assignment, SecretKind::PasswordHash],
            ),
            (
                format!("  pre-shared-key ascii-text \"{fake}\""),
                vec![SecretKind::Assignment],
            ),
            (format!("key-string {fake}"), vec![SecretKind::Assignment]),
            (
                format!("hasło do routera: {fake}"),
                vec![SecretKind::Assignment],
            ),
            (
                format!("Password for the NAS: {fake}"),
                vec![SecretKind::Assignment],
            ),
            (
                format!("{}-User-Key-File-3: ssh-ed25519", "PuTTY"),
                vec![SecretKind::PrivateKey],
            ),
            (
                format!(
                    "Authorization: {} {}",
                    "Bearer", "abcdefghijklmnopqrstuvwxyz012345"
                ),
                vec![SecretKind::Token],
            ),
            (
                format!(
                    "root:{}y{}j9T{}example{}hash:19000:0:99999:7:::",
                    "$", "$", "$", "$"
                ),
                vec![SecretKind::PasswordHash],
            ),
        ];
        for (line, expected) in cases {
            let found: Vec<SecretKind> = suspected_secrets(&line)
                .into_iter()
                .map(|s| s.kind)
                .collect();
            assert_eq!(found, expected, "{line}");
        }
    }

    /// Ordinary sentences about passwords, secrets and tokens are not
    /// secrets.
    #[test]
    fn ordinary_sentences_are_not_secrets() {
        for line in [
            "Set the password in the vault, then test the login.",
            "Password protected archives are copied as they are.",
            "The secret service of the switch is turned off.",
            "Rotate the token every month and write down when.",
            "The community edition of the firmware has no support.",
            "set up the router first, then the switch",
            "Password reset: ask IT.",
            "The bearer of this note owns the rack.",
            "Prices are in $ and €, about 5 $ each.",
            "Hasło zmienia się co miesiąc, w sejfie.",
            "user guide: see the vendor site",
            "The key-string is stored in the vault, not here.",
        ] {
            assert_eq!(suspected_secrets(line), Vec::new(), "{line}");
        }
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
