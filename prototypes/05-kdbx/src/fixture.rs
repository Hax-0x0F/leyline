//! Synthetic databases. Everything is made at run time.
use crate::diff::{Key, MODIFIED, SLUG, Views, b64, to_key};
use crate::{PW, kx::Kx, open, pw, save};
use keepass::db::{CustomDataItem, CustomDataValue, EntryId, GroupId, History, fields};
use keepass::{Database, config::KdfConfig};
use std::io::Write;
use std::path::{Path, PathBuf};
use uuid::Uuid;

pub const ROUTER: u64 = 0x201;
pub const TWINS: [u64; 2] = [0x202, 0x203];
pub const RENAMED: u64 = 0x204;
pub const MOVED: u64 = 0x205;
pub const DELETED: u64 = 0x206;
pub const BINNED: u64 = 0x208;
const ALIKE_ENTRY: u64 = 0x210;
const ALIKE_GROUP: u64 = 0x110;

pub fn id(n: u64) -> Uuid {
    format!("00000000-0000-4000-8000-{n:012x}").parse().unwrap()
}

fn i(n: u64) -> String {
    b64(&id(n))
}

/// User data with names like KeePassXC's own. The third name looks like a
/// whole place when it is joined to a path.
pub const ALIKE: [&str; 3] = [
    "KPXC_RANDOM_SLUG_NOTES",
    "_LAST_MODIFIED_BY_USER",
    "x/custom_data/_LAST_MODIFIED",
];
/// A valid date and a valid slug, so that only their place shows that they
/// are user data.
const DATE: &str = "Wed Jan 1 10:00:00 2025 GMT";

pub fn hex() -> String {
    "0123456789abcdef".repeat(8)
}

/// A date or a slug, depending on the name.
fn alike_value(key: &str) -> String {
    if key.contains(MODIFIED) {
        DATE.into()
    } else {
        hex()
    }
}

/// Names in the custom data of a group, an entry and a history item. Only the
/// database's own custom data has KeePassXC's slug, so here it is user data.
pub fn custom_names(database: bool) -> Vec<&'static str> {
    let own = (!database).then_some(SLUG);
    ALIKE.into_iter().chain(own).collect()
}

/// Names of entry string fields and attachments. Even the exact names are user
/// data there.
pub fn field_names() -> Vec<&'static str> {
    ALIKE.into_iter().chain([SLUG, MODIFIED]).collect()
}

fn times(month: u32, expires: &str) -> String {
    format!(
        "<Times><LastModificationTime>2025-0{month}-01T10:00:00Z</LastModificationTime><CreationTime>2024-01-01T10:00:00Z</CreationTime><LastAccessTime>2025-0{month}-02T10:00:00Z</LastAccessTime><ExpiryTime>2031-05-06T07:08:09Z</ExpiryTime><Expires>{expires}</Expires><UsageCount>{month}</UsageCount><LocationChanged>2024-02-01T10:00:00Z</LocationChanged></Times>"
    )
}

fn field(key: &str, value: &str, protected: bool) -> String {
    let p = if protected {
        " ProtectInMemory=\"True\""
    } else {
        ""
    };
    format!("<String><Key>{key}</Key><Value{p}>{value}</Value></String>")
}

fn data(key: &str, database: bool) -> String {
    let item = |key: &str, value: &str| {
        format!(
            "<Item><Key>{key}</Key><Value>{value}</Value><LastModificationTime>2025-01-05T10:00:00Z</LastModificationTime></Item>"
        )
    };
    let alike = custom_names(database);
    let alike = alike.iter().map(|k| item(k, &alike_value(k)));
    let items = [item(key, "kept")].into_iter().chain(alike);
    format!("<CustomData>{}</CustomData>", items.collect::<String>())
}

fn alike_fields() -> String {
    let field = |k: &&str| field(k, &alike_value(k), false);
    field_names().iter().map(field).collect()
}

fn alike_files(binary: usize) -> String {
    let file = |k: &&str| format!("<Binary><Key>{k}</Key><Value Ref=\"{binary}\"/></Binary>");
    field_names().iter().map(file).collect()
}

fn entry(n: u64, title: &str, month: u32, expires: &str, more: &str) -> String {
    let fields = [
        field("Title", title, false),
        field("UserName", &format!("user-{n:x}"), false),
        field("Password", &format!("throwaway-{n:x}-{month}"), true),
        field("URL", "https://host.example.com", false),
        field("Notes", "line 1&#10;line 2 — zażółć", false),
    ];
    format!(
        "<Entry><UUID>{}</UUID><IconID>3</IconID>{}{}{more}</Entry>",
        i(n),
        times(month, expires),
        fields.concat()
    )
}

fn group(n: u64, name: &str, inner: &str) -> String {
    format!(
        "<Group><UUID>{}</UUID><Name>{name}</Name><Notes>notes</Notes><IconID>48</IconID>{}<IsExpanded>False</IsExpanded><DefaultAutoTypeSequence>{{PASSWORD}}</DefaultAutoTypeSequence><EnableAutoType>false</EnableAutoType><EnableSearching>true</EnableSearching>{inner}</Group>",
        i(n),
        times(5, "False")
    )
}

/// Sets every field that KeePassXC can write, so that a loss is visible.
fn xml() -> String {
    const PNG: &str = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGMQaPgPAAIzAZDtHsO2AAAAAElFTkSuQmCC";
    let icon = i(0x900);
    let old = |m: u32| {
        let file = if m == 2 {
            "<Binary><Key>old.txt</Key><Value Ref=\"1\"/></Binary>".to_string() + &alike_files(1)
        } else {
            String::new()
        };
        entry(
            ROUTER,
            &format!("Router {m}"),
            m,
            "False",
            &[
                field("Custom secret", &format!("old-{m}"), true),
                alike_fields(),
                file,
                data("lab-history", false),
            ]
            .concat(),
        )
    };
    let router = [
        field("Custom plain", "plain-value", false),
        field("Custom secret", "secret-value", true),
        field("Empty", "", false),
        field("Spaces", "  kept  ", false),
        field("otp", "otpauth://totp/x?secret=JBSWY3DPEHPK3PXP", true),
        alike_fields(),
        alike_files(0),
        format!("<ForegroundColor>#112233</ForegroundColor><BackgroundColor>#445566</BackgroundColor><OverrideURL>override</OverrideURL><Tags>lab;router</Tags><CustomIconUUID>{icon}</CustomIconUUID><QualityCheck>False</QualityCheck><PreviousParentGroup>{}</PreviousParentGroup>", i(0x103)),
        "<Binary><Key>now.txt</Key><Value Ref=\"0\"/></Binary><AutoType><Enabled>False</Enabled><DataTransferObfuscation>1</DataTransferObfuscation><DefaultSequence>{USERNAME}</DefaultSequence><Association><Window>Example*</Window><KeystrokeSequence>{PASSWORD}</KeystrokeSequence></Association></AutoType>".into(),
        data("lab-entry", false),
        format!("<History>{}{}{}</History>", old(1), old(2), old(3)),
    ];
    let plain = |n, title| entry(n, title, 6, "False", "");
    let switches = group(
        0x102,
        "Switches",
        &[
            plain(RENAMED, "To rename"),
            plain(MOVED, "To move"),
            plain(DELETED, "To delete"),
        ]
        .concat(),
    );
    let routers = [
        format!("<Tags>lab-group</Tags><CustomIconUUID>{icon}</CustomIconUUID>"),
        data("lab-group", false),
        entry(ROUTER, "Router", 6, "True", &router.concat()),
        plain(TWINS[0], "Twin"),
        plain(TWINS[1], "Twin"),
    ];
    let root = [
        plain(0x200, "Root entry"),
        group(0x101, "Routers", &routers.concat()),
        group(0x105, "Site", &switches),
        group(0x103, "Empty group", ""),
        group(0x104, "Templates", &plain(0x207, "Template")),
        group(0x1ff, "Recycle Bin", &plain(BINNED, "Deleted by hand")),
    ];
    let when = "2025-01-01T10:00:00Z";
    format!(
        "<?xml version=\"1.0\" encoding=\"UTF-8\"?><KeePassFile><Meta><DatabaseName>Synthetic lab</DatabaseName><DatabaseNameChanged>{when}</DatabaseNameChanged><DatabaseDescription>Throwaway</DatabaseDescription><DatabaseDescriptionChanged>{when}</DatabaseDescriptionChanged><DefaultUserName>nobody</DefaultUserName><DefaultUserNameChanged>{when}</DefaultUserNameChanged><MaintenanceHistoryDays>123</MaintenanceHistoryDays><Color>#ABCDEF</Color><MasterKeyChanged>{when}</MasterKeyChanged><MasterKeyChangeRec>400</MasterKeyChangeRec><MasterKeyChangeForce>800</MasterKeyChangeForce><MemoryProtection><ProtectTitle>False</ProtectTitle><ProtectUserName>False</ProtectUserName><ProtectPassword>True</ProtectPassword><ProtectURL>False</ProtectURL><ProtectNotes>False</ProtectNotes></MemoryProtection><CustomIcons><Icon><UUID>{icon}</UUID><Name>lab icon</Name><LastModificationTime>{when}</LastModificationTime><Data>{PNG}</Data></Icon></CustomIcons><RecycleBinEnabled>True</RecycleBinEnabled><RecycleBinUUID>{}</RecycleBinUUID><RecycleBinChanged>{when}</RecycleBinChanged><EntryTemplatesGroup>{}</EntryTemplatesGroup><EntryTemplatesGroupChanged>{when}</EntryTemplatesGroupChanged><HistoryMaxItems>7</HistoryMaxItems><HistoryMaxSize>1048576</HistoryMaxSize><SettingsChanged>{when}</SettingsChanged><Binaries><Binary ID=\"0\">bm93</Binary><Binary ID=\"1\">b2xk</Binary></Binaries>{}</Meta><Root>{}<DeletedObjects><DeletedObject><UUID>{}</UUID><DeletionTime>{when}</DeletionTime></DeletedObject></DeletedObjects></Root></KeePassFile>",
        i(0x1ff),
        i(0x104),
        data("LAB_DB", true),
        group(0x100, "Root", &root.concat()),
        i(0x2ff)
    )
}

/// The default Argon2 version, so that no extra crate is needed.
pub fn argon2(id: bool) -> KdfConfig {
    let KdfConfig::Argon2 { version, .. } = Database::new().config.kdf_config else {
        unreachable!()
    };
    let (iterations, memory, parallelism) = (2, 8 * 1024 * 1024, 2);
    if id {
        KdfConfig::Argon2id {
            iterations,
            memory,
            parallelism,
            version,
        }
    } else {
        KdfConfig::Argon2 {
            iterations,
            memory,
            parallelism,
            version,
        }
    }
}

/// KeePassXC makes the last write, as in a database edited by hand. Its first
/// save of a file from another program also writes out default values.
pub fn settle(kx: &Kx, db: &Path, group: &str) {
    kx.must(
        &["mkdir", "-q", db.to_str().unwrap(), group],
        &format!("{PW}\n"),
    );
}

/// KeePassXC sets `_LAST_MODIFIED` to the time of reading, in whole seconds.
/// The delay makes the small database open in a later second, as a slow KDF
/// often would.
pub fn merge_slowly(kx: &Kx, p: &Path, staged: &Path) {
    let mut child = kx.spawn(&["merge", "-q", p.to_str().unwrap(), staged.to_str().unwrap()]);
    let mut pipe = child.stdin.take().unwrap();
    pipe.write_all(pw().as_bytes()).unwrap();
    std::thread::sleep(std::time::Duration::from_millis(2500));
    pipe.write_all(pw().as_bytes()).unwrap();
    drop(pipe);
    assert!(child.wait().unwrap().success());
}

/// The same lookalikes as in the rich fixture. KDBX 3.1 has no custom data on
/// groups and entries, so without `full` only the database has it.
fn add_alike(db: &mut Database, full: bool) {
    let custom = |names: Vec<&'static str>| {
        names.into_iter().map(|k| {
            let value = Some(CustomDataValue::String(alike_value(k)));
            let item = CustomDataItem {
                value,
                last_modification_time: None,
            };
            (k.to_string(), item)
        })
    };
    db.meta.custom_data.extend(custom(custom_names(true)));
    let mut root = db.root_mut();
    let mut e = root
        .add_entry_with_id(EntryId::from(id(ALIKE_ENTRY)))
        .unwrap();
    e.set_unprotected(fields::TITLE, "Lookalikes");
    for name in field_names() {
        e.set_unprotected(name, alike_value(name));
        e.add_attachment(name, keepass::db::Value::unprotected(b"kept".to_vec()));
    }
    if full {
        e.custom_data.extend(custom(custom_names(false)));
    }
    let old = (*e).clone();
    e.history
        .get_or_insert_with(History::default)
        .add_entry(old);
    if full {
        let group = GroupId::from(id(ALIKE_GROUP));
        let mut g = root.add_group_with_id(group).unwrap();
        g.name = "Lookalike group".into();
        g.custom_data.extend(custom(custom_names(false)));
    }
}

/// Where the lookalikes are in a fixture.
pub struct Places {
    /// Not in KDBX 3.1.
    pub group: Option<Uuid>,
    pub entry: Uuid,
    pub history: usize,
    /// The history item with attachments.
    pub old_files: usize,
}

pub fn places(name: &str) -> Places {
    if name.starts_with("rich") {
        Places {
            group: Some(id(0x101)),
            entry: id(ROUTER),
            history: 3,
            old_files: 1,
        }
    } else {
        Places {
            group: name.contains("4.0").then(|| id(ALIKE_GROUP)),
            entry: id(ALIKE_ENTRY),
            history: 1,
            old_files: 0,
        }
    }
}

/// An object in view A and in view B. `history` is the number of a history item.
pub fn object(u: Uuid, entry: bool, history: Option<usize>) -> [Key; 2] {
    let (tag, map) = if entry {
        ("Entry", "entries")
    } else {
        ("Group", "groups")
    };
    let mut a = to_key(&[tag, &format!("={}", b64(&u))]);
    let mut b = to_key(&[map, &u.to_string()]);
    if let Some(i) = history {
        a.extend(to_key(&["History", "Entry"]));
        if i > 0 {
            a.push(format!("#{}", i + 1));
        }
        b.extend(to_key(&["history", "entries", &i.to_string()]));
    }
    [a, b]
}

/// A place inside an object, in view A and in view B.
pub fn inside(object: &[Key; 2], a: &[&str], b: &[&str]) -> [Key; 2] {
    [
        [&object[0][..], &to_key(a)].concat(),
        [&object[1][..], &to_key(b)].concat(),
    ]
}

pub fn custom_item(object: &[Key; 2], name: &str) -> [Key; 2] {
    let a = ["CustomData", "Item", &format!("={name}")];
    inside(object, &a, &["custom_data", name])
}

pub fn string_field(object: &[Key; 2], name: &str) -> [Key; 2] {
    let a = ["String", &format!("={name}")];
    inside(object, &a, &["fields", name])
}

pub fn database() -> [Key; 2] {
    [to_key(&["Meta"]), to_key(&["meta"])]
}

/// Each lookalike has its exact value at its exact place in both views, so
/// that no test can pass because a fixture does not have it.
pub fn check(fixture: &str, v: &Views) {
    let has = |[a, b]: [Key; 2], value: &str| {
        let got = v.a.get(&a).map(String::as_str);
        assert_eq!(got, Some(value), "{fixture}: {a:?}");
        let value = serde_json::to_string(value).unwrap();
        assert_eq!(v.b.get(&b), Some(&value), "{fixture}: {b:?}");
    };
    let custom = |object: &[Key; 2], database: bool| {
        for name in custom_names(database) {
            let item = custom_item(object, name);
            has(inside(&item, &["Value"], &["value"]), &alike_value(name));
        }
    };
    custom(&database(), true);
    let p = places(fixture);
    if let Some(g) = p.group {
        custom(&object(g, false, None), false);
    }
    for history in std::iter::once(None).chain((0..p.history).map(Some)) {
        let e = object(p.entry, true, history);
        if p.group.is_some() {
            custom(&e, false);
        }
        for name in field_names() {
            let field = string_field(&e, name);
            has(inside(&field, &["Value"], &[]), &alike_value(name));
            if history.is_none_or(|i| i == p.old_files) {
                let a = ["Binary", &format!("={name}"), "Key"];
                let [a, b] = inside(&e, &a, &["attachments", name]);
                assert!(v.a.contains_key(&a), "{fixture}: {a:?}");
                assert!(v.b.contains_key(&b), "{fixture}: {b:?}");
            }
        }
    }
    // View B also has KeePassXC's own value in each place.
    let own = to_key(&["custom_data", MODIFIED, "value"]);
    let found = v.b.keys().filter(|k| k.ends_with(&own)).count();
    let expected = if p.group.is_some() { 3 + p.history } else { 1 };
    assert_eq!(found, expected, "{fixture}");
}

pub struct Fixtures {
    pub list: Vec<(&'static str, PathBuf)>,
}

impl Fixtures {
    pub fn path(&self, name: &str) -> &Path {
        &self.list.iter().find(|f| f.0 == name).unwrap().1
    }
}

pub fn build(kx: &Kx, dir: &Path) -> Fixtures {
    std::fs::create_dir_all(dir).unwrap();
    let file = |n: &str| dir.join(n);
    let twice = format!("{PW}\n{PW}\n");
    std::fs::write(file("rich.xml"), xml()).unwrap();
    let rich = file("rich-aes.kdbx");
    kx.must(
        &[
            "import",
            "-q",
            "-p",
            "-t",
            "100",
            file("rich.xml").to_str().unwrap(),
            rich.to_str().unwrap(),
        ],
        &twice,
    );
    let mut list = vec![("rich 4.1 AES-KDF", rich.clone())];
    for (name, id) in [("rich 4.1 Argon2d", false), ("rich 4.1 Argon2id", true)] {
        let mut db = open(&rich).unwrap();
        db.config.kdf_config = argon2(id);
        let p = file(if id {
            "rich-argon2id.kdbx"
        } else {
            "rich-argon2d.kdbx"
        });
        save(&db, &p).unwrap();
        settle(kx, &p, "Settled");
        list.push((name, p));
    }
    // Without 4.1 features, KeePassXC writes 4.0.
    let mut db = Database::new();
    db.config.kdf_config = argon2(true);
    db.root_mut().name = "Root".into();
    db.root_mut().add_group().name = "Switches".into();
    db.root_mut()
        .add_entry()
        .set_unprotected(fields::TITLE, "Plain entry");
    add_alike(&mut db, true);
    let plain = file("plain-40.kdbx");
    save(&db, &plain).unwrap();
    settle(kx, &plain, "Settled");
    list.push(("plain 4.0 Argon2id", plain));
    // `db-create` (2.8.0) writes KDBX 3.1.
    let old = file("plain-31.kdbx");
    let o = old.to_str().unwrap();
    kx.must(&["db-create", "-q", "-p", "-t", "100", o], &twice);
    kx.must(&["mkdir", "-q", o, "Switches"], &format!("{PW}\n"));
    kx.must(&["add", "-q", o, "Plain entry"], &format!("{PW}\n"));
    // keepass-rs cannot write 3.1 and the CLI cannot add these fields, so
    // KeePassXC merges them. `merge_slowly` makes it take the custom data too.
    let mut db = Database::new();
    db.config.kdf_config = argon2(true);
    add_alike(&mut db, false);
    let staged = file("plain-31.staged");
    save(&db, &staged).unwrap();
    merge_slowly(kx, &old, &staged);
    list.push(("plain 3.1 AES-KDF", old));
    Fixtures { list }
}
