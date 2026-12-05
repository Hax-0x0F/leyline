//! The `bw` folders that no mapped account uses, through the FFI: what is
//! in use comes from open logins, unlocked vaults and the keychain's state
//! of remembered locations. Synthetic folders in a temporary folder; `bw`
//! never runs.

use std::collections::BTreeMap;
use std::fs;
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex};

use leyline_core::model::Id;
use leyline_core::{LocalState, StoreKey, VaultId, VaultMapping, WorkspaceMode, WorkspacePlace};
use leyline_ffi::bw_folders::{
    BwFolderFailed, BwFolderProblem, BwFolders, BwRemoveFailure, remove_bw_folders,
    unused_bw_folders,
};
use leyline_ffi::logins::{
    HelperPaths, KeychainError, KeychainStore, LockEvent, Logins, VaultMappingValue, open_logins,
};
use leyline_ffi::{default_limits, open_workspace};

mod support;

#[derive(Default)]
struct Memory(Mutex<BTreeMap<String, Vec<u8>>>);

impl KeychainStore for Memory {
    fn load(&self, _service: String, account: String) -> Result<Option<Vec<u8>>, KeychainError> {
        Ok(self.0.lock().expect("lock").get(&account).cloned())
    }

    fn save(
        &self,
        _service: String,
        account: String,
        _label: String,
        bytes: Vec<u8>,
    ) -> Result<(), KeychainError> {
        self.0.lock().expect("lock").insert(account, bytes);
        Ok(())
    }
}

impl Memory {
    fn put(&self, location: &str, bytes: Vec<u8>) {
        self.0
            .lock()
            .expect("lock")
            .insert(StoreKey::for_location(location).account, bytes);
    }
}

const OPEN: &str = "/synthetic/workspaces/logins";
const REMEMBERED: &str = "/synthetic/workspaces/remembered";

fn fixture() -> PathBuf {
    PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../leyline-core/tests/fixtures/logins")
}

fn account(email: &str) -> leyline_core::VaultwardenAccount {
    leyline_core::VaultwardenAccount {
        server: "https://vault.example.com".to_owned(),
        email: email.to_owned(),
        ca_file: None,
    }
}

fn folder(email: &str) -> String {
    account(email).bw_folder()
}

/// The folder as `bw` leaves it, with a cache file.
fn make(root: &Path, name: &str) {
    fs::create_dir_all(root.join(name).join("data")).expect("mkdir");
    fs::write(root.join(name).join("data/data.json"), b"cache").expect("write");
}

/// A remembered workspace whose saved state maps `email` under an alias.
fn remembered(keychain: &Memory, email: &str) {
    let mut local = LocalState::new(WorkspacePlace {
        id: Id("eeeeeeee-0009-4000-8000-000000000001".to_owned()),
        mode: WorkspaceMode::Folder,
        location: REMEMBERED.to_owned(),
    });
    local
        .set_mapping(
            &VaultId::Vaultwarden(Some("team".to_owned())),
            VaultMapping::Vaultwarden(account(email)),
        )
        .expect("map");
    keychain.put(REMEMBERED, local.encode());
}

/// Logins of the fixture opened at [`OPEN`], with `email` as its default
/// Vaultwarden account and the synthetic helper.
fn open(keychain: &Arc<Memory>, dir: &Path, email: &str) -> Arc<Logins> {
    let paths = HelperPaths {
        vault_helper: support::fake_vault_helper(dir),
        bw_program: Some("/synthetic/bw".to_owned()),
        bw_data: dir.join("bw").to_string_lossy().into_owned(),
    };
    let workspace =
        open_workspace(fixture().to_string_lossy().into_owned(), default_limits()).expect("open");
    let logins =
        open_logins(workspace, OPEN.to_owned(), keychain.clone(), paths, 15).expect("logins");
    logins
        .set_vault_mapping(
            "vaultwarden".to_owned(),
            VaultMappingValue::Vaultwarden {
                server: "https://vault.example.com".to_owned(),
                email: email.to_owned(),
                ca_file: None,
            },
        )
        .expect("map");
    logins
}

fn names(found: &BwFolders) -> Vec<String> {
    match found {
        BwFolders::Listed { folders } => folders.iter().map(|f| f.name.clone()).collect(),
        other => panic!("{other:?}"),
    }
}

fn locations() -> Vec<String> {
    vec![OPEN.to_owned(), REMEMBERED.to_owned()]
}

#[test]
fn folders_of_open_and_remembered_workspaces_are_kept_and_others_listed() {
    let dir = tempfile::tempdir().expect("tempdir");
    let bw = dir.path().join("bw");
    let keychain = Arc::new(Memory::default());
    remembered(&keychain, "team@example.com");
    let logins = open(&keychain, dir.path(), "alice@example.com");
    for email in ["alice@example.com", "team@example.com", "old@example.com"] {
        make(&bw, &folder(email));
    }
    fs::create_dir_all(bw.join("data")).expect("mkdir");

    let bw_data = bw.to_string_lossy().into_owned();
    let found = unused_bw_folders(
        bw_data.clone(),
        keychain.clone(),
        vec![logins.clone()],
        locations(),
    );
    assert_eq!(
        names(&found),
        vec![folder("old@example.com"), "shared".to_owned()]
    );
    if let BwFolders::Listed { folders } = &found {
        assert_eq!(folders[0].bytes, 5);
        assert!(!folders[0].shared && folders[1].shared);
        assert!(folders[0].modified.is_some());
        assert_eq!(folders[0].problem, None);
    }

    // Without the remembered location, its account's folder is listed too.
    let only_open = unused_bw_folders(
        bw_data.clone(),
        keychain.clone(),
        vec![logins.clone()],
        vec![OPEN.to_owned()],
    );
    assert!(names(&only_open).contains(&folder("team@example.com")));

    let removal = remove_bw_folders(
        bw_data.clone(),
        keychain.clone(),
        vec![logins.clone()],
        locations(),
        vec![
            folder("old@example.com"),
            folder("team@example.com"),
            folder("alice@example.com"),
            "shared".to_owned(),
            "../elsewhere".to_owned(),
        ],
    );
    assert_eq!(
        removal.removed,
        vec![folder("old@example.com"), "shared".to_owned()]
    );
    assert_eq!(
        removal.failed,
        vec![
            BwFolderFailed {
                name: folder("team@example.com"),
                failure: BwRemoveFailure::InUse
            },
            BwFolderFailed {
                name: folder("alice@example.com"),
                failure: BwRemoveFailure::InUse
            },
            BwFolderFailed {
                name: "../elsewhere".to_owned(),
                failure: BwRemoveFailure::NotABwFolder
            },
        ]
    );
    assert!(bw.join(folder("team@example.com")).exists());
    assert!(bw.join(folder("alice@example.com")).exists());
    assert_eq!(
        names(&unused_bw_folders(
            bw_data,
            keychain,
            vec![logins],
            locations()
        )),
        Vec::<String>::new()
    );
}

#[test]
fn an_unreadable_state_keeps_every_folder() {
    let dir = tempfile::tempdir().expect("tempdir");
    let bw = dir.path().join("bw");
    make(&bw, &folder("old@example.com"));
    let keychain = Arc::new(Memory::default());
    keychain.put(REMEMBERED, b"{\"format\":".to_vec());
    let bw_data = bw.to_string_lossy().into_owned();

    assert_eq!(
        unused_bw_folders(bw_data.clone(), keychain.clone(), Vec::new(), locations()),
        BwFolders::Unsure
    );
    let removal = remove_bw_folders(
        bw_data,
        keychain,
        Vec::new(),
        locations(),
        vec![folder("old@example.com")],
    );
    assert_eq!(removal.removed, Vec::<String>::new());
    assert_eq!(removal.failed[0].failure, BwRemoveFailure::Unsure);
    assert!(bw.join(folder("old@example.com")).exists());
}

#[test]
fn the_folder_of_an_unlocked_vault_is_refused_as_unlocked() {
    let dir = tempfile::tempdir().expect("tempdir");
    let bw = dir.path().join("bw");
    let keychain = Arc::new(Memory::default());
    let logins = open(&keychain, dir.path(), "alice@example.com");
    logins
        .unlock_vaultwarden(b"synthetic-master".to_vec())
        .expect("unlock");
    make(&bw, &folder("alice@example.com"));
    let bw_data = bw.to_string_lossy().into_owned();

    let removal = remove_bw_folders(
        bw_data.clone(),
        keychain.clone(),
        vec![logins.clone()],
        Vec::new(),
        vec![folder("alice@example.com")],
    );
    assert_eq!(removal.failed[0].failure, BwRemoveFailure::Unlocked);

    // A remap locks the vault: the old account's folder is no longer used.
    logins.lock_all(LockEvent::Person);
    logins
        .set_vault_mapping(
            "vaultwarden".to_owned(),
            VaultMappingValue::Vaultwarden {
                server: "https://vault.example.com".to_owned(),
                email: "ops@example.com".to_owned(),
                ca_file: None,
            },
        )
        .expect("remap");
    let found = unused_bw_folders(
        bw_data.clone(),
        keychain.clone(),
        vec![logins.clone()],
        Vec::new(),
    );
    assert_eq!(names(&found), vec![folder("alice@example.com")]);
    let removal = remove_bw_folders(
        bw_data,
        keychain,
        vec![logins],
        Vec::new(),
        vec![folder("alice@example.com")],
    );
    assert_eq!(removal.removed, vec![folder("alice@example.com")]);
}

#[test]
fn a_link_or_an_unreadable_bw_folder_is_reported() {
    let dir = tempfile::tempdir().expect("tempdir");
    let bw = dir.path().join("bw");
    let outside = dir.path().join("outside");
    fs::create_dir_all(&outside).expect("mkdir");
    fs::create_dir_all(&bw).expect("mkdir");
    std::os::unix::fs::symlink(&outside, bw.join(folder("old@example.com"))).expect("symlink");
    let keychain: Arc<Memory> = Arc::new(Memory::default());
    let found = unused_bw_folders(
        bw.to_string_lossy().into_owned(),
        keychain.clone(),
        Vec::new(),
        Vec::new(),
    );
    match found {
        BwFolders::Listed { folders } => {
            assert_eq!(folders[0].problem, Some(BwFolderProblem::Link));
        }
        other => panic!("{other:?}"),
    }
    let linked = dir.path().join("linked");
    std::os::unix::fs::symlink(&bw, &linked).expect("symlink");
    assert_eq!(
        unused_bw_folders(
            linked.to_string_lossy().into_owned(),
            keychain,
            Vec::new(),
            Vec::new()
        ),
        BwFolders::Unreadable
    );
}
