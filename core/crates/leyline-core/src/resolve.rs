//! Inherited values: what each access entry of a resource really uses, and
//! where each value comes from.
//!
//! The rules are those of the data model (`docs/data-model.md`):
//!
//! - For `ssh`, `rdp` and `winbox`, the nearest port, route and login win,
//!   in the order access entry, location, space.
//! - For `web`, only the route is inherited. The URL and the login are the
//!   entry's own.
//! - `mcp` inherits nothing.
//! - A login comes as a whole from one place. Parts of two logins are never
//!   combined.
//! - An emergency access entry never inherits a login.
//! - The entry's `host` overrides the resource's `address`.
//!
//! The resolver never guesses. If a level that could give a value cannot be
//! read, for example a `location` that does not resolve or a `space.yml` with
//! errors, the value is [`Resolved::Unknown`]. The resolver does not skip to
//! the next level, because the level that it cannot read might set the value.

use std::collections::HashMap;
use std::fmt;

use crate::layout::Expected;
use crate::model::{
    Access, Colour, Defaults, Id, Identity, Kind, Login, Object, Protocol, ProtocolDefaults,
    Resource, RouteType,
};
use crate::workspace::{Document, ObjectFile};

/// Where a value can come from, from the nearest to the farthest.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub enum Level {
    /// The access entry itself.
    Access,
    /// The resource. Only its `address` is used, as the host.
    Resource,
    /// The `defaults` of the resource's location.
    Location,
    /// The `defaults` of the resource's space.
    Space,
}

impl Level {
    /// The stable name used in output: `access`, `resource`, `location` or `space`.
    #[must_use]
    pub fn as_str(self) -> &'static str {
        match self {
            Level::Access => "access",
            Level::Resource => "resource",
            Level::Location => "location",
            Level::Space => "space",
        }
    }
}

impl fmt::Display for Level {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(self.as_str())
    }
}

/// The place in a file that sets a value.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Place {
    /// The level that sets the value.
    pub level: Level,
    /// The id of the object that holds the value: the resource for
    /// [`Level::Access`] and [`Level::Resource`], otherwise the location or
    /// the space.
    pub id: Id,
    /// The file, relative to the workspace, with `/` between parts.
    pub file: String,
    /// A JSON Pointer (RFC 6901) to the value in the file.
    pub pointer: String,
    /// The line of the value, from 1, if known.
    pub line: Option<u32>,
}

/// One value of an access entry after inheritance.
#[derive(Clone, Debug, PartialEq)]
pub enum Resolved<T> {
    /// The value, and the place that sets it.
    Set {
        /// The value as written.
        value: T,
        /// Where it is written.
        from: Place,
    },
    /// No level sets the value. Local settings, the picker or the program
    /// decide, as the data model describes.
    NotSet,
    /// The value cannot be known, because this level could not be read. The
    /// resource's `space` or `location` says why.
    Unknown {
        /// The level that could not be read.
        level: Level,
    },
}

impl<T> Resolved<T> {
    /// The value, if one is set.
    #[must_use]
    pub fn value(&self) -> Option<&T> {
        match self {
            Resolved::Set { value, .. } => Some(value),
            _ => None,
        }
    }

    /// The place that sets the value, if one does.
    #[must_use]
    pub fn source(&self) -> Option<&Place> {
        match self {
            Resolved::Set { from, .. } => Some(from),
            _ => None,
        }
    }

    /// Whether the value cannot be known.
    #[must_use]
    pub fn is_unknown(&self) -> bool {
        matches!(self, Resolved::Unknown { .. })
    }

    fn map<U>(self, f: impl FnOnce(T) -> U) -> Resolved<U> {
        match self {
            Resolved::Set { value, from } => Resolved::Set {
                value: f(value),
                from,
            },
            Resolved::NotSet => Resolved::NotSet,
            Resolved::Unknown { level } => Resolved::Unknown { level },
        }
    }
}

/// Why a reference, or the file of a space, cannot be used.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub enum Unresolved {
    /// No object that could be read has the id.
    NotFound,
    /// More than one file has the id.
    DuplicateId,
    /// The object with the id is of another kind.
    WrongKind,
    /// The object is in another space.
    OutsideSpace,
    /// The file has errors, so its values cannot be read.
    FileHasErrors,
    /// The file does not exist. Only for `space.yml`.
    FileMissing,
}

impl Unresolved {
    /// The stable name used in output, for example `not-found`.
    #[must_use]
    pub fn as_str(self) -> &'static str {
        match self {
            Unresolved::NotFound => "not-found",
            Unresolved::DuplicateId => "duplicate-id",
            Unresolved::WrongKind => "wrong-kind",
            Unresolved::OutsideSpace => "outside-space",
            Unresolved::FileHasErrors => "file-has-errors",
            Unresolved::FileMissing => "file-missing",
        }
    }

    /// A short explanation for people.
    #[must_use]
    pub fn describe(self) -> &'static str {
        match self {
            Unresolved::NotFound => "no object that could be read has this id",
            Unresolved::DuplicateId => "more than one file has this id",
            Unresolved::WrongKind => "the object with this id is of another kind",
            Unresolved::OutsideSpace => "the object is in another space",
            Unresolved::FileHasErrors => "the file has errors",
            Unresolved::FileMissing => "the file does not exist",
        }
    }
}

impl fmt::Display for Unresolved {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(self.as_str())
    }
}

/// A reference to a location or a route, and what it names.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Reference {
    /// The id as written.
    pub id: Id,
    /// The name of the object, as written, if a file with the id was found.
    pub name: Option<String>,
    /// The file with the id, if exactly one was found.
    pub file: Option<String>,
    /// Why the reference cannot be used, or `None` if it resolves.
    pub problem: Option<Unresolved>,
    /// The type of the route, if this is a route that resolves. `None` for
    /// a location, and for a route that cannot be used.
    pub route_type: Option<RouteType>,
}

impl Reference {
    /// Whether this is a route of type `direct` that resolves. Such a route
    /// has nothing to check before route checks are built (ADR 0008,
    /// proposed), so an entry that uses it connects as an entry without a
    /// route does. Any other route, or one that cannot be read, is not.
    #[must_use]
    pub fn is_direct_route(&self) -> bool {
        self.problem.is_none() && self.route_type == Some(RouteType::Direct)
    }
}

/// The space that holds a resource.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct SpaceInfo {
    /// The space folder, the `<space>` in `spaces/<space>/`.
    pub folder: String,
    /// The space's `space.yml`.
    pub file: String,
    /// The id as written, if the file has one.
    pub id: Option<Id>,
    /// The name as written, if the file has one.
    pub name: Option<String>,
    /// Why the space's defaults cannot be read, or `None` if they can.
    pub problem: Option<Unresolved>,
}

/// The colour that a resource shows, and the level that set it (ADR 0033).
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct EffectiveColour {
    /// The colour.
    pub colour: Colour,
    /// [`Level::Resource`], [`Level::Location`] or [`Level::Space`].
    pub from: Level,
}

/// A resource with the inherited values of its access entries.
#[derive(Clone, Debug, PartialEq)]
pub struct ResolvedResource {
    /// The resource's id.
    pub id: Id,
    /// The resource's name.
    pub name: String,
    /// The resource's file.
    pub file: String,
    /// The space that holds the resource.
    pub space: SpaceInfo,
    /// The resource's location, if it names one.
    pub location: Option<Reference>,
    /// The colour the resource shows: its own, else its location's, else its
    /// space's. `None` if none of them has one, or if the one that decides
    /// cannot be read.
    pub colour: Option<EffectiveColour>,
    /// The access entries, in the order of the file.
    pub access: Vec<ResolvedAccess>,
}

impl ResolvedResource {
    /// Whether every value is known and every reference resolves.
    #[must_use]
    pub fn complete(&self) -> bool {
        self.space.problem.is_none()
            && self.location.as_ref().is_none_or(|l| l.problem.is_none())
            && self.access.iter().all(ResolvedAccess::complete)
    }
}

/// An access entry with every value that it uses, and where each comes from.
#[derive(Clone, Debug, PartialEq)]
pub struct ResolvedAccess {
    /// The entry's id, unique within the resource.
    pub id: String,
    /// The entry's label, if it has one.
    pub label: Option<String>,
    /// The protocol.
    pub protocol: Protocol,
    /// Whether the entry is for emergencies only.
    pub emergency: bool,
    /// The entry's `host`, or else the resource's `address`. Never inherited
    /// by a `web` entry, which uses its URL.
    pub host: Resolved<String>,
    /// The port.
    pub port: Resolved<u16>,
    /// The route.
    pub route: Resolved<Reference>,
    /// The suggested login, as a whole.
    pub login: Resolved<Login>,
    /// The URL of a `web` entry. Always the entry's own.
    pub url: Option<String>,
    /// The connector of an `mcp` entry. Always the entry's own.
    pub connector: Option<String>,
    /// The expected identity. Always the entry's own.
    pub identity: Option<Identity>,
}

impl ResolvedAccess {
    /// Whether every value is known and the route resolves.
    #[must_use]
    pub fn complete(&self) -> bool {
        !self.host.is_unknown()
            && !self.port.is_unknown()
            && !self.login.is_unknown()
            && match &self.route {
                Resolved::Set { value, .. } => value.problem.is_none(),
                Resolved::NotSet => true,
                Resolved::Unknown { .. } => false,
            }
    }
}

/// A resource that a lookup found more than once.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Candidate {
    /// The id as written, if the file has one.
    pub id: Option<String>,
    /// The name as written, if the file has one.
    pub name: Option<String>,
    /// The file.
    pub file: String,
}

/// Why a resource could not be found or resolved.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum LookupError {
    /// No resource has this id or name.
    NotFound {
        /// The id or name that was looked for.
        query: String,
    },
    /// Several resources have this name, or one has it as its id and
    /// another as its name.
    Ambiguous {
        /// The id or name that was looked for.
        query: String,
        /// Every resource that matches, in path order.
        candidates: Vec<Candidate>,
    },
    /// Several files have this id.
    DuplicateId {
        /// The id.
        id: Id,
        /// The files that have it.
        files: Vec<String>,
    },
    /// The object with this id is not a resource.
    NotAResource {
        /// The id.
        id: Id,
        /// Its kind, if the file names a valid one.
        kind: Option<Kind>,
        /// Its file.
        file: String,
    },
    /// The resource's file has errors, so its values cannot be read.
    Unreadable {
        /// The file.
        file: String,
    },
}

impl fmt::Display for LookupError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            LookupError::NotFound { query } => {
                write!(f, "no resource has the id or name `{query}`")
            }
            LookupError::Ambiguous { query, candidates } => {
                write!(f, "`{query}` matches {} resources:", candidates.len())?;
                for candidate in candidates {
                    write!(
                        f,
                        " `{}` ({}, {});",
                        candidate.name.as_deref().unwrap_or("no name"),
                        candidate.id.as_deref().unwrap_or("no id"),
                        candidate.file
                    )?;
                }
                f.write_str(" name one by its id")
            }
            LookupError::DuplicateId { id, files } => write!(
                f,
                "{} files have the id {id}: {}. Each object needs its own id; run `leyline check`",
                files.len(),
                files.join(", ")
            ),
            LookupError::NotAResource { id, kind, file } => match kind {
                Some(kind) => write!(f, "{id} is a {kind} ({file}), not a resource"),
                None => write!(f, "{id} ({file}) is not a resource"),
            },
            LookupError::Unreadable { file } => write!(
                f,
                "the resource file {file} has errors, so its values cannot be read; run `leyline check`"
            ),
        }
    }
}

impl std::error::Error for LookupError {}

/// The fields that an access entry can inherit.
#[derive(Clone, Copy, PartialEq, Eq)]
enum Field {
    Port,
    Route,
    Login,
}

impl Field {
    fn as_str(self) -> &'static str {
        match self {
            Field::Port => "port",
            Field::Route => "route",
            Field::Login => "login",
        }
    }
}

/// Whether an access entry inherits a field. This is the rule of the data
/// model, in one place.
fn inherits(access: &Access, field: Field) -> bool {
    match access.protocol {
        Protocol::Ssh | Protocol::Rdp | Protocol::Winbox => {
            !(field == Field::Login && access.emergency)
        }
        Protocol::Web | Protocol::Sftp | Protocol::Telnet | Protocol::Vnc => field == Field::Route,
        Protocol::Mcp => false,
    }
}

/// The defaults for `ssh`, `rdp` or `winbox`.
fn protocol_defaults(defaults: &Defaults, protocol: Protocol) -> Option<&ProtocolDefaults> {
    match protocol {
        Protocol::Ssh => defaults.ssh.as_ref(),
        Protocol::Rdp => defaults.rdp.as_ref(),
        Protocol::Winbox => defaults.winbox.as_ref(),
        Protocol::Web | Protocol::Sftp | Protocol::Telnet | Protocol::Vnc | Protocol::Mcp => None,
    }
}

fn default_route(defaults: &Defaults, protocol: Protocol) -> Option<&Id> {
    match protocol {
        Protocol::Web => defaults.web.as_ref()?.route.as_ref(),
        Protocol::Sftp => defaults.sftp.as_ref()?.route.as_ref(),
        Protocol::Telnet => defaults.telnet.as_ref()?.route.as_ref(),
        Protocol::Vnc => defaults.vnc.as_ref()?.route.as_ref(),
        _ => protocol_defaults(defaults, protocol)?.route.as_ref(),
    }
}

/// The object that holds a value, to point at the value in its file.
#[derive(Clone, Copy)]
struct Owner<'a> {
    level: Level,
    id: &'a Id,
    document: &'a Document,
}

impl Owner<'_> {
    fn place(&self, pointer: String) -> Place {
        let line = self
            .document
            .object_file()
            .and_then(|f| f.position(&pointer))
            .map(|p| p.line);
        Place {
            level: self.level,
            id: self.id.clone(),
            file: self.document.path.clone(),
            pointer,
            line,
        }
    }
}

/// The defaults of a location or a space, as far as they could be read.
enum Defaulting<'a> {
    /// The resource names no location.
    Absent,
    /// The level could not be read.
    Unknown(Level),
    /// The level was read. It may have no defaults.
    Known {
        defaults: Option<&'a Defaults>,
        owner: Owner<'a>,
    },
}

/// The levels above the access entries of one resource.
struct Chain<'a> {
    folder: &'a str,
    resource: Owner<'a>,
    location: Defaulting<'a>,
    space: Defaulting<'a>,
}

impl<'a> Chain<'a> {
    /// The nearest value that the location or the space sets for a field the
    /// entry does not set itself.
    fn inherit<T>(
        &self,
        access: &Access,
        field: Field,
        get: impl Fn(&'a Defaults) -> Option<T>,
    ) -> Resolved<T> {
        if !inherits(access, field) {
            return Resolved::NotSet;
        }
        for level in [&self.location, &self.space] {
            match level {
                Defaulting::Absent => {}
                Defaulting::Unknown(level) => return Resolved::Unknown { level: *level },
                Defaulting::Known { defaults, owner } => {
                    if let Some(value) = defaults.and_then(&get) {
                        let pointer = format!("/defaults/{}/{}", access.protocol, field.as_str());
                        return Resolved::Set {
                            value,
                            from: owner.place(pointer),
                        };
                    }
                }
            }
        }
        Resolved::NotSet
    }
}

/// The documents of a workspace by id, and its space files by folder, as
/// positions in the workspace's list of documents. It is built once, when
/// the workspace is read.
#[derive(Debug, Default)]
pub(crate) struct Index {
    by_id: HashMap<String, Vec<usize>>,
    space_files: HashMap<String, usize>,
}

impl Index {
    pub(crate) fn new(documents: &[Document]) -> Index {
        let mut index = Index::default();
        for (position, document) in documents.iter().enumerate() {
            if document.expected == Expected::Object(Kind::Space)
                && let Some(folder) = &document.space
            {
                index.space_files.insert(folder.clone(), position);
            }
            if let Some(id) = document.object_file().and_then(ObjectFile::id) {
                index.by_id.entry(id.to_owned()).or_default().push(position);
            }
        }
        index
    }

    /// The positions of the documents whose `id` is `id`, as written.
    pub(crate) fn with_id(&self, id: &str) -> &[usize] {
        self.by_id.get(id).map_or(&[], Vec::as_slice)
    }

    /// The position of the `space.yml` of a space folder, if it was read.
    pub(crate) fn space_file(&self, folder: &str) -> Option<usize> {
        self.space_files.get(folder).copied()
    }
}

/// How a resolution treats a `location` that no object has.
#[derive(Clone, Copy, PartialEq, Eq)]
enum MissingLocation {
    /// The values that the location could set are unknown. This is what
    /// the API and `leyline show` report.
    Unknown,
    /// The resource counts as having no location. Only for `check`, which
    /// reports the missing reference itself: a location that does not exist
    /// sets nothing, so the checks of inherited values can still run.
    Absent,
}

/// Resolves inherited values over the documents of one workspace.
pub(crate) struct Resolver<'a> {
    documents: &'a [Document],
    index: &'a Index,
    missing_location: MissingLocation,
}

impl<'a> Resolver<'a> {
    /// A resolver for the API and `leyline show`.
    pub(crate) fn new(documents: &'a [Document], index: &'a Index) -> Resolver<'a> {
        Resolver {
            documents,
            index,
            missing_location: MissingLocation::Unknown,
        }
    }

    /// A resolver for `check`, where a location that does not exist counts
    /// as no location.
    pub(crate) fn for_check(documents: &'a [Document], index: &'a Index) -> Resolver<'a> {
        Resolver {
            missing_location: MissingLocation::Absent,
            ..Resolver::new(documents, index)
        }
    }

    fn with_id(&self, id: &str) -> Vec<&'a Document> {
        self.index
            .by_id
            .get(id)
            .map_or(&[][..], Vec::as_slice)
            .iter()
            .filter_map(|&position| self.documents.get(position))
            .collect()
    }

    /// Finds a resource by its id or by its name. A name must belong to only
    /// one resource of the workspace.
    pub(crate) fn find(&self, query: &str) -> Result<Id, LookupError> {
        let found: Vec<(&Document, &ObjectFile)> = self
            .documents
            .iter()
            .filter_map(|d| d.object_file().map(|f| (d, f)))
            .filter(|(_, f)| f.kind == Some(Kind::Resource))
            .filter(|(_, f)| f.id() == Some(query) || f.name() == Some(query))
            .collect();
        let Some((first, first_file)) = found.first() else {
            // The id of another kind of object says more than "not found".
            if let Some(document) = self.with_id(query).first() {
                return Err(LookupError::NotAResource {
                    id: Id(query.to_owned()),
                    kind: document.object_file().and_then(|f| f.kind),
                    file: document.path.clone(),
                });
            }
            return Err(LookupError::NotFound {
                query: query.to_owned(),
            });
        };
        // Files that share one id are one id that is not unique. Resolving
        // it says so.
        if let Some(id) = first_file.id()
            && found.iter().all(|(_, f)| f.id() == Some(id))
        {
            return Ok(Id(id.to_owned()));
        }
        if found.len() == 1 {
            return Err(LookupError::Unreadable {
                file: first.path.clone(),
            });
        }
        Err(LookupError::Ambiguous {
            query: query.to_owned(),
            candidates: found
                .iter()
                .map(|(d, f)| Candidate {
                    id: f.id().map(str::to_owned),
                    name: f.name().map(str::to_owned),
                    file: d.path.clone(),
                })
                .collect(),
        })
    }

    /// Resolves the resource with this id.
    pub(crate) fn resolve_id(&self, id: &Id) -> Result<ResolvedResource, LookupError> {
        let document = match self.with_id(id.as_str())[..] {
            [] => {
                return Err(LookupError::NotFound {
                    query: id.to_string(),
                });
            }
            [document] => document,
            ref several => {
                return Err(LookupError::DuplicateId {
                    id: id.clone(),
                    files: several.iter().map(|d| d.path.clone()).collect(),
                });
            }
        };
        if let (Some(Object::Resource(resource)), Some(folder)) =
            (document.object(), document.space.as_deref())
        {
            return Ok(self.resolve(folder, document, resource));
        }
        let kind = document.object_file().and_then(|f| f.kind);
        let file = document.path.clone();
        Err(if kind == Some(Kind::Resource) {
            LookupError::Unreadable { file }
        } else {
            LookupError::NotAResource {
                id: id.clone(),
                kind,
                file,
            }
        })
    }

    /// Resolves a resource read from `document`, in the space `folder`.
    pub(crate) fn resolve(
        &self,
        folder: &'a str,
        document: &'a Document,
        resource: &'a Resource,
    ) -> ResolvedResource {
        let (space, space_defaults) = self.space(folder);
        let (location, location_defaults) = match &resource.location {
            None => (None, Defaulting::Absent),
            Some(id) => {
                let (reference, found) = self.reference(id, Kind::Location, folder);
                let defaulting = match found {
                    Some((document, Object::Location(location))) => Defaulting::Known {
                        defaults: location.defaults.as_ref(),
                        owner: Owner {
                            level: Level::Location,
                            id: &location.id,
                            document,
                        },
                    },
                    _ if reference.problem == Some(Unresolved::NotFound)
                        && self.missing_location == MissingLocation::Absent =>
                    {
                        Defaulting::Absent
                    }
                    _ => Defaulting::Unknown(Level::Location),
                };
                (Some(reference), defaulting)
            }
        };
        let colour = self.colour(folder, resource);
        let chain = Chain {
            folder,
            resource: Owner {
                level: Level::Access,
                id: &resource.id,
                document,
            },
            location: location_defaults,
            space: space_defaults,
        };
        ResolvedResource {
            id: resource.id.clone(),
            name: resource.name.clone(),
            file: document.path.clone(),
            space,
            location,
            colour,
            access: resource
                .access
                .iter()
                .enumerate()
                .map(|(index, access)| self.entry(&chain, resource, index, access))
                .collect(),
        }
    }

    /// The colour that the resource with this id shows, as
    /// [`Workspace::effective_colour`] says.
    pub(crate) fn colour_of(&self, id: &Id) -> Option<EffectiveColour> {
        let [document] = self.with_id(id.as_str())[..] else {
            return None;
        };
        match (document.object(), document.space.as_deref()) {
            (Some(Object::Resource(resource)), Some(folder)) => self.colour(folder, resource),
            _ => None,
        }
    }

    /// The colour of a resource: its own, else its location's, else its
    /// space's. A location or a space that cannot be read might set one, so
    /// it gives `None` and is never skipped.
    fn colour(&self, folder: &str, resource: &Resource) -> Option<EffectiveColour> {
        let found = |colour, from| Some(EffectiveColour { colour, from });
        if let Some(colour) = resource.colour {
            return found(colour, Level::Resource);
        }
        if let Some(id) = &resource.location {
            match self.reference(id, Kind::Location, folder).1 {
                Some((_, Object::Location(location))) => {
                    if let Some(colour) = location.colour {
                        return found(colour, Level::Location);
                    }
                }
                _ if self.missing_location == MissingLocation::Absent
                    && self.with_id(id.as_str()).is_empty() => {}
                _ => return None,
            }
        }
        let document = self
            .index
            .space_files
            .get(folder)
            .and_then(|&p| self.documents.get(p))?;
        match document.object() {
            Some(Object::Space(space)) => space.colour.and_then(|c| found(c, Level::Space)),
            _ => None,
        }
    }

    fn entry(
        &self,
        chain: &Chain<'a>,
        resource: &'a Resource,
        index: usize,
        access: &'a Access,
    ) -> ResolvedAccess {
        let protocol = access.protocol;
        let own = |field: &str| chain.resource.place(format!("/access/{index}/{field}"));
        let port = match access.port {
            Some(port) => Resolved::Set {
                value: port,
                from: own("port"),
            },
            None => chain.inherit(access, Field::Port, |d| {
                protocol_defaults(d, protocol)?.port
            }),
        };
        let route = match &access.route {
            Some(id) => Resolved::Set {
                value: id,
                from: own("route"),
            },
            None => chain.inherit(access, Field::Route, |d| default_route(d, protocol)),
        }
        .map(|id| {
            let (mut reference, found) = self.reference(id, Kind::Route, chain.folder);
            if let Some((_, Object::Route(route))) = found {
                reference.route_type = Some(route.route_type);
            }
            reference
        });
        let login = match &access.login {
            Some(login) => Resolved::Set {
                value: login.clone(),
                from: own("login"),
            },
            None => chain.inherit(access, Field::Login, |d| {
                protocol_defaults(d, protocol)?.login.clone()
            }),
        };
        let host = match (&access.host, &resource.address) {
            (Some(host), _) => Resolved::Set {
                value: host.clone(),
                from: own("host"),
            },
            (None, Some(address)) if protocol != Protocol::Web => Resolved::Set {
                value: address.clone(),
                from: Owner {
                    level: Level::Resource,
                    ..chain.resource
                }
                .place("/address".to_owned()),
            },
            _ => Resolved::NotSet,
        };
        ResolvedAccess {
            id: access.id.clone(),
            label: access.label.clone(),
            protocol,
            emergency: access.emergency,
            host,
            port,
            route,
            login,
            url: access.url.clone(),
            connector: access.connector.clone(),
            identity: access.identity.clone(),
        }
    }

    /// The space in `folder`, and its defaults.
    fn space(&self, folder: &str) -> (SpaceInfo, Defaulting<'a>) {
        let space_file = self.index.space_files.get(folder);
        let Some(document) = space_file.and_then(|&p| self.documents.get(p)) else {
            let info = SpaceInfo {
                folder: folder.to_owned(),
                file: format!("spaces/{folder}/space.yml"),
                id: None,
                name: None,
                problem: Some(Unresolved::FileMissing),
            };
            return (info, Defaulting::Unknown(Level::Space));
        };
        let file = document.object_file();
        let mut info = SpaceInfo {
            folder: folder.to_owned(),
            file: document.path.clone(),
            id: file.and_then(ObjectFile::id).map(|id| Id(id.to_owned())),
            name: file.and_then(ObjectFile::name).map(str::to_owned),
            problem: None,
        };
        if let Some(Object::Space(space)) = document.object() {
            let owner = Owner {
                level: Level::Space,
                id: &space.id,
                document,
            };
            let defaults = space.defaults.as_ref();
            (info, Defaulting::Known { defaults, owner })
        } else {
            info.problem = Some(Unresolved::FileHasErrors);
            (info, Defaulting::Unknown(Level::Space))
        }
    }

    /// What a reference from the space `folder` names, and the object if it
    /// can be used.
    fn reference(
        &self,
        id: &Id,
        want: Kind,
        folder: &str,
    ) -> (Reference, Option<(&'a Document, &'a Object)>) {
        let mut reference = Reference {
            id: id.clone(),
            name: None,
            file: None,
            problem: None,
            route_type: None,
        };
        let document = match self.with_id(id.as_str())[..] {
            [document] => document,
            ref found => {
                reference.problem = Some(if found.is_empty() {
                    Unresolved::NotFound
                } else {
                    Unresolved::DuplicateId
                });
                return (reference, None);
            }
        };
        let file = document.object_file();
        reference.name = file.and_then(ObjectFile::name).map(str::to_owned);
        reference.file = Some(document.path.clone());
        reference.problem = Some(if file.and_then(|f| f.kind) != Some(want) {
            Unresolved::WrongKind
        } else if document.space.as_deref() != Some(folder) {
            Unresolved::OutsideSpace
        } else if let Some(object) = document.object() {
            return (reference, Some((document, object)));
        } else {
            Unresolved::FileHasErrors
        });
        (reference, None)
    }
}

#[cfg(test)]
mod tests {
    use std::path::Path;

    use super::*;
    use crate::limits::Limits;
    use crate::workspace::{Content, Workspace};

    fn access(protocol: Protocol, emergency: bool) -> Access {
        Access {
            id: "a".to_owned(),
            label: None,
            protocol,
            host: None,
            port: None,
            url: None,
            login: None,
            route: None,
            connector: None,
            identity: None,
            emergency,
        }
    }

    #[test]
    fn what_each_protocol_inherits() {
        use Field::{Login, Port, Route};
        let table = [
            (Protocol::Ssh, false, [true, true, true]),
            (Protocol::Rdp, false, [true, true, true]),
            (Protocol::Winbox, false, [true, true, true]),
            (Protocol::Ssh, true, [true, true, false]),
            (Protocol::Rdp, true, [true, true, false]),
            (Protocol::Winbox, true, [true, true, false]),
            (Protocol::Web, false, [false, true, false]),
            (Protocol::Web, true, [false, true, false]),
            (Protocol::Sftp, false, [false, true, false]),
            (Protocol::Telnet, true, [false, true, false]),
            (Protocol::Vnc, false, [false, true, false]),
            (Protocol::Mcp, false, [false, false, false]),
        ];
        for (protocol, emergency, expected) in table {
            let entry = access(protocol, emergency);
            let found = [Port, Route, Login].map(|field| inherits(&entry, field));
            assert_eq!(found, expected, "{protocol} emergency={emergency}");
        }
    }

    /// The index that a workspace keeps gives the same results as one built
    /// for each call, and resolving twice gives the same result.
    #[test]
    fn the_kept_index_gives_the_same_results() {
        for name in [
            "inheritance",
            "inheritance-broken",
            "inheritance-check",
            "valid-workspace",
        ] {
            let path = Path::new(env!("CARGO_MANIFEST_DIR"))
                .join("tests/fixtures")
                .join(name);
            let workspace = Workspace::open(&path, &Limits::default()).expect("fixture");
            let documents = workspace.documents();
            let fresh = Index::new(documents);
            let resolver = Resolver::new(documents, &fresh);
            let mut found = 0;
            for file in documents.iter().filter_map(Document::object_file) {
                let queries = [file.id(), file.name()];
                for query in queries.into_iter().flatten() {
                    let kept = workspace.find_resource(query);
                    assert_eq!(kept, resolver.find(query), "{name}: {query}");
                    let Ok(id) = kept else { continue };
                    let first = workspace.resolve_resource(&id);
                    assert_eq!(first, resolver.resolve_id(&id), "{name}: {id}");
                    assert_eq!(first, workspace.resolve_resource(&id), "{name}: {id}");
                    found += usize::from(first.is_ok());
                }
            }
            assert!(found > 0, "{name}");
        }
    }

    /// The schema requires a login on an emergency entry. The resolver
    /// keeps the rule on its own, so an entry without one inherits none.
    #[test]
    fn an_emergency_entry_without_a_login_inherits_none() {
        let path = Path::new(env!("CARGO_MANIFEST_DIR")).join("tests/fixtures/inheritance");
        let workspace = Workspace::open(&path, &Limits::default()).expect("fixture");
        let mut documents = workspace.documents().to_vec();
        let document = documents
            .iter_mut()
            .find(|d| d.path.ends_with("north-server.yml"))
            .expect("north-server");
        let Content::Object(file) = &mut document.content else {
            panic!("object file");
        };
        let Some(Object::Resource(resource)) = &mut file.object else {
            panic!("resource");
        };
        let emergency = resource
            .access
            .iter_mut()
            .find(|a| a.emergency)
            .expect("emergency entry");
        emergency.login = None;
        let id = resource.id.clone();
        let index = Index::new(&documents);
        let resolved = Resolver::new(&documents, &index)
            .resolve_id(&id)
            .expect("resolve");
        let entry = resolved
            .access
            .iter()
            .find(|a| a.emergency)
            .expect("emergency entry");
        // The location and the space both have a login for SSH.
        assert_eq!(entry.login, Resolved::NotSet);
        assert_eq!(entry.port.source().map(|p| p.level), Some(Level::Location));
    }
}
