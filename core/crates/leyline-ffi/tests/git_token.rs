//! The token for a team remote over HTTPS through the FFI (ADR 0033,
//! section 10): kept in the keychain under its host, never returned, and
//! given to git only for that host. No network: the `git` that runs is a
//! stand-in for the network calls (see the core's `tests/git_https.rs`),
//! and the askpass program is the real one. Fails, never skips, without
//! git.

use std::collections::BTreeMap;
use std::fs;
use std::os::unix::fs::PermissionsExt;
use std::path::{Path, PathBuf};
use std::process::Command;
use std::sync::{Arc, Mutex};

use leyline_ffi::git::{GitFailure, GitPaths};
use leyline_ffi::git_token::{GIT_TOKEN_SERVICE, git_token_clear, git_token_kept, git_token_set};
use leyline_ffi::logins::{KeychainError, KeychainStore};
use leyline_ffi::workspaces::{NewRepoFailure, git_clone_start_https};
use leyline_ffi::{default_limits, open_workspace};

const TOKEN: &str = "synthetic-token-for-com-5e10";
const OTHER: &str = "synthetic-token-for-org-0c4f";

/// A keychain in memory that records which accounts were read.
#[derive(Default)]
struct Memory {
    items: Mutex<BTreeMap<(String, String), Vec<u8>>>,
    read: Mutex<Vec<String>>,
}

impl KeychainStore for Memory {
    fn load(&self, service: String, account: String) -> Result<Option<Vec<u8>>, KeychainError> {
        self.read.lock().expect("lock").push(account.clone());
        Ok(self
            .items
            .lock()
            .expect("lock")
            .get(&(service, account))
            .cloned())
    }

    fn save(
        &self,
        service: String,
        account: String,
        _label: String,
        bytes: Vec<u8>,
    ) -> Result<(), KeychainError> {
        self.items
            .lock()
            .expect("lock")
            .insert((service, account), bytes);
        Ok(())
    }
}

#[test]
fn a_token_is_kept_under_its_host_and_never_returned() {
    let keychain = Arc::new(Memory::default());
    let url = "https://ann@Example.com/team/ws.git".to_owned();
    assert!(!git_token_kept(keychain.clone(), url.clone()).expect("kept"));
    let host = git_token_set(keychain.clone(), url.clone(), TOKEN.to_owned()).expect("set");
    assert_eq!((host.host.as_str(), host.port), ("example.com", 443));
    // One item, for exactly that origin; no other account is touched.
    {
        let items = keychain.items.lock().expect("lock");
        assert_eq!(items.len(), 1);
        let ((service, account), bytes) = items.iter().next().expect("one item");
        assert_eq!(service, GIT_TOKEN_SERVICE);
        assert_eq!(account, "https://example.com:443");
        assert_eq!(bytes, TOKEN.as_bytes());
    }
    assert!(git_token_kept(keychain.clone(), url.clone()).expect("kept"));
    // The same name on another port, another host and a parent domain have
    // no token.
    for other in [
        "https://example.com:8443/x.git",
        "https://example.org/x.git",
        "https://team.example.com/x.git",
    ] {
        assert!(
            !git_token_kept(keychain.clone(), other.to_owned()).expect("kept"),
            "{other}"
        );
    }
    // It is replaced, then removed.
    git_token_set(keychain.clone(), url.clone(), OTHER.to_owned()).expect("replace");
    assert!(git_token_kept(keychain.clone(), url.clone()).expect("kept"));
    git_token_clear(keychain.clone(), url.clone()).expect("clear");
    assert!(!git_token_kept(keychain.clone(), url).expect("kept"));
}

#[test]
fn a_token_that_is_not_plain_and_an_address_that_is_not_https_are_refused() {
    let keychain = Arc::new(Memory::default());
    let url = "https://example.com/team/ws.git";
    for bad in [
        "",
        "two words",
        "line\nbreak",
        "tab\there",
        "ünicode",
        &"x".repeat(5000),
    ] {
        match git_token_set(keychain.clone(), url.to_owned(), bad.to_owned()) {
            Err(GitFailure::LocalState { message }) => {
                assert!(
                    !message.contains(bad) || bad.is_empty(),
                    "no token in the words"
                );
            }
            other => panic!("{bad:?}: {other:?}"),
        }
    }
    assert!(matches!(
        git_token_set(
            keychain.clone(),
            "http://example.com/x.git".to_owned(),
            TOKEN.to_owned()
        ),
        Err(GitFailure::UnsupportedRemote { .. })
    ));
    assert!(matches!(
        git_token_set(
            keychain.clone(),
            "ssh://example.com/x.git".to_owned(),
            TOKEN.to_owned()
        ),
        Err(GitFailure::UnsupportedRemote { .. })
    ));
    // A password in the address is named, and shown nowhere.
    match git_token_set(
        keychain.clone(),
        "https://ann:synthetic-password@example.com/x.git".to_owned(),
        TOKEN.to_owned(),
    ) {
        Err(error) => {
            assert_eq!(error, GitFailure::PasswordInUrl);
            assert!(!format!("{error:?}").contains("synthetic-password"));
        }
        Ok(_) => panic!("a password in the address"),
    }
    assert!(
        keychain.items.lock().expect("lock").is_empty(),
        "nothing was kept"
    );
}

// ---------------------------------------------------------------------------
// Through a repository
// ---------------------------------------------------------------------------

fn system_git() -> PathBuf {
    let path = std::env::var_os("PATH").expect("PATH is set");
    std::env::split_paths(&path)
        .map(|dir| dir.join("git"))
        .find(|candidate| candidate.is_file())
        .expect("git must be installed for this test; it never skips")
}

fn setup(git: &Path, dir: &Path, args: &[&str]) -> String {
    let output = Command::new(git)
        .args(args)
        .current_dir(dir)
        .env_clear()
        .env("PATH", "/usr/bin:/bin")
        .env("GIT_CONFIG_NOSYSTEM", "1")
        .env("GIT_CONFIG_GLOBAL", "/dev/null")
        .env("GIT_AUTHOR_NAME", "Setup")
        .env("GIT_AUTHOR_EMAIL", "setup@example.com")
        .env("GIT_COMMITTER_NAME", "Setup")
        .env("GIT_COMMITTER_EMAIL", "setup@example.com")
        .output()
        .expect("run git");
    assert!(output.status.success(), "git {args:?}");
    String::from_utf8_lossy(&output.stdout).trim().to_owned()
}

fn copy_tree(from: &Path, to: &Path) {
    fs::create_dir_all(to).expect("mkdir");
    for entry in fs::read_dir(from).expect("read dir") {
        let entry = entry.expect("entry");
        let target = to.join(entry.file_name());
        if entry.file_type().expect("type").is_dir() {
            copy_tree(&entry.path(), &target);
        } else {
            fs::copy(entry.path(), target).expect("copy");
        }
    }
}

fn askpass_binary() -> PathBuf {
    let found = |dir: &Path| {
        let candidate = dir.join("leyline-askpass");
        candidate.is_file().then_some(candidate)
    };
    let exe = std::env::current_exe().expect("current exe");
    if let Some(found) = exe.ancestors().skip(1).find_map(found) {
        return found;
    }
    let status = Command::new(env!("CARGO"))
        .args(["build", "-p", "leyline-askpass"])
        .current_dir(env!("CARGO_MANIFEST_DIR"))
        .status()
        .expect("cargo build");
    assert!(status.success(), "building leyline-askpass");
    let profile = if cfg!(debug_assertions) {
        "debug"
    } else {
        "release"
    };
    found(
        &Path::new(env!("CARGO_MANIFEST_DIR"))
            .join("../../target")
            .join(profile),
    )
    .expect("leyline-askpass was built")
}

fn fake_git(dir: &Path, real: &Path) -> PathBuf {
    let script = format!(
        r#"#!/bin/sh
real='{real}'
out='{out}'
sub=''
url=''
for a in "$@"; do
  case "$a" in
    fetch|push|ls-remote) [ -z "$sub" ] && sub="$a" ;;
    https://*) url="$a" ;;
  esac
done
if [ -z "$sub" ]; then exec "$real" "$@"; fi
authority=${{url#https://}}; authority=${{authority%%/*}}; authority=${{authority#*@}}
mkdir -p "$out/seen"
"$GIT_ASKPASS" "Password for 'https://$authority': " > "$out/seen/pass-$authority" 2>/dev/null
"$GIT_ASKPASS" "Password for 'https://example.net': " > "$out/seen/pass-redirect" 2>/dev/null
echo "fatal: Authentication failed for 'https://$authority/'" >&2
exit 128
"#,
        real = real.display(),
        out = dir.display(),
    );
    let path = dir.join("git");
    fs::write(&path, script).expect("write");
    fs::set_permissions(&path, fs::Permissions::from_mode(0o755)).expect("chmod");
    path
}

#[test]
#[allow(clippy::too_many_lines)]
fn a_fetch_over_https_gives_the_token_to_its_host_only_and_returns_none_of_it() {
    let real = system_git();
    let temp = tempfile::tempdir().expect("temp");
    let base = fs::canonicalize(temp.path()).expect("canonical");
    let root = base.join("ws");
    let out = base.join("out");
    let sockets = base.join("sockets");
    fs::create_dir_all(&out).expect("out");
    fs::create_dir_all(&sockets).expect("sockets");
    fs::set_permissions(&sockets, fs::Permissions::from_mode(0o700)).expect("mode");
    copy_tree(
        &Path::new(env!("CARGO_MANIFEST_DIR"))
            .join("../leyline-core/tests/fixtures/valid-workspace"),
        &root,
    );
    let url = "https://example.com/team/ws.git";
    setup(&real, &root, &["init", "-q", "-b", "main"]);
    setup(&real, &root, &["add", "-A"]);
    setup(&real, &root, &["commit", "-q", "-m", "base"]);
    setup(&real, &root, &["remote", "add", "origin", url]);
    setup(&real, &root, &["config", "branch.main.remote", "origin"]);
    setup(
        &real,
        &root,
        &["config", "branch.main.merge", "refs/heads/main"],
    );
    let head = setup(&real, &root, &["rev-parse", "HEAD"]);
    setup(
        &real,
        &root,
        &["update-ref", "refs/remotes/origin/main", &head],
    );

    let keychain = Arc::new(Memory::default());
    git_token_set(keychain.clone(), url.to_owned(), TOKEN.to_owned()).expect("set");
    git_token_set(
        keychain.clone(),
        "https://example.org/x.git".to_owned(),
        OTHER.to_owned(),
    )
    .expect("set");
    keychain.read.lock().expect("lock").clear();

    let workspace = open_workspace(root.display().to_string(), default_limits()).expect("open");
    let repo = Arc::clone(&workspace)
        .open_git_https(
            GitPaths {
                git: fake_git(&out, &real).display().to_string(),
                ssh: "/usr/bin/ssh".to_owned(),
                known_hosts: base.join("state/known_hosts").display().to_string(),
            },
            askpass_binary().display().to_string(),
            sockets.display().to_string(),
            keychain.clone(),
        )
        .expect("open git over https");
    let logins = leyline_ffi::logins::open_logins(
        Arc::clone(&workspace),
        root.display().to_string(),
        keychain.clone(),
        leyline_ffi::logins::HelperPaths {
            vault_helper: "/synthetic/no-such-helper".to_owned(),
            bw_program: None,
            bw_data: base.join("bw").display().to_string(),
        },
        15,
    )
    .expect("logins");
    keychain.read.lock().expect("lock").clear();

    let error = repo
        .fetch(Arc::clone(&logins))
        .expect_err("a login the server refused");
    // The token went to its host, and the prompt for another host got none.
    let seen = |name: &str| fs::read_to_string(out.join("seen").join(name)).ok();
    assert_eq!(
        seen("pass-example.com").as_deref(),
        Some(&format!("{TOKEN}\n")[..])
    );
    assert_eq!(seen("pass-redirect").as_deref(), Some(""));
    // Only the account of that origin was read for the token.
    let accounts = keychain.read.lock().expect("lock").clone();
    assert!(accounts.iter().any(|a| a == "https://example.com:443"));
    assert!(
        !accounts.iter().any(|a| a.contains("example.org")),
        "{accounts:?}"
    );
    // Nothing the FFI returned holds a token: not the error, the status
    // of the repository, the push sheet or the settings.
    let mut values = vec![format!("{error:?}")];
    values.push(format!("{:?}", repo.status()));
    values.push(format!("{:?}", repo.sync_counts()));
    values.push(format!("{:?}", logins.git_settings()));
    values.push(format!(
        "{:?}",
        git_token_kept(keychain.clone(), url.to_owned())
    ));
    match repo.push_info(Arc::clone(&logins)) {
        Ok(sheet) => {
            assert_eq!(sheet.host, "example.com");
            assert!(sheet.key_fingerprint.is_none());
            assert_eq!(sheet.url, url);
            values.push(format!("{sheet:?}"));
        }
        Err(failure) => values.push(format!("{failure:?}")),
    }
    for value in values {
        assert!(!value.contains(TOKEN) && !value.contains(OTHER), "{value}");
    }
    // And no file of the workspace or its repository holds one.
    let mut folders = vec![root.clone()];
    while let Some(folder) = folders.pop() {
        for entry in fs::read_dir(&folder).expect("read dir").flatten() {
            if entry.file_type().expect("type").is_dir() {
                folders.push(entry.path());
            } else if let Ok(bytes) = fs::read(entry.path()) {
                let text = String::from_utf8_lossy(&bytes);
                assert!(
                    !text.contains(TOKEN) && !text.contains(OTHER),
                    "{}",
                    entry.path().display()
                );
            }
        }
    }
}

/// Join a Team over HTTPS: the clone gives git the token of the remote's
/// host only, needs no SSH key, and keeps the token out of its errors and
/// of the folder it made. Without a token git is not started.
#[test]
fn a_clone_over_https_gives_the_token_to_its_host_only() {
    let real = system_git();
    let temp = tempfile::tempdir().expect("temp");
    let base = fs::canonicalize(temp.path()).expect("canonical");
    let out = base.join("out");
    let sockets = base.join("sockets");
    let parent = base.join("parent");
    for dir in [&out, &sockets, &parent] {
        fs::create_dir_all(dir).expect("dir");
    }
    fs::set_permissions(&sockets, fs::Permissions::from_mode(0o700)).expect("mode");
    let git = fake_git(&out, &real).display().to_string();
    let start = |keychain: Arc<Memory>, name: &str| {
        git_clone_start_https(
            GitPaths {
                git: git.clone(),
                ssh: "/usr/bin/ssh".to_owned(),
                known_hosts: base.join("state/known_hosts").display().to_string(),
            },
            parent.display().to_string(),
            name.to_owned(),
            askpass_binary().display().to_string(),
            sockets.display().to_string(),
            keychain,
        )
        .expect("start")
    };
    let url = "https://example.com/team/ws.git";

    let empty = Arc::new(Memory::default());
    let refused = start(empty, "none").run(url.to_owned(), None, default_limits());
    assert!(
        matches!(
            refused,
            Err(NewRepoFailure::Git {
                failure: GitFailure::NotBound { .. }
            })
        ),
        "{refused:?}"
    );
    assert!(!out.join("seen").exists(), "git ran without a token");

    let keychain = Arc::new(Memory::default());
    git_token_set(keychain.clone(), url.to_owned(), TOKEN.to_owned()).expect("set");
    git_token_set(
        keychain.clone(),
        "https://example.org/x.git".to_owned(),
        OTHER.to_owned(),
    )
    .expect("set");
    keychain.read.lock().expect("lock").clear();

    let clone = start(Arc::clone(&keychain), "team");
    let failure = clone
        .run(url.to_owned(), None, default_limits())
        .expect_err("the stand-in refuses the login");
    let seen = |name: &str| fs::read_to_string(out.join("seen").join(name)).unwrap_or_default();
    assert_eq!(seen("pass-example.com").trim(), TOKEN);
    assert_eq!(seen("pass-redirect"), "", "another host got an answer");
    assert_eq!(
        *keychain.read.lock().expect("lock"),
        vec!["https://example.com:443".to_owned()]
    );
    let text = format!("{failure:?}{failure}");
    assert!(!text.contains(TOKEN) && !text.contains(OTHER), "{text}");
    for file in walk(Path::new(&clone.path())) {
        let bytes = fs::read(&file).expect("read");
        assert!(
            !bytes.windows(TOKEN.len()).any(|w| w == TOKEN.as_bytes()),
            "{} holds the token",
            file.display()
        );
    }
}

fn walk(dir: &Path) -> Vec<PathBuf> {
    let mut files = Vec::new();
    for entry in fs::read_dir(dir).expect("dir") {
        let path = entry.expect("entry").path();
        if path.is_dir() {
            files.extend(walk(&path));
        } else {
            files.push(path);
        }
    }
    files
}
