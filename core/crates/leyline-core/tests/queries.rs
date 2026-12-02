//! The queries a shell asks of a workspace: documents by path and by space,
//! front pages and titles, procedures and events of a resource, problems by
//! file, and search with several words. Most run on the `queries` fixture,
//! which has duplicate and missing ids, files with errors, unknown files and
//! an event in the wrong space.

use std::path::PathBuf;

use leyline_core::{Limits, ProblemCounts, Workspace};

fn fixture(name: &str) -> Workspace {
    let path = PathBuf::from(env!("CARGO_MANIFEST_DIR"))
        .join("tests/fixtures")
        .join(name);
    Workspace::open(&path, &Limits::default()).expect("open fixture")
}

/// A workspace in a temporary folder with one space and the given files.
fn temp_workspace(files: &[(&str, &str)]) -> (tempfile::TempDir, Workspace) {
    let dir = tempfile::tempdir().expect("temp dir");
    let mut all = vec![
        (
            "leyline.yml",
            "schema: leyline/v0\nkind: workspace\nid: eeeeeeee-0000-4000-8000-0000000000a1\nname: T\n",
        ),
        (
            "spaces/s/space.yml",
            "schema: leyline/v0\nkind: space\nid: eeeeeeee-0000-4000-8000-0000000000a2\nname: S\n",
        ),
    ];
    all.extend_from_slice(files);
    for (path, text) in all {
        let file = dir.path().join(path);
        std::fs::create_dir_all(file.parent().unwrap()).expect("folder");
        std::fs::write(file, text).expect("write");
    }
    let workspace = Workspace::open(dir.path(), &Limits::default()).expect("open");
    (dir, workspace)
}

fn paths<'a>(documents: impl IntoIterator<Item = &'a leyline_core::Document>) -> Vec<&'a str> {
    documents.into_iter().map(|d| d.path.as_str()).collect()
}

const ALPHA: &str = "cccccccc-0000-4000-8000-000000000020";
const BETA: &str = "cccccccc-0000-4000-8000-000000000021";
const DUP: &str = "cccccccc-0000-4000-8000-000000000022";

// --- Documents --------------------------------------------------------------

#[test]
fn a_document_is_found_by_its_exact_path() {
    let workspace = fixture("queries");
    let alpha = workspace
        .document("spaces/s/resources/alpha.yml")
        .expect("alpha");
    assert_eq!(alpha.space.as_deref(), Some("s"));
    assert!(workspace.document("leyline.yml").is_some());
    // Files that were not read, other spellings and folders are not documents.
    for missing in [
        "README.txt",
        "spaces/s/stray.txt",
        "spaces/s/resources/ALPHA.yml",
        "./spaces/s/resources/alpha.yml",
        "/spaces/s/resources/alpha.yml",
        "spaces/s/resources",
        "spaces/s",
        "",
    ] {
        assert!(workspace.document(missing).is_none(), "{missing}");
    }
}

#[test]
fn an_id_finds_a_document_only_when_one_file_has_it() {
    let workspace = fixture("queries");
    assert_eq!(
        workspace.document_with_id(ALPHA).map(|d| d.path.as_str()),
        Some("spaces/s/resources/alpha.yml")
    );
    assert!(workspace.document_with_id(DUP).is_none());
    assert!(
        workspace
            .document_with_id("cccccccc-0000-4000-8000-000000000999")
            .is_none()
    );
    assert!(workspace.document_with_id("").is_none());
}

#[test]
fn a_space_has_its_files_notes_and_procedures() {
    let workspace = fixture("queries");
    assert_eq!(workspace.spaces().collect::<Vec<_>>(), ["s", "t"]);
    assert_eq!(
        workspace.space_file("s").map(|d| d.path.as_str()),
        Some("spaces/s/space.yml")
    );
    assert!(workspace.space_file("missing").is_none());

    let all = paths(workspace.space_documents("t"));
    assert_eq!(
        all,
        [
            "spaces/t/events/other-space.yml",
            "spaces/t/resources/t1.yml",
            "spaces/t/space.yml",
        ]
    );
    // Every document of a space, and only those, in the workspace's order.
    let expected: Vec<&str> = workspace
        .documents()
        .iter()
        .filter(|d| d.space.as_deref() == Some("s"))
        .map(|d| d.path.as_str())
        .collect();
    assert_eq!(paths(workspace.space_documents("s")), expected);
    assert_eq!(workspace.space_documents("nope").count(), 0);
    // A prefix of a folder name is another space.
    assert_eq!(workspace.space_documents("").count(), 0);

    let mut notes = paths(workspace.notes("s"));
    notes.sort_unstable();
    assert_eq!(
        notes,
        [
            "spaces/s/notes/README.md",
            "spaces/s/notes/deep/fenced.md",
            "spaces/s/notes/plain.md",
        ]
    );
    assert_eq!(workspace.notes("t").count(), 0);

    let mut own = paths(workspace.space_procedures("s"));
    own.sort_unstable();
    assert_eq!(
        own,
        [
            "spaces/s/procedures/own-dup.md",
            "spaces/s/procedures/own-generic.md",
            "spaces/s/procedures/own-names.md",
            "spaces/s/procedures/own-platform.md",
        ]
    );
    // Shared procedures include the one with errors.
    let mut shared = paths(workspace.shared_procedures());
    shared.sort_unstable();
    assert_eq!(
        shared,
        [
            "procedures/broken.md",
            "procedures/by-id-copy.md",
            "procedures/by-id.md",
            "procedures/by-platform.md",
            "procedures/no-applies.md",
            "procedures/other-platform.md",
        ]
    );
    assert!(
        workspace
            .shared_procedures()
            .all(leyline_core::Document::is_procedure)
    );
}

// --- Front pages and titles ---------------------------------------------------

#[test]
fn the_front_page_is_notes_readme_of_the_space() {
    let workspace = fixture("queries");
    let front = workspace.front_page("s").expect("front page");
    assert_eq!(front.path, "spaces/s/notes/README.md");
    assert!(front.is_front_page());
    assert!(workspace.front_page("t").is_none());
    assert!(workspace.front_page("nope").is_none());
    let others: Vec<&str> = workspace
        .notes("s")
        .filter(|d| d.is_front_page())
        .map(|d| d.path.as_str())
        .collect();
    assert_eq!(others, ["spaces/s/notes/README.md"]);
    // Only a note can be a front page.
    let alpha = workspace.document("spaces/s/resources/alpha.yml").unwrap();
    assert!(!alpha.is_front_page());
}

#[test]
fn titles_come_from_the_heading_the_name_or_the_file() {
    let workspace = fixture("queries");
    let title = |path: &str| workspace.document(path).expect(path).title().to_owned();
    // A note's first level-1 heading, even after other text.
    assert_eq!(title("spaces/s/notes/README.md"), "Welcome to S");
    // Headings in code do not count.
    assert_eq!(title("spaces/s/notes/deep/fenced.md"), "Fenced title");
    // No heading: the file name without its extension.
    assert_eq!(title("spaces/s/notes/plain.md"), "plain");
    // An object's name, or a procedure's title.
    assert_eq!(title("spaces/s/resources/alpha.yml"), "alpha web");
    assert_eq!(title("procedures/by-platform.md"), "shared for linux");
    // A procedure with errors still has the title as written.
    assert_eq!(title("procedures/broken.md"), "Broken shared");
    assert_eq!(title("spaces/s/space.yml"), "Space S");
    // An empty name is no title: the file name is used instead.
    assert_eq!(title("spaces/s/resources/empty-name.yml"), "empty-name");
}

#[test]
fn an_unreadable_file_is_titled_by_its_name() {
    let dir = tempfile::tempdir().unwrap();
    let root = dir.path();
    std::fs::write(
        root.join("leyline.yml"),
        "schema: leyline/v0\nkind: workspace\nid: cccccccc-0000-4000-8000-000000000001\nname: W\n",
    )
    .unwrap();
    std::fs::create_dir_all(root.join("spaces/x/notes")).unwrap();
    std::fs::create_dir_all(root.join("spaces/x/resources")).unwrap();
    std::fs::write(root.join("spaces/x/notes/README.md"), b"\xff\xfe# Binary").unwrap();
    std::fs::write(root.join("spaces/x/resources/bad.yml"), "a: [").unwrap();
    let workspace = Workspace::open(root, &Limits::default()).unwrap();
    let front = workspace.front_page("x").expect("front page");
    assert_eq!(front.title(), "README");
    assert_eq!(
        workspace
            .document("spaces/x/resources/bad.yml")
            .unwrap()
            .title(),
        "bad"
    );
    // A space with no `space.yml` still has its documents.
    assert!(workspace.space_file("x").is_none());
    assert_eq!(workspace.space_documents("x").count(), 2);
}

// --- Procedures of a resource -------------------------------------------------

#[test]
fn procedures_of_a_resource_name_it_or_its_platform() {
    let workspace = fixture("queries");
    let of = |path: &str| -> Vec<String> {
        let resource = workspace.document(path).expect(path);
        workspace
            .resource_procedures(resource)
            .iter()
            .map(|d| d.path.clone())
            .collect()
    };
    // The space's own first, then shared ones, each in the workspace's order.
    // The broken shared procedure names alpha but never applies: it does not
    // pass the checks of a single file. The copy of `by-id.md` has the same
    // id, an error that only the whole-workspace check finds, so both apply.
    assert_eq!(
        of("spaces/s/resources/alpha.yml"),
        [
            "spaces/s/procedures/own-names.md",
            "spaces/s/procedures/own-platform.md",
            "procedures/by-id-copy.md",
            "procedures/by-id.md",
            "procedures/by-platform.md",
        ]
    );
    assert_eq!(
        of("spaces/s/resources/beta.yml"),
        ["procedures/other-platform.md"]
    );
    // A procedure that names an id which two resources have applies to both,
    // and a duplicate id does not remove a resource's other procedures.
    assert_eq!(
        of("spaces/s/resources/dup-1.yml"),
        [
            "spaces/s/procedures/own-dup.md",
            "spaces/s/procedures/own-platform.md",
            "procedures/by-platform.md"
        ]
    );
    assert_eq!(
        of("spaces/s/resources/dup-2.yml"),
        ["spaces/s/procedures/own-dup.md"]
    );
    // A resource with errors has none, though its platform would match.
    assert_eq!(of("spaces/s/resources/no-id.yml"), Vec::<String>::new());
    // Another space's procedures never apply: t1 runs linux, like alpha, but
    // gets only the shared procedure for linux, not space s's.
    assert_eq!(
        of("spaces/t/resources/t1.yml"),
        ["procedures/by-platform.md"]
    );
    // Only a resource has procedures.
    assert_eq!(of("spaces/s/space.yml"), Vec::<String>::new());
    assert_eq!(of("procedures/by-id.md"), Vec::<String>::new());
}

// --- Events -------------------------------------------------------------------

#[test]
fn events_are_newest_first_and_one_day_in_file_order() {
    let workspace = fixture("queries");
    let summaries = |events: Vec<leyline_core::EventFile<'_>>| -> Vec<String> {
        events.iter().map(|e| e.event.summary.clone()).collect()
    };
    assert_eq!(
        summaries(workspace.resource_events(ALPHA).collect()),
        [
            "Newest",
            // One day: in file order, which is not the order of their ids.
            "Same day, first file",
            "Same day, second file",
            "First",
            // In another space: an error, but still an event that names alpha.
            "From space T",
        ]
    );
    assert_eq!(
        summaries(workspace.resource_events(BETA).collect()),
        ["Beta event"]
    );
    // Events that name an id which two files have.
    assert_eq!(
        summaries(workspace.resource_events(DUP).collect()),
        ["Duplicate resource"]
    );
    assert_eq!(workspace.resource_events("").count(), 0);
    // The event with errors is never listed.
    let all = summaries(workspace.events().collect());
    assert_eq!(all.len(), 7);
    assert_eq!(all.first().map(String::as_str), Some("Beta event"));
    assert!(
        workspace
            .events()
            .all(|e| e.document.path != "spaces/s/events/f-broken.yml")
    );
    assert_eq!(
        summaries(workspace.space_events("t").collect()),
        ["From space T"]
    );
    assert_eq!(workspace.space_events("s").count(), 6);
    // Each event comes with its own file.
    for found in workspace.events() {
        assert_eq!(
            found.document.object_file().and_then(|f| f.id()),
            Some(found.event.id.as_str())
        );
    }
}

// --- Problems by file ---------------------------------------------------------

#[test]
fn problems_are_counted_by_file() {
    let workspace = fixture("queries");
    let report = workspace.check();
    let counts = report.counts_by_file();
    let count = |errors, warnings| ProblemCounts { errors, warnings };
    assert_eq!(counts.file("procedures/broken.md"), count(2, 0));
    assert_eq!(counts.file("spaces/s/resources/dup-1.yml"), count(1, 0));
    assert_eq!(counts.file("spaces/s/stray.txt"), count(0, 1));
    assert_eq!(counts.file("spaces/s/resources/alpha.yml"), count(0, 0));
    assert_eq!(counts.file("no/such/file"), count(0, 0));
    assert_eq!(counts.space("s"), count(9, 1));
    assert_eq!(counts.space("t"), count(1, 0));
    assert_eq!(counts.space("nope"), count(0, 0));
    assert_eq!(counts.outside_spaces(), count(4, 1));
    // Every problem is counted once.
    let total = counts.iter().fold(count(0, 0), |mut sum, (_, c)| {
        sum.errors += c.errors;
        sum.warnings += c.warnings;
        sum
    });
    assert_eq!(total, count(report.errors(), report.warnings()));

    assert_eq!(report.problems_in_file("procedures/broken.md").count(), 2);
    assert_eq!(report.problems_in_space("s").count(), 10);
    assert!(
        report
            .problems_in_space("t")
            .all(|p| p.file.as_deref() == Some("spaces/t/events/other-space.yml"))
    );
}

#[test]
fn problems_without_a_file_are_outside_every_space() {
    let dir = tempfile::tempdir().unwrap();
    let workspace = Workspace::open(dir.path(), &Limits::default()).unwrap();
    let report = workspace.check();
    let counts = report.counts_by_file();
    assert_eq!(counts.outside_spaces().errors, report.errors());
    assert!(counts.outside_spaces().errors > 0);
    assert_eq!(counts.iter().count(), 0);
    assert_eq!(workspace.spaces().count(), 0);
    assert_eq!(workspace.events().count(), 0);
}

#[test]
fn a_refused_archive_answers_every_query_with_nothing() {
    let workspace = Workspace::read_archive(b"not a zip".to_vec(), &Limits::default());
    assert!(workspace.check().refused());
    assert!(workspace.document("leyline.yml").is_none());
    assert_eq!(workspace.spaces().count(), 0);
    assert_eq!(workspace.shared_procedures().count(), 0);
    assert_eq!(workspace.events().count(), 0);
    assert!(workspace.front_page("s").is_none());
    assert_eq!(
        workspace.check().counts_by_file().outside_spaces().errors,
        1
    );
}

// --- Search with several words --------------------------------------------------

fn found(workspace: &Workspace, query: &str) -> Vec<(String, String)> {
    workspace
        .search(query, 200)
        .matches
        .into_iter()
        .map(|m| (m.file, m.field))
        .collect()
}

fn files(workspace: &Workspace, query: &str) -> Vec<String> {
    let mut files: Vec<String> = found(workspace, query)
        .into_iter()
        .map(|(f, _)| f)
        .collect();
    files.dedup();
    files
}

#[test]
fn every_word_must_be_found_in_the_same_file() {
    let workspace = fixture("queries");
    // Words in different fields of one object: name, tag and address.
    assert_eq!(
        found(&workspace, "ALPHA gamma 192.0.2.10"),
        [
            ("spaces/s/resources/alpha.yml".to_owned(), "name".to_owned()),
            (
                "spaces/s/resources/alpha.yml".to_owned(),
                "address".to_owned()
            ),
            (
                "spaces/s/resources/alpha.yml".to_owned(),
                "tags[0]".to_owned()
            ),
        ]
    );
    // Words on different lines of one note.
    assert_eq!(
        found(&workspace, "beta alpha"),
        [
            (
                "spaces/s/notes/deep/fenced.md".to_owned(),
                "text".to_owned()
            ),
            (
                "spaces/s/notes/deep/fenced.md".to_owned(),
                "text".to_owned()
            ),
        ]
    );
    // A word that the file does not have rules it out, even if the others
    // are there.
    assert_eq!(
        found(&workspace, "alpha gamma missingword"),
        Vec::<(String, String)>::new()
    );
    // Words in different files never combine.
    assert_eq!(
        found(&workspace, "uplink gamma"),
        Vec::<(String, String)>::new()
    );
    // Order of the words does not matter.
    assert_eq!(
        found(&workspace, "gamma alpha"),
        found(&workspace, "alpha gamma")
    );
}

#[test]
fn repeated_words_and_extra_space_count_once() {
    let workspace = fixture("queries");
    assert_eq!(
        found(&workspace, "alpha"),
        found(&workspace, "  alpha\tALPHA  alpha\n")
    );
    assert_eq!(
        found(&workspace, "alpha gamma"),
        found(&workspace, "alpha gamma alpha GAMMA")
    );
    // Characters that are not shown, such as a pasted zero-width space or a
    // byte order mark, are ignored.
    assert_eq!(
        found(&workspace, "alpha"),
        found(&workspace, "\u{200B}al\u{AD}pha\u{FEFF}")
    );
    assert_ne!(found(&workspace, "alpha").len(), 0);
}

#[test]
fn one_word_finds_what_it_found_before() {
    let workspace = fixture("queries");
    // Each field and line that holds the word, in path, field and line order.
    let alpha = found(&workspace, "alpha");
    assert_eq!(
        files(&workspace, "alpha"),
        [
            "procedures/by-id-copy.md",
            "procedures/by-id.md",
            "spaces/s/notes/deep/fenced.md",
            "spaces/s/procedures/own-names.md",
            "spaces/s/resources/alpha.yml",
        ]
    );
    assert_eq!(
        alpha
            .iter()
            .filter(|(f, _)| f == "procedures/by-id.md")
            .map(|(_, field)| field.as_str())
            .collect::<Vec<_>>(),
        ["title", "text"]
    );
    // A phrase still finds the field that holds it.
    assert_eq!(
        found(&workspace, "alpha web"),
        [("spaces/s/resources/alpha.yml".to_owned(), "name".to_owned())]
    );
}

#[test]
fn an_empty_query_finds_nothing() {
    let workspace = fixture("queries");
    for query in ["", " ", "\t\n", "\u{3000}"] {
        assert_eq!(
            workspace.search(query, 200),
            leyline_core::SearchResults::default(),
            "{query:?}"
        );
    }
}

#[test]
fn a_query_has_at_most_32_different_words() {
    let workspace = fixture("queries");
    assert_eq!(leyline_core::MAX_WORDS, 32);
    // One very long word finds nothing, and does not fail.
    let long = "a".repeat(100_000);
    let results = workspace.search(&long, 200);
    assert_eq!(results.matches.len(), 0);
    assert!(!results.too_many_words);
    // A word repeated many times is one word.
    let mut many = String::new();
    for _ in 0..5_000 {
        many.push_str("alpha gamma ");
    }
    assert_eq!(found(&workspace, &many), found(&workspace, "alpha gamma"));
    let limited = workspace.search(&many, 1);
    assert_eq!(limited.matches.len(), 1);
    assert!(limited.truncated);
    assert!(!limited.too_many_words);
    // 32 different words are searched; alpha.yml has none of the fillers.
    let words = |n: usize| -> String {
        let mut query = String::from("alpha");
        for i in 1..n {
            query.push_str(" w");
            query.push_str(&i.to_string());
        }
        query
    };
    let at_limit = workspace.search(&words(32), 200);
    assert!(!at_limit.too_many_words);
    assert_eq!(at_limit.matches.len(), 0);
    // A note that has all 32 words is found: the limit searches every one.
    let (_dir, temp) = temp_workspace(&[(
        "spaces/s/notes/words.md",
        &format!(
            "# Words\n\n{}\n",
            words(32).split(' ').rev().collect::<Vec<_>>().join(" ")
        ),
    )]);
    let found = temp.search(&words(32), 200);
    assert!(!found.too_many_words);
    assert_eq!(found.matches.len(), 1);
    assert_eq!(found.matches[0].file, "spaces/s/notes/words.md");
    // 33 different words: nothing is searched, and the results say why.
    let over = workspace.search(&words(33), 200);
    assert!(over.too_many_words);
    assert_eq!(over.matches.len(), 0);
    assert!(!over.truncated);
    // A query of 100 000 different words is refused too.
    let mut huge = String::new();
    for i in 0..100_000 {
        huge.push('w');
        huge.push_str(&i.to_string());
        huge.push(' ');
    }
    assert!(workspace.search(&huge, 200).too_many_words);
}

#[test]
fn several_words_respect_the_result_limit() {
    let workspace = fixture("queries");
    let all = workspace.search("alpha beta", 200);
    assert_eq!(all.matches.len(), 2);
    assert!(!all.truncated);
    let one = workspace.search("alpha beta", 1);
    assert_eq!(one.matches.len(), 1);
    assert!(one.truncated);
    assert_eq!(one.matches[0], all.matches[0]);
}

#[test]
fn lines_are_counted_the_same_for_cr_only_files() {
    let (_dir, workspace) = temp_workspace(&[
        ("spaces/s/notes/cr.md", "# Mac\r\r## Second\rfind-me here\r"),
        (
            "spaces/s/notes/lf.md",
            "# Unix\n\n## Second\nfind-me here\n",
        ),
    ]);
    let results = workspace.search("find-me", 10);
    let line = |file: &str| {
        results
            .matches
            .iter()
            .find(|m| m.file == file)
            .and_then(|m| m.line)
    };
    assert_eq!(line("spaces/s/notes/cr.md"), Some(4));
    assert_eq!(line("spaces/s/notes/lf.md"), Some(4));
    assert_eq!(
        workspace
            .document("spaces/s/notes/cr.md")
            .expect("note")
            .title(),
        "Mac"
    );
}

#[test]
fn an_access_entry_is_found_by_its_protocol() {
    let (_dir, workspace) = temp_workspace(&[(
        "spaces/s/resources/pve.yml",
        "schema: leyline/v0\nkind: resource\nid: eeeeeeee-0000-4000-8000-0000000000b1\nname: pve\ntype: device\naccess:\n  - id: shell\n    protocol: ssh\n    host: 192.0.2.30\n",
    )]);
    assert_eq!(
        found(&workspace, "pve ssh"),
        [
            ("spaces/s/resources/pve.yml".to_owned(), "name".to_owned()),
            (
                "spaces/s/resources/pve.yml".to_owned(),
                "access[0].protocol".to_owned()
            ),
        ]
    );
}
