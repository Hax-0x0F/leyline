//! Finding and reading links in a note's text, without a workspace.

use super::target::{classify, percent_decode, relative, workspace_path};
use super::*;

const NONE: Vec<&str> = Vec::new();
const ROUTER: &str = "11111111-2222-4333-8444-555555555555";

fn destinations(text: &str) -> Vec<&str> {
    note_links(text)
        .into_iter()
        .map(|l| &text[l.destination])
        .collect()
}

#[test]
fn finds_inline_links_and_images_with_their_ranges() {
    let text = "See [router](../resources/router.yml) and ![map](map.png).\n";
    let links = note_links(text);
    assert_eq!(links.len(), 2);
    assert_eq!(
        &text[links[0].range.clone()],
        "[router](../resources/router.yml)"
    );
    assert_eq!(
        &text[links[0].destination.clone()],
        "../resources/router.yml"
    );
    assert_eq!(links[0].form, LinkForm::Inline);
    assert_eq!(&text[links[1].range.clone()], "![map](map.png)");
    assert_eq!(links[1].form, LinkForm::Image);
}

#[test]
fn reads_titles_angle_brackets_and_balanced_parentheses() {
    assert_eq!(destinations(r#"[a](b.md "Title")"#), vec!["b.md"]);
    assert_eq!(destinations("[a](b.md 'Title')"), vec!["b.md"]);
    assert_eq!(destinations("[a](b.md (Title))"), vec!["b.md"]);
    assert_eq!(destinations("[a](<my note.md>)"), vec!["my note.md"]);
    assert_eq!(destinations("[a](x(1).md)"), vec!["x(1).md"]);
    assert_eq!(destinations("[a](  b.md  )"), vec!["b.md"]);
    // A space ends a destination without brackets, so this is no link.
    assert_eq!(destinations("[a](my note.md)"), NONE);
    assert_eq!(destinations("[a](b.md"), NONE);
    assert_eq!(destinations("[a] (b.md)"), NONE);
    // An empty destination is a link that leads nowhere.
    assert_eq!(note_links("[a]()")[0].target, LinkTarget::Other);
}

#[test]
fn ignores_links_in_code_spans_and_code_blocks() {
    let text = "\
`[a](in-span.md)` and ``[b](`double`.md)``

```
[c](fenced.md)
```

~~~markdown
[d](tilde.md)
~~~

    [e](indented.md)

[f](real.md)
";
    assert_eq!(destinations(text), vec!["real.md"]);
}

#[test]
fn a_fence_ends_only_with_as_many_marks_and_nothing_after_them() {
    let text = "````\n```\n[a](in.md)\n````\n[b](out.md)\n";
    assert_eq!(destinations(text), vec!["out.md"]);
    let open = "```\n[a](in.md)\n``` text\n[b](still-in.md)\n";
    assert_eq!(destinations(open), NONE);
}

#[test]
fn an_unclosed_backtick_is_plain_text() {
    assert_eq!(destinations("a ` b [c](c.md)"), vec!["c.md"]);
    assert_eq!(destinations(r"\`[c](c.md)`"), vec!["c.md"]);
}

#[test]
fn indented_text_in_a_list_is_not_code() {
    let text = "- item\n\n    [a](continued.md)\n\nplain\n\n    [b](code.md)\n";
    assert_eq!(destinations(text), vec!["continued.md"]);
    // Indented lines that continue a paragraph are text too.
    assert_eq!(destinations("para\n    [c](lazy.md)\n"), vec!["lazy.md"]);
}

#[test]
fn a_fence_inside_a_list_item_is_code() {
    let text = "1. step\n\n   ```\n   [a](code.md)\n   ```\n\n   [b](text.md)\n";
    assert_eq!(destinations(text), vec!["text.md"]);
}

#[test]
fn escaped_brackets_are_not_links() {
    assert_eq!(destinations(r"\[a](b.md)"), NONE);
    assert_eq!(destinations(r"[a\]b](c.md)"), vec!["c.md"]);
}

#[test]
fn a_link_cannot_hold_a_link_but_an_image_can() {
    let text = "[outer [inner](inner.md)](outer.md)";
    assert_eq!(destinations(text), vec!["inner.md"]);
    let text = "[![logo](logo.png)](home.md)";
    let mut found = destinations(text);
    found.sort_unstable();
    assert_eq!(found, vec!["home.md", "logo.png"]);
}

#[test]
fn reference_links_share_their_definition() {
    let text = "\
Read [the router][r] and [R][] and [r].

[r]: ../resources/router.yml#id=11111111-2222-4333-8444-555555555555 \"Router\"
";
    let links = note_links(text);
    let forms: Vec<LinkForm> = links.iter().map(|l| l.form).collect();
    assert_eq!(
        forms,
        vec![
            LinkForm::Reference,
            LinkForm::Reference,
            LinkForm::Reference,
            LinkForm::Definition
        ]
    );
    assert!(links.iter().all(|l| l.destination == links[3].destination));
    assert_eq!(links[3].line, 3);
    assert!(matches!(links[0].target, LinkTarget::Object { .. }));
}

#[test]
fn a_reference_without_a_definition_is_text() {
    assert_eq!(note_links("[a][missing] and [b] and - [ ] task"), vec![]);
}

#[test]
fn a_definition_cannot_interrupt_a_paragraph() {
    let text = "para\n[r]: x.md\n\n[r]\n";
    assert_eq!(note_links(text), vec![]);
}

#[test]
fn a_definition_in_code_is_not_one() {
    let text = "```\n[r]: x.md\n```\n\n[r]\n";
    assert_eq!(note_links(text), vec![]);
}

#[test]
fn finds_autolinks() {
    let text = "<https://example.com/a> and <admin@example.com> and <not a link>";
    let links = note_links(text);
    assert_eq!(links.len(), 2);
    assert_eq!(
        links[0].target,
        LinkTarget::Web {
            url: "https://example.com/a".into()
        }
    );
    assert_eq!(
        links[1].target,
        LinkTarget::Mail {
            address: "admin@example.com".into()
        }
    );
    assert!(links.iter().all(|l| l.form == LinkForm::Autolink));
}

#[test]
fn counts_lines_with_every_kind_of_line_break() {
    let text = "a\r\nb\rc\n[x](x.md)\r[y](y.md)";
    let lines: Vec<u32> = note_links(text).iter().map(|l| l.line).collect();
    assert_eq!(lines, vec![4, 5]);
}

#[test]
fn a_link_can_span_lines_of_a_paragraph_but_not_a_blank_line() {
    assert_eq!(destinations("[two\nlines](a.md)"), vec!["a.md"]);
    assert_eq!(destinations("[two\n\nparagraphs](a.md)"), NONE);
}

#[test]
fn keeps_ranges_on_character_boundaries_with_unicode_text() {
    let text = "Zażółć [gęślą](Jaźń%20notatka.md) jaźń";
    let link = &note_links(text)[0];
    assert_eq!(&text[link.range.clone()], "[gęślą](Jaźń%20notatka.md)");
    assert_eq!(
        link.target,
        LinkTarget::Note {
            path: "Jaźń notatka.md".into(),
            fragment: None
        }
    );
}

#[test]
fn classifies_object_links_by_the_id_in_the_fragment() {
    assert_eq!(
        classify(&format!("../resources/router.yml#id={ROUTER}"), false),
        LinkTarget::Object {
            path: "../resources/router.yml".into(),
            id: ROUTER.into(),
            access: None
        }
    );
    assert_eq!(
        classify(&format!("router.yml#id={ROUTER}&access=ssh"), false),
        LinkTarget::Object {
            path: "router.yml".into(),
            id: ROUTER.into(),
            access: Some("ssh".into())
        }
    );
    // Either order; a procedure is Markdown with an id.
    assert!(matches!(
        classify(&format!("p.md#access=web&id={ROUTER}"), false),
        LinkTarget::Object { access: Some(a), .. } if a == "web"
    ));
}

#[test]
fn a_fragment_that_is_not_exactly_an_id_is_not_an_object_link() {
    // Upper case, a short id, another key, a key twice, no id.
    for fragment in [
        "id=11111111-2222-4333-8444-55555555555A",
        "id=1111",
        "id=11111111-2222-4333-8444-555555555555&x=1",
        "id=11111111-2222-4333-8444-555555555555&id=11111111-2222-4333-8444-555555555555",
        "access=ssh",
        "access=SSH&id=11111111-2222-4333-8444-555555555555",
    ] {
        assert_eq!(
            classify(&format!("router.yml#{fragment}"), false),
            LinkTarget::Other,
            "{fragment}"
        );
    }
    assert_eq!(
        classify("a.md#Some heading", false),
        LinkTarget::Note {
            path: "a.md".into(),
            fragment: Some("Some heading".into())
        }
    );
}

#[test]
fn classifies_web_mail_and_other_links() {
    assert!(matches!(
        classify("HTTPS://example.com", false),
        LinkTarget::Web { .. }
    ));
    assert_eq!(
        classify("mailto:ops@example.com", false),
        LinkTarget::Mail {
            address: "ops@example.com".into()
        }
    );
    for other in [
        "ssh://192.0.2.1",
        "file:///etc/hosts",
        "javascript:alert(1)",
        "//example.com/a.md",
        "#heading",
        "a.md?x=1",
        "picture.png",
        "bad%zz.md",
        "nul%00.md",
        "C:\\notes\\a.md",
    ] {
        assert_eq!(classify(other, false), LinkTarget::Other, "{other}");
    }
}

#[test]
fn decodes_percent_escapes_and_backslash_escapes() {
    assert_eq!(percent_decode("a%20b%2Fc"), Some("a b/c".into()));
    assert_eq!(percent_decode("%C5%BC"), Some("ż".into()));
    assert_eq!(percent_decode("%FF"), None);
    assert_eq!(percent_decode("%2"), None);
    assert_eq!(
        classify(r"a\(1\).md", false),
        LinkTarget::Note {
            path: "a(1).md".into(),
            fragment: None
        }
    );
}

#[test]
fn paths_never_leave_the_workspace_folder() {
    let note = "spaces/lab/notes/a.md";
    assert_eq!(
        workspace_path(note, "../resources/r.yml").as_deref(),
        Some("spaces/lab/resources/r.yml")
    );
    assert_eq!(
        workspace_path(note, "./b/../c.md").as_deref(),
        Some("spaces/lab/notes/c.md")
    );
    assert_eq!(
        workspace_path(note, "../../../leyline.yml").as_deref(),
        Some("leyline.yml")
    );
    assert_eq!(workspace_path(note, "../../../../etc/passwd"), None);
    assert_eq!(workspace_path(note, "/etc/passwd"), None);
    assert_eq!(workspace_path(note, "\\etc\\passwd"), None);
}

#[test]
fn writes_relative_destinations_with_escaped_spaces() {
    assert_eq!(
        relative("spaces/lab/notes/a.md", "spaces/lab/notes/Back ups.md"),
        "Back%20ups.md"
    );
    assert_eq!(
        relative("spaces/lab/notes/x/a.md", "spaces/lab/notes/y z/b.md"),
        "../y%20z/b.md"
    );
    assert_eq!(
        relative("spaces/lab/notes/a.md", "spaces/other/notes/b.md"),
        "../../other/notes/b.md"
    );
    // Characters that would end the destination or change its reading.
    assert_eq!(
        relative("n/a.md", "n/50% (old) #2 [x]: a&b.md"),
        "50%25%20%28old%29%20%232%20%5Bx%5D%3A%20a%26b.md"
    );
    // Polish letters stay readable.
    assert_eq!(relative("n/a.md", "n/Zażółć.md"), "Zażółć.md");
}

#[test]
fn a_written_link_reads_back_as_the_same_target() {
    for name in [
        "Back ups.md",
        "50% (old) #2.md",
        "a)b.md",
        "Zażółć jaźń.md",
        "x:y.md",
    ] {
        let destination = note_link("spaces/lab/notes/a.md", &format!("spaces/lab/notes/{name}"));
        let text = markdown_link("text", &destination);
        let links = note_links(&text);
        assert_eq!(links.len(), 1, "{text}");
        assert_eq!(
            links[0].target,
            LinkTarget::Note {
                path: name.into(),
                fragment: None
            },
            "{text}"
        );
    }
    let destination = object_link(
        "spaces/lab/notes/a.md",
        "spaces/lab/resources/core router.yml",
        ROUTER,
        Some("ssh"),
    );
    assert_eq!(
        destination,
        format!("../resources/core%20router.yml#id={ROUTER}&access=ssh")
    );
    assert_eq!(
        note_links(&markdown_link("r", &destination))[0].target,
        LinkTarget::Object {
            path: "../resources/core router.yml".into(),
            id: ROUTER.into(),
            access: Some("ssh".into())
        }
    );
}

#[test]
fn escapes_brackets_and_line_breaks_in_link_text() {
    assert_eq!(
        markdown_link("a [b] \\ c\nd", "x.md"),
        r"[a \[b\] \\ c d](x.md)"
    );
}

#[test]
fn a_hostile_note_is_read_quickly_and_within_the_link_limit() {
    let many = "[a](b.md)".repeat(MAX_LINKS + 10);
    assert_eq!(note_links(&many).len(), MAX_LINKS);
    let start = std::time::Instant::now();
    let brackets = "[".repeat(200_000) + &"]".repeat(200_000);
    assert_eq!(note_links(&brackets), vec![]);
    let opened = "[](".repeat(100_000);
    assert!(note_links(&opened).len() <= 1);
    let ticks = "`a".repeat(200_000);
    assert_eq!(note_links(&ticks), vec![]);
    assert!(start.elapsed().as_secs() < 10, "took {:?}", start.elapsed());
}
