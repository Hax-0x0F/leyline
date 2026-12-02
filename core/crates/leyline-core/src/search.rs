//! A simple search over names, ids, addresses, tags and text.
//!
//! The search reads the fields as written, so it also finds objects in files
//! that have problems. Matching ignores case and Unicode form.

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
}

/// Fields searched at the top level of an object.
const TOP_FIELDS: [&str; 5] = ["id", "name", "title", "address", "cidr"];
/// Fields searched in each access entry.
const ACCESS_FIELDS: [&str; 4] = ["id", "label", "host", "url"];
const MAX_TEXT: usize = 160;

fn fold(text: &str) -> String {
    text.nfc().collect::<String>().to_lowercase()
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

struct Searcher {
    query: String,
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

    fn object(&mut self, document: &Document, file: &ObjectFile) -> bool {
        let base = |pointer: &str, text: &str| Match {
            file: document.path.clone(),
            line: file.position(pointer).map(|p: Position| p.line),
            space: document.space.clone(),
            kind: file.kind.map(|k| k.as_str().to_owned()),
            id: file.id().map(str::to_owned),
            name: file.name().map(str::to_owned),
            field: readable_path(pointer),
            text: shorten(text),
        };
        let mut candidates: Vec<(String, &str)> = Vec::new();
        for field in TOP_FIELDS {
            if let Some(text) = file.raw.get(field).and_then(Value::as_str) {
                candidates.push((format!("/{field}"), text));
            }
        }
        if let Some(tags) = file.raw.get("tags").and_then(Value::as_array) {
            for (index, tag) in tags.iter().enumerate() {
                if let Some(text) = tag.as_str() {
                    candidates.push((format!("/tags/{index}"), text));
                }
            }
        }
        if let Some(access) = file.raw.get("access").and_then(Value::as_array) {
            for (index, entry) in access.iter().enumerate() {
                for field in ACCESS_FIELDS {
                    if let Some(text) = entry.get(field).and_then(Value::as_str) {
                        candidates.push((format!("/access/{index}/{field}"), text));
                    }
                }
            }
        }
        for (pointer, text) in candidates {
            if fold(text).contains(&self.query) && !self.push(base(&pointer, text)) {
                return false;
            }
        }
        if let Some(body) = &file.body {
            return self.text(document, Some(file), &body.text, body.first_line);
        }
        true
    }

    fn text(
        &mut self,
        document: &Document,
        file: Option<&ObjectFile>,
        text: &str,
        first_line: u32,
    ) -> bool {
        for (offset, line) in text.lines().enumerate() {
            if !fold(line).contains(&self.query) {
                continue;
            }
            let number = first_line.saturating_add(u32::try_from(offset).unwrap_or(u32::MAX));
            let found = Match {
                file: document.path.clone(),
                line: Some(number),
                space: document.space.clone(),
                kind: Some(
                    file.and_then(|f| f.kind)
                        .map_or("note", |k| k.as_str())
                        .to_owned(),
                ),
                id: file.and_then(ObjectFile::id).map(str::to_owned),
                name: file.and_then(ObjectFile::name).map(str::to_owned),
                field: "text".to_owned(),
                text: shorten(line),
            };
            if !self.push(found) {
                return false;
            }
        }
        true
    }
}

impl Workspace {
    /// Finds `query` in names, ids, addresses, URLs, tags, notes and the text
    /// of procedures. Returns at most `limit` matches. An empty query finds
    /// nothing.
    #[must_use]
    pub fn search(&self, query: &str, limit: usize) -> SearchResults {
        let query = fold(query.trim());
        let mut searcher = Searcher {
            query,
            limit,
            results: SearchResults::default(),
        };
        if searcher.query.is_empty() {
            return searcher.results;
        }
        for document in self.documents() {
            let more = match &document.content {
                Content::Object(file) => searcher.object(document, file),
                Content::Note(text) => searcher.text(document, None, text, 1),
                Content::Unreadable => true,
            };
            if !more {
                break;
            }
        }
        searcher.results
    }
}
