//! Merging a conflict by object and field (ADR 0033, section 10).
//!
//! When a pull stops on a conflict, git leaves the base, this computer's
//! and the remote's version of each file in the index. For Leyline's own
//! files the core compares the three with the comparison of ADR 0015
//! ([`crate::single_file`]'s `compare_sources`): objects by id and by
//! top-level field, notes and procedure bodies by section. Changes that do
//! not touch each other are **combined**. Only a field or section that both
//! sides changed differently, or one that one side deleted and the other
//! changed, needs a **choice**. A file that cannot be split safely, one
//! that was added on both sides and one that was deleted on one side are
//! one choice for the whole file. Any other file is shown as before
//! ([`ConflictFile`]) and resolved with [`GitWorkspace::save_resolution`].
//!
//! [`GitWorkspace::merge_plan`] only reads. [`GitWorkspace::merge_preview`]
//! builds the result for the choices made so far and runs Leyline's checks
//! on it, still without writing. [`GitWorkspace::finish_merge_plan`] is the
//! person's click on Finish: it refuses a plan that changed, a missing
//! choice or a failing check **before** it writes anything, then writes each
//! resolved file and commits the merge as [`GitWorkspace::finish_merge`]
//! does. Nothing is chosen by the core: it never picks a side for the
//! person.
//!
//! A combined text is never trusted because it was built by a rule. It is
//! read again with the comparison's own reader, and must hold exactly the
//! values that were chosen, for the all-mine and for the all-theirs
//! choices. A file where that fails becomes one choice for the whole file.

use std::collections::{BTreeMap, BTreeSet};
use std::io;

use sha2::{Digest, Sha256};

use super::runner::Call;
use super::{ConflictFile, ConflictSide, GitError, GitWorkspace, MergeProblem, Resolution};
use crate::limits::Limits;
use crate::local::GitLocal;
use crate::single_file::compare::{compare_sources, read_units, sections_raw};
use crate::single_file::{ChangedBy, ChoiceNeeded, DiffPlace};
use crate::source::{Entry, EntryKind, FolderId, GitRepository, ReadError, Source, SourceKind};
use crate::{Severity, Version, Workspace};

/// The side a person chose for one place.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum PlanSide {
    /// This computer's version, or its deletion.
    Mine,
    /// The remote's version, or its deletion.
    Theirs,
}

/// A change that was combined without a choice.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct PlanChange {
    /// The field or section.
    pub place: DiffPlace,
    /// Who made it: this computer, the remote, or both in the same way.
    pub by: ChangedBy,
}

/// One place that needs the person's choice.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct PlanChoice {
    /// Names the choice in [`GitWorkspace::merge_preview`] and
    /// [`GitWorkspace::finish_merge_plan`]. Stable while the plan is.
    pub id: u32,
    /// The field or section, or the whole file.
    pub place: DiffPlace,
    /// Why it needs a choice.
    pub why: ChoiceNeeded,
    /// The common base's text of this place, if it had one.
    pub base: Option<String>,
    /// This computer's text, or `None` if it deleted the place.
    pub mine: Option<String>,
    /// The remote's text, or `None` if it deleted the place.
    pub theirs: Option<String>,
}

/// What the plan does with one conflicted file.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct PlanFile {
    /// The path in the workspace.
    pub path: String,
    /// The changes that were combined.
    pub changes: Vec<PlanChange>,
    /// The places that need a choice.
    pub choices: Vec<PlanChoice>,
    /// For a file that is not Leyline's, or that cannot be read as text:
    /// the three versions, to resolve as before (ADR 0025, section 6).
    pub manual: Option<ConflictFile>,
}

/// The result of merging the conflicts of a pull by object and field.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct MergePlan {
    /// Names the state of the index this plan was made from. A plan whose
    /// token is no longer the current one is refused.
    pub token: String,
    /// Each conflicted file, in path order.
    pub files: Vec<PlanFile>,
}

impl MergePlan {
    /// The ids of every choice.
    #[must_use]
    pub fn choice_ids(&self) -> Vec<u32> {
        self.files
            .iter()
            .flat_map(|f| f.choices.iter().map(|c| c.id))
            .collect()
    }
}

/// What one file becomes with the choices made so far.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum PlanOutcome {
    /// The file's new text.
    Text(String),
    /// The file is deleted.
    Deleted,
    /// A choice is still missing.
    Open,
}

/// One file of a [`MergePreview`].
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct PlanResult {
    /// The path.
    pub path: String,
    /// What it becomes.
    pub outcome: PlanOutcome,
}

/// The merged result for some choices, and Leyline's checks on it.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct MergePreview {
    /// The choices that are not made yet.
    pub missing: Vec<u32>,
    /// Errors of the check in the merged files. While there are any,
    /// Finish is refused. Empty while a choice is missing: the check runs
    /// when the result is whole.
    pub problems: Vec<MergeProblem>,
    /// The files that the plan resolves, in path order.
    pub results: Vec<PlanResult>,
}

impl MergePreview {
    /// Whether Finish may run: every choice is made and the check passes.
    #[must_use]
    pub fn can_finish(&self) -> bool {
        self.missing.is_empty() && self.problems.is_empty()
    }
}

// ---------------------------------------------------------------------------
// The plan, in memory
// ---------------------------------------------------------------------------

/// One conflicted file, prepared.
struct Prepared {
    path: String,
    changes: Vec<PlanChange>,
    choices: Vec<PlanChoice>,
    how: How,
    manual: Option<ConflictFile>,
}

enum How {
    /// Resolved as before, by the person's text.
    Manual,
    /// Settled without a choice: the text, or `None` for a deletion.
    Fixed(Option<String>),
    /// One choice for the whole file.
    Whole {
        id: u32,
        mine: Option<String>,
        theirs: Option<String>,
    },
    /// Combined by field or section.
    Units(Box<Composer>),
}

impl Prepared {
    fn plan_file(&self) -> PlanFile {
        PlanFile {
            path: self.path.clone(),
            changes: self.changes.clone(),
            choices: self.choices.clone(),
            manual: self.manual.clone(),
        }
    }

    /// The file's text for `picks` (`None` is a deletion), or the ids of the
    /// choices that are missing.
    fn resolve(&self, picks: &BTreeMap<u32, PlanSide>) -> Result<Option<String>, Vec<u32>> {
        match &self.how {
            How::Manual => Ok(None),
            How::Fixed(text) => Ok(text.clone()),
            How::Whole { id, mine, theirs } => match picks.get(id) {
                Some(PlanSide::Mine) => Ok(mine.clone()),
                Some(PlanSide::Theirs) => Ok(theirs.clone()),
                None => Err(vec![*id]),
            },
            How::Units(composer) => composer.compose(picks).map(|(text, _)| Some(text)),
        }
    }
}

#[derive(Clone, Copy, PartialEq, Eq)]
enum TextKind {
    /// An object's YAML file.
    Yaml,
    /// A procedure: YAML front matter and a Markdown body.
    Procedure,
    /// A note.
    Note,
}

/// A text split into the units that are merged.
#[derive(Clone)]
struct Parts {
    /// Before the first field: comments, and a procedure's opening fence.
    head: String,
    /// The fields of the YAML, each with its lines.
    front: Vec<(String, String)>,
    /// A procedure's closing fence.
    divider: String,
    /// The sections of a note or of a procedure's body.
    body: Vec<(String, String)>,
}

impl Parts {
    fn of(kind: TextKind, text: &str) -> Option<Parts> {
        match kind {
            TextKind::Yaml => {
                let (head, front) = yaml_blocks(text)?;
                Some(Parts {
                    head,
                    front,
                    divider: String::new(),
                    body: Vec::new(),
                })
            }
            TextKind::Procedure => {
                let split = crate::markdown::front_matter(text)?;
                let opening = text.find('\n')? + 1;
                let closing = &text[opening + split.front.len()..text.len() - split.body.len()];
                let (yaml_head, front) = yaml_blocks(split.front)?;
                Some(Parts {
                    head: format!("{}{yaml_head}", &text[..opening]),
                    front,
                    divider: closing.to_owned(),
                    body: sections_raw(split.body)
                        .into_iter()
                        .map(|(key, text)| (format!("(body) {key}"), text))
                        .collect(),
                })
            }
            TextKind::Note => Some(Parts {
                head: String::new(),
                front: Vec::new(),
                divider: String::new(),
                body: sections_raw(text),
            }),
        }
    }

    fn unit(&self, key: &str) -> Option<&str> {
        self.front
            .iter()
            .chain(&self.body)
            .find(|(k, _)| k == key)
            .map(|(_, text)| text.as_str())
    }

    /// Whether `key` is the last section: a section added after it needs
    /// a blank line between them.
    fn is_last_section(&self, key: &str) -> bool {
        self.body.last().is_some_and(|(k, _)| k == key)
    }
}

/// Builds a file from the fields and sections of two versions.
struct Composer {
    path: String,
    kind: TextKind,
    mine: Parts,
    theirs: Parts,
    /// What the comparison found, by field or section.
    outcomes: BTreeMap<String, ChangedBy>,
    /// The choice of each place that needs one.
    ids: BTreeMap<String, u32>,
    /// The comparison's values of each version, to check a result.
    mine_values: BTreeMap<String, String>,
    theirs_values: BTreeMap<String, String>,
    limits: Limits,
}

impl Composer {
    fn take(&self, key: &str, picks: &BTreeMap<u32, PlanSide>, missing: &mut Vec<u32>) -> PlanSide {
        match self.outcomes.get(key) {
            None => {
                if self.mine.unit(key).is_some() {
                    PlanSide::Mine
                } else {
                    PlanSide::Theirs
                }
            }
            Some(ChangedBy::Mine | ChangedBy::Both) => PlanSide::Mine,
            Some(ChangedBy::Theirs) => PlanSide::Theirs,
            Some(_) => {
                if let Some(side) = self.ids.get(key).and_then(|id| picks.get(id)) {
                    *side
                } else {
                    missing.extend(self.ids.get(key));
                    PlanSide::Mine
                }
            }
        }
    }

    /// The text, and the values that a reading of it must give. The ids of
    /// the missing choices otherwise.
    fn compose(
        &self,
        picks: &BTreeMap<u32, PlanSide>,
    ) -> Result<(String, BTreeMap<String, String>), Vec<u32>> {
        let mut missing = Vec::new();
        let mut expected: BTreeMap<String, String> = BTreeMap::new();
        if let Some(file) = self.mine_values.get("(file)") {
            expected.insert("(file)".into(), file.clone());
        }
        let mut text = self.mine.head.clone();
        let mut lists = [
            (&self.mine.front, &self.theirs.front, false),
            (&self.mine.body, &self.theirs.body, true),
        ]
        .into_iter();
        for (index, (mine, theirs, markdown)) in lists.by_ref().enumerate() {
            let mut blocks: Vec<(String, bool)> = Vec::new();
            for key in ordered(mine, theirs) {
                let side = self.take(&key, picks, &mut missing);
                let (parts, values) = match side {
                    PlanSide::Mine => (&self.mine, &self.mine_values),
                    PlanSide::Theirs => (&self.theirs, &self.theirs_values),
                };
                let Some(block) = parts.unit(&key) else {
                    continue;
                };
                if let Some(value) = values.get(&key) {
                    expected.insert(key.clone(), value.clone());
                }
                // A section that ended its file has no blank line after it.
                let gap = markdown && parts.is_last_section(&key);
                blocks.push((block.to_owned(), gap));
            }
            let count = blocks.len();
            for (i, (block, gap)) in blocks.into_iter().enumerate() {
                text.push_str(&block);
                if i + 1 < count {
                    if !block.ends_with('\n') {
                        text.push('\n');
                    }
                    if gap && !block.ends_with("\n\n") {
                        text.push('\n');
                    }
                }
            }
            if index == 0 {
                text.push_str(&self.mine.divider);
            }
        }
        if missing.is_empty() {
            Ok((text, expected))
        } else {
            missing.sort_unstable();
            missing.dedup();
            Err(missing)
        }
    }

    /// Whether the text for `picks` reads back as exactly the values that
    /// were chosen.
    fn holds(&self, picks: &BTreeMap<u32, PlanSide>) -> bool {
        let Ok((text, expected)) = self.compose(picks) else {
            return false;
        };
        let mut files = BTreeMap::new();
        files.insert(self.path.clone(), text.into_bytes());
        let units = read_units(&Memory { files }, &self.limits);
        let got = match self.kind {
            TextKind::Yaml | TextKind::Procedure => {
                if !units.notes.is_empty() || units.objects.len() != 1 {
                    return false;
                }
                units.objects.into_values().next()
            }
            TextKind::Note => {
                if !units.objects.is_empty() || units.notes.len() != 1 {
                    return false;
                }
                units.notes.into_values().next()
            }
        };
        got.is_some_and(|got| got == expected)
    }
}

/// The keys of `mine` in order, then each key that only `theirs` has, after
/// the key that comes before it there.
fn ordered(mine: &[(String, String)], theirs: &[(String, String)]) -> Vec<String> {
    let mut keys: Vec<String> = mine.iter().map(|(k, _)| k.clone()).collect();
    for (i, (key, _)) in theirs.iter().enumerate() {
        if keys.contains(key) {
            continue;
        }
        let at = theirs[..i]
            .iter()
            .rev()
            .find_map(|(before, _)| keys.iter().position(|k| k == before))
            .map_or(0, |p| p + 1);
        keys.insert(at, key.clone());
    }
    keys
}

/// A YAML mapping's text before its first key, and each top-level key with
/// its lines. Comments just above a key go with it. `None` for anything
/// that is not a plain block mapping, or that repeats a key.
fn yaml_blocks(text: &str) -> Option<(String, Vec<(String, String)>)> {
    let mut head = String::new();
    let mut blocks: Vec<(String, String)> = Vec::new();
    for line in text.split_inclusive('\n') {
        let first = line.chars().next()?;
        if matches!(first, ' ' | '\t' | '\n' | '\r' | '#') {
            match blocks.last_mut() {
                Some(last) => last.1.push_str(line),
                None => head.push_str(line),
            }
            continue;
        }
        if line.starts_with("---")
            || line.starts_with("...")
            || matches!(
                first,
                '-' | '%' | '{' | '[' | '&' | '*' | '!' | '?' | '|' | '>' | '@'
            )
        {
            return None;
        }
        let key = top_key(line)?;
        if blocks.iter().any(|(k, _)| *k == key) {
            return None;
        }
        blocks.push((key, line.to_owned()));
    }
    for i in 1..blocks.len() {
        let (left, right) = blocks.split_at_mut(i);
        let previous = &mut left[i - 1].1;
        let cut = trailing_comments(previous);
        if cut < previous.len() {
            let moved = previous.split_off(cut);
            right[0].1.insert_str(0, &moved);
        }
    }
    Some((head, blocks))
}

/// Where the comment lines at the end of a block start, never its first
/// line.
fn trailing_comments(block: &str) -> usize {
    let lines: Vec<&str> = block.split_inclusive('\n').collect();
    let mut cut = block.len();
    for line in lines.iter().skip(1).rev() {
        if line.starts_with('#') {
            cut -= line.len();
        } else {
            break;
        }
    }
    cut
}

/// The key of a line that starts a top-level mapping entry.
fn top_key(line: &str) -> Option<String> {
    let line = line.trim_end_matches(['\n', '\r']);
    let after_colon = |rest: &str| rest.is_empty() || rest.starts_with([' ', '\t']);
    for quote in ['"', '\''] {
        if let Some(rest) = line.strip_prefix(quote) {
            let end = rest.find(quote)?;
            let key = &rest[..end];
            if key.contains('\\') || key.is_empty() {
                return None;
            }
            let tail = rest[end + quote.len_utf8()..].strip_prefix(':')?;
            return after_colon(tail).then(|| key.to_owned());
        }
    }
    let mut from = 0;
    while let Some(found) = line[from..].find(':') {
        let at = from + found;
        if after_colon(&line[at + 1..]) {
            let key = line[..at].trim_end();
            if key.is_empty() || key.contains(" #") {
                return None;
            }
            return Some(key.to_owned());
        }
        from = at + 1;
    }
    None
}

// ---------------------------------------------------------------------------
// Sources made of a few files
// ---------------------------------------------------------------------------

/// A few files in memory, as a source: the three versions of one conflicted
/// file, for the comparison.
struct Memory {
    files: BTreeMap<String, Vec<u8>>,
}

impl Source for Memory {
    fn list(&self, folder: &str) -> io::Result<Vec<Entry>> {
        let prefix = if folder.is_empty() {
            String::new()
        } else {
            format!("{folder}/")
        };
        let mut names: BTreeMap<String, EntryKind> = BTreeMap::new();
        for path in self.files.keys() {
            let Some(rest) = path.strip_prefix(&prefix) else {
                continue;
            };
            match rest.split_once('/') {
                Some((name, _)) => {
                    names.insert(name.to_owned(), EntryKind::Folder);
                }
                None => {
                    names.insert(rest.to_owned(), EntryKind::File);
                }
            }
        }
        Ok(names
            .into_iter()
            .map(|(name, kind)| Entry { name, kind })
            .collect())
    }

    fn read(&self, path: &str, limit: u64) -> Result<Vec<u8>, ReadError> {
        let bytes = self.files.get(path).ok_or_else(|| {
            ReadError::Io(io::Error::new(io::ErrorKind::NotFound, "no such file"))
        })?;
        if bytes.len() as u64 > limit {
            return Err(ReadError::TooLarge);
        }
        Ok(bytes.clone())
    }
}

/// The workspace's folder with some files replaced or removed, for the
/// check of a merge that is not written yet.
struct Overlay<'a> {
    inner: &'a dyn Source,
    changed: BTreeMap<String, Option<Vec<u8>>>,
}

impl Source for Overlay<'_> {
    fn list(&self, folder: &str) -> io::Result<Vec<Entry>> {
        let mut entries = self.inner.list(folder).unwrap_or_default();
        let prefix = if folder.is_empty() {
            String::new()
        } else {
            format!("{folder}/")
        };
        for (path, bytes) in &self.changed {
            let Some(rest) = path.strip_prefix(&prefix) else {
                continue;
            };
            if let Some((name, _)) = rest.split_once('/') {
                if bytes.is_some() && !entries.iter().any(|e| e.name == name) {
                    entries.push(Entry {
                        name: name.to_owned(),
                        kind: EntryKind::Folder,
                    });
                }
            } else {
                entries.retain(|e| e.name != rest);
                if bytes.is_some() {
                    entries.push(Entry {
                        name: rest.to_owned(),
                        kind: EntryKind::File,
                    });
                }
            }
        }
        Ok(entries)
    }

    fn read(&self, path: &str, limit: u64) -> Result<Vec<u8>, ReadError> {
        match self.changed.get(path) {
            Some(Some(bytes)) => {
                if bytes.len() as u64 > limit {
                    Err(ReadError::TooLarge)
                } else {
                    Ok(bytes.clone())
                }
            }
            Some(None) => Err(ReadError::Io(io::Error::new(
                io::ErrorKind::NotFound,
                "deleted by the merge",
            ))),
            None => self.inner.read(path, limit),
        }
    }

    fn kind(&self) -> SourceKind {
        self.inner.kind()
    }

    fn folder_id(&self) -> Option<FolderId> {
        self.inner.folder_id()
    }

    fn git_repository(&self) -> Option<GitRepository> {
        self.inner.git_repository()
    }
}

// ---------------------------------------------------------------------------
// Building the plan
// ---------------------------------------------------------------------------

fn hex(bytes: &[u8]) -> String {
    use std::fmt::Write as _;
    bytes.iter().fold(String::new(), |mut out, b| {
        let _ = write!(out, "{b:02x}");
        out
    })
}

/// The text of a side, `Ok(None)` if the file is not there, `Err` if it is
/// there but cannot be read as text within the limits.
fn text_of(side: Option<&ConflictSide>) -> Result<Option<String>, ()> {
    match side {
        None => Ok(None),
        Some(side) => side.text.clone().map(Some).ok_or(()),
    }
}

fn whole_choice(
    next: &mut u32,
    path: &str,
    why: ChoiceNeeded,
    texts: [Option<String>; 3],
) -> (Vec<PlanChoice>, How) {
    let id = *next;
    *next += 1;
    let [base, mine, theirs] = texts;
    let choice = PlanChoice {
        id,
        place: DiffPlace::File {
            path: path.to_owned(),
        },
        why,
        base,
        mine: mine.clone(),
        theirs: theirs.clone(),
    };
    (vec![choice], How::Whole { id, mine, theirs })
}

fn by_hand(file: &ConflictFile) -> Prepared {
    Prepared {
        path: file.path.clone(),
        changes: Vec::new(),
        choices: Vec::new(),
        how: How::Manual,
        manual: Some(file.clone()),
    }
}

/// A file that one side added or deleted: one choice for the whole file.
fn one_side_missing(next: &mut u32, path: &str, texts: [Option<String>; 3]) -> Prepared {
    // Added on both sides, or deleted on one and changed on the other.
    let why = if texts[0].is_none() {
        ChoiceNeeded::NoBase
    } else {
        ChoiceNeeded::DeletedAndChanged
    };
    let (choices, how) = whole_choice(next, path, why, texts);
    Prepared {
        path: path.to_owned(),
        changes: Vec::new(),
        choices,
        how,
        manual: None,
    }
}

fn prepare_file(next: &mut u32, file: &ConflictFile, limits: &Limits) -> Prepared {
    let path = file.path.clone();
    let mut prepared = Prepared {
        path: path.clone(),
        changes: Vec::new(),
        choices: Vec::new(),
        how: How::Manual,
        manual: None,
    };
    if !file.leyline {
        return by_hand(file);
    }
    let (Ok(base), Ok(mine), Ok(theirs)) = (
        text_of(file.base.as_ref()),
        text_of(file.ours.as_ref()),
        text_of(file.theirs.as_ref()),
    ) else {
        return by_hand(file);
    };
    let (Some(base_text), Some(mine_text), Some(theirs_text)) =
        (base.clone(), mine.clone(), theirs.clone())
    else {
        return one_side_missing(next, &path, [base, mine, theirs]);
    };
    let single = |text: &str| Memory {
        files: BTreeMap::from([(path.clone(), text.as_bytes().to_vec())]),
    };
    let (base_source, mine_source, theirs_source) =
        (single(&base_text), single(&mine_text), single(&theirs_text));
    let comparison = compare_sources(Some(&base_source), &mine_source, &theirs_source, limits);
    let whole = |next: &mut u32, prepared: &mut Prepared, why: ChoiceNeeded| {
        let (choices, how) = whole_choice(
            next,
            &path,
            why,
            [
                Some(base_text.clone()),
                Some(mine_text.clone()),
                Some(theirs_text.clone()),
            ],
        );
        prepared.changes.clear();
        prepared.choices = choices;
        prepared.how = how;
    };
    let mut units: Vec<(&DiffPlace, ChangedBy)> = Vec::new();
    let mut settled: Option<ChangedBy> = None;
    for difference in &comparison.differences {
        match (&difference.place, difference.outcome) {
            (DiffPlace::Field { field, .. }, _) if field == "(file)" => {}
            (DiffPlace::Field { .. } | DiffPlace::Section { .. }, outcome) => {
                units.push((&difference.place, outcome));
            }
            (_, ChangedBy::Conflict(why)) => {
                whole(next, &mut prepared, why);
                return prepared;
            }
            (_, outcome) => settled = Some(outcome),
        }
    }
    if units.is_empty() {
        // Nothing but bytes that the fields do not show: the side that
        // changed them, or this computer's text if both did the same.
        let text = if settled == Some(ChangedBy::Theirs) {
            theirs_text
        } else {
            mine_text
        };
        prepared.changes = settled
            .map(|by| PlanChange {
                place: DiffPlace::File { path: path.clone() },
                by,
            })
            .into_iter()
            .collect();
        prepared.how = How::Fixed(Some(text));
        return prepared;
    }
    if settled.is_some() {
        // A change that no field shows next to others: not combined.
        whole(next, &mut prepared, ChoiceNeeded::Both);
        return prepared;
    }
    let Some(combined) = combine(
        &path,
        &units,
        [&base_text, &mine_text, &theirs_text],
        [&mine_source, &theirs_source],
        *next,
        limits,
    ) else {
        whole(next, &mut prepared, ChoiceNeeded::Both);
        return prepared;
    };
    *next = combined.next;
    prepared.changes = combined.changes;
    prepared.choices = combined.choices;
    prepared.how = How::Units(combined.composer);
    prepared
}

/// A file combined by field or section.
struct Combined {
    composer: Box<Composer>,
    /// What was combined without a choice.
    changes: Vec<PlanChange>,
    /// What needs one.
    choices: Vec<PlanChoice>,
    /// The first id that no choice of this file used.
    next: u32,
}

/// Builds the composer of a file from the places that the comparison found,
/// or `None` when the file cannot be split safely or a text it builds does
/// not read back as the values that were chosen: the whole file is then one
/// choice. `texts` are the base's, this computer's and the remote's, and
/// `sources` the last two as the comparison read them.
fn combine(
    path: &str,
    units: &[(&DiffPlace, ChangedBy)],
    texts: [&str; 3],
    sources: [&Memory; 2],
    first_id: u32,
    limits: &Limits,
) -> Option<Combined> {
    let [base_text, mine_text, theirs_text] = texts;
    let [mine_source, theirs_source] = sources;
    let kind = match units[0].0 {
        DiffPlace::Section { .. } => TextKind::Note,
        _ if std::path::Path::new(path)
            .extension()
            .is_some_and(|e| e.eq_ignore_ascii_case("md")) =>
        {
            TextKind::Procedure
        }
        _ => TextKind::Yaml,
    };
    let mixed = units
        .iter()
        .any(|(place, _)| matches!(place, DiffPlace::Section { .. }) != (kind == TextKind::Note));
    let (Some(mine_parts), Some(theirs_parts), Some(base_parts), false) = (
        Parts::of(kind, mine_text),
        Parts::of(kind, theirs_text),
        Parts::of(kind, base_text),
        mixed,
    ) else {
        return None;
    };
    let values = |source: &Memory| -> Option<BTreeMap<String, String>> {
        let found = read_units(source, limits);
        match kind {
            TextKind::Note => found.notes.into_values().next(),
            _ => found.objects.into_values().next(),
        }
    };
    let mut composer = Composer {
        path: path.to_owned(),
        kind,
        mine: mine_parts,
        theirs: theirs_parts,
        outcomes: BTreeMap::new(),
        ids: BTreeMap::new(),
        mine_values: values(mine_source)?,
        theirs_values: values(theirs_source)?,
        limits: limits.clone(),
    };
    let mut changes = Vec::new();
    let mut choices = Vec::new();
    let mut ids = first_id;
    for (place, outcome) in units {
        let outcome = *outcome;
        let key = match place {
            DiffPlace::Field { field, .. } => field.clone(),
            DiffPlace::Section { heading, .. } => heading.clone(),
            _ => continue,
        };
        composer.outcomes.insert(key.clone(), outcome);
        if let ChangedBy::Conflict(why) = outcome {
            let show = |parts: &Parts| parts.unit(&key).map(|t| t.trim_end().to_owned());
            choices.push(PlanChoice {
                id: ids,
                place: (*place).clone(),
                why,
                base: show(&base_parts),
                mine: show(&composer.mine),
                theirs: show(&composer.theirs),
            });
            composer.ids.insert(key, ids);
            ids += 1;
        } else {
            changes.push(PlanChange {
                place: (*place).clone(),
                by: outcome,
            });
        }
    }
    // The text must read back as the chosen values, whatever is chosen.
    let ids_all: Vec<u32> = composer.ids.values().copied().collect();
    let every = |side: PlanSide| ids_all.iter().map(|id| (*id, side)).collect();
    if !(composer.holds(&every(PlanSide::Mine)) && composer.holds(&every(PlanSide::Theirs))) {
        return None;
    }
    Some(Combined {
        composer: Box::new(composer),
        changes,
        choices,
        next: ids,
    })
}

impl GitWorkspace {
    /// The token of the index as it is now: the unmerged entries and the
    /// two commits that are merged.
    fn plan_token(&self) -> Result<String, GitError> {
        let mut hash = Sha256::new();
        hash.update(self.ok(Call::new("ls-files", ["-u", "-z"]))?);
        for rev in ["HEAD", "MERGE_HEAD"] {
            hash.update(self.rev(rev)?.as_bytes());
        }
        Ok(hex(&hash.finalize()))
    }

    fn prepare_plan(&self, limits: &Limits) -> Result<(String, Vec<Prepared>), GitError> {
        let files = self.conflicts(limits)?;
        let token = self.plan_token()?;
        let mut next = 1;
        let mut out = Vec::new();
        for file in &files {
            out.push(prepare_file(&mut next, file, limits));
        }
        Ok((token, out))
    }

    /// Merges the conflicts of a pull by object and field: the changes that
    /// do not touch each other are combined, and each place that both sides
    /// changed is a choice. Reads only; nothing is written.
    ///
    /// # Errors
    ///
    /// [`GitError::NotMerging`] outside a merge, and git's own failures.
    pub fn merge_plan(&self, limits: &Limits) -> Result<MergePlan, GitError> {
        let (token, prepared) = self.prepare_plan(limits)?;
        Ok(MergePlan {
            token,
            files: prepared.iter().map(Prepared::plan_file).collect(),
        })
    }

    /// The result of the plan for `picks`, and Leyline's checks on it,
    /// without writing anything.
    ///
    /// # Errors
    ///
    /// [`GitError::PlanChanged`] if the index is not the one `token` names.
    pub fn merge_preview(
        &self,
        token: &str,
        picks: &[(u32, PlanSide)],
        limits: &Limits,
    ) -> Result<MergePreview, GitError> {
        let (now, prepared) = self.prepare_plan(limits)?;
        if now != token {
            return Err(GitError::PlanChanged);
        }
        let picks: BTreeMap<u32, PlanSide> = picks.iter().copied().collect();
        let (results, texts, missing) = Self::resolve_all(&prepared, &picks);
        let problems = if missing.is_empty() {
            self.check_merged(&texts, limits)?
        } else {
            Vec::new()
        };
        Ok(MergePreview {
            missing,
            problems,
            results,
        })
    }

    #[allow(clippy::type_complexity)]
    fn resolve_all(
        prepared: &[Prepared],
        picks: &BTreeMap<u32, PlanSide>,
    ) -> (Vec<PlanResult>, BTreeMap<String, Option<String>>, Vec<u32>) {
        let mut results = Vec::new();
        let mut texts = BTreeMap::new();
        let mut missing = Vec::new();
        for file in prepared {
            if file.manual.is_some() {
                continue;
            }
            match file.resolve(picks) {
                Ok(text) => {
                    results.push(PlanResult {
                        path: file.path.clone(),
                        outcome: text.clone().map_or(PlanOutcome::Deleted, PlanOutcome::Text),
                    });
                    texts.insert(file.path.clone(), text);
                }
                Err(ids) => {
                    missing.extend(ids);
                    results.push(PlanResult {
                        path: file.path.clone(),
                        outcome: PlanOutcome::Open,
                    });
                }
            }
        }
        missing.sort_unstable();
        missing.dedup();
        (results, texts, missing)
    }

    /// Leyline's check on the workspace as it will be after the merge:
    /// the working tree with these files replaced. The errors in the files
    /// that the merge touches.
    fn check_merged(
        &self,
        texts: &BTreeMap<String, Option<String>>,
        limits: &Limits,
    ) -> Result<Vec<MergeProblem>, GitError> {
        let changed = texts
            .iter()
            .map(|(path, text)| (path.clone(), text.as_ref().map(|t| t.as_bytes().to_vec())))
            .collect();
        let overlay = Overlay {
            inner: &self.folder,
            changed,
        };
        let mut merged: BTreeSet<String> = self.merge_paths()?.into_iter().collect();
        merged.extend(texts.keys().cloned());
        let workspace = Workspace::read(&overlay, limits);
        Ok(workspace
            .check()
            .problems
            .into_iter()
            .filter(|p| {
                p.code.severity() == Severity::Error
                    && p.file.as_ref().is_some_and(|f| merged.contains(f))
            })
            .map(|p| MergeProblem::from_diagnostic(&p))
            .collect())
    }

    /// Finish: the person confirmed the plan with these choices. Before
    /// anything is written the plan must be the current one, every choice
    /// made, every file that is not Leyline's resolved, and the check must
    /// pass on the merged result. Then each file is written and marked
    /// resolved, and the merge is committed ([`GitWorkspace::finish_merge`]).
    /// Returns the new HEAD.
    ///
    /// # Errors
    ///
    /// [`GitError::PlanChanged`], [`GitError::ChoicesMissing`],
    /// [`GitError::Unresolved`] for a file left to resolve by hand,
    /// [`GitError::CheckFailed`]. Nothing is written for any of these. A
    /// failure while writing leaves the merge in progress, with the files
    /// written so far resolved, so the person can look again or abort.
    pub fn finish_merge_plan(
        &self,
        token: &str,
        picks: &[(u32, PlanSide)],
        local: &GitLocal,
        limits: &Limits,
    ) -> Result<String, GitError> {
        let (now, prepared) = self.prepare_plan(limits)?;
        if now != token {
            return Err(GitError::PlanChanged);
        }
        let picks: BTreeMap<u32, PlanSide> = picks.iter().copied().collect();
        let (_, texts, missing) = Self::resolve_all(&prepared, &picks);
        if !missing.is_empty() {
            let paths = prepared
                .iter()
                .filter(|p| p.choices.iter().any(|c| missing.contains(&c.id)))
                .map(|p| p.path.clone())
                .collect();
            return Err(GitError::ChoicesMissing {
                ids: missing,
                paths,
            });
        }
        let left: Vec<String> = prepared
            .iter()
            .filter(|p| p.manual.is_some())
            .map(|p| p.path.clone())
            .collect();
        if !left.is_empty() {
            return Err(GitError::Unresolved { paths: left });
        }
        let problems = self.check_merged(&texts, limits)?;
        if !problems.is_empty() {
            return Err(GitError::CheckFailed(problems));
        }
        for (path, text) in &texts {
            let working = self.read_working(path, limits).map(|b| Version::of(&b));
            let resolution = match text {
                Some(text) => Resolution::Text(text),
                None => Resolution::Delete,
            };
            self.save_resolution(path, working, resolution, limits)?;
        }
        self.finish_merge(local, limits)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn yaml_splits_into_keys_and_keeps_comments_with_the_next_key() {
        let text = "# header\nschema: leyline/v0\nname: a\n# about the id\nid: 1\nfacts:\n  x: 1\n  y: 2\n";
        let (head, blocks) = yaml_blocks(text).expect("a mapping");
        assert_eq!(head, "# header\n");
        let keys: Vec<&str> = blocks.iter().map(|(k, _)| k.as_str()).collect();
        assert_eq!(keys, ["schema", "name", "id", "facts"]);
        assert_eq!(blocks[2].1, "# about the id\nid: 1\n");
        assert_eq!(blocks[3].1, "facts:\n  x: 1\n  y: 2\n");
    }

    #[test]
    fn yaml_that_is_not_a_plain_mapping_is_not_split() {
        assert!(yaml_blocks("- a\n- b\n").is_none());
        assert!(yaml_blocks("a: 1\na: 2\n").is_none());
        assert!(yaml_blocks("{a: 1}\n").is_none());
        assert!(yaml_blocks("a: 1\n---\nb: 2\n").is_none());
        assert!(yaml_blocks("a: 1\nnot a key\n").is_none());
    }

    #[test]
    fn quoted_keys_and_colons_in_values() {
        assert_eq!(top_key("\"a b\": 1\n").as_deref(), Some("a b"));
        assert_eq!(top_key("url: http://example.com\n").as_deref(), Some("url"));
        assert_eq!(top_key("a:b: c\n").as_deref(), Some("a:b"));
        assert_eq!(top_key("plain\n"), None);
    }

    #[test]
    fn keys_of_both_sides_keep_their_places() {
        let pair = |k: &str| (k.to_owned(), String::new());
        let mine = [pair("a"), pair("b"), pair("d")];
        let theirs = [pair("a"), pair("c"), pair("d"), pair("e")];
        assert_eq!(ordered(&mine, &theirs), ["a", "c", "b", "d", "e"]);
    }
}
