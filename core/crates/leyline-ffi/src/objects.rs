//! Adding and changing spaces, locations and resources with their access
//! entries (ADR 0023, proposed).
//!
//! The shell reads a form with [`OpenWorkspace::edit_space`] or
//! [`OpenWorkspace::edit_resource`], lets a person change it, and saves it
//! with [`OpenWorkspace::save_space`] or [`OpenWorkspace::save_resource`],
//! naming the version it read. A conflict, suspected secrets and the
//! diagnostics of an invalid result come back as [`ObjectWriteError`], as a
//! note's do. The core writes the file as a minimal edit
//! ([core: Writing spaces and resources]).
//!
//! [core: Writing spaces and resources]: ../../../docs/writing-objects.md

use std::fmt;
use std::sync::Arc;

use leyline_core::model::{self, Id, Object};
use leyline_core::{self as core, Base, ObjectChange, ObjectForm, SecretCheck, Version};

use crate::OpenWorkspace;
use crate::convert;
use crate::types::{
    AccessProtocol, Colour, ConflictKind, GitOperationKind, KeyReference, LoginMethod,
    LoginSuggestion, Problem, Relation, ResourceStatus, ResourceType, SecretKind, SecretReference,
    SuspectedSecret, UnsafeKind, WriteRefusal,
};

/// A space's or a location's fields in a form: both have the same ones. A
/// login holds references, never a secret.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct SpaceForm {
    /// The name.
    pub name: String,
    /// A description; `None` or empty leaves it out.
    pub description: Option<String>,
    /// The colour; `None` leaves it out.
    #[uniffi(default = None)]
    pub colour: Option<Colour>,
    /// Tags; an empty list leaves them out.
    pub tags: Vec<String>,
    /// Values that access entries inherit, at most one per protocol.
    pub defaults: Vec<ProtocolDefault>,
}

/// What access entries of one protocol inherit from the space. For `web`,
/// `sftp`, `telnet` and `vnc` only the route is inherited, so `login` and
/// `port` must be `None` there; `mcp` has no defaults.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct ProtocolDefault {
    /// The protocol.
    pub protocol: AccessProtocol,
    /// The suggested login, as a whole.
    pub login: Option<LoginSuggestion>,
    /// The port.
    pub port: Option<u16>,
    /// The id of a route.
    pub route: Option<String>,
}

/// A resource's fields in a form, with its access entries and links. Fields
/// that the form does not hold (facts, intended state, MAC addresses,
/// evidence, the date it was verified, an entry's expected identity) are
/// kept.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct ResourceForm {
    /// The name.
    pub name: String,
    /// Device or service.
    pub resource_type: ResourceType,
    /// A short line shown under the name; `None` or empty leaves it out.
    #[uniffi(default = None)]
    pub description: Option<String>,
    /// The colour; `None` leaves it out, so the resource takes its
    /// location's or its space's.
    #[uniffi(default = None)]
    pub colour: Option<Colour>,
    /// `None` or empty leaves it out, as for each text below.
    pub category: Option<String>,
    /// Matches procedures, for example `routeros`.
    pub platform: Option<String>,
    /// The version.
    pub version: Option<String>,
    /// The model.
    pub model: Option<String>,
    /// The serial number.
    pub serial: Option<String>,
    /// The status. `Active` is written only if the file has a status.
    pub status: ResourceStatus,
    /// The id of a location in the same space.
    pub location: Option<String>,
    /// The id of a parent resource in the same space.
    pub parent: Option<String>,
    /// A host name or IP address.
    pub address: Option<String>,
    /// Tags; an empty list leaves them out.
    pub tags: Vec<String>,
    /// The access entries in this order. One that is left out is removed.
    pub access: Vec<AccessForm>,
    /// Links to resources in other spaces of the workspace, in this order.
    /// An empty list leaves them out.
    pub links: Vec<ResourceLinkForm>,
}

/// A link in a form: a resource in another space, for information only.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct ResourceLinkForm {
    /// How the resource relates to the linked one.
    pub relation: Relation,
    /// The id of the linked resource's space.
    pub space: String,
    /// The id of the linked resource.
    pub resource: String,
}

/// An access entry in a form.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct AccessForm {
    /// The id of an existing entry, which never changes, or `None` for a
    /// new one. The core makes a new one's id from its protocol.
    pub id: Option<String>,
    /// A label.
    pub label: Option<String>,
    /// The protocol.
    pub protocol: AccessProtocol,
    /// Overrides the resource's address.
    pub host: Option<String>,
    /// The port.
    pub port: Option<u16>,
    /// The URL, for `web`.
    pub url: Option<String>,
    /// The suggested login, as a whole.
    pub login: Option<LoginSuggestion>,
    /// The id of a route.
    pub route: Option<String>,
    /// The connector's name, for `mcp`.
    pub connector: Option<String>,
    /// Only for emergencies.
    pub emergency: bool,
}

/// A space or a location as a form, with the version it was read at.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct SpaceEdit {
    /// `spaces/<space>/space.yml`, or a location's file.
    pub path: String,
    /// The version to name when saving.
    pub version: String,
    /// The fields.
    pub form: SpaceForm,
}

/// A resource as a form, with the version it was read at.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct ResourceEdit {
    /// The resource's file.
    pub path: String,
    /// The version to name when saving.
    pub version: String,
    /// The fields.
    pub form: ResourceForm,
}

/// A space or resource that was saved, and the workspace read again.
#[derive(Clone, uniffi::Record)]
pub struct SavedObject {
    /// The file.
    pub path: String,
    /// The version that was written. The next save names it.
    pub version: String,
    /// The object's id: new for a new object.
    pub id: String,
    /// The access entries' ids in the form's order, new ones included.
    pub access_ids: Vec<String>,
    /// The workspace read again. The shell uses it in place of the one it
    /// called.
    pub workspace: Arc<OpenWorkspace>,
}

impl fmt::Debug for SavedObject {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("SavedObject")
            .field("path", &self.path)
            .field("version", &self.version)
            .field("id", &self.id)
            .field("access_ids", &self.access_ids)
            .finish_non_exhaustive()
    }
}

/// Why a path cannot be a space or resource file
/// (`leyline_core::NotAnObject`).
#[derive(Clone, Copy, Debug, PartialEq, Eq, uniffi::Enum)]
pub enum NotAnObjectReason {
    /// Empty, too long, or not a plain relative path.
    BadPath,
    /// Not `spaces/<space>/space.yml`, `spaces/<space>/locations/<name>.yml`
    /// or `spaces/<space>/resources/<name>.yml`.
    OutsideLayout,
    /// The form is of another kind than the file.
    WrongKind,
    /// The workspace has no such space.
    NoSuchSpace,
    /// A new name with characters that a new name may not have.
    BadName,
    /// No space or resource was read at the path.
    NoSuchFile,
}

/// Why a change cannot be made in the app (`leyline_core::NotEditable`).
/// The person can make it by hand.
#[derive(Clone, Copy, Debug, PartialEq, Eq, uniffi::Enum)]
pub enum NotEditableReason {
    /// A generated resource: its inventory owns it.
    Generated,
    /// The file does not pass its checks; fix it by hand first.
    NotChecked,
    /// The form names an access entry that the file does not have.
    NoSuchAccess,
    /// A `{…}` or `[…]` value written over several lines.
    FlowOverLines,
    /// A block of text (`|` or `>`).
    BlockText,
    /// A list whose items would change their order.
    Reorder,
    /// The first field of a list item would be removed.
    FirstField,
    /// A value in a form that the app does not change.
    Shape,
    /// The result would not read back as intended.
    Unverified,
}

/// A text field that looks like it holds a secret. It never carries the
/// text.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct SuspectedField {
    /// The field as a JSON Pointer, such as `/access/0/label`, in the
    /// object as it would be saved: access entries in the form's order.
    pub field: String,
    /// The line within the field's text, from 1.
    pub line: u32,
    /// What it looks like.
    pub kind: SecretKind,
    /// Whether the form shows the field. One that it does not, such as a
    /// value in `facts`, can only be fixed by hand in the file.
    pub in_form: bool,
}

/// Why a space or resource was not saved. The file on disk is then as it
/// was, except in a `Conflict` with `written`.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Error)]
pub enum ObjectWriteError {
    /// Nothing can be written in this workspace.
    NotWritable {
        /// Why.
        refusal: WriteRefusal,
    },
    /// The path cannot be a space or resource file.
    NotAnObject {
        /// Why.
        reason: NotAnObjectReason,
    },
    /// The change cannot be made in the app.
    NotEditable {
        /// Why.
        reason: NotEditableReason,
        /// The field, as a JSON Pointer, or the access entry's id for
        /// `NoSuchAccess`, if the reason has one.
        field: Option<String>,
        /// The core's explanation, in English.
        message: String,
    },
    /// A deletion would have to clear a reference in the file `path`, and
    /// that change cannot be made in the app. The person can clear it by
    /// hand, then delete again.
    NotCleared {
        /// The file that names the deleted object.
        path: String,
        /// Why it cannot be changed here.
        reason: NotEditableReason,
        /// The field, as a JSON Pointer, if the reason has one.
        field: Option<String>,
        /// The core's explanation, in English.
        message: String,
    },
    /// The form does not fit its fields, such as a login in the defaults of
    /// `web` or a second default for one protocol.
    BadForm {
        /// What is wrong, in English.
        message: String,
    },
    /// The result would not pass the checks: the errors in its file.
    Invalid {
        /// Each error, as the check reports it.
        problems: Vec<Problem>,
    },
    /// The file on disk is not what the form was based on. Nothing was
    /// overwritten, unless `written` is true.
    Conflict {
        /// What happened.
        kind: ConflictKind,
        /// The version at the path now, if a file could be read.
        current_version: Option<String>,
        /// For `SimilarName`, the other name in the folder.
        other_name: Option<String>,
        /// Whether `other_name` is a folder on the path.
        other_is_folder: bool,
        /// A file kept after a race, relative to the workspace.
        kept_file: Option<String>,
        /// Whether the change was saved after all.
        written: bool,
    },
    /// Text fields look like they hold secrets. Nothing was saved. Save
    /// again with `accept_suspected_secrets` only after the person chose to.
    SuspectedSecrets {
        /// Each field, line and what it looks like.
        found: Vec<SuspectedField>,
    },
    /// The Markdown text of a procedure, after its front matter, looks like
    /// it holds secrets. Nothing was saved. Save again with
    /// `accept_suspected_secrets` only after the person chose to.
    SuspectedSecretsInText {
        /// Each line of the text, from 1, and what it looks like.
        found: Vec<SuspectedSecret>,
    },
    /// The new file is larger than the file size limit.
    TooLarge {
        /// The limit, in bytes.
        limit: u64,
    },
    /// A link or special file is in the way.
    Unsafe {
        /// What it is.
        kind: UnsafeKind,
    },
    /// The file on disk is not UTF-8 text.
    NotText,
    /// The disk or quota is full.
    NoSpace,
    /// The version given is not one that `version` fields have.
    BadVersion,
    /// A git operation is in progress: finish or abort it first.
    GitOperation {
        /// Which.
        operation: GitOperationKind,
    },
    /// In a git working tree, the file holds git conflict markers.
    ConflictMarkers {
        /// The line of the first `<<<<<<<`, from 1.
        line: u32,
        /// Whether they are in the file on disk.
        on_disk: bool,
    },
    /// An item of a deletion was moved to the Trash, but what is there is
    /// not what was checked, or it changed in between. It stays in the
    /// Trash; nothing was deleted for good.
    LeftInTrash {
        /// The version of the file found changed, if it could be read.
        current_version: Option<String>,
    },
    /// An item of a deletion was not moved to the Trash: another program
    /// renamed it in the workspace at the same moment, to `now`.
    NotTrashed {
        /// Its path in the workspace now, if it is known.
        now: Option<String>,
    },
    /// Any other error from the system.
    Other {
        /// What the system said.
        message: String,
    },
}

impl fmt::Display for ObjectWriteError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "{self:?}")
    }
}

impl std::error::Error for ObjectWriteError {}

impl From<crate::types::NoteWriteError> for ObjectWriteError {
    fn from(error: crate::types::NoteWriteError) -> Self {
        use crate::types::NoteWriteError as N;
        match error {
            N::NotWritable { refusal } => ObjectWriteError::NotWritable { refusal },
            N::Conflict {
                kind,
                current_version,
                other_name,
                other_is_folder,
                kept_file,
                written,
            } => ObjectWriteError::Conflict {
                kind,
                current_version,
                other_name,
                other_is_folder,
                kept_file,
                written,
            },
            N::TooLarge { limit } => ObjectWriteError::TooLarge { limit },
            N::Unsafe { kind } => ObjectWriteError::Unsafe { kind },
            N::NotText => ObjectWriteError::NotText,
            N::NoSpace => ObjectWriteError::NoSpace,
            N::BadVersion => ObjectWriteError::BadVersion,
            N::GitOperation { operation } => ObjectWriteError::GitOperation { operation },
            N::ConflictMarkers { line, on_disk } => {
                ObjectWriteError::ConflictMarkers { line, on_disk }
            }
            N::LeftInTrash { current_version } => ObjectWriteError::LeftInTrash { current_version },
            N::NotTrashed { now } => ObjectWriteError::NotTrashed { now },
            N::SuspectedSecrets { found } => ObjectWriteError::SuspectedSecretsInText { found },
            other => ObjectWriteError::Other {
                message: other.to_string(),
            },
        }
    }
}

impl From<core::WriteError> for ObjectWriteError {
    fn from(error: core::WriteError) -> Self {
        match error {
            core::WriteError::NotAnObject(reason) => ObjectWriteError::NotAnObject {
                reason: not_an_object(reason),
            },
            core::WriteError::NotEditable(reason) => not_editable(&reason),
            core::WriteError::NotCleared { path, reason } => {
                let ObjectWriteError::NotEditable {
                    reason,
                    field,
                    message,
                } = not_editable(&reason)
                else {
                    return ObjectWriteError::Other {
                        message: format!("{path}: {reason}"),
                    };
                };
                ObjectWriteError::NotCleared {
                    path,
                    reason,
                    field,
                    message,
                }
            }
            core::WriteError::Invalid(errors) => ObjectWriteError::Invalid {
                problems: errors.iter().map(convert::problem).collect(),
            },
            core::WriteError::SuspectedSecretFields(found) => ObjectWriteError::SuspectedSecrets {
                found: found
                    .into_iter()
                    .map(|s| SuspectedField {
                        field: s.field,
                        line: s.line,
                        kind: convert::secret_kind(s.kind),
                        in_form: s.in_form,
                    })
                    .collect(),
            },
            // Every error that a note's write has too.
            other => crate::types::NoteWriteError::from(other).into(),
        }
    }
}

fn not_an_object(reason: core::NotAnObject) -> NotAnObjectReason {
    match reason {
        core::NotAnObject::BadPath => NotAnObjectReason::BadPath,
        core::NotAnObject::WrongKind => NotAnObjectReason::WrongKind,
        core::NotAnObject::NoSuchSpace => NotAnObjectReason::NoSuchSpace,
        core::NotAnObject::BadName => NotAnObjectReason::BadName,
        core::NotAnObject::NoSuchFile => NotAnObjectReason::NoSuchFile,
        _ => NotAnObjectReason::OutsideLayout,
    }
}

fn not_editable(reason: &core::NotEditable) -> ObjectWriteError {
    use core::NotEditable as E;
    let (reason_kind, field) = match reason {
        E::Generated => (NotEditableReason::Generated, None),
        E::NotChecked => (NotEditableReason::NotChecked, None),
        E::NoSuchAccess(id) => (NotEditableReason::NoSuchAccess, Some(id.clone())),
        E::FlowOverLines(f) => (NotEditableReason::FlowOverLines, Some(f.clone())),
        E::BlockText(f) => (NotEditableReason::BlockText, Some(f.clone())),
        E::Reorder(f) => (NotEditableReason::Reorder, Some(f.clone())),
        E::FirstField(f) => (NotEditableReason::FirstField, Some(f.clone())),
        E::Shape(f) => (NotEditableReason::Shape, Some(f.clone())),
        _ => (NotEditableReason::Unverified, None),
    };
    ObjectWriteError::NotEditable {
        reason: reason_kind,
        field,
        message: reason.to_string(),
    }
}

// ---------------------------------------------------------------------------
// From the core's objects to forms
// ---------------------------------------------------------------------------

fn space_form(space: &model::Space) -> SpaceForm {
    area_form(
        &space.name,
        space.description.as_ref(),
        space.colour,
        &space.tags,
        space.defaults.as_ref(),
    )
}

fn location_form(location: &model::Location) -> SpaceForm {
    area_form(
        &location.name,
        location.description.as_ref(),
        location.colour,
        &location.tags,
        location.defaults.as_ref(),
    )
}

/// The form of a space or a location, which have the same fields.
fn area_form(
    name: &str,
    description: Option<&String>,
    colour: Option<model::Colour>,
    tags: &[String],
    defaults: Option<&model::Defaults>,
) -> SpaceForm {
    let mut list = Vec::new();
    if let Some(d) = defaults {
        for (protocol, value) in [
            (AccessProtocol::Ssh, &d.ssh),
            (AccessProtocol::Rdp, &d.rdp),
            (AccessProtocol::Winbox, &d.winbox),
        ] {
            if let Some(value) = value {
                list.push(ProtocolDefault {
                    protocol,
                    login: value.login.as_ref().map(convert::login),
                    port: value.port,
                    route: value.route.as_ref().map(Id::to_string),
                });
            }
        }
        for (protocol, value) in [
            (AccessProtocol::Web, &d.web),
            (AccessProtocol::Sftp, &d.sftp),
            (AccessProtocol::Telnet, &d.telnet),
            (AccessProtocol::Vnc, &d.vnc),
        ] {
            if let Some(value) = value {
                list.push(ProtocolDefault {
                    protocol,
                    login: None,
                    port: None,
                    route: value.route.as_ref().map(Id::to_string),
                });
            }
        }
    }
    SpaceForm {
        name: name.to_owned(),
        description: description.cloned(),
        colour: colour.map(convert::colour),
        tags: tags.to_vec(),
        defaults: list,
    }
}

fn resource_form(resource: &model::Resource) -> ResourceForm {
    ResourceForm {
        name: resource.name.clone(),
        resource_type: convert::resource_type(resource.resource_type),
        description: resource.description.clone(),
        colour: resource.colour.map(convert::colour),
        category: resource.category.clone(),
        platform: resource.platform.clone(),
        version: resource.version.clone(),
        model: resource.model.clone(),
        serial: resource.serial.clone(),
        status: convert::resource_status(resource.status),
        location: resource.location.as_ref().map(Id::to_string),
        parent: resource.parent.as_ref().map(Id::to_string),
        address: resource.address.clone(),
        tags: resource.tags.clone(),
        access: resource
            .access
            .iter()
            .map(|a| AccessForm {
                id: Some(a.id.clone()),
                label: a.label.clone(),
                protocol: convert::protocol(a.protocol),
                host: a.host.clone(),
                port: a.port,
                url: a.url.clone(),
                login: a.login.as_ref().map(convert::login),
                route: a.route.as_ref().map(Id::to_string),
                connector: a.connector.clone(),
                emergency: a.emergency,
            })
            .collect(),
        links: resource
            .links
            .iter()
            .map(|l| ResourceLinkForm {
                relation: convert::relation(l.relation),
                space: l.space.to_string(),
                resource: l.resource.to_string(),
            })
            .collect(),
    }
}

// ---------------------------------------------------------------------------
// From forms to the core's forms
// ---------------------------------------------------------------------------

fn protocol(value: AccessProtocol) -> model::Protocol {
    match value {
        AccessProtocol::Web => model::Protocol::Web,
        AccessProtocol::Ssh => model::Protocol::Ssh,
        AccessProtocol::Sftp => model::Protocol::Sftp,
        AccessProtocol::Rdp => model::Protocol::Rdp,
        AccessProtocol::Winbox => model::Protocol::Winbox,
        AccessProtocol::Telnet => model::Protocol::Telnet,
        AccessProtocol::Vnc => model::Protocol::Vnc,
        AccessProtocol::Mcp => model::Protocol::Mcp,
    }
}

fn id(text: Option<&String>) -> Option<Id> {
    text.map(|t| Id(t.clone()))
}

fn secret(value: &SecretReference) -> model::SecretRef {
    match value {
        SecretReference::Keepass {
            database,
            entry,
            field,
        } => model::SecretRef::Keepass {
            database: database.clone(),
            entry: Id(entry.clone()),
            field: field.clone(),
        },
        SecretReference::Vaultwarden { item, field } => model::SecretRef::Vaultwarden {
            item: Id(item.clone()),
            field: field.clone(),
        },
        SecretReference::Local { slot } => model::SecretRef::Local { slot: slot.clone() },
    }
}

fn key(value: &KeyReference) -> model::KeyRef {
    match value {
        KeyReference::SshAgent { fingerprint } => model::KeyRef::SshAgent {
            fingerprint: fingerprint.clone(),
        },
        KeyReference::Local { slot } => model::KeyRef::Local { slot: slot.clone() },
    }
}

fn method(value: LoginMethod) -> model::LoginMethod {
    match value {
        LoginMethod::Password => model::LoginMethod::Password,
        LoginMethod::Key => model::LoginMethod::Key,
        LoginMethod::Certificate => model::LoginMethod::Certificate,
        LoginMethod::Kerberos => model::LoginMethod::Kerberos,
    }
}

fn login(value: &LoginSuggestion) -> model::Login {
    match value {
        LoginSuggestion::Personal { slot, method: m } => model::Login::Personal {
            slot: slot.clone(),
            method: m.map(method),
        },
        LoginSuggestion::Shared {
            user,
            secret: s,
            key: k,
        } => model::Login::Shared {
            user: user.clone(),
            secret: s.as_ref().map(secret),
            key: k.as_ref().map(key),
        },
    }
}

fn bad(message: &str) -> ObjectWriteError {
    ObjectWriteError::BadForm {
        message: message.to_owned(),
    }
}

pub(crate) fn core_space(form: &SpaceForm) -> Result<core::SpaceForm, ObjectWriteError> {
    let mut defaults = model::Defaults::default();
    for d in &form.defaults {
        let full = || model::ProtocolDefaults {
            login: d.login.as_ref().map(login),
            port: d.port,
            route: id(d.route.as_ref()),
        };
        let route_only = || {
            if d.login.is_some() || d.port.is_some() {
                Err(bad(
                    "only the route is inherited for web, sftp, telnet and vnc",
                ))
            } else {
                Ok(model::RouteDefaults {
                    route: id(d.route.as_ref()),
                })
            }
        };
        let taken = match d.protocol {
            AccessProtocol::Ssh => defaults.ssh.replace(full()).is_some(),
            AccessProtocol::Rdp => defaults.rdp.replace(full()).is_some(),
            AccessProtocol::Winbox => defaults.winbox.replace(full()).is_some(),
            AccessProtocol::Web => defaults.web.replace(route_only()?).is_some(),
            AccessProtocol::Sftp => defaults.sftp.replace(route_only()?).is_some(),
            AccessProtocol::Telnet => defaults.telnet.replace(route_only()?).is_some(),
            AccessProtocol::Vnc => defaults.vnc.replace(route_only()?).is_some(),
            AccessProtocol::Mcp => return Err(bad("mcp has no defaults")),
        };
        if taken {
            return Err(bad("a protocol has more than one default"));
        }
    }
    Ok(core::SpaceForm {
        name: form.name.clone(),
        description: form.description.clone(),
        colour: form.colour.map(convert::core_colour),
        tags: form.tags.clone(),
        defaults,
    })
}

/// A location's form for the core: the same fields and rules as a space's.
pub(crate) fn core_location(form: &SpaceForm) -> Result<core::LocationForm, ObjectWriteError> {
    let space = core_space(form)?;
    Ok(core::LocationForm {
        name: space.name,
        description: space.description,
        colour: space.colour,
        tags: space.tags,
        defaults: space.defaults,
    })
}

pub(crate) fn core_resource(form: &ResourceForm) -> core::ResourceForm {
    core::ResourceForm {
        name: form.name.clone(),
        resource_type: match form.resource_type {
            ResourceType::Device => model::ResourceType::Device,
            ResourceType::Service => model::ResourceType::Service,
        },
        description: form.description.clone(),
        colour: form.colour.map(convert::core_colour),
        category: form.category.clone(),
        platform: form.platform.clone(),
        version: form.version.clone(),
        model: form.model.clone(),
        serial: form.serial.clone(),
        status: match form.status {
            ResourceStatus::Discovered => model::Status::Discovered,
            ResourceStatus::Active => model::Status::Active,
            ResourceStatus::Planned => model::Status::Planned,
            ResourceStatus::Retired => model::Status::Retired,
        },
        location: id(form.location.as_ref()),
        parent: id(form.parent.as_ref()),
        address: form.address.clone(),
        tags: form.tags.clone(),
        access: form
            .access
            .iter()
            .map(|a| core::AccessForm {
                id: a.id.clone(),
                label: a.label.clone(),
                protocol: protocol(a.protocol),
                host: a.host.clone(),
                port: a.port,
                url: a.url.clone(),
                login: a.login.as_ref().map(login),
                route: id(a.route.as_ref()),
                connector: a.connector.clone(),
                emergency: a.emergency,
            })
            .collect(),
        links: form
            .links
            .iter()
            .map(|l| model::Link {
                relation: match l.relation {
                    Relation::RunsOn => model::Relation::RunsOn,
                    Relation::DependsOn => model::Relation::DependsOn,
                    Relation::Related => model::Relation::Related,
                },
                space: Id(l.space.clone()),
                resource: Id(l.resource.clone()),
            })
            .collect(),
    }
}

// UniFFI passes owned values across the boundary, so arguments are owned.
#[allow(clippy::needless_pass_by_value)]
#[uniffi::export]
impl OpenWorkspace {
    /// The space in the space folder `space` as a form. Reads only memory.
    ///
    /// # Errors
    ///
    /// `NotAnObject` with `NoSuchFile` if the space has no `space.yml` that
    /// was read; `NotEditable` with `NotChecked` if it does not pass its
    /// checks; `NotWritable` if nothing can be written here.
    pub fn edit_space(&self, space: String) -> Result<SpaceEdit, ObjectWriteError> {
        self.can_write_objects()?;
        let path = format!("spaces/{space}/space.yml");
        let document = self.object_document(&path)?;
        let Some(Object::Space(object)) = document.object() else {
            return Err(not_editable(&core::NotEditable::NotChecked));
        };
        Ok(SpaceEdit {
            path,
            version: document.version.to_string(),
            form: space_form(object),
        })
    }

    /// The location in `file` as a form, which has the same fields as a
    /// space's. Reads only memory.
    ///
    /// # Errors
    ///
    /// As [`OpenWorkspace::edit_space`].
    pub fn edit_location(&self, file: String) -> Result<SpaceEdit, ObjectWriteError> {
        self.can_write_objects()?;
        let document = self.object_document(&file)?;
        let Some(Object::Location(object)) = document.object() else {
            return Err(not_editable(&core::NotEditable::NotChecked));
        };
        Ok(SpaceEdit {
            path: file,
            version: document.version.to_string(),
            form: location_form(object),
        })
    }

    /// The resource in `file` as a form. Reads only memory.
    ///
    /// # Errors
    ///
    /// As [`OpenWorkspace::edit_space`], and `NotEditable` with `Generated`
    /// for a resource with `source`.
    pub fn edit_resource(&self, file: String) -> Result<ResourceEdit, ObjectWriteError> {
        self.can_write_objects()?;
        let document = self.object_document(&file)?;
        let Some(Object::Resource(object)) = document.object() else {
            return Err(not_editable(&core::NotEditable::NotChecked));
        };
        if object.source.is_some() {
            return Err(not_editable(&core::NotEditable::Generated));
        }
        Ok(ResourceEdit {
            path: file,
            version: document.version.to_string(),
            form: resource_form(object),
        })
    }

    /// Saves a space at `path` (`spaces/<space>/space.yml`). `base_version`
    /// is the version from [`OpenWorkspace::edit_space`], or `None` for a new
    /// space, which gets a new id and makes its folder.
    ///
    /// # Errors
    ///
    /// See [`ObjectWriteError`]. Nothing is written after an error.
    pub fn save_space(
        &self,
        path: String,
        form: SpaceForm,
        base_version: Option<String>,
        accept_suspected_secrets: bool,
    ) -> Result<SavedObject, ObjectWriteError> {
        let form = core_space(&form)?;
        self.save_object(
            &path,
            ObjectForm::Space(&form),
            base_version,
            accept_suspected_secrets,
        )
    }

    /// Saves a location at `path` (`spaces/<space>/locations/<name>.yml`).
    /// `base_version` is the version from [`OpenWorkspace::edit_location`],
    /// or `None` for a new location, which gets a new id.
    ///
    /// # Errors
    ///
    /// See [`ObjectWriteError`]. Nothing is written after an error.
    pub fn save_location(
        &self,
        path: String,
        form: SpaceForm,
        base_version: Option<String>,
        accept_suspected_secrets: bool,
    ) -> Result<SavedObject, ObjectWriteError> {
        let form = core_location(&form)?;
        self.save_object(
            &path,
            ObjectForm::Location(&form),
            base_version,
            accept_suspected_secrets,
        )
    }

    /// Saves a resource at `path` (`spaces/<space>/resources/<name>.yml`).
    /// `base_version` is the version from [`OpenWorkspace::edit_resource`],
    /// or `None` for a new resource, which gets a new id. New access entries
    /// get their ids in `SavedObject::access_ids`.
    ///
    /// # Errors
    ///
    /// See [`ObjectWriteError`]. Nothing is written after an error.
    pub fn save_resource(
        &self,
        path: String,
        form: ResourceForm,
        base_version: Option<String>,
        accept_suspected_secrets: bool,
    ) -> Result<SavedObject, ObjectWriteError> {
        let form = core_resource(&form);
        self.save_object(
            &path,
            ObjectForm::Resource(&form),
            base_version,
            accept_suspected_secrets,
        )
    }

    /// A free path for a new space called `name`.
    #[must_use]
    pub fn suggest_space_path(&self, name: String) -> Option<String> {
        self.view
            .workspace()
            .suggest_space_path(&name, &self.limits)
    }

    /// A free path for a new location called `name` in the space folder
    /// `space`, or `None` if there is no such space.
    #[must_use]
    pub fn suggest_location_path(&self, space: String, name: String) -> Option<String> {
        self.view
            .workspace()
            .suggest_location_path(&space, &name, &self.limits)
    }

    /// A free path for a new resource called `name` in the space folder
    /// `space`, or `None` if there is no such space.
    #[must_use]
    pub fn suggest_resource_path(&self, space: String, name: String) -> Option<String> {
        self.view
            .workspace()
            .suggest_resource_path(&space, &name, &self.limits)
    }
}

impl OpenWorkspace {
    fn can_write_objects(&self) -> Result<(), ObjectWriteError> {
        match self.refusal() {
            Some(refusal) => Err(ObjectWriteError::NotWritable { refusal }),
            None => Ok(()),
        }
    }

    fn object_document(&self, path: &str) -> Result<&core::Document, ObjectWriteError> {
        self.view
            .workspace()
            .document(path)
            .ok_or(ObjectWriteError::NotAnObject {
                reason: NotAnObjectReason::NoSuchFile,
            })
    }

    fn save_object(
        &self,
        path: &str,
        form: ObjectForm<'_>,
        base_version: Option<String>,
        accept_suspected_secrets: bool,
    ) -> Result<SavedObject, ObjectWriteError> {
        let folder = self.writing_folder()?;
        let base = match base_version {
            None => Base::New,
            Some(text) => Base::Read(Version::parse(&text).ok_or(ObjectWriteError::BadVersion)?),
        };
        let change = ObjectChange {
            path,
            form,
            base,
            secrets: if accept_suspected_secrets {
                SecretCheck::Accepted
            } else {
                SecretCheck::Look
            },
        };
        let (kind, name) = match form {
            ObjectForm::Space(f) => (model::Kind::Space, f.name.clone()),
            ObjectForm::Location(f) => (model::Kind::Location, f.name.clone()),
            ObjectForm::Resource(f) => (model::Kind::Resource, f.name.clone()),
        };
        let saved = self
            .view
            .workspace()
            .save_object(folder, &change, &self.limits)?;
        let action = if base == Base::New {
            core::SaveAction::Add
        } else {
            core::SaveAction::Change
        };
        // A new space also makes its folder; only the file is written.
        let change = core::SavedChange::new(action, Some(kind), vec![name], [saved.path.clone()]);
        Ok(SavedObject {
            path: saved.path,
            version: saved.version.to_string(),
            id: saved.id.to_string(),
            access_ids: saved.access,
            workspace: self.reread_saved(folder, saved.workspace, change),
        })
    }
}

// ---------------------------------------------------------------------------
// A new workspace
// ---------------------------------------------------------------------------

/// A workspace that [`create_workspace`] made.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct CreatedWorkspace {
    /// The new workspace's id.
    pub id: String,
    /// The folder that holds its `leyline.yml`, to open it with
    /// [`crate::open_workspace`].
    pub path: String,
}

/// Makes a workspace called `name` (issue #70): writes `leyline.yml` with
/// `kind: workspace`, a new id and the name, in the folder at `path`, or
/// with `new_folder`, in a new folder of that name inside it. Nothing else
/// is written, and a `leyline.yml` that is there is never overwritten.
///
/// # Errors
///
/// `Conflict` with `Exists` if `leyline.yml` or the new folder is there
/// already; `NotAnObject` with `BadName` for a folder name that a new folder
/// may not have; `Invalid` for a name that the file cannot hold, such as an
/// empty one; `Other` if the folder cannot be opened; and the other errors
/// of a write.
#[allow(clippy::needless_pass_by_value)]
#[uniffi::export]
pub fn create_workspace(
    path: String,
    new_folder: Option<String>,
    name: String,
    limits: crate::types::WorkspaceLimits,
) -> Result<CreatedWorkspace, ObjectWriteError> {
    let limits: core::Limits = (&limits).into();
    let parent = std::path::Path::new(&path);
    let folder = core::FolderSource::open(parent).map_err(|error| ObjectWriteError::Other {
        message: error.to_string(),
    })?;
    let place = match &new_folder {
        Some(child) => core::NewWorkspaceFolder::New(child),
        None => core::NewWorkspaceFolder::Here,
    };
    let created = core::create_workspace(&folder, place, &name, &limits)?;
    let path = match &new_folder {
        Some(child) => parent.join(child).to_string_lossy().into_owned(),
        None => path,
    };
    Ok(CreatedWorkspace {
        id: created.id.to_string(),
        path,
    })
}

/// Makes a `.leyline` file called `file_name` in the folder at `path`,
/// with a new `leyline.yml` named `name` (ADR 0030, section 1). A file of
/// that name is never overwritten. Open it with [`crate::single_file::open_file`].
///
/// # Errors
///
/// `Conflict` with `Exists` if the name is taken; `NotAnObject` with
/// `BadName` for a name that a new `.leyline` file may not have;
/// `Invalid` for a name the workspace file cannot hold; `Other`.
#[allow(clippy::needless_pass_by_value)]
#[uniffi::export]
pub fn create_file_workspace(
    path: String,
    file_name: String,
    name: String,
    limits: crate::types::WorkspaceLimits,
) -> Result<CreatedWorkspace, ObjectWriteError> {
    let limits: core::Limits = (&limits).into();
    let parent = std::path::Path::new(&path);
    let folder = core::FolderSource::open(parent).map_err(|error| ObjectWriteError::Other {
        message: error.to_string(),
    })?;
    let created = core::create_file_workspace(&folder, &file_name, &name, &limits)?;
    Ok(CreatedWorkspace {
        id: created.id.to_string(),
        path: parent.join(&file_name).to_string_lossy().into_owned(),
    })
}
