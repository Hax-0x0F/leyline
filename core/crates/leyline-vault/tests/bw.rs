//! `bw` in the helper, against a fake `bw` (`tests/fixtures/fake-bw/bw`)
//! that records each call and answers from files: prototype 5's rows B1,
//! B2, B9, B10, P1 and L1, and hostile output. Markers are made when the
//! test runs, never written here.

use std::collections::BTreeSet;
use std::fs;
use std::os::unix::fs::PermissionsExt;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};
use std::time::{Duration, Instant};

use leyline_sealed::{Delivery, Outcome, PermitIssuer, Sealed, TargetId, TargetSink};
use leyline_vault::bw::{BwCommand, DEFAULT_TIMEOUT};
use leyline_vault::{BwConfig, BwInvocation, BwStatus, BwVault, SessionKey, VaultError};

const UNLOCK: TargetId = TargetId::from_digest([0x11; 32]);
const SESSION: TargetId = TargetId::from_digest([0x22; 32]);
const ID: &str = "33333333-3333-4333-8333-3333333333a1";

static COUNTER: AtomicU64 = AtomicU64::new(1);

fn marker(name: &str) -> String {
    format!(
        "{name}-{:x}-{}",
        COUNTER.fetch_add(1, Ordering::Relaxed),
        std::process::id()
    )
}

struct Lab {
    _dir: tempfile::TempDir,
    root: PathBuf,
    vault: BwVault,
    issuer: PermitIssuer,
}

impl Lab {
    fn new() -> Lab {
        Lab::with(|_| {})
    }

    fn with(change: impl FnOnce(&mut BwConfig)) -> Lab {
        let dir = tempfile::tempdir().expect("tempdir");
        let root = dir.path().join("vault");
        let mut config = BwConfig {
            program: PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("tests/fixtures/fake-bw/bw"),
            root: root.clone(),
            ca_file: None,
            timeout: DEFAULT_TIMEOUT,
            unlock_target: UNLOCK,
            session_target: SESSION,
        };
        change(&mut config);
        let vault = BwVault::new(config).expect("vault");
        Lab {
            _dir: dir,
            root,
            vault,
            issuer: PermitIssuer::new(),
        }
    }

    fn fake(&self) -> PathBuf {
        let dir = self.root.join("data/fake");
        fs::create_dir_all(&dir).expect("fake dir");
        dir
    }

    /// Makes the fake answer `command` with `text` on stdout.
    fn answer(&self, command: &str, text: &str) {
        fs::write(self.fake().join(format!("out-{command}")), text).expect("write");
    }

    fn set(&self, what: &str, command: &str, text: &str) {
        fs::write(self.fake().join(format!("{what}-{command}")), text).expect("write");
    }

    fn calls(&self) -> Vec<PathBuf> {
        // In the order of the calls; the fake numbers them from 0.
        (0..10_000)
            .map(|n| self.fake().join(format!("call-{n}")))
            .take_while(|p| p.is_dir())
            .collect()
    }

    fn password(&mut self, value: &str) -> Delivery {
        Delivery::seal(
            self.issuer.issue(UNLOCK),
            Sealed::from_vec(value.as_bytes().to_vec()),
        )
    }

    /// Unlocks with a made password and session key; returns both.
    fn unlocked(&mut self) -> (String, String) {
        let (password, key) = (marker("master"), marker("sessionkey"));
        self.answer("unlock", &format!("{key}\n"));
        let delivery = self.password(&password);
        self.vault.unlock(delivery).expect("unlock");
        (password, key)
    }
}

fn read(path: &Path) -> String {
    fs::read_to_string(path).unwrap_or_default()
}

fn args(call: &Path) -> Vec<String> {
    read(&call.join("args"))
        .lines()
        .map(str::to_owned)
        .collect()
}

/// The environment the fake saw, without what its own shell adds.
fn env_keys(call: &Path) -> BTreeSet<String> {
    read(&call.join("env"))
        .lines()
        .filter_map(|l| l.split_once('=').map(|(k, _)| k.to_owned()))
        .filter(|k| !matches!(k.as_str(), "PWD" | "SHLVL" | "_" | "OLDPWD"))
        .collect()
}

fn env_value(call: &Path, key: &str) -> Option<String> {
    read(&call.join("env"))
        .lines()
        .find_map(|l| l.strip_prefix(&format!("{key}=")).map(str::to_owned))
}

fn set(keys: &[&str]) -> BTreeSet<String> {
    keys.iter().map(|k| (*k).to_owned()).collect()
}

#[test]
fn master_password_only_through_a_pipe() {
    // B1, P1: the password arrives through /dev/fd/N, exactly, and is no
    // argument or variable; the session key comes back on stdout.
    let mut lab = Lab::new();
    let (password, key) = lab.unlocked();
    let call = &lab.calls()[0];
    let got = args(call);
    assert_eq!(got[0], "--nointeraction");
    assert_eq!(&got[1..3], ["unlock", "--raw"]);
    assert_eq!(got[3], "--passwordfile");
    assert!(got[4].starts_with("/dev/fd/"), "{got:?}");
    assert_eq!(read(&call.join("password")), password);
    let everything = format!("{} {}", read(&call.join("args")), read(&call.join("env")));
    assert!(!everything.contains(&password));
    assert!(lab.vault.unlocked());
    // B2: the session key goes only in BW_SESSION.
    lab.answer("status", "{\"status\":\"unlocked\"}\n");
    assert_eq!(lab.vault.status().expect("status"), BwStatus::Unlocked);
    let call = &lab.calls()[1];
    assert_eq!(env_value(call, "BW_SESSION").as_deref(), Some(key.as_str()));
    assert!(!read(&call.join("args")).contains(&key));
    assert!(!args(call).iter().any(|a| a == "--session"));
}

#[test]
fn environment_is_built_from_nothing() {
    // L1: the caller's BW_SESSION, NODE_OPTIONS and app data folder never
    // reach bw, because nothing of the parent's environment is passed.
    let mut lab = Lab::new();
    lab.answer("status", "{\"status\":\"locked\"}\n");
    lab.vault.status().expect("status");
    let call = &lab.calls()[0];
    assert_eq!(
        env_keys(call),
        set(&["PATH", "HOME", "TMPDIR", "BITWARDENCLI_APPDATA_DIR", "LANG"])
    );
    assert_eq!(env_value(call, "LANG").as_deref(), Some("C"));
    assert_eq!(
        env_value(call, "BITWARDENCLI_APPDATA_DIR").map(PathBuf::from),
        Some(lab.root.join("data"))
    );
    assert_eq!(read(&call.join("stdin")), "", "stdin is at its end");
    // Each folder is the helper's own, mode 0700.
    for part in ["", "home", "tmp", "data"] {
        let mode = fs::metadata(lab.root.join(part))
            .expect("meta")
            .permissions()
            .mode();
        assert_eq!(mode & 0o777, 0o700, "{part}");
    }
}

#[test]
fn a_ca_file_goes_only_to_bw() {
    // O3
    let ca = PathBuf::from("/synthetic/ca.pem");
    let mut lab = Lab::with(|c| c.ca_file = Some(ca.clone()));
    lab.answer("status", "{\"status\":\"locked\"}\n");
    lab.vault.status().expect("status");
    let call = &lab.calls()[0];
    assert_eq!(
        env_value(call, "NODE_EXTRA_CA_CERTS").map(PathBuf::from),
        Some(ca)
    );
}

#[test]
fn the_command_set_is_closed() {
    let config = BwConfig {
        program: PathBuf::from("/synthetic/bin/bw"),
        root: PathBuf::from("/synthetic/vault"),
        ca_file: None,
        timeout: DEFAULT_TIMEOUT,
        unlock_target: UNLOCK,
        session_target: SESSION,
    };
    for command in [
        BwCommand::ConfigServer("https://vault.example.com".to_owned()),
        BwCommand::Login("alice@example.com".to_owned()),
        BwCommand::Unlock,
        BwCommand::Lock,
        BwCommand::Sync,
        BwCommand::Status,
        BwCommand::ListItems,
        BwCommand::GetItem(ID.to_owned()),
    ] {
        let inv = BwInvocation::new(&config, &command, None, None);
        assert_eq!(inv.args[0], "--nointeraction");
        for word in ["serve", "--session", "--search", "--passwordenv"] {
            assert!(!inv.args.iter().any(|a| a == word), "{command:?}");
        }
    }
    // bw's own folder comes first in PATH, so the node beside it is found.
    let inv = BwInvocation::new(&config, &BwCommand::Status, None, None);
    assert!(
        inv.env
            .iter()
            .any(|(k, v)| k == "PATH" && v == "/synthetic/bin:/usr/bin:/bin")
    );
}

#[test]
fn a_delivery_for_another_target_never_starts_bw() {
    let mut lab = Lab::new();
    let delivery = Delivery::seal(
        lab.issuer.issue(TargetId::from_digest([0x99; 32])),
        Sealed::from_vec(marker("master").into_bytes()),
    );
    assert_eq!(
        lab.vault.unlock(delivery).err(),
        Some(VaultError::WrongTarget)
    );
    assert_eq!(lab.calls().len(), 0);
}

fn item(id: &str, extra: &str) -> String {
    format!(
        "{{\"id\":\"{id}\",\"name\":\"router\",\"type\":1,\"login\":{{\"username\":\"ops\",\"password\":\"{}\",\"uris\":[{{\"uri\":\"https://router.example.com/\"}}],\"totp\":\"{}\"}},\"notes\":\"{}\"{extra}}}",
        marker("pw"),
        marker("totp"),
        marker("notes")
    )
}

/// A sink that keeps what it got.
struct Keep(TargetId, Vec<u8>);

impl TargetSink for Keep {
    fn target(&self) -> TargetId {
        self.0
    }

    fn accept(&mut self, value: &[u8]) -> std::io::Result<()> {
        self.1 = value.to_vec();
        Ok(())
    }
}

fn read_field(lab: &mut Lab, field: &str) -> Result<Vec<u8>, VaultError> {
    let target = TargetId::from_digest([0x33; 32]);
    let delivery = lab.vault.read(lab.issuer.issue(target), ID, field)?;
    let mut sink = Keep(target, Vec::new());
    let receipt = delivery.deliver(&mut sink);
    assert_eq!(receipt.outcome(), Outcome::Delivered);
    lab.issuer.settle(receipt).expect("settled");
    Ok(sink.1)
}

#[test]
fn reads_by_id_and_checks_the_id() {
    // B9, B10: by id; the returned id must match.
    let mut lab = Lab::new();
    lab.unlocked();
    let password = marker("pw");
    let hidden = marker("hidden");
    let text = marker("text");
    let one = format!(
        "{{\"id\":\"{ID}\",\"name\":\"router\",\"type\":1,\"login\":{{\"username\":\"ops\",\"password\":\"{password}\"}},\"fields\":[{{\"name\":\"enable\",\"value\":\"{hidden}\",\"type\":1}},{{\"name\":\"site\",\"value\":\"{text}\",\"type\":0}}]}}"
    );
    lab.answer("list", &format!("[{one}]"));
    lab.answer("get", &one);
    assert_eq!(
        read_field(&mut lab, "password").expect("read"),
        password.as_bytes()
    );
    assert_eq!(
        read_field(&mut lab, "enable").expect("hidden"),
        hidden.as_bytes()
    );
    for field in ["site", "username", "totp", "notes"] {
        assert_eq!(
            read_field(&mut lab, field).err(),
            Some(VaultError::FieldRefused),
            "{field}"
        );
    }
    assert_eq!(
        read_field(&mut lab, "nope").err(),
        Some(VaultError::FieldMissing)
    );
    let calls = lab.calls();
    let get = calls
        .iter()
        .rev()
        .find(|c| args(c).contains(&"get".to_owned()))
        .expect("get");
    assert_eq!(args(get), ["--nointeraction", "get", "item", ID]);
    // Another item returned for the id.
    lab.answer("get", &item("33333333-3333-4333-8333-3333333333ff", ""));
    assert_eq!(
        read_field(&mut lab, "password").err(),
        Some(VaultError::WrongItem)
    );
}

#[test]
fn trash_duplicates_and_items_without_a_login() {
    let mut lab = Lab::new();
    lab.unlocked();
    // An item in the trash: list items leaves it out, get item finds it.
    lab.answer("list", "[]");
    lab.answer(
        "get",
        &item(ID, ",\"deletedDate\":\"2026-12-01T10:00:00.000Z\""),
    );
    assert!(lab.vault.item(ID).expect("item").deleted);
    assert_eq!(
        read_field(&mut lab, "password").err(),
        Some(VaultError::EntryDeleted)
    );
    // A missing item.
    lab.set("exit", "get", "1");
    assert_eq!(lab.vault.item(ID).err(), Some(VaultError::EntryMissing));
    // Duplicate ids: none is used (S7).
    let twice = format!("[{},{}]", item(ID, ""), item(ID, ""));
    lab.answer("list", &twice);
    assert_eq!(lab.vault.item(ID).err(), Some(VaultError::Ambiguous));
    assert_eq!(
        read_field(&mut lab, "password").err(),
        Some(VaultError::Ambiguous)
    );
    // A secure note has no login.
    let note = format!("{{\"id\":\"{ID}\",\"name\":\"note\",\"type\":2}}");
    lab.answer("list", &format!("[{note}]"));
    fs::remove_file(lab.fake().join("exit-get")).expect("rm");
    lab.answer("get", &note);
    let summary = lab.vault.item(ID).expect("item");
    assert!(!summary.login);
    assert_eq!(
        read_field(&mut lab, "password").err(),
        Some(VaultError::FieldMissing)
    );
}

#[test]
fn the_query_never_becomes_an_argument() {
    // S5
    let mut lab = Lab::new();
    lab.unlocked();
    lab.answer("list", &format!("[{}]", item(ID, "")));
    for query in ["--raw", "--session x", "-h", "router"] {
        let found = lab.vault.search(query, 10).expect("search");
        assert_eq!(found.len(), usize::from(query == "router"), "{query}");
    }
    for call in &lab.calls()[1..] {
        assert_eq!(args(call), ["--nointeraction", "list", "items"]);
    }
    // A query equal to a value matches nothing.
    let pw = marker("pw");
    let one = format!(
        "{{\"id\":\"{ID}\",\"name\":\"router\",\"type\":1,\"login\":{{\"password\":\"{pw}\"}},\"notes\":\"{pw}\"}}"
    );
    lab.answer("list", &format!("[{one}]"));
    assert_eq!(lab.vault.search(&pw, 10).expect("search").len(), 0);
    let summary = format!("{:?}", lab.vault.items().expect("items"));
    assert!(!summary.contains(&pw));
}

#[test]
fn hostile_output_gives_fixed_errors_with_no_value() {
    // S4: a value field of the wrong type, or broken JSON, holding a marker.
    let mut lab = Lab::new();
    lab.unlocked();
    let secret = marker("pw");
    for output in [
        format!("[{{\"id\":5,\"login\":{{\"password\":\"{secret}\"}}}}]"),
        format!("[{{\"id\":\"{ID}\",\"login\":{{\"password\":[\"{secret}\"]}}}}]"),
        format!("not json {secret}"),
        format!("[{{\"id\":\"{ID}\",\"login\":{{\"password\":\"{secret}"),
    ] {
        lab.answer("list", &output);
        let error = lab.vault.items().expect_err("refused");
        assert_eq!(error, VaultError::BadOutput);
        assert!(!format!("{error} {error:?}").contains(&secret));
    }
    // bw's own error message is never kept.
    lab.set("err", "list", &format!("Error: {secret}"));
    lab.set("exit", "list", "1");
    let error = lab.vault.items().expect_err("failed");
    assert_eq!(error, VaultError::ProgramFailed);
    assert!(!format!("{error} {error:?}").contains(&secret));
}

#[test]
fn output_over_the_limit_and_a_hang_are_stopped() {
    let mut lab = Lab::with(|c| c.timeout = Duration::from_secs(2));
    lab.unlocked();
    lab.set("big", "list", "");
    let start = Instant::now();
    assert_eq!(lab.vault.items().err(), Some(VaultError::OutputTooLarge));
    assert!(start.elapsed() < Duration::from_secs(30));
    fs::remove_file(lab.fake().join("big-list")).expect("rm");
    lab.set("hang", "list", "");
    let start = Instant::now();
    assert_eq!(lab.vault.items().err(), Some(VaultError::Timeout));
    assert!(start.elapsed() < Duration::from_secs(10));
}

#[test]
fn lock_forgets_the_key_even_if_bw_fails() {
    let mut lab = Lab::new();
    let (_, key) = lab.unlocked();
    lab.set("exit", "lock", "1");
    lab.vault.lock();
    assert!(!lab.vault.unlocked());
    assert_eq!(lab.vault.items().err(), Some(VaultError::Locked));
    lab.answer("status", "{\"status\":\"locked\"}\n");
    lab.vault.status().expect("status");
    let last = lab.calls().pop().expect("call");
    assert_eq!(env_value(&last, "BW_SESSION"), None);
    assert!(!read(&last.join("env")).contains(&key));
}

#[test]
fn a_bad_session_key_is_refused() {
    let mut lab = Lab::new();
    lab.answer("unlock", "two words\n");
    let delivery = lab.password(&marker("master"));
    assert_eq!(
        lab.vault.unlock(delivery).err(),
        Some(VaultError::BadOutput)
    );
    assert!(!lab.vault.unlocked());
    let mut key = SessionKey::new(SESSION);
    assert!(TargetSink::accept(&mut key, b"line\nbreak").is_err());
    assert!(!key.is_set());
}

#[test]
fn a_wrong_password_fails_without_waiting() {
    // B2 with the fake: bw exits with an error; nothing is kept.
    let mut lab = Lab::new();
    lab.set("exit", "unlock", "1");
    let delivery = lab.password(&marker("master"));
    assert_eq!(
        lab.vault.unlock(delivery).err(),
        Some(VaultError::ProgramFailed)
    );
    assert!(!lab.vault.unlocked());
}

#[test]
fn a_bw_that_other_users_can_change_is_refused() {
    // Decided on 2026-12-02 (Q4). /tmp is reachable by every user, so the
    // folder and file modes there matter.
    use leyline_vault::bw::check_program;
    let dir = tempfile::Builder::new()
        .prefix("leyline-bw-check")
        .tempdir_in("/tmp")
        .expect("tempdir");
    let folder = dir.path().join("bin");
    fs::create_dir(&folder).expect("mkdir");
    let mode = |path: &Path, mode: u32| {
        fs::set_permissions(path, fs::Permissions::from_mode(mode)).expect("chmod");
    };
    mode(dir.path(), 0o755);
    mode(&folder, 0o755);
    let program = folder.join("bw");
    fs::copy(
        PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("tests/fixtures/fake-bw/bw"),
        &program,
    )
    .expect("copy");
    mode(&program, 0o755);
    assert_eq!(check_program(&program), Ok(()));
    mode(&program, 0o775);
    assert_eq!(
        check_program(&program),
        Err(VaultError::ProgramUnsafe),
        "group-writable file"
    );
    mode(&program, 0o757);
    assert_eq!(
        check_program(&program),
        Err(VaultError::ProgramUnsafe),
        "world-writable file"
    );
    mode(&program, 0o755);
    mode(&folder, 0o777);
    assert_eq!(
        check_program(&program),
        Err(VaultError::ProgramUnsafe),
        "writable folder"
    );
    mode(&folder, 0o755);
    // A link in a safe folder to a file in a writable one.
    let open = dir.path().join("open");
    fs::create_dir(&open).expect("mkdir");
    mode(&open, 0o777);
    let target = open.join("bw");
    fs::copy(&program, &target).expect("copy");
    mode(&target, 0o755);
    let link = folder.join("bw-link");
    std::os::unix::fs::symlink(&target, &link).expect("link");
    assert_eq!(
        check_program(&link),
        Err(VaultError::ProgramUnsafe),
        "link target"
    );
    mode(&program, 0o644);
    assert_eq!(
        check_program(&program),
        Err(VaultError::ProgramUnsafe),
        "not executable"
    );
    assert_eq!(
        check_program(Path::new("relative/bw")),
        Err(VaultError::ProgramUnsafe)
    );
    // BwVault refuses to start with it.
    mode(&program, 0o757);
    let config = BwConfig {
        program: program.clone(),
        root: dir.path().join("vault"),
        ca_file: None,
        timeout: DEFAULT_TIMEOUT,
        unlock_target: UNLOCK,
        session_target: SESSION,
    };
    assert_eq!(BwVault::new(config).err(), Some(VaultError::ProgramUnsafe));
}

#[test]
fn the_bw_version_is_shown() {
    let mut lab = Lab::new();
    // The fake treats every argument starting with -- as an option, so it
    // answers --version from the file named for the empty command.
    lab.answer("", "2026.11.1\n");
    assert_eq!(lab.vault.version().expect("version"), "2026.11.1");
    lab.answer("", "not a\nversion\n");
    assert_eq!(lab.vault.version().err(), Some(VaultError::BadOutput));
    let call = lab.calls().pop().expect("call");
    assert_eq!(args(&call), ["--nointeraction", "--version"]);
}

/// A folder in `/tmp`, which every user can reach, so modes and ACLs there
/// matter.
fn reachable_folder() -> tempfile::TempDir {
    let dir = tempfile::Builder::new()
        .prefix("leyline-bw-check")
        .tempdir_in("/tmp")
        .expect("tempdir");
    fs::set_permissions(dir.path(), fs::Permissions::from_mode(0o755)).expect("chmod");
    dir
}

fn program_in(folder: &Path, name: &str, text: &str) -> PathBuf {
    let path = folder.join(name);
    fs::write(&path, text).expect("write");
    fs::set_permissions(&path, fs::Permissions::from_mode(0o755)).expect("chmod");
    path
}

#[test]
fn the_interpreter_of_bw_is_checked_like_bw() {
    // Decided on 2026-12-02: `bw` runs with `node`, which must be as safe.
    use leyline_vault::bw::check_program;
    let dir = reachable_folder();
    let bin = dir.path().join("bin");
    fs::create_dir(&bin).expect("mkdir");
    fs::set_permissions(&bin, fs::Permissions::from_mode(0o755)).expect("chmod");
    let open = dir.path().join("open");
    fs::create_dir(&open).expect("mkdir");
    fs::set_permissions(&open, fs::Permissions::from_mode(0o777)).expect("chmod");
    // An interpreter by its full path, in a folder anyone can write.
    let node = program_in(&open, "node", "#!/bin/sh\n");
    let bw = program_in(&bin, "bw", &format!("#!{}\n", node.display()));
    assert_eq!(check_program(&bw), Err(VaultError::ProgramUnsafe));
    // Through `env`: the `node` beside `bw` is what `env` finds first.
    let bw = program_in(&bin, "bw", "#!/usr/bin/env node\n");
    let beside = program_in(&bin, "node", "#!/bin/sh\n");
    assert_eq!(check_program(&bw), Ok(()));
    fs::set_permissions(&beside, fs::Permissions::from_mode(0o775)).expect("chmod");
    assert_eq!(
        check_program(&bw),
        Err(VaultError::ProgramUnsafe),
        "group-writable node beside bw"
    );
    fs::remove_file(&beside).expect("remove");
    // Nothing called `node` where `env` looks: refused, never guessed.
    let bw = program_in(&bin, "bw", "#!/usr/bin/env leyline-no-such-interpreter\n");
    assert_eq!(check_program(&bw), Err(VaultError::ProgramUnsafe));
    // A program that is not a script has no interpreter to check.
    let binary = bin.join("binary");
    fs::copy("/bin/sh", &binary).expect("copy");
    assert_eq!(check_program(&binary), Ok(()));
}

#[cfg(target_os = "macos")]
fn chmod_acl(args: &[&str], path: &Path) {
    let status = std::process::Command::new("/bin/chmod")
        .args(args)
        .arg(path)
        .status()
        .expect("chmod");
    assert!(status.success());
}

#[cfg(target_os = "macos")]
#[test]
fn an_acl_that_lets_others_write_is_refused() {
    // Decided on 2026-12-02: mode bits are not the whole story on macOS.
    use leyline_vault::bw::check_program;
    let dir = reachable_folder();
    let bin = dir.path().join("bin");
    fs::create_dir(&bin).expect("mkdir");
    fs::set_permissions(&bin, fs::Permissions::from_mode(0o755)).expect("chmod");
    let bw = program_in(&bin, "bw", "#!/bin/sh\n");
    assert_eq!(check_program(&bw), Ok(()));
    chmod_acl(&["+a", "user:nobody allow write,append"], &bw);
    assert_eq!(
        check_program(&bw),
        Err(VaultError::ProgramUnsafe),
        "ACL on the file"
    );
    chmod_acl(&["-N"], &bw);
    assert_eq!(check_program(&bw), Ok(()));
    chmod_acl(&["+a", "user:nobody allow add_file,delete_child"], &bin);
    assert_eq!(
        check_program(&bw),
        Err(VaultError::ProgramUnsafe),
        "ACL on the folder"
    );
    chmod_acl(&["-N"], &bin);
    // An entry that only denies changes nothing.
    chmod_acl(&["+a", "user:nobody deny write"], &bw);
    assert_eq!(check_program(&bw), Ok(()));
    chmod_acl(&["-N"], &bw);
    // A folder of mode 0700 hides what is below it, unless an ACL lets
    // others in.
    let private = dir.path().join("private");
    fs::create_dir(&private).expect("mkdir");
    fs::set_permissions(&private, fs::Permissions::from_mode(0o700)).expect("chmod");
    let open = private.join("open");
    fs::create_dir(&open).expect("mkdir");
    fs::set_permissions(&open, fs::Permissions::from_mode(0o777)).expect("chmod");
    let hidden = program_in(&open, "bw", "#!/bin/sh\n");
    assert_eq!(check_program(&hidden), Ok(()));
    chmod_acl(&["+a", "user:nobody allow search"], &private);
    assert_eq!(
        check_program(&hidden),
        Err(VaultError::ProgramUnsafe),
        "an ACL lets others into the 0700 folder"
    );
    chmod_acl(&["-N"], &private);
}
