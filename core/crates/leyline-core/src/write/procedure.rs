//! Writing procedures (ADR 0023, issue #98).
//!
//! A procedure is Markdown with YAML front matter. A person changes its
//! front matter in a form ([`ProcedureForm`]) and its Markdown text in the
//! note editor. The two are saved apart or together, on the same path as a
//! note: a private temporary file, a flush and a replace in one step, after
//! a check of the version that the change was based on. The front matter
//! changes as a minimal edit of its text ([`crate::yaml_edit`]), so fields
//! that the form does not show stay as they are; the text after it is
//! replaced as a whole, as a note's is. A new procedure starts with the
//! sections that the check expects ([`new_procedure_text`]).

use serde_json::{Map, Value};

use super::object::{keep_unchanged, new_uuid, set_list, set_value, start, suspected_fields};
use super::{
    Base, Conflict, ConflictKind, Folders, NewText, NotAnObject, SecretCheck, Step, Version,
    WriteError, WritePlace, git_check, good_new_name, write_in,
};
use crate::git::conflict_markers;
use crate::layout::{Action, DirRole, Expected, Place, decide};
use crate::limits::Limits;
use crate::markdown;
use crate::model::{Effect, Id, Kind, Object, Procedure};
use crate::reader::{collision_key, join};
use crate::secrets::suspected_secrets;
use crate::source::{FolderSource, Source, check_part};
use crate::workspace::Workspace;
use crate::yaml_edit::{self, NotEditable};

/// The headings of a new procedure's sections, in English, because the
/// check reads the start of each level-2 heading
/// ([data model](../../../../docs/data-model.md#rules)).
pub const PROCEDURE_SECTIONS: [&str; 5] = [
    "When to use",
    "Steps",
    "Expected result",
    "Verification",
    "Rollback",
];

/// The text of a new procedure after its front matter: an empty line, the
/// title as a level-1 heading, as in the examples, then the five sections,
/// each a level-2 heading. It passes the check of a procedure's sections
/// from the start. Line breaks in the title become spaces.
#[must_use]
pub fn new_procedure_text(title: &str) -> String {
    let title = title.split_whitespace().collect::<Vec<_>>().join(" ");
    let mut text = format!("\n# {title}\n");
    for heading in PROCEDURE_SECTIONS {
        text.push_str("\n## ");
        text.push_str(heading);
        text.push('\n');
    }
    text
}

/// The fields of a procedure's front matter that a form shows. Every other
/// field stays as it is: `extends`, `checked`, `sources`, `tags`, and
/// `applies_to.versions` and `applies_to.tags`.
#[derive(Clone, Debug, PartialEq)]
pub struct ProcedureForm {
    /// The title, which must not be empty.
    pub title: String,
    /// What it says it does. It never grants access.
    pub effect: Effect,
    /// Who looks after it, which must not be empty.
    pub owner: String,
    /// `applies_to.platforms`; an empty list leaves it out.
    pub platforms: Vec<String>,
    /// `applies_to.resources`; an empty list leaves it out. A procedure in
    /// a space may name only resources of its own space.
    pub resources: Vec<Id>,
}

impl ProcedureForm {
    /// The form of a procedure that was read.
    #[must_use]
    pub fn of(procedure: &Procedure) -> ProcedureForm {
        let applies = procedure.applies_to.as_ref();
        ProcedureForm {
            title: procedure.title.clone(),
            effect: procedure.effect,
            owner: procedure.owner.clone(),
            platforms: applies.map_or_else(Vec::new, |a| a.platforms.clone()),
            resources: applies.map_or_else(Vec::new, |a| a.resources.clone()),
        }
    }
}

/// A procedure to save: its front matter, its text after the front matter,
/// or both.
#[derive(Clone, Copy, Debug)]
pub struct ProcedureChange<'a> {
    /// `spaces/<space>/procedures/<name>.md`, or `procedures/<name>.md` for
    /// a shared procedure.
    pub path: &'a str,
    /// The new fields of the front matter, or `None` to keep it as it is.
    /// A new procedure needs them.
    pub form: Option<&'a ProcedureForm>,
    /// The new text after the front matter, from the line after its closing
    /// `---`, or `None` to keep it. A new procedure without it gets
    /// [`new_procedure_text`] of its title.
    pub text: Option<&'a str>,
    /// [`Base::New`] for a new procedure, or the version it was read at.
    pub base: Base,
    /// Whether to look for secrets first: in every text field of the front
    /// matter when `form` is given, then in `text`.
    pub secrets: SecretCheck,
}

/// A procedure that was saved, and the workspace read again.
#[derive(Debug)]
pub struct SavedProcedure {
    /// The file, exactly as it is named on disk.
    pub path: String,
    /// The version that was written. The next save names it.
    pub version: Version,
    /// The procedure's id: new for a new procedure.
    pub id: Id,
    /// The workspace, read again from its folder after the write.
    pub workspace: Workspace,
}

/// A checked place for a procedure file.
pub(crate) struct ProcedurePlace<'a> {
    pub(crate) place: WritePlace<'a>,
    /// The space folder, or `None` for a shared procedure.
    pub(crate) space: Option<&'a str>,
}

/// A procedure change that passed every check that does not need the file
/// on disk.
pub(crate) struct PreparedProcedure<'a> {
    pub(crate) target: ProcedurePlace<'a>,
    pub(crate) id: Id,
    /// The new front matter, if the form changes it.
    value: Option<Value>,
    /// The new text after the front matter, if it changes.
    text: Option<&'a str>,
    /// A new file's whole text, already checked; `None` for a change of an
    /// existing file, which [`PreparedProcedure::edit`] makes.
    pub(crate) new_text: Option<String>,
}

impl PreparedProcedure<'_> {
    /// The new text of the file whose text is `current`, as
    /// [`super::editable_text`] gives it: the front matter changed by a
    /// minimal edit, the text after it replaced, checked as reading does.
    pub(crate) fn edit(
        &self,
        workspace: &Workspace,
        path: &str,
        current: &str,
        limits: &Limits,
    ) -> Result<String, WriteError> {
        let split = markdown::front_matter(current)
            .ok_or(WriteError::NotEditable(NotEditable::NotChecked))?;
        // Both parts are slices of `current`, so their places are known.
        let front_start = split.front.as_ptr() as usize - current.as_ptr() as usize;
        let front_end = front_start + split.front.len();
        let body_start = split.body.as_ptr() as usize - current.as_ptr() as usize;
        let front = match &self.value {
            Some(value) => {
                yaml_edit::edit(split.front, value, limits).map_err(WriteError::NotEditable)?
            }
            None => split.front.to_owned(),
        };
        let body = self.text.unwrap_or(split.body);
        let text = format!(
            "{}{front}{}{body}",
            &current[..front_start],
            &current[front_end..body_start]
        );
        workspace.check_text(
            path,
            self.target.space,
            Kind::Procedure,
            &text,
            None,
            limits,
        )?;
        Ok(text)
    }
}

/// The fields of the front matter that the form holds.
const FORM_KEYS: &[&str] = &["title", "effect", "owner", "applies_to"];

/// Whether the form shows the field of a procedure at `pointer`.
pub(super) fn in_form(pointer: &str) -> bool {
    let mut parts = pointer.split('/').skip(1);
    match parts.next().unwrap_or_default() {
        "title" | "effect" | "owner" => true,
        "applies_to" => matches!(parts.next(), Some("platforms" | "resources")),
        _ => false,
    }
}

impl Workspace {
    /// Saves a procedure, as described in the module documentation, and
    /// reads the workspace again.
    ///
    /// # Errors
    ///
    /// See [`WriteError`]. After an error, the file on disk is as it was.
    pub fn save_procedure(
        &self,
        folder: &FolderSource,
        change: &ProcedureChange<'_>,
        limits: &Limits,
    ) -> Result<SavedProcedure, WriteError> {
        let (version, id) = self.save_procedure_with(folder, change, limits, &mut |_| {})?;
        Ok(SavedProcedure {
            path: change.path.to_owned(),
            version,
            id,
            workspace: Workspace::read(folder, limits),
        })
    }

    /// A path for a new procedure called `title`: in
    /// `spaces/<space>/procedures`, or in the top-level `procedures` for a
    /// shared one (`space` is `None`), with a name made from the title by
    /// the rules of [`Workspace::suggest_note_path`]. `None` if there is no
    /// such space, or no name fits the limits.
    #[must_use]
    pub fn suggest_procedure_path(
        &self,
        space: Option<&str>,
        title: &str,
        limits: &Limits,
    ) -> Option<String> {
        let folder = match space {
            Some(space) => format!("spaces/{space}/procedures"),
            None => "procedures".to_owned(),
        };
        let taken: Vec<String> = self
            .documents()
            .iter()
            .filter_map(|d| {
                let (dir, file) = d.path.rsplit_once('/')?;
                (dir == folder).then(|| collision_key(file))
            })
            .collect();
        let room = limits
            .max_path_length
            .saturating_sub(folder.len() + 1)
            .min(255);
        let stem = super::clean_name_of(title, "Procedure", ".md");
        let file = super::free_name(&stem, ".md", &taken, room)?;
        let path = join(&folder, &file);
        self.procedure_path(&path, limits, true)
            .is_ok()
            .then_some(path)
    }

    /// Renames or moves the procedure at `from`, still the version `base`,
    /// to the new path `to`: another name, another space, or the shared
    /// procedures. It keeps its id, so `extends` and links by id still find
    /// it. The procedure must pass the checks at its new place: one that
    /// names resources of its old space cannot move to another space. Then
    /// the workspace is read again. Links in notes that name its old path
    /// are out of date, and are fixed as other such links are.
    ///
    /// # Errors
    ///
    /// As for a save at `to` and a delete at `from`, and `Invalid` with the
    /// errors at the new place. After an error, the procedure is where it
    /// was, except in the race that a note's move has too.
    pub fn move_procedure(
        &self,
        folder: &FolderSource,
        from: &str,
        to: &str,
        base: Version,
        limits: &Limits,
    ) -> Result<Workspace, WriteError> {
        self.writable(folder).map_err(WriteError::NotWritable)?;
        let in_git = git_check(folder)?;
        let source = self
            .procedure_path(from, limits, false)
            .map_err(WriteError::NotAnObject)?;
        let target = self
            .procedure_path(to, limits, true)
            .map_err(WriteError::NotAnObject)?;
        self.editable(from, base)?;
        let bytes = folder
            .read(from, limits.max_file_size)
            .map_err(|_| WriteError::Conflict(Conflict::new(ConflictKind::Removed, None)))?;
        if Version::of(&bytes) != base {
            return Err(WriteError::Conflict(Conflict::new(
                ConflictKind::Changed,
                Some(Version::of(&bytes)),
            )));
        }
        let text = std::str::from_utf8(&bytes).map_err(|_| WriteError::NotText)?;
        self.check_text(to, target.space, Kind::Procedure, text, Some(from), limits)?;
        super::moving::move_file(folder, &source.place, &target.place, base, limits, in_git)?;
        Ok(Workspace::read(folder, limits))
    }

    /// Checks `path` against the layout, exactly as reading decides what a
    /// file is: `procedures/<name>.md` or
    /// `spaces/<space>/procedures/<name>.md`. A new file's name follows the
    /// rules for a new note's name.
    pub(crate) fn procedure_path<'a>(
        &self,
        path: &'a str,
        limits: &Limits,
        new: bool,
    ) -> Result<ProcedurePlace<'a>, NotAnObject> {
        if path.is_empty() || path.len() > limits.max_path_length {
            return Err(NotAnObject::BadPath);
        }
        let parts: Vec<&str> = path.split('/').collect();
        if parts.iter().any(|p| p.is_empty() || check_part(p).is_err()) {
            return Err(NotAnObject::BadPath);
        }
        let (name, folders) = parts.split_last().ok_or(NotAnObject::BadPath)?;
        let mut role = DirRole::Root;
        for part in folders {
            match decide(&role, part, true, limits) {
                Action::Descend(next) => role = next,
                _ => return Err(NotAnObject::OutsideLayout),
            }
        }
        let Action::Read(Place {
            expected: Expected::Object(Kind::Procedure),
            ..
        }) = decide(&role, name, false, limits)
        else {
            return Err(NotAnObject::OutsideLayout);
        };
        let space = (folders.len() == 3).then(|| folders[1]);
        if let Some(space) = space
            && !self.spaces().any(|s| s == space)
        {
            return Err(NotAnObject::NoSuchSpace);
        }
        if new && !good_new_name(name) {
            return Err(NotAnObject::BadName);
        }
        Ok(ProcedurePlace {
            place: WritePlace {
                folders: folders.to_vec(),
                // A space must be there; its `procedures` folder, or the
                // top-level one, is made for a new file.
                fixed: if space.is_some() { 2 } else { 0 },
                fresh: None,
                name,
            },
            space,
        })
    }

    pub(crate) fn save_procedure_with(
        &self,
        folder: &FolderSource,
        change: &ProcedureChange<'_>,
        limits: &Limits,
        hook: &mut dyn FnMut(Step),
    ) -> Result<(Version, Id), WriteError> {
        self.writable(folder).map_err(WriteError::NotWritable)?;
        let in_git = git_check(folder)?;
        let new = change.base == Base::New;
        let prepared = self.prepare_procedure(change, limits)?;
        if in_git && let Some(line) = change.text.and_then(conflict_markers) {
            return Err(WriteError::ConflictMarkers {
                line,
                on_disk: false,
            });
        }
        let mut dir = Folders::open(folder, &prepared.target.place, new)?;
        let mut edit = |current: &str| prepared.edit(self, change.path, current, limits);
        let mut text = if let Some(text) = &prepared.new_text {
            NewText::Text(text)
        } else {
            NewText::Edit(&mut edit)
        };
        let result = write_in(
            &dir,
            prepared.target.place.name,
            change.base,
            &mut text,
            limits,
            in_git,
            hook,
        );
        match result {
            Ok(_) => dir.sync_created(),
            Err(_) => dir.remove_created(),
        }
        Ok((result?, prepared.id))
    }

    /// Everything a save of a procedure checks before it looks at the file
    /// on disk: the path, the version, the new front matter, secrets, and a
    /// new file's whole text. Shared by folders and `.leyline` files.
    pub(crate) fn prepare_procedure<'a>(
        &self,
        change: &ProcedureChange<'a>,
        limits: &Limits,
    ) -> Result<PreparedProcedure<'a>, WriteError> {
        let new = change.base == Base::New;
        let target = self
            .procedure_path(change.path, limits, new)
            .map_err(WriteError::NotAnObject)?;
        if new && change.form.is_none() {
            // A new procedure needs its front matter.
            return Err(WriteError::NotAnObject(NotAnObject::WrongKind));
        }
        // As for a note: the size first, which bounds the look for secrets.
        if change
            .text
            .is_some_and(|t| t.len() as u64 > limits.max_file_size)
        {
            return Err(WriteError::TooLarge {
                limit: limits.max_file_size,
            });
        }
        let (raw, read) = match change.base {
            Base::New => (None, None),
            Base::Read(base) => {
                let (raw, read) = self.editable(change.path, base)?;
                let Object::Procedure(read) = read else {
                    return Err(WriteError::NotAnObject(NotAnObject::WrongKind));
                };
                (Some(raw), Some(read))
            }
        };
        let id = match raw.and_then(|r| r.get("id")).and_then(Value::as_str) {
            Some(id) => Id(id.to_owned()),
            None => Id(new_uuid()?),
        };
        let value = change
            .form
            .map(|form| procedure_value(raw, read, form, &id));
        if change.secrets == SecretCheck::Look {
            if let Some(value) = &value {
                let found = suspected_fields(value, Kind::Procedure);
                if !found.is_empty() {
                    return Err(WriteError::SuspectedSecretFields(found));
                }
            }
            if let Some(text) = change.text {
                let found = suspected_secrets(text);
                if !found.is_empty() {
                    return Err(WriteError::SuspectedSecrets(found));
                }
            }
        }
        let new_text = match (&value, new) {
            (Some(value), true) => {
                let body = change.text.map_or_else(
                    || new_procedure_text(change.form.map_or("", |f| f.title.as_str())),
                    str::to_owned,
                );
                let text = format!("---\n{}---\n{body}", yaml_edit::render_new(value));
                // Checked before any folder is made.
                self.check_text(
                    change.path,
                    target.space,
                    Kind::Procedure,
                    &text,
                    None,
                    limits,
                )?;
                Some(text)
            }
            _ => None,
        };
        Ok(PreparedProcedure {
            target,
            id,
            value,
            text: change.text,
            new_text,
        })
    }
}

fn effect(effect: Effect) -> &'static str {
    match effect {
        Effect::Read => "read",
        Effect::Change => "change",
        Effect::Destructive => "destructive",
    }
}

/// The new front matter. A field that the form did not change keeps the
/// value it was read with, so a save does not touch it.
fn procedure_value(
    raw: Option<&Value>,
    read: Option<&Procedure>,
    form: &ProcedureForm,
    id: &Id,
) -> Value {
    let mut value = form_value(raw, form, id);
    if let (Some(Value::Object(raw)), Some(read), Value::Object(new)) = (raw, read, &mut value)
        && let Value::Object(before) = form_value(
            Some(&Value::Object(raw.clone())),
            &ProcedureForm::of(read),
            id,
        )
    {
        keep_unchanged(new, raw, &before, FORM_KEYS);
    }
    value
}

fn form_value(raw: Option<&Value>, form: &ProcedureForm, id: &Id) -> Value {
    let mut map = start(raw, Kind::Procedure, id);
    map.insert("title".to_owned(), Value::from(form.title.as_str()));
    map.insert("effect".to_owned(), Value::from(effect(form.effect)));
    map.insert("owner".to_owned(), Value::from(form.owner.as_str()));
    // `versions` and `tags` of `applies_to` stay as they are.
    let mut applies: Map<String, Value> = map
        .get("applies_to")
        .and_then(Value::as_object)
        .cloned()
        .unwrap_or_default();
    set_list(&mut applies, "platforms", &form.platforms);
    let resources: Vec<String> = form.resources.iter().map(|r| r.0.clone()).collect();
    set_list(&mut applies, "resources", &resources);
    set_value(
        &mut map,
        "applies_to",
        (!applies.is_empty()).then_some(Value::Object(applies)),
    );
    Value::Object(map)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_new_procedure_has_the_five_sections_as_level_2_headings() {
        let text = new_procedure_text("Restart\nthe  router");
        assert!(text.starts_with("\n# Restart the router\n\n## When to use\n"));
        assert_eq!(
            markdown::headings(&text),
            PROCEDURE_SECTIONS.map(str::to_owned).to_vec()
        );
    }

    #[test]
    fn a_field_of_the_form_is_found_by_its_pointer() {
        assert!(in_form("/title"));
        assert!(in_form("/applies_to/resources/0"));
        assert!(!in_form("/applies_to/tags/0"));
        assert!(!in_form("/checked/environment"));
    }
}
