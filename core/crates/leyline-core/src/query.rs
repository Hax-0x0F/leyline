//! Questions that a shell asks of a workspace that was read: a document by
//! path, the files of a space, its front page, the events and procedures of
//! a resource, and problem counts by file.
//!
//! The lookups use indexes built once, when the workspace is read, so they
//! do not read through every document again. Everything here only reads.

use std::collections::{BTreeMap, HashMap};

use crate::diagnostic::{Diagnostic, Severity};
use crate::layout::Expected;
use crate::markdown;
use crate::model::{Event, Kind, Object, Procedure};
use crate::workspace::{Content, Document, Report, Workspace};

/// The documents of a workspace by path and by space, and its events in
/// order, as positions in the workspace's list of documents.
#[derive(Debug, Default)]
pub(crate) struct Lookup {
    by_path: HashMap<String, usize>,
    /// Space folders, each with its documents in the workspace's order.
    spaces: BTreeMap<String, Vec<usize>>,
    /// Documents with a typed event, newest first ([`Workspace::events`]).
    events: Vec<usize>,
}

impl Lookup {
    pub(crate) fn new(documents: &[Document]) -> Lookup {
        let mut lookup = Lookup::default();
        let mut events: Vec<(usize, &Document, &Event)> = Vec::new();
        for (position, document) in documents.iter().enumerate() {
            lookup.by_path.insert(document.path.clone(), position);
            if let Some(folder) = &document.space {
                // Allocate the key only for the first file of a space.
                match lookup.spaces.get_mut(folder) {
                    Some(positions) => positions.push(position),
                    None => {
                        lookup.spaces.insert(folder.clone(), vec![position]);
                    }
                }
            }
            if let Some(Object::Event(event)) = document.object() {
                events.push((position, document, event));
            }
        }
        // Documents come in path order today, so the path only guards the
        // rule against a source that lists files in another order.
        events.sort_by(|(_, a_file, a), (_, b_file, b)| {
            b.noticed
                .cmp(&a.noticed)
                .then_with(|| a_file.path.cmp(&b_file.path))
        });
        lookup.events = events
            .into_iter()
            .map(|(position, _, _)| position)
            .collect();
        lookup
    }
}

/// The path of a space's front page.
fn front_page_path(folder: &str) -> String {
    format!("spaces/{folder}/notes/README.md")
}

/// The file name without its folder and extension.
fn stem(path: &str) -> &str {
    let name = path.rsplit('/').next().unwrap_or(path);
    name.rsplit_once('.').map_or(name, |(stem, _)| stem)
}

/// Whether `file` is in the space folder `folder`, or is that folder.
fn in_space(file: &str, folder: &str) -> bool {
    file.strip_prefix("spaces/")
        .and_then(|rest| rest.strip_prefix(folder))
        .is_some_and(|rest| rest.is_empty() || rest.starts_with('/'))
}

/// An event and the file that holds it.
#[derive(Clone, Copy, Debug)]
pub struct EventFile<'a> {
    /// The event's file.
    pub document: &'a Document,
    /// The event. Its file passed the checks of a single file; errors that
    /// only the whole-workspace check finds, such as a duplicate id, may
    /// remain.
    pub event: &'a Event,
}

impl Document {
    /// What a person would call the file: for a note, the text of its first
    /// level-1 heading (`#` and a space) outside code; for an object, its
    /// `name`, or a procedure's `title`, as written. Otherwise, or if that
    /// is empty or only white space, the file name without its extension.
    #[must_use]
    pub fn title(&self) -> &str {
        let found = match &self.content {
            Content::Note(text) => markdown::title(text),
            Content::Object(file) => file.name(),
            Content::Unreadable => None,
        };
        found
            .filter(|t| !t.trim().is_empty())
            .unwrap_or_else(|| stem(&self.path))
    }

    /// Whether this is a note.
    #[must_use]
    pub fn is_note(&self) -> bool {
        self.expected == Expected::Note
    }

    /// Whether this is a procedure file, of a space or shared, whether or
    /// not it passed its checks.
    #[must_use]
    pub fn is_procedure(&self) -> bool {
        self.expected == Expected::Object(Kind::Procedure)
    }

    /// Whether this note is its space's front page, `notes/README.md`
    /// (data model, Rules).
    #[must_use]
    pub fn is_front_page(&self) -> bool {
        self.is_note()
            && self
                .space
                .as_deref()
                .is_some_and(|folder| self.path == front_page_path(folder))
    }
}

impl Procedure {
    /// Whether `applies_to` names the resource with this id in `resources`,
    /// or its platform in `platforms`. Platforms match exactly, as written.
    #[must_use]
    pub fn applies_to_resource(&self, id: &str, platform: Option<&str>) -> bool {
        self.applies_to.as_ref().is_some_and(|a| {
            a.resources.iter().any(|r| r.as_str() == id)
                || platform.is_some_and(|p| a.platforms.iter().any(|q| q == p))
        })
    }
}

impl Workspace {
    fn at(&self, positions: &[usize]) -> impl Iterator<Item = &Document> {
        positions.iter().filter_map(|&p| self.documents().get(p))
    }

    /// The document at `path`, relative to the workspace with `/` between
    /// parts, exactly as written.
    #[must_use]
    pub fn document(&self, path: &str) -> Option<&Document> {
        self.lookup
            .by_path
            .get(path)
            .and_then(|&p| self.documents().get(p))
    }

    /// The one document whose `id` is `id`, as written. `None` if no
    /// document or several documents have it.
    #[must_use]
    pub fn document_with_id(&self, id: &str) -> Option<&Document> {
        match self.index.with_id(id) {
            [only] => self.documents().get(*only),
            _ => None,
        }
    }

    /// The space folders that hold at least one file that was read, in path
    /// order.
    pub fn spaces(&self) -> impl Iterator<Item = &str> {
        self.lookup.spaces.keys().map(String::as_str)
    }

    /// The `space.yml` of the space folder `folder`, if it was read.
    #[must_use]
    pub fn space_file(&self, folder: &str) -> Option<&Document> {
        self.index
            .space_file(folder)
            .and_then(|p| self.documents().get(p))
    }

    /// Every file read in the space folder `folder`, in the workspace's
    /// order. Empty if there is no such space.
    pub fn space_documents(&self, folder: &str) -> impl Iterator<Item = &Document> {
        self.at(self
            .lookup
            .spaces
            .get(folder)
            .map_or(&[][..], Vec::as_slice))
    }

    /// The notes of a space, including its front page, in the workspace's
    /// order.
    pub fn notes(&self, folder: &str) -> impl Iterator<Item = &Document> {
        self.space_documents(folder).filter(|d| d.is_note())
    }

    /// The procedure files of a space, in the workspace's order, including
    /// files with errors.
    pub fn space_procedures(&self, folder: &str) -> impl Iterator<Item = &Document> {
        self.space_documents(folder).filter(|d| d.is_procedure())
    }

    /// The shared procedure files, in the top-level `procedures/`, in the
    /// workspace's order, including files with errors.
    pub fn shared_procedures(&self) -> impl Iterator<Item = &Document> {
        self.documents()
            .iter()
            .filter(|d| d.space.is_none() && d.is_procedure())
    }

    /// The front page of a space: `notes/README.md`, if it was read.
    #[must_use]
    pub fn front_page(&self, folder: &str) -> Option<&Document> {
        self.document(&front_page_path(folder))
            .filter(|d| d.is_front_page())
    }

    /// The procedures that apply to a resource: those of its space, then the
    /// shared ones, that name it in `applies_to.resources` or name its
    /// platform in `applies_to.platforms` ([`Procedure::applies_to_resource`]).
    /// Each group is in the workspace's order. A procedure or resource whose
    /// file does not pass the checks of a single file (it has no typed
    /// object) takes no part; errors that only the whole-workspace check
    /// finds, such as a duplicate id, do not remove it. A procedure that
    /// names an id that two resources have applies to both. Empty if
    /// `resource` is not such a resource file in a space.
    #[must_use]
    pub fn resource_procedures(&self, resource: &Document) -> Vec<&Document> {
        let (Some(Object::Resource(r)), Some(folder)) = (resource.object(), &resource.space) else {
            return Vec::new();
        };
        // A typed resource is always in a resource file; this only guards
        // against a change to how files are typed.
        if resource.expected != Expected::Object(Kind::Resource) {
            return Vec::new();
        }
        let applies = |d: &&Document| match d.object() {
            Some(Object::Procedure(p)) => {
                p.applies_to_resource(r.id.as_str(), r.platform.as_deref())
            }
            _ => false,
        };
        self.space_procedures(folder)
            .filter(applies)
            .chain(self.shared_procedures().filter(applies))
            .collect()
    }

    /// Every event whose file passes the checks of a single file (it has a
    /// typed event), newest first. Errors that only the whole-workspace
    /// check finds, such as an event in the wrong space, do not remove it. `noticed` is a date
    /// (`YYYY-MM-DD`), so text order is date order. Events of one day are in
    /// path order.
    pub fn events(&self) -> impl Iterator<Item = EventFile<'_>> {
        self.at(&self.lookup.events)
            .filter_map(|document| match document.object() {
                Some(Object::Event(event)) => Some(EventFile { document, event }),
                _ => None,
            })
    }

    /// The events in the space folder `folder`, in the order of
    /// [`Workspace::events`].
    pub fn space_events<'a>(&'a self, folder: &'a str) -> impl Iterator<Item = EventFile<'a>> {
        self.events()
            .filter(move |e| e.document.space.as_deref() == Some(folder))
    }

    /// The events whose `resource` is `id`, in any space, in the order of
    /// [`Workspace::events`].
    pub fn resource_events<'a>(&'a self, id: &'a str) -> impl Iterator<Item = EventFile<'a>> {
        self.events()
            .filter(move |e| e.event.resource.as_str() == id)
    }
}

/// How many errors and warnings.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct ProblemCounts {
    /// Errors.
    pub errors: usize,
    /// Warnings.
    pub warnings: usize,
}

impl ProblemCounts {
    fn add(&mut self, severity: Severity) {
        match severity {
            Severity::Error => self.errors = self.errors.saturating_add(1),
            Severity::Warning => self.warnings = self.warnings.saturating_add(1),
        }
    }

    fn merge(&mut self, other: ProblemCounts) {
        self.errors = self.errors.saturating_add(other.errors);
        self.warnings = self.warnings.saturating_add(other.warnings);
    }
}

/// The problems of a [`Report`] counted by file, once
/// ([`Report::counts_by_file`]).
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct ProblemsByFile {
    files: BTreeMap<String, ProblemCounts>,
    /// Problems of the workspace as a whole, with no file.
    no_file: ProblemCounts,
}

impl ProblemsByFile {
    /// The problems in one file.
    #[must_use]
    pub fn file(&self, path: &str) -> ProblemCounts {
        self.files.get(path).copied().unwrap_or_default()
    }

    /// The problems in the space folder `folder`: in its files, and in the
    /// folder itself.
    #[must_use]
    pub fn space(&self, folder: &str) -> ProblemCounts {
        let mut total = self.file(&format!("spaces/{folder}"));
        // The files of a space are next to each other in path order.
        let prefix = format!("spaces/{folder}/");
        for (file, counts) in self.files.range(prefix.clone()..) {
            if !file.starts_with(&prefix) {
                break;
            }
            total.merge(*counts);
        }
        total
    }

    /// The problems outside every space folder: those with no file, and
    /// those in a file whose path does not start with `spaces/`.
    #[must_use]
    pub fn outside_spaces(&self) -> ProblemCounts {
        let mut total = self.no_file;
        for (file, counts) in &self.files {
            if !file.starts_with("spaces/") {
                total.merge(*counts);
            }
        }
        total
    }

    /// Each file with problems, in path order, with its counts.
    pub fn iter(&self) -> impl Iterator<Item = (&str, ProblemCounts)> {
        self.files
            .iter()
            .map(|(file, counts)| (file.as_str(), *counts))
    }
}

impl Report {
    /// Counts the problems by file. Count them once and keep the result:
    /// this goes through every problem.
    #[must_use]
    pub fn counts_by_file(&self) -> ProblemsByFile {
        let mut counts = ProblemsByFile::default();
        for problem in &self.problems {
            match &problem.file {
                Some(file) => counts
                    .files
                    .entry(file.clone())
                    .or_default()
                    .add(problem.severity()),
                None => counts.no_file.add(problem.severity()),
            }
        }
        counts
    }

    /// The problems in one file, in the report's order.
    pub fn problems_in_file<'a>(&'a self, path: &'a str) -> impl Iterator<Item = &'a Diagnostic> {
        self.problems
            .iter()
            .filter(move |p| p.file.as_deref() == Some(path))
    }

    /// The problems in the space folder `folder`, in its files and in the
    /// folder itself, in the report's order.
    pub fn problems_in_space<'a>(
        &'a self,
        folder: &'a str,
    ) -> impl Iterator<Item = &'a Diagnostic> {
        self.problems
            .iter()
            .filter(move |p| p.file.as_deref().is_some_and(|f| in_space(f, folder)))
    }
}

#[cfg(test)]
mod tests {
    use super::{ProblemCounts, ProblemsByFile, in_space, stem};

    #[test]
    fn a_space_counts_its_folder_and_files_only() {
        let one = |errors| ProblemCounts {
            errors,
            warnings: 0,
        };
        let mut counts = ProblemsByFile::default();
        for (file, errors) in [
            ("spaces/lab", 1),
            ("spaces/lab-x/space.yml", 10),
            ("spaces/lab.x/space.yml", 100),
            ("spaces/lab/notes/a.md", 1000),
            ("spaces/lab/space.yml", 10_000),
            ("spaces/lab0/space.yml", 100_000),
            ("spaces/labx", 1_000_000),
            ("procedures/lab.md", 10_000_000),
        ] {
            counts.files.insert(file.to_owned(), one(errors));
        }
        assert_eq!(counts.space("lab"), one(11_001));
        assert_eq!(counts.space("lab-x"), one(10));
        assert_eq!(counts.space("lab.x"), one(100));
        assert_eq!(counts.space("la"), one(0));
        assert_eq!(counts.outside_spaces(), one(10_000_000));
    }

    #[test]
    fn stem_drops_folder_and_extension() {
        assert_eq!(stem("spaces/lab/resources/router01.yml"), "router01");
        assert_eq!(stem("notes/README.md"), "README");
        assert_eq!(stem("plain"), "plain");
        assert_eq!(stem("spaces/lab/notes/.hidden"), "");
    }

    #[test]
    fn a_space_holds_its_folder_and_files_only() {
        assert!(in_space("spaces/lab", "lab"));
        assert!(in_space("spaces/lab/space.yml", "lab"));
        assert!(in_space("spaces/lab/notes/a/b.md", "lab"));
        assert!(!in_space("spaces/lab2/space.yml", "lab"));
        assert!(!in_space("spaces/labx", "lab"));
        assert!(!in_space("procedures/lab.md", "lab"));
        assert!(!in_space("spaces", "lab"));
    }
}
