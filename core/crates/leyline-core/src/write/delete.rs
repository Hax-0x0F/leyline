//! Deleting a space, a location, a resource or a procedure (ADR 0023;
//! decided by the user on 2026-12-14 for issues #92 and #93, and for
//! procedures in issue #98).
//!
//! A deletion clears what refers to the object instead of refusing. The
//! core plans it first ([`Workspace::plan_deletion`],
//! [`crate::SingleFile::plan_deletion`]): the files that go and the fields
//! in other files that are cleared. The plan is made by checking the whole
//! workspace without the files that go. Each `missing-reference` that this
//! adds names a field to clear, or an object that cannot be without the
//! one that goes:
//!
//! - `parent`, `location`, an evidence item's `resource`, and a
//!   `route` of an access entry, a network or a default are removed;
//! - a link, an item of a procedure's `applies_to.resources` and an option
//!   of an `any` route are removed from their list, and a list or mapping
//!   left empty goes with it;
//! - a procedure's `extends` that names a shared procedure that goes is
//!   removed;
//! - an event of a resource that goes, an event that undoes an event that
//!   goes, and a jump route through a resource that goes, go too, and the
//!   plan is made again without them.
//!
//! Note text is never changed: a link in a note to an object that went is
//! shown among the links to fix. Every changed file is a minimal edit
//! ([`crate::yaml_edit`]); a procedure's front matter is edited in place. The
//! result must have no error that the workspace did not have before, or the
//! deletion is refused and nothing is written.
//!
//! In a folder, the changed files are written first
//! ([`Workspace::start_deletion`]), then the shell moves the files that go,
//! or the space's whole folder and the files that go from other spaces, to
//! the system Trash, and
//! [`Workspace::finish_deletion`] checks that the same files left the
//! workspace unchanged. A Trash that fails, and Undo, put the changed files
//! back ([`Workspace::restore_references`]) after the shell put the moved
//! files back. In a `.leyline` file, everything is one save, and the files
//! that go are kept in the plan for Undo while the app runs.

use std::collections::{BTreeMap, BTreeSet};
use std::fs::File;
use std::os::fd::OwnedFd;
use std::path::PathBuf;

use rustix::fs::{AtFlags, FileType, Mode, OFlags};
use rustix::io::Errno;
use serde_json::Value;

use super::object::NotAnObject;
use super::trash::{contents, in_workspace, open_path};
use super::{
    Base, Conflict, ConflictKind, Current, Folders, NewText, Unsafe, Version, WriteError,
    WritePlace, dir_error, editable_text, git_check, keep_form, markers_on_disk, may_replace,
    open_dir, read_current, write_in,
};
use crate::diagnostic::{Code, Diagnostic, Severity};
use crate::layout::{Expected, Place};
use crate::limits::Limits;
use crate::markdown;
use crate::model::{Id, Kind, Object};
use crate::reader::RawFile;
use crate::resolve::Index;
use crate::source::{FolderSource, Source};
use crate::workspace::{Content, Document, Workspace};
use crate::yaml_edit::{self, NotEditable};

/// What to delete.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum DeleteTarget<'a> {
    /// The space in this space folder (`spaces/<space>`), with everything
    /// in it.
    Space(&'a str),
    /// The location, resource or procedure in this file.
    Object(&'a str),
}

/// Why a file goes.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[non_exhaustive]
pub enum RemovedBecause {
    /// It holds the object that the person deletes.
    Target,
    /// It is in the folder of the space that the person deletes.
    InSpace,
    /// An event of a resource that goes: an event always names its
    /// resource, so it cannot stay without it.
    EventOfResource,
    /// An `undo` event of an event that goes: it always names the event it
    /// undoes.
    UndoOfEvent,
    /// A jump route through a resource that goes, or through one in a
    /// space that goes: the route cannot be without its jump host.
    JumpRoute,
}

/// A file that a deletion removes.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct RemovedFile {
    /// The path in the workspace.
    pub path: String,
    /// The kind of object in it; `None` for a note.
    pub kind: Option<Kind>,
    /// The object's id, as written.
    pub id: Option<Id>,
    /// The object's name, or a procedure's title, as written.
    pub name: Option<String>,
    /// The version that was read, which must still be on disk.
    pub version: Version,
    /// Why it goes.
    pub because: RemovedBecause,
    /// For a resource, how many access entries it has.
    pub access: usize,
}

/// A kind of field that a deletion clears.
#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord, Hash)]
#[non_exhaustive]
pub enum ClearedField {
    /// A resource's `parent`: it moves to the top level of its space.
    Parent,
    /// The `location` of a resource or a network.
    Location,
    /// A link to a resource in another space.
    Link,
    /// The `resource` of an evidence item of a found resource.
    Evidence,
    /// An item of a procedure's `applies_to.resources`.
    AppliesTo,
    /// The `route` of an access entry, a network or a default.
    Route,
    /// An option of an `any` route.
    RouteOption,
    /// A procedure's `extends`, which names a shared procedure that goes.
    /// The procedure then stands on its own.
    Extends,
}

/// A reference in another file that a deletion clears.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct ClearedReference {
    /// The file that changes.
    pub path: String,
    /// The kind of object in it.
    pub kind: Option<Kind>,
    /// Its id, as written.
    pub id: Option<Id>,
    /// Its name, or a procedure's title, as written.
    pub name: Option<String>,
    /// What is cleared.
    pub field: ClearedField,
    /// The field before the change, as a JSON Pointer.
    pub pointer: String,
    /// The id that it named, of an object that goes.
    pub target: Id,
}

/// The change of one file that clears references: its text before and
/// after, both exactly as bytes on disk.
#[derive(Clone, Debug)]
pub(crate) struct PlannedEdit {
    pub(crate) path: String,
    pub(crate) old: Vec<u8>,
    pub(crate) new: Vec<u8>,
}

impl PlannedEdit {
    fn base(&self) -> Version {
        Version::of(&self.old)
    }

    fn written(&self) -> Version {
        Version::of(&self.new)
    }
}

/// What a deletion removes and changes, for one confirmation, and what
/// Undo needs to put it back.
#[derive(Clone, Debug)]
pub struct DeletionPlan {
    /// The kind of object deleted: a space, a location or a resource.
    pub kind: Kind,
    /// Its file; `spaces/<space>/space.yml` for a space.
    pub path: String,
    /// The space folder it is in, or that is deleted; empty for a shared
    /// procedure.
    pub space: String,
    /// Its id, as written.
    pub id: Option<Id>,
    /// Its name, or its file's name if it has none.
    pub name: String,
    /// Every file that goes, the object's own first.
    pub removed: Vec<RemovedFile>,
    /// Every reference in another file that is cleared.
    pub cleared: Vec<ClearedReference>,
    /// For a space in a folder: files in its folder that Leyline does not
    /// read, such as another tool's file. They go with the folder.
    pub other_files: Vec<String>,
    pub(crate) edits: Vec<PlannedEdit>,
    /// For a `.leyline` file: every file that goes, with its bytes, which a
    /// file needs for Undo because it has no Trash.
    pub(crate) kept: Vec<(String, Vec<u8>)>,
}

impl DeletionPlan {
    /// The files whose references are cleared, in path order.
    #[must_use]
    pub fn changed_files(&self) -> Vec<&str> {
        self.edits.iter().map(|e| e.path.as_str()).collect()
    }

    /// What leaves a folder workspace: for a space its folder, then each
    /// file that goes from outside it, such as a jump route in another
    /// space through one of its resources; otherwise each file.
    #[must_use]
    pub fn leaves(&self) -> Vec<String> {
        let folder = (self.kind == Kind::Space).then(|| format!("spaces/{}", self.space));
        folder
            .into_iter()
            .chain(self.removed_outside().map(|r| r.path.clone()))
            .collect()
    }

    /// For a space, its folder with the trailing slash.
    pub(crate) fn space_prefix(&self) -> Option<String> {
        (self.kind == Kind::Space).then(|| format!("spaces/{}/", self.space))
    }

    /// The files that go one by one: every file outside a deleted space's
    /// folder, or every file when no space is deleted.
    fn removed_outside(&self) -> impl Iterator<Item = &RemovedFile> {
        let prefix = self.space_prefix();
        self.removed
            .iter()
            .filter(move |r| prefix.as_ref().is_none_or(|p| !r.path.starts_with(p)))
    }
}

/// A file or folder that the shell moves to the Trash, held open by the
/// core so that it can check afterwards what was moved.
#[derive(Debug)]
pub struct DeletionItem {
    /// The path in the workspace.
    pub path: String,
    /// Where it is on this computer now, found from the folder that the
    /// workspace was read through. The shell moves exactly this.
    pub location: PathBuf,
    held: Held,
    dir: OwnedFd,
    name: String,
    /// The version of each file read in it: its path below the item, or ""
    /// for a file.
    versions: Vec<(String, Version)>,
    /// For a folder: every entry found in it when it was held, as
    /// [`entries_below`] lists them.
    entries: BTreeSet<String>,
}

#[derive(Debug)]
enum Held {
    File(File),
    Folder(OwnedFd),
}

/// A deletion whose references are cleared on disk, waiting for the shell
/// to move its items to the Trash.
#[derive(Debug)]
pub struct DeletionCheck {
    /// What the shell moves to the Trash, in this order.
    pub items: Vec<DeletionItem>,
}

/// The missing references to clear, by file: each pointer, with the
/// problem that the check reported there.
type Fixes = BTreeMap<String, Vec<(String, Diagnostic)>>;

/// The object that a deletion starts from.
struct Target {
    kind: Kind,
    path: String,
    space: String,
    id: Option<Id>,
    name: String,
}

/// How a reference that a deletion leaves missing is fixed.
#[derive(Clone, Debug, PartialEq, Eq, PartialOrd, Ord)]
enum Removal {
    /// Remove the field at these keys.
    Key(Vec<String>),
    /// Remove the item at this index of the list at these keys.
    Item(Vec<String>, usize),
}

impl Workspace {
    /// Plans the deletion of `target` in a folder workspace. Reads the
    /// files whose references are cleared, through `folder`, and changes
    /// nothing.
    ///
    /// # Errors
    ///
    /// - `NotWritable` as for every write.
    /// - `NotAnObject` if the target is not a space, location or resource
    ///   that was read.
    /// - `NotEditable` with `Generated` for a generated resource: its
    ///   inventory owns it.
    /// - `NotCleared` if a file that names the object cannot be changed
    ///   here; `Invalid` if the result would have new errors, or with the
    ///   problems of each file not read if the workspace was not read
    ///   whole, as `Workspace::refuse_unread` says.
    /// - `Conflict` if a file to change is no longer the version read.
    pub fn plan_deletion(
        &self,
        folder: &FolderSource,
        target: DeleteTarget<'_>,
        limits: &Limits,
    ) -> Result<DeletionPlan, WriteError> {
        self.writable(folder).map_err(WriteError::NotWritable)?;
        let mut plan = self.plan(folder, target, limits)?;
        if plan.kind == Kind::Space {
            plan.other_files = self.files_not_read(&plan.space);
        }
        Ok(plan)
    }

    /// Checks every file of `plan` on disk, holds the files or the folder
    /// that go, and writes the cleared references. The shell then moves
    /// each item to the Trash and calls [`Workspace::finish_deletion`]; if
    /// a move fails, it puts back what it moved and calls
    /// [`Workspace::restore_references`].
    ///
    /// # Errors
    ///
    /// See [`WriteError`]. After an error nothing is changed: references
    /// written before it are put back.
    pub fn start_deletion(
        &self,
        folder: &FolderSource,
        plan: &DeletionPlan,
        limits: &Limits,
    ) -> Result<DeletionCheck, WriteError> {
        self.writable(folder).map_err(WriteError::NotWritable)?;
        let in_git = git_check(folder)?;
        let mut items = Vec::new();
        if plan.kind == Kind::Space {
            items.push(hold_folder(folder, plan, limits, in_git)?);
        }
        for removed in plan.removed_outside() {
            items.push(hold_file(
                folder,
                &removed.path,
                removed.version,
                limits,
                in_git,
            )?);
        }
        // Every file to change must be as read before any is written.
        for edit in &plan.edits {
            let place = place_of(&edit.path);
            let dir = Folders::open(folder, &place, false)?;
            let current = read_current(&dir.dir, place.name, limits.max_file_size)?;
            match current.version() {
                Some(v) if v == edit.base() => {}
                None if matches!(current, Current::Missing) => {
                    return Err(WriteError::Conflict(Conflict::new(
                        ConflictKind::Removed,
                        None,
                    )));
                }
                other => {
                    return Err(WriteError::Conflict(Conflict::new(
                        ConflictKind::Changed,
                        other,
                    )));
                }
            }
        }
        for (done, edit) in plan.edits.iter().enumerate() {
            let place = place_of(&edit.path);
            let result = Folders::open(folder, &place, false).and_then(|dir| {
                write_in(
                    &dir,
                    place.name,
                    Base::Read(edit.base()),
                    &mut NewText::Exact(&edit.new),
                    limits,
                    in_git,
                    &mut |_| {},
                )
            });
            if let Err(error) = result {
                // Put back what was written; each still has the version
                // written, unless another program changed it since.
                let _ = put_back(folder, &plan.edits[..done], limits, in_git);
                return Err(error);
            }
        }
        Ok(DeletionCheck { items })
    }

    /// Checks, after the shell moved every item of `check` to the Trash,
    /// that each one left the workspace and still holds the versions that
    /// were checked, and reads the workspace again.
    ///
    /// # Errors
    ///
    /// - `Io` if an item is still at its path: it was not moved; or if it
    ///   was deleted outright instead of being kept in the Trash.
    /// - `NotTrashed` if an item is in the workspace under another name.
    /// - `LeftInTrash` if what was moved is not what was checked, or
    ///   changed in between. It stays in the Trash.
    pub fn finish_deletion(
        &self,
        folder: &FolderSource,
        check: DeletionCheck,
        limits: &Limits,
    ) -> Result<Workspace, WriteError> {
        for item in check.items {
            item.after_move(folder, limits)?;
        }
        Ok(Workspace::read(folder, limits))
    }

    /// Puts back every reference that `plan` cleared, in files that still
    /// have the version the deletion wrote, and reads the workspace again.
    /// For Undo, after the shell put the moved files back, and after a move
    /// to the Trash failed.
    ///
    /// # Errors
    ///
    /// The first error; the other files are still put back. A file changed
    /// since the deletion is a `Conflict` and keeps its change.
    pub fn restore_references(
        &self,
        folder: &FolderSource,
        plan: &DeletionPlan,
        limits: &Limits,
    ) -> Result<Workspace, WriteError> {
        self.writable(folder).map_err(WriteError::NotWritable)?;
        let in_git = git_check(folder)?;
        put_back(folder, &plan.edits, limits, in_git)?;
        Ok(Workspace::read(folder, limits))
    }

    /// The plan, from the files as `source` has them now.
    pub(crate) fn plan(
        &self,
        source: &dyn Source,
        target: DeleteTarget<'_>,
        limits: &Limits,
    ) -> Result<DeletionPlan, WriteError> {
        let documents = self.documents();
        let Target {
            kind,
            path,
            space,
            id,
            name,
        } = self.target(target)?;
        let mut removed: BTreeMap<String, RemovedBecause> = BTreeMap::new();
        removed.insert(path.clone(), RemovedBecause::Target);
        if kind == Kind::Space {
            for document in self.space_documents(&space) {
                removed
                    .entry(document.path.clone())
                    .or_insert(RemovedBecause::InSpace);
            }
        }
        let before = errors_of(documents);
        let missing_before: BTreeSet<(String, String)> = before
            .iter()
            .filter(|p| p.code == Code::MissingReference)
            .filter_map(|p| Some((p.file.clone()?, p.pointer.clone()?)))
            .collect();
        let (rest, fixes) = spread(documents, &mut removed, &missing_before);
        let prefix = (kind == Kind::Space).then(|| format!("spaces/{space}/"));
        self.refuse_unread(&|path| {
            removed.contains_key(path) || prefix.as_ref().is_some_and(|p| path.starts_with(p))
        })?;
        let mut cleared = Vec::new();
        let mut edits = Vec::new();
        let mut after: Vec<Document> = Vec::with_capacity(rest.len());
        let mut changed: BTreeMap<String, Document> = BTreeMap::new();
        for (file, found) in &fixes {
            let document = rest
                .iter()
                .find(|d| &d.path == file)
                .ok_or(WriteError::Invalid(
                    found.iter().map(|(_, p)| p.clone()).collect(),
                ))?;
            let (edit, done) = clear_in(source, document, found, limits)?;
            cleared.extend(done);
            let (new_document, problems) = crate::workspace::load(
                RawFile {
                    path: file.clone(),
                    place: Place {
                        space: document.space.clone(),
                        expected: document.expected.clone(),
                    },
                    bytes: edit.new.clone(),
                },
                limits,
            );
            let errors: Vec<Diagnostic> = problems
                .into_iter()
                .filter(|p| p.severity() == Severity::Error)
                .collect();
            if !errors.is_empty() {
                return Err(WriteError::Invalid(errors));
            }
            changed.insert(file.clone(), new_document);
            edits.push(edit);
        }
        for document in rest {
            match changed.remove(&document.path) {
                Some(new) => after.push(new),
                None => after.push(document),
            }
        }
        refuse_new_errors(&before, &errors_of(&after), &fixes)?;
        let removed: Vec<RemovedFile> = order_removed(documents, &removed);
        Ok(DeletionPlan {
            kind,
            path,
            space,
            id,
            name,
            removed,
            cleared,
            other_files: Vec::new(),
            edits,
            kept: Vec::new(),
        })
    }

    /// The object to delete: its kind, file, space folder, id and name.
    fn target(&self, target: DeleteTarget<'_>) -> Result<Target, WriteError> {
        let no_file = WriteError::NotAnObject(NotAnObject::NoSuchFile);
        let document = match target {
            DeleteTarget::Space(folder) => {
                if !self.spaces().any(|s| s == folder) {
                    return Err(WriteError::NotAnObject(NotAnObject::NoSuchSpace));
                }
                self.space_file(folder).ok_or(no_file)?
            }
            DeleteTarget::Object(path) => {
                let document = self
                    .documents()
                    .iter()
                    .find(|d| d.path == path)
                    .ok_or(no_file)?;
                if !matches!(
                    document.expected,
                    Expected::Object(Kind::Location | Kind::Resource | Kind::Procedure)
                ) {
                    return Err(WriteError::NotAnObject(NotAnObject::OutsideLayout));
                }
                document
            }
        };
        let Expected::Object(kind) = document.expected else {
            return Err(WriteError::NotAnObject(NotAnObject::OutsideLayout));
        };
        let file = document.object_file();
        if kind == Kind::Resource && file.is_some_and(|f| f.raw.get("source").is_some()) {
            return Err(WriteError::NotEditable(NotEditable::Generated));
        }
        // A shared procedure belongs to no space.
        let space = match (&document.space, kind) {
            (Some(space), _) => space.clone(),
            (None, Kind::Procedure) => String::new(),
            (None, _) => return Err(WriteError::NotAnObject(NotAnObject::OutsideLayout)),
        };
        let id = file.and_then(|f| f.id()).map(|i| Id(i.to_owned()));
        let name = file
            .and_then(|f| f.name())
            .map_or_else(|| file_name(&document.path), str::to_owned);
        Ok(Target {
            kind,
            path: document.path.clone(),
            space,
            id,
            name,
        })
    }

    /// Refuses a deletion when the workspace was not read whole, so that a
    /// file that names what goes could be missed and keep a reference to
    /// it: the walk stopped at a limit, or an object file that does not go
    /// was skipped or could not be parsed. Files the layout never reads as
    /// objects do not count: a file outside the layout, a conflict copy, and
    /// anything in a space's `notes`, whose text a deletion never changes.
    fn refuse_unread(&self, goes: &dyn Fn(&str) -> bool) -> Result<(), WriteError> {
        let unparsed: BTreeSet<&str> = self
            .documents()
            .iter()
            .filter(|d| {
                matches!(d.content, Content::Unreadable)
                    && matches!(d.expected, Expected::Object(_))
            })
            .map(|d| d.path.as_str())
            .collect();
        let found: Vec<Diagnostic> = self
            .problems()
            .iter()
            .filter(|p| {
                if matches!(p.code, Code::TooManyFiles | Code::WorkspaceTooLarge) {
                    return true;
                }
                let Some(file) = p.file.as_deref() else {
                    return false;
                };
                if goes(file) || in_notes(file) {
                    return false;
                }
                let skipped = p.code.skips_file()
                    && !matches!(
                        p.code,
                        Code::UnknownFile | Code::ConflictCopy | Code::TooDeep
                    );
                skipped || (unparsed.contains(file) && p.severity() == Severity::Error)
            })
            .cloned()
            .collect();
        if found.is_empty() {
            Ok(())
        } else {
            Err(WriteError::Invalid(found))
        }
    }

    /// Files and folders in a space folder that the walk reported and did
    /// not read or open.
    fn files_not_read(&self, space: &str) -> Vec<String> {
        let prefix = format!("spaces/{space}/");
        let read: BTreeSet<&str> = self.documents().iter().map(|d| d.path.as_str()).collect();
        let found: BTreeSet<String> = self
            .problems()
            .iter()
            .filter(|p| p.code.skips_file())
            .filter_map(|p| p.file.clone())
            .filter(|f| f.starts_with(&prefix) && !read.contains(f.as_str()))
            .collect();
        found.into_iter().collect()
    }
}

/// The files left when everything that cannot be without the removed
/// objects is removed too, and the fields to clear in them: each new
/// missing reference, by file, with its pointer.
fn spread(
    documents: &[Document],
    removed: &mut BTreeMap<String, RemovedBecause>,
    missing_before: &BTreeSet<(String, String)>,
) -> (Vec<Document>, Fixes) {
    loop {
        let rest: Vec<Document> = documents
            .iter()
            .filter(|d| !removed.contains_key(&d.path))
            .cloned()
            .collect();
        let mut fixes = Fixes::new();
        let mut grew = false;
        for problem in errors_of(&rest) {
            let (Some(file), Some(pointer)) = (&problem.file, &problem.pointer) else {
                continue;
            };
            if problem.code != Code::MissingReference
                || missing_before.contains(&(file.clone(), pointer.clone()))
            {
                continue;
            }
            let kind = rest
                .iter()
                .find(|d| &d.path == file)
                .and_then(|d| d.object_file())
                .and_then(|f| f.kind);
            match (kind, pointer.as_str()) {
                (Some(Kind::Event), "/resource") => {
                    removed.insert(file.clone(), RemovedBecause::EventOfResource);
                    grew = true;
                }
                (Some(Kind::Event), "/undoes") => {
                    removed.insert(file.clone(), RemovedBecause::UndoOfEvent);
                    grew = true;
                }
                (Some(Kind::Route), p) if p.starts_with("/jump/") => {
                    removed.insert(file.clone(), RemovedBecause::JumpRoute);
                    grew = true;
                }
                _ => fixes
                    .entry(file.clone())
                    .or_default()
                    .push((pointer.clone(), problem.clone())),
            }
        }
        if !grew {
            return (rest, fixes);
        }
    }
}

/// The errors of the check of the whole workspace.
fn errors_of(documents: &[Document]) -> Vec<Diagnostic> {
    let index = Index::new(documents);
    crate::check::workspace(documents, &index)
        .into_iter()
        .filter(|p| p.severity() == Severity::Error)
        .collect()
}

/// Refuses a result with an error that the workspace did not have before,
/// other than in a changed file where the same kind of error was there.
fn refuse_new_errors(
    before: &[Diagnostic],
    after: &[Diagnostic],
    changed: &Fixes,
) -> Result<(), WriteError> {
    let new: Vec<Diagnostic> = after
        .iter()
        .filter(|p| {
            !before.iter().any(|b| {
                b.code == p.code
                    && b.file == p.file
                    && (b.pointer == p.pointer
                        || p.file.as_ref().is_some_and(|f| changed.contains_key(f)))
            })
        })
        .cloned()
        .collect();
    if new.is_empty() {
        Ok(())
    } else {
        Err(WriteError::Invalid(new))
    }
}

/// The removed files, with what was read of them: the object's own first,
/// then the rest in path order.
fn order_removed(
    documents: &[Document],
    removed: &BTreeMap<String, RemovedBecause>,
) -> Vec<RemovedFile> {
    let mut out: Vec<RemovedFile> = documents
        .iter()
        .filter_map(|d| {
            let because = *removed.get(&d.path)?;
            let file = d.object_file();
            Some(RemovedFile {
                path: d.path.clone(),
                kind: match d.expected {
                    Expected::Object(kind) => Some(kind),
                    Expected::Note => None,
                },
                id: file.and_then(|f| f.id()).map(|i| Id(i.to_owned())),
                name: file.and_then(|f| f.name()).map(str::to_owned),
                version: d.version,
                because,
                access: match d.object() {
                    Some(Object::Resource(r)) => r.access.len(),
                    _ => 0,
                },
            })
        })
        .collect();
    out.sort_by(|a, b| {
        (a.because != RemovedBecause::Target, &a.path)
            .cmp(&(b.because != RemovedBecause::Target, &b.path))
    });
    out
}

/// Whether `path` is in a space's `notes` folder.
fn in_notes(path: &str) -> bool {
    let mut parts = path.split('/');
    parts.next() == Some("spaces") && parts.nth(1) == Some("notes")
}

/// The last part of a path, without `.yml`.
fn file_name(path: &str) -> String {
    let name = path.rsplit('/').next().unwrap_or(path);
    name.strip_suffix(".yml").unwrap_or(name).to_owned()
}

/// What clears a missing reference at `pointer`, and the kind of field.
fn fix_for(pointer: &str) -> Option<(ClearedField, Removal)> {
    let parts: Vec<String> = pointer
        .split('/')
        .skip(1)
        .map(|p| p.replace("~1", "/").replace("~0", "~"))
        .collect();
    let keys = |n: usize| parts[..n].to_vec();
    let index = |i: usize| parts.get(i).and_then(|p| p.parse::<usize>().ok());
    let names: Vec<&str> = parts.iter().map(String::as_str).collect();
    match names.as_slice() {
        ["parent"] => Some((ClearedField::Parent, Removal::Key(keys(1)))),
        ["location"] => Some((ClearedField::Location, Removal::Key(keys(1)))),
        ["route"] | ["access" | "defaults", _, "route"] => {
            Some((ClearedField::Route, Removal::Key(parts.clone())))
        }
        ["evidence", _, "resource"] => Some((ClearedField::Evidence, Removal::Key(keys(3)))),
        ["links", _, "space" | "resource"] => {
            Some((ClearedField::Link, Removal::Item(keys(1), index(1)?)))
        }
        ["applies_to", "resources", _] => {
            Some((ClearedField::AppliesTo, Removal::Item(keys(2), index(2)?)))
        }
        ["options", _] => Some((ClearedField::RouteOption, Removal::Item(keys(1), index(1)?))),
        ["extends"] => Some((ClearedField::Extends, Removal::Key(keys(1)))),
        _ => None,
    }
}

/// The new bytes of `document` with the references in `list` cleared, and
/// what was cleared.
fn clear_in(
    source: &dyn Source,
    document: &Document,
    found: &[(String, Diagnostic)],
    limits: &Limits,
) -> Result<(PlannedEdit, Vec<ClearedReference>), WriteError> {
    let path = &document.path;
    let not_cleared = |reason: NotEditable| WriteError::NotCleared {
        path: path.clone(),
        reason,
    };
    let file = document
        .object_file()
        .ok_or_else(|| not_cleared(NotEditable::NotChecked))?;
    // Only a resource is generated; an event's `source` says who saw it.
    if file.kind == Some(Kind::Resource) && file.raw.get("source").is_some() {
        return Err(not_cleared(NotEditable::Generated));
    }
    let mut value = file.raw.clone();
    let mut removals = BTreeSet::new();
    let mut cleared = Vec::new();
    for (pointer, problem) in found {
        let (field, removal) =
            fix_for(pointer).ok_or_else(|| WriteError::Invalid(vec![problem.clone()]))?;
        let target = value
            .pointer(pointer)
            .and_then(Value::as_str)
            .map(|t| Id(t.to_owned()))
            .ok_or_else(|| WriteError::Invalid(vec![problem.clone()]))?;
        cleared.push(ClearedReference {
            path: path.clone(),
            kind: file.kind,
            id: file.id().map(|i| Id(i.to_owned())),
            name: file.name().map(str::to_owned),
            field,
            pointer: pointer.clone(),
            target,
        });
        removals.insert(removal);
    }
    // Fields first, then list items from the last, so that indexes hold.
    let (keys, mut items): (Vec<Removal>, Vec<Removal>) = removals
        .into_iter()
        .partition(|r| matches!(r, Removal::Key(_)));
    items.sort_by(|a, b| b.cmp(a));
    let mut touched = Vec::new();
    for removal in keys.iter().chain(&items) {
        match removal {
            Removal::Key(keys) => {
                let (last, parent) = keys
                    .split_last()
                    .ok_or_else(|| not_cleared(NotEditable::Unverified))?;
                if let Some(Value::Object(map)) = at_mut(&mut value, parent) {
                    map.remove(last);
                }
                touched.push(parent.to_vec());
            }
            Removal::Item(keys, index) => {
                if let Some(Value::Array(items)) = at_mut(&mut value, keys)
                    && *index < items.len()
                {
                    items.remove(*index);
                }
                touched.push(keys.clone());
            }
        }
    }
    prune(&mut value, touched);
    let bytes = source
        .read(path, limits.max_file_size)
        .map_err(|_| WriteError::Conflict(Conflict::new(ConflictKind::Removed, None)))?;
    if Version::of(&bytes) != document.version {
        return Err(WriteError::Conflict(Conflict::new(
            ConflictKind::Changed,
            Some(Version::of(&bytes)),
        )));
    }
    if std::str::from_utf8(&bytes).is_err() {
        return Err(WriteError::NotText);
    }
    let text = editable_text(&bytes);
    let new_text = if matches!(document.expected, Expected::Object(Kind::Procedure)) {
        let split =
            markdown::front_matter(&text).ok_or_else(|| not_cleared(NotEditable::NotChecked))?;
        // The front matter is a slice of `text`, so its place is known.
        let start = split.front.as_ptr() as usize - text.as_ptr() as usize;
        let end = start + split.front.len();
        let front = yaml_edit::edit(split.front, &value, limits).map_err(not_cleared)?;
        format!("{}{front}{}", &text[..start], &text[end..])
    } else {
        yaml_edit::edit(&text, &value, limits).map_err(not_cleared)?
    };
    let new = keep_form(Some(&bytes), &new_text, limits)?;
    Ok((
        PlannedEdit {
            path: path.clone(),
            old: bytes,
            new,
        },
        cleared,
    ))
}

fn at_mut<'v>(value: &'v mut Value, keys: &[String]) -> Option<&'v mut Value> {
    keys.iter().try_fold(value, |v, key| match v {
        Value::Object(map) => map.get_mut(key),
        Value::Array(list) => key.parse::<usize>().ok().and_then(|i| list.get_mut(i)),
        _ => None,
    })
}

/// Removes a list or mapping left empty by a removal, and then its own
/// container if that is left empty too. The top mapping always stays.
fn prune(value: &mut Value, touched: Vec<Vec<String>>) {
    for mut keys in touched {
        while let Some((last, parent)) = keys.split_last() {
            let empty = match at_mut(value, &keys) {
                Some(Value::Object(map)) => map.is_empty(),
                Some(Value::Array(items)) => items.is_empty(),
                _ => false,
            };
            if !empty {
                break;
            }
            let last = last.clone();
            let parent = parent.to_vec();
            match at_mut(value, &parent) {
                Some(Value::Object(map)) => {
                    map.remove(&last);
                }
                Some(Value::Array(items)) => {
                    if let Ok(i) = last.parse::<usize>()
                        && i < items.len()
                    {
                        items.remove(i);
                    }
                }
                _ => break,
            }
            keys = parent;
        }
    }
}

/// The place of an existing file, by its path.
fn place_of(path: &str) -> WritePlace<'_> {
    let parts: Vec<&str> = path.split('/').collect();
    let (name, folders) = parts.split_last().map_or(("", &[][..]), |(n, f)| (*n, f));
    WritePlace {
        folders: folders.to_vec(),
        fixed: folders.len(),
        fresh: None,
        name,
    }
}

/// Writes back the old bytes of each edit whose file still has the bytes
/// that the edit wrote. Goes on after an error and returns the first.
fn put_back(
    folder: &FolderSource,
    edits: &[PlannedEdit],
    limits: &Limits,
    in_git: bool,
) -> Result<(), WriteError> {
    let mut first = None;
    for edit in edits {
        let place = place_of(&edit.path);
        let result = Folders::open(folder, &place, false).and_then(|dir| {
            write_in(
                &dir,
                place.name,
                Base::Read(edit.written()),
                &mut NewText::Exact(&edit.old),
                limits,
                in_git,
                &mut |_| {},
            )
        });
        if let Err(error) = result {
            first.get_or_insert(error);
        }
    }
    first.map_or(Ok(()), Err)
}

/// Checks a file that goes, as a note's delete does, and holds it open.
fn hold_file(
    folder: &FolderSource,
    path: &str,
    base: Version,
    limits: &Limits,
    in_git: bool,
) -> Result<DeletionItem, WriteError> {
    let place = place_of(path);
    let dir = Folders::open(folder, &place, false)?.dir;
    check_file(&dir, place.name, base, limits, in_git)?;
    let fd = rustix::fs::openat(
        &dir,
        place.name,
        OFlags::RDONLY | OFlags::NOFOLLOW | OFlags::NONBLOCK | OFlags::CLOEXEC,
        Mode::empty(),
    )
    .map_err(|errno| match errno {
        Errno::LOOP => WriteError::Unsafe(Unsafe::Link),
        Errno::NOENT => WriteError::Conflict(Conflict::new(ConflictKind::Removed, None)),
        other => other.into(),
    })?;
    let stat = rustix::fs::fstat(&fd)?;
    if FileType::from_raw_mode(stat.st_mode) != FileType::RegularFile || stat.st_nlink != 1 {
        return Err(WriteError::Conflict(Conflict::new(
            ConflictKind::Changed,
            None,
        )));
    }
    let mut file = File::from(fd);
    let opened = contents(&mut file, limits.max_file_size)?;
    if opened.as_deref().map(Version::of) != Some(base) {
        return Err(WriteError::Conflict(Conflict::new(
            ConflictKind::Changed,
            opened.as_deref().map(Version::of),
        )));
    }
    let mut location = open_path(&dir)?;
    location.push(place.name);
    Ok(DeletionItem {
        path: path.to_owned(),
        location,
        held: Held::File(file),
        dir,
        name: place.name.to_owned(),
        versions: vec![(String::new(), base)],
        entries: BTreeSet::new(),
    })
}

/// Checks the file `name` in `dir` before it goes: still the version
/// read, without conflict markers in git, and not read-only or locked.
fn check_file(
    dir: &OwnedFd,
    name: &str,
    base: Version,
    limits: &Limits,
    in_git: bool,
) -> Result<(), WriteError> {
    let current = read_current(dir, name, limits.max_file_size)?;
    let Current::File {
        bytes,
        mode,
        locked,
        ..
    } = &current
    else {
        return Err(WriteError::Conflict(Conflict::new(
            ConflictKind::Removed,
            None,
        )));
    };
    let Some(bytes) = bytes.as_ref().filter(|b| Version::of(b) == base) else {
        return Err(WriteError::Conflict(Conflict::new(
            ConflictKind::Changed,
            current.version(),
        )));
    };
    markers_on_disk(bytes, in_git)?;
    may_replace(dir, name, *mode, *locked)
}

/// Checks every file read in a space's folder that goes with it, and
/// holds the folder open.
fn hold_folder(
    folder: &FolderSource,
    plan: &DeletionPlan,
    limits: &Limits,
    in_git: bool,
) -> Result<DeletionItem, WriteError> {
    let name = plan.space.as_str();
    let place = WritePlace {
        folders: vec!["spaces"],
        fixed: 1,
        fresh: None,
        name,
    };
    let dir = Folders::open(folder, &place, false)?.dir;
    let held = open_dir(&dir, name).map_err(|errno| dir_error(&dir, name, errno))?;
    let prefix = format!("spaces/{name}/");
    let mut versions = Vec::new();
    // A file that goes from another space is held on its own.
    for removed in &plan.removed {
        let Some(rel) = removed.path.strip_prefix(&prefix) else {
            continue;
        };
        let (inner, file) = open_below(&held, rel)?;
        check_file(&inner, file, removed.version, limits, in_git)?;
        versions.push((rel.to_owned(), removed.version));
    }
    // The whole folder goes, so it must hold exactly what the plan lists:
    // a file added since would go to the Trash unlisted, with references
    // to it in other spaces left missing.
    let not_read: BTreeSet<String> = plan
        .other_files
        .iter()
        .filter_map(|p| p.strip_prefix(&prefix).map(str::to_owned))
        .collect();
    let planned: BTreeSet<String> = versions
        .iter()
        .map(|(rel, _)| rel.clone())
        .chain(not_read.iter().cloned())
        .collect();
    let entries = entries_below(&held, &not_read, limits.max_entries)?;
    if entries.as_ref() != Some(&planned) {
        return Err(WriteError::Conflict(Conflict::new(
            ConflictKind::Changed,
            None,
        )));
    }
    let mut location = open_path(&dir)?;
    location.push(name);
    Ok(DeletionItem {
        path: format!("spaces/{name}"),
        location,
        held: Held::Folder(held),
        dir,
        name: name.to_owned(),
        versions,
        entries: planned,
    })
}

/// Every entry below the folder `top` that the walk of a workspace would
/// find, by its path below `top`: each file, link and special file, and
/// each folder in `closed`, which is not opened because the walk did not
/// read it either. Left out, as the walk leaves them out silently:
/// `.DS_Store`, a `._name` next to `name`, and folders that hold nothing.
/// `None` if there are more than `limit` entries.
fn entries_below(
    top: &OwnedFd,
    closed: &BTreeSet<String>,
    limit: usize,
) -> Result<Option<BTreeSet<String>>, WriteError> {
    let mut found = BTreeSet::new();
    let mut seen = 0usize;
    let mut folders = vec![(rustix::io::dup(top)?, String::new())];
    while let Some((dir, rel)) = folders.pop() {
        let mut names: Vec<std::ffi::CString> = Vec::new();
        for entry in rustix::fs::Dir::read_from(&dir)? {
            let entry = entry?;
            let raw = entry.file_name();
            if !matches!(raw.to_bytes(), b"." | b"..") {
                names.push(raw.to_owned());
            }
        }
        let lossy: BTreeSet<String> = names
            .iter()
            .map(|n| n.to_string_lossy().into_owned())
            .collect();
        for raw in &names {
            seen += 1;
            if seen > limit {
                return Ok(None);
            }
            let name = raw.to_string_lossy();
            // As the walk in a folder, which reports a name that is not
            // UTF-8 with this lossy form.
            if name == ".DS_Store"
                || name
                    .strip_prefix("._")
                    .is_some_and(|base| !base.is_empty() && lossy.contains(base))
            {
                continue;
            }
            let path = if rel.is_empty() {
                name.clone().into_owned()
            } else {
                format!("{rel}/{name}")
            };
            let is_folder = rustix::fs::statat(&dir, raw.as_c_str(), AtFlags::SYMLINK_NOFOLLOW)
                .is_ok_and(|s| FileType::from_raw_mode(s.st_mode) == FileType::Directory);
            match raw.to_str() {
                Ok(utf8) if is_folder && !closed.contains(&path) => {
                    let inner =
                        open_dir(&dir, utf8).map_err(|errno| dir_error(&dir, utf8, errno))?;
                    folders.push((inner, path));
                }
                _ => {
                    found.insert(path);
                }
            }
        }
    }
    Ok(Some(found))
}

/// The folder of the file at `rel` below `top`, opened without following
/// a link, and the file's name.
fn open_below<'r>(top: &OwnedFd, rel: &'r str) -> Result<(OwnedFd, &'r str), WriteError> {
    let parts: Vec<&str> = rel.split('/').collect();
    let (name, folders) = parts
        .split_last()
        .ok_or(WriteError::Conflict(Conflict::new(
            ConflictKind::Removed,
            None,
        )))?;
    let mut current = rustix::io::dup(top)?;
    for part in folders {
        current = open_dir(&current, part).map_err(|errno| dir_error(&current, part, errno))?;
    }
    Ok((current, name))
}

impl DeletionItem {
    /// Checks the item after the shell moved it to the Trash.
    fn after_move(self, folder: &FolderSource, limits: &Limits) -> Result<(), WriteError> {
        let stat = match &self.held {
            Held::File(file) => rustix::fs::fstat(file)?,
            Held::Folder(fd) => rustix::fs::fstat(fd)?,
        };
        let at_path = rustix::fs::statat(&self.dir, self.name.as_str(), AtFlags::SYMLINK_NOFOLLOW);
        if matches!(&at_path, Ok(s) if s.st_dev == stat.st_dev && s.st_ino == stat.st_ino) {
            return Err(WriteError::Io(std::io::Error::other(format!(
                "{} was not moved to the Trash",
                self.path
            ))));
        }
        if stat.st_nlink == 0 {
            // Gone for good, not kept in the Trash: another program deleted
            // it, or the Trash was emptied, before this check.
            return Err(WriteError::Io(std::io::Error::other(format!(
                "{} was deleted outright, not kept in the Trash",
                self.path
            ))));
        }
        let now = match &self.held {
            Held::File(file) => in_workspace(folder, file)?,
            Held::Folder(fd) => in_workspace(folder, fd)?,
        };
        if let Some(now) = now {
            return Err(WriteError::NotTrashed {
                now: now.to_str().map(str::to_owned),
            });
        }
        match self.held {
            Held::File(mut file) => {
                let bytes = contents(&mut file, limits.max_file_size)?;
                let version = bytes.as_deref().map(Version::of);
                if version != self.versions.first().map(|v| v.1) {
                    return Err(WriteError::LeftInTrash { current: version });
                }
            }
            Held::Folder(fd) => {
                for (rel, version) in &self.versions {
                    let (inner, name) = open_below(&fd, rel)?;
                    let current = read_current(&inner, name, limits.max_file_size)?;
                    if current.version() != Some(*version) {
                        return Err(WriteError::LeftInTrash {
                            current: current.version(),
                        });
                    }
                }
                // Something added after it was held went with it.
                let closed: BTreeSet<String> = self
                    .entries
                    .iter()
                    .filter(|e| !self.versions.iter().any(|(rel, _)| rel == *e))
                    .cloned()
                    .collect();
                if entries_below(&fd, &closed, limits.max_entries)?.as_ref() != Some(&self.entries)
                {
                    return Err(WriteError::LeftInTrash { current: None });
                }
            }
        }
        let _ = rustix::fs::fsync(&self.dir);
        Ok(())
    }
}
