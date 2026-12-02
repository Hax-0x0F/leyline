//! The Leyline core: reads a workspace and checks it.
//!
//! This crate has no UI code and starts no programs. It reads files through
//! a [`Source`], which a platform can replace, and it never writes. A
//! workspace is a folder ([`FolderSource`]) or a `.leyline` file
//! ([`ArchiveSource`]), which is read in memory and never extracted.
//!
//! ```no_run
//! use std::path::Path;
//! use leyline_core::{Limits, Workspace};
//!
//! let workspace = Workspace::open(Path::new("my-workspace"), &Limits::default())?;
//! let report = workspace.check();
//! for problem in &report.problems {
//!     println!("{}: {} {}", problem.code, problem.message, problem.hint);
//! }
//! let found = workspace.search("router", 100);
//! # Ok::<(), std::io::Error>(())
//! ```

mod archive;
mod check;
mod diagnostic;
mod layout;
mod limits;
mod markdown;
pub mod model;
mod query;
mod reader;
mod resolve;
mod schema;
mod search;
mod source;
mod validate;
mod workspace;
mod yaml;

pub use archive::{ArchiveError, ArchiveSource};
pub use diagnostic::{Code, Diagnostic, Position, Related, Severity, readable_path};
pub use layout::Expected;
pub use limits::Limits;
pub use query::{EventFile, ProblemCounts, ProblemsByFile};
pub use resolve::{
    Candidate, Level, LookupError, Place, Reference, Resolved, ResolvedAccess, ResolvedResource,
    SpaceInfo, Unresolved,
};
pub use schema::SCHEMA_V0;
pub use search::{MAX_WORDS, Match, SearchResults};
pub use source::{Entry, EntryKind, FolderSource, ReadError, Source, SourceKind};
pub use validate::SchemaVersion;
pub use workspace::{Body, Content, Document, ObjectFile, ReadOnly, Report, Workspace, check_file};
