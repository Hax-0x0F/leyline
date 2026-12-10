//! The workspace layout from the data model.
//!
//! ```text
//! leyline.yml
//! procedures/*.md
//! spaces/<space>/space.yml
//! spaces/<space>/{locations,networks,routes,resources,events}/*.yml
//! spaces/<space>/procedures/*.md
//! spaces/<space>/notes/**/*.md
//! ```

use crate::limits::Limits;
use crate::model::Kind;

/// What a file is expected to hold, from where it is.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Expected {
    /// One object of this kind.
    Object(Kind),
    /// A plain Markdown note.
    Note,
}

/// Where a file is in the layout.
#[derive(Clone, Debug, PartialEq, Eq)]
pub(crate) struct Place {
    /// The space folder name, or `None` at the top level.
    pub space: Option<String>,
    pub expected: Expected,
}

/// What a folder is in the layout.
#[derive(Clone, Debug, PartialEq, Eq)]
pub(crate) enum DirRole {
    Root,
    SharedProcedures,
    Spaces,
    Space(String),
    Objects { space: String, kind: Kind },
    Notes { space: String, depth: usize },
}

impl DirRole {
    /// The file that this folder must have.
    pub(crate) fn required_file(&self) -> Option<&'static str> {
        match self {
            DirRole::Root => Some("leyline.yml"),
            DirRole::Space(_) => Some("space.yml"),
            _ => None,
        }
    }
}

/// What to do with one folder entry.
#[derive(Clone, Debug, PartialEq, Eq)]
pub(crate) enum Action {
    Read(Place),
    Descend(DirRole),
    Ignore,
    TooDeep,
    Unknown(UnknownHint),
    /// A sync tool's conflict copy of a note: reported, never read.
    ConflictCopy(crate::conflict_copy::CopyOf),
}

/// How to fix a file or folder that is not part of the layout.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum UnknownHint {
    Unknown,
    YamlExtension,
    MarkdownOnly,
    NotesMarkdown,
    /// In a `.leyline` file, even a file that a folder may hold silently.
    ArchiveLayoutOnly,
}

impl UnknownHint {
    pub(crate) fn text(self) -> crate::message::Text {
        use crate::message::text;
        match self {
            UnknownHint::Unknown => text::unknown_fix(),
            UnknownHint::YamlExtension => text::yaml_extension_fix(),
            UnknownHint::MarkdownOnly => text::markdown_only_fix(),
            UnknownHint::NotesMarkdown => text::notes_markdown_fix(),
            UnknownHint::ArchiveLayoutOnly => text::archive_layout_only_fix(),
        }
    }
}

/// The folder in a space for each kind of object.
pub(crate) fn kind_folder(kind: Kind) -> &'static str {
    match kind {
        Kind::Workspace => "leyline.yml",
        Kind::Space => "space.yml",
        Kind::Location => "locations/",
        Kind::Network => "networks/",
        Kind::Route => "routes/",
        Kind::Resource => "resources/",
        Kind::Procedure => "procedures/",
        Kind::Event => "events/",
    }
}

fn object(space: Option<&str>, kind: Kind) -> Action {
    Action::Read(Place {
        space: space.map(str::to_owned),
        expected: Expected::Object(kind),
    })
}

fn has_extension(name: &str, extension: &str) -> bool {
    name.len() > extension.len() && name.ends_with(extension)
}

/// Whether `path` (relative, `/` between parts) is a file that the
/// workspace layout reads, decided as reading decides with the default
/// limits. A file that is gone counts by its path.
#[cfg(feature = "git")]
pub(crate) fn is_workspace_file(path: &str) -> bool {
    let limits = Limits::default();
    let parts: Vec<&str> = path.split('/').collect();
    let Some((name, folders)) = parts.split_last() else {
        return false;
    };
    let mut role = DirRole::Root;
    for part in folders {
        match decide(&role, part, true, &limits) {
            Action::Descend(next) => role = next,
            _ => return false,
        }
    }
    matches!(decide(&role, name, false, &limits), Action::Read(_))
}

/// Decides what to do with an entry named `name` in a folder with `role`.
pub(crate) fn decide(role: &DirRole, name: &str, is_folder: bool, limits: &Limits) -> Action {
    if name == ".DS_Store" || (matches!(role, DirRole::Root) && name == ".git") {
        return Action::Ignore;
    }
    match (role, is_folder) {
        (DirRole::Root, false) if name == "leyline.yml" => object(None, Kind::Workspace),
        (DirRole::Root, false) if name == "leyline.yaml" => {
            Action::Unknown(UnknownHint::YamlExtension)
        }
        (DirRole::Root, true) if name == "procedures" => Action::Descend(DirRole::SharedProcedures),
        (DirRole::Root, true) if name == "spaces" => Action::Descend(DirRole::Spaces),
        (DirRole::SharedProcedures, false) if has_extension(name, ".md") => {
            object(None, Kind::Procedure)
        }
        (DirRole::SharedProcedures, _) => Action::Unknown(UnknownHint::MarkdownOnly),
        (DirRole::Spaces, true) => Action::Descend(DirRole::Space(name.to_owned())),
        (DirRole::Space(space), false) if name == "space.yml" => object(Some(space), Kind::Space),
        (DirRole::Space(_), false) if name == "space.yaml" => {
            Action::Unknown(UnknownHint::YamlExtension)
        }
        (DirRole::Space(space), true) => {
            let kind = match name {
                "locations" => Kind::Location,
                "networks" => Kind::Network,
                "routes" => Kind::Route,
                "resources" => Kind::Resource,
                "events" => Kind::Event,
                "procedures" => Kind::Procedure,
                "notes" => {
                    return Action::Descend(DirRole::Notes {
                        space: space.clone(),
                        depth: 1,
                    });
                }
                _ => return Action::Unknown(UnknownHint::Unknown),
            };
            Action::Descend(DirRole::Objects {
                space: space.clone(),
                kind,
            })
        }
        (DirRole::Objects { space, kind }, false) => {
            let extension = if *kind == Kind::Procedure {
                ".md"
            } else {
                ".yml"
            };
            if has_extension(name, extension) {
                object(Some(space), *kind)
            } else if extension == ".yml" && has_extension(name, ".yaml") {
                Action::Unknown(UnknownHint::YamlExtension)
            } else if extension == ".md" {
                Action::Unknown(UnknownHint::MarkdownOnly)
            } else {
                Action::Unknown(UnknownHint::Unknown)
            }
        }
        (DirRole::Notes { space, depth }, true) => {
            if *depth >= limits.max_note_depth {
                Action::TooDeep
            } else {
                Action::Descend(DirRole::Notes {
                    space: space.clone(),
                    depth: depth + 1,
                })
            }
        }
        (DirRole::Notes { space, .. }, false) if has_extension(name, ".md") => {
            if let Some(copy) = crate::conflict_copy::conflict_copy(name) {
                return Action::ConflictCopy(copy);
            }
            Action::Read(Place {
                space: Some(space.clone()),
                expected: Expected::Note,
            })
        }
        (DirRole::Notes { .. }, false) => Action::Unknown(UnknownHint::NotesMarkdown),
        _ => Action::Unknown(UnknownHint::Unknown),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn layout() {
        let limits = Limits::default();
        let space = DirRole::Space("lab".to_owned());
        assert_eq!(
            decide(&DirRole::Root, "leyline.yml", false, &limits),
            object(None, Kind::Workspace)
        );
        assert_eq!(
            decide(&DirRole::Root, ".git", true, &limits),
            Action::Ignore
        );
        assert!(matches!(
            decide(&DirRole::Root, "README.md", false, &limits),
            Action::Unknown(_)
        ));
        assert!(matches!(
            decide(&space, "resources", true, &limits),
            Action::Descend(_)
        ));
        assert!(matches!(
            decide(&space, "resources", false, &limits),
            Action::Unknown(_)
        ));
        let resources = DirRole::Objects {
            space: "lab".to_owned(),
            kind: Kind::Resource,
        };
        assert_eq!(
            decide(&resources, "a.yml", false, &limits),
            object(Some("lab"), Kind::Resource)
        );
        assert_eq!(
            decide(&resources, ".yml", false, &limits),
            Action::Unknown(UnknownHint::Unknown)
        );
        assert_eq!(
            decide(&resources, "a.yaml", false, &limits),
            Action::Unknown(UnknownHint::YamlExtension)
        );
        let deep = DirRole::Notes {
            space: "lab".to_owned(),
            depth: limits.max_note_depth,
        };
        assert_eq!(decide(&deep, "more", true, &limits), Action::TooDeep);
    }
}
