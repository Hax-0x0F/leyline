//! Front matter and headings in Markdown files.

/// A Markdown file split into its YAML front matter and its body.
pub(crate) struct Split<'a> {
    pub front: &'a str,
    pub body: &'a str,
    /// The line where the body starts, from 1.
    pub body_line: u32,
}

fn is_fence(line: &str) -> bool {
    line.strip_suffix('\r').unwrap_or(line) == "---"
}

/// Splits off front matter between a first line `---` and the next `---`.
pub(crate) fn front_matter(text: &str) -> Option<Split<'_>> {
    let mut lines = text.split_inclusive('\n');
    let first = lines.next()?;
    if !is_fence(first.strip_suffix('\n').unwrap_or(first)) {
        return None;
    }
    let start = first.len();
    let mut offset = start;
    let mut line_number: u32 = 1;
    for line in lines {
        line_number += 1;
        if is_fence(line.strip_suffix('\n').unwrap_or(line)) {
            return Some(Split {
                front: &text[start..offset],
                body: &text[offset + line.len()..],
                body_line: line_number + 1,
            });
        }
        offset += line.len();
    }
    None
}

/// The level-2 headings (`## `) of a Markdown text, outside code blocks.
pub(crate) fn headings(text: &str) -> Vec<String> {
    let mut fence: Option<&str> = None;
    let mut out = Vec::new();
    for line in markdown_lines(text) {
        let trimmed = line.trim_start();
        for marker in ["```", "~~~"] {
            if trimmed.starts_with(marker) {
                fence = match fence {
                    None => Some(marker),
                    Some(open) if open == marker => None,
                    other => other,
                };
            }
        }
        if fence.is_none()
            && let Some(heading) = line.strip_prefix("## ")
        {
            out.push(heading.trim().trim_end_matches('#').trim().to_owned());
        }
    }
    out
}

/// The column where a line's text starts, with a tab going to the next
/// multiple of 4, as `CommonMark` counts it.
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

/// An opening or closing code fence: its character and length, and the text
/// after it.
pub(crate) fn code_fence(line: &str) -> Option<(char, usize, &str)> {
    if indent(line) > 3 {
        return None;
    }
    let rest = line.trim_start_matches([' ', '\t']);
    let marker = rest.chars().next().filter(|c| *c == '`' || *c == '~')?;
    let length = rest.chars().take_while(|c| *c == marker).count();
    // The marker is one byte, so `length` characters are `length` bytes.
    let after = rest.get(length..)?;
    (length >= 3).then(|| (marker, length, after.trim()))
}

/// The text of an ATX heading after its opening `#`s: without the closing
/// sequence, which is `#`s after a space or tab, or `#`s only.
fn heading_text(rest: &str) -> &str {
    let content = rest.trim_matches([' ', '\t']);
    let before = content.trim_end_matches('#');
    if before.is_empty() {
        before
    } else if before.ends_with([' ', '\t']) {
        before.trim_end_matches([' ', '\t'])
    } else {
        content
    }
}

/// The lines of a text, ended by `\n`, `\r\n` or a bare `\r`, as `CommonMark`
/// reads them.
pub(crate) fn markdown_lines(text: &str) -> impl Iterator<Item = &str> {
    text.split('\n')
        .flat_map(|line| line.strip_suffix('\r').unwrap_or(line).split('\r'))
}

/// The text of the first level-1 ATX heading (`#` and a space), outside
/// fenced code blocks and indented code. `None` if there is none, or only
/// empty ones.
pub(crate) fn title(text: &str) -> Option<&str> {
    let mut open: Option<(char, usize)> = None;
    for line in markdown_lines(text) {
        if let Some((marker, length)) = open {
            // A closing fence has the same character, at least as many, and
            // nothing after it.
            if let Some((m, l, info)) = code_fence(line)
                && m == marker
                && l >= length
                && info.is_empty()
            {
                open = None;
            }
            continue;
        }
        // A backtick fence's text cannot contain a backtick.
        if let Some((marker, length, info)) = code_fence(line)
            && !(marker == '`' && info.contains('`'))
        {
            open = Some((marker, length));
            continue;
        }
        if indent(line) > 3 {
            continue;
        }
        let trimmed = line.trim_start_matches([' ', '\t']);
        if let Some(rest) = trimmed.strip_prefix('#')
            && (rest.is_empty() || rest.starts_with([' ', '\t']))
        {
            let title = heading_text(rest);
            if !title.is_empty() {
                return Some(title);
            }
        }
    }
    None
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn title_is_the_first_level_one_heading() {
        assert_eq!(title("# Title\n\ntext"), Some("Title"));
        assert_eq!(title("intro\n\n# Later #\n"), Some("Later"));
        assert_eq!(title("## Not level one\n"), None);
        assert_eq!(title("#hashtag\n"), None);
        assert_eq!(title("    # indented code\n"), None);
        assert_eq!(title("```\n# in code\n```\n# After"), Some("After"));
        assert_eq!(title("~~~\n```\n# still code\n~~~\n# Out"), Some("Out"));
        assert_eq!(title("#\n# \n"), None);
        // A tab is four columns, so this is indented code, not a heading.
        assert_eq!(title("\t# Tabbed\n# Real"), Some("Real"));
        assert_eq!(title("  \t# Tabbed\n"), None);
        // A fence closes only with as many marks, or more, and nothing after.
        assert_eq!(title("````\n```\n# in code\n````\n# After"), Some("After"));
        assert_eq!(title("```\n``` rust\n# in code"), None);
        // A backtick fence whose text has a backtick is not a fence.
        assert_eq!(title("``` a`b\n# Real"), Some("Real"));
        assert_eq!(title(""), None);
        assert_eq!(title("# Zażółć  #  \n"), Some("Zażółć"));
        // A closing sequence needs a space or tab before it.
        assert_eq!(title("# C#\n"), Some("C#"));
        assert_eq!(title("# a #b\n"), Some("a #b"));
        assert_eq!(title("# F# ##\n"), Some("F#"));
        assert_eq!(title("# ###\n# Real"), Some("Real"));
        assert_eq!(title("#\t Tabbed\t#\t\n"), Some("Tabbed"));
        // A bare CR ends a line, as does CR LF.
        assert_eq!(title("x\r# Title CR\r"), Some("Title CR"));
        assert_eq!(title("x\r\n# Title CRLF\r\nmore"), Some("Title CRLF"));
        assert_eq!(title("```\r# code\r```\r# Out"), Some("Out"));
    }

    #[test]
    fn splits_front_matter() {
        let split = front_matter("---\na: 1\n---\n\n# Title\n").expect("front matter");
        assert_eq!(split.front, "a: 1\n");
        assert_eq!(split.body, "\n# Title\n");
        assert_eq!(split.body_line, 4);
        assert!(front_matter("# No front matter\n").is_none());
        assert!(front_matter("---\na: 1\n").is_none());
        assert_eq!(
            front_matter("---\r\na: 1\r\n---\r\nx").map(|s| s.front),
            Some("a: 1\r\n")
        );
    }

    #[test]
    fn finds_headings_outside_code() {
        let text = "## Steps\n```\n## Not a heading\n```\n## Rollback ##\n### Deeper\n";
        assert_eq!(headings(text), vec!["Steps", "Rollback"]);
        // A file with bare CR line ends has the same headings.
        assert_eq!(
            headings("# T\r\r## Steps\rtext\r## Rollback\r"),
            vec!["Steps", "Rollback"]
        );
    }
}
