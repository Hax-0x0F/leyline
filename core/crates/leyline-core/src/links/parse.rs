//! Finding Markdown links in a note's text, outside code (ADR 0018).
//!
//! A small reader of `CommonMark`'s link forms, not a full Markdown parser.
//! It reads blocks line by line to leave out fenced and indented code and
//! to find reference definitions, then reads the inline text of each
//! paragraph for code spans, autolinks and links. Its limits are in
//! `core/docs/note-links.md`.

use std::collections::HashMap;
use std::ops::Range;

use crate::markdown::code_fence;

/// The longest link destination or title read, in bytes. A longer one is
/// not a link, which keeps a hostile note from making each try read far.
const MAX_PART: usize = 2048;

/// The longest reference label, as in `CommonMark`.
const MAX_LABEL: usize = 999;

/// How a link is written.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
#[non_exhaustive]
pub enum LinkForm {
    /// `[text](destination)`.
    Inline,
    /// `![text](destination)`. Leyline never loads it.
    Image,
    /// `[text][label]`, `[label][]` or `[label]`, whose destination is in a
    /// reference definition elsewhere in the note.
    Reference,
    /// A reference definition, `[label]: destination`, on a line of its own.
    Definition,
    /// `<https://example.com>` or `<name@example.com>`.
    Autolink,
}

/// A link as it is written, before its destination is read.
#[derive(Clone, Debug, PartialEq, Eq)]
pub(crate) struct Found {
    pub range: Range<usize>,
    pub destination: Range<usize>,
    pub form: LinkForm,
    /// An autolink to an e-mail address, which has no `mailto:`.
    pub email: bool,
}

/// One line of the text: where it starts, where its text ends, and where
/// the next one starts.
#[derive(Clone, Copy, Debug)]
struct Line {
    start: usize,
    end: usize,
}

fn lines(text: &str) -> Vec<Line> {
    let bytes = text.as_bytes();
    let mut out = Vec::new();
    let mut start = 0;
    let mut i = 0;
    while i < bytes.len() {
        match bytes[i] {
            b'\n' => {
                out.push(Line { start, end: i });
                i += 1;
                start = i;
            }
            b'\r' => {
                out.push(Line { start, end: i });
                i += if bytes.get(i + 1) == Some(&b'\n') {
                    2
                } else {
                    1
                };
                start = i;
            }
            _ => i += 1,
        }
    }
    if start < bytes.len() {
        out.push(Line {
            start,
            end: bytes.len(),
        });
    }
    out
}

/// The column where a line's text starts, with a tab going to the next
/// multiple of 4.
fn indent(line: &str) -> usize {
    let mut column = 0;
    for c in line.chars() {
        match c {
            ' ' => column += 1,
            '\t' => column += 4 - column % 4,
            _ => break,
        }
    }
    column
}

/// The line with up to `columns` columns of indentation removed.
fn dedent(line: &str, columns: usize) -> &str {
    let mut column = 0;
    for (at, c) in line.char_indices() {
        if column >= columns {
            return &line[at..];
        }
        match c {
            ' ' => column += 1,
            '\t' => column += 4 - column % 4,
            _ => return &line[at..],
        }
    }
    ""
}

/// The column where a list item's text starts, if the line starts one:
/// `-`, `+`, `*`, or one to nine digits and `.` or `)`, then one to four
/// spaces.
fn list_item(line: &str) -> Option<usize> {
    let lead = indent(line);
    let rest = line.trim_start_matches([' ', '\t']);
    let marker = if rest.starts_with(['-', '+', '*']) {
        1
    } else {
        let digits = rest.bytes().take_while(u8::is_ascii_digit).count();
        if !(1..=9).contains(&digits) || !rest[digits..].starts_with(['.', ')']) {
            return None;
        }
        digits + 1
    };
    let after = &rest[marker..];
    let spaces = after.bytes().take_while(|b| *b == b' ').count();
    if after.is_empty() {
        return Some(lead + marker + 1);
    }
    if spaces == 0 {
        return None;
    }
    // Five spaces or more: the item's text is indented code, one column in.
    Some(lead + marker + if spaces > 4 { 1 } else { spaces })
}

fn blank(line: &str) -> bool {
    line.bytes().all(|b| b == b' ' || b == b'\t')
}

fn atx_heading(line: &str) -> bool {
    let rest = line.trim_start_matches([' ', '\t']);
    let hashes = rest.bytes().take_while(|b| *b == b'#').count();
    (1..=6).contains(&hashes)
        && rest[hashes..]
            .chars()
            .next()
            .is_none_or(|c| c == ' ' || c == '\t')
}

#[derive(Clone, Copy, PartialEq, Eq)]
enum Previous {
    Start,
    Blank,
    Code,
    Definition,
    Heading,
    Paragraph,
}

/// A reference definition: its label, already normalised, and its
/// destination.
struct Definition {
    label: String,
    found: Found,
}

/// What the block pass found: paragraphs to read for inline links, and
/// reference definitions.
struct Blocks {
    paragraphs: Vec<Range<usize>>,
    definitions: Vec<Definition>,
}

/// Whether `line` closes the fence `(marker, length, base)` opened at the
/// column `base`: the same character, at least as many, and nothing after.
fn closes((marker, length, base): (char, usize, usize), line: &str) -> bool {
    code_fence(dedent(line, base)).is_some_and(|(m, l, info)| {
        m == marker && l >= length && info.is_empty() && indent(line) < base + 4
    })
}

fn blocks(text: &str) -> Blocks {
    let mut paragraphs = Vec::new();
    let mut definitions = Vec::new();
    let mut paragraph: Option<Range<usize>> = None;
    let mut fence: Option<(char, usize, usize)> = None;
    let mut list: Option<usize> = None;
    let mut previous = Previous::Start;
    let mut close = |paragraph: &mut Option<Range<usize>>| {
        if let Some(range) = paragraph.take() {
            paragraphs.push(range);
        }
    };
    for line in lines(text) {
        let content = &text[line.start..line.end];
        if let Some(open) = fence {
            if closes(open, content) {
                fence = None;
            }
            previous = Previous::Code;
            continue;
        }
        if blank(content) {
            close(&mut paragraph);
            previous = Previous::Blank;
            continue;
        }
        let column = indent(content);
        let item = list_item(content);
        // A list ends at a line that is less indented than its items' text
        // and starts no item, after a blank line.
        if let Some(c) = list
            && column < c
            && item.is_none()
            && previous == Previous::Blank
        {
            list = None;
        }
        let base = list.filter(|c| column >= *c).unwrap_or(0);
        let relative = column - base;
        if relative >= 4
            && matches!(
                previous,
                Previous::Start
                    | Previous::Blank
                    | Previous::Code
                    | Previous::Heading
                    | Previous::Definition
            )
        {
            close(&mut paragraph);
            previous = Previous::Code;
            continue;
        }
        if let Some(c) = item {
            list = Some(c);
        }
        // A fence may follow a list marker on the same line.
        let inner = match item {
            Some(c) => dedent(content, c),
            None => dedent(content, base),
        };
        if let Some((marker, length, info)) = code_fence(inner)
            && !(marker == '`' && info.contains('`'))
        {
            close(&mut paragraph);
            fence = Some((marker, length, item.unwrap_or(base)));
            previous = Previous::Code;
            continue;
        }
        if item.is_none()
            && relative <= 3
            && previous != Previous::Paragraph
            && let Some(definition) = definition(text, line, content)
        {
            close(&mut paragraph);
            definitions.push(definition);
            previous = Previous::Definition;
            continue;
        }
        if atx_heading(inner) {
            close(&mut paragraph);
            paragraph = Some(line.start..line.end);
            close(&mut paragraph);
            previous = Previous::Heading;
            continue;
        }
        // A list item starts a new paragraph.
        if item.is_some() {
            close(&mut paragraph);
        }
        match &mut paragraph {
            Some(range) => range.end = line.end,
            None => paragraph = Some(line.start..line.end),
        }
        previous = Previous::Paragraph;
    }
    close(&mut paragraph);
    Blocks {
        paragraphs,
        definitions,
    }
}

/// A label as `CommonMark` compares it: white space collapsed, case
/// ignored.
fn normalise(label: &str) -> String {
    label
        .split_whitespace()
        .collect::<Vec<_>>()
        .join(" ")
        .to_lowercase()
}

/// The end of a label that starts after `[` at `start`: the position of its
/// `]`. A label has no unescaped brackets and at most [`MAX_LABEL`] bytes.
fn label_end(bytes: &[u8], start: usize, end: usize) -> Option<usize> {
    let mut i = start;
    while i < end && i - start <= MAX_LABEL {
        match bytes[i] {
            b'\\' if i + 1 < end && bytes[i + 1].is_ascii_punctuation() => i += 2,
            b'[' => return None,
            b']' => return Some(i),
            _ => i += 1,
        }
    }
    None
}

/// A reference definition on one line: `[label]: destination "title"`.
/// Definitions over several lines are not read.
fn definition(text: &str, line: Line, content: &str) -> Option<Definition> {
    let bytes = text.as_bytes();
    let lead = content.len() - content.trim_start_matches([' ', '\t']).len();
    let open = line.start + lead;
    if bytes.get(open) != Some(&b'[') {
        return None;
    }
    let close = label_end(bytes, open + 1, line.end)?;
    let label = &text[open + 1..close];
    if label.trim().is_empty() || bytes.get(close + 1) != Some(&b':') {
        return None;
    }
    let mut i = skip_spaces(bytes, close + 2, line.end);
    let (destination, after) = destination(bytes, i, line.end)?;
    if destination.is_empty() && bytes.get(i) != Some(&b'<') {
        return None;
    }
    i = skip_spaces(bytes, after, line.end);
    if i < line.end {
        if i == after {
            return None;
        }
        i = title(bytes, i, line.end)?;
        i = skip_spaces(bytes, i, line.end);
        if i < line.end {
            return None;
        }
    }
    Some(Definition {
        label: normalise(label),
        found: Found {
            range: open..line.end,
            destination,
            form: LinkForm::Definition,
            email: false,
        },
    })
}

fn skip_spaces(bytes: &[u8], mut i: usize, end: usize) -> usize {
    while i < end && matches!(bytes[i], b' ' | b'\t') {
        i += 1;
    }
    i
}

/// Spaces and tabs, with at most one line break among them.
fn skip_space_and_break(bytes: &[u8], i: usize, end: usize) -> usize {
    let mut i = skip_spaces(bytes, i, end);
    if i < end && bytes[i] == b'\r' {
        i += 1;
    }
    if i < end && bytes[i] == b'\n' {
        i += 1;
    }
    skip_spaces(bytes, i, end)
}

/// A link destination starting at `i`: `<…>` without a line break or `<`,
/// or text without spaces or control characters whose parentheses are
/// balanced. Returns the destination's range, inside any `<>`, and where it
/// ends.
fn destination(bytes: &[u8], i: usize, end: usize) -> Option<(Range<usize>, usize)> {
    if bytes.get(i) == Some(&b'<') {
        let mut j = i + 1;
        while j < end && j - i <= MAX_PART {
            match bytes[j] {
                b'>' => return Some((i + 1..j, j + 1)),
                b'\n' | b'\r' | b'<' => return None,
                b'\\' if j + 1 < end && bytes[j + 1].is_ascii_punctuation() => j += 2,
                _ => j += 1,
            }
        }
        return None;
    }
    let mut j = i;
    let mut depth = 0usize;
    while j < end && j - i <= MAX_PART {
        match bytes[j] {
            c if c <= b' ' || c == 0x7f => break,
            b'\\' if j + 1 < end && bytes[j + 1].is_ascii_punctuation() => {
                j += 2;
                continue;
            }
            b'(' => depth += 1,
            b')' if depth == 0 => break,
            b')' => depth -= 1,
            _ => {}
        }
        j += 1;
    }
    if j - i > MAX_PART || depth != 0 {
        return None;
    }
    Some((i..j, j))
}

/// A link title starting at `i`, in `"…"`, `'…'` or `(…)`, which may span
/// lines but not a blank line. Returns where it ends.
fn title(bytes: &[u8], i: usize, end: usize) -> Option<usize> {
    let closer = match bytes.get(i)? {
        b'"' => b'"',
        b'\'' => b'\'',
        b'(' => b')',
        _ => return None,
    };
    let mut j = i + 1;
    let mut line_start = true;
    while j < end && j - i <= MAX_PART {
        let c = bytes[j];
        if c == closer {
            return Some(j + 1);
        }
        match c {
            b'\\' if j + 1 < end && bytes[j + 1].is_ascii_punctuation() => {
                j += 2;
                line_start = false;
                continue;
            }
            b'(' if closer == b')' => return None,
            b'\n' | b'\r' => {
                if line_start {
                    return None;
                }
                line_start = true;
            }
            b' ' | b'\t' => {}
            _ => line_start = false,
        }
        j += 1;
    }
    None
}

/// The rest of an inline link after `]`, starting at `(`: destination,
/// optional title, `)`. Returns the destination's range and the end.
fn inline_tail(bytes: &[u8], open: usize, end: usize) -> Option<(Range<usize>, usize)> {
    if bytes.get(open) != Some(&b'(') {
        return None;
    }
    let mut i = skip_space_and_break(bytes, open + 1, end);
    if bytes.get(i) == Some(&b')') {
        return Some((i..i, i + 1));
    }
    let (dest, after) = destination(bytes, i, end)?;
    i = skip_space_and_break(bytes, after, end);
    if i > after && matches!(bytes.get(i), Some(b'"' | b'\'' | b'(')) {
        i = title(bytes, i, end)?;
        i = skip_space_and_break(bytes, i, end);
    }
    (bytes.get(i) == Some(&b')')).then_some((dest, i + 1))
}

/// An autolink starting at `<`: a scheme of 2 to 32 characters, `:`, and
/// no spaces or `<`; or an e-mail address. Returns the destination and the
/// end.
fn autolink(bytes: &[u8], open: usize, end: usize) -> Option<(Range<usize>, usize, bool)> {
    let start = open + 1;
    let mut close = start;
    while close < end && bytes[close] != b'>' {
        if bytes[close] <= b' ' || bytes[close] == b'<' || close - start > MAX_PART {
            return None;
        }
        close += 1;
    }
    if close >= end {
        return None;
    }
    let inside = &bytes[start..close];
    let scheme = inside.iter().position(|b| *b == b':').filter(|&n| {
        (2..=32).contains(&n)
            && inside[0].is_ascii_alphabetic()
            && inside[..n]
                .iter()
                .all(|b| b.is_ascii_alphanumeric() || matches!(b, b'+' | b'.' | b'-'))
    });
    if scheme.is_some() {
        return Some((start..close, close + 1, false));
    }
    let at = inside.iter().position(|b| *b == b'@')?;
    let local_ok = at > 0
        && inside[..at]
            .iter()
            .all(|b| b.is_ascii_alphanumeric() || b".!#$%&'*+/=?^_`{|}~-".contains(b));
    let domain = &inside[at + 1..];
    let domain_ok = !domain.is_empty()
        && domain
            .iter()
            .all(|b| b.is_ascii_alphanumeric() || matches!(b, b'.' | b'-'))
        && !domain.starts_with(b".")
        && !domain.ends_with(b".");
    (local_ok && domain_ok).then_some((start..close, close + 1, true))
}

/// An opening bracket waiting for its `]`.
struct Opener {
    /// Where the link starts: the `!` of an image, or the `[`.
    start: usize,
    image: bool,
}

/// The brackets waiting for their `]`. A link cannot hold another link, so
/// after a link every `[` below it no longer opens one: `inactive_below`
/// marks them all at once, so a long run of brackets is read in linear
/// time.
#[derive(Default)]
struct Openers {
    stack: Vec<Opener>,
    inactive_below: usize,
}

impl Openers {
    fn push(&mut self, start: usize, image: bool) {
        self.stack.push(Opener { start, image });
    }

    /// The last opener, and whether it still opens a link.
    fn pop(&mut self) -> Option<(Opener, bool)> {
        let opener = self.stack.pop()?;
        let active = opener.image || self.stack.len() >= self.inactive_below;
        self.inactive_below = self.inactive_below.min(self.stack.len());
        Some((opener, active))
    }

    fn deactivate_links(&mut self) {
        self.inactive_below = self.stack.len();
    }
}

/// The inline links of one paragraph.
fn inline(
    text: &str,
    range: Range<usize>,
    definitions: &HashMap<String, Range<usize>>,
    out: &mut Vec<Found>,
) {
    let bytes = text.as_bytes();
    let end = range.end;
    // Code spans: each backtick run and the next run of the same length.
    let mut runs: HashMap<usize, Vec<usize>> = HashMap::new();
    let mut i = range.start;
    while i < end {
        if bytes[i] == b'`' {
            let length = bytes[i..end].iter().take_while(|b| **b == b'`').count();
            runs.entry(length).or_default().push(i);
            i += length;
        } else {
            i += 1;
        }
    }
    let closing = |at: usize, length: usize| -> Option<usize> {
        let list = runs.get(&length)?;
        let next = list.partition_point(|p| *p <= at);
        list.get(next).copied()
    };
    let mut openers = Openers::default();
    let mut i = range.start;
    while i < end {
        match bytes[i] {
            b'\\' if i + 1 < end && bytes[i + 1].is_ascii_punctuation() => {
                i += 2;
                // An escaped backtick makes the rest of its run plain text.
                while i < end && bytes[i - 1] == b'`' && bytes[i] == b'`' {
                    i += 1;
                }
            }
            b'`' => {
                let length = bytes[i..end].iter().take_while(|b| **b == b'`').count();
                i = match closing(i, length) {
                    Some(close) => close + length,
                    None => i + length,
                };
            }
            b'<' => match autolink(bytes, i, end) {
                Some((destination, after, email)) => {
                    out.push(Found {
                        range: i..after,
                        destination,
                        form: LinkForm::Autolink,
                        email,
                    });
                    i = after;
                }
                None => i += 1,
            },
            b'!' if bytes.get(i + 1) == Some(&b'[') && i + 1 < end => {
                openers.push(i, true);
                i += 2;
            }
            b'[' => {
                openers.push(i, false);
                i += 1;
            }
            b']' => {
                i = close_bracket(text, i, end, &mut openers, definitions, out);
            }
            _ => i += 1,
        }
    }
}

/// The destination of the definition of `label`. A label longer than
/// [`MAX_LABEL`] is never one, and is not normalised, which would take long
/// on a long text.
fn lookup<'a>(
    definitions: &'a HashMap<String, Range<usize>>,
    label: &str,
) -> Option<&'a Range<usize>> {
    if definitions.is_empty() || label.len() > MAX_LABEL {
        return None;
    }
    definitions.get(&normalise(label))
}

/// Reads what follows a `]` at `at`, and returns where to go on.
fn close_bracket(
    text: &str,
    at: usize,
    end: usize,
    openers: &mut Openers,
    definitions: &HashMap<String, Range<usize>>,
    out: &mut Vec<Found>,
) -> usize {
    let bytes = text.as_bytes();
    let Some((opener, active)) = openers.pop() else {
        return at + 1;
    };
    if !active {
        return at + 1;
    }
    let text_start = opener.start + if opener.image { 2 } else { 1 };
    let mut push = |range: Range<usize>, destination: Range<usize>, form: LinkForm| {
        out.push(Found {
            range,
            destination,
            form,
            email: false,
        });
    };
    let mut found = None;
    if let Some((destination, after)) = inline_tail(bytes, at + 1, end) {
        let form = if opener.image {
            LinkForm::Image
        } else {
            LinkForm::Inline
        };
        push(opener.start..after, destination, form);
        found = Some(after);
    } else if bytes.get(at + 1) == Some(&b'[') {
        if let Some(close) = label_end(bytes, at + 2, end) {
            let label = if close == at + 2 {
                &text[text_start..at]
            } else {
                &text[at + 2..close]
            };
            if let Some(destination) = lookup(definitions, label) {
                push(
                    opener.start..close + 1,
                    destination.clone(),
                    LinkForm::Reference,
                );
                found = Some(close + 1);
            }
        }
    } else if text_start < at
        && let Some(destination) = lookup(definitions, &text[text_start..at])
    {
        push(
            opener.start..at + 1,
            destination.clone(),
            LinkForm::Reference,
        );
        found = Some(at + 1);
    }
    match found {
        Some(after) => {
            // A link cannot hold another link, so the brackets before it
            // no longer open one. An image can hold a link.
            if !opener.image {
                openers.deactivate_links();
            }
            after
        }
        None => at + 1,
    }
}

/// Every link in `text`, in the order they start.
pub(crate) fn find(text: &str) -> Vec<Found> {
    let blocks = blocks(text);
    let mut definitions: HashMap<String, Range<usize>> = HashMap::new();
    for d in &blocks.definitions {
        // The first definition of a label counts.
        definitions
            .entry(d.label.clone())
            .or_insert_with(|| d.found.destination.clone());
    }
    let mut out: Vec<Found> = blocks.definitions.into_iter().map(|d| d.found).collect();
    for paragraph in blocks.paragraphs {
        inline(text, paragraph, &definitions, &mut out);
    }
    out.sort_by_key(|f| (f.range.start, f.range.end));
    out
}
