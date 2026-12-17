//! The token for a team remote over HTTPS (ADR 0033, section 10; ADR 0025,
//! section 3), shaped for the shell.
//!
//! The person enters a token in the native UI, and the shell calls
//! [`git_token_set`] with it. The token goes straight into the shell's
//! keychain, under the origin it is for (`https://host:port`), and nowhere
//! else: not into the workspace, local state, a log or an error. **No call
//! returns it.** [`git_token_kept`] says only whether one is there. When a
//! remote is reached, the core asks the keychain for the token of exactly
//! the remote's host and hands it to git once, through the askpass program
//! (`leyline-core`, `git_ops::https`).
//!
//! Leyline calls no hosting service's API: it cannot tell whether a token
//! is valid, has the right scope or has expired. Git's own refusal is what
//! the person sees.

use std::sync::Arc;

use leyline_core as core;
use leyline_sealed::Sealed;

use crate::git::GitFailure;
use crate::logins::KeychainStore;

/// The keychain service of the tokens. The account is the origin.
pub const GIT_TOKEN_SERVICE: &str = "Leyline git token";

/// The longest token, in bytes. Real tokens are far shorter.
pub const MAX_GIT_TOKEN: usize = 4096;

/// Where a token was kept: the origin that it is for, which the shell
/// shows ("Saved for example.com").
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct GitTokenHost {
    /// The host name or address, in lower case.
    pub host: String,
    /// The port: 443 unless the URL names another.
    pub port: u16,
}

/// The core's keeper of tokens, over the shell's keychain.
struct KeychainTokens(Arc<dyn KeychainStore>);

impl core::TokenKeeper for KeychainTokens {
    fn token(&self, host: &core::TokenHost) -> Option<Sealed> {
        let bytes = self
            .0
            .load(GIT_TOKEN_SERVICE.to_owned(), host.key())
            .ok()??;
        // The keychain has no delete: an empty item is a removed token.
        (!bytes.is_empty()).then(|| Sealed::from_vec(bytes))
    }
}

pub(crate) fn keeper(keychain: Arc<dyn KeychainStore>) -> Arc<dyn core::TokenKeeper> {
    Arc::new(KeychainTokens(keychain))
}

fn host_of(url: &str) -> Result<core::TokenHost, GitFailure> {
    core::TokenHost::of_url(url).ok_or_else(|| GitFailure::UnsupportedRemote {
        // The address as the person typed it, never with a password.
        url: url
            .split_once("://")
            .map_or_else(String::new, |(scheme, rest)| {
                let end = rest.find('/').unwrap_or(rest.len());
                let host = rest[..end]
                    .rsplit_once('@')
                    .map_or(&rest[..end], |(_, h)| h);
                format!("{scheme}://{host}")
            }),
    })
}

fn keychain_failure(error: &crate::logins::KeychainError) -> GitFailure {
    GitFailure::LocalState {
        message: error.to_string(),
    }
}

/// Keeps `token` in the keychain for the host of `url`, the address of a
/// remote over HTTPS. A token that is already kept for that host is
/// replaced. The token is a few visible characters without spaces: a
/// token pasted with a line break or a space is refused, and nothing is
/// kept.
///
/// # Errors
///
/// `UnsupportedRemote` for an address that is not `https://`, with a
/// password in it or otherwise unusable; `LocalState` for a token that is
/// empty, too long or not plain text, or when the keychain cannot be
/// written. No message holds the token.
#[uniffi::export]
#[allow(clippy::needless_pass_by_value)]
pub fn git_token_set(
    keychain: Arc<dyn KeychainStore>,
    url: String,
    token: String,
) -> Result<GitTokenHost, GitFailure> {
    // A password in the address, plain HTTP or another scheme is refused
    // with the address as git would read it, never with a credential.
    core::remote_view(&url)?;
    let host = host_of(&url)?;
    let plain = !token.is_empty()
        && token.len() <= MAX_GIT_TOKEN
        && token.bytes().all(|b| b.is_ascii_graphic());
    if !plain {
        return Err(GitFailure::LocalState {
            message: "a token is visible characters without spaces or line breaks".to_owned(),
        });
    }
    keychain
        .save(
            GIT_TOKEN_SERVICE.to_owned(),
            host.key(),
            format!("Leyline: token for git over HTTPS at {}", host.key()),
            token.into_bytes(),
        )
        .map_err(|e| keychain_failure(&e))?;
    Ok(GitTokenHost {
        host: host.host,
        port: host.port,
    })
}

/// Whether a token is kept for the host of `url`. Never the token.
///
/// # Errors
///
/// `UnsupportedRemote` for an address that is not `https://`;
/// `LocalState` if the keychain cannot be read.
#[uniffi::export]
#[allow(clippy::needless_pass_by_value)]
pub fn git_token_kept(keychain: Arc<dyn KeychainStore>, url: String) -> Result<bool, GitFailure> {
    let host = host_of(&url)?;
    let kept = keychain
        .load(GIT_TOKEN_SERVICE.to_owned(), host.key())
        .map_err(|e| keychain_failure(&e))?;
    Ok(kept.is_some_and(|bytes| !bytes.is_empty()))
}

/// Removes the token kept for the host of `url`: the keychain item is
/// emptied (the keychain trait has no delete), and the core treats an
/// empty item as no token. A shell may delete the item as well.
///
/// # Errors
///
/// `UnsupportedRemote` for an address that is not `https://`;
/// `LocalState` if the keychain cannot be written.
#[uniffi::export]
#[allow(clippy::needless_pass_by_value)]
pub fn git_token_clear(keychain: Arc<dyn KeychainStore>, url: String) -> Result<(), GitFailure> {
    let host = host_of(&url)?;
    keychain
        .save(
            GIT_TOKEN_SERVICE.to_owned(),
            host.key(),
            format!("Leyline: token for git over HTTPS at {}", host.key()),
            Vec::new(),
        )
        .map_err(|e| keychain_failure(&e))
}
