//! The git part of local state (ADR 0025): the author of commits, and for
//! each remote URL the public key file it is bound to, the person's own
//! description of who reads it, and whether this computer pushed to it.
//!
//! It is plain data, never read from a workspace. A public key file is a
//! path that the person chose; the core reads only that file, and only to
//! check that it is a public key.

use std::collections::BTreeMap;
use std::fmt;

use serde::{Deserialize, Serialize};

/// The longest author name or e-mail address, in bytes.
pub const MAX_GIT_AUTHOR: usize = 256;

/// The longest description of a remote's audience, in bytes.
pub const MAX_GIT_AUDIENCE: usize = 2000;

/// The longest path of a public key file, in bytes.
pub const MAX_GIT_KEY_PATH: usize = 4096;

/// The git part of one workspace's local state.
#[derive(Clone, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct GitLocal {
    /// The name and e-mail address that commits from this computer carry.
    /// Without them there is no commit (ADR 0025, section 4).
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub author: Option<GitAuthor>,
    /// What this computer keeps for each remote, by its URL exactly as
    /// `.git/config` has it. A remote whose URL changed is a new entry, so
    /// its key must be bound again.
    #[serde(default, skip_serializing_if = "BTreeMap::is_empty")]
    pub remotes: BTreeMap<String, GitRemoteLocal>,
}

impl GitLocal {
    /// Whether nothing is set.
    #[must_use]
    pub fn is_empty(&self) -> bool {
        self.author.is_none() && self.remotes.is_empty()
    }

    /// Sets the author.
    ///
    /// # Errors
    ///
    /// An author that [`GitAuthor::check`] refuses; nothing changes.
    pub fn set_author(&mut self, author: GitAuthor) -> Result<(), GitLocalProblem> {
        author.check()?;
        self.author = Some(author);
        Ok(())
    }

    /// Binds the remote at `url` to the public key file `key_file`, which
    /// the person chose. Only the path is kept.
    ///
    /// # Errors
    ///
    /// An empty, relative or too long path, a control character, or a path
    /// that does not end in `.pub`; nothing changes.
    pub fn bind_key(&mut self, url: &str, key_file: &str) -> Result<(), GitLocalProblem> {
        check_url(url)?;
        check_key_path(key_file)?;
        self.remotes.entry(url.to_owned()).or_default().key_file = Some(key_file.to_owned());
        Ok(())
    }

    /// Removes the key binding of `url`.
    pub fn unbind_key(&mut self, url: &str) {
        if let Some(remote) = self.remotes.get_mut(url) {
            remote.key_file = None;
        }
        self.prune(url);
    }

    /// Sets or clears the person's description of who reads `url`.
    ///
    /// # Errors
    ///
    /// A text over [`MAX_GIT_AUDIENCE`] bytes, or with control characters
    /// other than line breaks and tabs; nothing changes.
    pub fn set_audience(&mut self, url: &str, text: Option<&str>) -> Result<(), GitLocalProblem> {
        check_url(url)?;
        let text = text.map(str::trim).filter(|t| !t.is_empty());
        if let Some(text) = text
            && (text.len() > MAX_GIT_AUDIENCE
                || text
                    .chars()
                    .any(|c| c.is_control() && c != '\n' && c != '\t'))
        {
            return Err(GitLocalProblem::BadAudience);
        }
        self.remotes.entry(url.to_owned()).or_default().audience = text.map(str::to_owned);
        self.prune(url);
        Ok(())
    }

    /// Remembers that this computer pushed to `url`, after a push that
    /// succeeded.
    pub fn record_push(&mut self, url: &str) {
        if check_url(url).is_ok() {
            self.remotes.entry(url.to_owned()).or_default().pushed = true;
        }
    }

    /// Whether this computer pushed to `url` before.
    #[must_use]
    pub fn pushed_before(&self, url: &str) -> bool {
        self.remotes.get(url).is_some_and(|r| r.pushed)
    }

    /// The public key file bound to `url`, if one is.
    #[must_use]
    pub fn key_file(&self, url: &str) -> Option<&str> {
        self.remotes.get(url)?.key_file.as_deref()
    }

    /// The person's description of who reads `url`, if they wrote one.
    #[must_use]
    pub fn audience(&self, url: &str) -> Option<&str> {
        self.remotes.get(url)?.audience.as_deref()
    }

    /// The same, carried to a new place: key bindings are dropped, so each
    /// is confirmed again, as every other binding is; the author, the
    /// descriptions and pushes stay.
    pub(crate) fn carried(&mut self) {
        let urls: Vec<String> = self.remotes.keys().cloned().collect();
        for url in urls {
            self.unbind_key(&url);
        }
    }

    fn prune(&mut self, url: &str) {
        if self
            .remotes
            .get(url)
            .is_some_and(|r| *r == GitRemoteLocal::default())
        {
            self.remotes.remove(url);
        }
    }

    /// Checks a stored value as the setters would.
    pub(crate) fn valid(&self) -> bool {
        self.author.as_ref().is_none_or(|a| a.check().is_ok())
            && self.remotes.iter().all(|(url, remote)| {
                check_url(url).is_ok()
                    && remote
                        .key_file
                        .as_deref()
                        .is_none_or(|k| check_key_path(k).is_ok())
                    && remote
                        .audience
                        .as_deref()
                        .is_none_or(|a| a.len() <= MAX_GIT_AUDIENCE)
            })
    }
}

/// What this computer keeps for one remote URL.
#[derive(Clone, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct GitRemoteLocal {
    /// The public key file of the key that SSH offers to this remote, and
    /// no other (`IdentitiesOnly`). The private key, if it is on disk, is
    /// never read by Leyline.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub key_file: Option<String>,
    /// The person's own description of who reads this remote.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub audience: Option<String>,
    /// Whether this computer pushed to this URL before, from this
    /// workspace. A first push asks for a second confirmation.
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub pushed: bool,
}

/// The name and e-mail address of commits.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct GitAuthor {
    /// The name.
    pub name: String,
    /// The e-mail address.
    pub email: String,
}

impl GitAuthor {
    /// Checks the author as git would take it: a name and an address, each
    /// not empty, at most [`MAX_GIT_AUTHOR`] bytes, without control
    /// characters or `<` and `>`, and an address with `@`.
    ///
    /// # Errors
    ///
    /// [`GitLocalProblem::BadAuthor`].
    pub fn check(&self) -> Result<(), GitLocalProblem> {
        let good = |text: &str| {
            !text.trim().is_empty()
                && text.trim() == text
                && text.len() <= MAX_GIT_AUTHOR
                && !text.chars().any(|c| c.is_control() || c == '<' || c == '>')
        };
        if good(&self.name)
            && good(&self.email)
            && self.email.contains('@')
            && !self.email.contains(char::is_whitespace)
        {
            Ok(())
        } else {
            Err(GitLocalProblem::BadAuthor)
        }
    }
}

/// Why a git setting was refused.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[non_exhaustive]
pub enum GitLocalProblem {
    /// The author's name or address is empty or holds characters that a
    /// commit cannot.
    BadAuthor,
    /// The remote URL is empty, too long or holds control characters.
    BadUrl,
    /// The key file is not an absolute path to a `.pub` file.
    BadKeyFile,
    /// The description is too long or holds control characters.
    BadAudience,
}

impl fmt::Display for GitLocalProblem {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(match self {
            GitLocalProblem::BadAuthor => "the author needs a name and an e-mail address",
            GitLocalProblem::BadUrl => "the remote URL is not valid",
            GitLocalProblem::BadKeyFile => {
                "the key file must be an absolute path to a public key (.pub)"
            }
            GitLocalProblem::BadAudience => "the description is too long or not plain text",
        })
    }
}

impl std::error::Error for GitLocalProblem {}

fn check_url(url: &str) -> Result<(), GitLocalProblem> {
    if url.is_empty() || url.len() > MAX_GIT_KEY_PATH || url.chars().any(char::is_control) {
        return Err(GitLocalProblem::BadUrl);
    }
    Ok(())
}

fn check_key_path(path: &str) -> Result<(), GitLocalProblem> {
    if !path.starts_with('/')
        || path.len() > MAX_GIT_KEY_PATH
        || !std::path::Path::new(path)
            .extension()
            .is_some_and(|e| e.eq_ignore_ascii_case("pub"))
        || path.chars().any(|c| c.is_control() || c == '"')
    {
        return Err(GitLocalProblem::BadKeyFile);
    }
    Ok(())
}
