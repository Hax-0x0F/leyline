//! Tests for the KDBX parts of prototypes 5 and 8. Start it with run.sh.
//! A FAIL is a finding about a method, not a broken test. A broken setup panics.
mod commit;
mod controls;
mod diff;
mod fixture;
mod kx;

use commit::{Outcome, STEPS, Step, Swap, commit, hash, temp_path};
use diff::{Added, Changes, Views, changes, entry_ids, lines, to_key, views};
use fixture::{Fixtures, id, merge_slowly};
use keepass::db::{EntryId, GroupId, Times, fields};
use keepass::{Database, DatabaseKey};
use kx::Kx;
use std::fs::{self, File};
use std::io::Write;
use std::os::unix::fs::{MetadataExt, PermissionsExt};
use std::path::{Path, PathBuf};
use std::process::Command;
use uuid::Uuid;

pub const PW: &str = "throwaway-master";
const NEW_PW: &str = "throwaway-new-entry";
type Res<T> = Result<T, Box<dyn std::error::Error>>;

pub fn key() -> DatabaseKey {
    DatabaseKey::new().with_password(PW)
}

pub fn open(path: &Path) -> Res<Database> {
    Ok(Database::open(&mut File::open(path)?, key())?)
}

pub fn save(db: &Database, path: &Path) -> Res<()> {
    let mut bytes = Vec::new();
    db.save(&mut bytes, key())?;
    Ok(fs::write(path, bytes)?)
}

struct T {
    kx: Kx,
    dir: PathBuf,
    fx: Fixtures,
    n: usize,
}

impl T {
    fn report(&self, id: &str, pass: bool, what: &str, detail: &str) {
        println!("{id}\t{}\t{what}", if pass { "PASS" } else { "FAIL" });
        detail
            .lines()
            .filter(|l| !l.is_empty())
            .for_each(|l| println!("\t{l}"));
    }

    fn fresh(&mut self) -> PathBuf {
        self.n += 1;
        let dir = self.dir.join(format!("case-{}", self.n));
        fs::create_dir(&dir).unwrap();
        dir
    }

    /// A copy of a fixture, alone in a new directory.
    fn copy(&mut self, name: &str) -> PathBuf {
        let path = self.fresh().join("db.kdbx");
        fs::copy(self.fx.path(name), &path).unwrap();
        path
    }

    /// Another program adds an entry. It does not know about Leyline.
    fn other_writer(&self, path: &Path, title: &str) {
        self.kx.must(&["add", "-q", s(path), title], &pw());
    }

    /// KeePassXC reads both attachments of the rich fixture. The CLI cannot
    /// show history, so KeePassXC first rewrites a copy of the file.
    fn attachments_ok(&self, path: &Path) -> bool {
        let now = self.kx.run(
            &[
                "attachment-export",
                "-q",
                "--stdout",
                s(path),
                "Routers/Router",
                "now.txt",
            ],
            &pw(),
        );
        let copy = path.with_extension("rewritten");
        fs::copy(path, &copy).unwrap();
        self.kx.must(&["mkdir", "-q", s(&copy), "Rewritten"], &pw());
        let db = open(&copy).unwrap();
        fs::remove_file(copy).unwrap();
        let entry = db.entry(EntryId::from(id(fixture::ROUTER))).unwrap();
        let old: Vec<_> = (0..3)
            .filter_map(|i| {
                Some(
                    entry
                        .historical(i)?
                        .attachment_by_name("old.txt")?
                        .data
                        .get()
                        .clone(),
                )
            })
            .collect();
        now.out == "now" && old == [b"old"]
    }

    /// Only the rich fixture has attachments that this can check.
    fn files(&self, fixture: &str, path: &Path) -> (bool, &'static str) {
        match fixture
            .starts_with("rich")
            .then(|| self.attachments_ok(path))
        {
            Some(true) => (true, "true"),
            Some(false) => (false, "false"),
            None => (true, "not checked"),
        }
    }

    fn has(&self, path: &Path, title: &str) -> bool {
        self.kx.run(&["show", "-q", s(path), title], &pw()).ok
    }
}

fn s(p: &Path) -> &str {
    p.to_str().unwrap()
}

pub fn pw() -> String {
    format!("{PW}\n")
}

// ---- Reading ----

#[derive(PartialEq, Debug)]
enum Found {
    Live(String),
    /// Deleted by a person: no secret is released, and the reference is reported.
    Binned,
    Missing,
}

/// Looks up by UUID only. It never falls back to a title.
fn resolve(db: &Database, uuid: Uuid) -> Found {
    let Some(e) = db.entry(EntryId::from(uuid)) else {
        return Found::Missing;
    };
    let bin = db.recycle_bin().map(|g| g.id());
    let mut group = Some(e.parent().id());
    while let Some(g) = group {
        if Some(g) == bin {
            return Found::Binned;
        }
        group = db.group(g).and_then(|g| g.parent().map(|p| p.id()));
    }
    Found::Live(e.get_title().unwrap_or("").into())
}

fn reading(t: &mut T) {
    let names: Vec<_> = t.fx.list.iter().map(|f| f.0).collect();
    for name in names {
        let p = t.copy(name);
        let (h, m) = (hash(&p).unwrap(), fs::metadata(&p).unwrap());
        let db = open(&p);
        let detail = db.as_ref().map_or_else(
            |e| e.to_string(),
            |d| format!("{} {:?}", d.config.version, d.config.kdf_config),
        );
        t.report(
            &format!("R1 {name}"),
            db.is_ok(),
            "keepass-rs opens it",
            &detail,
        );
        let wrong = Database::open(
            &mut File::open(&p).unwrap(),
            DatabaseKey::new().with_password("wrong"),
        );
        let err = wrong.err().map_or("opened!".into(), |e| e.to_string());
        t.report(
            &format!("R2 {name}"),
            err == "Incorrect key",
            "a wrong password gives a clear error",
            &err,
        );
        let m2 = fs::metadata(&p).unwrap();
        let same = h == hash(&p).unwrap()
            && (m.ino(), m.mtime(), m.mtime_nsec()) == (m2.ino(), m2.mtime(), m2.mtime_nsec());
        let alone = fs::read_dir(p.parent().unwrap()).unwrap().count() == 1;
        t.report(
            &format!("R3 {name}"),
            same && alone,
            "reading leaves bytes, inode, mtime and directory unchanged",
            "",
        );
    }

    // A KDBX4 file that needs a password and a key file made by KeePassXC.
    let dir = t.fresh();
    let (kf, other) = (dir.join("a.keyx"), dir.join("b.keyx"));
    for k in [&kf, &other] {
        let throwaway = k.with_extension("tmp.kdbx");
        t.kx.must(
            &[
                "db-create",
                "-q",
                "-p",
                "-t",
                "100",
                "--set-key-file",
                s(k),
                s(&throwaway),
            ],
            &format!("{PW}\n{PW}\n"),
        );
    }
    let with = |k: &Path| key().with_keyfile(&mut File::open(k).unwrap()).unwrap();
    let mut db = open(t.fx.path("rich 4.1 Argon2id")).unwrap();
    db.config.kdf_config = fixture::argon2(true);
    let p = dir.join("keyfile.kdbx");
    db.save(&mut File::create(&p).unwrap(), with(&kf)).unwrap();
    // KeePassXC rewrites the file, so this tests its output and not only ours.
    t.kx.must(&["mkdir", "-q", "-k", s(&kf), s(&p), "By KeePassXC"], &pw());
    let try_open = |k| Database::open(&mut File::open(&p).unwrap(), k).map_err(|e| e.to_string());
    let right = try_open(with(&kf));
    let ok = right
        .as_ref()
        .is_ok_and(|d| resolve(d, id(fixture::ROUTER)) == Found::Live("Router".into()));
    t.report("R4", ok, "password and key file (KDBX4, Argon2id)", "");
    let errors =
        [try_open(key()), try_open(with(&other))].map(|r| r.err().unwrap_or("opened!".into()));
    t.report(
        "R5",
        errors.iter().all(|e| e == "Incorrect key"),
        "a missing or wrong key file gives a clear error",
        &errors.join("; "),
    );

    // Changes made by a person, here with the CLI. References keep the old UUIDs.
    let p = t.copy("rich 4.1 Argon2id");
    let kx = &t.kx;
    kx.must(
        &[
            "edit",
            "-q",
            "-t",
            "Renamed",
            s(&p),
            "Site/Switches/To rename",
        ],
        &pw(),
    );
    kx.must(
        &["mv", "-q", s(&p), "Site/Switches/To move", "Empty group"],
        &pw(),
    );
    kx.must(&["rm", "-q", s(&p), "Site/Switches/To delete"], &pw());
    let db = open(&p).unwrap();
    let live = |n, title: &str| resolve(&db, id(n)) == Found::Live(title.into());
    t.report(
        "R6",
        live(fixture::RENAMED, "Renamed"),
        "a renamed entry resolves by UUID",
        "",
    );
    t.report(
        "R7",
        live(fixture::MOVED, "To move"),
        "a moved entry resolves by UUID",
        "",
    );
    let binned = [fixture::DELETED, fixture::BINNED].map(|n| resolve(&db, id(n)));
    t.report(
        "R8",
        binned == [Found::Binned, Found::Binned],
        "an entry in the recycle bin is told apart from a live one",
        &format!("{binned:?}"),
    );
    t.report(
        "R9",
        resolve(&db, id(0xdead)) == Found::Missing,
        "an unknown UUID is missing",
        "",
    );
    let twins = fixture::TWINS.map(|n| {
        db.entry(EntryId::from(id(n)))
            .unwrap()
            .get_username()
            .unwrap()
            .to_string()
    });
    t.report(
        "R10",
        twins == ["user-202", "user-203"],
        "entries with the same title resolve to different entries",
        &twins.join(" "),
    );
    let e = db.entry(EntryId::from(id(fixture::ROUTER))).unwrap();
    let values = [
        "Password",
        "Custom secret",
        "Custom plain",
        "Empty",
        "Spaces",
    ]
    .map(|k| e.get(k).unwrap_or("absent").to_string());
    let protected =
        ["Password", "Custom secret", "Custom plain"].map(|k| e.fields[k].is_protected());
    let ok = values
        == [
            "throwaway-201-6",
            "secret-value",
            "plain-value",
            "",
            "  kept  ",
        ]
        && protected == [true, true, false];
    t.report(
        "R11",
        ok,
        "custom and protected fields are read, with the protected flag",
        &format!("{values:?} {protected:?}"),
    );
    // Emptying the bin removes the entry for good.
    t.kx.must(&["rm", "-q", s(&p), "Recycle Bin/Deleted by hand"], &pw());
    let gone = resolve(&open(&p).unwrap(), id(fixture::BINNED));
    t.report(
        "R12",
        gone == Found::Missing,
        "an entry deleted from the recycle bin is missing",
        &format!("{gone:?}"),
    );
}

fn generated(t: &mut T) {
    // The synthetic generator derives each UUID from the entry's name.
    let uuid = |name: &str| {
        Uuid::new_v5(
            &Uuid::NAMESPACE_URL,
            format!("https://example.com/{name}").as_bytes(),
        )
    };
    let dir = t.fresh();
    let build = |file: &str, names: &[&str]| {
        let mut db = Database::new();
        db.config.kdf_config = fixture::argon2(true);
        for n in names {
            let mut root = db.root_mut();
            let mut e = root.add_entry_with_id(uuid(n).into()).unwrap();
            e.set_unprotected(fields::TITLE, *n);
            e.set_protected(fields::PASSWORD, format!("throwaway-{n}"));
        }
        let p = dir.join(file);
        save(&db, &p).unwrap();
        // Check the result with KeePassXC too.
        names.iter().for_each(|n| assert!(t.has(&p, n)));
        (open(&p).unwrap(), hash(&p).unwrap())
    };
    let (first, h1) = build("1.kdbx", &["router", "switch"]);
    let (second, h2) = build("2.kdbx", &["router", "switch"]);
    let same = ["router", "switch"].iter().all(|n| {
        resolve(&first, uuid(n)) == resolve(&second, uuid(n))
            && resolve(&second, uuid(n)) == Found::Live(n.to_string())
    });
    t.report(
        "G1",
        same && h1 != h2,
        "a rebuild resolves the same references, although its bytes differ",
        "",
    );
    let (third, _) = build("3.kdbx", &["router-new", "switch"]);
    let ok = resolve(&third, uuid("router")) == Found::Missing
        && resolve(&third, uuid("switch")) == Found::Live("switch".into());
    t.report(
        "G2",
        ok,
        "after a rename, the old reference is missing and the unchanged one resolves",
        "",
    );
}

// ---- Adding, method 1 ----

fn group_id(db: &Database, name: &str) -> GroupId {
    let ids = db
        .iter_all_groups()
        .filter(|g| g.name == name)
        .map(|g| g.id())
        .collect::<Vec<_>>();
    assert_eq!(ids.len(), 1);
    ids[0]
}

fn fill(mut e: keepass::db::EntryMut<'_>) {
    e.set_unprotected(fields::TITLE, "New entry");
    e.set_unprotected(fields::USERNAME, "new-user");
    e.set_protected(fields::PASSWORD, NEW_PW);
    e.set_unprotected(fields::URL, "https://new.example.com");
}

/// keepass-rs rewrites the whole file. It can only write KDBX 4.1.
fn add_crate(_: &T, p: &Path) -> Res<Uuid> {
    let mut db = open(p)?;
    let uuid = Uuid::new_v4();
    let group = group_id(&db, "Switches");
    fill(
        db.group_mut(group)
            .unwrap()
            .add_entry_with_id(uuid.into())?,
    );
    if let Err(e) = db.save(&mut Vec::new(), key()) {
        println!("\tnote: plain save refused: {e}");
        db.upgrade()?;
    }
    save(&db, p)?;
    Ok(uuid)
}

fn group_path(db: &Database) -> &'static str {
    if db.iter_all_groups().any(|g| g.name == "Site") {
        "Site/Switches"
    } else {
        "Switches"
    }
}

/// keepassxc-cli add. The UUID is the only id that was not there before.
fn add_cli(t: &T, p: &Path) -> Res<Uuid> {
    let before = entry_ids(&views(&t.kx, p));
    let path = format!("{}/New entry", group_path(&open(p)?));
    let args = [
        "add",
        "-q",
        "-p",
        "-u",
        "new-user",
        "--url",
        "https://new.example.com",
        s(p),
        &path,
    ];
    let o = t.kx.run(&args, &format!("{PW}\n{NEW_PW}\n"));
    if !o.ok {
        return Err(o.err.into());
    }
    let new: Vec<_> = entry_ids(&views(&t.kx, p))
        .into_iter()
        .filter(|u| !before.contains(u))
        .collect();
    if new.len() == 1 {
        Ok(new[0])
    } else {
        Err(format!("{} new ids", new.len()).into())
    }
}

/// A small database with only the new entry, whose UUID we choose, and its
/// group. The old group times keep `merge` from changing the real group.
fn stage(t: &T, target: &Path, p: &Path, old_times: bool) -> Res<Uuid> {
    let group = group_id(&open(target)?, "Switches");
    let mut db = Database::new();
    db.config.kdf_config = fixture::argon2(true);
    let uuid = Uuid::new_v4();
    let mut root = db.root_mut();
    let mut g = root.add_group_with_id(group)?;
    if old_times {
        g.name = "Switches".into();
        g.times.last_modification = Some(Times::epoch());
        g.times.location_changed = Some(Times::epoch());
    } else {
        g.name = "Stale name".into();
    }
    fill(g.add_entry_with_id(uuid.into())?);
    save(&db, p)?;
    assert!(t.kx.run(&["ls", "-q", s(p)], &pw()).ok);
    Ok(uuid)
}

fn merge(t: &T, p: &Path, staged: &Path) -> Res<()> {
    // Two prompts, so the small database could have its own random password.
    let o =
        t.kx.run(&["merge", "-q", s(p), s(staged)], &format!("{PW}\n{PW}\n"));
    if o.ok { Ok(()) } else { Err(o.err.into()) }
}

fn add_merge(t: &T, p: &Path) -> Res<Uuid> {
    let staged = p.with_extension("staged");
    let uuid = stage(t, p, &staged, true)?;
    merge(t, p, &staged)?;
    fs::remove_file(staged)?;
    Ok(uuid)
}

/// The new entry exists, as keepassxc-cli sees it, with all its values.
fn new_entry_ok(t: &T, p: &Path, uuid: Uuid) -> bool {
    let path = format!("{}/New entry", group_path(&open(p).unwrap()));
    let shown =
        t.kx.must(&["show", "-q", "-s", "--all", s(p), &path], &pw());
    [
        uuid.to_string().as_str(),
        NEW_PW,
        "new-user",
        "https://new.example.com",
    ]
    .iter()
    .all(|v| shown.contains(v))
}

/// The real changes under one of these places.
fn under(c: &Changes, places: &[&[&str]]) -> Vec<diff::Change> {
    let here = |c: &&diff::Change| places.iter().any(|p| c.key.starts_with(&to_key(p)));
    c.real.iter().filter(here).cloned().collect()
}

fn adding(t: &mut T) {
    type Add = fn(&T, &Path) -> Res<Uuid>;
    let methods: [(&str, Add); 3] = [
        ("crate", add_crate),
        ("cli-add", add_cli),
        ("cli-merge", add_merge),
    ];
    let names: Vec<_> = t.fx.list.iter().map(|f| f.0).collect();
    for name in &names {
        let p = t.copy(name);
        let before = views(&t.kx, &p);
        t.kx.must(&["mkdir", "-q", s(&p), "Probe"], &pw());
        let db = open(&p).unwrap();
        let probe = group_id(&db, "Probe").uuid();
        let c = changes(&before, &views(&t.kx, &p), Some(Added::Group(probe)));
        let (files, shown) = t.files(name, &p);
        t.report(
            &format!("A0 {name}"),
            c.only_keepassxc() && files,
            "control: when KeePassXC adds a group, only its own fields change",
            &format!(
                "attachments correct in KeePassXC: {shown}\n{}",
                lines(&c.all())
            ),
        );
    }
    for (method, add) in methods {
        for name in &names {
            let p = t.copy(name);
            let before = views(&t.kx, &p);
            let (strict, data, detail) = match add(t, &p) {
                Err(e) => (false, false, format!("could not add: {e}")),
                Ok(uuid) => {
                    let added = Some(Added::Entry(uuid));
                    let c = changes(&before, &views(&t.kx, &p), added);
                    let there = new_entry_ok(t, &p, uuid);
                    let (files, shown) = t.files(name, &p);
                    let ok = there && files;
                    let head = format!(
                        "new entry correct: {there}; attachments correct in KeePassXC: {shown}"
                    );
                    (
                        ok && c.none(),
                        ok && c.only_keepassxc(),
                        format!(
                            "{head}\n{}\nKeePassXC's own fields:\n{}",
                            lines(&c.real),
                            lines(&c.own)
                        ),
                    )
                }
            };
            t.report(
                &format!("A1 {method}, {name}, strict"),
                strict,
                "one entry is added and nothing else changes",
                "",
            );
            t.report(
                &format!("A1 {method}, {name}, data"),
                data,
                "as strict, but KeePassXC's own fields may change",
                detail.trim(),
            );
        }
    }

    // keepass-rs only: rewrite without any edit, to separate its own losses.
    let p = t.copy("rich 4.1 AES-KDF");
    let before = views(&t.kx, &p);
    save(&open(&p).unwrap(), &p).unwrap();
    let c = changes(&before, &views(&t.kx, &p), None);
    let files = t.attachments_ok(&p);
    t.report(
        "A2",
        c.none() && files,
        "keepass-rs: opening and saving without an edit changes nothing",
        &format!(
            "attachments correct in KeePassXC: {files}\n{}",
            lines(&c.all())
        ),
    );

    // Header data that KeePassXC uses for a public name, colour and icon.
    let mut db = open(t.fx.path("rich 4.1 Argon2id")).unwrap();
    let mut public = keepass::config::VariantDictionary::new();
    public.set("KPXC_PUBLIC_NAME", "Synthetic".to_string());
    for name in fixture::field_names() {
        public.set(name, "kept".to_string());
    }
    db.config.public_custom_data = Some(public);
    for (method, add) in methods {
        let p = t.fresh().join("db.kdbx");
        save(&db, &p).unwrap();
        let before = views(&t.kx, &p);
        let uuid = add(t, &p).unwrap();
        let after = views(&t.kx, &p);
        let list = under(
            &changes(&before, &after, Some(Added::Entry(uuid))),
            &[&["config", "public_custom_data"]],
        );
        let there = fixture::field_names().iter().all(|name| {
            let start = to_key(&["config", "public_custom_data", name]);
            before.b.keys().any(|k| k.starts_with(&start))
        });
        assert!(there, "the header data must be in view B");
        t.report(
            &format!("A3 {method}"),
            list.is_empty(),
            "public custom data in the header is kept",
            &lines(&list),
        );
    }

    // merge: four traps.
    let p = t.copy("rich 4.1 Argon2id");
    let staged = p.with_extension("staged");
    let before = views(&t.kx, &p);
    let uuid = stage(t, &p, &staged, false).unwrap();
    merge(t, &p, &staged).unwrap();
    let c = changes(&before, &views(&t.kx, &p), Some(Added::Entry(uuid)));
    t.report(
        "A4",
        c.only_keepassxc(),
        "merge: a group in the small database with new times changes nothing else",
        &lines(&c.real),
    );

    for (test, saved_by_keepassxc) in [("A5", false), ("A6", true)] {
        let p = t.copy("rich 4.1 Argon2id");
        let staged = p.with_extension("staged");
        let before = views(&t.kx, &p);
        let uuid = stage(t, &p, &staged, true).unwrap();
        if saved_by_keepassxc {
            // This adds custom data to the small database.
            t.kx.must(&["mkdir", "-q", s(&staged), "Probe"], &pw());
        }
        merge_slowly(&t.kx, &p, &staged);
        let list = under(
            &changes(&before, &views(&t.kx, &p), Some(Added::Entry(uuid))),
            &[&["Meta", "CustomData"], &["meta", "custom_data"]],
        );
        let who = if saved_by_keepassxc {
            "has custom data from a KeePassXC save"
        } else {
            "has no custom data"
        };
        t.report(
            test,
            list.is_empty(),
            &format!("merge: database custom data is kept, small database {who}"),
            &lines(&list),
        );
    }

    let p = t.fresh().join("db.kdbx");
    let mut db = open(t.fx.path("rich 4.1 Argon2id")).unwrap();
    db.deleted_objects.insert(id(0x207), Some(Times::now()));
    save(&db, &p).unwrap();
    let before = views(&t.kx, &p);
    let uuid = add_merge(t, &p).unwrap();
    let c = changes(&before, &views(&t.kx, &p), Some(Added::Entry(uuid)));
    let kept = resolve(&open(&p).unwrap(), id(0x207)) != Found::Missing;
    t.report(
        "A7",
        kept && c.only_keepassxc(),
        "merge: a live entry that is also in DeletedObjects is kept, and nothing else changes",
        &format!("entry kept: {kept}\n{}", lines(&c.real)),
    );

    // Ways to find the UUID after `add`.
    let p = t.copy("rich 4.1 Argon2id");
    let uuid = add_cli(t, &p);
    t.report(
        "U1",
        uuid.is_ok(),
        "cli-add: exactly one new UUID when the copy is private",
        &format!("{uuid:?}"),
    );
    let shown = t.kx.must(
        &["show", "-q", "--all", s(&p), "Site/Switches/New entry"],
        &pw(),
    );
    t.report(
        "U2",
        shown.contains(&uuid.unwrap().to_string()),
        "cli: `show --all` prints the UUID for a path",
        "",
    );
    let shown =
        t.kx.must(&["show", "-q", "--all", s(&p), "Routers/Twin"], &pw());
    let hits = fixture::TWINS.map(|n| shown.contains(&id(n).to_string()));
    t.report(
        "U3",
        hits == [true, true],
        "cli: `show` by path reports both entries with the same title",
        &format!("matched: {hits:?}"),
    );
    let o = t.kx.run(
        &["show", "-q", s(&p), &id(fixture::ROUTER).to_string()],
        &pw(),
    );
    t.report("U4", o.ok, "cli: `show` accepts a UUID", o.err.trim());
    let o = t.kx.run(&["add", "-q", s(&p), "Site/Switches/a/b"], &pw());
    t.report(
        "U5",
        o.ok,
        "cli-add: a title can contain a slash",
        o.err.trim(),
    );

    // What `ps` shows while the CLI waits for a password on stdin.
    let p = t.copy("rich 4.1 Argon2id");
    let args_of = |args: &[&str], stdin: &str| {
        let mut child = t.kx.spawn(args);
        let mut pipe = child.stdin.take().unwrap();
        pipe.write_all(stdin.as_bytes()).unwrap();
        pipe.flush().unwrap();
        let o = Command::new("/bin/ps")
            .args(["-ww", "-o", "args=", "-p", &child.id().to_string()])
            .output()
            .unwrap();
        let running = child.try_wait().unwrap().is_none();
        child.kill().unwrap();
        child.wait().unwrap();
        assert!(running && !o.stdout.is_empty());
        let ps = String::from_utf8_lossy(&o.stdout).into_owned();
        assert!(
            ps.contains(args[0]) && ps.contains(s(&p)),
            "ps must show this command"
        );
        ps
    };
    let ps = args_of(
        &[
            "add",
            "-q",
            "-p",
            "-u",
            "new-user",
            "--url",
            "https://new.example.com",
            s(&p),
            "Site/Switches/New entry",
        ],
        &pw(),
    );
    let seen = |ps: &str| {
        ["new-user", "new.example.com", "New entry", "throwaway"]
            .map(|v| format!("{v}: {}", ps.contains(v)))
            .join(", ")
    };
    let private = |ps: &str| {
        !["new-user", "new.example.com", "New entry", "throwaway"]
            .iter()
            .any(|v| ps.contains(v))
    };
    t.report(
        "V1 cli-add",
        private(&ps),
        "no entry value or password is visible in the arguments",
        &seen(&ps),
    );
    let staged = p.with_extension("staged");
    stage(t, &p, &staged, true).unwrap();
    let ps = args_of(&["merge", "-q", s(&p), s(&staged)], "");
    t.report(
        "V1 cli-merge",
        private(&ps),
        "no entry value or password is visible in the arguments",
        &seen(&ps),
    );
}

// ---- Conflicts ----

/// The bytes for a commit: the method runs on a private copy, never on the
/// live file, and the result is checked before it is used.
fn candidate(t: &mut T, base: &[u8]) -> Vec<u8> {
    let p = t.fresh().join("work.kdbx");
    fs::write(&p, base).unwrap();
    let before = views(&t.kx, &p);
    let uuid = add_merge(t, &p).unwrap();
    let c = changes(&before, &views(&t.kx, &p), Some(Added::Entry(uuid)));
    assert!(
        c.only_keepassxc(),
        "unexpected changes:\n{}",
        lines(&c.real)
    );
    assert!(t.attachments_ok(&p), "an attachment changed");
    fs::read(&p).unwrap()
}

struct Case {
    db: PathBuf,
    state: PathBuf,
    base: Vec<u8>,
    new: Vec<u8>,
}

impl Case {
    fn new(t: &mut T) -> Case {
        let db = t.copy("rich 4.1 Argon2id");
        let base = fs::read(&db).unwrap();
        let new = candidate(t, &base);
        Case {
            db,
            state: t.fresh(),
            base,
            new,
        }
    }

    fn run(&self, swap: Swap, hook: &mut dyn FnMut(Step)) -> std::io::Result<Outcome> {
        commit(&self.db, &self.base, &self.new, &self.state, swap, hook)
    }
}

/// Runs the commit in a child process that exits at `step`.
fn crash(c: &Case, swap: Swap, step: Step) {
    let files = [("base", &c.base), ("new", &c.new)].map(|(n, b)| {
        let p = c.state.join(n);
        fs::write(&p, b).unwrap();
        p
    });
    let status = Command::new(std::env::current_exe().unwrap())
        .args([
            "crash",
            &format!("{swap:?}"),
            &format!("{step:?}"),
            s(&c.db),
            s(&files[0]),
            s(&files[1]),
            s(&c.state),
        ])
        .status()
        .unwrap();
    assert_eq!(status.code(), Some(42), "the child must stop at {step:?}");
}

fn ours(t: &T, p: &Path) -> bool {
    t.has(p, "Site/Switches/New entry")
}

fn conflicts(t: &mut T) {
    for swap in [Swap::Rename, Swap::Exchange] {
        let c = Case::new(t);
        let r = c.run(swap, &mut |_| ()).unwrap();
        let ok = r == Outcome::Committed
            && ours(t, &c.db)
            && fs::read(c.state.join("backup")).unwrap() == c.base;
        t.report(
            &format!("C1 {swap:?}"),
            ok,
            "without a conflict, the entry is saved and the backup matches the old file",
            "",
        );

        let c = Case::new(t);
        let r = c
            .run(swap, &mut |st| {
                if st == Step::TempSynced {
                    t.other_writer(&c.db, "Other")
                }
            })
            .unwrap();
        let ok = r == Outcome::Conflict && t.has(&c.db, "Other") && !temp_path(&c.db).exists();
        t.report(
            &format!("C2 {swap:?}"),
            ok,
            "a change before the check is found, and the live file is not touched",
            &format!("{r:?}"),
        );

        // keepassxc-cli saves by replacing the file, as KeePassXC does by default.
        let c = Case::new(t);
        let r = c
            .run(swap, &mut |st| {
                if st == Step::Checked {
                    t.other_writer(&c.db, "Other")
                }
            })
            .unwrap();
        let (live, backup) = (
            t.has(&c.db, "Other"),
            t.has(&c.state.join("backup"), "Other"),
        );
        t.report(
            &format!("C3 {swap:?}"),
            live,
            "a change between the check and the replacement is not lost",
            &format!("{r:?}; other entry in live file: {live}, in backup: {backup}"),
        );

        // A sync tool renames a newer version over the file in the same gap.
        let c = Case::new(t);
        let synced = c.db.with_file_name("incoming");
        fs::write(&synced, &c.base).unwrap();
        t.other_writer(&synced, "Synced");
        let r = c
            .run(swap, &mut |st| {
                if st == Step::Checked {
                    fs::rename(&synced, &c.db).unwrap()
                }
            })
            .unwrap();
        let live = t.has(&c.db, "Synced");
        t.report(
            &format!("C4 {swap:?}"),
            live,
            "an atomic replacement by a sync tool in the same gap is not lost",
            &format!("{r:?}; synced entry in live file: {live}"),
        );

        // A stale version arrives after the commit.
        let c = Case::new(t);
        let r = c.run(swap, &mut |_| ()).unwrap();
        let incoming = c.db.with_file_name("incoming");
        fs::write(&incoming, &c.base).unwrap();
        fs::rename(&incoming, &c.db).unwrap();
        let (live, kept) = (ours(t, &c.db), ours(t, &c.state.join("candidate")));
        t.report(
            &format!("C5 {swap:?}"),
            live,
            "our entry survives a stale version that arrives after the commit",
            &format!("{r:?}; our entry in live file: {live}, in candidate copy: {kept}"),
        );

        // A program that writes in place through a file opened earlier.
        let c = Case::new(t);
        let mut open_file = fs::OpenOptions::new().write(true).open(&c.db).unwrap();
        let mut late = fs::read(&c.db).unwrap();
        late.extend_from_slice(b"late write");
        let last = if swap == Swap::Rename {
            Step::Replaced
        } else {
            Step::DisplacedChecked
        };
        let r = c
            .run(swap, &mut |st| {
                if st == last {
                    open_file.write_all(&late).unwrap()
                }
            })
            .unwrap();
        let found = [&c.db, &c.state.join("backup"), &temp_path(&c.db)]
            .iter()
            .any(|p| fs::read(p).is_ok_and(|b| b == late));
        t.report(
            &format!("C6 {swap:?}"),
            found,
            "a late in-place write through an old file handle is not lost",
            &format!("{r:?}; written bytes found in any file: {found}"),
        );

        // A real process exit at each step, without cleanup.
        for step in STEPS
            .into_iter()
            .filter(|s| swap == Swap::Exchange || *s != Step::DisplacedChecked)
        {
            let c = Case::new(t);
            crash(&c, swap, step);
            let live = fs::read(&c.db).unwrap();
            let state = if live == c.base {
                "old"
            } else if live == c.new {
                "new"
            } else {
                "damaged"
            };
            let backup = fs::read(c.state.join("backup")).unwrap() == c.base;
            let opens = t.kx.run(&["ls", "-q", s(&c.db)], &pw()).ok;
            let temp = temp_path(&c.db).exists();
            t.report(
                &format!("C7 {swap:?} {step:?}"),
                state != "damaged" && opens && backup,
                "after a crash, the live file is complete and the backup is valid",
                &format!("live file: {state}; temporary file left: {temp}"),
            );
        }
    }

    // Another writer's change lands in the gap, and we crash right after it.
    for swap in [Swap::Rename, Swap::Exchange] {
        let c = Case::new(t);
        let incoming = c.db.with_file_name("incoming");
        fs::write(&incoming, &c.base).unwrap();
        t.other_writer(&incoming, "Synced");
        crash(&c, swap, Step::Replaced);
        let (live, temp) = (t.has(&c.db, "Synced"), temp_path(&c.db));
        let kept = temp.exists() && t.has(&temp, "Synced");
        t.report(
            &format!("C11 {swap:?}"),
            live || kept,
            "a crash right after replacing another writer's change does not lose it",
            &format!("in live file: {live}, in temporary file: {kept}"),
        );
    }

    // After an exchange the change is live again, but three writers leave two versions.
    let c = Case::new(t);
    let r = c
        .run(Swap::Exchange, &mut |st| match st {
            Step::Checked => t.other_writer(&c.db, "Second"),
            Step::Replaced => t.other_writer(&c.db, "Third"),
            _ => (),
        })
        .unwrap();
    let kept = temp_path(&c.db);
    let (second, third) = (
        t.has(&c.db, "Second"),
        kept.exists() && t.has(&kept, "Third"),
    );
    t.report(
        "C8",
        second && third,
        "Exchange, three writers: every version still exists",
        &format!(
            "{r:?}; second writer in live file: {second}; third writer in the kept file: {third}"
        ),
    );
    let live = t.has(&c.db, "Third");
    t.report(
        "C9",
        live,
        "Exchange, three writers: every change is in the live file",
        &format!("third writer in live file: {live}"),
    );

    // Locks only help between programs that use them.
    let c = Case::new(t);
    let lock = File::open(&c.db).unwrap();
    lock.lock().unwrap();
    let second = File::open(&c.db).unwrap().try_lock().is_err();
    let o = t.kx.run(&["add", "-q", s(&c.db), "Ignores lock"], &pw());
    let written = t.has(&c.db, "Ignores lock");
    t.report(
        "C10",
        !written,
        "an exclusive flock stops keepassxc-cli from writing",
        &format!(
            "a second flock was refused: {second}; CLI ok: {}; its entry was written: {written}",
            o.ok
        ),
    );
    drop(lock);

    // Targets that must not be replaced.
    let chmod = |p: &Path, mode| fs::set_permissions(p, fs::Permissions::from_mode(mode)).unwrap();
    let c = Case::new(t);
    chmod(&c.db, 0o444);
    let r = c.run(Swap::Exchange, &mut |_| ()).unwrap();
    t.report(
        "F1 commit",
        r == Outcome::Refused("read-only") && fs::read(&c.db).unwrap() == c.base,
        "a read-only file is refused and unchanged",
        &format!("{r:?}"),
    );
    let o = t.kx.run(&["add", "-q", s(&c.db), "Into read-only"], &pw());
    let same = fs::read(&c.db).unwrap() == c.base;
    t.report(
        "F1 cli-add",
        !o.ok && same,
        "a read-only file is refused and unchanged",
        &format!("ok: {}; unchanged: {same}; {}", o.ok, o.err.trim()),
    );

    let c = Case::new(t);
    let dir = c.db.parent().unwrap();
    chmod(dir, 0o555);
    let r = c.run(Swap::Exchange, &mut |_| ());
    chmod(dir, 0o755);
    let backup = fs::read(c.state.join("backup")).unwrap() == c.base;
    t.report(
        "F2",
        r.is_err() && fs::read(&c.db).unwrap() == c.base && backup,
        "a read-only directory fails, and the file is unchanged",
        &format!("{r:?}"),
    );

    let c = Case::new(t);
    fs::hard_link(&c.db, c.db.with_file_name("second-name")).unwrap();
    let r = c.run(Swap::Exchange, &mut |_| ()).unwrap();
    t.report(
        "F3",
        r == Outcome::Refused("hard links") && fs::read(&c.db).unwrap() == c.base,
        "a file with a second hard link is refused",
        &format!("{r:?}"),
    );

    // Permissions, extended attributes and symlinks, for our commit and for the CLI.
    for who in ["commit", "cli-add"] {
        let c = Case::new(t);
        chmod(&c.db, 0o640);
        xattr::set(&c.db, "user.lab", b"kept").unwrap();
        let link = t.fresh().join("link.kdbx");
        std::os::unix::fs::symlink(&c.db, &link).unwrap();
        if who == "commit" {
            assert_eq!(
                commit(
                    &link,
                    &c.base,
                    &c.new,
                    &c.state,
                    Swap::Exchange,
                    &mut |_| ()
                )
                .unwrap(),
                Outcome::Committed
            );
        } else {
            t.other_writer(&link, "Other");
        }
        let changed = fs::read(&c.db).unwrap() != c.base;
        let mode = fs::metadata(&c.db).unwrap().mode() & 0o777;
        let attr = xattr::get(&c.db, "user.lab").unwrap();
        let is_link = fs::symlink_metadata(&link)
            .unwrap()
            .file_type()
            .is_symlink();
        t.report(
            &format!("M1 {who}"),
            changed && mode == 0o640,
            "permissions are kept",
            &format!("{mode:o}"),
        );
        t.report(
            &format!("M2 {who}"),
            changed && attr.as_deref() == Some(b"kept"),
            "extended attributes are kept",
            &format!("{:?}", attr.map(|a| a.len())),
        );
        t.report(
            &format!("M3 {who}"),
            changed && is_link,
            "a symlink stays, and its target is updated",
            "",
        );
    }
}

// ---- Adding, method 2 ----

fn separate(t: &mut T) {
    let main = t.copy("rich 4.1 Argon2id");
    let dir = main.parent().unwrap().to_path_buf();
    let (h, m) = (hash(&main).unwrap(), fs::metadata(&main).unwrap());
    // With no write access to the file or its directory, a write to main fails.
    fs::set_permissions(&main, fs::Permissions::from_mode(0o444)).unwrap();
    fs::set_permissions(&dir, fs::Permissions::from_mode(0o555)).unwrap();

    let own = t.fresh().join("leyline.kdbx");
    let mut db = Database::new();
    db.config.kdf_config = fixture::argon2(true);
    db.root_mut().name = "Leyline".into();
    // keepass-rs leaves these out, and KeePassXC then shows the time of reading.
    let now = Some(Times::now());
    let meta = &mut db.meta;
    (
        meta.database_name_changed,
        meta.database_description_changed,
        meta.default_username_changed,
    ) = (now, now, now);
    (meta.entry_templates_group_changed, meta.recyclebin_changed) = (now, now);
    (meta.master_key_changed, meta.settings_changed) = (now, now);
    save(&db, &own).unwrap();
    let mut ids = Vec::new();
    let mut all_kept = true;
    let mut lost = Vec::new();
    for title in ["first", "second", "third"] {
        let before = views(&t.kx, &own);
        let mut db = open(&own).unwrap();
        let uuid = Uuid::new_v4();
        db.root_mut()
            .add_entry_with_id(uuid.into())
            .unwrap()
            .set_unprotected(fields::TITLE, title);
        let mut bytes = Vec::new();
        db.save(&mut bytes, key()).unwrap();
        let base = fs::read(&own).unwrap();
        let state = t.fresh();
        assert_eq!(
            commit(&own, &base, &bytes, &state, Swap::Exchange, &mut |_| ()).unwrap(),
            Outcome::Committed
        );
        // Only keepass-rs saves this file, so nothing else may change at all.
        let added = Some(Added::Entry(uuid));
        lost.extend(changes(&before, &views(&t.kx, &own), added).all());
        all_kept &= t.has(&own, title);
        ids.push(uuid);
    }
    let db = open(&own).unwrap();
    let found = ids
        .iter()
        .zip(["first", "second", "third"])
        .all(|(u, n)| resolve(&db, *u) == Found::Live(n.into()));
    t.report(
        "S1",
        all_kept && found && lost.is_empty(),
        "three adds to the separate database keep earlier entries, and keepassxc-cli reads them",
        &lines(&lost),
    );
    let main_db = open(&main).unwrap();
    let both = resolve(&main_db, id(fixture::ROUTER)) != Found::Missing
        && ids.iter().all(|u| resolve(&main_db, *u) == Found::Missing);
    fs::set_permissions(&dir, fs::Permissions::from_mode(0o755)).unwrap();
    let m2 = fs::metadata(&main).unwrap();
    let same = h == hash(&main).unwrap()
        && (m.ino(), m.mtime(), m.mtime_nsec()) == (m2.ino(), m2.mtime(), m2.mtime_nsec());
    t.report(
        "S2",
        both && same,
        "the main database, which was not writable, is read and stays unchanged",
        "",
    );

    // A person can still save the separate database in KeePassXC.
    for swap in [Swap::Rename, Swap::Exchange] {
        let copy = t.fresh().join("leyline.kdbx");
        fs::copy(&own, &copy).unwrap();
        let mut db = open(&copy).unwrap();
        db.root_mut()
            .add_entry()
            .set_unprotected(fields::TITLE, "fourth");
        let mut bytes = Vec::new();
        db.save(&mut bytes, key()).unwrap();
        let (base, state) = (fs::read(&copy).unwrap(), t.fresh());
        let r = commit(&copy, &base, &bytes, &state, swap, &mut |st| {
            if st == Step::Checked {
                t.other_writer(&copy, "By hand")
            }
        })
        .unwrap();
        let live = t.has(&copy, "By hand");
        t.report(
            &format!("S3 {swap:?}"),
            live,
            "a save by hand in the separate database, inside the gap, is not lost",
            &format!("{r:?}; entry made by hand in live file: {live}"),
        );
    }
}

// ---- Helpers for MANUAL.md ----

/// `manual setup DIR` makes the lab. `manual add DB TITLE [pause]` adds an
/// entry as a commit with Exchange. `manual list DB` shows titles and UUIDs.
fn manual(args: &[String]) {
    let path = PathBuf::from(&args[1]);
    let lab = if args[0] == "setup" {
        path.clone()
    } else {
        path.parent().unwrap().into()
    };
    let kx = Kx::new(&lab.join("cli"));
    match args[0].as_str() {
        "setup" => {
            let fx = fixture::build(&kx, &lab.join("fixtures"));
            let mut db = open(fx.path("rich 4.1 Argon2id")).unwrap();
            let mut root = db.root_mut();
            let mut group = root.add_group();
            group.name = "AutoOpen".into();
            let mut e = group.add_entry();
            e.set_unprotected(fields::TITLE, "Leyline database");
            e.set_unprotected(fields::URL, "{DB_DIR}/leyline.kdbx");
            e.set_protected(fields::PASSWORD, PW);
            save(&db, &lab.join("main.kdbx")).unwrap();
            let mut own = Database::new();
            own.config.kdf_config = fixture::argon2(true);
            own.root_mut().name = "Leyline".into();
            own.root_mut().add_group().name = "Switches".into();
            save(&own, &lab.join("leyline.kdbx")).unwrap();
            fixture::settle(&kx, &lab.join("main.kdbx"), "Lab");
            fixture::settle(&kx, &lab.join("leyline.kdbx"), "Lab");
            println!("The password of both databases is: {PW}");
        }
        "add" => {
            let mut t = T {
                kx,
                dir: lab.join(format!("add-{}", std::process::id())),
                fx: Fixtures { list: vec![] },
                n: 0,
            };
            fs::create_dir(&t.dir).unwrap();
            let base = fs::read(&path).unwrap();
            let work = t.fresh().join("work.kdbx");
            fs::write(&work, &base).unwrap();
            let before = views(&t.kx, &work);
            let staged = work.with_extension("staged");
            let uuid = stage(&t, &work, &staged, true).unwrap();
            let mut db = open(&staged).unwrap();
            db.entry_mut(uuid.into())
                .unwrap()
                .set_unprotected(fields::TITLE, &args[2]);
            save(&db, &staged).unwrap();
            merge(&t, &work, &staged).unwrap();
            let c = changes(&before, &views(&t.kx, &work), Some(Added::Entry(uuid)));
            assert!(
                c.only_keepassxc(),
                "unexpected changes:\n{}",
                lines(&c.real)
            );
            let state = t.fresh();
            let r = commit(
                &path,
                &base,
                &fs::read(&work).unwrap(),
                &state,
                Swap::Exchange,
                &mut |st| {
                    if st == Step::Checked && args.get(3).is_some_and(|a| a == "pause") {
                        println!(
                            "Checked, not yet replaced. Save in KeePassXC, then press Enter here."
                        );
                        std::io::stdin().read_line(&mut String::new()).unwrap();
                    }
                },
            );
            println!(
                "{r:?}\nnew UUID: {uuid}\nbackup and candidate: {}",
                state.display()
            );
        }
        "list" => {
            let db = open(&path).unwrap();
            let mut rows: Vec<_> = entry_ids(&views(&kx, &path))
                .into_iter()
                .map(|u| format!("{u} {:?}", resolve(&db, u)))
                .collect();
            rows.sort();
            println!("{}", rows.join("\n"));
        }
        other => panic!("unknown command {other}"),
    }
}

fn main() {
    let args: Vec<String> = std::env::args().collect();
    if args[1] == "manual" {
        return manual(&args[2..]);
    }
    if args[1] == "crash" {
        let swap = if args[2] == "Rename" {
            Swap::Rename
        } else {
            Swap::Exchange
        };
        let read = |i: usize| fs::read(&args[i]).unwrap();
        let incoming = Path::new(&args[4]).with_file_name("incoming");
        let mut hook = |st: Step| {
            if st == Step::Checked && incoming.exists() {
                fs::rename(&incoming, &args[4]).unwrap();
            }
            if format!("{st:?}") == args[3] {
                std::process::exit(42);
            }
        };
        commit(
            Path::new(&args[4]),
            &read(5),
            &read(6),
            Path::new(&args[7]),
            swap,
            &mut hook,
        )
        .unwrap();
        return;
    }
    let dir = PathBuf::from(&args[1]);
    let kx = Kx::new(&dir);
    let fx = fixture::build(&kx, &dir.join("fixtures"));
    let mut t = T { kx, dir, fx, n: 0 };
    // The fixture must hold what the comparison is meant to protect.
    let v: Views = views(&t.kx, t.fx.path("rich 4.1 Argon2id"));
    let dump: String =
        v.a.iter()
            .map(|(k, v)| format!("{}={v}\n", k.join("/")))
            .collect();
    for part in [
        "lab icon",
        "LAB_DB",
        "lab-group",
        "lab-entry",
        "History/Entry/#3",
        "QualityCheck=False",
        "PreviousParentGroup",
        "Expires=True",
        "DeletionTime",
        "lab,router",
        "otpauth",
        "KeystrokeSequence",
    ] {
        assert!(dump.contains(part), "the fixture lost {part}");
    }
    for (name, path) in &t.fx.list {
        fixture::check(name, &views(&t.kx, path));
    }
    let rich = t.copy("rich 4.1 Argon2id");
    assert!(t.attachments_ok(&rich), "the fixture lost an attachment");
    reading(&mut t);
    generated(&mut t);
    controls::run(&mut t);
    adding(&mut t);
    conflicts(&mut t);
    separate(&mut t);
    println!("DONE");
}
