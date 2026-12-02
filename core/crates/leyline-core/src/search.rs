//! A simple search over names, ids, addresses, tags and text.
//!
//! The search reads the fields as written, so it also finds objects in files
//! that have problems. Matching ignores case and Unicode form.

use std::collections::HashSet;

use serde_json::Value;
use unicode_normalization::UnicodeNormalization;

use crate::diagnostic::{Position, readable_path};
use crate::workspace::{Content, Document, ObjectFile, Workspace};

/// One place where the query was found.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Match {
    /// Path relative to the workspace.
    pub file: String,
    /// Line, from 1, if known.
    pub line: Option<u32>,
    /// The space folder, or `None` at the top level.
    pub space: Option<String>,
    /// `resource`, `route` and so on, or `note`. `None` if the file names no
    /// valid kind.
    pub kind: Option<String>,
    /// The id of the object, if it has one.
    pub id: Option<String>,
    /// The name or title of the object, if it has one.
    pub name: Option<String>,
    /// The field, such as `name` or `access[0].host`, or `text` for Markdown.
    pub field: String,
    /// The value or line that matched, shortened if it is long.
    pub text: String,
}

/// The result of a search.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct SearchResults {
    /// Matches in path and line order.
    pub matches: Vec<Match>,
    /// Whether more matches were found than the limit allowed.
    pub truncated: bool,
    /// Whether the query had more than [`MAX_WORDS`] different words, so
    /// nothing was searched and `matches` is empty.
    pub too_many_words: bool,
}

/// The most different words that a query can have. A longer query finds
/// nothing and sets [`SearchResults::too_many_words`].
pub const MAX_WORDS: usize = 32;

/// Fields searched at the top level of an object.
const TOP_FIELDS: [&str; 5] = ["id", "name", "title", "address", "cidr"];
/// Fields searched in each access entry.
/// The protocol is searched so that "pve ssh" finds a resource whose SSH
/// entry has another id (ADR 0020, command palette).
const ACCESS_FIELDS: [&str; 5] = ["id", "label", "protocol", "host", "url"];
const MAX_TEXT: usize = 160;

/// Whether a character is a Unicode `Default_Ignorable_Code_Point`
/// (Unicode 16.0, `DerivedCoreProperties.txt`): it is not shown, such as a
/// zero-width space, a soft hyphen, a byte order mark or a variation
/// selector, so a person cannot see it in a query or in a file.
fn ignorable(c: char) -> bool {
    matches!(
        c,
        '\u{00AD}'
            | '\u{034F}'
            | '\u{061C}'
            | '\u{115F}'..='\u{1160}'
            | '\u{17B4}'..='\u{17B5}'
            | '\u{180B}'..='\u{180F}'
            | '\u{200B}'..='\u{200F}'
            | '\u{202A}'..='\u{202E}'
            | '\u{2060}'..='\u{206F}'
            | '\u{3164}'
            | '\u{FE00}'..='\u{FE0F}'
            | '\u{FEFF}'
            | '\u{FFA0}'
            | '\u{FFF0}'..='\u{FFF8}'
            | '\u{1BCA0}'..='\u{1BCA3}'
            | '\u{1D173}'..='\u{1D17A}'
            | '\u{E0000}'..='\u{E0FFF}'
    )
}

/// The form in which queries and text are compared: without characters that
/// are not shown, in Unicode form NFC, in lower case.
fn fold(text: &str) -> String {
    text.chars()
        .filter(|c| !ignorable(*c))
        .nfc()
        .collect::<String>()
        .to_lowercase()
}

fn shorten(text: &str) -> String {
    let text = text.trim();
    if text.chars().count() > MAX_TEXT {
        let cut: String = text.chars().take(MAX_TEXT).collect();
        format!("{cut}…")
    } else {
        text.to_owned()
    }
}

/// Where a piece of searched text is: a field of an object file, or a line
/// of Markdown.
enum Place<'a> {
    /// A field, by its JSON Pointer.
    Field(String),
    /// A line of Markdown text, from 1, in a procedure (with its object
    /// file) or in a note.
    Line(u32, Option<&'a ObjectFile>),
}

/// One piece of text that the search looks at.
struct Candidate<'a> {
    place: Place<'a>,
    text: &'a str,
}

/// The searchable fields of an object file, in the order they are reported.
fn fields(file: &ObjectFile) -> Vec<Candidate<'_>> {
    let mut candidates = Vec::new();
    for field in TOP_FIELDS {
        if let Some(text) = file.raw.get(field).and_then(Value::as_str) {
            candidates.push(Candidate {
                place: Place::Field(format!("/{field}")),
                text,
            });
        }
    }
    if let Some(tags) = file.raw.get("tags").and_then(Value::as_array) {
        for (index, tag) in tags.iter().enumerate() {
            if let Some(text) = tag.as_str() {
                candidates.push(Candidate {
                    place: Place::Field(format!("/tags/{index}")),
                    text,
                });
            }
        }
    }
    if let Some(access) = file.raw.get("access").and_then(Value::as_array) {
        for (index, entry) in access.iter().enumerate() {
            for field in ACCESS_FIELDS {
                if let Some(text) = entry.get(field).and_then(Value::as_str) {
                    candidates.push(Candidate {
                        place: Place::Field(format!("/access/{index}/{field}")),
                        text,
                    });
                }
            }
        }
    }
    candidates
}

/// The lines of Markdown text, numbered from `first_line`.
fn lines<'a>(
    text: &'a str,
    first_line: u32,
    file: Option<&'a ObjectFile>,
    candidates: &mut Vec<Candidate<'a>>,
) {
    for (offset, line) in crate::markdown::markdown_lines(text).enumerate() {
        let number = first_line.saturating_add(u32::try_from(offset).unwrap_or(u32::MAX));
        candidates.push(Candidate {
            place: Place::Line(number, file),
            text: line,
        });
    }
}

/// The words of a query: folded, split at white space, each once, in the
/// order of their first use. `None` if there are more than [`MAX_WORDS`]
/// different words.
fn words(query: &str) -> Option<Vec<String>> {
    let folded = fold(query);
    let mut seen: HashSet<&str> = HashSet::new();
    let mut words: Vec<String> = Vec::new();
    for word in folded.split_whitespace() {
        if seen.insert(word) {
            if words.len() == MAX_WORDS {
                return None;
            }
            words.push(word.to_owned());
        }
    }
    Some(words)
}

struct Searcher {
    words: Vec<String>,
    limit: usize,
    results: SearchResults,
}

impl Searcher {
    fn push(&mut self, found: Match) -> bool {
        if self.results.matches.len() >= self.limit {
            self.results.truncated = true;
            return false;
        }
        self.results.matches.push(found);
        true
    }

    fn found(document: &Document, candidate: &Candidate<'_>) -> Match {
        match &candidate.place {
            Place::Field(pointer) => {
                let file = document.object_file();
                Match {
                    file: document.path.clone(),
                    line: file
                        .and_then(|f| f.position(pointer))
                        .map(|p: Position| p.line),
                    space: document.space.clone(),
                    kind: file.and_then(|f| f.kind).map(|k| k.as_str().to_owned()),
                    id: file.and_then(ObjectFile::id).map(str::to_owned),
                    name: file.and_then(ObjectFile::name).map(str::to_owned),
                    field: readable_path(pointer),
                    text: shorten(candidate.text),
                }
            }
            Place::Line(number, file) => Match {
                file: document.path.clone(),
                line: Some(*number),
                space: document.space.clone(),
                kind: Some(
                    file.and_then(|f| f.kind)
                        .map_or("note", |k| k.as_str())
                        .to_owned(),
                ),
                id: file.and_then(ObjectFile::id).map(str::to_owned),
                name: file.and_then(ObjectFile::name).map(str::to_owned),
                field: "text".to_owned(),
                text: shorten(candidate.text),
            },
        }
    }

    /// Searches one document. Returns `false` when the limit is reached.
    fn document(&mut self, document: &Document) -> bool {
        let mut candidates = Vec::new();
        match &document.content {
            Content::Object(file) => {
                candidates = fields(file);
                if let Some(body) = &file.body {
                    lines(&body.text, body.first_line, Some(file), &mut candidates);
                }
            }
            Content::Note(text) => lines(text, 1, None, &mut candidates),
            Content::Unreadable => {}
        }
        // Which candidates hold at least one word, and which words were
        // found anywhere in the document.
        let mut seen = vec![false; self.words.len()];
        let mut hits = Vec::new();
        for (position, candidate) in candidates.iter().enumerate() {
            let text = fold(candidate.text);
            let mut any = false;
            for (word, seen) in self.words.iter().zip(seen.iter_mut()) {
                if text.contains(word.as_str()) {
                    *seen = true;
                    any = true;
                }
            }
            if any {
                hits.push(position);
            }
        }
        if !seen.iter().all(|s| *s) {
            return true;
        }
        for position in hits {
            if let Some(candidate) = candidates.get(position)
                && !self.push(Self::found(document, candidate))
            {
                return false;
            }
        }
        true
    }
}

impl Workspace {
    /// Finds the words of `query` in names, ids, addresses, URLs, tags,
    /// notes and the text of procedures. Returns at most `limit` matches.
    ///
    /// The query is split into words at white space. A file matches when
    /// every word is found somewhere in it, in any field or line, ignoring
    /// case and Unicode form; each field or line of that file that holds at
    /// least one of the words is a match. Matches are in path order, and
    /// within a file in field and line order. An empty query finds nothing,
    /// and so does one with more than [`MAX_WORDS`] different words, which
    /// sets [`SearchResults::too_many_words`].
    #[must_use]
    pub fn search(&self, query: &str, limit: usize) -> SearchResults {
        let Some(words) = words(query) else {
            return SearchResults {
                too_many_words: true,
                ..SearchResults::default()
            };
        };
        let mut searcher = Searcher {
            words,
            limit,
            results: SearchResults::default(),
        };
        if searcher.words.is_empty() {
            return searcher.results;
        }
        for document in self.documents() {
            if !searcher.document(document) {
                break;
            }
        }
        searcher.results
    }
}

#[cfg(test)]
mod tests {
    use super::{MAX_WORDS, fold, words};

    fn all(query: &str) -> Vec<String> {
        words(query).expect("not too many words")
    }

    #[test]
    fn a_query_is_split_into_folded_words_each_once() {
        assert_eq!(all("  Router01   LAB\trouter01 lab "), ["router01", "lab"]);
        assert_eq!(all("a\u{3000}b\nc\u{a0}d"), ["a", "b", "c", "d"]);
        assert_eq!(all(""), Vec::<String>::new());
        assert_eq!(all(" \t\n"), Vec::<String>::new());
        // NFD and NFC forms of one word are the same word.
        assert_eq!(all("e\u{301} \u{e9}"), ["\u{e9}"]);
        // Quotes are part of a word: there are no phrases yet.
        assert_eq!(all("\"last handshake\""), ["\"last", "handshake\""]);
    }

    #[test]
    fn characters_that_are_not_shown_are_removed() {
        assert_eq!(fold("\u{200B}Al\u{AD}pha\u{FEFF}"), "alpha");
        assert_eq!(fold("a\u{2060}b\u{FE0F}\u{E0041}c"), "abc");
        // Only white space separates words; a zero-width space does not.
        assert_eq!(all("\u{200B}alpha \u{200B}"), ["alpha"]);
        assert_eq!(all("al\u{200B}pha"), ["alpha"]);
        // Visible characters around the ranges stay.
        assert_eq!(
            fold("\u{AC}\u{AE}\u{2070}\u{FE10}"),
            "\u{AC}\u{AE}\u{2070}\u{FE10}"
        );
    }

    #[test]
    fn a_query_has_at_most_the_word_limit() {
        let words_n = |n: usize| {
            (0..n)
                .map(|i| format!("w{i}"))
                .collect::<Vec<_>>()
                .join(" ")
        };
        assert_eq!(all(&words_n(MAX_WORDS)).len(), MAX_WORDS);
        assert_eq!(words(&words_n(MAX_WORDS + 1)), None);
        // Repeated words count once.
        let repeated = format!("{} {}", words_n(MAX_WORDS), words_n(MAX_WORDS));
        assert_eq!(all(&repeated).len(), MAX_WORDS);
    }
}
