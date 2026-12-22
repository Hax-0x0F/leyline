//! A thin adapter that exposes the Leyline core to the macOS shell through
//! `UniFFI` (ADR 0001).
//!
//! The core's own API stays free of `UniFFI` (ADR 0010). This crate copies
//! what the shell shows into plain data types ([`types`]). It writes notes,
//! spaces and resources through the core: in a folder with
//! [`OpenWorkspace::save_note`] and [`objects`], and in a `.leyline` file
//! with [`single_file::OpenFile`]. In a git workspace it commits, pulls,
//! pushes and saves merge resolutions after a person's click ([`git`]),
//! which run the person's chosen git. It never returns a secret;
//! [`logins`] starts vault helpers, which read vaults in their own
//! processes, and keeps local state in the keychain the shell supplies. A workspace is read once,
//! when it is opened, and never changes: a write returns a new one, read
//! again. Every call that does not write reads only memory, so the shell may
//! call it from any thread.
//!
//! Files identify objects in this API: an id can be missing or shared by two
//! files in a broken workspace, but a path is unique.

pub mod bw_folders;
mod convert;
pub mod deleting;
pub mod git;
pub mod git_token;
pub mod links;
pub mod logins;
pub mod merge_plan;
mod notes;
pub mod objects;
pub mod procedures;
pub mod reachability;
pub mod saved;
pub mod single_file;
pub mod ssh;
pub mod telnet;
pub mod types;
mod view;
pub mod web;
pub mod workspaces;

pub use notes::{DraftFolder, NoteDrafts, TrashTarget, open_drafts};

use std::path::Path;
use std::sync::Arc;

use leyline_core::{
    Base, FolderSource, Limits, NoteChange, SaveAction, SavedChange, SecretCheck, Version,
};
use types::{
    CheckReport, EventSummary, NoteWriteError, NoteWriting, OpenError, ProblemTemplate,
    ReadingDocument, ResourceDetails, SavedNote, SearchOutcome, SpaceOverview, WorkspaceInfo,
    WorkspaceLimits, WorkspaceTree, WriteRefusal,
};

uniffi::setup_scaffolding!();

/// The core's default limits for untrusted workspaces.
#[uniffi::export]
#[must_use]
pub fn default_limits() -> WorkspaceLimits {
    WorkspaceLimits::from(&leyline_core::Limits::default())
}

/// How many different words a search query may have; a longer one finds
/// nothing and sets `SearchOutcome::too_many_words`.
#[uniffi::export]
#[must_use]
pub fn max_search_words() -> u32 {
    u32::try_from(leyline_core::MAX_WORDS).unwrap_or(u32::MAX)
}

/// Every text and phrase of check problems, for a shell's test that its
/// catalogue translates each one with the same arguments.
#[uniffi::export]
#[must_use]
pub fn problem_templates() -> Vec<ProblemTemplate> {
    leyline_core::message::all_templates()
        .into_iter()
        .map(|t| ProblemTemplate {
            id: t.id.to_owned(),
            english: t.english.to_owned(),
            args: t.args.iter().map(|a| (*a).to_owned()).collect(),
        })
        .collect()
}

/// Reads the workspace folder at `path` within `limits`, and checks it.
///
/// A workspace with problems still opens: the problems are in
/// [`OpenWorkspace::report`]. Reading reads files, so the shell calls this
/// off its main thread.
///
/// # Errors
///
/// If the folder cannot be opened at all.
#[uniffi::export]
pub fn open_workspace(
    path: String,
    limits: WorkspaceLimits,
) -> Result<Arc<OpenWorkspace>, OpenError> {
    let limits: Limits = (&limits).into();
    let folder = FolderSource::open(Path::new(&path))?;
    let core = leyline_core::Workspace::read(&folder, &limits);
    Ok(Arc::new(OpenWorkspace::with_folder(
        path, core, folder, limits,
    )))
}

/// A workspace read into memory, with the result of its check. It never
/// changes after it is opened: a write returns a new one, read again, and to
/// see other changes on disk, open it again.
#[derive(uniffi::Object)]
pub struct OpenWorkspace {
    view: view::View,
    /// The folder that the workspace was read from, kept open so that a
    /// write goes to that folder even if it is renamed. A workspace read
    /// again after a write shares the same handle, so making it can never
    /// fail. `None` for a workspace read some other way, which cannot be
    /// written.
    folder: Option<Arc<FolderSource>>,
    /// The `.leyline` file that the workspace was read from, which changes
    /// go through ([`single_file`]). `None` for a folder.
    file: Option<Arc<single_file::OpenFile>>,
    limits: Limits,
    /// What the write that returned this workspace changed, until the
    /// shell takes it ([`saved`]).
    change: std::sync::Mutex<Option<leyline_core::SavedChange>>,
}

impl OpenWorkspace {
    /// Wraps a workspace that was already read, for example from a source in
    /// memory in tests. It cannot be written.
    #[must_use]
    pub fn new(path: String, workspace: leyline_core::Workspace) -> Self {
        OpenWorkspace {
            view: view::View::new(path, workspace, false, None),
            folder: None,
            file: None,
            limits: Limits::default(),
            change: std::sync::Mutex::new(None),
        }
    }

    /// Wraps a workspace read from `folder` within `limits`, which notes can
    /// be written to if the core allows it.
    #[must_use]
    pub fn with_folder(
        path: String,
        workspace: leyline_core::Workspace,
        folder: FolderSource,
        limits: Limits,
    ) -> Self {
        Self::with_shared_folder(path, workspace, Arc::new(folder), limits)
    }

    fn with_shared_folder(
        path: String,
        workspace: leyline_core::Workspace,
        folder: Arc<FolderSource>,
        limits: Limits,
    ) -> Self {
        let editable = workspace.writable(&folder).is_ok();
        let merging = (workspace.git_operation(&folder) == Some(leyline_core::GitOperation::Merge))
            .then(|| leyline_core::check_this_computers_side(folder.as_ref(), &limits));
        OpenWorkspace {
            view: view::View::new(path, workspace, editable, merging),
            folder: Some(folder),
            file: None,
            limits,
            change: std::sync::Mutex::new(None),
        }
    }

    fn refusal(&self) -> Option<WriteRefusal> {
        if let Some(file) = &self.file {
            return single_file::file_refusal(file, self.view.workspace());
        }
        let Some(folder) = &self.folder else {
            return Some(WriteRefusal::NotFromFolder);
        };
        self.view
            .workspace()
            .writable(folder)
            .err()
            .map(|reason| convert::refusal(&reason))
    }

    fn writing_folder(&self) -> Result<&Arc<FolderSource>, NoteWriteError> {
        self.folder.as_ref().ok_or(NoteWriteError::NotWritable {
            // A file is changed through `OpenWorkspace::file`.
            refusal: if self.file.is_some() {
                WriteRefusal::Archive
            } else {
                WriteRefusal::NotFromFolder
            },
        })
    }

    /// The same workspace, read again from its folder after a write. It
    /// shares the folder's handle, so it cannot fail after the write did
    /// not.
    fn reread(
        &self,
        folder: &Arc<FolderSource>,
        workspace: leyline_core::Workspace,
    ) -> Arc<OpenWorkspace> {
        Arc::new(OpenWorkspace::with_shared_folder(
            self.view.path().to_owned(),
            workspace,
            Arc::clone(folder),
            self.limits.clone(),
        ))
    }
}

// UniFFI passes owned values across the boundary, so arguments are owned.
#[allow(clippy::needless_pass_by_value)]
#[uniffi::export]
impl OpenWorkspace {
    /// The folder, and the id and name from `leyline.yml`.
    #[must_use]
    pub fn info(&self) -> WorkspaceInfo {
        self.view.info()
    }

    /// Every problem that the check found, sorted by file and line.
    #[must_use]
    pub fn report(&self) -> CheckReport {
        self.view.report()
    }

    /// The spaces, locations and resources, with the problems in each file.
    #[must_use]
    pub fn tree(&self) -> WorkspaceTree {
        self.view.tree()
    }

    /// The overview of the space in `spaces/<space>/`, narrowed to the
    /// location in `location_file` if one is given, with at most
    /// `event_limit` events. `None` if there is no such space, or no such
    /// location file in it. A location is named by its file, because two
    /// location files can have the same id, or none.
    #[must_use]
    pub fn overview(
        &self,
        space: String,
        location_file: Option<String>,
        event_limit: u32,
    ) -> Option<SpaceOverview> {
        self.view
            .overview(&space, location_file.as_deref(), event_limit as usize)
    }

    /// Whether `path` is a note or procedure of this workspace. Cheaper than
    /// [`OpenWorkspace::document`], which copies the text.
    #[must_use]
    pub fn has_document(&self, path: String) -> bool {
        self.view.has_document(&path)
    }

    /// The details of the resource in `file`, with inherited values. `None`
    /// if `file` is not a resource file of this workspace.
    #[must_use]
    pub fn resource(&self, file: String) -> Option<ResourceDetails> {
        self.view.resource(&file)
    }

    /// The file of the resource with this id, if exactly one file has it.
    #[must_use]
    pub fn resource_file(&self, id: String) -> Option<String> {
        self.view.resource_file(&id)
    }

    /// The note or procedure in `path`, with its Markdown text. `None` if
    /// `path` is neither.
    #[must_use]
    pub fn document(&self, path: String) -> Option<ReadingDocument> {
        self.view.document(&path)
    }

    /// The newest events of the whole workspace, at most `limit`.
    #[must_use]
    pub fn recent_events(&self, limit: u32) -> Vec<EventSummary> {
        self.view.recent_events(limit as usize)
    }

    /// Finds `query` as the core does, with at most `limit` matches, and says
    /// what opens for each match.
    #[must_use]
    pub fn search(&self, query: String, limit: u32) -> SearchOutcome {
        self.view.search(&query, limit as usize)
    }

    /// Whether notes can be written, and whether the folder is a git working
    /// tree.
    #[must_use]
    pub fn note_writing(&self) -> NoteWriting {
        NoteWriting {
            refusal: self.refusal(),
            git_working_tree: self.view.workspace().is_git_working_tree(),
            git_repository_above: self.view.workspace().git_repository()
                == Some(leyline_core::GitRepository::Above),
            git_operation: self.folder.as_ref().and_then(|folder| {
                self.view
                    .workspace()
                    .git_operation(folder)
                    .map(convert::git_operation)
            }),
        }
    }

    /// Saves the note in `path` with `text`. `base_version` is the `version`
    /// of the document that the text was based on, or `None` for a new note.
    /// The core first looks for secrets, unless `accept_suspected_secrets`
    /// is true, which the shell passes only after the person chose to save
    /// anyway. Writing reads and writes files, so the shell calls this off
    /// its main thread, one write at a time.
    ///
    /// # Errors
    ///
    /// See [`NoteWriteError`]. The file on disk is then as it was.
    pub fn save_note(
        &self,
        path: String,
        text: String,
        base_version: Option<String>,
        accept_suspected_secrets: bool,
    ) -> Result<SavedNote, NoteWriteError> {
        let folder = self.writing_folder()?;
        let base = match base_version {
            None => Base::New,
            Some(text) => Base::Read(Version::parse(&text).ok_or(NoteWriteError::BadVersion)?),
        };
        let change = NoteChange {
            path: &path,
            text: &text,
            base,
            secrets: if accept_suspected_secrets {
                SecretCheck::Accepted
            } else {
                SecretCheck::Look
            },
        };
        let saved = self
            .view
            .workspace()
            .save_note(folder, &change, &self.limits)?;
        let action = if base == Base::New {
            SaveAction::Add
        } else {
            SaveAction::Change
        };
        let read = self.reread(folder, saved.workspace);
        let change = SavedChange::new(
            action,
            None,
            vec![read.name_of(&saved.path)],
            [saved.path.clone()],
        );
        read.keep_change(change);
        Ok(SavedNote {
            version: saved.version.to_string(),
            workspace: read,
            path: saved.path,
        })
    }

    /// A free path for a new note called `title` in the notes folder
    /// `folder` (`spaces/<space>/notes` or below), or `None` if `folder` is
    /// not one.
    #[must_use]
    pub fn suggest_note_path(&self, folder: String, title: String) -> Option<String> {
        self.view
            .workspace()
            .suggest_note_path(&folder, &title, &self.limits)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// A workspace read again after a save shares the folder's handle, so
    /// making it cannot fail (for example when no file descriptors are
    /// left) after the note was written.
    #[test]
    fn a_saved_workspace_shares_the_folder() {
        let dir = tempfile::tempdir().expect("temp dir");
        // The Trash is next to the workspace, never inside it: a file moved
        // within the workspace folder is not in the Trash.
        let workspace = dir.path().join("workspace");
        let root = workspace.as_path();
        std::fs::create_dir(root).expect("mkdir");
        std::fs::write(
            root.join("leyline.yml"),
            "schema: leyline/v0\nkind: workspace\nid: eeeeeeee-0000-4000-8000-000000000001\nname: W\n",
        )
        .expect("write");
        std::fs::create_dir_all(root.join("spaces/lab/notes")).expect("mkdir");
        std::fs::write(
            root.join("spaces/lab/space.yml"),
            "schema: leyline/v0\nkind: space\nid: eeeeeeee-0000-4000-8000-000000000002\nname: Lab\n",
        )
        .expect("write");
        let open = open_workspace(root.display().to_string(), default_limits()).expect("open");
        let saved = open
            .save_note(
                "spaces/lab/notes/a.md".to_owned(),
                "# A\n".to_owned(),
                None,
                false,
            )
            .expect("save");
        let (Some(before), Some(after)) = (&open.folder, &saved.workspace.folder) else {
            panic!("both workspaces keep the folder");
        };
        assert!(Arc::ptr_eq(before, after));
        let target = saved
            .workspace
            .check_for_trash("spaces/lab/notes/a.md".to_owned(), saved.version.clone())
            .expect("check");
        let trash = dir.path().join("Trash");
        std::fs::create_dir(&trash).expect("trash");
        std::fs::rename(target.location(), trash.join("a.md")).expect("move");
        let again = saved.workspace.after_trash(target).expect("trashed");
        assert!(
            again
                .folder
                .as_ref()
                .is_some_and(|f| Arc::ptr_eq(f, before))
        );
    }
}
