//! A workspace read into memory, and the report of its checks.

use std::path::Path;

use serde_json::Value;

use crate::archive::{ArchiveError, ArchiveSource};
use crate::diagnostic::{Code, Diagnostic, Position, Severity};
use crate::layout::Expected;
use crate::limits::Limits;
use crate::markdown;
use crate::model::{Id, Kind, Object};
use crate::query::Lookup;
use crate::reader::{self, RawFile};
use crate::resolve::{Index, LookupError, ResolvedResource, Resolver};
use crate::source::{FolderId, FolderSource, GitRepository, Source, SourceKind};
use crate::validate::{self, SchemaVersion};
use crate::write::Version;
use crate::yaml::{self, Positions};

/// A workspace read from a [`Source`]. Reading never changes anything.
#[derive(Debug)]
pub struct Workspace {
    documents: Vec<Document>,
    problems: Vec<Diagnostic>,
    pub(crate) index: Index,
    pub(crate) lookup: Lookup,
    source: SourceKind,
    pub(crate) folder: Option<FolderId>,
    git: Option<GitRepository>,
}

/// One file that was read.
#[derive(Clone, Debug)]
pub struct Document {
    /// Path relative to the workspace, with `/` between parts.
    pub path: String,
    /// The space folder that holds the file, or `None` at the top level.
    pub space: Option<String>,
    /// What the layout expects in this file.
    pub expected: Expected,
    /// What was read.
    pub content: Content,
    /// The version of the bytes that were read. A write names it, so that
    /// a file that changed since then is never overwritten
    /// ([`Workspace::save_note`]).
    pub version: Version,
}

/// The content of a document.
#[derive(Clone, Debug)]
pub enum Content {
    /// A YAML object, or the front matter of a procedure.
    Object(Box<ObjectFile>),
    /// A plain Markdown note.
    Note(String),
    /// The file could not be decoded or parsed. The problems say why.
    Unreadable,
}

/// An object file. `raw` keeps every field as written, including fields and
/// versions that this version of Leyline does not know.
#[derive(Clone, Debug)]
pub struct ObjectFile {
    /// Every field, as written.
    pub raw: Value,
    /// The schema version.
    pub version: SchemaVersion,
    /// The kind, if the file names a valid one.
    pub kind: Option<Kind>,
    /// The typed object. `Some` only if the file passed every check of a
    /// single file.
    pub object: Option<Object>,
    /// The Markdown text after the front matter of a procedure.
    pub body: Option<Body>,
    positions: Positions,
}

/// Markdown text after front matter.
#[derive(Clone, Debug)]
pub struct Body {
    /// The text.
    pub text: String,
    /// The line where the text starts in the file, from 1.
    pub first_line: u32,
}

impl ObjectFile {
    /// Where the value at a JSON Pointer starts, or its nearest parent.
    #[must_use]
    pub fn position(&self, pointer: &str) -> Option<Position> {
        self.positions.find(pointer)
    }

    /// The `id` as written, if it is text.
    #[must_use]
    pub fn id(&self) -> Option<&str> {
        self.raw.get("id").and_then(Value::as_str)
    }

    /// The `name`, or the `title` of a procedure, as written.
    #[must_use]
    pub fn name(&self) -> Option<&str> {
        self.raw
            .get("name")
            .or_else(|| self.raw.get("title"))
            .and_then(Value::as_str)
    }
}

impl Document {
    /// The object file, if this document is one.
    #[must_use]
    pub fn object_file(&self) -> Option<&ObjectFile> {
        match &self.content {
            Content::Object(file) => Some(file),
            _ => None,
        }
    }

    /// The typed object, if the file passed its checks.
    #[must_use]
    pub fn object(&self) -> Option<&Object> {
        self.object_file().and_then(|f| f.object.as_ref())
    }
}

/// Why a workspace would open read-only. Files that cause it are kept as
/// they are and never rewritten.
#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord, Hash)]
#[non_exhaustive]
pub enum ReadOnly {
    /// A `.leyline` file was refused as a whole ([`Code::refuses_archive`]).
    Refused,
    /// Some file has a schema version or fields that this version does not
    /// know.
    NewerSchema,
    /// A `.leyline` file holds a file whose content was not read or could
    /// not be decoded, such as a file outside the layout. Saving rewrites
    /// the whole archive and would lose it.
    NotRead,
}

impl ReadOnly {
    /// The stable text form: `refused`, `newer-schema` or `not-read`.
    #[must_use]
    pub fn as_str(self) -> &'static str {
        match self {
            ReadOnly::Refused => "refused",
            ReadOnly::NewerSchema => "newer-schema",
            ReadOnly::NotRead => "not-read",
        }
    }
}

/// The result of a check.
#[derive(Clone, Debug, Default)]
pub struct Report {
    /// Every problem, sorted by file and line.
    pub problems: Vec<Diagnostic>,
    /// Files read.
    pub files: usize,
    /// Object files among them.
    pub objects: usize,
    /// Notes among them.
    pub notes: usize,
    /// Files whose content could not be decoded or parsed, so that only the
    /// problems say what is in them.
    pub unreadable: usize,
    /// How the workspace is stored. It decides whether an unknown file makes
    /// the workspace read-only.
    pub source: SourceKind,
}

impl Report {
    /// The number of errors.
    #[must_use]
    pub fn errors(&self) -> usize {
        self.problems
            .iter()
            .filter(|p| p.severity() == Severity::Error)
            .count()
    }

    /// The number of warnings.
    #[must_use]
    pub fn warnings(&self) -> usize {
        self.problems
            .iter()
            .filter(|p| p.severity() == Severity::Warning)
            .count()
    }

    /// Whether there are no errors. Warnings are allowed.
    #[must_use]
    pub fn passed(&self) -> bool {
        self.errors() == 0
    }

    /// Whether an editor would have to open the workspace read-only, for
    /// any of the [`ReadOnly`] reasons.
    #[must_use]
    pub fn read_only(&self) -> bool {
        !self.read_only_reasons().is_empty()
    }

    /// Why an editor would have to open the workspace read-only, each reason
    /// once, in the order of [`ReadOnly`]. Empty if it can be edited.
    #[must_use]
    pub fn read_only_reasons(&self) -> Vec<ReadOnly> {
        let archive = self.source == SourceKind::Archive;
        let mut reasons = Vec::new();
        let any = |test: &dyn Fn(Code) -> bool| self.problems.iter().any(|p| test(p.code));
        if any(&|c| c.refuses_archive()) {
            reasons.push(ReadOnly::Refused);
        }
        if any(&|c| matches!(c, Code::UnsupportedSchemaVersion | Code::UnknownField)) {
            reasons.push(ReadOnly::NewerSchema);
        }
        // Saving rewrites the whole archive from what was read, so a file
        // that was not read, or whose content could not be decoded, would be
        // lost. A folder keeps such files as they are.
        if archive && (self.unreadable > 0 || any(&Code::skips_file)) {
            reasons.push(ReadOnly::NotRead);
        }
        reasons
    }

    /// Whether a `.leyline` file was refused as a whole, so nothing in it
    /// was read ([`Code::refuses_archive`]).
    #[must_use]
    pub fn refused(&self) -> bool {
        self.problems.iter().any(|p| p.code.refuses_archive())
    }
}

pub(crate) fn sort(problems: &mut [Diagnostic]) {
    problems.sort_by(|a, b| {
        (
            a.file.as_deref(),
            a.line,
            a.column,
            a.code,
            a.pointer.as_deref(),
        )
            .cmp(&(
                b.file.as_deref(),
                b.line,
                b.column,
                b.code,
                b.pointer.as_deref(),
            ))
    });
}

impl Workspace {
    /// Reads the workspace folder at `path`.
    ///
    /// # Errors
    ///
    /// If the folder cannot be opened. Problems inside it are reported by
    /// [`Workspace::check`] instead.
    pub fn open(path: &Path, limits: &Limits) -> std::io::Result<Workspace> {
        let source = FolderSource::open(path)?;
        Ok(Workspace::read(&source, limits))
    }

    /// Reads the `.leyline` file at `path` (ADR 0015) in memory, without
    /// extracting it. The whole archive is checked first. If it is refused,
    /// the workspace is empty and its report has the reason, with one of
    /// the `archive-*` codes; [`Report::refused`] and [`Report::read_only`]
    /// are then true.
    ///
    /// # Errors
    ///
    /// If the file cannot be opened or read, or is not a regular file.
    pub fn open_archive(path: &Path, limits: &Limits) -> std::io::Result<Workspace> {
        match ArchiveSource::open(path, limits) {
            Ok(source) => Ok(Workspace::read(&source, limits)),
            Err(ArchiveError::Io(error)) => Err(error),
            Err(ArchiveError::Refused(problem)) => Ok(Workspace::refused(*problem)),
        }
    }

    /// Reads a `.leyline` file that is already in memory, as
    /// [`Workspace::open_archive`] does.
    #[must_use]
    pub fn read_archive(bytes: Vec<u8>, limits: &Limits) -> Workspace {
        match ArchiveSource::from_bytes(bytes, limits) {
            Ok(source) => Workspace::read(&source, limits),
            Err(ArchiveError::Refused(problem)) => Workspace::refused(*problem),
            // Checking bytes in memory does no input or output, but if it
            // ever did, the archive must still count as refused.
            Err(ArchiveError::Io(error)) => Workspace::refused(Diagnostic::new(
                Code::ArchiveDamaged,
                format!("The archive could not be read: {error}."),
                "Open the file again.",
            )),
        }
    }

    /// An archive that was refused: nothing in it is read.
    fn refused(problem: Diagnostic) -> Workspace {
        Workspace {
            documents: Vec::new(),
            problems: vec![problem],
            index: Index::new(&[]),
            lookup: Lookup::default(),
            source: SourceKind::Archive,
            folder: None,
            git: None,
        }
    }

    /// Reads a workspace from any source.
    #[must_use]
    pub fn read(source: &dyn Source, limits: &Limits) -> Workspace {
        let walk = reader::walk(source, limits);
        let mut problems = walk.diagnostics;
        let mut documents = Vec::with_capacity(walk.files.len());
        for raw in walk.files {
            let (document, found) = load(raw, limits);
            problems.extend(found);
            documents.push(document);
        }
        let index = Index::new(&documents);
        let lookup = Lookup::new(&documents);
        Workspace {
            documents,
            problems,
            index,
            lookup,
            source: source.kind(),
            folder: source.folder_id(),
            git: source.git_repository(),
        }
    }

    /// Every file that was read, in path order within each folder.
    #[must_use]
    pub fn documents(&self) -> &[Document] {
        &self.documents
    }

    /// The id and name from `leyline.yml`, if it could be read.
    #[must_use]
    pub fn identity(&self) -> Option<(&Id, &str)> {
        self.documents.iter().find_map(|d| match d.object() {
            Some(Object::Workspace(w)) if d.space.is_none() => Some((&w.id, w.name.as_str())),
            _ => None,
        })
    }

    /// Finds a resource by its id, or by a name that only one resource of
    /// the workspace has. Names must match exactly.
    ///
    /// # Errors
    ///
    /// If no resource matches, if several do, or if the only match has no id.
    pub fn find_resource(&self, query: &str) -> Result<Id, LookupError> {
        self.resolver().find(query)
    }

    /// The access entries of the resource with this id, with the values
    /// that each one inherits and where each value comes from
    /// ([`crate::Resolved`]). Values that cannot be known are
    /// [`crate::Resolved::Unknown`], never guessed.
    ///
    /// # Errors
    ///
    /// If no object or several objects have the id, if it is not a resource,
    /// or if the resource's file has errors.
    pub fn resolve_resource(&self, id: &Id) -> Result<ResolvedResource, LookupError> {
        self.resolver().resolve_id(id)
    }

    fn resolver(&self) -> Resolver<'_> {
        Resolver::new(&self.documents, &self.index)
    }

    /// Runs every check: of each file, and of the workspace as a whole.
    #[must_use]
    pub fn check(&self) -> Report {
        let mut problems = self.problems.clone();
        problems.extend(crate::check::workspace(&self.documents, &self.index));
        sort(&mut problems);
        Report {
            problems,
            files: self.documents.len(),
            objects: self
                .documents
                .iter()
                .filter(|d| matches!(d.expected, Expected::Object(_)))
                .count(),
            notes: self
                .documents
                .iter()
                .filter(|d| d.expected == Expected::Note)
                .count(),
            unreadable: self
                .documents
                .iter()
                .filter(|d| matches!(d.content, Content::Unreadable))
                .count(),
            source: self.source,
        }
    }

    /// Problems found while reading single files, before the checks of the
    /// whole workspace.
    pub(crate) fn problems(&self) -> &[Diagnostic] {
        &self.problems
    }

    /// How the workspace is stored.
    #[must_use]
    pub fn source_kind(&self) -> SourceKind {
        self.source
    }

    /// Whether the folder was in the working tree of a git repository when
    /// it was read: it, or a folder above it on the same file system, has
    /// `.git`. A new note there reaches other
    /// people after a commit and push; in a plain folder they may see it at
    /// once (ADR 0018).
    #[must_use]
    pub fn is_git_working_tree(&self) -> bool {
        self.git.is_some()
    }

    /// Where the `.git` of the working tree is, if the workspace is in one.
    /// When it is above the workspace, git may ignore the workspace's
    /// folder, so a shell does not promise that only a commit and push
    /// reach others.
    #[must_use]
    pub fn git_repository(&self) -> Option<GitRepository> {
        self.git
    }
}

fn decode(bytes: Vec<u8>) -> Result<String, ()> {
    let mut text = String::from_utf8(bytes).map_err(|_| ())?;
    if text.starts_with('\u{feff}') {
        text.remove(0);
    }
    Ok(text)
}

pub(crate) fn load(raw: RawFile, limits: &Limits) -> (Document, Vec<Diagnostic>) {
    let RawFile { path, place, bytes } = raw;
    let version = Version::of(&bytes);
    let mut problems = Vec::new();
    let content = match decode(bytes) {
        Err(()) => {
            problems.push(not_utf8(&path));
            Content::Unreadable
        }
        Ok(text) => match place.expected {
            Expected::Note => Content::Note(text),
            Expected::Object(kind) => {
                let markdown = kind == Kind::Procedure;
                parse_object(&path, &text, Some(kind), markdown, limits, &mut problems)
            }
        },
    };
    (
        Document {
            path,
            space: place.space,
            expected: place.expected,
            content,
            version,
        },
        problems,
    )
}

fn not_utf8(path: &str) -> Diagnostic {
    Diagnostic::new(
        Code::NotUtf8,
        "The file is not valid UTF-8 text.",
        "Save it as UTF-8.",
    )
    .in_file(path)
}

fn parse_object(
    path: &str,
    text: &str,
    expected: Option<Kind>,
    markdown: bool,
    limits: &Limits,
    problems: &mut Vec<Diagnostic>,
) -> Content {
    let (front, body) = if markdown {
        let Some(split) = markdown::front_matter(text) else {
            problems.push(
                Diagnostic::new(
                    Code::FrontMatterMissing,
                    "The procedure has no front matter.",
                    "Start the file with a line `---`, the procedure's fields in YAML, and another line `---`.",
                )
                .in_file(path),
            );
            return Content::Unreadable;
        };
        (
            split.front,
            Some(Body {
                text: split.body.to_owned(),
                first_line: split.body_line,
            }),
        )
    } else {
        (text, None)
    };
    let mut parsed = match yaml::parse(front, limits) {
        Ok(parsed) => parsed,
        Err(error) => {
            let line_shift = u32::from(markdown);
            let position = error.position.map(|p| Position {
                line: p.line.saturating_add(line_shift),
                column: p.column,
            });
            problems.push(
                Diagnostic::new(error.code, error.message, error.hint)
                    .in_file(path)
                    .at(position),
            );
            return Content::Unreadable;
        }
    };
    if markdown {
        parsed.positions.shift(1);
    }
    if !parsed.value.is_object() {
        problems.push(
            Diagnostic::new(
                Code::NotAMapping,
                "The file is not a mapping of fields.",
                "Write one object per file, with fields such as `schema`, `kind` and `id`.",
            )
            .in_file(path)
            .at(parsed.positions.find("")),
        );
        return Content::Unreadable;
    }
    let checked = validate::check_object(path, &parsed.value, &parsed.positions, expected);
    problems.extend(checked.diagnostics);
    let file = ObjectFile {
        raw: parsed.value,
        version: checked.version,
        kind: checked.kind,
        object: checked.object,
        body,
        positions: parsed.positions,
    };
    problems.extend(procedure_sections(path, &file));
    Content::Object(Box::new(file))
}

/// Sections that a procedure has, as the start of a level-2 heading.
const SECTIONS: [&str; 5] = [
    "When to use",
    "Steps",
    "Expected result",
    "Verification",
    "Rollback",
];

fn procedure_sections(path: &str, file: &ObjectFile) -> Option<Diagnostic> {
    let Some(Object::Procedure(procedure)) = &file.object else {
        return None;
    };
    // A procedure that extends a shared one adds only its differences.
    if procedure.extends.is_some() {
        return None;
    }
    let body = file.body.as_ref()?;
    let headings: Vec<String> = markdown::headings(&body.text)
        .iter()
        .map(|h| h.to_lowercase())
        .collect();
    let missing: Vec<&str> = SECTIONS
        .iter()
        .copied()
        .filter(|s| !headings.iter().any(|h| h.starts_with(&s.to_lowercase())))
        .collect();
    if missing.is_empty() {
        return None;
    }
    Some(
        Diagnostic::new(
            Code::ProcedureMissingSection,
            format!(
                "The procedure is missing these sections: {}.",
                missing
                    .iter()
                    .map(|s| format!("`## {s}`"))
                    .collect::<Vec<_>>()
                    .join(", ")
            ),
            "Add the missing sections as level-2 headings: when to use it, steps, expected result, \
             verification and rollback. Write \"Not needed\" and why, if a section does not apply.",
        )
        .in_file(path)
        .at(Some(Position {
            line: body.first_line,
            column: 1,
        })),
    )
}

/// Checks one file on its own: its schema and the rules for one object, but
/// not references to other files. `name` decides the format: `.md` for a
/// procedure with front matter, anything else for YAML.
#[must_use]
pub fn check_file(name: &str, bytes: Vec<u8>, limits: &Limits) -> Report {
    let mut problems = Vec::new();
    let mut objects = 0;
    // Unreadable unless it is parsed below: a file that is too large or not
    // UTF-8 is never parsed.
    let mut unreadable = 1;
    if bytes.len() as u64 > limits.max_file_size {
        problems.push(
            Diagnostic::new(
                Code::FileTooLarge,
                format!(
                    "The file is larger than {} KiB, so it was not read.",
                    limits.max_file_size / 1024
                ),
                "Workspace objects are small. Check that this is a workspace object.",
            )
            .in_file(name),
        );
    } else {
        match decode(bytes) {
            Err(()) => problems.push(not_utf8(name)),
            Ok(text) => {
                let markdown = Path::new(name)
                    .extension()
                    .is_some_and(|e| e.eq_ignore_ascii_case("md"));
                objects = 1;
                let content = parse_object(name, &text, None, markdown, limits, &mut problems);
                unreadable = usize::from(matches!(content, Content::Unreadable));
            }
        }
    }
    sort(&mut problems);
    Report {
        problems,
        files: 1,
        objects,
        notes: 0,
        unreadable,
        source: SourceKind::Folder,
    }
}
