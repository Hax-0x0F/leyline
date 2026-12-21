//! A token for a team remote over HTTPS (ADR 0033, section 10): it reaches
//! only the host it is kept for, and it is nowhere else.
//!
//! No network. The `git` that the core runs is a stand-in script: for
//! `fetch`, `push` and `ls-remote` it asks the askpass program the way git
//! does for an HTTPS remote (`Password for 'https://host': `), once for the
//! host of the URL it was given and once for another host, as a redirect
//! would, writes the answers to files and fails as a rejected login does.
//! Every other call goes to the system git. The askpass program is the real
//! `leyline-askpass`, and the tokens come from a fake keychain that records
//! which host asked for one. Fails, never skips, without git.

use std::collections::BTreeMap;
use std::fs;
use std::os::unix::fs::PermissionsExt;
use std::path::{Path, PathBuf};
use std::process::Command;
use std::sync::{Arc, Mutex};

use leyline_core::{
    FolderSource, GitAuthor, GitCancel, GitError, GitLocal, GitSettings, GitWorkspace, HttpsAccess,
    Limits, PushApproval, TokenHost, TokenKeeper, Workspace, remote_view,
};
use leyline_sealed::Sealed;

const COM_TOKEN: &str = "synthetic-token-for-com-91d3";
const ORG_TOKEN: &str = "synthetic-token-for-org-77b2";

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

/// The real askpass program, built if this test run has not built it.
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
    let built = Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("../../target")
        .join(profile);
    found(&built).expect("leyline-askpass was built")
}

/// The stand-in `git`: see the module's words.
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
printf '%s\n' "$sub $url" >> "$out/network.log"
printf '%s\n' "$GIT_ALLOW_PROTOCOL" > "$out/protocol"
printf '%s\n' "$GIT_ASKPASS" > "$out/askpass"
printf '%s\n' "$GIT_SSH_COMMAND" > "$out/ssh"
printf '%s\n' "$GIT_TERMINAL_PROMPT" > "$out/prompt"
printf '%s\n' "$HOME" > "$out/home"
authority=${{url#https://}}; authority=${{authority%%/*}}; authority=${{authority#*@}}
mkdir -p "$out/seen"
"$GIT_ASKPASS" "Username for 'https://$authority': " > "$out/seen/user-$authority" 2>/dev/null
"$GIT_ASKPASS" "Password for 'https://$authority': " > "$out/seen/pass-$authority" 2>/dev/null
# A redirect to another host: git would ask again, for that host.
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

/// A keychain that holds one token per host and records who asked.
#[derive(Default)]
struct Keychain {
    tokens: BTreeMap<TokenHost, String>,
    asked: Mutex<Vec<TokenHost>>,
}

impl TokenKeeper for Keychain {
    fn token(&self, host: &TokenHost) -> Option<Sealed> {
        self.asked.lock().expect("lock").push(host.clone());
        self.tokens
            .get(host)
            .map(|t| Sealed::from_string(t.clone()))
    }
}

fn host(name: &str, port: u16) -> TokenHost {
    TokenHost {
        host: name.to_owned(),
        port,
    }
}

struct Fixture {
    root: PathBuf,
    out: PathBuf,
    settings: GitSettings,
    askpass: PathBuf,
    parent: PathBuf,
    keychain: Arc<Keychain>,
    local: GitLocal,
    _temp: tempfile::TempDir,
}

fn fixture(url: &str) -> Fixture {
    let real = system_git();
    let temp = tempfile::tempdir().expect("temp");
    let base = fs::canonicalize(temp.path()).expect("canonical");
    let root = base.join("ws");
    let out = base.join("out");
    let parent = base.join("sockets");
    fs::create_dir_all(&out).expect("out");
    fs::create_dir_all(&parent).expect("parent");
    fs::set_permissions(&parent, fs::Permissions::from_mode(0o700)).expect("mode");
    copy_tree(
        &Path::new(env!("CARGO_MANIFEST_DIR")).join("tests/fixtures/valid-workspace"),
        &root,
    );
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
    let mut local = GitLocal::default();
    local
        .set_author(GitAuthor {
            name: "Ann".into(),
            email: "ann@example.com".into(),
        })
        .expect("author");
    let keychain = Keychain {
        tokens: BTreeMap::from([
            (host("example.com", 443), COM_TOKEN.to_owned()),
            (host("example.org", 443), ORG_TOKEN.to_owned()),
        ]),
        asked: Mutex::new(Vec::new()),
    };
    Fixture {
        root,
        settings: GitSettings {
            git: fake_git(&out, &real),
            ssh: PathBuf::from("/usr/bin/ssh"),
            known_hosts: base.join("state/known_hosts"),
        },
        out,
        askpass: askpass_binary(),
        parent,
        keychain: Arc::new(keychain),
        local,
        _temp: temp,
    }
}

impl Fixture {
    fn workspace(&self) -> GitWorkspace {
        let folder = FolderSource::open(&self.root).expect("folder");
        let workspace = Workspace::read(&folder, &Limits::default());
        GitWorkspace::open(&self.settings, &workspace, &folder).expect("open git")
    }

    fn with_https(&self) -> GitWorkspace {
        self.workspace().with_https(
            HttpsAccess::new(
                self.askpass.clone(),
                self.parent.clone(),
                Arc::clone(&self.keychain) as Arc<dyn TokenKeeper>,
            )
            .expect("access"),
        )
    }

    fn seen(&self, name: &str) -> Option<String> {
        fs::read_to_string(self.out.join("seen").join(name)).ok()
    }

    fn asked(&self) -> Vec<TokenHost> {
        self.keychain.asked.lock().expect("lock").clone()
    }

    fn network_calls(&self) -> usize {
        fs::read_to_string(self.out.join("network.log")).map_or(0, |t| t.lines().count())
    }

    /// Every file of the workspace, its `.git` and the stand-in's own
    /// folder, except the files that the stand-in wrote the answers to.
    fn everything_but_the_answers(&self) -> Vec<(PathBuf, Vec<u8>)> {
        let mut out = Vec::new();
        let mut folders = vec![self.root.clone(), self.out.clone()];
        while let Some(folder) = folders.pop() {
            for entry in fs::read_dir(&folder).expect("read dir").flatten() {
                let path = entry.path();
                if path.ends_with("seen") {
                    continue;
                }
                if entry.file_type().expect("type").is_dir() {
                    folders.push(path);
                } else if let Ok(bytes) = fs::read(&path) {
                    out.push((path, bytes));
                }
            }
        }
        out
    }
}

fn holds(haystack: &[u8], needle: &str) -> bool {
    haystack
        .windows(needle.len())
        .any(|window| window == needle.as_bytes())
}

#[test]
fn the_token_reaches_only_the_host_it_is_kept_for() {
    let f = fixture("https://example.com/team/ws.git");
    let git = f.with_https();
    let error = git
        .fetch(&f.local, &GitCancel::new())
        .expect_err("a login the server refused");

    // The token went to example.com, for the user name from the URL's
    // default, and to nothing else: the prompt for another host, as a
    // redirect makes, got no answer at all.
    assert_eq!(
        f.seen("pass-example.com").as_deref(),
        Some(&format!("{COM_TOKEN}\n")[..])
    );
    assert_eq!(f.seen("user-example.com").as_deref(), Some("git\n"));
    assert_eq!(f.seen("pass-redirect").as_deref(), Some(""));
    // The keychain was asked for that one host, never for the other.
    assert_eq!(f.asked(), [host("example.com", 443)]);
    // Git ran with the one protocol, the askpass program, no terminal
    // prompt and no SSH.
    let read = |name: &str| fs::read_to_string(f.out.join(name)).expect(name);
    assert_eq!(read("protocol"), "https\n");
    assert_eq!(read("askpass").trim(), f.askpass.display().to_string());
    assert_eq!(read("prompt"), "0\n");
    // So libcurl reads no `~/.netrc`, which would replace the token.
    assert_eq!(read("home"), "/dev/null\n");
    assert_eq!(read("ssh"), "false\n");
    // No credential helper can keep it, and no redirect is followed.
    let fetch = git
        .calls()
        .into_iter()
        .find(|c| c.iter().any(|a| a == "fetch"))
        .expect("a fetch");
    assert!(fetch.iter().any(|a| a == "credential.helper="));
    assert!(fetch.iter().any(|a| a == "http.followRedirects=false"));
    // The URL that git was given has no user name or token.
    assert!(fetch.iter().any(|a| a == "https://example.com/team/ws.git"));

    // The failure is git's own words, without the token.
    assert!(matches!(error, GitError::Failed { .. }), "{error:?}");
    assert!(!format!("{error:?}{error}").contains(COM_TOKEN));
    // Nowhere else: no argument of any call, no file of the workspace, its
    // `.git` or the stand-in's folder, and not the other host's token.
    for call in git.calls() {
        for argument in call {
            assert!(!argument.contains(COM_TOKEN) && !argument.contains(ORG_TOKEN));
        }
    }
    for (path, bytes) in f.everything_but_the_answers() {
        assert!(!holds(&bytes, COM_TOKEN), "{}", path.display());
        assert!(!holds(&bytes, ORG_TOKEN), "{}", path.display());
    }
    assert!(
        !format!(
            "{:?}",
            HttpsAccess::new(f.askpass.clone(), f.parent.clone(), f.keychain.clone())
                .expect("access")
        )
        .contains(COM_TOKEN)
    );
}

#[test]
fn another_remote_gets_its_own_token_and_never_the_first() {
    let f = fixture("https://ann@example.org/team/ws.git");
    let git = f.with_https();
    git.fetch(&f.local, &GitCancel::new()).expect_err("refused");
    assert_eq!(
        f.seen("pass-example.org").as_deref(),
        Some(&format!("{ORG_TOKEN}\n")[..])
    );
    // The user name in the URL is the one that is sent.
    assert_eq!(f.seen("user-example.org").as_deref(), Some("ann\n"));
    assert_eq!(f.seen("pass-redirect").as_deref(), Some(""));
    assert_eq!(f.asked(), [host("example.org", 443)]);
    for (path, bytes) in f.everything_but_the_answers() {
        assert!(!holds(&bytes, COM_TOKEN), "{}", path.display());
    }
}

#[test]
fn a_host_or_port_without_a_token_gets_nothing_and_git_never_runs() {
    for url in [
        "https://example.com:8443/team/ws.git",
        "https://git.example.com/team/ws.git",
        "https://example.net/team/ws.git",
    ] {
        let f = fixture(url);
        let git = f.with_https();
        match git.fetch(&f.local, &GitCancel::new()) {
            Err(GitError::NotBound { url: shown }) => {
                assert_eq!(shown, url, "shown without any credentials");
            }
            other => panic!("{url}: {other:?}"),
        }
        assert_eq!(f.network_calls(), 0, "{url}: git never reached for it");
        // Only the host of the URL was asked about: a token for a
        // neighbour (the same name with another port, or a parent domain)
        // is never offered.
        assert_eq!(f.asked().len(), 1, "{url}");
    }
}

#[test]
fn plain_http_and_a_token_in_the_address_are_refused_before_anything_is_asked() {
    for (url, password) in [
        ("http://example.com/team/ws.git", false),
        ("https://ann:synthetic-secret@example.com/team/ws.git", true),
    ] {
        let f = fixture(url);
        let git = f.with_https();
        let error = git.fetch(&f.local, &GitCancel::new()).expect_err("refused");
        if password {
            assert_eq!(error, GitError::PasswordInUrl);
        } else {
            assert!(
                matches!(error, GitError::UnsupportedRemote { .. }),
                "{error:?}"
            );
        }
        assert!(!format!("{error:?}{error}").contains("synthetic-secret"));
        assert_eq!(f.asked().len(), 0, "{url}");
        assert_eq!(f.network_calls(), 0);
    }
}

#[test]
fn without_the_https_setting_the_remote_is_refused_as_before() {
    let f = fixture("https://example.com/team/ws.git");
    let git = f.workspace();
    match git.fetch(&f.local, &GitCancel::new()) {
        Err(GitError::HttpsNotYet { url }) => assert_eq!(url, "https://example.com/team/ws.git"),
        other => panic!("{other:?}"),
    }
    assert_eq!(f.asked().len(), 0);
    assert_eq!(f.network_calls(), 0);
}

#[test]
fn the_push_sheet_names_the_host_and_a_push_sends_the_token_only_there() {
    let f = fixture("https://ann@example.com/team/ws.git");
    // A commit to send.
    fs::write(
        f.root.join("spaces/lab/notes/router01.md"),
        "# Router01\n\nChanged.\n",
    )
    .expect("edit");
    let git = f.with_https();
    git.commit(
        &leyline_core::GitCommitRequest {
            paths: &["spaces/lab/notes/router01.md".to_owned()],
            message: "Change the note",
        },
        &f.local,
    )
    .expect("commit");
    let info = git.push_info(&f.local).expect("push info");
    assert_eq!(info.host, "example.com");
    assert_eq!(info.shown_url, "https://example.com/team/ws.git");
    assert!(info.key_fingerprint.is_none());
    assert_eq!(info.commit_count, 1);
    // Showing the sheet asked for no token.
    assert_eq!(f.asked().len(), 0);
    let approval = PushApproval {
        url: info.url.clone(),
        remote_branch: info.remote_branch.clone(),
        head: info.head.clone(),
        new_remote_confirmed: true,
    };
    git.push(&approval, &f.local, &GitCancel::new())
        .expect_err("refused");
    assert_eq!(
        f.seen("pass-example.com").as_deref(),
        Some(&format!("{COM_TOKEN}\n")[..])
    );
    assert_eq!(f.seen("pass-redirect").as_deref(), Some(""));
    assert_eq!(f.asked(), [host("example.com", 443)]);
}

#[test]
fn the_remote_view_of_an_https_address() {
    let view = remote_view("https://ann@Example.COM:8443/team/ws.git").expect("view");
    assert_eq!(view.host, "example.com");
    assert_eq!(view.port, Some(8443));
    assert_eq!(view.shown, "https://example.com:8443/team/ws.git");
    assert!(matches!(
        remote_view("https://ann:secret@example.com/ws.git"),
        Err(GitError::PasswordInUrl)
    ));
}
