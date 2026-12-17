//! Typed workspace objects that follow schema v0.
//!
//! An object is built only from a file that passed schema v0, so code that
//! uses these types can rely on what the schema guarantees. Every field of
//! the file, including ones that the schema does not know, stays available
//! in [`crate::ObjectFile::raw`].

use std::collections::BTreeMap;
use std::fmt;

use serde::{Deserialize, Serialize};

/// The id of an object: a lowercase UUID.
#[derive(Clone, Debug, PartialEq, Eq, PartialOrd, Ord, Hash, Deserialize, Serialize)]
#[serde(transparent)]
pub struct Id(pub String);

impl Id {
    /// The id as text.
    #[must_use]
    pub fn as_str(&self) -> &str {
        &self.0
    }
}

impl fmt::Display for Id {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(&self.0)
    }
}

/// The kinds of object in schema v0.
#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord, Hash)]
pub enum Kind {
    /// `leyline.yml`.
    Workspace,
    /// `spaces/<space>/space.yml`.
    Space,
    /// A place inside a space.
    Location,
    /// An address range.
    Network,
    /// How targets are reached.
    Route,
    /// A device or a service.
    Resource,
    /// How to do something, in Markdown with front matter.
    Procedure,
    /// One change or problem in the history of a resource.
    Event,
}

impl Kind {
    /// Every kind.
    pub const ALL: [Kind; 8] = [
        Kind::Workspace,
        Kind::Space,
        Kind::Location,
        Kind::Network,
        Kind::Route,
        Kind::Resource,
        Kind::Procedure,
        Kind::Event,
    ];

    /// The `kind` value in a file.
    #[must_use]
    pub fn as_str(self) -> &'static str {
        match self {
            Kind::Workspace => "workspace",
            Kind::Space => "space",
            Kind::Location => "location",
            Kind::Network => "network",
            Kind::Route => "route",
            Kind::Resource => "resource",
            Kind::Procedure => "procedure",
            Kind::Event => "event",
        }
    }

    /// The kind for a `kind` value.
    #[must_use]
    pub fn parse(text: &str) -> Option<Kind> {
        Kind::ALL.into_iter().find(|kind| kind.as_str() == text)
    }
}

impl fmt::Display for Kind {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(self.as_str())
    }
}

/// A typed object.
#[derive(Clone, Debug, PartialEq)]
#[allow(missing_docs)]
pub enum Object {
    Workspace(Workspace),
    Space(Space),
    Location(Location),
    Network(Network),
    Route(Route),
    Resource(Resource),
    Procedure(Procedure),
    Event(Event),
}

impl Object {
    /// The kind of the object.
    #[must_use]
    pub fn kind(&self) -> Kind {
        match self {
            Object::Workspace(_) => Kind::Workspace,
            Object::Space(_) => Kind::Space,
            Object::Location(_) => Kind::Location,
            Object::Network(_) => Kind::Network,
            Object::Route(_) => Kind::Route,
            Object::Resource(_) => Kind::Resource,
            Object::Procedure(_) => Kind::Procedure,
            Object::Event(_) => Kind::Event,
        }
    }

    /// The id of the object.
    #[must_use]
    pub fn id(&self) -> &Id {
        match self {
            Object::Workspace(o) => &o.id,
            Object::Space(o) => &o.id,
            Object::Location(o) => &o.id,
            Object::Network(o) => &o.id,
            Object::Route(o) => &o.id,
            Object::Resource(o) => &o.id,
            Object::Procedure(o) => &o.id,
            Object::Event(o) => &o.id,
        }
    }

    pub(crate) fn from_value(
        kind: Kind,
        value: serde_json::Value,
    ) -> Result<Object, serde_json::Error> {
        Ok(match kind {
            Kind::Workspace => Object::Workspace(serde_json::from_value(value)?),
            Kind::Space => Object::Space(serde_json::from_value(value)?),
            Kind::Location => Object::Location(serde_json::from_value(value)?),
            Kind::Network => Object::Network(serde_json::from_value(value)?),
            Kind::Route => Object::Route(serde_json::from_value(value)?),
            Kind::Resource => Object::Resource(serde_json::from_value(value)?),
            Kind::Procedure => Object::Procedure(serde_json::from_value(value)?),
            Kind::Event => Object::Event(serde_json::from_value(value)?),
        })
    }
}

/// The colour of a space, a location or a resource: one of seven names that
/// each shell maps to its own system colours (ADR 0033). It has no meaning
/// and grants nothing.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash, Deserialize)]
#[serde(rename_all = "lowercase")]
#[allow(missing_docs)]
pub enum Colour {
    Red,
    Orange,
    Yellow,
    Green,
    Blue,
    Purple,
    Grey,
}

impl Colour {
    /// The seven colours, in the order a picker shows them.
    pub const ALL: [Colour; 7] = [
        Colour::Red,
        Colour::Orange,
        Colour::Yellow,
        Colour::Green,
        Colour::Blue,
        Colour::Purple,
        Colour::Grey,
    ];

    /// The `colour` value in a file.
    #[must_use]
    pub fn as_str(self) -> &'static str {
        match self {
            Colour::Red => "red",
            Colour::Orange => "orange",
            Colour::Yellow => "yellow",
            Colour::Green => "green",
            Colour::Blue => "blue",
            Colour::Purple => "purple",
            Colour::Grey => "grey",
        }
    }

    /// The colour with this name. A hex value, a capitalised name and any
    /// other name give `None`.
    #[must_use]
    pub fn parse(text: &str) -> Option<Colour> {
        Colour::ALL.into_iter().find(|c| c.as_str() == text)
    }
}

impl fmt::Display for Colour {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(self.as_str())
    }
}

/// One shared set of data.
#[derive(Clone, Debug, PartialEq, Deserialize)]
#[allow(missing_docs)]
pub struct Workspace {
    pub id: Id,
    pub name: String,
}

/// A separate area, such as a lab, a site or an organisation.
#[derive(Clone, Debug, PartialEq, Deserialize)]
#[allow(missing_docs)]
pub struct Space {
    pub id: Id,
    pub name: String,
    pub description: Option<String>,
    pub colour: Option<Colour>,
    #[serde(default)]
    pub tags: Vec<String>,
    pub defaults: Option<Defaults>,
}

/// A place inside a space.
#[derive(Clone, Debug, PartialEq, Deserialize)]
#[allow(missing_docs)]
pub struct Location {
    pub id: Id,
    pub name: String,
    pub description: Option<String>,
    pub colour: Option<Colour>,
    #[serde(default)]
    pub tags: Vec<String>,
    pub defaults: Option<Defaults>,
}

/// Values that access entries inherit, per protocol.
#[derive(Clone, Debug, Default, PartialEq, Deserialize)]
#[allow(missing_docs)]
pub struct Defaults {
    pub ssh: Option<ProtocolDefaults>,
    pub rdp: Option<ProtocolDefaults>,
    pub winbox: Option<ProtocolDefaults>,
    pub web: Option<RouteDefaults>,
    pub sftp: Option<RouteDefaults>,
    pub telnet: Option<RouteDefaults>,
    pub vnc: Option<RouteDefaults>,
}

/// Inherited values for `ssh`, `rdp` and `winbox`.
#[derive(Clone, Debug, Default, PartialEq, Deserialize)]
#[allow(missing_docs)]
pub struct ProtocolDefaults {
    pub login: Option<Login>,
    pub port: Option<u16>,
    pub route: Option<Id>,
}

/// Inherited values for `web`, `sftp`, `telnet` and `vnc`: only the route.
#[derive(Clone, Debug, Default, PartialEq, Deserialize)]
#[allow(missing_docs)]
pub struct RouteDefaults {
    pub route: Option<Id>,
}

/// An address range.
#[derive(Clone, Debug, PartialEq, Deserialize)]
#[allow(missing_docs)]
pub struct Network {
    pub id: Id,
    pub name: String,
    pub cidr: String,
    pub vlan: Option<u16>,
    pub location: Option<Id>,
    pub route: Option<Id>,
    #[serde(default)]
    pub tags: Vec<String>,
}

/// The type of a route.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Deserialize)]
#[serde(rename_all = "lowercase")]
#[allow(missing_docs)]
pub enum RouteType {
    Direct,
    Jump,
    External,
    Any,
}

/// How targets are reached. It describes a path and never starts one.
#[derive(Clone, Debug, PartialEq, Deserialize)]
#[allow(missing_docs)]
pub struct Route {
    pub id: Id,
    pub name: String,
    #[serde(rename = "type")]
    pub route_type: RouteType,
    pub jump: Option<Jump>,
    pub profile: Option<String>,
    pub expected: Option<ExpectedPath>,
    #[serde(default)]
    pub options: Vec<Id>,
}

/// The SSH access entry that a jump route passes through.
#[derive(Clone, Debug, PartialEq, Deserialize)]
#[allow(missing_docs)]
pub struct Jump {
    pub resource: Id,
    pub access: String,
    /// Only when the jump host is in another space of the same workspace.
    pub space: Option<Id>,
}

/// The VPN path that an external route expects. It never grants trust.
#[derive(Clone, Debug, PartialEq, Deserialize)]
#[serde(tag = "vpn", rename_all = "lowercase")]
#[allow(missing_docs)]
pub enum ExpectedPath {
    Wireguard {
        peers: Vec<String>,
    },
    Netbird {
        network: String,
        #[serde(default)]
        peers: Vec<String>,
    },
}

/// Whether a resource is a device or a service.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Deserialize)]
#[serde(rename_all = "lowercase")]
#[allow(missing_docs)]
pub enum ResourceType {
    Device,
    Service,
}

/// The status of a resource.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Deserialize)]
#[serde(rename_all = "lowercase")]
#[allow(missing_docs)]
pub enum Status {
    Discovered,
    #[default]
    Active,
    Planned,
    Retired,
}

/// A short value in `facts`, `intended` or an event change.
#[derive(Clone, Debug, PartialEq, Deserialize)]
#[serde(untagged)]
#[allow(missing_docs)]
pub enum FactValue {
    Text(String),
    Number(serde_json::Number),
    Bool(bool),
    List(Vec<String>),
}

/// A device or a service.
#[derive(Clone, Debug, PartialEq, Deserialize)]
#[allow(missing_docs)]
pub struct Resource {
    pub id: Id,
    pub name: String,
    #[serde(rename = "type")]
    pub resource_type: ResourceType,
    pub description: Option<String>,
    pub colour: Option<Colour>,
    pub category: Option<String>,
    pub platform: Option<String>,
    pub version: Option<String>,
    pub model: Option<String>,
    pub serial: Option<String>,
    #[serde(default)]
    pub macs: Vec<String>,
    #[serde(default)]
    pub facts: BTreeMap<String, FactValue>,
    #[serde(default)]
    pub intended: BTreeMap<String, FactValue>,
    #[serde(default)]
    pub status: Status,
    pub verified: Option<String>,
    #[serde(default)]
    pub evidence: Vec<Evidence>,
    pub location: Option<Id>,
    pub parent: Option<Id>,
    pub address: Option<String>,
    #[serde(default)]
    pub access: Vec<Access>,
    #[serde(default)]
    pub tags: Vec<String>,
    pub source: Option<Source>,
    #[serde(default)]
    pub links: Vec<Link>,
}

/// The protocol of an access entry.
#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord, Hash, Deserialize, Serialize)]
#[serde(rename_all = "lowercase")]
#[allow(missing_docs)]
pub enum Protocol {
    Web,
    Ssh,
    Sftp,
    Rdp,
    Winbox,
    Telnet,
    Vnc,
    Mcp,
}

impl Protocol {
    /// The `protocol` value in a file.
    #[must_use]
    pub fn as_str(self) -> &'static str {
        match self {
            Protocol::Web => "web",
            Protocol::Ssh => "ssh",
            Protocol::Sftp => "sftp",
            Protocol::Rdp => "rdp",
            Protocol::Winbox => "winbox",
            Protocol::Telnet => "telnet",
            Protocol::Vnc => "vnc",
            Protocol::Mcp => "mcp",
        }
    }
}

impl fmt::Display for Protocol {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(self.as_str())
    }
}

/// How a resource is reached.
#[derive(Clone, Debug, PartialEq, Deserialize)]
#[allow(missing_docs)]
pub struct Access {
    pub id: String,
    pub label: Option<String>,
    pub protocol: Protocol,
    pub host: Option<String>,
    pub port: Option<u16>,
    pub url: Option<String>,
    pub login: Option<Login>,
    pub route: Option<Id>,
    pub connector: Option<String>,
    pub identity: Option<Identity>,
    #[serde(default)]
    pub emergency: bool,
}

/// A suggested account and how to log in to it.
///
/// It serializes to the same form as in a workspace file, without the
/// fields that are not set, so local state can keep a login as it was read.
#[derive(Clone, Debug, PartialEq, Eq, PartialOrd, Ord, Hash, Deserialize, Serialize)]
#[serde(tag = "account", rename_all = "lowercase")]
#[allow(missing_docs)]
pub enum Login {
    /// Each person's own account, mapped locally through the slot.
    Personal {
        slot: String,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        method: Option<LoginMethod>,
    },
    /// One account that several people use.
    Shared {
        #[serde(default, skip_serializing_if = "Option::is_none")]
        user: Option<String>,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        secret: Option<SecretRef>,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        key: Option<KeyRef>,
    },
}

/// The one way to log in with SSH.
#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord, Hash, Deserialize, Serialize)]
#[serde(rename_all = "lowercase")]
#[allow(missing_docs)]
pub enum LoginMethod {
    Password,
    Key,
    Certificate,
    Kerberos,
}

impl LoginMethod {
    /// The `method` value in a file.
    #[must_use]
    pub fn as_str(self) -> &'static str {
        match self {
            LoginMethod::Password => "password",
            LoginMethod::Key => "key",
            LoginMethod::Certificate => "certificate",
            LoginMethod::Kerberos => "kerberos",
        }
    }
}

/// Where a password or token is kept. Never the value itself.
#[derive(Clone, Debug, PartialEq, Eq, PartialOrd, Ord, Hash, Deserialize, Serialize)]
#[serde(tag = "provider", rename_all = "lowercase")]
#[allow(missing_docs)]
pub enum SecretRef {
    Keepass {
        database: String,
        entry: Id,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        field: Option<String>,
    },
    Vaultwarden {
        item: Id,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        field: Option<String>,
    },
    Local {
        slot: String,
    },
}

impl SecretRef {
    /// The field of a KDBX entry when `field` is not set.
    pub const KEEPASS_DEFAULT_FIELD: &'static str = "Password";
    /// The field of a Vaultwarden item when `field` is not set.
    pub const VAULTWARDEN_DEFAULT_FIELD: &'static str = "password";

    /// The field of the vault item that holds the secret: `field` as
    /// written, or the provider's default (schema v0). `None` for a `local`
    /// slot, which each person maps to a whole item.
    #[must_use]
    pub fn field(&self) -> Option<&str> {
        match self {
            SecretRef::Keepass { field, .. } => {
                Some(field.as_deref().unwrap_or(Self::KEEPASS_DEFAULT_FIELD))
            }
            SecretRef::Vaultwarden { field, .. } => {
                Some(field.as_deref().unwrap_or(Self::VAULTWARDEN_DEFAULT_FIELD))
            }
            SecretRef::Local { .. } => None,
        }
    }
}

/// Which SSH key to use. Never the key itself.
#[derive(Clone, Debug, PartialEq, Eq, PartialOrd, Ord, Hash, Deserialize, Serialize)]
#[serde(tag = "provider", rename_all = "kebab-case")]
#[allow(missing_docs)]
pub enum KeyRef {
    SshAgent { fingerprint: String },
    Local { slot: String },
}

impl KeyRef {
    /// The public key fingerprint of an `ssh-agent` key, the same for
    /// everyone. `None` for a `local` slot, which each person maps.
    #[must_use]
    pub fn fingerprint(&self) -> Option<&str> {
        match self {
            KeyRef::SshAgent { fingerprint } => Some(fingerprint),
            KeyRef::Local { .. } => None,
        }
    }
}

/// Expected identity. It never grants trust.
#[derive(Clone, Debug, PartialEq, Deserialize)]
#[allow(missing_docs)]
pub struct Identity {
    #[serde(default)]
    pub ssh: Vec<String>,
    #[serde(default)]
    pub tls_spki: Vec<String>,
}

/// The system that owns a generated resource.
#[derive(Clone, Debug, PartialEq, Deserialize)]
#[allow(missing_docs)]
pub struct Source {
    pub system: String,
    pub key: String,
}

/// The relation of a link.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Deserialize)]
#[serde(rename_all = "kebab-case")]
#[allow(missing_docs)]
pub enum Relation {
    RunsOn,
    DependsOn,
    Related,
}

/// A link to a resource in another space, for information only.
#[derive(Clone, Debug, PartialEq, Deserialize)]
#[allow(missing_docs)]
pub struct Link {
    pub relation: Relation,
    pub space: Id,
    pub resource: Id,
}

/// What was seen, where and when.
#[derive(Clone, Debug, PartialEq, Deserialize)]
#[allow(missing_docs)]
pub struct Evidence {
    pub date: String,
    pub source: String,
    pub resource: Option<Id>,
    pub finding: String,
}

/// What a procedure says it does. It never grants access.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Deserialize)]
#[serde(rename_all = "lowercase")]
#[allow(missing_docs)]
pub enum Effect {
    Read,
    Change,
    Destructive,
}

/// The front matter of a procedure.
#[derive(Clone, Debug, PartialEq, Deserialize)]
#[allow(missing_docs)]
pub struct Procedure {
    pub id: Id,
    pub title: String,
    pub effect: Effect,
    pub owner: String,
    pub applies_to: Option<AppliesTo>,
    pub extends: Option<Id>,
    pub checked: Option<Checked>,
    #[serde(default)]
    pub sources: Vec<String>,
    #[serde(default)]
    pub tags: Vec<String>,
}

/// What a procedure applies to.
#[derive(Clone, Debug, PartialEq, Deserialize)]
#[allow(missing_docs)]
pub struct AppliesTo {
    #[serde(default)]
    pub platforms: Vec<String>,
    pub versions: Option<String>,
    #[serde(default)]
    pub resources: Vec<Id>,
    #[serde(default)]
    pub tags: Vec<String>,
}

/// When and where a procedure was last checked.
#[derive(Clone, Debug, PartialEq, Deserialize)]
#[allow(missing_docs)]
pub struct Checked {
    pub date: String,
    pub environment: String,
}

/// The type of an event.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Deserialize)]
#[serde(rename_all = "lowercase")]
#[allow(missing_docs)]
pub enum EventType {
    Update,
    Replacement,
    Change,
    Drift,
    Incident,
    Undo,
}

/// How an event was noticed.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Deserialize)]
#[serde(rename_all = "lowercase")]
#[allow(missing_docs)]
pub enum EventSource {
    Reading,
    Plan,
    Person,
}

/// How a plan ended.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Deserialize)]
#[serde(rename_all = "lowercase")]
#[allow(missing_docs)]
pub enum PlanResult {
    Done,
    Stopped,
    Unknown,
}

/// One change or problem in the history of a resource.
#[derive(Clone, Debug, PartialEq, Deserialize)]
#[allow(missing_docs)]
pub struct Event {
    pub id: Id,
    pub resource: Id,
    pub noticed: String,
    #[serde(rename = "type")]
    pub event_type: EventType,
    pub source: EventSource,
    pub summary: String,
    #[serde(default)]
    pub changes: Vec<Change>,
    pub reason: Option<String>,
    pub undoes: Option<Id>,
    pub task: Option<String>,
    pub result: Option<PlanResult>,
}

/// One changed field.
#[derive(Clone, Debug, PartialEq, Deserialize)]
#[allow(missing_docs)]
pub struct Change {
    pub field: String,
    pub from: Option<FactValue>,
    pub to: Option<FactValue>,
}
