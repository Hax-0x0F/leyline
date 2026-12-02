//! Reading KDBX: prototype 5's rows R1 to R12 on the committed synthetic
//! fixtures (`tests/fixtures/kdbx/`), and hostile files.

use std::fs;
use std::io;
use std::os::unix::fs::MetadataExt;
use std::path::{Path, PathBuf};
use std::time::{Duration, Instant};

use leyline_sealed::{Delivery, Outcome, PermitIssuer, Sealed, TargetId, TargetSink};
use leyline_vault::{EntryState, KdbxFile, KdbxUnlock, KdbxUuid, KdfLimits, OpenKdbx, VaultError};

const PASSWORD: &str = "leyline-fixture-not-a-secret";
const ROUTER: &str = "aaaaaaaa-0007-4000-8000-000000000001";
const OLD: &str = "aaaaaaaa-0007-4000-8000-000000000002";
const NESTED: &str = "aaaaaaaa-0007-4000-8000-000000000003";
const VIEWER: &str = "aaaaaaaa-0007-4000-8000-000000000004";

fn fixture(name: &str) -> PathBuf {
    PathBuf::from(env!("CARGO_MANIFEST_DIR"))
        .join("tests/fixtures/kdbx")
        .join(name)
}

fn uuid(text: &str) -> KdbxUuid {
    KdbxUuid::parse(text).expect("uuid")
}

/// Unlocks `file` with `password`, delivered as the vault's own unlock
/// target, as a helper does.
fn unlock(file: &KdbxFile, password: &str) -> Result<OpenKdbx, VaultError> {
    let data = file.read_file()?;
    let mut issuer = PermitIssuer::new();
    let target = TargetId::from_digest([7; 32]);
    let delivery = Delivery::seal(
        issuer.issue(target),
        Sealed::from_vec(password.as_bytes().to_vec()),
    );
    let mut sink = KdbxUnlock::new(file, data, target);
    let receipt = delivery.deliver(&mut sink);
    issuer.settle(receipt).expect("settled");
    sink.finish()
}

fn open_v4() -> OpenKdbx {
    unlock(&KdbxFile::new(fixture("v4-argon2id.kdbx")), PASSWORD).expect("open")
}

/// A sink that keeps what it got, for one target.
struct Keep(TargetId, Vec<u8>);

impl TargetSink for Keep {
    fn target(&self) -> TargetId {
        self.0
    }

    fn accept(&mut self, value: &[u8]) -> io::Result<()> {
        self.1 = value.to_vec();
        Ok(())
    }
}

/// Reads a field into a sink and returns what the sink got.
fn read_field(db: &OpenKdbx, entry: &str, field: &str) -> Result<Vec<u8>, VaultError> {
    let mut issuer = PermitIssuer::new();
    let target = TargetId::from_digest([9; 32]);
    let delivery = db.read(issuer.issue(target), uuid(entry), field)?;
    let mut sink = Keep(target, Vec::new());
    let receipt = delivery.deliver(&mut sink);
    assert_eq!(receipt.outcome(), Outcome::Delivered);
    issuer.settle(receipt).expect("settled");
    Ok(sink.1)
}

#[test]
fn opens_each_version() {
    // R1: KDBX 4 (Argon2id) and 3.1 (AES-KDF).
    let v4 = open_v4();
    assert_eq!(
        read_field(&v4, ROUTER, "Password").expect("read"),
        b"fake-password-router"
    );
    let v3 = unlock(&KdbxFile::new(fixture("v3-aes.kdbx")), PASSWORD).expect("open 3.1");
    let found = v3.search("router", 10);
    assert_eq!(found.len(), 1);
    assert_eq!(found[0].user.as_deref(), Some("ops"));
    let id = found[0].uuid.to_string();
    assert_eq!(
        read_field(&v3, &id, "Password").expect("read"),
        b"fake-password-router-v3"
    );
}

#[test]
fn wrong_key() {
    // R2: KDBX 4, and 3.1 where keepass-rs reports a padding error.
    for name in ["v4-argon2id.kdbx", "v3-aes.kdbx", "v4-keyfile.kdbx"] {
        let result = unlock(&KdbxFile::new(fixture(name)), "wrong-fixture-password");
        assert_eq!(result.err(), Some(VaultError::WrongKeyOrDamaged), "{name}");
    }
}

#[test]
fn a_failed_unlock_leaves_only_the_kind_in_the_receipt() {
    let file = KdbxFile::new(fixture("v4-argon2id.kdbx"));
    let data = file.read_file().expect("read");
    let mut issuer = PermitIssuer::new();
    let target = TargetId::from_digest([7; 32]);
    let delivery = Delivery::seal(issuer.issue(target), Sealed::from_vec(b"wrong".to_vec()));
    let mut sink = KdbxUnlock::new(&file, data, target);
    let receipt = delivery.deliver(&mut sink);
    assert_eq!(
        receipt.outcome(),
        Outcome::Failed(io::ErrorKind::PermissionDenied)
    );
    issuer.settle(receipt).expect("settled");
    assert_eq!(sink.finish().err(), Some(VaultError::WrongKeyOrDamaged));
}

#[test]
fn unlock_needs_its_own_target() {
    // A delivery for another target never reaches the database.
    let file = KdbxFile::new(fixture("v4-argon2id.kdbx"));
    let data = file.read_file().expect("read");
    let mut issuer = PermitIssuer::new();
    let delivery = Delivery::seal(
        issuer.issue(TargetId::from_digest([1; 32])),
        Sealed::from_vec(PASSWORD.as_bytes().to_vec()),
    );
    let mut sink = KdbxUnlock::new(&file, data, TargetId::from_digest([2; 32]));
    let receipt = delivery.deliver(&mut sink);
    assert!(matches!(receipt.outcome(), Outcome::WrongTarget { .. }));
    issuer.settle(receipt).expect("settled");
    assert_eq!(sink.finish().err(), Some(VaultError::Locked));
}

#[test]
fn reading_changes_nothing() {
    // R3: bytes, inode and modification time are unchanged.
    let path = fixture("v4-argon2id.kdbx");
    let before = (
        fs::read(&path).expect("read"),
        fs::metadata(&path).expect("meta"),
    );
    let db = open_v4();
    read_field(&db, ROUTER, "Password").expect("read");
    let _ = db.search("r", 10);
    let after = (
        fs::read(&path).expect("read"),
        fs::metadata(&path).expect("meta"),
    );
    assert_eq!(before.0, after.0);
    assert_eq!(before.1.ino(), after.1.ino());
    assert_eq!(before.1.mtime(), after.1.mtime());
    assert_eq!(before.1.mtime_nsec(), after.1.mtime_nsec());
}

#[test]
fn key_file() {
    // R4, R5: password and key file; a missing or wrong key file.
    let mut file = KdbxFile::new(fixture("v4-keyfile.kdbx"));
    assert_eq!(
        unlock(&file, PASSWORD).err(),
        Some(VaultError::WrongKeyOrDamaged),
        "no key file"
    );
    file.key_file = Some(fixture("fixture.keyx"));
    let db = unlock(&file, PASSWORD).expect("open");
    assert_eq!(
        read_field(&db, ROUTER, "Password").expect("read"),
        b"fake-password-router"
    );
    file.key_file = Some(fixture("v4-argon2id.kdbx"));
    assert_eq!(
        unlock(&file, PASSWORD).err(),
        Some(VaultError::WrongKeyOrDamaged)
    );
    file.key_file = Some(fixture("no-such-key-file"));
    assert_eq!(unlock(&file, PASSWORD).err(), Some(VaultError::KeyFile));
}

#[test]
fn by_uuid_only() {
    // R6, R7, R9, R10: an entry is found by its UUID, never by its title.
    let db = open_v4();
    assert_eq!(
        db.state(uuid(ROUTER), "Password"),
        EntryState::Ok {
            user: Some("ops".to_owned())
        }
    );
    assert_eq!(
        db.state(uuid("aaaaaaaa-0007-4000-8000-0000000000ff"), "Password"),
        EntryState::Missing
    );
    assert_eq!(
        read_field(&db, "aaaaaaaa-0007-4000-8000-0000000000ff", "Password").err(),
        Some(VaultError::EntryMissing)
    );
    // Only the shared-data form of a UUID is accepted.
    for text in [
        "AAAAAAAA-0007-4000-8000-000000000001",
        "aaaaaaaa000740008000000000000001",
        "{aaaaaaaa-0007-4000-8000-000000000001}",
        "router",
    ] {
        assert!(KdbxUuid::parse(text).is_err(), "{text}");
    }
}

#[test]
fn recycle_bin() {
    // R8, R12: in the bin, and in a group inside it.
    let db = open_v4();
    for entry in [OLD, NESTED] {
        assert_eq!(db.state(uuid(entry), "Password"), EntryState::Deleted);
        assert_eq!(
            read_field(&db, entry, "Password").err(),
            Some(VaultError::EntryDeleted)
        );
    }
    let found = db.search("old switch", 10);
    assert!(found[0].deleted);
}

#[test]
fn fields() {
    // R11 and O2: the password and protected fields only.
    let db = open_v4();
    assert_eq!(
        read_field(&db, ROUTER, "enable").expect("protected field"),
        b"fake-enable-router"
    );
    for field in ["site", "Notes", "otp", "UserName", "Title", "URL"] {
        assert_eq!(
            db.state(uuid(ROUTER), field),
            EntryState::FieldRefused,
            "{field}"
        );
        assert_eq!(
            read_field(&db, ROUTER, field).err(),
            Some(VaultError::FieldRefused),
            "{field}"
        );
    }
    assert_eq!(db.state(uuid(VIEWER), "Password"), EntryState::FieldMissing);
    assert_eq!(db.state(uuid(ROUTER), "nope"), EntryState::FieldMissing);
}

#[test]
fn search_matches_metadata_only() {
    // S5: a query equal to a password or a protected field matches nothing.
    let db = open_v4();
    for query in [
        "fake-password-router",
        "fake-enable-router",
        "fake-notes",
        "FAKEFAKE",
        "fake-visible",
    ] {
        assert!(db.search(query, 10).is_empty(), "{query}");
    }
    let found = db.search("ROUTER.EXAMPLE", 10);
    assert_eq!(found.len(), 1);
    assert_eq!(found[0].uuid, uuid(ROUTER));
    assert_eq!(found[0].secret_fields, vec!["Password", "enable"]);
    assert_eq!(db.search("lab", 10).len(), 1, "tags");
    assert_eq!(db.search("", 2).len(), 2, "limit");
    // The summary holds no value.
    let text = format!("{:?}", db.search("", 100));
    assert!(!text.contains("fake-password") && !text.contains("fake-enable"));
}

#[test]
fn generated_database() {
    // G1, G2: a database made by another program (keepass-rs here) is read
    // the same way; UUIDs come from the file, never from names.
    let db = open_v4();
    let titles: Vec<String> = db.search("", 100).into_iter().map(|s| s.title).collect();
    assert_eq!(
        titles,
        vec!["nested", "old switch", "router", "viewer without password"]
    );
}

// --- Hostile files

fn copy_with(bytes: &[u8]) -> (tempfile::TempDir, PathBuf) {
    let dir = tempfile::tempdir().expect("tempdir");
    let path = dir.path().join("db.kdbx");
    fs::write(&path, bytes).expect("write");
    (dir, path)
}

fn open_path(path: &Path) -> Result<OpenKdbx, VaultError> {
    unlock(&KdbxFile::new(path), PASSWORD)
}

#[test]
fn truncated_and_half_written_files_are_never_missing() {
    let full = fs::read(fixture("v4-argon2id.kdbx")).expect("read");
    for end in (0..full.len()).step_by(37).chain([full.len() - 1]) {
        let (_dir, path) = copy_with(&full[..end]);
        let result = open_path(&path);
        assert!(
            matches!(
                result,
                Err(VaultError::NotKdbx | VaultError::WrongKeyOrDamaged)
            ),
            "{end}: {result:?}"
        );
    }
}

#[test]
fn missing_file_folder_and_pipe_are_refused() {
    let dir = tempfile::tempdir().expect("tempdir");
    assert_eq!(
        open_path(&dir.path().join("gone.kdbx")).err(),
        Some(VaultError::Io(io::ErrorKind::NotFound))
    );
    assert_eq!(open_path(dir.path()).err(), Some(VaultError::NotAFile));
    let fifo = dir.path().join("fifo.kdbx");
    let made = std::process::Command::new("/usr/bin/mkfifo")
        .arg(&fifo)
        .status()
        .expect("mkfifo");
    assert!(made.success());
    let start = Instant::now();
    assert_eq!(open_path(&fifo).err(), Some(VaultError::NotAFile));
    assert!(
        start.elapsed() < Duration::from_secs(5),
        "did not wait on the pipe"
    );
}

#[test]
fn a_file_over_the_size_limit_is_refused_before_reading() {
    let dir = tempfile::tempdir().expect("tempdir");
    let path = dir.path().join("big.kdbx");
    let file = fs::File::create(&path).expect("create");
    file.set_len(leyline_vault::kdbx::MAX_DATABASE + 1)
        .expect("sparse");
    assert_eq!(open_path(&path).err(), Some(VaultError::TooLarge));
}

/// Sets the KDF item `key` of the fixture's KDBX 4 header to `value`.
fn with_kdf_item(key: &[u8], value: u64) -> Vec<u8> {
    let mut data = fs::read(fixture("v4-argon2id.kdbx")).expect("read");
    let mut needle = u32::try_from(key.len())
        .expect("short")
        .to_le_bytes()
        .to_vec();
    needle.extend(key);
    let at = data
        .windows(needle.len())
        .position(|w| w == needle.as_slice())
        .expect("item")
        + needle.len();
    let len = u32::from_le_bytes(data[at..at + 4].try_into().expect("len")) as usize;
    let value = &value.to_le_bytes()[..len];
    data[at + 4..at + 4 + len].copy_from_slice(value);
    data
}

#[test]
fn runaway_kdf_settings_are_refused_before_deriving() {
    for (key, value) in [
        (b"M".as_slice(), 64u64 << 30),
        (b"I".as_slice(), 1_000_000_000),
        (b"P".as_slice(), 4096),
    ] {
        let (_dir, path) = copy_with(&with_kdf_item(key, value));
        let start = Instant::now();
        assert_eq!(open_path(&path).err(), Some(VaultError::KdfTooCostly));
        assert!(start.elapsed() < Duration::from_secs(2));
    }
    // A lower limit refuses the fixture itself.
    let mut file = KdbxFile::new(fixture("v3-aes.kdbx"));
    file.limits = KdfLimits {
        aes_rounds: 1000,
        ..KdfLimits::default()
    };
    assert_eq!(
        unlock(&file, PASSWORD).err(),
        Some(VaultError::KdfTooCostly)
    );
}

/// The fixture's KDBX 4 header with a second `KdfParameters` field (AES-KDF,
/// 2^40 rounds) before its end field, and the header's SHA-256 written
/// again: anyone who can write the file can do this without the password,
/// since the hash is not keyed (review S1).
fn with_second_kdf_field() -> Vec<u8> {
    use sha2::{Digest, Sha256};
    let data = fs::read(fixture("v4-argon2id.kdbx")).expect("read");
    // Walk the fields after the 12-byte preamble to the end field (id 0).
    let mut at = 12;
    let end_field = loop {
        let id = data[at];
        let size = u32::from_le_bytes(data[at + 1..at + 5].try_into().expect("len")) as usize;
        if id == 0 {
            break at;
        }
        at += 5 + size;
    };
    let end_size = u32::from_le_bytes(data[end_field + 1..end_field + 5].try_into().expect("len"));
    let header_end = end_field + 5 + end_size as usize;
    // The variant dictionary: version 1.0, `$UUID` = AES-KDF (KDBX 4), the
    // seed `S` and the rounds `R`.
    let aes_kdf_4: [u8; 16] = [
        0x7c, 0x02, 0xbb, 0x82, 0x79, 0xa7, 0x4a, 0xc0, 0x92, 0x7d, 0x11, 0x4a, 0x00, 0x64, 0x82,
        0x38,
    ];
    let mut dict = vec![0x00, 0x01];
    for (kind, key, value) in [
        (0x42u8, b"$UUID".as_slice(), aes_kdf_4.as_slice()),
        (0x42, b"S".as_slice(), &[7u8; 32]),
        (0x05, b"R".as_slice(), &(1u64 << 40).to_le_bytes()),
    ] {
        dict.push(kind);
        dict.extend(u32::try_from(key.len()).expect("short").to_le_bytes());
        dict.extend(key);
        dict.extend(u32::try_from(value.len()).expect("short").to_le_bytes());
        dict.extend(value);
    }
    dict.push(0);
    let mut out = data[..end_field].to_vec();
    out.push(11);
    out.extend(u32::try_from(dict.len()).expect("short").to_le_bytes());
    out.extend(dict);
    out.extend(&data[end_field..header_end]);
    let hash = Sha256::digest(&out);
    out.extend(hash.as_slice());
    out.extend(&data[header_end + 32..]);
    out
}

#[test]
fn a_second_kdf_field_is_refused_before_deriving() {
    let (_dir, path) = copy_with(&with_second_kdf_field());
    let start = Instant::now();
    assert_eq!(open_path(&path).err(), Some(VaultError::NotKdbx));
    assert!(start.elapsed() < Duration::from_secs(2));
}

#[test]
fn an_error_from_a_damaged_file_holds_no_value() {
    // S4: every error is a fixed variant; its texts name no value.
    let full = fs::read(fixture("v4-argon2id.kdbx")).expect("read");
    for at in (200..full.len()).step_by(53) {
        let mut data = full.clone();
        data[at] ^= 0x5a;
        let (_dir, path) = copy_with(&data);
        if let Err(e) = open_path(&path) {
            let text = format!("{e} {e:?}");
            assert!(!text.contains("fake-"), "{text}");
        }
    }
}

/// 2 000 random byte changes in a child process, so an abort, a stack
/// overflow or a runaway allocation in the parser cannot hide: the parent
/// checks the child's exit and time.
#[test]
fn random_byte_changes_in_a_child_process() {
    let exe = std::env::current_exe().expect("exe");
    let start = Instant::now();
    let status = std::process::Command::new(exe)
        .args([
            "--exact",
            "random_byte_changes_child",
            "--ignored",
            "--quiet",
        ])
        .env("LEYLINE_KDBX_CHILD", "1")
        .stdout(std::process::Stdio::null())
        .status()
        .expect("child");
    assert!(status.success(), "{status:?}");
    assert!(start.elapsed() < Duration::from_secs(300));
}

#[test]
#[ignore = "run by random_byte_changes_in_a_child_process"]
fn random_byte_changes_child() {
    if std::env::var_os("LEYLINE_KDBX_CHILD").is_none() {
        return;
    }
    let full = fs::read(fixture("v4-argon2id.kdbx")).expect("read");
    let dir = tempfile::tempdir().expect("tempdir");
    let path = dir.path().join("db.kdbx");
    // A fixed generator, so a failure can be repeated.
    let mut state: u64 = 0x2545_F491_4F6C_DD1D;
    let mut next = || {
        state ^= state << 13;
        state ^= state >> 7;
        state ^= state << 17;
        state
    };
    for _ in 0..2000 {
        let mut data = full.clone();
        for _ in 0..=(next() % 3) {
            let at = usize::try_from(next() % data.len() as u64).expect("fits");
            data[at] = (next() & 0xff) as u8;
        }
        fs::write(&path, &data).expect("write");
        if let Ok(db) = open_path(&path) {
            let _ = db.state(uuid(ROUTER), "Password");
        }
    }
}
