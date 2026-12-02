//! A thin, read-only adapter that exposes the Leyline core to the macOS shell
//! through `UniFFI` (ADR 0001).
//!
//! The core's own API stays free of `UniFFI` (ADR 0010). This crate copies
//! what the shell shows into plain data types ([`types`]) and never writes,
//! connects, starts a program or reads a secret. A workspace is read
//! once, when it is opened, and every call after that reads only memory, so
//! the shell may call it from any thread.
//!
//! Files identify objects in this API: an id can be missing or shared by two
//! files in a broken workspace, but a path is unique.

mod convert;
pub mod types;
mod view;

use std::path::Path;
use std::sync::Arc;

use types::{
    CheckReport, EventSummary, OpenError, ReadingDocument, ResourceDetails, SearchOutcome,
    SpaceOverview, WorkspaceInfo, WorkspaceLimits, WorkspaceTree,
};

uniffi::setup_scaffolding!();

/// The core's default limits for untrusted workspaces.
#[uniffi::export]
#[must_use]
pub fn default_limits() -> WorkspaceLimits {
    WorkspaceLimits::from(&leyline_core::Limits::default())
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
    let core = leyline_core::Workspace::open(Path::new(&path), &(&limits).into())?;
    Ok(Arc::new(OpenWorkspace::new(path, core)))
}

/// A workspace read into memory, with the result of its check. It never
/// changes after it is opened; to see changes on disk, open it again.
#[derive(uniffi::Object)]
pub struct OpenWorkspace {
    view: view::View,
}

impl OpenWorkspace {
    /// Wraps a workspace that was already read, for example from a source in
    /// memory in tests.
    #[must_use]
    pub fn new(path: String, workspace: leyline_core::Workspace) -> Self {
        OpenWorkspace {
            view: view::View::new(path, workspace),
        }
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
}
