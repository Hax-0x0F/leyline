//! Synthetic databases. Everything is made at run time.
use crate::{PW, diff::b64, kx::Kx, open, save};
use keepass::{Database, config::KdfConfig, db::fields};
use std::path::{Path, PathBuf};
use uuid::Uuid;

pub const ROUTER: u64 = 0x201;
pub const TWINS: [u64; 2] = [0x202, 0x203];
pub const RENAMED: u64 = 0x204;
pub const MOVED: u64 = 0x205;
pub const DELETED: u64 = 0x206;
pub const BINNED: u64 = 0x208;

pub fn id(n: u64) -> Uuid {
    format!("00000000-0000-4000-8000-{n:012x}").parse().unwrap()
}

fn i(n: u64) -> String {
    b64(&id(n))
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

fn data(key: &str) -> String {
    format!(
        "<CustomData><Item><Key>{key}</Key><Value>kept</Value><LastModificationTime>2025-01-05T10:00:00Z</LastModificationTime></Item></CustomData>"
    )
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
            "<Binary><Key>old.txt</Key><Value Ref=\"1\"/></Binary>"
        } else {
            ""
        };
        entry(
            ROUTER,
            &format!("Router {m}"),
            m,
            "False",
            &(field("Custom secret", &format!("old-{m}"), true) + file),
        )
    };
    let router = [
        field("Custom plain", "plain-value", false),
        field("Custom secret", "secret-value", true),
        field("Empty", "", false),
        field("Spaces", "  kept  ", false),
        field("otp", "otpauth://totp/x?secret=JBSWY3DPEHPK3PXP", true),
        format!("<ForegroundColor>#112233</ForegroundColor><BackgroundColor>#445566</BackgroundColor><OverrideURL>override</OverrideURL><Tags>lab;router</Tags><CustomIconUUID>{icon}</CustomIconUUID><QualityCheck>False</QualityCheck><PreviousParentGroup>{}</PreviousParentGroup>", i(0x103)),
        "<Binary><Key>now.txt</Key><Value Ref=\"0\"/></Binary><AutoType><Enabled>False</Enabled><DataTransferObfuscation>1</DataTransferObfuscation><DefaultSequence>{USERNAME}</DefaultSequence><Association><Window>Example*</Window><KeystrokeSequence>{PASSWORD}</KeystrokeSequence></Association></AutoType>".into(),
        data("lab-entry"),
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
        data("lab-group"),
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
        data("LAB_DB"),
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
    list.push(("plain 3.1 AES-KDF", old));
    Fixtures { list }
}
