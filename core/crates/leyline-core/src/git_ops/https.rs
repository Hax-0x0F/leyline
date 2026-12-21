//! A token for a team remote over HTTPS (ADR 0033, section 10; ADR 0025,
//! section 3).
//!
//! The person enters a token in the native UI. The shell keeps it in the
//! keychain, under the host it is for, and gives the core a
//! [`TokenKeeper`] that reads it back. The core never stores it: it asks
//! the keeper for the token of exactly the host of the remote's URL, seals
//! it, and hands it **once** to git's askpass program over a private socket
//! ([`leyline_helpers::askpass`]), as the SSH password is. Git runs with an
//! empty list of credential helpers, so it keeps nothing, and with the one
//! protocol `https`.
//!
//! No `~/.netrc` entry goes instead of the token: `HOME` of the call is
//! `/dev/null`.
//!
//! The token reaches git only for one host, by four separate checks:
//!
//! 1. the keeper is asked for the host of the URL that git is given, and
//!    answers only for a token kept under that host;
//! 2. the helper (`leyline-askpass`, git mode) answers a prompt only when
//!    it names exactly that host over HTTPS, so another host after a
//!    redirect, or a look-alike, gets nothing and the socket stays unused;
//! 3. git follows no redirect (`http.followRedirects=false`);
//! 4. a plain `http://` URL is not an HTTPS remote at all.
//!
//! The token is never an argument, an environment value, a file or part of
//! a URL, and the core never holds it as text: [`Sealed`] has no accessor.
//! An error carries git's own words, which never hold a credential. Leyline
//! calls no hosting service's API: the only thing it does with a token is
//! to hand it to git for the remote the person set up.

use std::fmt;
use std::path::PathBuf;
use std::sync::Arc;

use leyline_helpers::askpass::{AskpassHandoff, DEFAULT_WAIT, SOCKET_ENV};
use leyline_sealed::{Delivery, PermitIssuer, Sealed, TargetId};
use sha2::{Digest, Sha256};

use super::GitError;
use super::parse::RemoteUrl;

/// The user name sent with a token when the remote's URL has none. Hosts
/// that take a token as the password accept any name.
pub const DEFAULT_TOKEN_USER: &str = "git";

/// The host a token is kept for: lower case, with the port that the URL
/// names, or 443.
#[derive(Clone, Debug, PartialEq, Eq, PartialOrd, Ord, Hash)]
pub struct TokenHost {
    /// The host name or address, in lower case.
    pub host: String,
    /// The port: 443 unless the URL names another.
    pub port: u16,
}

impl TokenHost {
    /// The host of a remote's URL, if it is an HTTPS remote.
    #[must_use]
    pub fn of_url(url: &str) -> Option<TokenHost> {
        match RemoteUrl::parse(url) {
            RemoteUrl::Https { host, port, .. } => Some(TokenHost {
                host,
                port: port.unwrap_or(443),
            }),
            _ => None,
        }
    }

    /// The name under which a keychain keeps the token: the scheme, host
    /// and port, so a token is found for exactly one origin.
    #[must_use]
    pub fn key(&self) -> String {
        format!("https://{}:{}", self.host, self.port)
    }
}

/// Where the tokens are kept: the platform keychain, which the shell
/// supplies. The core asks for one token at a time, by host.
pub trait TokenKeeper: Send + Sync {
    /// The token kept for exactly this host and port, if there is one. A
    /// keeper never answers for another host, whatever it holds.
    fn token(&self, host: &TokenHost) -> Option<Sealed>;
}

/// What a workspace needs to reach an HTTPS remote: the askpass program,
/// the folder for its private socket, and the keeper of the tokens.
#[derive(Clone)]
pub struct HttpsAccess {
    askpass: PathBuf,
    parent: PathBuf,
    keeper: Arc<dyn TokenKeeper>,
}

impl fmt::Debug for HttpsAccess {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("HttpsAccess")
            .field("askpass", &self.askpass)
            .field("parent", &self.parent)
            .finish_non_exhaustive()
    }
}

impl HttpsAccess {
    /// `askpass` is the absolute path of `leyline-askpass` inside the app,
    /// `parent` an absolute folder of this user's own for the socket (the
    /// temporary folder), and `keeper` reads the tokens.
    ///
    /// # Errors
    ///
    /// [`GitError::BadSetting`] if a path is not absolute or not text.
    pub fn new(
        askpass: PathBuf,
        parent: PathBuf,
        keeper: Arc<dyn TokenKeeper>,
    ) -> Result<HttpsAccess, GitError> {
        if !askpass.is_absolute()
            || !parent.is_absolute()
            || askpass.to_str().is_none()
            || parent.to_str().is_none()
        {
            return Err(GitError::BadSetting);
        }
        Ok(HttpsAccess {
            askpass,
            parent,
            keeper,
        })
    }
}

/// How one call reaches its HTTPS remote: made when the URL is read, and
/// started for each call that reaches the remote.
#[derive(Clone, Debug)]
pub(crate) struct HttpsPlan {
    access: HttpsAccess,
    host: TokenHost,
    /// `host` or `host:port`, as in the URL; what the helper compares with
    /// git's prompt.
    authority: String,
    user: String,
}

/// A token on its way to git for one call.
pub(crate) struct Grant {
    handoff: AskpassHandoff,
    issuer: PermitIssuer,
    /// The variables of the call: the helper, its socket, the one host,
    /// the user name and the one protocol. None is secret.
    pub(crate) env: Vec<(String, String)>,
}

impl HttpsPlan {
    pub(crate) fn new(access: &HttpsAccess, url: &RemoteUrl) -> Option<HttpsPlan> {
        let RemoteUrl::Https {
            user, host, port, ..
        } = url
        else {
            return None;
        };
        let authority = match port {
            Some(port) if host.contains(':') => format!("[{host}]:{port}"),
            Some(port) => format!("{host}:{port}"),
            None if host.contains(':') => format!("[{host}]"),
            None => host.clone(),
        };
        Some(HttpsPlan {
            access: access.clone(),
            host: TokenHost {
                host: host.clone(),
                port: port.unwrap_or(443),
            },
            authority,
            user: user
                .clone()
                .unwrap_or_else(|| DEFAULT_TOKEN_USER.to_owned()),
        })
    }

    /// Takes the token from the keeper and starts the one handoff for it.
    ///
    /// # Errors
    ///
    /// [`GitError::NotBound`] without a token for this host, and
    /// [`GitError::Program`] if the socket cannot be made.
    pub(crate) fn start(&self, shown: &str) -> Result<Grant, GitError> {
        let token = self
            .access
            .keeper
            .token(&self.host)
            .ok_or_else(|| GitError::NotBound {
                url: shown.to_owned(),
            })?;
        let target = target_of(&self.host);
        let mut issuer = PermitIssuer::new();
        let delivery = Delivery::seal(issuer.issue(target), token);
        let handoff = AskpassHandoff::start(&self.access.parent, target, delivery, DEFAULT_WAIT)
            .map_err(|e| GitError::Program {
                message: format!("the token could not be handed to git: {}", e.kind),
            })?;
        let text = |p: &std::path::Path| p.to_str().unwrap_or_default().to_owned();
        let env = vec![
            ("GIT_ASKPASS".to_owned(), text(&self.access.askpass)),
            (SOCKET_ENV.to_owned(), text(handoff.socket_path())),
            (
                "LEYLINE_ASKPASS_GIT_HOST".to_owned(),
                self.authority.clone(),
            ),
            ("LEYLINE_ASKPASS_GIT_USER".to_owned(), self.user.clone()),
            // git lets libcurl use `~/.netrc`, and an entry there for the
            // host would go instead of the token. Without `HOME`, or with
            // an empty one, libcurl looks up the home folder itself.
            // Nothing is below `/dev/null`, so there is no such file.
            ("HOME".to_owned(), "/dev/null".to_owned()),
            // The one protocol of this call: git follows nothing else.
            ("GIT_ALLOW_PROTOCOL".to_owned(), "https".to_owned()),
        ];
        Ok(Grant {
            handoff,
            issuer,
            env,
        })
    }
}

impl Grant {
    /// Ends the handoff: if git never asked, the token is cleared.
    pub(crate) fn finish(self) {
        let Grant {
            handoff,
            mut issuer,
            ..
        } = self;
        let _ = issuer.settle(handoff.finish());
    }
}

/// The target of a delivery: a digest of the scheme, host and port, so a
/// delivery for one host can never be taken for another.
fn target_of(host: &TokenHost) -> TargetId {
    let mut hash = Sha256::new();
    hash.update(b"leyline git token\0https\0");
    hash.update(host.host.as_bytes());
    hash.update(b"\0");
    hash.update(host.port.to_string().as_bytes());
    TargetId::from_digest(hash.finalize().into())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_host_of_a_url_is_the_key_of_its_token() {
        let host = TokenHost::of_url("https://Example.com/team/x.git").expect("https");
        assert_eq!(host.key(), "https://example.com:443");
        assert_eq!(
            TokenHost::of_url("https://ann@example.com:8443/x.git")
                .expect("https")
                .key(),
            "https://example.com:8443"
        );
        for url in [
            "http://example.com/x.git",
            "ssh://example.com/x.git",
            "git@example.com:x.git",
            "/srv/x.git",
        ] {
            assert_eq!(TokenHost::of_url(url), None, "{url}");
        }
    }

    #[test]
    fn two_hosts_are_two_targets() {
        let host = |h: &str, port| TokenHost {
            host: h.to_owned(),
            port,
        };
        assert_eq!(
            target_of(&host("example.com", 443)),
            target_of(&host("example.com", 443))
        );
        assert_ne!(
            target_of(&host("example.com", 443)),
            target_of(&host("example.org", 443))
        );
        assert_ne!(
            target_of(&host("example.com", 443)),
            target_of(&host("example.com", 8443))
        );
    }
}
