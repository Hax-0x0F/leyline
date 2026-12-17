//! Making, renaming and forgetting workspaces through the FFI (ADR 0030):
//! `git init` of a workspace folder, the remote shown before it is
//! confirmed, a rename that the shell commits as a save, and Forget on
//! This Computer, which removes only this location's local state and
//! keeps the workspace-id item when it names another copy. On a
//! workspace written when the test runs. Fails, never skips, without git on
//! `PATH`.

use std::collections::BTreeMap;
use std::fs;
use std::path::PathBuf;
use std::sync::{Arc, Mutex};

use leyline_core::StoreKey;
use leyline_core::model::Id;
use leyline_ffi::git::GitPaths;
use leyline_ffi::logins::{HelperPaths, KeychainError, KeychainStore, open_logins};
use leyline_ffi::saved::SaveActionKind;
use leyline_ffi::types::FoundKind;
use leyline_ffi::workspaces::{
    KeychainEraser, NewRepoFailure, forget_local_state, git_init_workspace, git_remote_view,
};
use leyline_ffi::{default_limits, open_workspace};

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

impl KeychainEraser for Memory {
    fn delete(&self, _service: String, account: String) -> Result<(), KeychainError> {
        self.0.lock().expect("lock").remove(&account);
        Ok(())
    }
}

fn system_git() -> PathBuf {
    let path = std::env::var_os("PATH").expect("PATH is set");
    std::env::split_paths(&path)
        .map(|dir| dir.join("git"))
        .find(|candidate| candidate.is_file())
        .expect("git must be installed for this test; it never skips")
}

const WORKSPACE: &str =
    "schema: leyline/v0\nkind: workspace\nid: bbbbbbbb-0000-4000-8000-0000000000b1\nname: Lab\n";
const WORKSPACE_ID: &str = "bbbbbbbb-0000-4000-8000-0000000000b1";

fn helper_paths(base: &std::path::Path) -> HelperPaths {
    HelperPaths {
        vault_helper: "/synthetic/no-such-helper".to_owned(),
        bw_program: None,
        bw_data: base.join("bw").display().to_string(),
    }
}

#[test]
fn a_folder_becomes_a_repository_and_a_rename_is_a_save() {
    let dir = tempfile::tempdir().expect("temp dir");
    let base = fs::canonicalize(dir.path()).expect("canonical");
    let root = base.join("Lab");
    fs::create_dir(&root).expect("mkdir");
    fs::write(root.join("leyline.yml"), WORKSPACE).expect("write");
    let paths = GitPaths {
        git: system_git().display().to_string(),
        ssh: "/usr/bin/ssh".to_owned(),
        known_hosts: base.join("state/known_hosts").display().to_string(),
    };
    git_init_workspace(paths.clone(), root.display().to_string()).expect("init");
    assert!(root.join(".git").is_dir());
    assert_eq!(
        git_init_workspace(paths, root.display().to_string()),
        Err(NewRepoFailure::AlreadyRepository)
    );

    let workspace = open_workspace(root.display().to_string(), default_limits()).expect("open");
    let base_version = workspace.workspace_file_version().expect("version");
    let renamed = workspace
        .rename_workspace("  Lab two ".to_owned(), base_version.clone())
        .expect("renamed");
    assert_eq!(renamed.info().name.as_deref(), Some("Lab two"));
    let change = renamed.take_saved_change().expect("a save to commit");
    assert_eq!(change.action, SaveActionKind::Change);
    assert_eq!(change.kind, FoundKind::Workspace);
    assert_eq!(change.paths, ["leyline.yml"]);
    assert_eq!(change.names, ["Lab two"]);
    assert!(renamed.take_saved_change().is_none(), "taken once");
    // The old version is a conflict.
    assert!(
        renamed
            .rename_workspace("Lab three".to_owned(), base_version)
            .is_err()
    );
}

#[test]
fn a_remote_is_shown_without_its_user_name_and_only_ssh_and_https_pass() {
    let shown =
        git_remote_view("ssh://git@example.com:2222/team/lab.git".to_owned()).expect("view");
    assert_eq!(shown.host, "example.com");
    assert_eq!(shown.port, Some(2222));
    assert_eq!(shown.shown, "ssh://example.com:2222/team/lab.git");
    let scp = git_remote_view("git@example.com:team/lab.git".to_owned()).expect("view");
    assert_eq!(scp.shown, "example.com:team/lab.git");
    assert_eq!(scp.port, None);
    let https =
        git_remote_view("https://ann@Example.com:8443/team/lab.git".to_owned()).expect("view");
    assert_eq!(https.host, "example.com");
    assert_eq!(https.port, Some(8443));
    assert_eq!(https.shown, "https://example.com:8443/team/lab.git");
    for refused in [
        "http://example.com/lab.git",
        "/srv/git/lab.git",
        "-oProxyCommand=x:lab.git",
        "ext::sh -c x",
        "[git.example.com:x@attacker.example.net]:team/lab.git",
    ] {
        assert!(
            matches!(
                git_remote_view(refused.to_owned()),
                Err(NewRepoFailure::Git { .. })
            ),
            "{refused}"
        );
    }
    for url in [
        "ssh://ann:Secret1@example.com/lab.git",
        "https://ann:Secret1@example.com/lab.git",
    ] {
        let password = git_remote_view(url.to_owned());
        assert_eq!(password, Err(NewRepoFailure::PasswordInUrl), "{url}");
        assert!(!format!("{password:?}").contains("Secret1"));
    }
}

#[test]
fn forget_removes_only_this_locations_local_state() {
    let dir = tempfile::tempdir().expect("temp dir");
    let base = fs::canonicalize(dir.path()).expect("canonical");
    let root = base.join("Lab");
    fs::create_dir(&root).expect("mkdir");
    fs::write(root.join("leyline.yml"), WORKSPACE).expect("write");
    let workspace = open_workspace(root.display().to_string(), default_limits()).expect("open");
    let keychain = Arc::new(Memory::default());
    let logins = open_logins(
        Arc::clone(&workspace),
        root.display().to_string(),
        keychain.clone(),
        helper_paths(&base),
        15,
    )
    .expect("logins");
    logins
        .set_git_author("Ann".to_owned(), "ann@example.com".to_owned())
        .expect("author");
    // Another location's item stays.
    keychain
        .save(
            String::new(),
            "another-location".to_owned(),
            String::new(),
            b"{}".to_vec(),
        )
        .expect("save");
    let before = keychain.0.lock().expect("lock").len();
    assert_eq!(before, 3, "this location, its workspace id, and another");
    forget_local_state(
        root.display().to_string(),
        Some("bbbbbbbb-0000-4000-8000-0000000000b1".to_owned()),
        keychain.clone(),
        keychain.clone(),
    )
    .expect("forget");
    let left: Vec<String> = keychain.0.lock().expect("lock").keys().cloned().collect();
    assert_eq!(left, ["another-location"]);
    assert!(root.join("leyline.yml").is_file(), "no file is touched");
}

#[test]
fn forget_keeps_the_workspace_id_item_of_another_location() {
    let dir = tempfile::tempdir().expect("temp dir");
    let base = fs::canonicalize(dir.path()).expect("canonical");
    let keychain = Arc::new(Memory::default());
    // Two copies of one workspace, with one id, each with local state.
    let mut locations = Vec::new();
    for name in ["Lab", "Copy"] {
        let root = base.join(name);
        fs::create_dir(&root).expect("mkdir");
        fs::write(root.join("leyline.yml"), WORKSPACE).expect("write");
        let location = root.display().to_string();
        let workspace = open_workspace(location.clone(), default_limits()).expect("open");
        let logins = open_logins(
            Arc::clone(&workspace),
            location.clone(),
            keychain.clone(),
            helper_paths(&base),
            15,
        )
        .expect("logins");
        logins
            .set_git_author("Ann".to_owned(), "ann@example.com".to_owned())
            .expect("author");
        locations.push(location);
    }
    let lab = StoreKey::for_location(&locations[0]).account;
    let copy = StoreKey::for_location(&locations[1]).account;
    let id = StoreKey::for_workspace_id(&Id(WORKSPACE_ID.to_owned())).account;
    // The id item names the first copy.
    keychain
        .save(
            String::new(),
            id.clone(),
            String::new(),
            lab.clone().into_bytes(),
        )
        .expect("save");
    assert_eq!(keychain.0.lock().expect("lock").len(), 3);
    // Forget on This Computer and Move to Trash both forget this way.
    forget_local_state(
        locations[1].clone(),
        Some(WORKSPACE_ID.to_owned()),
        keychain.clone(),
        keychain.clone(),
    )
    .expect("forget");
    let left = keychain.0.lock().expect("lock").clone();
    assert!(!left.contains_key(&copy), "this location's state goes");
    assert!(left.contains_key(&lab), "the other location's state stays");
    assert_eq!(
        left.get(&id).map(Vec::as_slice),
        Some(lab.as_bytes()),
        "the id item names the other location and stays"
    );
    for location in &locations {
        assert!(PathBuf::from(location).join("leyline.yml").is_file());
    }
}
