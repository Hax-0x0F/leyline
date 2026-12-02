//! Builds the committed KDBX 4 fixtures. Run it only to make them again:
//! `cargo test -p leyline-vault --test kdbx_fixtures -- --ignored`
//! (`tests/fixtures/kdbx/README.md`).

use std::fs::File;
use std::path::PathBuf;

use keepass::config::{DatabaseConfig, KdfConfig};
use keepass::db::{EntryId, GroupId, Value};
use keepass::{Database, DatabaseKey};

/// The password of every fixture. Obviously fake (O11).
pub const PASSWORD: &str = "leyline-fixture-not-a-secret";

fn dir() -> PathBuf {
    PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("tests/fixtures/kdbx")
}

fn uuid(n: u8) -> uuid::Uuid {
    uuid::Uuid::parse_str(&format!("aaaaaaaa-0007-4000-8000-0000000000{n:02x}")).expect("uuid")
}

fn database() -> Database {
    let mut config = DatabaseConfig::default();
    // Cheap on purpose: tests open the files many times.
    config.kdf_config = KdfConfig::Argon2id {
        iterations: 2,
        memory: 1024 * 1024,
        parallelism: 1,
        version: argon2::Version::Version13,
    };
    let mut db = Database::with_config(config);
    db.meta.database_name = Some("Synthetic fixture".to_owned());
    {
        let mut root = db.root_mut();
        "Root".clone_into(&mut root.name);
        let mut router = root
            .add_entry_with_id(EntryId::from(uuid(1)))
            .expect("new id");
        router.set_unprotected("Title", "router");
        router.set_unprotected("UserName", "ops");
        router.set_protected("Password", "fake-password-router");
        router.set_unprotected("URL", "https://router.example.com/");
        router.set_unprotected("Notes", "fake-notes-router");
        router.set_protected("enable", "fake-enable-router");
        router.set_unprotected("site", "fake-visible-router");
        router.set(
            "otp",
            Value::protected("otpauth://totp/fake?secret=FAKEFAKEFAKEFAKE"),
        );
        router.tags = vec!["lab".to_owned()];
    }
    {
        let mut root = db.root_mut();
        let mut viewer = root
            .add_entry_with_id(EntryId::from(uuid(4)))
            .expect("new id");
        viewer.set_unprotected("Title", "viewer without password");
        viewer.set_unprotected("UserName", "viewer");
    }
    let bin_id = GroupId::from(uuid(0x10));
    {
        let mut root = db.root_mut();
        let mut bin = root.add_group_with_id(bin_id).expect("new id");
        "Recycle Bin".clone_into(&mut bin.name);
        let mut old = bin
            .add_entry_with_id(EntryId::from(uuid(2)))
            .expect("new id");
        old.set_unprotected("Title", "old switch");
        old.set_unprotected("UserName", "admin");
        old.set_protected("Password", "fake-password-old");
    }
    {
        let mut root = db.root_mut();
        let mut bin = root.group_mut(bin_id).expect("bin");
        let mut inner = bin.add_group();
        "Removed folder".clone_into(&mut inner.name);
        let mut nested = inner
            .add_entry_with_id(EntryId::from(uuid(3)))
            .expect("new id");
        nested.set_unprotected("Title", "nested");
        nested.set_unprotected("UserName", "backup");
        nested.set_protected("Password", "fake-password-nested");
    }
    db.meta.recyclebin_enabled = Some(true);
    db.meta.recyclebin_uuid = Some(uuid(0x10));
    db
}

fn save(db: &Database, name: &str, key: DatabaseKey) {
    let mut file = File::create(dir().join(name)).expect("create");
    db.save(&mut file, key).expect("save");
}

#[test]
#[ignore = "writes the committed fixtures; run by hand to make them again"]
fn make_kdbx4_fixtures() {
    let db = database();
    save(
        &db,
        "v4-argon2id.kdbx",
        DatabaseKey::new().with_password(PASSWORD),
    );
    // 64 hex digits: keepass-rs and KeePassXC read them as the 32-byte key.
    let key_file = "6c65796c696e652d666978747572652d6b65792d66696c652d6e6f742d736563";
    std::fs::write(dir().join("fixture.keyx"), key_file).expect("key file");
    let key = DatabaseKey::new()
        .with_password(PASSWORD)
        .with_keyfile(&mut key_file.as_bytes())
        .expect("key");
    save(&db, "v4-keyfile.kdbx", key);
}
