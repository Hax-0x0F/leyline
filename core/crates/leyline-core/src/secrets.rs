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

/// What a match must also have, beyond the pattern.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum Check {
    /// Nothing more.
    None,
    /// The value in the group `v` looks like a secret ([`secret_like`]).
    Value,
    /// The value in the group `v` is in quotes (group `q`), or looks like a
    /// secret.
    ValueOrQuoted,
    /// A type digit in the group `t` (`secret 5`, `password 7`), or a value
    /// in the group `v` that looks like a secret.
    TypeOrValue,
}

/// The value at the end of a line of device configuration, in quotes or
/// not, then optionally `RO`, `RW` or `encrypted`, and nothing else.
const CONFIG_VALUE: &str = r#"[ \t]+(?:(?P<t>[0-9])[ \t]+)?(?:ascii-text[ \t]+)?["']?(?P<v>[^\s"']{4,})["']?(?:[ \t]+(?:RO|RW|ro|rw|encrypted))?[ \t]*$"#;

/// The patterns, fixed here and never taken from a workspace. Each line of
/// device configuration that they match is written in lower case, as the
/// devices write it, and must end after its value, so that ordinary
/// sentences rarely match.
const PATTERNS: [(SecretKind, &str, Check); 14] = [
    (
        SecretKind::PrivateKey,
        r"-----BEGIN [A-Z0-9 ]*PRIVATE KEY(?: BLOCK)?-----",
        Check::None,
    ),
    (
        SecretKind::PrivateKey,
        r"PuTTY-User-Key-File-[0-9]+:",
        Check::None,
    ),
    // A keyword, `=` and a value: `password=…`, `DB_PASSWORD=…`,
    // `AWS_SECRET_ACCESS_KEY=…`. A letter or digit may not come right
    // before the keyword, but `_` may.
    (
        SecretKind::Assignment,
        r"(?i)(?:^|[^A-Za-z0-9])(?:password|passwd|passphrase|pass|pwd|secret|client[_ -]?secret|api[_ -]?key|access[_ -]?key|secret[_ -]?key|private[_ -]?key|auth[_ -]?token|token|pre[_ -]?shared[_ -]?key|psk|wpa[_ -]?key|community|hasło|haslo)[\x22'`]?[ \t]*=[ \t]*[\x22'`]?[^\s\x22'`]{4,}",
        Check::None,
    ),
    // A keyword, `:` and a value in quotes or one that looks like a secret:
    // `"token": "…"`, `password: Tr0ub…`, but not `Password: contact …`.
    (
        SecretKind::Assignment,
        r"(?i)(?:^|[^A-Za-z0-9])(?:password|passwd|passphrase|pass|pwd|secret|client[_ -]?secret|api[_ -]?key|access[_ -]?key|secret[_ -]?key|private[_ -]?key|auth[_ -]?token|token|pre[_ -]?shared[_ -]?key|psk|wpa[_ -]?key|community|hasło|haslo)[\x22'`]?[ \t]*:[ \t]*(?P<q>[\x22'`])?(?P<v>[^\s\x22'`]{4,})",
        Check::ValueOrQuoted,
    ),
    // A keyword, one to three more words, then `:` and one value that ends
    // the line and looks like a secret: `hasło do routera: Xy7-…`, but not
    // `Password policy: overview` or `Hasło do routera: patrz sejf`.
    (
        SecretKind::Assignment,
        r#"(?i)(?:^|[^A-Za-z0-9])(?:password|passwd|passphrase|secret|token|psk|hasło|haslo)(?:[ \t]+[\w-]+){1,3}[ \t]*:[ \t]*["'`]?(?P<v>[^\s"'`]+?)["'`]?[.,;!]?[ \t]*$"#,
        Check::Value,
    ),
    // Device configuration that starts with the keyword: `password 7 …`,
    // `enable secret 5 …`, `key-string …`.
    (
        SecretKind::Assignment,
        r"^[ \t]*(?:enable[ \t]+)?(?:secret|password|community|pre-shared-key|key-string|encrypted-password)CONFIG",
        Check::TypeOrValue,
    ),
    // Device configuration with the keyword later in the line:
    // `username admin privilege 15 password 7 …`, `snmp-server community …`,
    // `set system login user ops authentication encrypted-password …`.
    (
        SecretKind::Assignment,
        r"^[ \t]*(?:username|snmp-server|set|user|wireless|wifi|crypto|ppp|interface|tacacs-server|radius-server)\b.*[ \t](?:secret|password|community|pre-shared-key|key-string|encrypted-password|key)CONFIG",
        Check::TypeOrValue,
    ),
    (
        SecretKind::UrlCredentials,
        r"(?i)\b[a-z][a-z0-9+.-]*://[^\s/:@]+:[^\s/@]+@",
        Check::None,
    ),
    (
        SecretKind::Token,
        r"\b(?:(?:AKIA|ASIA)[0-9A-Z]{16}|gh[pousr]_[A-Za-z0-9]{36,}|github_pat_[A-Za-z0-9_]{40,}|glpat-[A-Za-z0-9_-]{20,}|xox[abposr]-[A-Za-z0-9-]{10,}|sk-ant-[A-Za-z0-9_-]{20,}|sk-[A-Za-z0-9]{32,}|AIza[0-9A-Za-z_-]{35}|eyJ[A-Za-z0-9_-]{8,}\.eyJ[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,})",
        Check::None,
    ),
    (
        SecretKind::Token,
        r"(?i)\bbearer[ \t]+[A-Za-z0-9._~+/-]{16,}=*",
        Check::None,
    ),
    // Crypt hashes with their whole structure: MD5, SHA-256 and SHA-512
    // (`$1$`, `$5$`, `$6$`: salt, then the hash), bcrypt, and yescrypt.
    (
        SecretKind::PasswordHash,
        r"\$(?:[156]\$(?:rounds=[0-9]+\$)?[./A-Za-z0-9]{1,16}\$[./A-Za-z0-9]{22,}|2[aby]\$[0-9]{2}\$[./A-Za-z0-9]{53}|y\$[./A-Za-z0-9]+\$[./A-Za-z0-9]+\$[./A-Za-z0-9]{43})",
        Check::None,
    ),
    // A password given to a database client on its command line:
    // `mysql -u root -p…`.
    (
        SecretKind::Assignment,
        r"\b(?:mysql|mysqldump|mysqladmin|mariadb)\b.*[ \t]-p(?P<v>[^\s\x22']{4,})",
        Check::Value,
    ),
    // Cisco "type 7": a password or key that can be decoded.
    (
        SecretKind::PasswordHash,
        r"\b(?:password|key)[ \t]+7[ \t]+[0-9A-Fa-f]{8,}\b",
        Check::None,
    ),
    // `secret 8` and `secret 9` hashes, written by Cisco devices.
    (
        SecretKind::PasswordHash,
        r"\bsecret[ \t]+[89][ \t]+\$[89]\$[./A-Za-z0-9]+\$[./A-Za-z0-9]{20,}",
        Check::None,
    ),
];

/// Type digits that say that a value is a password or its hash:
/// `secret 5`, `secret 8`, `secret 9`, `password 0` and `password 7`.
fn type_digit(line: &str, digit: &str) -> bool {
    matches!(digit, "5" | "8" | "9") && line.contains(&format!("secret {digit}"))
        || matches!(digit, "0" | "7") && line.contains(&format!("password {digit}"))
}

/// Whether a value looks like a secret rather than a word: it has a digit,
/// or it has at least 8 characters of at least 2 kinds (lower case, upper
/// case, digits, other characters).
fn secret_like(value: &str) -> bool {
    let value = value.trim_end_matches(['.', ',', ';', '!']);
    if value.chars().any(|c| c.is_ascii_digit()) {
        return true;
    }
    let kinds = [
        value.chars().any(char::is_lowercase),
        value.chars().any(char::is_uppercase),
        value.chars().any(|c| !c.is_alphanumeric()),
    ];
    value.chars().count() >= 8 && kinds.iter().filter(|k| **k).count() >= 2
}

struct Patterns {
    list: Vec<(SecretKind, Regex, Check)>,
}

fn patterns() -> &'static Patterns {
    static COMPILED: OnceLock<Patterns> = OnceLock::new();
    COMPILED.get_or_init(|| {
        // A pattern that does not compile is a bug that every test of this
        // module finds (`every_pattern_compiles`).
        let list = PATTERNS
            .iter()
            .filter_map(|(kind, pattern, check)| {
                Regex::new(&pattern.replace("CONFIG", CONFIG_VALUE))
                    .ok()
                    .map(|regex| (*kind, regex, *check))
            })
            .collect();
        Patterns { list }
    })
}

/// Whether `regex` matches `line` with what `check` also asks for.
fn matches(regex: &Regex, check: Check, line: &str) -> bool {
    if check == Check::None {
        return regex.is_match(line);
    }
    regex.captures_iter(line).any(|found| {
        let value = found.name("v").map_or("", |v| v.as_str());
        let typed = check == Check::TypeOrValue
            && found
                .name("t")
                .is_some_and(|t| type_digit(line, t.as_str()));
        let quoted = check == Check::ValueOrQuoted && found.name("q").is_some();
        typed || quoted || secret_like(value)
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
        for (kind, regex, check) in &patterns.list {
            let reported = found[first..]
                .iter()
                .any(|f: &SuspectedSecret| f.kind == *kind);
            if !reported && matches(regex, *check, line) {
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
        // Crypt hashes need their whole structure: a salt, then the hash.
        let dollar = "$";
        let md5 = format!("{dollar}1{dollar}abcd{dollar}{}", "EXAMPLE".repeat(4));
        let sha512 = format!(
            "{dollar}6{dollar}examplesalt{dollar}{}",
            "EXAMPLE".repeat(13)
        );
        let yescrypt = format!(
            "{dollar}y{dollar}j9T{dollar}examplesalt{dollar}{}",
            "x".repeat(43)
        );
        let cases: Vec<(String, Vec<SecretKind>)> = vec![
            (
                format!("enable secret 5 {md5}"),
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
                format!("set system login user ops authentication encrypted-password \"{sha512}\""),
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
                format!("root:{yescrypt}:19000:0:99999:7:::"),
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

    /// The lines that a review found before these patterns were narrowed:
    /// every one is still found. Values are made up, put together here.
    #[test]
    fn the_reviewed_forms_are_still_found() {
        let dollar = "$";
        for line in [
            format!(
                "enable secret 5 {dollar}1{dollar}abcd{dollar}{}.",
                "EXAMPLE".repeat(3)
            ),
            format!("username admin privilege 15 password 7 {}", "0822455D0A16"),
            "snmp-server community ExampleRO RO".to_owned(),
            format!("/user add name=ops password={}", "Example-Pass-1"),
            format!(
                "set system login user ops authentication encrypted-password \"{dollar}6{dollar}example{dollar}abcdefgh\""
            ),
            format!("pre-shared-key ascii-text \"{}\"", "Example-Psk-1"),
            format!("hasło do routera: {}", "Przykład-1"),
            format!("{}-User-Key-File-3: ssh-ed25519", "PuTTY"),
            format!(
                "Authorization: {} {}",
                "Bearer", "abcdefghijklmnopqrstuvwxyz012345"
            ),
        ] {
            assert!(!suspected_secrets(&line).is_empty(), "{line}");
        }
    }

    /// Forms that a second review found missing: a keyword after `_`,
    /// TACACS+ and RADIUS keys, and a database client's `-p`. Made-up
    /// values, put together here.
    #[test]
    fn keys_after_underscores_servers_and_clients_are_found() {
        for (line, kind) in [
            (
                format!("DB_PASSWORD={}", "Ex4mple-Db"),
                SecretKind::Assignment,
            ),
            (
                format!(
                    "export AWS_SECRET_ACCESS_KEY={}",
                    "EXAMPLEexample0123456789"
                ),
                SecretKind::Assignment,
            ),
            (
                format!("tacacs-server key 7 {}", "0822455D0A16"),
                SecretKind::PasswordHash,
            ),
            (
                format!("radius-server host 192.0.2.10 key {}", "Ex4mple-Radius"),
                SecretKind::Assignment,
            ),
            (
                format!("mysql -u root -p{} example_db", "Ex4mplePass"),
                SecretKind::Assignment,
            ),
        ] {
            let found: Vec<SecretKind> = suspected_secrets(&line)
                .into_iter()
                .map(|s| s.kind)
                .collect();
            assert!(found.contains(&kind), "{line}: {found:?}");
        }
    }

    /// Ordinary sentences about passwords, secrets and tokens are not
    /// secrets.
    #[test]
    fn ordinary_sentences_are_not_secrets() {
        let dollar = "$";
        let shell = [
            format!("cp {dollar}1{dollar}SUFFIX /tmp"),
            format!("echo \"price {dollar}5{dollar}each\""),
        ];
        let lines = [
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
            // Found by a review as false alarms of earlier patterns.
            "Password reset: contact the helpdesk",
            "Token rotation schedule: monthly",
            "## Secret management policy: overview",
            "Password policy for admins: minimum 16 characters",
            "PSK length requirements: twenty",
            "Hasło do routera: patrz sejf",
            "Hasło administratora: zmieniane co kwartał",
            "Token dostępu: wygasa po roku",
            "password rotation is done monthly",
            "password required for console access",
            "secret santa is on Friday",
            "community edition firmware works fine",
            "key-string management via keychain",
            "user password expires after 90 days",
            "set the password before deployment",
            "interface eth0 has no password protection here",
            "password required",
            "Secret handling: documented",
            // Found by a second review.
            "Password: contact the helpdesk",
            "password: unknown",
            "Token: see the vault item for the API",
            "radius-server host 192.0.2.10 auth-port 1812",
            "tacacs-server host 192.0.2.11",
            "mysql -p asks for the password",
            "KEYPASSWORD is the name of the field in the form",
        ];
        for line in lines.iter().map(|l| (*l).to_owned()).chain(shell) {
            assert_eq!(suspected_secrets(&line), Vec::new(), "{line}");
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
        // A word after `:` is not a secret; after `=` it still counts.
        assert_eq!(kinds("password: unknown"), none);
        assert_eq!(kinds("password=unknown"), vec![(1, SecretKind::Assignment)]);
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
