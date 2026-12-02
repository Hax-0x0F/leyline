//! Bindings: the exact use that a person confirmed for a secret, key,
//! certificate or ticket (ADR 0004).
//!
//! The first use of a secret asks the person to bind it to its exact use.
//! The binding is kept locally, and **if any part changes, Leyline asks again
//! before it reads the secret or uses the key, certificate or ticket**.
//! Pulled data can never renew a binding: a [`Binding`] is built from what
//! Leyline is about to do, and compared with the ones the person confirmed.
//!
//! This module only describes bindings and compares them. Deciding when to
//! build one, and keeping confirmed ones, belong to the choice of logins and
//! to local state.

use std::fmt;

use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};

use crate::model::{Id, LoginMethod, Protocol, SecretRef};

/// Every part of one exact use of a secret, key, certificate or ticket.
///
/// Two bindings are the same use only if every field is equal. A field that
/// is not known yet, such as the route before routes are checked, is `None`
/// on both sides; once it is known, every older binding differs and asks
/// again, which is the safe direction.
#[derive(Clone, Debug, PartialEq, Eq, PartialOrd, Ord, Hash, Serialize, Deserialize)]
pub struct Binding {
    /// The workspace: its id, how it is kept, and where this computer opened
    /// it.
    pub workspace: WorkspacePlace,
    /// The resource.
    pub resource: Id,
    /// The access entry of the resource.
    pub access: String,
    /// The protocol of the access entry.
    pub protocol: Protocol,
    /// The address that the connection goes to, after the route check: a
    /// host name or an IP address.
    pub address: String,
    /// The port that the connection goes to. The core never fills in a
    /// default: this is the port the program will actually use.
    pub port: u16,
    /// The route, by id, if one was checked.
    pub route: Option<Id>,
    /// The VPN peer that the route check confirmed, if any.
    pub peer: Option<Peer>,
    /// The identity of the target that the person confirmed, or that it has
    /// none that can be verified.
    pub identity: TargetIdentity,
    /// The user name of the account on the target.
    pub account: String,
    /// The one login method.
    pub method: LoginMethod,
    /// What is used: a vault item, a key, a certificate or a ticket.
    pub credential: Credential,
    /// The local slot that the credential was mapped from, if any. What the
    /// slot points to is the credential, so a new mapping changes the
    /// credential and asks again.
    pub slot: Option<String>,
    /// Logging in, or the account's password for `sudo`.
    pub purpose: Purpose,
    /// Whether the access entry or the account is emergency access.
    pub emergency: bool,
}

/// A workspace as one computer opened it.
#[derive(Clone, Debug, PartialEq, Eq, PartialOrd, Ord, Hash, Serialize, Deserialize)]
pub struct WorkspacePlace {
    /// The workspace id from `leyline.yml`.
    pub id: Id,
    /// How the workspace is kept.
    pub mode: WorkspaceMode,
    /// Where this computer opened it, as the shell names it, for example a
    /// folder path.
    pub location: String,
}

/// How a workspace is kept.
#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord, Hash, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum WorkspaceMode {
    /// A folder.
    Folder,
    /// A git working tree.
    Git,
    /// A `.leyline` file.
    Archive,
}

/// A VPN peer that a route check confirmed.
#[derive(Clone, Debug, PartialEq, Eq, PartialOrd, Ord, Hash, Serialize, Deserialize)]
#[serde(tag = "vpn", rename_all = "lowercase")]
pub enum Peer {
    /// A `WireGuard` peer, by its public key.
    Wireguard {
        /// The peer's public key.
        key: String,
    },
    /// A `NetBird` peer, by its network and public key.
    Netbird {
        /// The `NetBird` network id.
        network: String,
        /// The peer's public key.
        key: String,
    },
}

/// The identity of a target, as the person confirmed it.
#[derive(Clone, Debug, PartialEq, Eq, PartialOrd, Ord, Hash, Serialize, Deserialize)]
#[serde(tag = "kind", rename_all = "kebab-case")]
pub enum TargetIdentity {
    /// An SSH host key, by its fingerprint.
    SshHostKey {
        /// `SHA256:` and the base64 fingerprint.
        fingerprint: String,
    },
    /// A TLS public key, by the hash of its SPKI.
    TlsSpki {
        /// The hash, as the data model writes it.
        hash: String,
    },
    /// No identity that can be verified, such as plain HTTP or `WinBox`. A
    /// secret is used here only after the warning and consent of ADR 0004.
    NotVerifiable,
}

/// What a binding allows to be used.
#[derive(Clone, Debug, PartialEq, Eq, PartialOrd, Ord, Hash, Serialize, Deserialize)]
#[serde(tag = "kind", rename_all = "kebab-case")]
pub enum Credential {
    /// A secret in a vault.
    Vault {
        /// The item or entry, and its field.
        item: VaultItem,
    },
    /// An SSH key, by its public key fingerprint.
    Key {
        /// `SHA256:` and the base64 fingerprint.
        fingerprint: String,
    },
    /// An SSH user certificate, by the identity that the person chose.
    Certificate(CertificateIdentity),
    /// A Kerberos ticket.
    Ticket {
        /// The principal.
        principal: String,
        /// The ticket cache that the person chose.
        cache: String,
        /// The service name that the ticket is for.
        service: String,
    },
}

/// A secret reference to a vault item or entry: never a `local` slot, which
/// is mapped to an item before it is bound. The field is always written out,
/// with the provider's default when the reference has none, so a reference
/// with `field: Password` and one without a field are the same item.
#[derive(Clone, Debug, PartialEq, Eq, PartialOrd, Ord, Hash, Serialize, Deserialize)]
#[serde(try_from = "SecretRef", into = "SecretRef")]
pub struct VaultItem(SecretRef);

impl VaultItem {
    /// The reference, if it names a vault item or entry.
    ///
    /// # Errors
    ///
    /// A `local` slot, which must be mapped to an item first.
    pub fn new(reference: SecretRef) -> Result<VaultItem, NotAVaultItem> {
        let field = reference.field().map(str::to_owned);
        match reference {
            SecretRef::Local { .. } => Err(NotAVaultItem),
            SecretRef::Keepass {
                database, entry, ..
            } => Ok(VaultItem(SecretRef::Keepass {
                database,
                entry,
                field,
            })),
            SecretRef::Vaultwarden { item, .. } => {
                Ok(VaultItem(SecretRef::Vaultwarden { item, field }))
            }
        }
    }

    /// The reference.
    #[must_use]
    pub fn reference(&self) -> &SecretRef {
        &self.0
    }
}

impl TryFrom<SecretRef> for VaultItem {
    type Error = NotAVaultItem;

    fn try_from(reference: SecretRef) -> Result<VaultItem, NotAVaultItem> {
        VaultItem::new(reference)
    }
}

impl From<VaultItem> for SecretRef {
    fn from(item: VaultItem) -> SecretRef {
        item.0
    }
}

/// A `local` slot where a vault item or entry was needed.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct NotAVaultItem;

impl fmt::Display for NotAVaultItem {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str("a local slot must be mapped to a vault item before it is bound")
    }
}

impl std::error::Error for NotAVaultItem {}

/// The identity of an SSH user certificate that a person chose (ADR 0004).
/// A renewed certificate with a new key and serial number keeps it.
#[derive(Clone, Debug, PartialEq, Eq, PartialOrd, Ord, Hash, Serialize, Deserialize)]
pub struct CertificateIdentity {
    /// The fingerprint of the CA key.
    pub ca_fingerprint: String,
    /// The key id.
    pub key_id: String,
    /// The principals, in order.
    pub principals: Vec<String>,
    /// The critical options, as name and value, in order.
    pub critical_options: Vec<(String, String)>,
    /// The extensions, in order.
    pub extensions: Vec<String>,
}

/// What a secret is for.
#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord, Hash, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum Purpose {
    /// Logging in.
    Login,
    /// The account's password for `sudo`.
    Sudo,
}

/// One field of a [`Binding`], to say what changed.
#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord, Hash)]
pub enum BindingField {
    /// The workspace id.
    Workspace,
    /// How the workspace is kept.
    WorkspaceMode,
    /// Where the workspace was opened.
    WorkspaceLocation,
    /// The resource.
    Resource,
    /// The access entry.
    Access,
    /// The protocol.
    Protocol,
    /// The address.
    Address,
    /// The port.
    Port,
    /// The route.
    Route,
    /// The VPN peer.
    Peer,
    /// The target's identity.
    Identity,
    /// The account.
    Account,
    /// The login method.
    Method,
    /// The vault item, key, certificate or ticket.
    Credential,
    /// The local slot.
    Slot,
    /// Logging in or `sudo`.
    Purpose,
    /// The emergency mark.
    Emergency,
}

impl BindingField {
    /// Every field, in the order of [`Binding`].
    pub const ALL: [BindingField; 17] = [
        BindingField::Workspace,
        BindingField::WorkspaceMode,
        BindingField::WorkspaceLocation,
        BindingField::Resource,
        BindingField::Access,
        BindingField::Protocol,
        BindingField::Address,
        BindingField::Port,
        BindingField::Route,
        BindingField::Peer,
        BindingField::Identity,
        BindingField::Account,
        BindingField::Method,
        BindingField::Credential,
        BindingField::Slot,
        BindingField::Purpose,
        BindingField::Emergency,
    ];

    /// A stable name: `workspace`, `workspace-mode`, `address` and so on.
    #[must_use]
    pub fn as_str(self) -> &'static str {
        match self {
            BindingField::Workspace => "workspace",
            BindingField::WorkspaceMode => "workspace-mode",
            BindingField::WorkspaceLocation => "workspace-location",
            BindingField::Resource => "resource",
            BindingField::Access => "access",
            BindingField::Protocol => "protocol",
            BindingField::Address => "address",
            BindingField::Port => "port",
            BindingField::Route => "route",
            BindingField::Peer => "peer",
            BindingField::Identity => "identity",
            BindingField::Account => "account",
            BindingField::Method => "method",
            BindingField::Credential => "credential",
            BindingField::Slot => "slot",
            BindingField::Purpose => "purpose",
            BindingField::Emergency => "emergency",
        }
    }
}

impl fmt::Display for BindingField {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(self.as_str())
    }
}

/// A SHA-256 digest of a [`Binding`] in a canonical encoding. Equal
/// bindings have equal digests; any change to any field gives another one.
#[derive(Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Hash)]
pub struct BindingDigest([u8; 32]);

impl BindingDigest {
    /// The 32 bytes.
    #[must_use]
    pub fn bytes(&self) -> [u8; 32] {
        self.0
    }
}

impl fmt::Debug for BindingDigest {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str("BindingDigest(")?;
        for byte in &self.0 {
            write!(f, "{byte:02x}")?;
        }
        f.write_str(")")
    }
}

impl Binding {
    /// The fields in which `other` differs from this binding, in the order
    /// of [`BindingField::ALL`]. Empty when they are the same use.
    #[must_use]
    pub fn changed_fields(&self, other: &Binding) -> Vec<BindingField> {
        BindingField::ALL
            .into_iter()
            .filter(|&field| self.encode_field(field) != other.encode_field(field))
            .collect()
    }

    /// The digest of the canonical encoding of every field.
    #[must_use]
    pub fn digest(&self) -> BindingDigest {
        self.digest_without(None)
    }

    /// The target of a permit for this exact use in this state of the
    /// workspace: the digest and the workspace's generation, which a reload
    /// increases. A `sudo` binding and a login binding never share one,
    /// since the purpose is a bound field.
    #[cfg(feature = "vault")]
    #[must_use]
    pub fn target_id(&self, generation: u64) -> leyline_sealed::TargetId {
        crate::logins::permit_target(&self.digest().bytes(), generation)
    }

    /// The digest, leaving out one field. Only the tests' control uses a
    /// field here, to show that each field is part of the digest.
    fn digest_without(&self, left_out: Option<BindingField>) -> BindingDigest {
        let mut hash = Sha256::new();
        hash.update(ENCODING);
        for field in BindingField::ALL {
            if Some(field) == left_out {
                continue;
            }
            let bytes = self.encode_field(field);
            hash.update([field as u8]);
            hash.update((bytes.len() as u64).to_be_bytes());
            hash.update(&bytes);
        }
        BindingDigest(hash.finalize().into())
    }

    /// One field in the canonical encoding: every text, list and optional
    /// value is length-prefixed or tagged, so two different bindings never
    /// encode to the same bytes.
    fn encode_field(&self, field: BindingField) -> Vec<u8> {
        // Destructured without `..`, so a new field of `Binding` does not
        // compile until it is encoded here and listed in `BindingField`.
        let Binding {
            workspace:
                WorkspacePlace {
                    id: workspace_id,
                    mode,
                    location,
                },
            resource,
            access,
            protocol,
            address,
            port,
            route,
            peer,
            identity,
            account,
            method,
            credential,
            slot,
            purpose,
            emergency,
        } = self;
        let mut out = Encoder::default();
        match field {
            BindingField::Workspace => out.text(workspace_id.as_str()),
            BindingField::WorkspaceMode => out.tag(*mode as u8),
            BindingField::WorkspaceLocation => out.text(location),
            BindingField::Resource => out.text(resource.as_str()),
            BindingField::Access => out.text(access),
            BindingField::Protocol => out.text(protocol.as_str()),
            BindingField::Address => out.text(address),
            BindingField::Port => out.bytes(&port.to_be_bytes()),
            BindingField::Route => out.option(route.as_ref(), |out, id| out.text(id.as_str())),
            BindingField::Peer => out.option(peer.as_ref(), Encoder::peer),
            BindingField::Identity => out.identity(identity),
            BindingField::Account => out.text(account),
            BindingField::Method => out.text(method.as_str()),
            BindingField::Credential => out.credential(credential),
            BindingField::Slot => out.option(slot.as_deref(), Encoder::text),
            BindingField::Purpose => out.tag(*purpose as u8),
            BindingField::Emergency => out.tag(u8::from(*emergency)),
        }
        out.0
    }
}

/// Names the encoding, so a change to it never matches an older digest.
const ENCODING: &[u8] = b"leyline.binding/1\0";

/// Builds the canonical bytes of one field.
#[derive(Default)]
struct Encoder(Vec<u8>);

impl Encoder {
    fn tag(&mut self, tag: u8) {
        self.0.push(tag);
    }

    fn bytes(&mut self, bytes: &[u8]) {
        self.0
            .extend_from_slice(&(bytes.len() as u64).to_be_bytes());
        self.0.extend_from_slice(bytes);
    }

    fn text(&mut self, text: &str) {
        self.bytes(text.as_bytes());
    }

    fn list(&mut self, items: &[String]) {
        self.0
            .extend_from_slice(&(items.len() as u64).to_be_bytes());
        for item in items {
            self.text(item);
        }
    }

    fn option<T: ?Sized>(&mut self, value: Option<&T>, encode: impl FnOnce(&mut Encoder, &T)) {
        match value {
            None => self.tag(0),
            Some(value) => {
                self.tag(1);
                encode(self, value);
            }
        }
    }

    fn peer(&mut self, peer: &Peer) {
        match peer {
            Peer::Wireguard { key } => {
                self.tag(1);
                self.text(key);
            }
            Peer::Netbird { network, key } => {
                self.tag(2);
                self.text(network);
                self.text(key);
            }
        }
    }

    fn identity(&mut self, identity: &TargetIdentity) {
        match identity {
            TargetIdentity::SshHostKey { fingerprint } => {
                self.tag(1);
                self.text(fingerprint);
            }
            TargetIdentity::TlsSpki { hash } => {
                self.tag(2);
                self.text(hash);
            }
            TargetIdentity::NotVerifiable => self.tag(3),
        }
    }

    fn credential(&mut self, credential: &Credential) {
        match credential {
            Credential::Vault { item } => {
                self.tag(1);
                match item.reference() {
                    SecretRef::Keepass {
                        database, entry, ..
                    } => {
                        self.tag(1);
                        self.text(database);
                        self.text(entry.as_str());
                    }
                    SecretRef::Vaultwarden { item, .. } => {
                        self.tag(2);
                        self.text(item.as_str());
                    }
                    // `VaultItem` never holds a local slot.
                    SecretRef::Local { slot } => {
                        self.tag(3);
                        self.text(slot);
                    }
                }
                // `VaultItem` always writes the field out.
                self.option(item.reference().field(), Encoder::text);
            }
            Credential::Key { fingerprint } => {
                self.tag(2);
                self.text(fingerprint);
            }
            Credential::Certificate(CertificateIdentity {
                ca_fingerprint,
                key_id,
                principals,
                critical_options,
                extensions,
            }) => {
                self.tag(3);
                self.text(ca_fingerprint);
                self.text(key_id);
                self.list(principals);
                self.0
                    .extend_from_slice(&(critical_options.len() as u64).to_be_bytes());
                for (name, value) in critical_options {
                    self.text(name);
                    self.text(value);
                }
                self.list(extensions);
            }
            Credential::Ticket {
                principal,
                cache,
                service,
            } => {
                self.tag(4);
                self.text(principal);
                self.text(cache);
                self.text(service);
            }
        }
    }
}

#[cfg(test)]
mod tests;
