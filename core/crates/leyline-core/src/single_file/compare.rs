//! Comparing three versions of a `.leyline` file (ADR 0015, Conflicts): the
//! base (the version last opened or saved here), this computer's version and
//! the version that is on disk now.
//!
//! Objects are compared by id and by top-level field, so a moved object file
//! is still the same object. Markdown is compared by section: the text before
//! the first heading, then each ATX heading (`#` to `######`) with the text up
//! to the next one, outside fenced code. Any other file is compared by its
//! bytes. Every file in the archive is compared, including files that are not
//! read as documents.
//!
//! This only finds the differences and says which need a person's choice. It
//! never combines them: the person reviews the result before it is saved.

use std::collections::{BTreeMap, BTreeSet};

use serde_json::Value;

use crate::archive::ArchiveSource;
use crate::limits::Limits;
use crate::source::{EntryKind, Source};
use crate::workspace::{Content, Workspace};

/// The differences between three versions of a `.leyline` file.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Comparison {
    /// Whether a base was known. Without one, every difference needs a
    /// choice.
    pub with_base: bool,
    /// Each place that differs, in a stable order.
    pub differences: Vec<Difference>,
}

impl Comparison {
    /// Whether any difference needs a person's choice.
    #[must_use]
    pub fn needs_choice(&self) -> bool {
        self.differences
            .iter()
            .any(|d| matches!(d.outcome, ChangedBy::Conflict(_)))
    }

    /// The differences that need a choice.
    pub fn conflicts(&self) -> impl Iterator<Item = &Difference> {
        self.differences
            .iter()
            .filter(|d| matches!(d.outcome, ChangedBy::Conflict(_)))
    }
}

/// One place that differs.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Difference {
    /// Where.
    pub place: DiffPlace,
    /// Which side changed it, or why it needs a choice.
    pub outcome: ChangedBy,
}

/// Where a difference is.
#[derive(Clone, Debug, PartialEq, Eq, PartialOrd, Ord)]
#[non_exhaustive]
pub enum DiffPlace {
    /// A whole object: added, deleted, or compared whole without a base.
    Object {
        /// Its id.
        id: String,
    },
    /// One top-level field of an object. `(file)` is the object's path,
    /// for an object file that was moved or renamed.
    Field {
        /// The object's id.
        id: String,
        /// The field, or `(file)`, or `(body) <heading>` for a section of a
        /// procedure's text.
        field: String,
    },
    /// A whole note: added, deleted, or compared whole without a base.
    Note {
        /// Its path.
        path: String,
    },
    /// One section of a note, by its heading line (`""` for the text before
    /// the first heading). A heading that appears more than once is counted:
    /// `## Steps (2)`.
    Section {
        /// The note's path.
        path: String,
        /// The heading line.
        heading: String,
    },
    /// Any other file, by its bytes.
    File {
        /// Its path.
        path: String,
    },
}

/// Which side changed a place.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[non_exhaustive]
pub enum ChangedBy {
    /// Only this computer's version changed it.
    Mine,
    /// Only the version on disk changed it.
    Theirs,
    /// Both changed it in the same way.
    Both,
    /// It needs a person's choice.
    Conflict(ChoiceNeeded),
}

/// Why a difference needs a choice.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[non_exhaustive]
pub enum ChoiceNeeded {
    /// Both versions changed it differently.
    Both,
    /// One version deleted it and the other changed it.
    DeletedAndChanged,
    /// There is no base, so it is not known which version changed it.
    NoBase,
}

/// What one version holds, by unit.
#[derive(Default)]
struct Side {
    /// Objects by id: each field as JSON text.
    objects: BTreeMap<String, BTreeMap<String, String>>,
    /// Notes by path: each section's text by its key.
    notes: BTreeMap<String, BTreeMap<String, String>>,
    /// Other files by path.
    files: BTreeMap<String, Vec<u8>>,
    /// The bytes of each object (by id) and note (by path), so that a
    /// change that no field or section shows, such as a YAML comment or
    /// spaces at the end of a section, is still found.
    raw: BTreeMap<String, Vec<u8>>,
}

/// Every regular file of a source, by path, in a stable order.
fn all_files(source: &dyn Source) -> Vec<String> {
    let mut out = Vec::new();
    let mut folders = vec![String::new()];
    while let Some(folder) = folders.pop() {
        let Ok(entries) = source.list(&folder) else {
            continue;
        };
        for entry in entries {
            let path = if folder.is_empty() {
                entry.name
            } else {
                format!("{folder}/{}", entry.name)
            };
            match entry.kind {
                EntryKind::File => out.push(path),
                EntryKind::Folder => folders.push(path),
                _ => {}
            }
        }
    }
    out.sort();
    out
}

impl Side {
    fn read(source: &dyn Source, limits: &Limits) -> Side {
        let workspace = Workspace::read(source, limits);
        let mut side = Side::default();
        let mut covered = BTreeSet::new();
        for document in workspace.documents() {
            match &document.content {
                Content::Object(file) => {
                    let Some(id) = file.id() else { continue };
                    if side.objects.contains_key(id) {
                        // A second object with the same id: compared as a
                        // file, by path.
                        continue;
                    }
                    let mut fields: BTreeMap<String, String> = match &file.raw {
                        Value::Object(map) => map
                            .iter()
                            .map(|(k, v)| (k.clone(), v.to_string()))
                            .collect(),
                        other => BTreeMap::from([(String::new(), other.to_string())]),
                    };
                    fields.insert("(file)".into(), document.path.clone());
                    if let Some(body) = &file.body {
                        for (heading, text) in sections(&body.text) {
                            fields.insert(format!("(body) {heading}"), text);
                        }
                    }
                    if let Ok(bytes) = source.read(&document.path, u64::MAX) {
                        side.raw.insert(id.to_owned(), bytes);
                    }
                    side.objects.insert(id.to_owned(), fields);
                    covered.insert(document.path.clone());
                }
                Content::Note(text) => {
                    side.notes
                        .insert(document.path.clone(), sections(text).into_iter().collect());
                    if let Ok(bytes) = source.read(&document.path, u64::MAX) {
                        side.raw.insert(document.path.clone(), bytes);
                    }
                    covered.insert(document.path.clone());
                }
                Content::Unreadable => {}
            }
        }
        for path in all_files(source) {
            if !covered.contains(&path)
                && let Ok(bytes) = source.read(&path, u64::MAX)
            {
                side.files.insert(path, bytes);
            }
        }
        side
    }
}

/// The units of one version: each object's fields by id, and each note's
/// sections by path, as the comparison reads them. A merge reads a text it
/// composed with this, to check that it holds exactly the values that were
/// chosen.
#[cfg(feature = "git")]
pub(crate) struct Units {
    /// Objects by id: each field (or `(body) <heading>`) as JSON text.
    pub objects: BTreeMap<String, BTreeMap<String, String>>,
    /// Notes by path: each section's text by its key.
    pub notes: BTreeMap<String, BTreeMap<String, String>>,
}

/// Reads the units of one version.
#[cfg(feature = "git")]
pub(crate) fn read_units(source: &dyn Source, limits: &Limits) -> Units {
    let side = Side::read(source, limits);
    Units {
        objects: side.objects,
        notes: side.notes,
    }
}

/// Splits Markdown into sections by ATX headings outside fenced code, for
/// comparing: blank lines at the end of a section are not part of it.
pub(crate) fn sections(text: &str) -> Vec<(String, String)> {
    let mut out = sections_raw(text);
    // Blank lines at the end of a section move to the one before when a
    // section is added after it; they are not a change of that section.
    // docs/findings/single-file.md#comparing-by-field-and-section-misses-changes-that-only-the-bytes-show
    for (_, text) in &mut out {
        text.truncate(text.trim_end().len());
    }
    out
}

/// The same sections with their text exactly as written, so that joining
/// them gives the text back. A merge uses it to build a file from the
/// sections of two versions.
pub(crate) fn sections_raw(text: &str) -> Vec<(String, String)> {
    let mut out: Vec<(String, String)> = vec![(String::new(), String::new())];
    let mut seen: BTreeMap<String, usize> = BTreeMap::new();
    let mut fence: Option<(char, usize)> = None;
    for line in text.split_inclusive('\n') {
        let trimmed = line.trim_start_matches(' ');
        let indent = line.len() - trimmed.len();
        if indent < 4 {
            let marker = trimmed.chars().next().filter(|c| *c == '`' || *c == '~');
            if let Some(c) = marker {
                let run = trimmed.chars().take_while(|x| *x == c).count();
                if run >= 3 {
                    match fence {
                        None => fence = Some((c, run)),
                        Some((open, len))
                            if open == c && run >= len && trimmed[run..].trim().is_empty() =>
                        {
                            fence = None;
                        }
                        Some(_) => {}
                    }
                }
            }
        }
        let hashes = trimmed.chars().take_while(|c| *c == '#').count();
        let heading = fence.is_none()
            && indent < 4
            && (1..=6).contains(&hashes)
            && trimmed[hashes..].starts_with([' ', '\t', '\n', '\r']);
        if heading
            || (fence.is_none()
                && indent < 4
                && (1..=6).contains(&hashes)
                && trimmed.len() == hashes)
        {
            let mut key = trimmed.trim_end().to_owned();
            let count = seen.entry(key.clone()).or_insert(0);
            *count += 1;
            if *count > 1 {
                key = format!("{key} ({count})");
            }
            out.push((key, line.to_owned()));
        } else if let Some(last) = out.last_mut() {
            last.1.push_str(line);
        }
    }
    out.retain(|(key, text)| !(key.is_empty() && text.is_empty()));
    out
}

/// The outcome of one value that is in any of three versions.
fn three<T: PartialEq>(
    base: Option<&T>,
    mine: Option<&T>,
    theirs: Option<&T>,
) -> Option<ChangedBy> {
    if mine == theirs {
        return (mine != base).then_some(ChangedBy::Both);
    }
    if mine == base {
        return Some(ChangedBy::Theirs);
    }
    if theirs == base {
        return Some(ChangedBy::Mine);
    }
    Some(ChangedBy::Conflict(if mine.is_none() || theirs.is_none() {
        ChoiceNeeded::DeletedAndChanged
    } else {
        ChoiceNeeded::Both
    }))
}

/// The same rule for one block of a text exactly as written: a field with its
/// comments, or a section. A merge uses it next to the comparison of values,
/// so that a change that no value shows, such as a YAML comment, is never
/// dropped. Blank lines at the end of a block are not a change of it when
/// both sides differ from the base: they move to the block before when one
/// is added after it.
#[cfg(feature = "git")]
pub(crate) fn block_change(
    base: Option<&str>,
    mine: Option<&str>,
    theirs: Option<&str>,
) -> Option<ChangedBy> {
    match three(base.as_ref(), mine.as_ref(), theirs.as_ref()) {
        Some(ChangedBy::Conflict(_)) => {
            let [base, mine, theirs] =
                [base, mine, theirs].map(|block| block.map(without_blank_end));
            // Only blank lines differ from the base on both sides: either.
            three(base.as_ref(), mine.as_ref(), theirs.as_ref()).or(Some(ChangedBy::Both))
        }
        outcome => outcome,
    }
}

/// A block without the blank lines at its end and its last line break.
#[cfg(feature = "git")]
pub(crate) fn without_blank_end(block: &str) -> &str {
    let blank: usize = block
        .split_inclusive('\n')
        .rev()
        .take_while(|line| line.trim().is_empty())
        .map(str::len)
        .sum();
    block[..block.len() - blank].trim_end_matches(['\n', '\r'])
}

/// Compares the parts of one unit (fields of an object, sections of a
/// note) that is in at least one version.
fn units<'a, F>(
    [base, mine, theirs]: [Option<&'a BTreeMap<String, String>>; 3],
    raw: [Option<&'a Vec<u8>>; 3],
    whole: DiffPlace,
    part: F,
    out: &mut Vec<Difference>,
) where
    F: Fn(&str) -> DiffPlace,
{
    // A unit that is missing on one side and changed on the other is one
    // conflict about the whole unit.
    match three(base, mine, theirs) {
        Some(outcome @ ChangedBy::Conflict(ChoiceNeeded::DeletedAndChanged)) => {
            out.push(Difference {
                place: whole,
                outcome,
            });
            return;
        }
        Some(outcome) if mine.is_none() || theirs.is_none() || base.is_none() && mine == theirs => {
            // Added on both sides with the same parts but other bytes, such
            // as a YAML comment: taking either side would drop the other's
            // bytes, so it needs a choice.
            let [_, raw_mine, raw_theirs] = raw;
            let outcome = if base.is_none() && mine.is_some() && raw_mine != raw_theirs {
                ChangedBy::Conflict(ChoiceNeeded::Both)
            } else {
                outcome
            };
            out.push(Difference {
                place: whole,
                outcome,
            });
            return;
        }
        _ => {}
    }
    let empty = BTreeMap::new();
    let keys: BTreeSet<&String> = [base, mine, theirs]
        .into_iter()
        .flat_map(|m| m.unwrap_or(&empty).keys())
        .collect();
    for key in keys {
        let get = |m: Option<&'a BTreeMap<String, String>>| m.and_then(|m| m.get(key.as_str()));
        match three(get(base), get(mine), get(theirs)) {
            // A unit added on both sides: only the parts that differ.
            Some(ChangedBy::Both) if base.is_none() => {}
            Some(outcome) => out.push(Difference {
                place: part(key),
                outcome,
            }),
            None => {}
        }
    }
    // A side whose bytes changed although none of its parts did, such as a
    // YAML comment: the whole unit, so that no change is ever hidden.
    let [raw_base, raw_mine, raw_theirs] = raw;
    if base.is_none() {
        return;
    }
    let hidden_mine = raw_mine != raw_base && mine == base;
    let hidden_theirs = raw_theirs != raw_base && theirs == base;
    if !(hidden_mine || hidden_theirs) {
        return;
    }
    let outcome = if raw_mine == raw_theirs {
        ChangedBy::Both
    } else if raw_mine != raw_base && raw_theirs != raw_base {
        ChangedBy::Conflict(ChoiceNeeded::Both)
    } else if hidden_mine {
        ChangedBy::Mine
    } else {
        ChangedBy::Theirs
    };
    out.push(Difference {
        place: whole,
        outcome,
    });
}

/// Compares this computer's version with the version on disk, from the base
/// if there is one.
#[must_use]
pub fn compare_versions(
    base: Option<&ArchiveSource>,
    mine: &ArchiveSource,
    theirs: &ArchiveSource,
    limits: &Limits,
) -> Comparison {
    compare_sources(base.map(|b| b as &dyn Source), mine, theirs, limits)
}

/// The same comparison for any three sources. A merge of a git workspace
/// uses it for the base, this computer's and the remote's version of a
/// file (ADR 0033, section 10).
#[must_use]
pub(crate) fn compare_sources(
    base: Option<&dyn Source>,
    mine: &dyn Source,
    theirs: &dyn Source,
    limits: &Limits,
) -> Comparison {
    let (mine, theirs) = (Side::read(mine, limits), Side::read(theirs, limits));
    let mut differences = Vec::new();
    let Some(base) = base else {
        // Without a base, whole units are compared.
        let no_base = ChangedBy::Conflict(ChoiceNeeded::NoBase);
        let ids: BTreeSet<&String> = mine.objects.keys().chain(theirs.objects.keys()).collect();
        for id in ids {
            if mine.raw.get(id) != theirs.raw.get(id)
                || mine.objects.get(id) != theirs.objects.get(id)
            {
                differences.push(Difference {
                    place: DiffPlace::Object { id: id.clone() },
                    outcome: no_base,
                });
            }
        }
        let notes: BTreeSet<&String> = mine.notes.keys().chain(theirs.notes.keys()).collect();
        for path in notes {
            if mine.raw.get(path) != theirs.raw.get(path) {
                differences.push(Difference {
                    place: DiffPlace::Note { path: path.clone() },
                    outcome: no_base,
                });
            }
        }
        let files: BTreeSet<&String> = mine.files.keys().chain(theirs.files.keys()).collect();
        for path in files {
            if mine.files.get(path) != theirs.files.get(path) {
                differences.push(Difference {
                    place: DiffPlace::File { path: path.clone() },
                    outcome: no_base,
                });
            }
        }
        return Comparison {
            with_base: false,
            differences,
        };
    };
    let base = Side::read(base, limits);
    let ids: BTreeSet<&String> = [&base, &mine, &theirs]
        .iter()
        .flat_map(|s| s.objects.keys())
        .collect();
    for id in ids {
        units(
            [
                base.objects.get(id),
                mine.objects.get(id),
                theirs.objects.get(id),
            ],
            [base.raw.get(id), mine.raw.get(id), theirs.raw.get(id)],
            DiffPlace::Object { id: id.clone() },
            |field| DiffPlace::Field {
                id: id.clone(),
                field: field.to_owned(),
            },
            &mut differences,
        );
    }
    let notes: BTreeSet<&String> = [&base, &mine, &theirs]
        .iter()
        .flat_map(|s| s.notes.keys())
        .collect();
    for path in notes {
        units(
            [
                base.notes.get(path),
                mine.notes.get(path),
                theirs.notes.get(path),
            ],
            [base.raw.get(path), mine.raw.get(path), theirs.raw.get(path)],
            DiffPlace::Note { path: path.clone() },
            |heading| DiffPlace::Section {
                path: path.clone(),
                heading: heading.to_owned(),
            },
            &mut differences,
        );
    }
    let files: BTreeSet<&String> = [&base, &mine, &theirs]
        .iter()
        .flat_map(|s| s.files.keys())
        .collect();
    for path in files {
        if let Some(outcome) = three(
            base.files.get(path),
            mine.files.get(path),
            theirs.files.get(path),
        ) {
            differences.push(Difference {
                place: DiffPlace::File { path: path.clone() },
                outcome,
            });
        }
    }
    Comparison {
        with_base: true,
        differences,
    }
}

#[cfg(test)]
mod tests {
    use super::sections;

    #[test]
    fn sections_split_at_headings_outside_code() {
        let text = "intro\n# A\none\n```\n# not a heading\n```\n## B\ntwo\n# A\nagain\n#hashtag\n";
        let keys: Vec<String> = sections(text).into_iter().map(|(k, _)| k).collect();
        assert_eq!(keys, ["", "# A", "## B", "# A (2)"]);
        assert_eq!(sections(text)[1].1, "# A\none\n```\n# not a heading\n```");
        assert_eq!(sections("").len(), 0);
        assert_eq!(sections("# Only\n")[0].0, "# Only");
    }
}
