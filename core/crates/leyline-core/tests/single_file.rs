//! Comparing three versions of a `.leyline` file (ADR 0015, Conflicts;
//! prototype 12, item 3): separate changes, the same field, a deletion
//! against an edit, Markdown sections, a moved object file, and all of it
//! without the base. The races of saving are in `src/single_file/tests.rs`.

mod zipkit;

use leyline_core::{
    ArchiveSource, ChangedBy, ChoiceNeeded, Comparison, DiffPlace, Limits, compare_versions,
};
use zipkit::{Item, Zip};

const RESOURCE: &str = "spaces/lab/resources/r1.yml";
const NOTE: &str = "spaces/lab/notes/n.md";
const ID: &str = "eeeeeeee-0000-4000-8000-000000000010";

fn resource(name: &str, address: &str) -> String {
    format!(
        "schema: leyline/v0\nkind: resource\nid: {ID}\nname: {name}\ntype: device\naddress: {address}\n"
    )
}

/// A workspace with one resource and one note; `None` leaves a file out.
fn version(files: &[(&str, Option<&str>)]) -> ArchiveSource {
    let mut items = vec![
        Item::file(
            "leyline.yml",
            b"schema: leyline/v0\nkind: workspace\nid: eeeeeeee-0000-4000-8000-000000000001\nname: C\n",
        ),
        Item::file(
            "spaces/lab/space.yml",
            b"schema: leyline/v0\nkind: space\nid: eeeeeeee-0000-4000-8000-000000000002\nname: Lab\n",
        ),
    ];
    for (path, text) in files {
        if let Some(text) = text {
            items.push(Item::file(path, text.as_bytes()));
        }
    }
    ArchiveSource::from_bytes(Zip::new(items).build(), &Limits::default()).expect("opens")
}

const NOTE_TEXT: &str = "Intro\n\n# One\n\na\n\n# Two\n\nb\n";

fn base() -> ArchiveSource {
    version(&[
        (RESOURCE, Some(&resource("r1", "192.0.2.1"))),
        (NOTE, Some(NOTE_TEXT)),
    ])
}

fn with(resource_text: Option<&str>, note: Option<&str>) -> ArchiveSource {
    version(&[(RESOURCE, resource_text), (NOTE, note)])
}

fn compare(mine: &ArchiveSource, theirs: &ArchiveSource) -> Comparison {
    compare_versions(Some(&base()), mine, theirs, &Limits::default())
}

fn field(name: &str) -> DiffPlace {
    DiffPlace::Field {
        id: ID.into(),
        field: name.into(),
    }
}

fn outcomes(comparison: &Comparison) -> Vec<(DiffPlace, ChangedBy)> {
    comparison
        .differences
        .iter()
        .map(|d| (d.place.clone(), d.outcome))
        .collect()
}

#[test]
fn nothing_changed_gives_no_differences() {
    let comparison = compare(&base(), &base());
    assert!(comparison.with_base);
    assert_eq!(comparison.differences, []);
    assert!(!comparison.needs_choice());
}

#[test]
fn separate_changes_to_one_object_need_no_choice() {
    let mine = with(Some(&resource("r1", "192.0.2.9")), Some(NOTE_TEXT));
    let theirs = with(Some(&resource("router", "192.0.2.1")), Some(NOTE_TEXT));
    let comparison = compare(&mine, &theirs);
    assert_eq!(
        outcomes(&comparison),
        [
            (field("address"), ChangedBy::Mine),
            (field("name"), ChangedBy::Theirs)
        ]
    );
    assert!(!comparison.needs_choice());
}

#[test]
fn the_same_field_needs_a_choice_unless_both_made_the_same_change() {
    let mine = with(Some(&resource("r1", "192.0.2.9")), Some(NOTE_TEXT));
    let theirs = with(Some(&resource("r1", "192.0.2.8")), Some(NOTE_TEXT));
    let comparison = compare(&mine, &theirs);
    assert_eq!(
        outcomes(&comparison),
        [(field("address"), ChangedBy::Conflict(ChoiceNeeded::Both))]
    );
    assert!(comparison.needs_choice());
    let same = compare(&mine, &mine);
    assert_eq!(outcomes(&same), [(field("address"), ChangedBy::Both)]);
    assert!(!same.needs_choice());
}

#[test]
fn a_deletion_against_an_edit_needs_a_choice() {
    let deleted = with(None, Some(NOTE_TEXT));
    let edited = with(Some(&resource("r1", "192.0.2.9")), Some(NOTE_TEXT));
    let object = DiffPlace::Object { id: ID.into() };
    for (mine, theirs) in [(&deleted, &edited), (&edited, &deleted)] {
        let comparison = compare(mine, theirs);
        assert_eq!(
            outcomes(&comparison),
            [(
                object.clone(),
                ChangedBy::Conflict(ChoiceNeeded::DeletedAndChanged)
            )]
        );
    }
    // A deletion against no change is the deleting side's change.
    let comparison = compare(&deleted, &base());
    assert_eq!(outcomes(&comparison), [(object, ChangedBy::Mine)]);
    assert!(!comparison.needs_choice());
}

#[test]
fn markdown_is_compared_by_section() {
    let section = |heading: &str| DiffPlace::Section {
        path: NOTE.into(),
        heading: heading.into(),
    };
    let one = "Intro\n\n# One\n\nmine\n\n# Two\n\nb\n";
    let two = "Intro\n\n# One\n\na\n\n# Two\n\ntheirs\n";
    let both = "Intro\n\n# One\n\ntheirs\n\n# Two\n\nb\n";
    let r = resource("r1", "192.0.2.1");
    let comparison = compare(&with(Some(&r), Some(one)), &with(Some(&r), Some(two)));
    assert_eq!(
        outcomes(&comparison),
        [
            (section("# One"), ChangedBy::Mine),
            (section("# Two"), ChangedBy::Theirs)
        ]
    );
    assert!(!comparison.needs_choice());
    let comparison = compare(&with(Some(&r), Some(one)), &with(Some(&r), Some(both)));
    assert_eq!(
        outcomes(&comparison),
        [(section("# One"), ChangedBy::Conflict(ChoiceNeeded::Both))]
    );
    // A new section on each side, and a deleted note against an edit.
    let added = "Intro\n\n# One\n\na\n\n# Two\n\nb\n\n# Three\n\nc\n";
    let comparison = compare(&with(Some(&r), Some(added)), &with(Some(&r), Some(two)));
    assert_eq!(
        outcomes(&comparison),
        [
            (section("# Three"), ChangedBy::Mine),
            (section("# Two"), ChangedBy::Theirs)
        ]
    );
    let comparison = compare(&with(Some(&r), None), &with(Some(&r), Some(two)));
    assert_eq!(
        outcomes(&comparison),
        [(
            DiffPlace::Note { path: NOTE.into() },
            ChangedBy::Conflict(ChoiceNeeded::DeletedAndChanged)
        )]
    );
    // A heading renamed on one side while its section changed on the other
    // is a deletion against an edit of that section.
    let renamed = "Intro\n\n# First\n\na\n\n# Two\n\nb\n";
    let comparison = compare(&with(Some(&r), Some(renamed)), &with(Some(&r), Some(both)));
    assert!(comparison.needs_choice());
}

#[test]
fn a_moved_object_file_is_the_same_object() {
    let moved = version(&[
        (
            "spaces/lab/resources/router.yml",
            Some(&resource("r1", "192.0.2.1")),
        ),
        (NOTE, Some(NOTE_TEXT)),
    ]);
    let edited = with(Some(&resource("r1", "192.0.2.9")), Some(NOTE_TEXT));
    let comparison = compare(&moved, &edited);
    assert_eq!(
        outcomes(&comparison),
        [
            (field("(file)"), ChangedBy::Mine),
            (field("address"), ChangedBy::Theirs)
        ]
    );
}

#[test]
fn an_object_added_on_both_sides_is_compared_by_field() {
    let other = "eeeeeeee-0000-4000-8000-000000000011";
    let new = |address: &str| {
        format!(
            "schema: leyline/v0\nkind: resource\nid: {other}\nname: new\ntype: device\naddress: {address}\n"
        )
    };
    let r = resource("r1", "192.0.2.1");
    let side = |address: &str| {
        version(&[
            (RESOURCE, Some(&r)),
            (NOTE, Some(NOTE_TEXT)),
            ("spaces/lab/resources/new.yml", Some(&new(address))),
        ])
    };
    let comparison = compare(&side("192.0.2.5"), &side("192.0.2.5"));
    assert_eq!(
        outcomes(&comparison),
        [(DiffPlace::Object { id: other.into() }, ChangedBy::Both)]
    );
    let comparison = compare(&side("192.0.2.5"), &side("192.0.2.6"));
    assert_eq!(
        outcomes(&comparison),
        [(
            DiffPlace::Field {
                id: other.into(),
                field: "address".into()
            },
            ChangedBy::Conflict(ChoiceNeeded::Both)
        )]
    );
}

#[test]
fn without_a_base_every_difference_is_a_whole_object_or_note_to_choose() {
    let mine = with(Some(&resource("r1", "192.0.2.9")), Some(NOTE_TEXT));
    let theirs = with(
        Some(&resource("router", "192.0.2.1")),
        Some("Intro\n\n# One\n\na\n\n# Two\n\ntheirs\n"),
    );
    let comparison = compare_versions(None, &mine, &theirs, &Limits::default());
    assert!(!comparison.with_base);
    assert_eq!(
        outcomes(&comparison),
        [
            (
                DiffPlace::Object { id: ID.into() },
                ChangedBy::Conflict(ChoiceNeeded::NoBase)
            ),
            (
                DiffPlace::Note { path: NOTE.into() },
                ChangedBy::Conflict(ChoiceNeeded::NoBase)
            ),
        ]
    );
    assert_eq!(comparison.conflicts().count(), 2);
    let same = compare_versions(None, &mine, &mine, &Limits::default());
    assert_eq!(same.differences, []);
}

#[test]
fn a_change_that_no_field_or_section_shows_is_never_hidden() {
    let r = resource("r1", "192.0.2.1");
    let commented = format!("# Router in rack 2.\n{r}");
    let edited = resource("r1", "192.0.2.9");
    let object = DiffPlace::Object { id: ID.into() };
    // A comment only.
    let comparison = compare(&with(Some(&commented), Some(NOTE_TEXT)), &base());
    assert_eq!(outcomes(&comparison), [(object.clone(), ChangedBy::Mine)]);
    // A comment on one side and a field on the other: a choice, because
    // taking either version whole would lose the other change.
    let comparison = compare(
        &with(Some(&commented), Some(NOTE_TEXT)),
        &with(Some(&edited), Some(NOTE_TEXT)),
    );
    assert_eq!(
        outcomes(&comparison),
        [
            (field("address"), ChangedBy::Theirs),
            (object, ChangedBy::Conflict(ChoiceNeeded::Both))
        ]
    );
    // Spaces at the end of a section.
    let spaced = format!("{NOTE_TEXT}\n\n");
    let comparison = compare(&with(Some(&r), Some(&spaced)), &base());
    assert_eq!(
        outcomes(&comparison),
        [(DiffPlace::Note { path: NOTE.into() }, ChangedBy::Mine)]
    );
}
