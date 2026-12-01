//! Negative controls: tests of the comparison, not of a method. Each case
//! starts with a real save by KeePassXC, then damages a copy of that file. Both
//! decoders read the copy again. The comparison must report exactly this
//! damage as a real change. A test fails if one of its cases is missed.
use crate::diff::{
    Added, Change, Changes, Key, MODIFIED, SLUG, Views, changes, now, show_iso_date,
    show_text_date, to_key, views,
};
use crate::fixture::{self, custom_item, custom_names, field_names, inside, object, string_field};
use crate::{T, group_id, open, pw, s, save};
use keepass::Database;
use keepass::db::{
    CustomDataItem, CustomDataValue, EntryId, GroupId, History, Times, Value, fields,
};
use std::collections::{BTreeSet, HashMap};
use std::path::{Path, PathBuf};
use uuid::Uuid;

/// A date that is valid but too old, and not the one in the fixture.
const OLD: i64 = 1_700_000_000;

#[derive(Clone, Copy)]
enum Place {
    Database,
    Group,
    Entry,
    History(usize),
}

impl Place {
    fn object(self) -> [Key; 2] {
        let p = fixture::places("rich");
        match self {
            Place::Database => fixture::database(),
            Place::Group => object(p.group.unwrap(), false, None),
            Place::Entry => object(p.entry, true, None),
            Place::History(i) => object(p.entry, true, Some(i)),
        }
    }

    fn custom(self, db: &mut Database, edit: &dyn Fn(&mut HashMap<String, CustomDataItem>)) {
        let p = fixture::places("rich");
        match self {
            Place::Database => edit(&mut db.meta.custom_data),
            Place::Group => {
                let group = GroupId::from(p.group.unwrap());
                edit(&mut db.group_mut(group).unwrap().custom_data);
            }
            Place::Entry | Place::History(_) => self.entry(db, &|e| edit(&mut e.custom_data)),
        }
    }

    /// Edits the entry or one history item. The crate has no way to edit a
    /// history item in place, so the history is built again in the same order.
    fn entry(self, db: &mut Database, edit: &dyn Fn(&mut keepass::db::Entry)) {
        let id = EntryId::from(fixture::places("rich").entry);
        let mut e = db.entry_mut(id).unwrap();
        let Place::History(i) = self else {
            return edit(&mut e);
        };
        let mut items = e.history.as_ref().unwrap().get_entries().clone();
        edit(&mut items[i]);
        let mut history = History::default();
        items
            .into_iter()
            .rev()
            .for_each(|item| history.add_entry(item));
        e.history = Some(history);
    }
}

struct Bench<'a> {
    t: &'a T,
    dir: PathBuf,
    before: Views,
    saved: PathBuf,
    probe: Uuid,
    /// The cases that were missed, and the number of all cases.
    missed: Vec<String>,
    count: usize,
}

impl Bench<'_> {
    fn damage(&self, edit: &dyn Fn(&mut Database)) -> Views {
        let mut db = open(&self.saved).unwrap();
        edit(&mut db);
        let p = self.dir.join("damaged.kdbx");
        save(&db, &p).unwrap();
        views(&self.t.kx, &p)
    }

    fn compare(&self, after: &Views) -> Changes {
        changes(&self.before, after, Some(Added::Group(self.probe)))
    }

    /// `must` lists each place with its view. Each needs a real change, and no
    /// real change may be anywhere else, except in `may`.
    fn expect(&mut self, case: &str, c: &Changes, must: &[(char, Key)], may: &[(char, Key)]) {
        let at = |x: &Change, p: &(char, Key)| x.view == p.0 && x.key.starts_with(&p.1);
        let found = must.iter().all(|p| c.real.iter().any(|x| at(x, p)));
        let known = |x: &Change| must.iter().chain(may).any(|p| at(x, p));
        let wrong: Vec<Change> = c.real.iter().filter(|x| !known(x)).cloned().collect();
        self.count += 1;
        if c.only_keepassxc() || !found || !wrong.is_empty() {
            let real = crate::lines(&c.real);
            self.missed.push(format!("{case}: real changes: [{real}]"));
        }
    }

    /// A loss that both views must show. A removed field also loses its
    /// protected flag, which view B has in a place of its own.
    fn both(&mut self, case: &str, place: [Key; 2], edit: &dyn Fn(&mut Database)) {
        let c = self.compare(&self.damage(edit));
        let [a, b] = place;
        let flag = [&to_key(&["protected"]), &b[..]].concat();
        self.expect(case, &c, &[('A', a), ('B', b)], &[('B', flag)]);
    }

    /// A loss that only view B must show. View A may show it too, because
    /// KeePassXC replaces some missing values while reading.
    fn only_b(&mut self, case: &str, place: [Key; 2], edit: &dyn Fn(&mut Database)) {
        let c = self.compare(&self.damage(edit));
        let [a, b] = place;
        self.expect(case, &c, &[('B', b)], &[('A', a)]);
    }

    fn report(&mut self, id: &str, what: &str) {
        let (missed, count) = (std::mem::take(&mut self.missed), self.count);
        self.count = 0;
        let detail = format!(
            "cases: {count}, missed: {}\n{}",
            missed.len(),
            missed.join("\n")
        );
        self.t
            .report(id, count > 0 && missed.is_empty(), what, &detail);
    }
}

fn text(value: &str) -> Option<CustomDataValue> {
    Some(CustomDataValue::String(value.into()))
}

fn bench<'a>(t: &'a T, dir: PathBuf, db: &Path) -> Bench<'a> {
    let before = views(&t.kx, db);
    // Every time that KeePassXC sets must now be different.
    std::thread::sleep(std::time::Duration::from_millis(1100));
    t.kx.must(&["mkdir", "-q", s(db), "Probe"], &pw());
    let probe = group_id(&open(db).unwrap(), "Probe").uuid();
    Bench {
        t,
        dir,
        before,
        saved: db.into(),
        probe,
        missed: Vec::new(),
        count: 0,
    }
}

pub fn run(t: &mut T) {
    let db = t.copy("rich 4.1 AES-KDF");
    let dir = t.fresh();
    let mut b = bench(t, dir, &db);
    let places = [
        ("database", Place::Database),
        ("group", Place::Group),
        ("entry", Place::Entry),
        ("history item", Place::History(1)),
    ];

    // A positive control: the allowed changes are exactly what a save makes.
    let c = b.compare(&views(&t.kx, &db));
    let mut expected = BTreeSet::new();
    let slug = custom_item(&fixture::database(), SLUG);
    let [x, y] = inside(&slug, &["Value"], &["value"]);
    expected.extend([('A', x), ('B', y)]);
    let [x, y] = inside(
        &slug,
        &["LastModificationTime"],
        &["last_modification_time"],
    );
    expected.extend([('A', x), ('B', y)]);
    let history = (0..fixture::places("rich").history).map(Place::History);
    let all = [Place::Database, Place::Group, Place::Entry];
    for place in all.into_iter().chain(history) {
        let item = custom_item(&place.object(), MODIFIED);
        expected.insert(('B', inside(&item, &[], &["value"])[1].clone()));
    }
    let own: BTreeSet<_> = c.own.iter().map(|x| (x.view, x.key.clone())).collect();
    t.report(
        "N0",
        c.only_keepassxc() && own == expected,
        "a KeePassXC save changes all of its own fields, and the comparison allows no others",
        &crate::lines(&c.all()),
    );

    for (name, place) in places {
        for key in custom_names(matches!(place, Place::Database)) {
            let item = custom_item(&place.object(), key);
            b.both(&format!("{key} removed"), item.clone(), &|db| {
                place.custom(db, &|m| assert!(m.remove(key).is_some()));
            });
            // Also from one valid slug or date to another.
            for value in ["changed", &"f".repeat(128), &show_text_date(now())] {
                b.both(&format!("{key} = {value}"), item.clone(), &|db| {
                    place.custom(db, &|m| m.get_mut(key).unwrap().value = text(value));
                });
            }
        }
        b.report(
            &format!("N1 {name}"),
            "lookalike custom data that is removed or changed is a real change",
        );
    }

    for (name, place) in &places[2..] {
        for key in field_names() {
            let field = string_field(&place.object(), key);
            b.both(&format!("{key} removed"), field.clone(), &|db| {
                place.entry(db, &|e| assert!(e.fields.remove(key).is_some()));
            });
            for value in ["changed", &"f".repeat(128), &show_text_date(now())] {
                b.both(&format!("{key} = {value}"), field.clone(), &|db| {
                    place.entry(db, &|e| e.set_unprotected(key, value));
                });
            }
        }
        b.report(
            &format!("N2 {name}"),
            "a string field with a lookalike or exact name that is removed or changed is a real change",
        );
    }

    for (name, place) in places {
        let item = custom_item(&place.object(), MODIFIED);
        b.only_b("removed", item.clone(), &|db| {
            place.custom(db, &|m| assert!(m.remove(MODIFIED).is_some()));
        });
        let good = show_text_date(now());
        let wrong_day = format!(
            "{}{}",
            if &good[..3] == "Mon" { "Tue" } else { "Mon" },
            &good[3..]
        );
        let bad = [
            String::new(),
            "yesterday".into(),
            show_iso_date(now()),
            good.replace(" GMT", ""),
            wrong_day,
            show_text_date(OLD),
            show_text_date(now() + 3600),
        ];
        for value in bad {
            b.only_b(&format!("= {value:?}"), item.clone(), &|db| {
                place.custom(db, &|m| m.get_mut(MODIFIED).unwrap().value = text(&value));
            });
        }
        b.report(
            &format!("N3 {name}"),
            "_LAST_MODIFIED that is removed, malformed, too old or in the future is a real change",
        );
    }

    let database = Place::Database;
    b.both("removed", slug.clone(), &|db| {
        database.custom(db, &|m| assert!(m.remove(SLUG).is_some()));
    });
    let bad = [
        String::new(),
        "my notes".into(),
        "a".repeat(126),
        "a".repeat(129),
        "a".repeat(1024),
        "A".repeat(128),
        "g".repeat(128),
    ];
    for value in bad {
        let case = format!("{} times {:?}", value.len(), value.chars().next());
        b.both(&case, slug.clone(), &|db| {
            database.custom(db, &|m| m.get_mut(SLUG).unwrap().value = text(&value));
        });
    }
    let time = inside(
        &slug,
        &["LastModificationTime"],
        &["last_modification_time"],
    );
    b.only_b("time removed", time.clone(), &|db| {
        database.custom(db, &|m| {
            let item = m.get_mut(SLUG).unwrap();
            assert!(item.last_modification_time.take().is_some());
        });
    });
    b.both("time at the epoch", time.clone(), &|db| {
        let old = Some(Times::epoch());
        database.custom(db, &|m| {
            m.get_mut(SLUG).unwrap().last_modification_time = old
        });
    });
    b.both("time in the future", time, &|db| {
        let later = Some(db.root().times.expiry); // 2031 in the fixture
        database.custom(db, &|m| {
            m.get_mut(SLUG).unwrap().last_modification_time = later
        });
    });
    b.report(
        "N4",
        "KPXC_RANDOM_SLUG that is removed or malformed, or has a missing or wrong time, is a real change",
    );

    // Adding a group changes no time of its parent, so no new value is allowed,
    // not even the current time.
    let root = object(fixture::id(0x100), false, None);
    type Edit = fn(&mut Times);
    let times: [(&str, &str, Edit); 7] = [
        ("CreationTime", "creation", |t| {
            t.creation = Some(Times::now())
        }),
        ("ExpiryTime", "expiry", |t| t.expiry = Times::now()),
        ("Expires", "expires", |t| t.expires = Some(true)),
        ("LastModificationTime", "last_modification", |t| {
            t.last_modification = Some(Times::now())
        }),
        ("LastAccessTime", "last_access", |t| {
            t.last_access = Some(Times::now())
        }),
        ("LocationChanged", "location_changed", |t| {
            t.location_changed = Some(Times::now())
        }),
        ("UsageCount", "usage_count", |t| t.usage_count = Some(99)),
    ];
    for (tag, field, edit) in times {
        let place = inside(&root, &["Times", tag], &["times", field]);
        b.both(tag, place, &|db| edit(&mut db.root_mut().times));
    }
    b.report(
        "N5",
        "a changed time, expiry, expiry flag or usage count of the root group is a real change",
    );

    let entry = Place::Entry.object();
    let id = EntryId::from(fixture::places("rich").entry);
    for name in field_names() {
        let binary = ["Binary", &format!("={name}")];
        let file = inside(&entry, &binary, &["attachments", name]);
        let (x, y) = (('A', file[0].clone()), ('B', file[1].clone()));
        let shared = ('B', to_key(&["attachments"]));
        let c =
            b.compare(&b.damage(&|db| db.entry_mut(id).unwrap().remove_attachment_by_name(name)));
        let gone = [x, y.clone()];
        b.expect(
            &format!("{name} removed"),
            &c,
            &gone,
            std::slice::from_ref(&shared),
        );
        // View A does not have the content.
        let c = b.compare(&b.damage(&|db| {
            // The names share one attachment. `add_attachment` alone would
            // remove every name that has the same content.
            let mut e = db.entry_mut(id).unwrap();
            e.remove_attachment_by_name(name);
            e.add_attachment(name, Value::unprotected(b"changed".to_vec()));
        }));
        let flag = ('B', to_key(&["protected", "attachments"]));
        b.expect(&format!("{name} changed"), &c, &[y], &[shared, flag]);
    }
    b.report(
        "N6",
        "an attachment with a lookalike or exact name that is removed or changed is a real change",
    );

    for (name, place) in &places[2..] {
        let [x, mut y] = string_field(&place.object(), "Custom secret");
        y.insert(0, "protected".into());
        b.both(name, [x, y], &|db| {
            place.entry(db, &|e| {
                let value = e.get("Custom secret").unwrap().to_string();
                e.set_unprotected("Custom secret", value);
            });
        });
    }
    let c = b.compare(&b.damage(&|db| {
        db.foreach_attachment_mut(|mut f| {
            let data = f.data.get().clone();
            f.data = if f.data.is_protected() {
                Value::unprotected(data)
            } else {
                Value::protected(data)
            };
        })
    }));
    let flag = ('B', to_key(&["protected", "attachments"]));
    b.expect("attachment", &c, &[flag], &[]);
    b.report(
        "N7",
        "a changed protected flag of a field or an attachment is a real change",
    );

    // A method must not hide a change by naming an existing object, or one
    // that is not there, as the one that it added.
    let after = b.damage(&|db| {
        db.entry_mut(id)
            .unwrap()
            .set_unprotected(fields::TITLE, "changed");
    });
    let wrong = [
        ("an existing entry", Added::Entry(id.uuid())),
        (
            "an existing group",
            Added::Group(fixture::places("rich").group.unwrap()),
        ),
        ("a missing entry", Added::Entry(Uuid::new_v4())),
        ("the new group as an entry", Added::Entry(b.probe)),
    ];
    for (case, added) in wrong {
        let c = changes(&b.before, &after, Some(added));
        let here = |view| {
            let key = to_key(&["(added object)"]);
            c.real.iter().any(|x| x.view == view && x.key == key)
        };
        b.count += 1;
        if !here('A') || !here('B') {
            b.missed.push(case.into());
        }
    }
    b.report(
        "N8",
        "naming an existing or missing object as the added one is a real change",
    );

    let mut v = views(&t.kx, &db);
    for (name, place) in places {
        let item = custom_item(&place.object(), MODIFIED);
        let key = inside(&item, &[], &["value"])[1].clone();
        let value = v.b.remove(&key).unwrap();
        let missing = !v.covers();
        v.b.insert(key.clone(), "\"other\"".into());
        let other = !v.covers();
        v.b.insert(key, value);
        b.count += 2;
        if !missing || !other {
            b.missed.push(name.into());
        }
    }
    assert!(v.covers());
    b.report(
        "N9",
        "a stored _LAST_MODIFIED value that view B does not have, or has wrong, stops the comparison",
    );
}
