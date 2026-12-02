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
    for line in text.lines() {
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

#[cfg(test)]
mod tests {
    use super::*;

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
    }
}
