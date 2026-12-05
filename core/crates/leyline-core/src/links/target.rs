//! What a link's destination names, and how a destination is written
//! (ADR 0018). Only text is read here: nothing is opened or followed.

use std::fmt::Write as _;

/// What a link's destination names.
#[derive(Clone, Debug, PartialEq, Eq)]
#[non_exhaustive]
pub enum LinkTarget {
    /// A relative link to an object's file with its id in the fragment:
    /// `../resources/router.yml#id=<uuid>`, optionally with
    /// `&access=<access id>`. Leyline opens the object by its id.
    Object {
        /// The path as written, with `%XX` decoded, relative to the note.
        path: String,
        /// The object's id.
        id: String,
        /// The id of one access entry of a resource.
        access: Option<String>,
    },
    /// A relative link to another note: a path that ends in `.md`, with no
    /// id in its fragment.
    Note {
        /// The path as written, with `%XX` decoded, relative to the note.
        path: String,
        /// The fragment after `#`, as written. Links to headings are not
        /// promised (ADR 0018), so it is kept but not checked.
        fragment: Option<String>,
    },
    /// An `http` or `https` address.
    Web {
        /// The address as written.
        url: String,
    },
    /// A `mailto:` link or an e-mail autolink.
    Mail {
        /// The address, without `mailto:`.
        address: String,
    },
    /// Anything else: another scheme, a link within the note (`#…`), a path
    /// with a query, a file that is not a note, or text that cannot be read
    /// as a path. Leyline does not resolve it.
    Other,
}

/// The destination with `CommonMark`'s backslash escapes removed.
fn unescape(raw: &str) -> String {
    let mut out = String::with_capacity(raw.len());
    let mut chars = raw.chars().peekable();
    while let Some(c) = chars.next() {
        if c == '\\'
            && let Some(&next) = chars.peek()
            && next.is_ascii_punctuation()
        {
            out.push(next);
            chars.next();
        } else {
            out.push(c);
        }
    }
    out
}

/// `%XX` decoded. `None` if a `%` is not followed by two hexadecimal
/// digits, or the result is not UTF-8 or holds a NUL.
pub(crate) fn percent_decode(text: &str) -> Option<String> {
    let bytes = text.as_bytes();
    let mut out = Vec::with_capacity(bytes.len());
    let mut i = 0;
    while i < bytes.len() {
        if bytes[i] == b'%' {
            let hex = text.get(i + 1..i + 3)?;
            out.push(u8::from_str_radix(hex, 16).ok()?);
            i += 3;
        } else {
            out.push(bytes[i]);
            i += 1;
        }
    }
    let decoded = String::from_utf8(out).ok()?;
    (!decoded.contains('\0')).then_some(decoded)
}

/// The scheme of an absolute URI: a letter, then letters, digits, `+`, `.`
/// or `-`, then `:`.
fn scheme(text: &str) -> Option<&str> {
    let colon = text.find(':')?;
    let scheme = &text[..colon];
    let mut chars = scheme.chars();
    (chars.next()?.is_ascii_alphabetic()
        && chars.all(|c| c.is_ascii_alphanumeric() || matches!(c, '+' | '.' | '-')))
    .then_some(scheme)
}

/// Whether `text` is a lowercase UUID, as ids are written (8-4-4-4-12).
pub(crate) fn is_uuid(text: &str) -> bool {
    let bytes = text.as_bytes();
    bytes.len() == 36
        && bytes.iter().enumerate().all(|(i, b)| match i {
            8 | 13 | 18 | 23 => *b == b'-',
            _ => b.is_ascii_digit() || (b'a'..=b'f').contains(b),
        })
}

/// Whether `text` is an access entry's id: a slug of lowercase letters,
/// digits and `-`, as the schema has it.
pub(crate) fn is_access_id(text: &str) -> bool {
    let bytes = text.as_bytes();
    (1..=63).contains(&bytes.len())
        && bytes[0] != b'-'
        && bytes
            .iter()
            .all(|b| b.is_ascii_digit() || b.is_ascii_lowercase() || *b == b'-')
}

/// The id and access id of a fragment `id=<uuid>` or
/// `id=<uuid>&access=<access id>`, in either order. Any other key, or a key
/// twice, means it is not an id fragment.
fn id_fragment(fragment: &str) -> Option<(String, Option<String>)> {
    let mut id = None;
    let mut access = None;
    for pair in fragment.split('&') {
        let (key, value) = pair.split_once('=')?;
        let slot = match key {
            "id" if is_uuid(value) => &mut id,
            "access" if is_access_id(value) => &mut access,
            _ => return None,
        };
        if slot.replace(value.to_owned()).is_some() {
            return None;
        }
    }
    Some((id?, access))
}

/// Reads a destination as written in the note.
pub(crate) fn classify(raw: &str, email: bool) -> LinkTarget {
    if email {
        return LinkTarget::Mail {
            address: raw.to_owned(),
        };
    }
    let text = unescape(raw);
    if let Some(scheme) = scheme(&text) {
        return match scheme.to_ascii_lowercase().as_str() {
            "http" | "https" => LinkTarget::Web { url: text },
            "mailto" => LinkTarget::Mail {
                address: text[scheme.len() + 1..].to_owned(),
            },
            _ => LinkTarget::Other,
        };
    }
    if text.starts_with("//") {
        return LinkTarget::Other;
    }
    let (path, fragment) = match text.split_once('#') {
        Some((path, fragment)) => (path, Some(fragment)),
        None => (text.as_str(), None),
    };
    if path.contains('?') {
        return LinkTarget::Other;
    }
    let Some(path) = percent_decode(path) else {
        return LinkTarget::Other;
    };
    if let Some((id, access)) = fragment.and_then(id_fragment) {
        return LinkTarget::Object { path, id, access };
    }
    // The layout reads only `.md` in this case, so `.MD` is not a note.
    #[allow(
        clippy::case_sensitive_file_extension_comparisons,
        reason = "the layout reads only lowercase .md"
    )]
    if path.ends_with(".md") {
        return LinkTarget::Note {
            path,
            fragment: fragment.map(str::to_owned),
        };
    }
    LinkTarget::Other
}

/// The path in the workspace that `relative`, written in the note at
/// `note`, leads to. `None` if it leaves the workspace folder: an absolute
/// path, or `..` past the top. Nothing on disk is looked at.
pub(crate) fn workspace_path(note: &str, relative: &str) -> Option<String> {
    if relative.starts_with('/') || relative.starts_with('\\') {
        return None;
    }
    let mut parts: Vec<&str> = note.split('/').collect();
    parts.pop();
    for part in relative.split('/') {
        match part {
            "" | "." => {}
            ".." => {
                parts.pop()?;
            }
            other => parts.push(other),
        }
    }
    Some(parts.join("/"))
}

/// One part of a path as a link writes it: a space as `%20`, and `%XX` for
/// characters that would end the destination or change how it is read.
/// Other characters, Polish letters among them, stay as they are.
fn encode_part(part: &str) -> String {
    let mut out = String::with_capacity(part.len());
    for c in part.chars() {
        if c.is_control() || c.is_whitespace() || "%#?()<>[]\\`\"':&".contains(c) {
            let mut buffer = [0u8; 4];
            for byte in c.encode_utf8(&mut buffer).bytes() {
                let _ = write!(out, "%{byte:02X}");
            }
        } else {
            out.push(c);
        }
    }
    out
}

/// The relative destination from the note at `from` to the file at `to`,
/// both paths in the workspace, with each part encoded.
pub(crate) fn relative(from: &str, to: &str) -> String {
    let mut from_dir: Vec<&str> = from.split('/').collect();
    from_dir.pop();
    let to_parts: Vec<&str> = to.split('/').collect();
    let (to_dir, _) = to_parts.split_at(to_parts.len().saturating_sub(1));
    let common = from_dir
        .iter()
        .zip(to_dir)
        .take_while(|(a, b)| a == b)
        .count();
    let mut out: Vec<String> = Vec::new();
    out.extend(std::iter::repeat_n(
        "..".to_owned(),
        from_dir.len() - common,
    ));
    out.extend(to_parts[common..].iter().map(|p| encode_part(p)));
    out.join("/")
}

/// The destination of a link from the note at `from` to the note at `to`,
/// both paths in the workspace: `../other%20folder/Backups.md`.
#[must_use]
pub fn note_link(from: &str, to: &str) -> String {
    relative(from, to)
}

/// The destination of a link from the note at `from` to the object whose
/// file is at `object_path` and whose id is `id`, and to one of its access
/// entries if `access` is given: `../resources/router.yml#id=<id>`.
#[must_use]
pub fn object_link(from: &str, object_path: &str, id: &str, access: Option<&str>) -> String {
    let mut out = relative(from, object_path);
    out.push_str("#id=");
    out.push_str(id);
    if let Some(access) = access {
        out.push_str("&access=");
        out.push_str(access);
    }
    out
}

/// A whole Markdown link, `[text](destination)`, with `\`, `[` and `]` in
/// the text escaped and line breaks in it made spaces. The destination is
/// used as it is: make it with [`note_link`] or [`object_link`].
#[must_use]
pub fn markdown_link(text: &str, destination: &str) -> String {
    let mut out = String::with_capacity(text.len() + destination.len() + 4);
    out.push('[');
    for c in text.chars() {
        match c {
            '\\' | '[' | ']' => {
                out.push('\\');
                out.push(c);
            }
            '\n' | '\r' => out.push(' '),
            other => out.push(other),
        }
    }
    out.push_str("](");
    out.push_str(destination);
    out.push(')');
    out
}
