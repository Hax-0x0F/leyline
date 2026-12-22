//! Merging a conflict by object and field (ADR 0033, section 10).
//!
//! When a pull stops on a conflict, git leaves the base, this computer's
//! and the remote's version of each file in the index. For Leyline's own
//! files the core compares the three with the comparison of ADR 0015
//! ([`crate::single_file`]'s `compare_sources`): objects by id and by
//! top-level field, notes and procedure bodies by section. Next to the
//! values it compares each block **as written** with the base's (the text
//! before the first field, each field with its comments, each section), so
//! a comment or a change of spelling is never dropped. Changes that do not
//! touch each other are **combined**. Only a field or section that both
//! sides changed differently, or one that one side deleted and the other
//! changed, needs a **choice**. A file that cannot be split or ordered
//! safely, one that was added on both sides and one that was deleted on one
//! side are one choice for the whole file. Any other file is shown as before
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
//! values that were chosen. A file where that fails for the all-mine or the
//! all-theirs choices becomes one choice for the whole file. The text for
//! the choices actually made is read again too; where that fails, nothing
//! can finish until the person chooses differently.

use std::collections::{BTreeMap, BTreeSet};
use std::io;

use sha2::{Digest, Sha256};

use super::parse;
use super::runner::Call;
use super::{ConflictFile, ConflictSide, GitError, GitWorkspace, MergeProblem, Resolution};
use crate::limits::Limits;
use crate::local::GitLocal;
use crate::single_file::compare::{
    Units, block_change, compare_sources, read_units, sections_raw, without_blank_end,
};
use crate::single_file::{ChangedBy, ChoiceNeeded, DiffPlace, Difference};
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
    /// The field or section. The whole file for a change to the text around
    /// them or to their order, and for a file that only one side changed.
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
    /// A choice is still missing, or the choices made do not fit together.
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
    /// Files whose choices do not fit together: the text they give does
    /// not read back as what was chosen. Nothing can finish until the
    /// person chooses differently in them.
    pub unfit: Vec<String>,
    /// Errors of the check in the merged files. While there are any,
    /// Finish is refused. Empty while a choice is missing: the check runs
    /// when the result is whole.
    pub problems: Vec<MergeProblem>,
    /// The files that are no longer as `git merge` left them: another
    /// program changed them. While there are any, Finish is refused.
    pub edited: Vec<String>,
    /// The files that the plan resolves, in path order.
    pub results: Vec<PlanResult>,
}

impl MergePreview {
    /// Whether Finish may run: every choice is made, the choices fit
    /// together, the check passes and no other program changed a file.
    #[must_use]
    pub fn can_finish(&self) -> bool {
        self.missing.is_empty()
            && self.unfit.is_empty()
            && self.problems.is_empty()
            && self.edited.is_empty()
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

    /// The file's text for `picks` (`None` is a deletion), or why there is
    /// none.
    fn resolve(&self, picks: &BTreeMap<u32, PlanSide>) -> Result<Option<String>, NoText> {
        match &self.how {
            How::Manual => Ok(None),
            How::Fixed(text) => Ok(text.clone()),
            How::Whole { id, mine, theirs } => match picks.get(id) {
                Some(PlanSide::Mine) => Ok(mine.clone()),
                Some(PlanSide::Theirs) => Ok(theirs.clone()),
                None => Err(NoText::Missing(vec![*id])),
            },
            How::Units(composer) => composer.checked(picks).map(Some),
        }
    }
}

/// Why a file has no text for some choices.
enum NoText {
    /// These choices are not made.
    Missing(Vec<u32>),
    /// The text that the choices give does not read back as them.
    Unfit,
}

/// What [`GitWorkspace::resolve_all`] found.
#[derive(Default)]
struct Resolved {
    results: Vec<PlanResult>,
    /// The new text of each resolved file, `None` for a deletion.
    texts: BTreeMap<String, Option<String>>,
    missing: Vec<u32>,
    unfit: Vec<String>,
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

    /// The whole text again, to see that the split lost nothing.
    fn joined(&self) -> String {
        let front = self.front.iter().map(|(_, text)| text.as_str());
        let body = self.body.iter().map(|(_, text)| text.as_str());
        std::iter::once(self.head.as_str())
            .chain(front)
            .chain([self.divider.as_str()])
            .chain(body)
            .collect()
    }

    /// The sections under each heading line, in order, without the blank
    /// lines at their ends.
    fn headings(&self) -> BTreeMap<&str, Vec<&str>> {
        let mut found: BTreeMap<&str, Vec<&str>> = BTreeMap::new();
        for (key, text) in &self.body {
            // The text before the first heading has none.
            if key.is_empty() || key == "(body) " {
                continue;
            }
            let heading = text.lines().next().unwrap_or_default().trim();
            found
                .entry(heading)
                .or_default()
                .push(without_blank_end(text));
        }
        found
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
    /// The text before the first field, and a procedure's closing fence,
    /// from the side that changed them.
    head: String,
    divider: String,
    /// The fields and the sections in the order of the result.
    front: Vec<String>,
    body: Vec<String>,
    /// What the comparisons found, by field or section.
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
        let mut text = self.head.clone();
        for (index, (keys, markdown)) in [(&self.front, false), (&self.body, true)]
            .into_iter()
            .enumerate()
        {
            let mut blocks: Vec<(&str, bool)> = Vec::new();
            for key in keys {
                let side = self.take(key, picks, &mut missing);
                let (parts, values) = match side {
                    PlanSide::Mine => (&self.mine, &self.mine_values),
                    PlanSide::Theirs => (&self.theirs, &self.theirs_values),
                };
                let Some(block) = parts.unit(key) else {
                    continue;
                };
                if let Some(value) = values.get(key) {
                    expected.insert(key.clone(), value.clone());
                }
                // A section that ended its file has no blank line after it.
                let gap = markdown && parts.is_last_section(key);
                blocks.push((block, gap));
            }
            let count = blocks.len();
            for (i, (block, gap)) in blocks.into_iter().enumerate() {
                text.push_str(block);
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
                text.push_str(&self.divider);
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

    /// The text for `picks`, if it reads back as exactly the values that
    /// were chosen.
    fn checked(&self, picks: &BTreeMap<u32, PlanSide>) -> Result<String, NoText> {
        let (text, expected) = self.compose(picks).map_err(NoText::Missing)?;
        let mut files = BTreeMap::new();
        files.insert(self.path.clone(), text.clone().into_bytes());
        let units = read_units(&Memory { files }, &self.limits);
        match only_unit(self.kind == TextKind::Note, units) {
            Some((_, got)) if got == expected => Ok(text),
            _ => Err(NoText::Unfit),
        }
    }
}

/// The one object or note of a version that holds a single file: its id or
/// path, and its values.
fn only_unit(note: bool, units: Units) -> Option<(String, BTreeMap<String, String>)> {
    let (wanted, other) = if note {
        (units.notes, units.objects)
    } else {
        (units.objects, units.notes)
    };
    if !other.is_empty() || wanted.len() != 1 {
        return None;
    }
    wanted.into_iter().next()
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

/// The order of the combined fields or sections, and who moved them. `None`
/// when the orders cannot be combined safely: both sides moved them in
/// different ways, both added the same ones in different places, or one
/// side moved them while the other added one, whose place would be a guess.
fn combined_order(
    base: &[(String, String)],
    mine: &[(String, String)],
    theirs: &[(String, String)],
) -> Option<(Vec<String>, Option<ChangedBy>)> {
    let has = |list: &[(String, String)], key: &str| list.iter().any(|(k, _)| k == key);
    // The keys of `list` that the two others have too, in its order.
    let shared = |list: &[(String, String)], a: &[(String, String)], b: &[(String, String)]| {
        list.iter()
            .map(|(k, _)| k.clone())
            .filter(|k| has(a, k) && has(b, k))
            .collect::<Vec<String>>()
    };
    let added = |list: &[(String, String)]| list.iter().any(|(k, _)| !has(base, k));
    let before = shared(base, mine, theirs);
    let mine_now = shared(mine, base, theirs);
    let theirs_now = shared(theirs, base, mine);
    match (mine_now != before, theirs_now != before) {
        (false, false) => (shared(mine, theirs, theirs) == shared(theirs, mine, mine))
            .then(|| (ordered(mine, theirs), None)),
        (true, true) => (shared(mine, theirs, theirs) == shared(theirs, mine, mine))
            .then(|| (ordered(mine, theirs), Some(ChangedBy::Both))),
        (true, false) => (!added(theirs)).then(|| (ordered(mine, theirs), Some(ChangedBy::Mine))),
        (false, true) => (!added(mine)).then(|| (ordered(theirs, mine), Some(ChangedBy::Theirs))),
    }
}

/// Whether sections that share a heading line can be told apart. They are
/// named by their place among them (`## Steps (2)`), so when both sides
/// changed such a group in different ways, a name may mean two sections.
fn repeats_are_clear(base: &Parts, mine: &Parts, theirs: &Parts) -> bool {
    let versions = [base.headings(), mine.headings(), theirs.headings()];
    versions.iter().flat_map(BTreeMap::keys).all(|heading| {
        let [base, mine, theirs] = [0, 1, 2].map(|i| versions[i].get(heading));
        let repeated = [base, mine, theirs]
            .iter()
            .any(|group| group.is_some_and(|g| g.len() > 1));
        !repeated || mine == base || theirs == base || mine == theirs
    })
}

/// A YAML mapping's text before its first key, and each top-level key with
/// its lines. Comments just above a key go with it. `None` for anything
/// that is not a plain block mapping, or that repeats a key.
fn yaml_blocks(text: &str) -> Option<(String, Vec<(String, String)>)> {
    let mut head = String::new();
    let mut blocks: Vec<(String, String)> = Vec::new();
    for line in text.split_inclusive('\n') {
        let first = line.chars().next()?;
        // A list's items may start in the column of the key above them.
        let item = (line.starts_with("- ") || line.trim_end() == "-")
            && blocks.last().is_some_and(|(_, text)| opens_a_block(text));
        if item || matches!(first, ' ' | '\t' | '\n' | '\r' | '#') {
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

/// Whether the key's own line has no value, so that what follows is it.
fn opens_a_block(block: &str) -> bool {
    let line = block.lines().next().unwrap_or_default();
    let line = line.split_once(" #").map_or(line, |(before, _)| before);
    line.trim_end().ends_with(':')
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
    // Only one side changed the file, or both in the same way.
    let settled = if mine_text == theirs_text {
        Some((ChangedBy::Both, &mine_text))
    } else if theirs_text == base_text {
        Some((ChangedBy::Mine, &mine_text))
    } else if mine_text == base_text {
        Some((ChangedBy::Theirs, &theirs_text))
    } else {
        None
    };
    if let Some((by, text)) = settled {
        prepared.changes = vec![PlanChange {
            place: DiffPlace::File { path: path.clone() },
            by,
        }];
        prepared.how = How::Fixed(Some(text.clone()));
        return prepared;
    }
    if let Some(combined) = combine(&path, [&base_text, &mine_text, &theirs_text], *next, limits) {
        *next = combined.next;
        prepared.changes = combined.changes;
        prepared.choices = combined.choices;
        prepared.how = How::Units(combined.composer);
    } else {
        let texts = [Some(base_text), Some(mine_text), Some(theirs_text)];
        let (choices, how) = whole_choice(next, &path, ChoiceNeeded::Both, texts);
        prepared.choices = choices;
        prepared.how = how;
    }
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

/// The three versions of a conflicted file, split: each holds the same one
/// note or object.
struct Versions {
    kind: TextKind,
    /// The object's id, or the note's path.
    id: String,
    base: Parts,
    mine: Parts,
    theirs: Parts,
    /// The comparison's values of this computer's and the remote's version.
    mine_values: BTreeMap<String, String>,
    theirs_values: BTreeMap<String, String>,
}

/// Reads and splits the three versions, or `None` when they are not one note
/// or one object with one id, one of them cannot be split, or sections under
/// a repeated heading cannot be told apart.
fn read_versions(
    path: &str,
    texts: [&str; 3],
    sources: &[Memory; 3],
    limits: &Limits,
) -> Option<Versions> {
    let note = !read_units(&sources[1], limits).notes.is_empty();
    let [base_unit, mine_unit, theirs_unit] = sources
        .each_ref()
        .map(|source| only_unit(note, read_units(source, limits)));
    let ((base_id, _), (id, mine_values), (theirs_id, theirs_values)) =
        (base_unit?, mine_unit?, theirs_unit?);
    if base_id != id || theirs_id != id {
        return None;
    }
    let kind = if note {
        TextKind::Note
    } else if std::path::Path::new(path)
        .extension()
        .is_some_and(|e| e.eq_ignore_ascii_case("md"))
    {
        TextKind::Procedure
    } else {
        TextKind::Yaml
    };
    let split = |text: &str| Parts::of(kind, text).filter(|parts| parts.joined() == text);
    let [base_text, mine_text, theirs_text] = texts;
    let (base, mine, theirs) = (split(base_text)?, split(mine_text)?, split(theirs_text)?);
    repeats_are_clear(&base, &mine, &theirs).then_some(Versions {
        kind,
        id,
        base,
        mine,
        theirs,
        mine_values,
        theirs_values,
    })
}

/// What belongs to no field or section: the text around them and their order.
struct Around {
    head: String,
    divider: String,
    front: Vec<String>,
    body: Vec<String>,
    /// Who changed any of these.
    by: Vec<ChangedBy>,
}

/// The text around the blocks and their order in the result, or `None` when
/// both sides changed them in ways that cannot be combined.
fn around(versions: &Versions) -> Option<Around> {
    let Versions {
        base, mine, theirs, ..
    } = versions;
    let mut by: Vec<ChangedBy> = Vec::new();
    let mut side_of = |base: &str, mine_text: &str, theirs_text: &str| {
        let changed = block_change(Some(base), Some(mine_text), Some(theirs_text));
        match changed {
            Some(ChangedBy::Conflict(_)) => None,
            Some(ChangedBy::Theirs) => {
                by.push(ChangedBy::Theirs);
                Some(theirs_text.to_owned())
            }
            _ => {
                by.extend(changed);
                Some(mine_text.to_owned())
            }
        }
    };
    let head = side_of(&base.head, &mine.head, &theirs.head)?;
    let divider = side_of(&base.divider, &mine.divider, &theirs.divider)?;
    let (front, front_moved) = combined_order(&base.front, &mine.front, &theirs.front)?;
    let (body, body_moved) = combined_order(&base.body, &mine.body, &theirs.body)?;
    by.extend(front_moved);
    by.extend(body_moved);
    Some(Around {
        head,
        divider,
        front,
        body,
        by,
    })
}

/// What happens to each field or section.
#[derive(Default)]
struct Blocks {
    /// What the comparisons found, by field or section.
    outcomes: BTreeMap<String, ChangedBy>,
    /// The choice of each place that needs one.
    ids: BTreeMap<String, u32>,
    changes: Vec<PlanChange>,
    choices: Vec<PlanChoice>,
    /// The first id that no choice used.
    next: u32,
}

/// Decides each field and section from the values that the comparison found
/// to differ and from its text as written.
fn merge_blocks(
    path: &str,
    versions: &Versions,
    differences: &[Difference],
    first_id: u32,
) -> Blocks {
    let Versions {
        kind,
        id,
        base,
        mine,
        theirs,
        ..
    } = versions;
    let mut values: BTreeMap<&str, ChangedBy> = BTreeMap::new();
    for difference in differences {
        match &difference.place {
            DiffPlace::Field { field, .. } if field != "(file)" => {
                values.insert(field, difference.outcome);
            }
            DiffPlace::Section { heading, .. } => {
                values.insert(heading, difference.outcome);
            }
            _ => {}
        }
    }
    let keys: BTreeSet<&String> = [base, mine, theirs]
        .iter()
        .flat_map(|parts| parts.front.iter().chain(&parts.body))
        .map(|(key, _)| key)
        .collect();

    let mut blocks = Blocks {
        next: first_id,
        ..Blocks::default()
    };
    for key in keys {
        let written = block_change(base.unit(key), mine.unit(key), theirs.unit(key));
        // A value both sides changed differently is a choice whatever the
        // text says; otherwise the text as written decides.
        let outcome = match (values.get(key.as_str()), written) {
            (Some(&conflict @ ChangedBy::Conflict(_)), _) => conflict,
            (_, Some(written)) => written,
            (Some(&value), None) => value,
            (None, None) => continue,
        };
        let place = if *kind == TextKind::Note {
            DiffPlace::Section {
                path: path.to_owned(),
                heading: key.clone(),
            }
        } else {
            DiffPlace::Field {
                id: id.clone(),
                field: key.clone(),
            }
        };
        blocks.outcomes.insert(key.clone(), outcome);
        if let ChangedBy::Conflict(why) = outcome {
            let show = |parts: &Parts| parts.unit(key).map(|t| t.trim_end().to_owned());
            blocks.choices.push(PlanChoice {
                id: blocks.next,
                place,
                why,
                base: show(base),
                mine: show(mine),
                theirs: show(theirs),
            });
            blocks.ids.insert(key.clone(), blocks.next);
            blocks.next += 1;
        } else {
            blocks.changes.push(PlanChange { place, by: outcome });
        }
    }
    blocks
}

/// Builds the composer of a file, or `None` when it cannot be split or
/// ordered safely, or a text it builds does not read back as the values that
/// were chosen: the whole file is then one choice. `texts` are the base's,
/// this computer's and the remote's.
fn combine(path: &str, texts: [&str; 3], first_id: u32, limits: &Limits) -> Option<Combined> {
    let single = |text: &str| Memory {
        files: BTreeMap::from([(path.to_owned(), text.as_bytes().to_vec())]),
    };
    let sources = texts.map(single);
    let versions = read_versions(path, texts, &sources, limits)?;
    let around = around(&versions)?;
    let [base_source, mine_source, theirs_source] = &sources;
    let comparison = compare_sources(Some(base_source), mine_source, theirs_source, limits);
    let Blocks {
        outcomes,
        ids,
        mut changes,
        choices,
        next,
    } = merge_blocks(path, &versions, &comparison.differences, first_id);
    for by in [ChangedBy::Mine, ChangedBy::Theirs, ChangedBy::Both] {
        if around.by.contains(&by) {
            changes.push(PlanChange {
                place: DiffPlace::File {
                    path: path.to_owned(),
                },
                by,
            });
        }
    }
    let composer = Composer {
        path: path.to_owned(),
        kind: versions.kind,
        mine: versions.mine,
        theirs: versions.theirs,
        head: around.head,
        divider: around.divider,
        front: around.front,
        body: around.body,
        outcomes,
        ids,
        mine_values: versions.mine_values,
        theirs_values: versions.theirs_values,
        limits: limits.clone(),
    };
    // The text must read back as the chosen values, whatever is chosen.
    let all: Vec<u32> = composer.ids.values().copied().collect();
    for side in [PlanSide::Mine, PlanSide::Theirs] {
        let picks = all.iter().map(|id| (*id, side)).collect();
        composer.checked(&picks).ok()?;
    }
    Some(Combined {
        composer: Box::new(composer),
        changes,
        choices,
        next,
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
        let resolved = Self::resolve_all(&prepared, &picks);
        let problems = if resolved.missing.is_empty() && resolved.unfit.is_empty() {
            self.check_merged(&resolved.texts, limits)?
        } else {
            Vec::new()
        };
        let edited = self.edited_since_merge(&prepared, &resolved.texts, limits)?;
        Ok(MergePreview {
            edited,
            missing: resolved.missing,
            unfit: resolved.unfit,
            problems,
            results: resolved.results,
        })
    }

    fn resolve_all(prepared: &[Prepared], picks: &BTreeMap<u32, PlanSide>) -> Resolved {
        let mut all = Resolved::default();
        for file in prepared {
            if file.manual.is_some() {
                continue;
            }
            let outcome = match file.resolve(picks) {
                Ok(text) => {
                    all.texts.insert(file.path.clone(), text.clone());
                    text.map_or(PlanOutcome::Deleted, PlanOutcome::Text)
                }
                Err(NoText::Missing(ids)) => {
                    all.missing.extend(ids);
                    PlanOutcome::Open
                }
                Err(NoText::Unfit) => {
                    all.unfit.push(file.path.clone());
                    PlanOutcome::Open
                }
            };
            all.results.push(PlanResult {
                path: file.path.clone(),
                outcome,
            });
        }
        all.missing.sort_unstable();
        all.missing.dedup();
        all
    }

    /// The files that another program changed since `git merge` left them,
    /// which Finish would write over or leave out of the merge: a conflicted
    /// file that differs from git's `AUTO_MERGE` tree, and a file that the
    /// merge staged and that differs from the index. A conflicted file that
    /// already holds what Finish would write loses nothing. Without
    /// `AUTO_MERGE`, as after a merge with another strategy, git cannot say
    /// what it left, so every conflicted file counts.
    fn edited_since_merge(
        &self,
        prepared: &[Prepared],
        texts: &BTreeMap<String, Option<String>>,
        limits: &Limits,
    ) -> Result<Vec<String>, GitError> {
        let conflicted: Vec<&str> = prepared
            .iter()
            .filter(|p| p.manual.is_none())
            .map(|p| p.path.as_str())
            .collect();
        let differing = |against: &[&str], paths: &[&str]| -> Result<Vec<String>, GitError> {
            let mut args = vec!["--no-ext-diff", "--no-textconv", "--no-renames"];
            args.extend(["--name-only", "-z"]);
            args.extend(against);
            args.push("--");
            args.extend(paths);
            parse::paths(&self.ok(Call::new("diff", args))?)
        };
        let mut edited = BTreeSet::new();
        if !conflicted.is_empty() {
            let left = self.runner.run(Call::new(
                "rev-parse",
                ["--verify", "-q", "AUTO_MERGE^{tree}"],
            ))?;
            let changed = if left.ok() {
                differing(&["AUTO_MERGE"], &conflicted)?
            } else {
                conflicted.iter().map(|&p| p.to_owned()).collect()
            };
            edited.extend(changed.into_iter().filter(|path| {
                let working = self.read_working(path, limits);
                match texts.get(path) {
                    Some(Some(text)) => working.as_deref() != Some(text.as_bytes()),
                    Some(None) => working.is_some(),
                    None => true,
                }
            }));
        }
        let unmerged: BTreeSet<&str> = prepared.iter().map(|p| p.path.as_str()).collect();
        let merged = self.merge_paths()?;
        edited.extend(
            differing(&[], &[])?
                .into_iter()
                .filter(|p| merged.contains(p) && !unmerged.contains(p.as_str())),
        );
        Ok(edited.into_iter().collect())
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
    /// made and fitting the others, every file that is not Leyline's resolved,
    /// no file changed by another program, and the check must pass on the
    /// merged result. Then each file is written and marked
    /// resolved, and the merge is committed ([`GitWorkspace::finish_merge`]).
    /// Returns the new HEAD.
    ///
    /// # Errors
    ///
    /// [`GitError::PlanChanged`], [`GitError::ChoicesMissing`],
    /// [`GitError::ChoicesDoNotFit`], [`GitError::Unresolved`] for a file left to resolve by hand,
    /// [`GitError::EditedElsewhere`], [`GitError::CheckFailed`]. Nothing is written for any of these. A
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
        let Resolved {
            texts,
            missing,
            unfit,
            ..
        } = Self::resolve_all(&prepared, &picks);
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
        if !unfit.is_empty() {
            return Err(GitError::ChoicesDoNotFit { paths: unfit });
        }
        let left: Vec<String> = prepared
            .iter()
            .filter(|p| p.manual.is_some())
            .map(|p| p.path.clone())
            .collect();
        if !left.is_empty() {
            return Err(GitError::Unresolved { paths: left });
        }
        let edited = self.edited_since_merge(&prepared, &texts, limits)?;
        if !edited.is_empty() {
            return Err(GitError::EditedElsewhere { paths: edited });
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
