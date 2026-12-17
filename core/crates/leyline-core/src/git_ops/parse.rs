//! Reading what git prints: its version, the repository's config, status,
//! commits, the remote's URL and unmerged index entries. Each reads the
//! machine forms (`-z`, `--porcelain=v2`) only.

use super::{ChangeKind, GitCommitInfo, GitError, GitVersion};

/// The oldest git that the core runs: `GIT_NO_LAZY_FETCH` came in 2.45.0,
/// and without it a partial clone fetches from its remote while the core
/// only reads.
pub const GIT_MINIMUM: (u32, u32, u32) = (2, 45, 0);

/// The first release of each line that has the fix for
/// GHSA-vp2w-7xxj-jvxr (2026-11-10). Every line from 2.57 has it.
const FIXED: &[(u32, u32)] = &[
    (50, 2),
    (51, 3),
    (52, 1),
    (53, 1),
    (54, 1),
    (55, 1),
    (56, 1),
];

/// Reads `git --version` output: `git version 2.54.0 (Apple Git-157)`.
pub(crate) fn version(text: &str) -> Option<GitVersion> {
    let line = text.lines().next()?.trim();
    let rest = line.strip_prefix("git version ")?;
    let (number, vendor) = match rest.split_once(' ') {
        Some((n, v)) => (n, Some(v.trim().to_owned()).filter(|v| !v.is_empty())),
        None => (rest, None),
    };
    let mut parts = number.split(['.', '-']).map(|p| p.parse::<u32>().ok());
    let major = parts.next()??;
    let minor = parts.next()??;
    let patch = parts.next().flatten().unwrap_or(0);
    let number = (major, minor, patch);
    Some(GitVersion {
        text: line.to_owned(),
        number,
        vendor,
        lacks_security_fix: lacks_fix(number),
    })
}

/// Whether a release lacks the fix for GHSA-vp2w-7xxj-jvxr. A vendor's
/// build (such as Apple's) may carry the fix under an older number; the
/// core cannot tell, so it counts the number only.
fn lacks_fix((major, minor, patch): (u32, u32, u32)) -> bool {
    if major != 2 {
        return major < 2;
    }
    if minor >= 57 {
        return false;
    }
    match FIXED.iter().find(|(m, _)| *m == minor) {
        Some((_, first)) => patch < *first,
        None => true,
    }
}

/// One entry of `git config --list -z`: the key and its value.
pub(crate) fn config_entries(bytes: &[u8]) -> Vec<(String, String)> {
    bytes
        .split(|b| *b == 0)
        .filter(|e| !e.is_empty())
        .map(|entry| {
            let text = String::from_utf8_lossy(entry);
            match text.split_once('\n') {
                Some((key, value)) => (key.to_owned(), value.to_owned()),
                None => (text.into_owned(), String::new()),
            }
        })
        .collect()
}

/// `core` keys that start no program and send nothing anywhere.
const CORE_KEYS: &[&str] = &[
    "repositoryformatversion",
    "filemode",
    "bare",
    "logallrefupdates",
    "ignorecase",
    "precomposeunicode",
    "symlinks",
    "autocrlf",
    "eol",
    "safecrlf",
    "quotepath",
    "checkstat",
    "trustctime",
    "untrackedcache",
];

/// `extensions` keys of the repository format.
const EXTENSIONS: &[&str] = &["objectformat", "refstorage"];

/// Whether a key of the repository's config is on the allow list (ADR
/// 0025, section 2, accepted on 2026-12-08, with `user.name` and
/// `user.email` added by the user's decision on 2026-12-08: they start no
/// program, and a commit's author comes from local state through `-c`
/// anyway). Section and key names come lower case from git; a subsection
/// keeps its case.
pub(crate) fn allowed_key(key: &str) -> bool {
    let Some((section, rest)) = key.split_once('.') else {
        return false;
    };
    match section {
        "core" => CORE_KEYS.contains(&rest),
        "extensions" => EXTENSIONS.contains(&rest),
        "user" => matches!(rest, "name" | "email"),
        "remote" => rest
            .rsplit_once('.')
            .is_some_and(|(name, k)| plain_name(name) && matches!(k, "url" | "fetch")),
        "branch" => rest
            .rsplit_once('.')
            .is_some_and(|(name, k)| plain_name(name) && matches!(k, "remote" | "merge")),
        _ => false,
    }
}

/// Whether a remote or branch name may reach git: letters, digits, `.`,
/// `_`, `/` and `-`, starting with a letter or digit, without `..`. A name
/// from `.git/config` that starts with `-` would be read as an option
/// (`--upload-pack=…`), so anything else is refused.
pub(crate) fn plain_name(name: &str) -> bool {
    name.bytes()
        .next()
        .is_some_and(|b| b.is_ascii_alphanumeric())
        && name
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || matches!(b, b'.' | b'_' | b'/' | b'-'))
        && !name.contains("..")
}

/// The first problem in the repository's config entries, in the order git
/// lists them: a key outside the allow list, a key given more than once
/// (git would use one value and Leyline show another: a second
/// `remote.<name>.url` gets every push), or a value that Leyline does not
/// pass on. Only `remote.<name>.fetch` may repeat, and only in the
/// standard forms ([`standard_fetch`]).
pub(crate) fn config_problem(entries: &[(String, String)]) -> Option<GitError> {
    let file = || ".git/config".to_owned();
    for (index, (key, value)) in entries.iter().enumerate() {
        if !allowed_key(key) {
            return Some(GitError::ConfigKey {
                key: key.clone(),
                file: file(),
            });
        }
        let (section, rest) = key.split_once('.').unwrap_or((key, ""));
        let (name, field) = rest.rsplit_once('.').unwrap_or(("", rest));
        let repeats = !(section == "remote" && field == "fetch");
        if repeats && entries[..index].iter().any(|(k, _)| k == key) {
            return Some(GitError::ConfigRepeated {
                key: key.clone(),
                file: file(),
            });
        }
        let value_ok = match (section, field) {
            ("remote", "fetch") => standard_fetch(name, value),
            ("remote", "url") => !value.is_empty() && !value.starts_with('-'),
            // `.` is a local upstream: no remote, so no git operations.
            ("branch", "remote") => value == "." || plain_name(value),
            ("branch", "merge") => value.strip_prefix("refs/heads/").is_some_and(plain_name),
            _ => true,
        };
        if !value_ok {
            return Some(GitError::ConfigValue {
                key: key.clone(),
                file: file(),
            });
        }
    }
    None
}

/// The fetch refspecs that `git clone` and `git remote add` write:
/// `+refs/heads/*:refs/remotes/<remote>/*`, or the single-branch form
/// `+refs/heads/<b>:refs/remotes/<remote>/<b>`. Another refspec could
/// force-update local branches on a fetch, or make another remote branch
/// look like the upstream. The core passes its own refspec and `--refmap=`
/// to `git fetch`, so it never uses these; a repository with another one
/// is refused all the same, as a sign of a config Leyline does not expect.
pub(crate) fn standard_fetch(remote: &str, value: &str) -> bool {
    if value == format!("+refs/heads/*:refs/remotes/{remote}/*") {
        return true;
    }
    value
        .strip_prefix("+refs/heads/")
        .and_then(|rest| rest.split_once(':'))
        .is_some_and(|(branch, dst)| {
            plain_name(branch) && dst == format!("refs/remotes/{remote}/{branch}")
        })
}

/// The branch line and entries of `git status --porcelain=v2 -z --branch`.
#[derive(Debug, Default)]
pub(crate) struct Status {
    pub(crate) head: Option<String>,
    pub(crate) ahead: u32,
    pub(crate) behind: u32,
    pub(crate) entries: Vec<StatusEntry>,
}

#[derive(Debug, Clone)]
pub(crate) struct StatusEntry {
    pub(crate) path: String,
    pub(crate) kind: ChangeKind,
    /// Whether the file is tracked: changes to it block a pull.
    pub(crate) tracked: bool,
}

pub(crate) fn status(bytes: &[u8]) -> Result<Status, GitError> {
    let mut out = Status::default();
    let mut fields = bytes.split(|b| *b == 0).filter(|f| !f.is_empty());
    while let Some(field) = fields.next() {
        let text = std::str::from_utf8(field).map_err(|_| GitError::NotUtf8Path)?;
        if let Some(header) = text.strip_prefix("# ") {
            if let Some(oid) = header.strip_prefix("branch.oid ") {
                out.head = (oid != "(initial)").then(|| oid.to_owned());
            } else if let Some(ab) = header.strip_prefix("branch.ab ") {
                let mut parts = ab.split(' ');
                out.ahead = parts
                    .next()
                    .and_then(|a| a.trim_start_matches('+').parse().ok())
                    .unwrap_or(0);
                out.behind = parts
                    .next()
                    .and_then(|b| b.trim_start_matches('-').parse().ok())
                    .unwrap_or(0);
            }
            continue;
        }
        let (tag, rest) = text.split_at(1);
        let rest = rest.strip_prefix(' ').unwrap_or(rest);
        match tag {
            "1" | "2" => {
                // XY sub mH mI mW hH hI [score] path
                let count = if tag == "1" { 8 } else { 9 };
                let parts: Vec<&str> = rest.splitn(count, ' ').collect();
                let (Some(xy), Some(path)) = (parts.first(), parts.get(count - 1)) else {
                    return Err(bad_output());
                };
                if tag == "2" {
                    // The original path of a rename follows as its own field.
                    let _ = fields.next();
                }
                let mut xy = xy.chars();
                let (x, y) = (xy.next().unwrap_or('.'), xy.next().unwrap_or('.'));
                let letter = if y == '.' { x } else { y };
                out.entries.push(StatusEntry {
                    path: (*path).to_owned(),
                    kind: change_kind(letter),
                    tracked: true,
                });
            }
            "u" => {
                let parts: Vec<&str> = rest.splitn(10, ' ').collect();
                let Some(path) = parts.get(9) else {
                    return Err(bad_output());
                };
                out.entries.push(StatusEntry {
                    path: (*path).to_owned(),
                    kind: ChangeKind::Unmerged,
                    tracked: true,
                });
            }
            "?" => out.entries.push(StatusEntry {
                path: rest.to_owned(),
                kind: ChangeKind::Added,
                tracked: false,
            }),
            _ => {}
        }
    }
    Ok(out)
}

fn change_kind(letter: char) -> ChangeKind {
    match letter {
        'A' | 'C' => ChangeKind::Added,
        'D' => ChangeKind::Deleted,
        'T' => ChangeKind::TypeChanged,
        'R' => ChangeKind::Renamed,
        'U' => ChangeKind::Unmerged,
        _ => ChangeKind::Modified,
    }
}

pub(crate) fn bad_output() -> GitError {
    GitError::Failed {
        message: "git gave output that Leyline does not read".to_owned(),
    }
}

/// The format of commits that [`commits`] reads: five fields, each ended
/// by NUL, which no field can hold.
pub(crate) const COMMIT_FORMAT: &str = "--format=tformat:%H%x00%an%x00%ae%x00%aI%x00%s%x00";

pub(crate) fn commits(bytes: &[u8]) -> Vec<GitCommitInfo> {
    let fields: Vec<String> = bytes
        .split(|b| *b == 0)
        .map(|f| String::from_utf8_lossy(f).into_owned())
        .collect();
    fields
        .chunks(5)
        .filter(|c| c.len() == 5)
        .map(|c| GitCommitInfo {
            id: c[0].trim_start_matches(['\n', '\r']).to_owned(),
            author: c[1].clone(),
            email: c[2].clone(),
            date: c[3].clone(),
            message: c[4].clone(),
        })
        .filter(|c| !c.id.is_empty())
        .collect()
}

/// Paths of `--name-status -z` output, with their change.
pub(crate) fn name_status(bytes: &[u8]) -> Result<Vec<(ChangeKind, String)>, GitError> {
    let mut out = Vec::new();
    let mut fields = bytes.split(|b| *b == 0).filter(|f| !f.is_empty());
    while let Some(status) = fields.next() {
        let status = std::str::from_utf8(status).map_err(|_| bad_output())?;
        let letter = status.chars().next().unwrap_or('M');
        let path = fields.next().ok_or_else(bad_output)?;
        let mut path = std::str::from_utf8(path).map_err(|_| GitError::NotUtf8Path)?;
        let second;
        if matches!(letter, 'R' | 'C') {
            second = fields.next().ok_or_else(bad_output)?;
            path = std::str::from_utf8(second).map_err(|_| GitError::NotUtf8Path)?;
        }
        out.push((change_kind(letter), path.to_owned()));
    }
    Ok(out)
}

/// Renames in `--name-status -z` output: `R<score>`, old path, new path.
pub(crate) fn renames(bytes: &[u8]) -> Vec<(String, String)> {
    let mut out = Vec::new();
    let mut fields = bytes.split(|b| *b == 0).filter(|f| !f.is_empty());
    while let Some(status) = fields.next() {
        let letter = status.first().copied();
        let Some(first) = fields.next() else { break };
        if matches!(letter, Some(b'R' | b'C')) {
            let Some(second) = fields.next() else { break };
            if letter == Some(b'R')
                && let (Ok(old), Ok(new)) =
                    (std::str::from_utf8(first), std::str::from_utf8(second))
            {
                out.push((old.to_owned(), new.to_owned()));
            }
        }
    }
    out
}

/// One unmerged index entry of `git ls-files -u -z`: stage, object, path.
pub(crate) fn unmerged(bytes: &[u8]) -> Result<Vec<(u8, String, String)>, GitError> {
    let mut out = Vec::new();
    for entry in bytes.split(|b| *b == 0).filter(|e| !e.is_empty()) {
        let text = std::str::from_utf8(entry).map_err(|_| GitError::NotUtf8Path)?;
        let (meta, path) = text.split_once('\t').ok_or_else(bad_output)?;
        let mut parts = meta.split(' ');
        let (_mode, oid, stage) = (parts.next(), parts.next(), parts.next());
        let (Some(oid), Some(stage)) = (oid, stage.and_then(|s| s.parse::<u8>().ok())) else {
            return Err(bad_output());
        };
        out.push((stage, oid.to_owned(), path.to_owned()));
    }
    Ok(out)
}

/// `git check-attr -z` output: path, attribute, value.
pub(crate) fn attributes(bytes: &[u8]) -> Vec<(String, String, String)> {
    let fields: Vec<String> = bytes
        .split(|b| *b == 0)
        .map(|f| String::from_utf8_lossy(f).into_owned())
        .collect();
    fields
        .chunks(3)
        .filter(|c| c.len() == 3)
        .map(|c| (c[0].clone(), c[1].clone(), c[2].clone()))
        .collect()
}

/// NUL-separated paths, such as `--name-only -z`.
pub(crate) fn paths(bytes: &[u8]) -> Result<Vec<String>, GitError> {
    bytes
        .split(|b| *b == 0)
        .filter(|p| !p.is_empty())
        .map(|p| {
            std::str::from_utf8(p)
                .map(str::to_owned)
                .map_err(|_| GitError::NotUtf8Path)
        })
        .collect()
}

/// A remote's URL, as far as the core needs it.
#[derive(Clone, Debug, PartialEq, Eq)]
pub(crate) enum RemoteUrl {
    Ssh {
        user: Option<String>,
        host: String,
        port: Option<u16>,
        path: String,
        /// `host:path` rather than `ssh://host/path`.
        scp: bool,
    },
    /// `https://[user@]host[:port]/path`. A plain `http://` URL is
    /// [`RemoteUrl::Other`]: a token never goes over it.
    Https {
        user: Option<String>,
        host: String,
        port: Option<u16>,
        path: String,
    },
    Local,
    Other,
}

/// The schemes of an SSH URL that git takes.
const SSH_SCHEMES: [&str; 3] = ["ssh://", "git+ssh://", "ssh+git://"];

/// An SSH URL with a password after the user name, such as
/// `ssh://ann:secret@host/path`. SSH never takes a password from a URL:
/// git would hand `ann:secret` to `ssh` as the user name, and an error
/// would show it.
pub(crate) fn ssh_password(url: &str) -> bool {
    let lower = url.to_ascii_lowercase();
    SSH_SCHEMES
        .iter()
        .find(|scheme| lower.starts_with(**scheme))
        .is_some_and(|scheme| {
            let rest = &url[scheme.len()..];
            let authority = &rest[..rest.find('/').unwrap_or(rest.len())];
            authority
                .rsplit_once('@')
                .is_some_and(|(user, _)| user.contains(':'))
        })
}

impl RemoteUrl {
    /// Reads `url` as git does, as far as the host and port that `ssh`
    /// gets. A URL that git could read another way than Leyline is
    /// [`RemoteUrl::Other`]: the host that the person confirms must be
    /// the one git connects to (ADR 0025, section 2).
    pub(crate) fn parse(url: &str) -> RemoteUrl {
        let lower = url.to_ascii_lowercase();
        for scheme in SSH_SCHEMES {
            if lower.starts_with(scheme) {
                return ssh_url(&url[scheme.len()..]).unwrap_or(RemoteUrl::Other);
            }
        }
        if lower.starts_with("https://") {
            return https_url(&url["https://".len()..]).unwrap_or(RemoteUrl::Other);
        }
        if lower.starts_with("http://") {
            return RemoteUrl::Other;
        }
        if lower.starts_with("file://") || url.starts_with('/') || url.starts_with('.') {
            return RemoteUrl::Local;
        }
        if url.contains("://") || url.contains("::") {
            return RemoteUrl::Other;
        }
        // `[user@]host:path`, where no `/` comes before the first `:`.
        match url.find(':') {
            Some(colon) if !url[..colon].contains('/') && colon > 0 => {
                let (login, path) = (&url[..colon], &url[colon + 1..]);
                // Git reads brackets in this form its own way: in
                // `[a:b@c]:path` it connects to `c`, and in `[host:2222]:path`
                // it uses port 2222. Leyline refuses them here; an IPv6
                // address fits `ssh://[address]:port/path`.
                if login.contains(['[', ']']) {
                    return RemoteUrl::Other;
                }
                let (user, host) = match login.rsplit_once('@') {
                    Some((u, h)) => (Some(u), h),
                    None => (None, login),
                };
                if path.is_empty() || !good_host(host, false) || !user.is_none_or(good_user) {
                    return RemoteUrl::Other;
                }
                RemoteUrl::Ssh {
                    user: user.map(str::to_owned),
                    host: host.to_owned(),
                    port: None,
                    path: path.to_owned(),
                    scp: true,
                }
            }
            _ => RemoteUrl::Local,
        }
    }

    /// The URL without a user name or password, for people to read.
    pub(crate) fn shown(&self, original: &str) -> String {
        match self {
            RemoteUrl::Ssh {
                host,
                port,
                path,
                scp: true,
                ..
            } => {
                let _ = port;
                format!("{}:{path}", bracket(host))
            }
            RemoteUrl::Ssh {
                host, port, path, ..
            } => match port {
                Some(port) => format!("ssh://{}:{port}{path}", bracket(host)),
                None => format!("ssh://{}{path}", bracket(host)),
            },
            RemoteUrl::Https {
                host, port, path, ..
            } => match port {
                Some(port) => format!("https://{}:{port}{path}", bracket(host)),
                None => format!("https://{}{path}", bracket(host)),
            },
            _ => original.to_owned(),
        }
    }
}

fn bracket(host: &str) -> String {
    if host.contains(':') {
        format!("[{host}]")
    } else {
        host.to_owned()
    }
}

/// A host name or address that git passes to `ssh` as it is written. A
/// `:` only inside brackets, for an IPv6 address; never `%`, which git
/// decodes in an `ssh://` URL.
fn good_host(host: &str, bracketed: bool) -> bool {
    !host.is_empty()
        && !host.starts_with('-')
        && host.chars().all(|c| {
            c.is_ascii_alphanumeric() || matches!(c, '.' | '-' | '_') || (bracketed && c == ':')
        })
}

/// A user name that `ssh` gets as it is written: letters, digits, `.`, `_`
/// and `-`. No `:` (a password), `@`, `[`, `%` (which git decodes), or
/// anything a `%r` in a person's own `ProxyCommand` would give the shell.
fn good_user(user: &str) -> bool {
    !user.is_empty()
        && !user.starts_with('-')
        && user
            .chars()
            .all(|c| c.is_ascii_alphanumeric() || matches!(c, '.' | '-' | '_'))
}

/// An HTTPS URL with a password after the user name, such as
/// `https://ann:secret@host/path`. A token is never read from a URL: it
/// would be kept in `.git/config`, shown in errors and sent to whatever
/// host the URL names.
pub(crate) fn https_password(url: &str) -> bool {
    let lower = url.to_ascii_lowercase();
    lower.strip_prefix("https://").is_some_and(|_| {
        let rest = &url["https://".len()..];
        let authority = &rest[..rest.find('/').unwrap_or(rest.len())];
        authority
            .rsplit_once('@')
            .is_some_and(|(user, _)| user.contains(':'))
    })
}

/// What follows `https://`: `[user@]host[:port]/path`, in the plain forms
/// only. No query or fragment, no space or control character, no
/// backslash, and no password.
fn https_url(rest: &str) -> Option<RemoteUrl> {
    let slash = rest.find('/')?;
    let (authority, path) = (&rest[..slash], &rest[slash..]);
    if path.len() <= 1
        || path
            .chars()
            .any(|c| c.is_control() || c.is_whitespace() || matches!(c, '?' | '#' | '\\'))
    {
        return None;
    }
    let (user, hostport) = match authority.rsplit_once('@') {
        Some((u, h)) => (Some(u), h),
        None => (None, authority),
    };
    if !user.is_none_or(good_user) {
        return None;
    }
    let (host, port, bracketed) = if let Some(inner) = hostport.strip_prefix('[') {
        let (host, after) = inner.split_once(']')?;
        let port = match after.strip_prefix(':') {
            Some(p) if !p.is_empty() => Some(p.parse::<u16>().ok()?),
            Some(_) => None,
            None if after.is_empty() => None,
            None => return None,
        };
        (host, port, true)
    } else {
        match hostport.rsplit_once(':') {
            Some((h, p)) if !p.is_empty() => (h, Some(p.parse::<u16>().ok()?), false),
            Some((h, _)) => (h, None, false),
            None => (hostport, None, false),
        }
    };
    if !good_host(host, bracketed) || port == Some(0) {
        return None;
    }
    Some(RemoteUrl::Https {
        user: user.map(str::to_owned),
        host: host.to_ascii_lowercase(),
        port,
        path: path.to_owned(),
    })
}

fn ssh_url(rest: &str) -> Option<RemoteUrl> {
    let slash = rest.find('/')?;
    let (authority, path) = (&rest[..slash], &rest[slash..]);
    let (user, hostport) = match authority.rsplit_once('@') {
        Some((u, h)) => (Some(u), h),
        None => (None, authority),
    };
    if !user.is_none_or(good_user) {
        return None;
    }
    let (host, port, bracketed) = if let Some(inner) = hostport.strip_prefix('[') {
        let (host, after) = inner.split_once(']')?;
        let port = match after.strip_prefix(':') {
            Some(p) if !p.is_empty() => Some(p.parse::<u16>().ok()?),
            Some(_) => None,
            None if after.is_empty() => None,
            None => return None,
        };
        (host, port, true)
    } else {
        match hostport.rsplit_once(':') {
            Some((h, p)) if !p.is_empty() => (h, Some(p.parse::<u16>().ok()?), false),
            Some((h, _)) => (h, None, false),
            None => (hostport, None, false),
        }
    };
    if !good_host(host, bracketed) || path.len() <= 1 {
        return None;
    }
    Some(RemoteUrl::Ssh {
        user: user.map(str::to_owned),
        host: host.to_owned(),
        port,
        path: path.to_owned(),
        scp: false,
    })
}
