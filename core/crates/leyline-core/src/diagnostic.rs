//! Problems found while reading and checking a workspace.

use std::fmt;

use crate::message::Text;

/// How serious a problem is.
#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord, Hash)]
pub enum Severity {
    /// The data is wrong or could not be read. `leyline check` fails.
    Error,
    /// Worth a look, but the data can still be used.
    Warning,
}

impl Severity {
    /// The stable name used in output: `error` or `warning`.
    #[must_use]
    pub fn as_str(self) -> &'static str {
        match self {
            Severity::Error => "error",
            Severity::Warning => "warning",
        }
    }
}

impl fmt::Display for Severity {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(self.as_str())
    }
}

macro_rules! codes {
    ($( $(#[$doc:meta])* $variant:ident = $text:literal, $severity:ident; )*) => {
        /// A stable code for each kind of problem.
        ///
        /// The text form (`as_str`) never changes meaning once released, so
        /// scripts and the shells can rely on it. New codes can be added.
        #[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord, Hash)]
        #[non_exhaustive]
        pub enum Code {
            $( $(#[$doc])* $variant, )*
        }

        impl Code {
            /// Every code, in the order they are documented.
            pub const ALL: &'static [Code] = &[ $( Code::$variant, )* ];

            /// The stable text form, for example `missing-reference`.
            #[must_use]
            pub fn as_str(self) -> &'static str {
                match self { $( Code::$variant => $text, )* }
            }

            /// The severity, which is fixed for each code.
            #[must_use]
            pub fn severity(self) -> Severity {
                match self { $( Code::$variant => Severity::$severity, )* }
            }
        }
    };
}

codes! {
    /// The workspace has no `leyline.yml`.
    WorkspaceFileMissing = "workspace-file-missing", Error;
    /// A space directory has no `space.yml`.
    SpaceFileMissing = "space-file-missing", Error;
    /// A file or directory that is not part of the layout. It is not read.
    UnknownFile = "unknown-file", Warning;
    /// Two names in one directory differ only in case or Unicode form.
    FileNameCollision = "file-name-collision", Warning;
    /// A sync tool's conflict copy of a note, recognised by its name. It is
    /// not read as a note; nothing is merged or deleted.
    ConflictCopy = "conflict-copy", Warning;
    /// A symbolic link. Links are never followed.
    LinkNotFollowed = "link-not-followed", Error;
    /// A file with more than one hard link. It is not read.
    HardLink = "hard-link", Error;
    /// A device, socket, pipe or other special file. It is not read.
    SpecialFile = "special-file", Error;
    /// A file over the size limit. It is not read.
    FileTooLarge = "file-too-large", Error;
    /// The workspace has more entries than the limit. Reading stopped.
    TooManyFiles = "too-many-files", Error;
    /// The files together are over the size limit. Reading stopped.
    WorkspaceTooLarge = "workspace-too-large", Error;
    /// Directories nested deeper than the limit. They are not read.
    TooDeep = "too-deep", Error;
    /// A path longer than the limit. It is not read.
    PathTooLong = "path-too-long", Error;
    /// A file name that is not valid UTF-8. It is not read.
    FileNameNotUtf8 = "file-name-not-utf8", Error;
    /// File content that is not valid UTF-8.
    NotUtf8 = "not-utf8", Error;
    /// The system could not read a file or directory.
    ReadFailed = "read-failed", Error;
    /// The YAML cannot be parsed.
    YamlSyntax = "yaml-syntax", Error;
    /// The file or front matter is empty.
    YamlEmpty = "yaml-empty", Error;
    /// The same key appears twice in one mapping.
    YamlDuplicateKey = "yaml-duplicate-key", Error;
    /// YAML anchors and aliases are not supported.
    YamlAlias = "yaml-alias", Error;
    /// YAML tags are not supported.
    YamlTag = "yaml-tag", Error;
    /// A file holds more than one YAML document.
    YamlMultipleDocuments = "yaml-multiple-documents", Error;
    /// YAML nested deeper than the limit.
    YamlTooDeep = "yaml-too-deep", Error;
    /// YAML with more values than the limit.
    YamlTooManyNodes = "yaml-too-many-nodes", Error;
    /// A YAML value with no JSON form, such as a list used as a key.
    YamlUnsupportedValue = "yaml-unsupported-value", Error;
    /// The top level of the file is not a mapping of fields.
    NotAMapping = "not-a-mapping", Error;
    /// A procedure without YAML front matter.
    FrontMatterMissing = "front-matter-missing", Error;
    /// The `schema` field is missing.
    SchemaMissing = "schema-missing", Error;
    /// A schema version this version of Leyline does not support. The file is
    /// kept as it is, and the workspace would open read-only.
    UnsupportedSchemaVersion = "unsupported-schema-version", Error;
    /// The `kind` field is missing.
    KindMissing = "kind-missing", Error;
    /// A `kind` that schema v0 does not have.
    UnknownKind = "unknown-kind", Error;
    /// The file's kind does not belong in its directory.
    WrongKind = "wrong-kind", Error;
    /// A field that schema v0 does not define anywhere. The file is kept as it
    /// is, and the workspace would open read-only.
    UnknownField = "unknown-field", Error;
    /// A field that schema v0 knows, used where it is not allowed.
    FieldNotAllowed = "field-not-allowed", Error;
    /// A required field is missing.
    MissingField = "missing-field", Error;
    /// A value of the wrong type, form or range.
    InvalidValue = "invalid-value", Error;
    /// Two access entries of one resource have the same id.
    DuplicateAccessId = "duplicate-access-id", Error;
    /// A name is in both `facts` and `intended`.
    FactsIntendedOverlap = "facts-intended-overlap", Error;
    /// A network range that is not a valid CIDR range.
    InvalidCidr = "invalid-cidr", Error;
    /// Two objects have the same id.
    DuplicateId = "duplicate-id", Error;
    /// A reference to an id that no object has.
    MissingReference = "missing-reference", Error;
    /// A reference to an object of the wrong kind.
    WrongReferenceKind = "wrong-reference-kind", Error;
    /// A reference that leaves its space where that is not allowed.
    ReferenceOutsideSpace = "reference-outside-space", Error;
    /// A link or jump route that names its own space.
    SameSpaceReference = "same-space-reference", Error;
    /// A jump route names an access entry that its resource does not have.
    UnknownAccess = "unknown-access", Error;
    /// A jump route names an access entry that is not SSH.
    JumpAccessNotSsh = "jump-access-not-ssh", Error;
    /// An `any` route lists another `any` route.
    NestedAnyRoute = "nested-any-route", Error;
    /// Routes that depend on each other in a loop.
    RouteCycle = "route-cycle", Error;
    /// Resources that are each other's parent in a loop.
    ParentCycle = "parent-cycle", Error;
    /// Procedures that extend each other in a loop.
    ExtendsCycle = "extends-cycle", Error;
    /// A procedure extends one that is not a shared procedure.
    ExtendsNotShared = "extends-not-shared", Error;
    /// A Kerberos login on an entry whose host is not a host name.
    KerberosNeedsHostName = "kerberos-needs-host-name", Error;
    /// A procedure is missing one of its sections.
    ProcedureMissingSection = "procedure-missing-section", Warning;
    /// A `.leyline` file larger than the limit. It is refused as a whole.
    ArchiveTooLarge = "archive-too-large", Error;
    /// A `.leyline` file with more entries than the limit. It is refused.
    ArchiveTooManyEntries = "archive-too-many-entries", Error;
    /// An entry of a `.leyline` file with a path longer than the limit. The
    /// file is refused.
    ArchivePathTooLong = "archive-path-too-long", Error;
    /// An entry of a `.leyline` file that unpacks to more than the file size
    /// limit. The file is refused.
    ArchiveFileTooLarge = "archive-file-too-large", Error;
    /// The entries of a `.leyline` file unpack to more than the limit. The
    /// file is refused.
    ArchiveUnpackedTooLarge = "archive-unpacked-too-large", Error;
    /// An entry of a `.leyline` file is compressed more than the limit
    /// allows, as in a ZIP bomb. The file is refused.
    ArchiveRatioTooHigh = "archive-ratio-too-high", Error;
    /// An entry name that is absolute, has `..`, `.` or empty parts,
    /// backslashes or control characters, or a second name. The file is
    /// refused.
    ArchiveUnsafePath = "archive-unsafe-path", Error;
    /// An entry name that is not UTF-8, or not marked as UTF-8. The file is
    /// refused.
    ArchiveNameNotUtf8 = "archive-name-not-utf8", Error;
    /// Two entries with the same name, names that differ only in case or
    /// Unicode form, or a name that is both a file and a folder. The file is
    /// refused.
    ArchiveDuplicateName = "archive-duplicate-name", Error;
    /// An entry that is a symbolic link. The file is refused.
    ArchiveLink = "archive-link", Error;
    /// An entry that is a device, pipe, socket or other special file. The
    /// file is refused.
    ArchiveSpecialFile = "archive-special-file", Error;
    /// An encrypted entry. The file is refused.
    ArchiveEncrypted = "archive-encrypted", Error;
    /// The whole file is encrypted with age (ADR 0024, proposed), which this
    /// version cannot read. The file is refused.
    ArchiveAgeEncrypted = "archive-age-encrypted", Error;
    /// A ZIP feature that Leyline does not read, such as a compression
    /// method other than stored and deflate. The file is refused.
    ArchiveUnsupported = "archive-unsupported", Error;
    /// A damaged archive, or one whose parts disagree: truncated, data before,
    /// between or after the entries, overlapping entries, or headers, sizes or
    /// checksums that do not match. The file is refused.
    ArchiveDamaged = "archive-damaged", Error;
}

impl Code {
    /// Whether the walk reports this code for a file or folder that it then
    /// does not read. In a `.leyline` file, saving would lose such a file.
    pub(crate) fn skips_file(self) -> bool {
        matches!(
            self,
            Code::UnknownFile
                | Code::ConflictCopy
                | Code::LinkNotFollowed
                | Code::HardLink
                | Code::SpecialFile
                | Code::FileTooLarge
                | Code::TooManyFiles
                | Code::WorkspaceTooLarge
                | Code::TooDeep
                | Code::PathTooLong
                | Code::FileNameNotUtf8
                | Code::ReadFailed
        )
    }

    /// Whether this code means that a `.leyline` file was refused as a whole,
    /// so nothing in it was read.
    #[must_use]
    pub fn refuses_archive(self) -> bool {
        matches!(
            self,
            Code::ArchiveTooLarge
                | Code::ArchiveTooManyEntries
                | Code::ArchivePathTooLong
                | Code::ArchiveFileTooLarge
                | Code::ArchiveUnpackedTooLarge
                | Code::ArchiveRatioTooHigh
                | Code::ArchiveUnsafePath
                | Code::ArchiveNameNotUtf8
                | Code::ArchiveDuplicateName
                | Code::ArchiveLink
                | Code::ArchiveSpecialFile
                | Code::ArchiveEncrypted
                | Code::ArchiveAgeEncrypted
                | Code::ArchiveUnsupported
                | Code::ArchiveDamaged
        )
    }
}

impl fmt::Display for Code {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(self.as_str())
    }
}

/// Another place that a problem refers to, such as the other file with the
/// same id.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Related {
    /// Path relative to the workspace, with `/` between parts.
    pub file: String,
    /// Line, starting at 1, if known.
    pub line: Option<u32>,
}

/// One problem, with where it is and how to fix it.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Diagnostic {
    /// What kind of problem it is.
    pub code: Code,
    /// Path relative to the workspace, with `/` between parts. `None` for a
    /// problem with the workspace as a whole.
    pub file: Option<String>,
    /// Line, starting at 1, if known.
    pub line: Option<u32>,
    /// Column, starting at 1, if known.
    pub column: Option<u32>,
    /// JSON Pointer (RFC 6901) to the field, if the problem is in one.
    pub pointer: Option<String>,
    /// What is wrong, in English, as the CLI prints it.
    pub message: String,
    /// How to fix it, in English.
    pub hint: String,
    /// What is wrong, as a text id and its arguments, for a shell to put in
    /// its own words.
    pub text: Text,
    /// How to fix it, as a text id and its arguments.
    pub fix: Text,
    /// Other places involved.
    pub related: Vec<Related>,
}

impl Diagnostic {
    /// A problem without a place. Use the builder methods to add one.
    #[must_use]
    pub fn new(code: Code, text: Text, fix: Text) -> Self {
        Diagnostic {
            code,
            file: None,
            line: None,
            column: None,
            pointer: None,
            message: text.english(),
            hint: fix.english(),
            text,
            fix,
            related: Vec::new(),
        }
    }

    /// Sets the file.
    #[must_use]
    pub fn in_file(mut self, file: impl Into<String>) -> Self {
        self.file = Some(file.into());
        self
    }

    /// Sets the line and column.
    #[must_use]
    pub fn at(mut self, position: Option<Position>) -> Self {
        if let Some(position) = position {
            self.line = Some(position.line);
            self.column = Some(position.column);
        }
        self
    }

    /// Sets the field.
    #[must_use]
    pub fn field(mut self, pointer: impl Into<String>) -> Self {
        let pointer = pointer.into();
        self.pointer = if pointer.is_empty() {
            None
        } else {
            Some(pointer)
        };
        self
    }

    /// Adds a related place.
    #[must_use]
    pub fn related(mut self, file: impl Into<String>, line: Option<u32>) -> Self {
        self.related.push(Related {
            file: file.into(),
            line,
        });
        self
    }

    /// The severity of the code.
    #[must_use]
    pub fn severity(&self) -> Severity {
        self.code.severity()
    }

    /// The field as people read it, for example `access[0].login`.
    #[must_use]
    pub fn field_path(&self) -> Option<String> {
        self.pointer.as_deref().map(readable_path)
    }
}

/// A place in a text file. Both numbers start at 1.
#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord, Hash)]
pub struct Position {
    /// Line, starting at 1.
    pub line: u32,
    /// Column in characters, starting at 1.
    pub column: u32,
}

/// Turns a JSON Pointer into a path for people: `/access/0/login` becomes
/// `access[0].login`.
#[must_use]
pub fn readable_path(pointer: &str) -> String {
    let mut out = String::new();
    for segment in pointer.split('/').skip(1) {
        let segment = segment.replace("~1", "/").replace("~0", "~");
        if !segment.is_empty() && segment.bytes().all(|b| b.is_ascii_digit()) {
            out.push('[');
            out.push_str(&segment);
            out.push(']');
        } else {
            if !out.is_empty() {
                out.push('.');
            }
            out.push_str(&segment);
        }
    }
    out
}

/// Escapes one JSON Pointer segment.
pub(crate) fn pointer_segment(segment: &str) -> String {
    segment.replace('~', "~0").replace('/', "~1")
}

/// Appends a segment to a JSON Pointer.
pub(crate) fn pointer_join(pointer: &str, segment: &str) -> String {
    format!("{pointer}/{}", pointer_segment(segment))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn readable_paths() {
        assert_eq!(readable_path(""), "");
        assert_eq!(readable_path("/access/0/login"), "access[0].login");
        assert_eq!(readable_path("/facts/a~1b"), "facts.a/b");
        assert_eq!(readable_path("/options/1"), "options[1]");
    }

    #[test]
    fn readme_documents_every_code() {
        let readme = include_str!("../../../README.md");
        let rows = readme.lines().filter(|l| {
            l.starts_with("| `") && (l.contains("| error |") || l.contains("| warning |"))
        });
        let documented: Vec<&str> = rows.filter_map(|l| l.split('`').nth(1)).collect();
        let codes: Vec<&str> = Code::ALL.iter().map(|c| c.as_str()).collect();
        assert_eq!(
            documented, codes,
            "core/README.md must list every code, in order"
        );
        for code in Code::ALL {
            let row = format!("| `{}` | {} |", code.as_str(), code.severity());
            assert!(readme.contains(&row), "core/README.md: {row}");
        }
    }

    #[test]
    fn codes_are_unique_kebab_case() {
        let mut seen = std::collections::BTreeSet::new();
        for code in Code::ALL {
            let text = code.as_str();
            assert!(seen.insert(text), "duplicate code {text}");
            assert!(
                text.bytes()
                    .all(|b| b.is_ascii_lowercase() || b.is_ascii_digit() || b == b'-'),
                "{text} is not kebab-case"
            );
        }
    }
}
