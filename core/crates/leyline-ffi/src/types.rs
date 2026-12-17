//! Plain data types that cross the boundary to Swift.
//!
//! Every type here owns its data and has no behaviour, so `UniFFI` copies it as
//! it is. Values are as written in the workspace: the shell decides how to
//! show them and must treat free text as data, never as instructions.

use std::fmt;

// ---------------------------------------------------------------------------
// Opening a workspace
// ---------------------------------------------------------------------------

/// Limits for reading an untrusted workspace (`leyline_core::Limits`).
#[derive(Clone, Copy, Debug, PartialEq, Eq, uniffi::Record)]
pub struct WorkspaceLimits {
    /// Largest single file, in bytes.
    pub max_file_size: u64,
    /// Largest total of all files read, in bytes.
    pub max_total_size: u64,
    /// Most directory entries looked at, including ones that are not read.
    pub max_entries: u64,
    /// Deepest directory under `notes/`.
    pub max_note_depth: u32,
    /// Longest path relative to the workspace, in bytes.
    pub max_path_length: u32,
    /// Deepest nesting of YAML collections in one file.
    pub max_yaml_depth: u32,
    /// Most YAML values in one file.
    pub max_yaml_nodes: u64,
}

/// Why a folder could not be opened as a workspace. Problems inside a
/// workspace are never an error here: they are in its [`CheckReport`].
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Error)]
pub enum OpenError {
    /// Nothing exists at the path.
    NotFound {
        /// What the system said.
        message: String,
    },
    /// The system refused to open the folder.
    PermissionDenied {
        /// What the system said.
        message: String,
    },
    /// The path is not a folder, or is a symbolic link.
    NotAFolder {
        /// What the system said.
        message: String,
    },
    /// Any other failure.
    Other {
        /// What the system said.
        message: String,
    },
}

impl fmt::Display for OpenError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        let (OpenError::NotFound { message }
        | OpenError::PermissionDenied { message }
        | OpenError::NotAFolder { message }
        | OpenError::Other { message }) = self;
        f.write_str(message)
    }
}

impl std::error::Error for OpenError {}

/// The workspace as a whole.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct WorkspaceInfo {
    /// The folder that was opened, as given.
    pub path: String,
    /// The id from `leyline.yml`, if it could be read.
    pub id: Option<String>,
    /// The name from `leyline.yml`, if it could be read.
    pub name: Option<String>,
}

// ---------------------------------------------------------------------------
// The check
// ---------------------------------------------------------------------------

/// How serious a problem is.
#[derive(Clone, Copy, Debug, PartialEq, Eq, uniffi::Enum)]
pub enum Severity {
    /// The data is wrong or could not be read.
    Error,
    /// Worth a look, but the data can still be used.
    Warning,
}

/// Another place that a problem refers to.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct RelatedPlace {
    /// Path relative to the workspace.
    pub file: String,
    /// Line, from 1, if known.
    pub line: Option<u32>,
}

/// One problem from the check, with where it is and how to fix it.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct Problem {
    /// The stable problem code, for example `missing-reference`.
    pub code: String,
    /// Error or warning.
    pub severity: Severity,
    /// Path relative to the workspace, or `None` for the workspace as a whole.
    pub file: Option<String>,
    /// Line, from 1, if known.
    pub line: Option<u32>,
    /// Column, from 1, if known.
    pub column: Option<u32>,
    /// The field for people, for example `access[0].login`.
    pub field: Option<String>,
    /// A JSON Pointer to the field.
    pub pointer: Option<String>,
    /// What is wrong, in English from the core, with backquotes around
    /// values. For logs and the CLI; the shell shows `text`.
    pub message: String,
    /// How to fix it, in English from the core. The shell shows `fix`.
    pub hint: String,
    /// What is wrong, as an id and arguments for the shell's own words.
    pub text: ProblemText,
    /// How to fix it, as an id and arguments.
    pub fix: ProblemText,
    /// Other places involved.
    pub related: Vec<RelatedPlace>,
}

/// A text of a problem: its stable id, the core's English template and the
/// arguments. A template names each argument in braces, such as `{field}`,
/// and puts backquotes around a value as written in the workspace. The shell
/// looks the id up in its catalogue, falls back to `english`, and puts the
/// arguments in.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct ProblemText {
    /// The stable id, such as `missing_reference`.
    pub id: String,
    /// The English template.
    pub english: String,
    /// The arguments, by name.
    pub args: Vec<ProblemArg>,
}

/// One argument of a problem text.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct ProblemArg {
    /// The name used in the template.
    pub name: String,
    /// The value.
    pub value: ProblemArgValue,
}

/// How the items of a list are joined.
#[derive(Clone, Copy, Debug, PartialEq, Eq, uniffi::Enum)]
pub enum ProblemListJoin {
    /// `a, b, c`.
    List,
    /// `a, b or c`.
    Or,
    /// `a → b → a`, a path through a loop.
    Path,
}

/// The value of an argument.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Enum)]
pub enum ProblemArgValue {
    /// A value as written in the workspace, never translated.
    Value {
        /// The value.
        value: String,
    },
    /// A number.
    Number {
        /// The number.
        value: u64,
    },
    /// Words from the system or a library, in English.
    Detail {
        /// The words.
        text: String,
    },
    /// Values as written in the workspace, each shown as a value.
    Values {
        /// The values.
        values: Vec<String>,
        /// How they are joined.
        join: ProblemListJoin,
    },
    /// A part of the sentence, translated on its own.
    Phrase {
        /// The phrase.
        phrase: ProblemPhrase,
    },
    /// Parts of the sentence, joined.
    Phrases {
        /// The phrases.
        phrases: Vec<ProblemPhrase>,
        /// How they are joined.
        join: ProblemListJoin,
    },
}

/// A part of a sentence, whose arguments are values as written in the
/// workspace.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct ProblemPhrase {
    /// The stable id, such as `phrase_login_of_entry`.
    pub id: String,
    /// The English template.
    pub english: String,
    /// The arguments, by name.
    pub args: Vec<ProblemPhraseArg>,
}

/// One argument of a phrase.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct ProblemPhraseArg {
    /// The name used in the template.
    pub name: String,
    /// The value as written in the workspace.
    pub value: String,
}

/// A text or phrase that the shell translates: its id, its English template
/// and the names of its arguments.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct ProblemTemplate {
    /// The stable id.
    pub id: String,
    /// The English template.
    pub english: String,
    /// The names of its arguments.
    pub args: Vec<String>,
}

/// Errors and warnings, counted.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, uniffi::Record)]
pub struct ProblemCounts {
    /// Errors.
    pub errors: u32,
    /// Warnings.
    pub warnings: u32,
}

/// The totals of a check.
#[derive(Clone, Copy, Debug, PartialEq, Eq, uniffi::Record)]
pub struct CheckSummary {
    /// Files read.
    pub files: u64,
    /// Object files among them.
    pub objects: u64,
    /// Notes among them.
    pub notes: u64,
    /// Errors and warnings.
    pub problems: ProblemCounts,
    /// No errors. Warnings are allowed.
    pub passed: bool,
    /// Some file has a schema version or fields that this version does not
    /// know, so an editor would have to open the workspace read-only.
    pub read_only: bool,
}

/// The result of checking the workspace.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct CheckReport {
    /// The totals.
    pub summary: CheckSummary,
    /// Every problem, sorted by file and line.
    pub problems: Vec<Problem>,
}

// ---------------------------------------------------------------------------
// The tree
// ---------------------------------------------------------------------------

/// Whether a resource is a device or a service.
#[derive(Clone, Copy, Debug, PartialEq, Eq, uniffi::Enum)]
pub enum ResourceType {
    /// A device.
    Device,
    /// A service.
    Service,
}

/// The `status` of a resource as written. It is not the result of a check.
#[derive(Clone, Copy, Debug, PartialEq, Eq, uniffi::Enum)]
pub enum ResourceStatus {
    /// Found, not yet confirmed by a person.
    Discovered,
    /// In use.
    Active,
    /// Not there yet.
    Planned,
    /// No longer in use.
    Retired,
}

/// The colour of a space, a location or a resource (ADR 0033): one of seven
/// names that the shell maps to its own system colours. It has no meaning.
#[derive(Clone, Copy, Debug, PartialEq, Eq, uniffi::Enum)]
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

/// A resource in the tree.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct ResourceNode {
    /// The resource's file, which identifies it in this API.
    pub file: String,
    /// The id as written, if it is text.
    pub id: Option<String>,
    /// The name as written, or the file name without `.yml` if it has none.
    pub name: String,
    /// Device or service, if the file could be read.
    pub resource_type: Option<ResourceType>,
    /// The category as written.
    pub category: Option<String>,
    /// The platform as written.
    pub platform: Option<String>,
    /// The address as written.
    pub address: Option<String>,
    /// The id of its parent as written, if it is text. The shell nests the
    /// resource under the resource of its space with that id.
    pub parent: Option<String>,
    /// The status as written, if the file could be read.
    pub status: Option<ResourceStatus>,
    /// The description as written.
    #[uniffi(default = None)]
    pub description: Option<String>,
    /// The colour the resource shows: its own, else its location's, else its
    /// space's. `None` if none has one, or the file could not be read.
    #[uniffi(default = None)]
    pub colour: Option<Colour>,
    /// Problems that the check found in the resource's file.
    pub problems: ProblemCounts,
}

/// A location in the tree.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct LocationNode {
    /// The location's file.
    pub file: String,
    /// The id as written, if it is text.
    pub id: Option<String>,
    /// The name as written, or the file name without `.yml`.
    pub name: String,
    /// The location's own colour, if it has one.
    #[uniffi(default = None)]
    pub colour: Option<Colour>,
    /// Problems that the check found in the location's file.
    pub problems: ProblemCounts,
    /// The resources whose `location` names this location, by name.
    pub resources: Vec<ResourceNode>,
}

/// A space in the tree.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct SpaceNode {
    /// The space folder, the `<space>` in `spaces/<space>/`.
    pub folder: String,
    /// The id from `space.yml`, if it is text.
    pub id: Option<String>,
    /// The name from `space.yml`, or the folder name.
    pub name: String,
    /// The space's own colour, if it has one.
    #[uniffi(default = None)]
    pub colour: Option<Colour>,
    /// Problems that the check found in any file of the space.
    pub problems: ProblemCounts,
    /// The space's locations, by name.
    pub locations: Vec<LocationNode>,
    /// Resources without a location, or whose location is not one of this
    /// space's locations, by name.
    pub resources: Vec<ResourceNode>,
}

/// Everything the sidebar shows.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct WorkspaceTree {
    /// The workspace.
    pub workspace: WorkspaceInfo,
    /// The spaces, by name.
    pub spaces: Vec<SpaceNode>,
    /// Procedures shared by every space, by title.
    pub shared_procedures: Vec<DocumentRef>,
    /// Problems in files outside every space, and in the workspace as a whole.
    pub problems: ProblemCounts,
}

// ---------------------------------------------------------------------------
// Notes and procedures
// ---------------------------------------------------------------------------

/// What a Markdown document is.
#[derive(Clone, Copy, Debug, PartialEq, Eq, uniffi::Enum)]
pub enum DocumentKind {
    /// A plain note under `notes/`.
    Note,
    /// The note `notes/README.md` of a space.
    FrontPage,
    /// A procedure, with front matter.
    Procedure,
}

/// A note or procedure, without its text.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct DocumentRef {
    /// The file, which identifies the document in this API.
    pub path: String,
    /// The space folder, or `None` for a shared procedure.
    pub space: Option<String>,
    /// Note, front page or procedure.
    pub kind: DocumentKind,
    /// A procedure's `title`, or a note's first level-1 heading, or the file
    /// name without `.md`.
    pub title: String,
}

/// What a procedure says it does. It never grants access.
#[derive(Clone, Copy, Debug, PartialEq, Eq, uniffi::Enum)]
pub enum Effect {
    /// Reads only.
    Read,
    /// Changes something.
    Change,
    /// Can destroy something.
    Destructive,
}

/// A reference to another object, and what it names, if anything.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct ObjectRef {
    /// The id as written.
    pub id: String,
    /// The name or title of the object, if exactly one file has the id.
    pub name: Option<String>,
    /// The file with the id, if exactly one file has it. `None` means that
    /// the reference does not resolve.
    pub file: Option<String>,
}

/// When and where a procedure was last checked.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct ProcedureChecked {
    /// The date as written.
    pub date: String,
    /// The environment as written.
    pub environment: String,
}

/// The front matter of a procedure that passed its checks.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct ProcedureInfo {
    /// The id.
    pub id: String,
    /// What it says it does.
    pub effect: Effect,
    /// Who looks after it.
    pub owner: String,
    /// The shared procedure that it extends.
    pub extends: Option<ObjectRef>,
    /// Platforms it applies to.
    pub platforms: Vec<String>,
    /// Versions it applies to, as written.
    pub versions: Option<String>,
    /// Resources it applies to.
    pub resources: Vec<ObjectRef>,
    /// When it was last checked.
    pub checked: Option<ProcedureChecked>,
    /// Where it comes from, as written.
    pub sources: Vec<String>,
    /// Tags.
    pub tags: Vec<String>,
}

/// A note or procedure with its Markdown text.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct ReadingDocument {
    /// What it is.
    pub reference: DocumentRef,
    /// The Markdown text. For a procedure, the text after its front matter.
    /// Empty if the file could not be read; `problems` say why.
    pub markdown: String,
    /// The line of the file where `markdown` starts, from 1.
    pub first_line: u32,
    /// The procedure's fields, if this is a procedure that passed its checks.
    pub procedure: Option<ProcedureInfo>,
    /// Problems that the check found in the file.
    pub problems: Vec<Problem>,
    /// The version of the file as it was read (`sha256:` and 64 hexadecimal
    /// digits). A save of this note names it ([`crate::OpenWorkspace::save_note`]).
    pub version: String,
    /// Whether this can be edited: a note or front page, or a procedure
    /// that passes its checks, in a workspace where
    /// [`crate::OpenWorkspace::note_writing`] has no refusal.
    pub editable: bool,
    /// Sync tools' conflict copies of this note, by path, that were found
    /// when the workspace was read. They are not notes of their own; nothing
    /// merges or deletes them (ADR 0003).
    pub conflict_copies: Vec<String>,
}

// ---------------------------------------------------------------------------
// Events
// ---------------------------------------------------------------------------

/// The type of an event.
#[derive(Clone, Copy, Debug, PartialEq, Eq, uniffi::Enum)]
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
#[derive(Clone, Copy, Debug, PartialEq, Eq, uniffi::Enum)]
#[allow(missing_docs)]
pub enum EventSource {
    Reading,
    Plan,
    Person,
}

/// How a plan ended.
#[derive(Clone, Copy, Debug, PartialEq, Eq, uniffi::Enum)]
#[allow(missing_docs)]
pub enum PlanResult {
    Done,
    Stopped,
    Unknown,
}

/// A short value in `facts`, `intended` or an event change.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Enum)]
pub enum FactValue {
    /// Text.
    Text {
        /// As written.
        value: String,
    },
    /// A number, as JSON writes it.
    Number {
        /// As JSON writes it, for example `10` or `7.5`.
        value: String,
    },
    /// True or false.
    Bool {
        /// The value.
        value: bool,
    },
    /// A list of text.
    List {
        /// As written.
        values: Vec<String>,
    },
}

/// One named value of `facts` or `intended`.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct Fact {
    /// The name.
    pub name: String,
    /// The value.
    pub value: FactValue,
}

/// One changed field of an event.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct EventChange {
    /// The field.
    pub field: String,
    /// The old value, if there was one.
    pub from: Option<FactValue>,
    /// The new value, if there is one.
    pub to: Option<FactValue>,
}

/// One event in the history of a resource.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct EventSummary {
    /// The event's file.
    pub file: String,
    /// The event's id.
    pub id: String,
    /// The resource it is about.
    pub resource: ObjectRef,
    /// The resource's file, if the reference resolves to a resource.
    pub resource_file: Option<String>,
    /// When it was noticed, as written: a date or a date and time.
    pub noticed: String,
    /// What kind of event it is.
    pub event_type: EventType,
    /// How it was noticed.
    pub source: EventSource,
    /// The summary as written.
    pub summary: String,
    /// The reason, if one is known.
    pub reason: Option<String>,
    /// The fields that changed.
    pub changes: Vec<EventChange>,
    /// The event that this one undoes.
    pub undoes: Option<String>,
    /// A link to a task in a tracker, as written. Never opened by itself.
    pub task: Option<String>,
    /// How a plan ended, if the event comes from one.
    pub result: Option<PlanResult>,
}

// ---------------------------------------------------------------------------
// A space's overview
// ---------------------------------------------------------------------------

/// The location that an overview is narrowed to.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct LocationInfo {
    /// The location's file.
    pub file: String,
    /// The id as written, if it is text.
    pub id: Option<String>,
    /// The name, or the file name without `.yml`.
    pub name: String,
    /// The description as written.
    pub description: Option<String>,
    /// The location's own colour, if it has one.
    #[uniffi(default = None)]
    pub colour: Option<Colour>,
}

/// What the overview of a space, or of one location in it, shows.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct SpaceOverview {
    /// The space folder.
    pub folder: String,
    /// The space's `space.yml`.
    pub file: String,
    /// The id from `space.yml`, if it is text.
    pub id: Option<String>,
    /// The name from `space.yml`, or the folder name.
    pub name: String,
    /// The description as written.
    pub description: Option<String>,
    /// The space's own colour, if it has one.
    #[uniffi(default = None)]
    pub colour: Option<Colour>,
    /// Tags as written.
    pub tags: Vec<String>,
    /// The location that the overview is narrowed to, if any.
    pub location: Option<LocationInfo>,
    /// `notes/README.md`, if the space has one.
    pub front_page: Option<ReadingDocument>,
    /// The other notes of the space, by title.
    pub notes: Vec<DocumentRef>,
    /// The space's procedures, then the shared procedures that name one of
    /// the overview's resources or one of their platforms, by title.
    pub procedures: Vec<DocumentRef>,
    /// Problems in the overview's files: every file of the space, or for a
    /// location, its file and its resources' files.
    pub problems: Vec<Problem>,
    /// The most recent events of the overview's resources, newest first.
    pub events: Vec<EventSummary>,
    /// Whether there are more events than `events` holds.
    pub more_events: bool,
    /// The number of resources in the overview.
    pub resource_count: u32,
    /// The number of locations in the space.
    pub location_count: u32,
}

// ---------------------------------------------------------------------------
// A resource's details and inherited values
// ---------------------------------------------------------------------------

/// The protocol of an access entry.
#[derive(Clone, Copy, Debug, PartialEq, Eq, uniffi::Enum)]
#[allow(missing_docs)]
pub enum AccessProtocol {
    Web,
    Ssh,
    Sftp,
    Rdp,
    Winbox,
    Telnet,
    Vnc,
    Mcp,
}

/// Where a value comes from, from the nearest to the farthest.
#[derive(Clone, Copy, Debug, PartialEq, Eq, uniffi::Enum)]
pub enum Level {
    /// The access entry itself.
    Access,
    /// The resource's `address`, used as the host.
    Resource,
    /// The `defaults` of the resource's location.
    Location,
    /// The `defaults` of the resource's space.
    Space,
}

/// Why a reference, or the file of a space, cannot be used.
#[derive(Clone, Copy, Debug, PartialEq, Eq, uniffi::Enum)]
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

/// The place in a file that sets a value.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct ValueSource {
    /// The level that sets the value.
    pub level: Level,
    /// The id of the object that holds the value.
    pub object_id: String,
    /// The file.
    pub file: String,
    /// A JSON Pointer to the value.
    pub pointer: String,
    /// The field for people, for example `defaults.ssh.port`.
    pub field: String,
    /// The line, from 1, if known.
    pub line: Option<u32>,
}

/// A route or location that a value or a resource names.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct ReferenceInfo {
    /// The id as written.
    pub id: String,
    /// The name of the object, if a file with the id was found.
    pub name: Option<String>,
    /// The file with the id, if exactly one was found.
    pub file: Option<String>,
    /// Why the reference cannot be used, or `None` if it resolves.
    pub problem: Option<Unresolved>,
}

/// Where a password or token is kept. Never the value itself.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Enum)]
#[allow(missing_docs)]
pub enum SecretReference {
    Keepass {
        database: String,
        entry: String,
        field: Option<String>,
    },
    Vaultwarden {
        item: String,
        field: Option<String>,
    },
    Local {
        slot: String,
    },
}

/// Which SSH key to use. Never the key itself.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Enum)]
#[allow(missing_docs)]
pub enum KeyReference {
    SshAgent { fingerprint: String },
    Local { slot: String },
}

/// The one way to log in with SSH.
#[derive(Clone, Copy, Debug, PartialEq, Eq, uniffi::Enum)]
#[allow(missing_docs)]
pub enum LoginMethod {
    Password,
    Key,
    Certificate,
    Kerberos,
}

/// A suggested login, as a whole. It holds references, never a secret.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Enum)]
pub enum LoginSuggestion {
    /// Each person's own account, mapped locally through the slot.
    Personal {
        /// The slot.
        slot: String,
        /// The one SSH method, if set.
        method: Option<LoginMethod>,
    },
    /// One account that several people use.
    Shared {
        /// The user name.
        user: Option<String>,
        /// Where its secret is kept.
        secret: Option<SecretReference>,
        /// Which key it uses.
        key: Option<KeyReference>,
    },
}

/// The host of an access entry after inheritance.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Enum)]
pub enum ResolvedHost {
    /// The value, and where it is written.
    Set {
        /// As written.
        value: String,
        /// Where it is written.
        from: ValueSource,
    },
    /// No level sets it.
    NotSet,
    /// A level that could set it cannot be read.
    Unknown {
        /// The level that cannot be read.
        level: Level,
    },
}

/// The port of an access entry after inheritance.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Enum)]
pub enum ResolvedPort {
    /// The value, and where it is written.
    Set {
        /// As written.
        value: u16,
        /// Where it is written.
        from: ValueSource,
    },
    /// No level sets it. The core never fills in a default such as 22.
    NotSet,
    /// A level that could set it cannot be read.
    Unknown {
        /// The level that cannot be read.
        level: Level,
    },
}

/// The route of an access entry after inheritance.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Enum)]
pub enum ResolvedRoute {
    /// The nearest route, and where it is written. It is the value even if it
    /// does not resolve: a route from farther away is never used instead.
    Set {
        /// The route.
        value: ReferenceInfo,
        /// Where it is written.
        from: ValueSource,
    },
    /// No level sets it.
    NotSet,
    /// A level that could set it cannot be read.
    Unknown {
        /// The level that cannot be read.
        level: Level,
    },
}

/// The login of an access entry after inheritance.
// Plain data that is copied once across the boundary, so the size of a
// variant does not matter.
#[allow(clippy::large_enum_variant)]
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Enum)]
pub enum ResolvedLogin {
    /// The login, and where it is written.
    Set {
        /// The whole login.
        value: LoginSuggestion,
        /// Where it is written.
        from: ValueSource,
    },
    /// No level sets it. Local settings or the picker decide.
    NotSet,
    /// A level that could set it cannot be read.
    Unknown {
        /// The level that cannot be read.
        level: Level,
    },
}

/// Expected identity. It never grants trust.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct ExpectedIdentity {
    /// SSH host key fingerprints.
    pub ssh: Vec<String>,
    /// TLS public key (SPKI) hashes.
    pub tls_spki: Vec<String>,
}

/// An access entry with every value that it uses, and where each comes from.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct AccessDetails {
    /// The entry's id, unique within the resource.
    pub id: String,
    /// The label, if it has one.
    pub label: Option<String>,
    /// The protocol.
    pub protocol: AccessProtocol,
    /// Emergency access: never used automatically.
    pub emergency: bool,
    /// The host.
    pub host: ResolvedHost,
    /// The port.
    pub port: ResolvedPort,
    /// The route.
    pub route: ResolvedRoute,
    /// The suggested login.
    pub login: ResolvedLogin,
    /// The URL of a `web` entry.
    pub url: Option<String>,
    /// The connector of an `mcp` entry.
    pub connector: Option<String>,
    /// The expected identity.
    pub identity: Option<ExpectedIdentity>,
    /// Whether every value is known and the route resolves.
    pub complete: bool,
}

/// The space that holds a resource.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct SpaceRef {
    /// The space folder.
    pub folder: String,
    /// The space's `space.yml`.
    pub file: String,
    /// The id, if the file has one.
    pub id: Option<String>,
    /// The name, if the file has one.
    pub name: Option<String>,
    /// Why the space's defaults cannot be read, or `None` if they can.
    pub problem: Option<Unresolved>,
}

/// Why the inherited values of a resource cannot be shown.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Enum)]
pub enum InheritanceUnavailable {
    /// The resource's file has errors, so its values cannot be read.
    FileHasErrors,
    /// Several files have the resource's id.
    DuplicateId {
        /// The files that have it.
        files: Vec<String>,
    },
    /// The resource has no id that could be read.
    NoId,
}

/// The access entries of a resource, with inherited values.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Enum)]
pub enum Inheritance {
    /// The core resolved every access entry.
    Resolved {
        /// The space that holds the resource.
        space: SpaceRef,
        /// The resource's location, if it names one.
        location: Option<ReferenceInfo>,
        /// The access entries, in the order of the file.
        access: Vec<AccessDetails>,
        /// Whether every value is known and every reference resolves.
        complete: bool,
    },
    /// The core could not resolve them.
    Unavailable {
        /// Why.
        reason: InheritanceUnavailable,
    },
}

/// The relation of a link.
#[derive(Clone, Copy, Debug, PartialEq, Eq, uniffi::Enum)]
#[allow(missing_docs)]
pub enum Relation {
    RunsOn,
    DependsOn,
    Related,
}

/// A link to a resource in another space. For information only: it gives no
/// access and is not a route.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct LinkInfo {
    /// The relation.
    pub relation: Relation,
    /// The space it names.
    pub space: ObjectRef,
    /// The resource it names. `file` is `None` when it is missing.
    pub resource: ObjectRef,
}

/// The system that owns a generated resource.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct GeneratedSource {
    /// The system's name.
    pub system: String,
    /// The resource's key in that system.
    pub key: String,
}

/// What was seen, where and when, for a found resource.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct EvidenceInfo {
    /// The date as written.
    pub date: String,
    /// The source as written.
    pub source: String,
    /// The resource that saw it, if named.
    pub resource: Option<ObjectRef>,
    /// The finding as written.
    pub finding: String,
}

/// The fields of a resource whose file passed its checks.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct ResourceFields {
    /// The id.
    pub id: String,
    /// Device or service.
    pub resource_type: ResourceType,
    /// The description, a short line shown under the name.
    #[uniffi(default = None)]
    pub description: Option<String>,
    /// The resource's own colour, if it has one.
    #[uniffi(default = None)]
    pub colour: Option<Colour>,
    /// The colour the resource shows: its own, else its location's, else its
    /// space's.
    #[uniffi(default = None)]
    pub effective_colour: Option<Colour>,
    /// The category.
    pub category: Option<String>,
    /// The platform.
    pub platform: Option<String>,
    /// The version.
    pub version: Option<String>,
    /// The model.
    pub model: Option<String>,
    /// The serial number.
    pub serial: Option<String>,
    /// MAC addresses.
    pub macs: Vec<String>,
    /// The status as written.
    pub status: ResourceStatus,
    /// When a person last confirmed it, as written.
    pub verified: Option<String>,
    /// The address.
    pub address: Option<String>,
    /// Tags.
    pub tags: Vec<String>,
    /// What the resource is.
    pub facts: Vec<Fact>,
    /// How it should be.
    pub intended: Vec<Fact>,
    /// The parent, for example a hypervisor.
    pub parent: Option<ObjectRef>,
    /// Links to resources in other spaces.
    pub links: Vec<LinkInfo>,
    /// The system that owns it, if it is generated.
    pub source: Option<GeneratedSource>,
    /// What was seen, for a found resource.
    pub evidence: Vec<EvidenceInfo>,
}

/// Everything the details of a resource show.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct ResourceDetails {
    /// The resource's file.
    pub file: String,
    /// The space folder.
    pub space_folder: String,
    /// The name as written, or the file name without `.yml`.
    pub name: String,
    /// The fields, if the file passed its checks.
    pub fields: Option<ResourceFields>,
    /// The access entries with inherited values, or why they cannot be shown.
    pub inheritance: Inheritance,
    /// Problems in the resource's file.
    pub problems: Vec<Problem>,
    /// The resource's events, newest first.
    pub events: Vec<EventSummary>,
    /// Procedures that name the resource or its platform, by title.
    pub procedures: Vec<DocumentRef>,
}

// ---------------------------------------------------------------------------
// Search
// ---------------------------------------------------------------------------

/// The kind of thing a search found.
#[derive(Clone, Copy, Debug, PartialEq, Eq, uniffi::Enum)]
#[allow(missing_docs)]
pub enum FoundKind {
    Workspace,
    Space,
    Location,
    Network,
    Route,
    Resource,
    Procedure,
    Event,
    Note,
    /// The file names no valid kind.
    Unknown,
}

/// What opens when a search match is chosen.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Enum)]
pub enum OpenTarget {
    /// A resource's details.
    Resource {
        /// The resource's file.
        file: String,
    },
    /// A note or procedure.
    Document {
        /// The file.
        path: String,
    },
    /// A space's overview, narrowed to a location if one is given.
    Overview {
        /// The space folder.
        space: String,
        /// The location's file.
        location_file: Option<String>,
    },
    /// Nothing more specific than the workspace.
    Workspace,
}

/// One place where the query was found.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct SearchHit {
    /// The file.
    pub file: String,
    /// The line, from 1, if known.
    pub line: Option<u32>,
    /// The space folder, or `None` at the top level.
    pub space: Option<String>,
    /// What was found.
    pub kind: FoundKind,
    /// The id of the object, if it has one.
    pub id: Option<String>,
    /// The name or title, or for a note its title.
    pub name: Option<String>,
    /// The field, such as `name` or `access[0].host`, or `text` for Markdown.
    pub field: String,
    /// The value or line that matched, shortened if it is long.
    pub text: String,
    /// What opens when the match is chosen.
    pub target: OpenTarget,
}

/// The result of a search.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct SearchOutcome {
    /// The query as given.
    pub query: String,
    /// Matches in path and line order.
    pub hits: Vec<SearchHit>,
    /// Whether more matches were found than the limit allowed.
    pub truncated: bool,
    /// Whether the query had more different words than the core searches
    /// (`max_search_words()`), so nothing was searched.
    pub too_many_words: bool,
}

// ---------------------------------------------------------------------------
// Writing notes
// ---------------------------------------------------------------------------

/// Why a workspace opens read-only (`leyline_core::ReadOnly`).
#[derive(Clone, Copy, Debug, PartialEq, Eq, uniffi::Enum)]
pub enum ReadOnlyReason {
    /// A `.leyline` file was refused as a whole.
    Refused,
    /// A file has a schema version or fields that this version does not know.
    NewerSchema,
    /// A `.leyline` file holds a file that was not read.
    NotRead,
    /// A `.leyline` file in Leyline's own store of bases and backups, such
    /// as a backup that a person opened. Saving it there would leave the
    /// change where old backups are pruned: save a copy elsewhere
    /// (`OpenFile::save_whole_copy`).
    InStore,
}

/// Why nothing can be written in a workspace (`leyline_core::NotWritable`).
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Enum)]
pub enum WriteRefusal {
    /// A `.leyline` file, given to a call that writes in a folder. Change
    /// it through `OpenWorkspace::file` instead.
    Archive,
    /// The workspace opens read-only, for these reasons.
    ReadOnly {
        /// Each reason once.
        reasons: Vec<ReadOnlyReason>,
    },
    /// The workspace was not read from a folder that this adapter keeps.
    NotFromFolder,
    /// The folder is not the one that the workspace was read from.
    OtherFolder,
}

/// Whether notes can be written, and who may get a new note.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct NoteWriting {
    /// Why notes cannot be written, or `None` if they can.
    pub refusal: Option<WriteRefusal>,
    /// Whether the folder is a git working tree: a note reaches others after
    /// a commit and push. In a plain folder they may see it at once
    /// (ADR 0018).
    pub git_working_tree: bool,
    /// Whether that repository's `.git` is in a folder above the workspace.
    /// Git may then ignore the workspace's folder, which may also be shared
    /// in another way, so others may see a note at once.
    pub git_repository_above: bool,
    /// A git operation in progress in that repository, read when this was
    /// asked. While there is one, notes are not written (ADR 0003).
    pub git_operation: Option<GitOperationKind>,
}

/// A git operation in progress (`leyline_core::GitOperation`).
#[derive(Clone, Copy, Debug, PartialEq, Eq, uniffi::Enum)]
pub enum GitOperationKind {
    /// A merge.
    Merge,
    /// A rebase (also `git am`).
    Rebase,
    /// A cherry-pick.
    CherryPick,
    /// A revert.
    Revert,
}

/// Why a path cannot be a note (`leyline_core::NotANote`).
#[derive(Clone, Copy, Debug, PartialEq, Eq, uniffi::Enum)]
pub enum NotANoteReason {
    /// Empty, too long, or not a plain relative path.
    BadPath,
    /// Not `spaces/<space>/notes/…/<name>.md`.
    OutsideNotes,
    /// The space is not one of the workspace's spaces.
    NoSuchSpace,
    /// A new name with characters that a new note's name may not have.
    BadName,
}

/// What a conflict is (`leyline_core::ConflictKind`).
#[derive(Clone, Copy, Debug, PartialEq, Eq, uniffi::Enum)]
pub enum ConflictKind {
    /// The file changed on disk since it was read.
    Changed,
    /// The file, or its folder, was removed.
    Removed,
    /// A new note was asked for, but a file is at the path.
    Exists,
    /// A new note was asked for, but the folder has a name that differs only
    /// in case or Unicode form.
    SimilarName,
}

/// A file or folder that a write never goes through
/// (`leyline_core::Unsafe`).
#[derive(Clone, Copy, Debug, PartialEq, Eq, uniffi::Enum)]
pub enum UnsafeKind {
    /// A symbolic link.
    Link,
    /// A file with more than one hard link.
    HardLink,
    /// A device, socket, pipe or other special file.
    SpecialFile,
    /// A file where a folder should be.
    NotAFolder,
    /// A note without write permission, such as one made read-only.
    ReadOnlyFile,
    /// A locked note (immutable or append-only).
    Locked,
}

/// What a suspected secret looks like (`leyline_core::SecretKind`).
#[derive(Clone, Copy, Debug, PartialEq, Eq, uniffi::Enum)]
pub enum SecretKind {
    /// The start of a private key.
    PrivateKey,
    /// A word such as `password` or `token`, then `:` or `=` and a value.
    Assignment,
    /// A user name and password in an address.
    UrlCredentials,
    /// A token in a well-known form.
    Token,
    /// A password hash, or a Cisco "type 7" password.
    PasswordHash,
}

/// One line that looks like it holds a secret. It never carries the text.
#[derive(Clone, Copy, Debug, PartialEq, Eq, uniffi::Record)]
pub struct SuspectedSecret {
    /// The line, from 1.
    pub line: u32,
    /// What it looks like.
    pub kind: SecretKind,
}

/// Why a note was not written. The file on disk is then as it was, except
/// in a `Conflict` with `written`, where the person's text is in place.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Error)]
pub enum NoteWriteError {
    /// Nothing can be written in this workspace.
    NotWritable {
        /// Why.
        refusal: WriteRefusal,
    },
    /// The path cannot be a note.
    NotANote {
        /// Why.
        reason: NotANoteReason,
    },
    /// The file on disk is not what the change was based on. Nothing was
    /// overwritten, unless `written` is true.
    Conflict {
        /// What happened.
        kind: ConflictKind,
        /// The version at the note's path now, if a file could be read. With
        /// `written`, the version of the text that was saved.
        current_version: Option<String>,
        /// For `SimilarName`, the other name in the folder.
        other_name: Option<String>,
        /// Whether `other_name` is a folder on the note's path.
        other_is_folder: bool,
        /// A file kept after a race, relative to the workspace, that holds
        /// another program's text. `None` in every ordinary conflict.
        kept_file: Option<String>,
        /// Whether the text was saved after all: another program changed
        /// the note at the same moment, and its version is in `kept_file`.
        written: bool,
    },
    /// The text looks like it holds secrets. Nothing was saved. Save again
    /// with `accept_suspected_secrets` only after the person chose to.
    SuspectedSecrets {
        /// Each line and what it looks like.
        found: Vec<SuspectedSecret>,
    },
    /// The text is larger than the file size limit.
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
    /// A git operation is in progress in the workspace's repository: finish
    /// or abort it first. Reading works as usual.
    GitOperation {
        /// Which.
        operation: GitOperationKind,
    },
    /// In a git working tree, the note holds git conflict markers.
    ConflictMarkers {
        /// The line of the first `<<<<<<<`, from 1.
        line: u32,
        /// Whether they are in the file on disk, rather than in the text.
        on_disk: bool,
    },
    /// The note was moved to the Trash, but what is there is not the note
    /// that was checked, or another version, and it could not be put back.
    /// It stays in the Trash; nothing was deleted.
    LeftInTrash {
        /// The version of the file in the Trash, if it could be read.
        current_version: Option<String>,
    },
    /// The note was not moved to the Trash: another program renamed it in
    /// the workspace at the same moment, to `now`. The move may have taken
    /// another file, which is then in the Trash.
    NotTrashed {
        /// The note's path in the workspace now, if it is known.
        now: Option<String>,
    },
    /// Any other error from the system.
    Other {
        /// What the system said.
        message: String,
    },
}

impl fmt::Display for NoteWriteError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "{self:?}")
    }
}

impl std::error::Error for NoteWriteError {}

/// A note that was saved, and the workspace read again after the change.
#[derive(Clone, uniffi::Record)]
pub struct SavedNote {
    /// The path of the note.
    pub path: String,
    /// The version that was written. The next save names it.
    pub version: String,
    /// The workspace read again, with the new note. The shell uses it in
    /// place of the one it called.
    pub workspace: std::sync::Arc<crate::OpenWorkspace>,
}

impl fmt::Debug for SavedNote {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("SavedNote")
            .field("path", &self.path)
            .field("version", &self.version)
            .finish_non_exhaustive()
    }
}

// ---------------------------------------------------------------------------
// Drafts
// ---------------------------------------------------------------------------

/// The unsaved text of a note, kept on this computer only
/// (`leyline_core::Draft`).
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct NoteDraft {
    /// The note's path in the workspace.
    pub note: String,
    /// The version that editing started from, if any.
    pub base_version: Option<String>,
    /// When it was kept, in seconds since 1970 (UTC).
    pub saved: u64,
    /// The text.
    pub text: String,
}

/// Why a draft was not kept (`leyline_core::DraftError`).
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Error)]
pub enum DraftFailure {
    /// The drafts folder is the workspace folder or inside it.
    InsideWorkspace,
    /// The text is too large for a draft.
    TooLarge,
    /// Not a note path.
    BadNote,
    /// The version given is not one that `version` fields have.
    BadVersion,
    /// An error from the system.
    Other {
        /// What the system said.
        message: String,
    },
}

impl fmt::Display for DraftFailure {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "{self:?}")
    }
}

impl std::error::Error for DraftFailure {}
