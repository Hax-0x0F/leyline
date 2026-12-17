//! Writing spaces, locations and resources with their access entries
//! (ADR 0023).
//!
//! A person changes a space, a location or a resource in a form. The core turns the
//! form into the object's new value, keeps every field that the form does
//! not show, checks the result as reading would, and writes it on the same
//! path as a note: a private temporary file, a flush and a replace in one
//! step, after a check of the version that the form was based on. An
//! existing file is changed as a minimal edit of its text
//! ([`crate::yaml_edit`]); a new file has one fixed order of fields.

use std::fmt::{self, Write as _};
use std::io::Read as _;

use serde_json::{Map, Value};

use super::{
    Base, Folders, NewText, SecretCheck, Step, Version, WriteError, WritePlace, git_check,
    good_new_name, write_in,
};
use crate::diagnostic::{Code, Diagnostic, Severity, pointer_join};
use crate::layout::{Action, DirRole, Expected, Place, decide};
use crate::limits::Limits;
use crate::model::{
    Access, Colour, Defaults, Id, Kind, Link, Location, Login, Object, Protocol, ProtocolDefaults,
    Relation, Resource, ResourceType, RouteDefaults, Space, Status,
};
use crate::reader::{RawFile, collision_key, join};
use crate::resolve::Index;
use crate::secrets::{SecretKind, suspected_secrets};
use crate::source::{FolderSource, check_part};
use crate::workspace::{Document, Workspace};
use crate::yaml_edit::{self, NotEditable};

/// The fields of a space that a form shows. `defaults` holds references
/// only: a login names a slot or a vault item, never a secret.
#[derive(Clone, Debug, Default, PartialEq)]
pub struct SpaceForm {
    /// The name, which must not be empty.
    pub name: String,
    /// A description; `None` or empty leaves the field out.
    pub description: Option<String>,
    /// The colour; `None` leaves the field out.
    pub colour: Option<Colour>,
    /// Tags; an empty list leaves the field out.
    pub tags: Vec<String>,
    /// Values that access entries inherit; empty ones are left out.
    pub defaults: Defaults,
}

/// The fields of a location that a form shows: the same as a space's. Its
/// `defaults` are inherited before the space's (data model, Inheritance).
#[derive(Clone, Debug, Default, PartialEq)]
pub struct LocationForm {
    /// The name, which must not be empty.
    pub name: String,
    /// A description; `None` or empty leaves the field out.
    pub description: Option<String>,
    /// The colour; `None` leaves the field out.
    pub colour: Option<Colour>,
    /// Tags; an empty list leaves the field out.
    pub tags: Vec<String>,
    /// Values that access entries of the location's resources inherit;
    /// empty ones are left out.
    pub defaults: Defaults,
}

/// The fields of a resource that a form shows, with its access entries and
/// links. Other fields of the file (`facts`, `intended`, `macs`,
/// `evidence`, `verified`, and an access entry's `identity`) are kept as
/// they are.
#[derive(Clone, Debug, PartialEq)]
pub struct ResourceForm {
    /// The name, which must not be empty.
    pub name: String,
    /// Device or service.
    pub resource_type: ResourceType,
    /// `description`, a short line shown under the name; `None` or empty
    /// leaves it out.
    pub description: Option<String>,
    /// The colour; `None` leaves the field out, so the resource takes its
    /// location's or its space's.
    pub colour: Option<Colour>,
    /// `category`; `None` or empty leaves it out, as for every text below.
    pub category: Option<String>,
    /// `platform`.
    pub platform: Option<String>,
    /// `version`.
    pub version: Option<String>,
    /// `model`.
    pub model: Option<String>,
    /// `serial`.
    pub serial: Option<String>,
    /// The status. `active` is the default, so it is written only if the
    /// file already has a `status` or the status is another one.
    pub status: Status,
    /// The id of a location in the same space.
    pub location: Option<Id>,
    /// The id of a parent resource in the same space.
    pub parent: Option<Id>,
    /// The address: a host name or an IP address.
    pub address: Option<String>,
    /// Tags; an empty list leaves the field out.
    pub tags: Vec<String>,
    /// The access entries, in this order. An entry that is not here is
    /// removed; one without an `id` is new.
    pub access: Vec<AccessForm>,
    /// Links to resources in other spaces, in this order; an empty list
    /// leaves the field out.
    pub links: Vec<Link>,
}

/// An access entry in a form.
#[derive(Clone, Debug, PartialEq)]
pub struct AccessForm {
    /// The id of an existing entry, which never changes; `None` for a new
    /// entry, which gets a new id from its protocol.
    pub id: Option<String>,
    /// `label`.
    pub label: Option<String>,
    /// The protocol.
    pub protocol: Protocol,
    /// `host`, which overrides the resource's address.
    pub host: Option<String>,
    /// `port`.
    pub port: Option<u16>,
    /// `url`, for `web`.
    pub url: Option<String>,
    /// The suggested login, as a whole. It holds references, never a secret.
    pub login: Option<Login>,
    /// The id of a route.
    pub route: Option<Id>,
    /// The name of a connector, for `mcp`.
    pub connector: Option<String>,
    /// `emergency: true`; false leaves the field out.
    pub emergency: bool,
}

impl SpaceForm {
    /// The form of a space as read.
    #[must_use]
    pub fn of(space: &Space) -> SpaceForm {
        SpaceForm {
            name: space.name.clone(),
            description: space.description.clone(),
            colour: space.colour,
            tags: space.tags.clone(),
            defaults: space.defaults.clone().unwrap_or_default(),
        }
    }
}

impl LocationForm {
    /// The form of a location as read.
    #[must_use]
    pub fn of(location: &Location) -> LocationForm {
        LocationForm {
            name: location.name.clone(),
            description: location.description.clone(),
            colour: location.colour,
            tags: location.tags.clone(),
            defaults: location.defaults.clone().unwrap_or_default(),
        }
    }
}

impl ResourceForm {
    /// The form of a resource as read.
    #[must_use]
    pub fn of(resource: &Resource) -> ResourceForm {
        ResourceForm {
            name: resource.name.clone(),
            resource_type: resource.resource_type,
            description: resource.description.clone(),
            colour: resource.colour,
            category: resource.category.clone(),
            platform: resource.platform.clone(),
            version: resource.version.clone(),
            model: resource.model.clone(),
            serial: resource.serial.clone(),
            status: resource.status,
            location: resource.location.clone(),
            parent: resource.parent.clone(),
            address: resource.address.clone(),
            tags: resource.tags.clone(),
            access: resource.access.iter().map(AccessForm::of).collect(),
            links: resource.links.clone(),
        }
    }
}

impl AccessForm {
    /// The form of an access entry as read.
    #[must_use]
    pub fn of(access: &Access) -> AccessForm {
        AccessForm {
            id: Some(access.id.clone()),
            label: access.label.clone(),
            protocol: access.protocol,
            host: access.host.clone(),
            port: access.port,
            url: access.url.clone(),
            login: access.login.clone(),
            route: access.route.clone(),
            connector: access.connector.clone(),
            emergency: access.emergency,
        }
    }

    /// A new entry with only its protocol.
    #[must_use]
    pub fn new(protocol: Protocol) -> AccessForm {
        AccessForm {
            id: None,
            label: None,
            protocol,
            host: None,
            port: None,
            url: None,
            login: None,
            route: None,
            connector: None,
            emergency: false,
        }
    }
}

/// The form to save.
#[derive(Clone, Copy, Debug)]
pub enum ObjectForm<'a> {
    /// `spaces/<space>/space.yml`.
    Space(&'a SpaceForm),
    /// `spaces/<space>/locations/<name>.yml`.
    Location(&'a LocationForm),
    /// `spaces/<space>/resources/<name>.yml`.
    Resource(&'a ResourceForm),
}

/// A space, location or resource to save.
#[derive(Clone, Copy, Debug)]
pub struct ObjectChange<'a> {
    /// The file: `spaces/<space>/space.yml`,
    /// `spaces/<space>/locations/<name>.yml` or
    /// `spaces/<space>/resources/<name>.yml`.
    pub path: &'a str,
    /// The new fields.
    pub form: ObjectForm<'a>,
    /// [`Base::New`] for a new file, or the version that the form was read
    /// from.
    pub base: Base,
    /// Whether to look for secrets in the text fields first.
    pub secrets: SecretCheck,
}

/// A space, location or resource that was saved, and the workspace read
/// again.
#[derive(Debug)]
pub struct SavedObject {
    /// The file, exactly as it is named on disk.
    pub path: String,
    /// The version that was written. The next save names it.
    pub version: Version,
    /// The object's id: new for a new object, the same as before otherwise.
    pub id: Id,
    /// The ids of the access entries, in the order of the form; new entries
    /// have their new ids.
    pub access: Vec<String>,
    /// The workspace, read again from its folder after the write.
    pub workspace: Workspace,
}

/// Why a path cannot be a space, location or resource file.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[non_exhaustive]
pub enum NotAnObject {
    /// Empty, too long, or with an empty, `.` or `..` part, or a NUL.
    BadPath,
    /// Not `spaces/<space>/space.yml`, `spaces/<space>/locations/<name>.yml`
    /// or `spaces/<space>/resources/<name>.yml`; for a procedure, not
    /// `spaces/<space>/procedures/<name>.md` or `procedures/<name>.md`.
    OutsideLayout,
    /// The form is of another kind than the file, or a new procedure comes
    /// without its form.
    WrongKind,
    /// The space folder is not one of the workspace's spaces.
    NoSuchSpace,
    /// A new file or space folder with a name that a new name may not
    /// have, as for notes.
    BadName,
    /// No file that was read is at the path.
    NoSuchFile,
}

impl fmt::Display for NotAnObject {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(match self {
            NotAnObject::BadPath => "the path is empty, too long or not a plain relative path",
            NotAnObject::OutsideLayout => {
                "the path is not spaces/<space>/space.yml, spaces/<space>/locations/<name>.yml, spaces/<space>/resources/<name>.yml, or a procedure in spaces/<space>/procedures or procedures"
            }
            NotAnObject::WrongKind => "the form does not match the kind of file",
            NotAnObject::NoSuchSpace => "the workspace has no such space",
            NotAnObject::BadName => "the name has characters that are not allowed in a new name",
            NotAnObject::NoSuchFile => "no file was read at the path",
        })
    }
}

/// A text field that looks like it holds a secret. It never carries the
/// text.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct SuspectedField {
    /// The field, as a JSON Pointer such as `/access/0/label`.
    pub field: String,
    /// The line in the field's text, from 1.
    pub line: u32,
    /// What it looks like.
    pub kind: SecretKind,
    /// Whether the form shows the field. One that it does not, such as a
    /// value in `facts`, can only be fixed by hand in the file.
    pub in_form: bool,
}

/// A checked place for a space or resource file.
pub(crate) struct ObjectPlace<'a> {
    pub(crate) place: WritePlace<'a>,
    pub(crate) kind: Kind,
    pub(crate) space: &'a str,
}

/// A space or resource change that passed every check that does not need
/// the file on disk.
pub(crate) struct PreparedObject<'a> {
    pub(crate) target: ObjectPlace<'a>,
    /// The object's id, new for a new object.
    pub(crate) id: Id,
    /// The object's new fields.
    pub(crate) value: Value,
    /// The access entries' ids, in the form's order.
    pub(crate) access: Vec<String>,
    /// A new file's whole text, already checked; `None` for a change of an
    /// existing file, which [`PreparedObject::edit`] makes.
    pub(crate) new_text: Option<String>,
}

impl PreparedObject<'_> {
    /// The minimal edit of `current`, the file's text as
    /// [`super::editable_text`] gives it, checked as reading does.
    pub(crate) fn edit(
        &self,
        workspace: &Workspace,
        path: &str,
        current: &str,
        limits: &Limits,
    ) -> Result<String, WriteError> {
        let text =
            yaml_edit::edit(current, &self.value, limits).map_err(WriteError::NotEditable)?;
        workspace.check_result(path, &self.target, &text, limits)?;
        Ok(text)
    }
}

impl Workspace {
    /// Saves a space or resource, as described in the module documentation,
    /// and reads the workspace again.
    ///
    /// # Errors
    ///
    /// See [`WriteError`]. After an error, the file on disk is as it was.
    pub fn save_object(
        &self,
        folder: &FolderSource,
        change: &ObjectChange<'_>,
        limits: &Limits,
    ) -> Result<SavedObject, WriteError> {
        let (version, id, access) = self.save_object_with(folder, change, limits, &mut |_| {})?;
        Ok(SavedObject {
            path: change.path.to_owned(),
            version,
            id,
            access,
            workspace: Workspace::read(folder, limits),
        })
    }

    /// A path for a new space called `name`: `spaces/<folder>/space.yml`,
    /// with a folder name made from the name by the rules of
    /// [`Workspace::suggest_note_path`], that no space has. `None` if no
    /// such name fits the limits.
    #[must_use]
    pub fn suggest_space_path(&self, name: &str, limits: &Limits) -> Option<String> {
        let taken: Vec<String> = self.spaces().map(collision_key).collect();
        let room = limits
            .max_path_length
            .saturating_sub("spaces//space.yml".len())
            .min(255);
        let folder = super::free_name(&super::clean_name_of(name, "Space", ""), "", &taken, room)?;
        let path = format!("spaces/{folder}/space.yml");
        self.object_path(&path, limits, true)
            .is_ok()
            .then_some(path)
    }

    /// A path for a new resource called `name` in the space folder `space`:
    /// `spaces/<space>/resources/<name>.yml`, unique in that folder. `None`
    /// if there is no such space, or no name fits the limits.
    #[must_use]
    pub fn suggest_resource_path(
        &self,
        space: &str,
        name: &str,
        limits: &Limits,
    ) -> Option<String> {
        self.suggest_object_path(space, "resources", name, "Resource", limits)
    }

    /// A path for a new location called `name` in the space folder `space`:
    /// `spaces/<space>/locations/<name>.yml`, unique in that folder, by the
    /// rules of [`Workspace::suggest_resource_path`].
    #[must_use]
    pub fn suggest_location_path(
        &self,
        space: &str,
        name: &str,
        limits: &Limits,
    ) -> Option<String> {
        self.suggest_object_path(space, "locations", name, "Location", limits)
    }

    fn suggest_object_path(
        &self,
        space: &str,
        kind_folder: &str,
        name: &str,
        fallback: &str,
        limits: &Limits,
    ) -> Option<String> {
        let folder = format!("spaces/{space}/{kind_folder}");
        let taken: Vec<String> = self
            .documents()
            .iter()
            .filter_map(|d| {
                let (dir, file) = d.path.rsplit_once('/')?;
                (dir == folder).then(|| collision_key(file))
            })
            .collect();
        let room = limits
            .max_path_length
            .saturating_sub(folder.len() + 1)
            .min(255);
        let stem = super::clean_name_of(name, fallback, ".yml");
        let file = super::free_name(&stem, ".yml", &taken, room)?;
        let path = join(&folder, &file);
        self.object_path(&path, limits, true)
            .is_ok()
            .then_some(path)
    }

    fn object_path<'a>(
        &self,
        path: &'a str,
        limits: &Limits,
        new: bool,
    ) -> Result<ObjectPlace<'a>, NotAnObject> {
        if path.is_empty() || path.len() > limits.max_path_length {
            return Err(NotAnObject::BadPath);
        }
        let parts: Vec<&str> = path.split('/').collect();
        if parts.iter().any(|p| p.is_empty() || check_part(p).is_err()) {
            return Err(NotAnObject::BadPath);
        }
        let (name, folders) = parts.split_last().ok_or(NotAnObject::BadPath)?;
        let mut role = DirRole::Root;
        for part in folders {
            match decide(&role, part, true, limits) {
                Action::Descend(next) => role = next,
                _ => return Err(NotAnObject::OutsideLayout),
            }
        }
        let Action::Read(Place {
            expected: Expected::Object(kind @ (Kind::Space | Kind::Location | Kind::Resource)),
            ..
        }) = decide(&role, name, false, limits)
        else {
            return Err(NotAnObject::OutsideLayout);
        };
        let space = folders.get(1).copied().ok_or(NotAnObject::OutsideLayout)?;
        let known = self.spaces().any(|s| s == space);
        let fixed = match kind {
            // A new space may make its folder, and `spaces` itself.
            Kind::Space if new => {
                if !known && !good_new_name(space) {
                    return Err(NotAnObject::BadName);
                }
                0
            }
            _ => {
                if !known {
                    return Err(NotAnObject::NoSuchSpace);
                }
                if new && !good_new_name(name) {
                    return Err(NotAnObject::BadName);
                }
                2
            }
        };
        Ok(ObjectPlace {
            place: WritePlace {
                folders: folders.to_vec(),
                fixed,
                // A new space makes its folder: one that is on disk already,
                // even without a readable space.yml, may hold files that
                // would join the new space.
                fresh: (kind == Kind::Space && new).then_some(1),
                name,
            },
            kind,
            space,
        })
    }

    pub(crate) fn save_object_with(
        &self,
        folder: &FolderSource,
        change: &ObjectChange<'_>,
        limits: &Limits,
        hook: &mut dyn FnMut(Step),
    ) -> Result<(Version, Id, Vec<String>), WriteError> {
        self.writable(folder).map_err(WriteError::NotWritable)?;
        let in_git = git_check(folder)?;
        let new = change.base == Base::New;
        let prepared = self.prepare_object(change, limits)?;
        let mut dir = Folders::open(folder, &prepared.target.place, new)?;
        let mut edit = |current: &str| prepared.edit(self, change.path, current, limits);
        let mut text = if let Some(text) = &prepared.new_text {
            NewText::Text(text)
        } else {
            NewText::Edit(&mut edit)
        };
        let result = write_in(
            &dir,
            prepared.target.place.name,
            change.base,
            &mut text,
            limits,
            in_git,
            hook,
        );
        match result {
            Ok(_) => dir.sync_created(),
            Err(_) => dir.remove_created(),
        }
        Ok((result?, prepared.id, prepared.access))
    }

    /// Everything a save of a space or resource checks before it looks at
    /// the file on disk: the path, the form's kind, the version the form was
    /// read at, the new value, secrets, and a new file's whole text. Shared
    /// by folders and `.leyline` files.
    pub(crate) fn prepare_object<'a>(
        &self,
        change: &ObjectChange<'a>,
        limits: &Limits,
    ) -> Result<PreparedObject<'a>, WriteError> {
        let new = change.base == Base::New;
        let target = self
            .object_path(change.path, limits, new)
            .map_err(WriteError::NotAnObject)?;
        let wanted = match change.form {
            ObjectForm::Space(_) => Kind::Space,
            ObjectForm::Location(_) => Kind::Location,
            ObjectForm::Resource(_) => Kind::Resource,
        };
        if target.kind != wanted {
            return Err(WriteError::NotAnObject(NotAnObject::WrongKind));
        }
        let (raw, read) = match change.base {
            Base::New => (None, None),
            Base::Read(base) => {
                let (raw, read) = self.editable(change.path, base)?;
                (Some(raw), Some(read))
            }
        };
        let id = match raw.and_then(|r| r.get("id")).and_then(Value::as_str) {
            Some(id) => Id(id.to_owned()),
            None => Id(new_uuid()?),
        };
        let value = object_value(raw, read, change.form, &id)?;
        if change.secrets == SecretCheck::Look {
            let found = suspected_fields(&value, wanted);
            if !found.is_empty() {
                return Err(WriteError::SuspectedSecretFields(found));
            }
        }
        let access = value
            .get("access")
            .and_then(Value::as_array)
            .map_or_else(Vec::new, |items| {
                items
                    .iter()
                    .filter_map(|a| a.get("id").and_then(Value::as_str).map(str::to_owned))
                    .collect()
            });
        let new_text = if new {
            let text = yaml_edit::render_new(&value);
            // Checked before any folder is made.
            self.check_result(change.path, &target, &text, limits)?;
            Some(text)
        } else {
            None
        };
        Ok(PreparedObject {
            target,
            id,
            value,
            access,
            new_text,
        })
    }

    /// The fields of the object at `path`, if a form may change it: the
    /// file was read as that version, passed the checks of a single file,
    /// and is not generated. Gives the fields as read and the object.
    pub(super) fn editable(
        &self,
        path: &str,
        base: Version,
    ) -> Result<(&Value, &Object), WriteError> {
        let document = self
            .documents()
            .iter()
            .find(|d| d.path == path)
            .ok_or(WriteError::NotAnObject(NotAnObject::NoSuchFile))?;
        if document.version != base {
            // The form was made from another version than this workspace
            // read: its other fields cannot be kept as they are on disk.
            return Err(WriteError::Conflict(super::Conflict::new(
                super::ConflictKind::Changed,
                Some(document.version),
            )));
        }
        let file = document
            .object_file()
            .ok_or(WriteError::NotEditable(NotEditable::NotChecked))?;
        if file.raw.get("source").is_some() {
            return Err(WriteError::NotEditable(NotEditable::Generated));
        }
        let object = file
            .object
            .as_ref()
            .ok_or(WriteError::NotEditable(NotEditable::NotChecked))?;
        Ok((&file.raw, object))
    }

    /// Checks the new text of a file as reading does, and the workspace
    /// with it, and refuses every error in that file.
    fn check_result(
        &self,
        path: &str,
        target: &ObjectPlace<'_>,
        text: &str,
        limits: &Limits,
    ) -> Result<(), WriteError> {
        self.check_text(path, Some(target.space), target.kind, text, None, limits)
    }

    /// Checks `text` as the file at `path`, of `kind` in the space folder
    /// `space` (`None` for a shared procedure), as reading does, and the
    /// workspace with it, without the file at `gone`, which a move leaves.
    /// Refuses every error in that file.
    pub(super) fn check_text(
        &self,
        path: &str,
        space: Option<&str>,
        kind: Kind,
        text: &str,
        gone: Option<&str>,
        limits: &Limits,
    ) -> Result<(), WriteError> {
        let raw = RawFile {
            path: path.to_owned(),
            place: Place {
                space: space.map(str::to_owned),
                expected: Expected::Object(kind),
            },
            bytes: text.as_bytes().to_vec(),
        };
        let (document, mut problems) = crate::workspace::load(raw, limits);
        if matches!(
            document.object_file().and_then(|f| f.object.as_ref()),
            Some(Object::Resource(r)) if r.source.is_some()
        ) {
            return Err(WriteError::NotEditable(NotEditable::Generated));
        }
        let mut documents: Vec<Document> = self
            .documents()
            .iter()
            .filter(|d| d.path != path && Some(d.path.as_str()) != gone)
            .cloned()
            .collect();
        documents.push(document);
        let index = Index::new(&documents);
        problems.extend(
            crate::check::workspace(&documents, &index)
                .into_iter()
                .filter(|p| p.file.as_deref() == Some(path) || in_cycle(p, path)),
        );
        let errors: Vec<Diagnostic> = problems
            .into_iter()
            .filter(|p| p.severity() == Severity::Error)
            .collect();
        if errors.is_empty() {
            Ok(())
        } else {
            Err(WriteError::Invalid(errors))
        }
    }
}

/// Whether `path` is one of the files of a loop that the check reports at
/// another file of the loop: the loop is then this file's error too, or a
/// save of the other end would close it unseen.
fn in_cycle(problem: &Diagnostic, path: &str) -> bool {
    matches!(
        problem.code,
        Code::ParentCycle | Code::ExtendsCycle | Code::RouteCycle
    ) && problem.related.iter().any(|r| r.file == path)
}

/// A new version 4 UUID, in lowercase with hyphens, from the system's
/// random source.
pub(super) fn new_uuid() -> Result<String, WriteError> {
    let mut bytes = [0u8; 16];
    std::fs::File::open("/dev/urandom")?.read_exact(&mut bytes)?;
    bytes[6] = (bytes[6] & 0x0f) | 0x40;
    bytes[8] = (bytes[8] & 0x3f) | 0x80;
    let hex: String = bytes.iter().fold(String::new(), |mut hex, b| {
        let _ = write!(hex, "{b:02x}");
        hex
    });
    Ok(format!(
        "{}-{}-{}-{}-{}",
        &hex[..8],
        &hex[8..12],
        &hex[12..16],
        &hex[16..20],
        &hex[20..]
    ))
}

/// Sets a text field, or leaves it out when it is `None` or empty.
pub(super) fn set_text(map: &mut Map<String, Value>, key: &str, value: Option<&str>) {
    match value {
        Some(text) if !text.is_empty() => {
            map.insert(key.to_owned(), Value::String(text.to_owned()));
        }
        _ => {
            map.remove(key);
        }
    }
}

pub(super) fn set_list(map: &mut Map<String, Value>, key: &str, items: &[String]) {
    if items.is_empty() {
        map.remove(key);
    } else {
        map.insert(
            key.to_owned(),
            Value::Array(items.iter().cloned().map(Value::String).collect()),
        );
    }
}

pub(super) fn set_value(map: &mut Map<String, Value>, key: &str, value: Option<Value>) {
    match value {
        Some(value) => {
            map.insert(key.to_owned(), value);
        }
        None => {
            map.remove(key);
        }
    }
}

/// The fields every object starts with.
pub(super) fn start(raw: Option<&Value>, kind: Kind, id: &Id) -> Map<String, Value> {
    if let Some(map) = raw.and_then(Value::as_object) {
        map.clone()
    } else {
        let mut map = Map::new();
        map.insert("schema".to_owned(), Value::from("leyline/v0"));
        map.insert("kind".to_owned(), Value::from(kind.as_str()));
        map.insert("id".to_owned(), Value::from(id.as_str()));
        map
    }
}

fn login_value(login: &Login) -> Value {
    serde_json::to_value(login).unwrap_or(Value::Null)
}

fn protocol_defaults(defaults: Option<&ProtocolDefaults>) -> Option<Value> {
    let defaults = defaults?;
    let mut map = Map::new();
    set_value(&mut map, "login", defaults.login.as_ref().map(login_value));
    set_value(&mut map, "port", defaults.port.map(Value::from));
    set_text(&mut map, "route", defaults.route.as_ref().map(Id::as_str));
    (!map.is_empty()).then_some(Value::Object(map))
}

fn route_defaults(defaults: Option<&RouteDefaults>) -> Option<Value> {
    let route = defaults?.route.as_ref()?;
    let mut map = Map::new();
    map.insert("route".to_owned(), Value::from(route.as_str()));
    Some(Value::Object(map))
}

fn defaults_value(defaults: &Defaults) -> Option<Value> {
    let mut map = Map::new();
    set_value(&mut map, "ssh", protocol_defaults(defaults.ssh.as_ref()));
    set_value(&mut map, "rdp", protocol_defaults(defaults.rdp.as_ref()));
    set_value(
        &mut map,
        "winbox",
        protocol_defaults(defaults.winbox.as_ref()),
    );
    set_value(&mut map, "web", route_defaults(defaults.web.as_ref()));
    set_value(&mut map, "sftp", route_defaults(defaults.sftp.as_ref()));
    set_value(&mut map, "telnet", route_defaults(defaults.telnet.as_ref()));
    set_value(&mut map, "vnc", route_defaults(defaults.vnc.as_ref()));
    (!map.is_empty()).then_some(Value::Object(map))
}

/// The fields that a space's or location's form holds.
const SPACE_KEYS: &[&str] = &["name", "description", "colour", "tags", "defaults"];
/// The fields that a resource's form holds.
const RESOURCE_KEYS: &[&str] = &[
    "name",
    "type",
    "description",
    "colour",
    "category",
    "platform",
    "version",
    "model",
    "serial",
    "status",
    "location",
    "parent",
    "address",
    "tags",
    "access",
    "links",
];
/// The fields that an access entry's form holds.
const ACCESS_KEYS: &[&str] = &[
    "label",
    "protocol",
    "host",
    "port",
    "url",
    "login",
    "route",
    "connector",
    "emergency",
];

/// The object's new value. A field of an existing object that the form
/// did not change keeps the value it was read with, so a save does not
/// touch it: the form cannot tell `tags: []`, `access: []` or
/// `defaults: {}` from a missing field.
fn object_value(
    raw: Option<&Value>,
    read: Option<&Object>,
    form: ObjectForm<'_>,
    id: &Id,
) -> Result<Value, WriteError> {
    let (mut value, before) = match form {
        ObjectForm::Space(form) => (
            space_value(raw, form, id),
            match read {
                Some(Object::Space(space)) => Some(space_value(raw, &SpaceForm::of(space), id)),
                _ => None,
            },
        ),
        ObjectForm::Location(form) => (
            location_value(raw, form, id),
            match read {
                Some(Object::Location(location)) => {
                    Some(location_value(raw, &LocationForm::of(location), id))
                }
                _ => None,
            },
        ),
        ObjectForm::Resource(form) => (
            resource_value(raw, form, id)?,
            match read {
                Some(Object::Resource(resource)) => {
                    Some(resource_value(raw, &ResourceForm::of(resource), id)?)
                }
                _ => None,
            },
        ),
    };
    let (Some(Value::Object(raw)), Some(Value::Object(before)), Value::Object(new)) =
        (raw, &before, &mut value)
    else {
        return Ok(value);
    };
    let keys = match form {
        ObjectForm::Space(_) | ObjectForm::Location(_) => SPACE_KEYS,
        ObjectForm::Resource(_) => RESOURCE_KEYS,
    };
    keep_unchanged(new, raw, before, keys);
    Ok(value)
}

/// Puts back each of `keys` as it was read where the form's value is the
/// one the form was made with.
pub(super) fn keep_unchanged(
    new: &mut Map<String, Value>,
    raw: &Map<String, Value>,
    before: &Map<String, Value>,
    keys: &[&str],
) {
    for key in keys {
        if new.get(*key) == before.get(*key) {
            match raw.get(*key) {
                Some(value) => {
                    new.insert((*key).to_owned(), value.clone());
                }
                None => {
                    new.remove(*key);
                }
            }
        }
    }
}

fn space_value(raw: Option<&Value>, form: &SpaceForm, id: &Id) -> Value {
    area_value(
        raw,
        Kind::Space,
        id,
        &Area {
            name: &form.name,
            description: form.description.as_deref(),
            colour: form.colour,
            tags: &form.tags,
            defaults: &form.defaults,
        },
    )
}

fn location_value(raw: Option<&Value>, form: &LocationForm, id: &Id) -> Value {
    area_value(
        raw,
        Kind::Location,
        id,
        &Area {
            name: &form.name,
            description: form.description.as_deref(),
            colour: form.colour,
            tags: &form.tags,
            defaults: &form.defaults,
        },
    )
}

/// The fields that a space's and a location's forms have in common.
struct Area<'a> {
    name: &'a str,
    description: Option<&'a str>,
    colour: Option<Colour>,
    tags: &'a [String],
    defaults: &'a Defaults,
}

/// A space's or a location's fields: they have the same ones.
fn area_value(raw: Option<&Value>, kind: Kind, id: &Id, area: &Area<'_>) -> Value {
    let mut map = start(raw, kind, id);
    map.insert("name".to_owned(), Value::from(area.name));
    set_text(&mut map, "description", area.description);
    set_text(&mut map, "colour", area.colour.map(Colour::as_str));
    set_list(&mut map, "tags", area.tags);
    set_value(&mut map, "defaults", defaults_value(area.defaults));
    Value::Object(map)
}

fn resource_value(raw: Option<&Value>, form: &ResourceForm, id: &Id) -> Result<Value, WriteError> {
    let mut map = start(raw, Kind::Resource, id);
    map.insert("name".to_owned(), Value::from(form.name.as_str()));
    map.insert(
        "type".to_owned(),
        Value::from(match form.resource_type {
            ResourceType::Device => "device",
            ResourceType::Service => "service",
        }),
    );
    set_text(&mut map, "description", form.description.as_deref());
    set_text(&mut map, "colour", form.colour.map(Colour::as_str));
    set_text(&mut map, "category", form.category.as_deref());
    set_text(&mut map, "platform", form.platform.as_deref());
    set_text(&mut map, "version", form.version.as_deref());
    set_text(&mut map, "model", form.model.as_deref());
    set_text(&mut map, "serial", form.serial.as_deref());
    // `active` is the default: written only where the file has a status.
    if form.status != Status::Active || map.contains_key("status") {
        map.insert("status".to_owned(), Value::from(status(form.status)));
    }
    set_text(&mut map, "location", form.location.as_ref().map(Id::as_str));
    set_text(&mut map, "parent", form.parent.as_ref().map(Id::as_str));
    set_text(&mut map, "address", form.address.as_deref());
    set_list(&mut map, "tags", &form.tags);
    let old: Vec<Value> = map
        .get("access")
        .and_then(Value::as_array)
        .cloned()
        .unwrap_or_default();
    let access = access_values(&old, &form.access)?;
    set_value(
        &mut map,
        "access",
        (!access.is_empty()).then_some(Value::Array(access)),
    );
    set_value(
        &mut map,
        "links",
        (!form.links.is_empty()).then(|| Value::Array(form.links.iter().map(link_value).collect())),
    );
    Ok(Value::Object(map))
}

fn link_value(link: &Link) -> Value {
    let mut map = Map::new();
    let relation = match link.relation {
        Relation::RunsOn => "runs-on",
        Relation::DependsOn => "depends-on",
        Relation::Related => "related",
    };
    map.insert("relation".to_owned(), Value::from(relation));
    map.insert("space".to_owned(), Value::from(link.space.as_str()));
    map.insert("resource".to_owned(), Value::from(link.resource.as_str()));
    Value::Object(map)
}

fn status(status: Status) -> &'static str {
    match status {
        Status::Discovered => "discovered",
        Status::Active => "active",
        Status::Planned => "planned",
        Status::Retired => "retired",
    }
}

fn access_values(old: &[Value], forms: &[AccessForm]) -> Result<Vec<Value>, WriteError> {
    let id_of = |v: &Value| v.get("id").and_then(Value::as_str).map(str::to_owned);
    // Ids that a new entry may not take: every id in the file and the form.
    let mut taken: Vec<String> = old.iter().filter_map(id_of).collect();
    taken.extend(forms.iter().filter_map(|f| f.id.clone()));
    let mut out = Vec::with_capacity(forms.len());
    for form in forms {
        let mut map = if let Some(id) = &form.id {
            old.iter()
                .find(|v| id_of(v).as_deref() == Some(id))
                .and_then(Value::as_object)
                .cloned()
                .ok_or_else(|| WriteError::NotEditable(NotEditable::NoSuchAccess(id.clone())))?
        } else {
            let id = new_access_id(form.protocol, &taken);
            taken.push(id.clone());
            let mut map = Map::new();
            map.insert("id".to_owned(), Value::String(id));
            map
        };
        set_text(&mut map, "label", form.label.as_deref());
        map.insert("protocol".to_owned(), Value::from(form.protocol.as_str()));
        set_text(&mut map, "host", form.host.as_deref());
        set_value(&mut map, "port", form.port.map(Value::from));
        set_text(&mut map, "url", form.url.as_deref());
        set_value(&mut map, "login", form.login.as_ref().map(login_value));
        set_text(&mut map, "route", form.route.as_ref().map(Id::as_str));
        set_text(&mut map, "connector", form.connector.as_deref());
        set_value(
            &mut map,
            "emergency",
            form.emergency.then_some(Value::Bool(true)),
        );
        out.push(Value::Object(map));
    }
    Ok(out)
}

/// An access entry's id is a slug, unique within its resource (schema v0):
/// the protocol, then `-2`, `-3` and so on.
fn new_access_id(protocol: Protocol, taken: &[String]) -> String {
    let base = protocol.as_str();
    if !taken.iter().any(|t| t == base) {
        return base.to_owned();
    }
    // `taken` has fewer ids than the numbers tried, so one is free.
    (2..=taken.len() + 2)
        .map(|n| format!("{base}-{n}"))
        .find(|id| !taken.contains(id))
        .unwrap_or_else(|| base.to_owned())
}

/// Every text field of the object that looks like it holds a secret,
/// also those the form does not show: a secret in the file is a problem
/// whichever field holds it.
pub(super) fn suspected_fields(value: &Value, kind: Kind) -> Vec<SuspectedField> {
    let mut found = Vec::new();
    walk(value, "", &mut found);
    for field in &mut found {
        field.in_form = in_form(kind, &field.field);
    }
    found
}

/// Whether the form of `kind` shows the field at `pointer`.
fn in_form(kind: Kind, pointer: &str) -> bool {
    let mut parts = pointer.split('/').skip(1);
    let top = parts.next().unwrap_or_default();
    match kind {
        Kind::Space | Kind::Location => SPACE_KEYS.contains(&top),
        Kind::Resource if top == "access" => {
            parts.next().is_some_and(|i| i.parse::<usize>().is_ok())
                && parts.next().is_some_and(|key| ACCESS_KEYS.contains(&key))
        }
        Kind::Resource => RESOURCE_KEYS.contains(&top),
        Kind::Procedure => super::procedure::in_form(pointer),
        _ => false,
    }
}

fn walk(value: &Value, pointer: &str, found: &mut Vec<SuspectedField>) {
    match value {
        Value::String(text) => {
            for suspect in suspected_secrets(text) {
                found.push(SuspectedField {
                    field: pointer.to_owned(),
                    line: suspect.line,
                    kind: suspect.kind,
                    in_form: false,
                });
            }
        }
        Value::Array(items) => {
            for (index, item) in items.iter().enumerate() {
                walk(item, &pointer_join(pointer, &index.to_string()), found);
            }
        }
        Value::Object(map) => {
            for (key, item) in map {
                walk(item, &pointer_join(pointer, key), found);
            }
        }
        _ => {}
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_new_uuid_is_version_4_and_new_each_time() {
        let a = new_uuid().expect("uuid");
        let b = new_uuid().expect("uuid");
        assert_ne!(a, b);
        assert_eq!(a.len(), 36);
        assert_eq!(&a[14..15], "4");
        assert!(matches!(&a[19..20], "8" | "9" | "a" | "b"));
        assert!(
            a.chars()
                .all(|c| c == '-' || c.is_ascii_digit() || ('a'..='f').contains(&c))
        );
    }

    #[test]
    fn a_field_is_in_the_form_by_its_pointer() {
        assert!(in_form(Kind::Resource, "/name"));
        assert!(in_form(Kind::Resource, "/tags/0"));
        assert!(in_form(Kind::Resource, "/access/1/label"));
        assert!(in_form(Kind::Resource, "/access/0/login/user"));
        assert!(!in_form(Kind::Resource, "/access/0/identity/tls_spki/0"));
        assert!(!in_form(Kind::Resource, "/facts/banner"));
        assert!(in_form(Kind::Resource, "/description"));
        assert!(in_form(Kind::Space, "/description"));
        assert!(in_form(Kind::Space, "/defaults/ssh/login/slot"));
        assert!(!in_form(Kind::Space, "/facts/x"));
        assert!(in_form(Kind::Procedure, "/applies_to/platforms/0"));
        assert!(!in_form(Kind::Procedure, "/sources/0"));
        assert!(!in_form(Kind::Procedure, "/applies_to/versions"));
    }

    #[test]
    fn a_new_access_id_is_its_protocol_unless_taken() {
        let taken = vec!["ssh".to_owned(), "ssh-2".to_owned()];
        assert_eq!(new_access_id(Protocol::Web, &taken), "web");
        assert_eq!(new_access_id(Protocol::Ssh, &taken), "ssh-3");
    }
}
