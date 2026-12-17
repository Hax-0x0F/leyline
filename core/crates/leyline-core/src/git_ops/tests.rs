//! Parsing, the allow list, the forbidden arguments of ADR 0025, section 7,
//! and the SSH command. The git program itself runs in
//! `tests/git_two_people.rs`.

use std::ffi::OsString;
use std::path::PathBuf;

use super::parse::{self, RemoteUrl, https_password, ssh_password};
use super::runner::{NEVER_SUBCOMMANDS, refused_argument};
use super::{ChangeKind, GitError, GitSettings, check_path, remote_url, ssh, strip_credentials};

#[test]
fn versions_and_the_security_fix() {
    let apple = parse::version("git version 2.54.0 (Apple Git-157)\n").expect("apple");
    assert_eq!(apple.number, (2, 54, 0));
    assert_eq!(apple.vendor.as_deref(), Some("(Apple Git-157)"));
    assert!(apple.lacks_security_fix);
    for (text, lacks) in [
        ("git version 2.56.1", false),
        ("git version 2.56.0", true),
        ("git version 2.54.1", false),
        ("git version 2.50.1", true),
        ("git version 2.50.2", false),
        ("git version 2.51.3.windows.1", false),
        ("git version 2.49.9", true),
        ("git version 2.57.0-rc1", false),
        ("git version 3.0.0", false),
        ("git version 2.47", true),
    ] {
        assert_eq!(
            parse::version(text).map(|v| v.lacks_security_fix),
            Some(lacks),
            "{text}"
        );
    }
    for bad in [
        "",
        "hello",
        "git version",
        "git version x.y",
        "Git version 2.5.0",
    ] {
        assert!(parse::version(bad).is_none(), "{bad}");
    }
}

#[test]
fn only_allowed_config_keys() {
    for key in [
        "core.repositoryformatversion",
        "core.filemode",
        "core.bare",
        "core.logallrefupdates",
        "core.ignorecase",
        "core.precomposeunicode",
        "extensions.objectformat",
        "remote.origin.url",
        "remote.origin.fetch",
        "remote.Up.Stream.url",
        "branch.main.remote",
        "branch.feature/x.merge",
        "user.name",
        "user.email",
    ] {
        assert!(parse::allowed_key(key), "{key}");
    }
    for key in [
        "include.path",
        "includeif.gitdir:~/x.path",
        "filter.lfs.process",
        "filter.lfs.smudge",
        "diff.x.textconv",
        "diff.external",
        "merge.x.driver",
        "hook.pre-commit.command",
        "credential.helper",
        "credential.https://example.com.helper",
        "url.https://example.com/.insteadof",
        "lfs.url",
        "core.hookspath",
        "core.fsmonitor",
        "core.sshcommand",
        "core.askpass",
        "core.editor",
        "core.pager",
        "core.attributesfile",
        "gpg.program",
        "remote.origin.pushurl",
        "remote.origin.uploadpack",
        "remote.origin.receivepack",
        "remote.origin.vcs",
        "remote.origin.proxy",
        "branch.main.pushremote",
        "branch.main.rebase",
        "remote..url",
        "remote.--update-head-ok.url",
        "remote.--upload-pack=touch x; git-upload-pack.fetch",
        "remote.-x.url",
        "remote.a..b.url",
        "remote.ssh://example.com/x.git.url",
        "branch.-x.remote",
        "branch.x y.merge",
        "user.signingkey",
        "user.useconfigonly",
        "user.x.name",
        "extensions.worktreeconfig",
        "extensions.partialclone",
        "submodule.x.url",
        "protocol.allow",
        "safe.directory",
        "core",
        "",
    ] {
        assert!(!parse::allowed_key(key), "{key}");
    }
}

#[test]
fn plain_names() {
    for name in ["origin", "Up.Stream", "feature/x", "a_b-c", "0"] {
        assert!(parse::plain_name(name), "{name}");
    }
    for name in [
        "",
        "-x",
        "--upload-pack=x",
        ".x",
        "/x",
        "a..b",
        "a b",
        "a:b",
        "a@b",
        "ą",
    ] {
        assert!(!parse::plain_name(name), "{name}");
    }
}

fn entries(list: &[(&str, &str)]) -> Vec<(String, String)> {
    list.iter()
        .map(|(k, v)| ((*k).to_owned(), (*v).to_owned()))
        .collect()
}

/// A key that git reads as one value is given once, and values that reach
/// git are plain.
#[test]
fn config_values_and_repeats() {
    let good = [
        ("core.bare", "false"),
        ("remote.origin.url", "ssh://example.com/x.git"),
        ("remote.origin.fetch", "+refs/heads/*:refs/remotes/origin/*"),
        (
            "remote.origin.fetch",
            "+refs/heads/main:refs/remotes/origin/main",
        ),
        ("branch.main.remote", "origin"),
        ("branch.main.merge", "refs/heads/main"),
        ("branch.local.remote", "."),
    ];
    assert_eq!(parse::config_problem(&entries(&good)), None);
    let repeated = |key: &str| GitError::ConfigRepeated {
        key: key.to_owned(),
        file: ".git/config".to_owned(),
    };
    let value = |key: &str| GitError::ConfigValue {
        key: key.to_owned(),
        file: ".git/config".to_owned(),
    };
    for (list, problem) in [
        (
            &[
                ("remote.origin.url", "ssh://example.com/evil.git"),
                ("remote.origin.url", "ssh://example.com/legit.git"),
            ][..],
            repeated("remote.origin.url"),
        ),
        (
            &[("core.bare", "false"), ("core.bare", "true")],
            repeated("core.bare"),
        ),
        (
            &[("branch.main.remote", "a"), ("branch.main.remote", "b")],
            repeated("branch.main.remote"),
        ),
        (
            &[
                ("branch.main.merge", "refs/heads/a"),
                ("branch.main.merge", "refs/heads/b"),
            ],
            repeated("branch.main.merge"),
        ),
        (
            &[("remote.origin.fetch", "+refs/heads/main:refs/heads/main")],
            value("remote.origin.fetch"),
        ),
        (
            &[("remote.origin.fetch", "+refs/heads/*:refs/remotes/other/*")],
            value("remote.origin.fetch"),
        ),
        (
            &[(
                "remote.origin.fetch",
                "+refs/heads/dev:refs/remotes/origin/main",
            )],
            value("remote.origin.fetch"),
        ),
        (
            &[("remote.origin.fetch", "refs/heads/*:refs/remotes/origin/*")],
            value("remote.origin.fetch"),
        ),
        (
            &[("remote.origin.fetch", "+refs/tags/*:refs/tags/*")],
            value("remote.origin.fetch"),
        ),
        (
            &[("remote.origin.url", "--upload-pack=x")],
            value("remote.origin.url"),
        ),
        (
            &[("branch.main.remote", "--update-head-ok")],
            value("branch.main.remote"),
        ),
        (
            &[("branch.main.merge", "refs/heads/--x")],
            value("branch.main.merge"),
        ),
        (
            &[("branch.main.merge", "refs/tags/v1")],
            value("branch.main.merge"),
        ),
    ] {
        assert_eq!(
            parse::config_problem(&entries(list)),
            Some(problem),
            "{list:?}"
        );
    }
}

fn args(list: &[&str]) -> Vec<OsString> {
    list.iter().map(OsString::from).collect()
}

/// Every argument of section 7 is refused before git starts.
#[test]
fn section_seven_is_refused() {
    for (sub, list) in [
        ("push", &["--force", "origin", "main"][..]),
        ("push", &["-f", "origin"]),
        ("push", &["--force-with-lease", "origin"]),
        ("push", &["--force-with-lease=main:abc", "origin"]),
        ("push", &["--force-if-includes"]),
        ("push", &["origin", "+main:main"]),
        ("push", &["origin", ":main"]),
        ("push", &["--delete", "origin", "main"]),
        ("push", &["-d", "origin", "main"]),
        ("push", &["--mirror", "origin"]),
        ("push", &["--prune", "origin"]),
        ("merge", &["-X", "ours", "origin/main"]),
        ("merge", &["-Xtheirs", "origin/main"]),
        ("merge", &["--strategy-option=ours"]),
        ("merge", &["-s", "ours"]),
        ("merge", &["-sours"]),
        ("merge", &["--strategy=ours"]),
        ("merge", &["--autostash"]),
        ("commit", &["--amend"]),
        ("fetch", &["--prune"]),
        ("fetch", &["--rebase"]),
    ] {
        assert!(
            refused_argument(sub, &args(list)).is_some(),
            "{sub} {list:?}"
        );
    }
    for sub in NEVER_SUBCOMMANDS {
        assert!(refused_argument(sub, &[]).is_some(), "{sub}");
    }
    assert!(refused_argument("pull", &args(&["--rebase"])).is_some());
    assert!(refused_argument("anything", &[]).is_some());
}

/// An option the core does not pass is refused, whatever it is: a name
/// read from the repository never becomes one.
#[test]
fn only_the_cores_options_pass() {
    for (sub, list) in [
        ("fetch", &["--update-head-ok", "origin"][..]),
        (
            "fetch",
            &["--upload-pack=touch x; git-upload-pack", "origin"],
        ),
        ("fetch", &["--quiet", "--refmap=+refs/heads/*:refs/heads/*"]),
        ("push", &["--receive-pack=x", "origin"]),
        ("push", &["--exec=x", "origin"]),
        ("push", &["--porcelain", "--", "-x", "abc:refs/heads/main"]),
        (
            "fetch",
            &["--", "-x", "+refs/heads/main:refs/remotes/o/main"],
        ),
        ("merge", &["--no-ff", "--allow-unrelated-histories", "x"]),
        ("rev-parse", &["--git-path", "x"]),
        ("log", &["--output=/tmp/x"]),
        ("log", &["--max-count=1x"]),
        ("check-attr", &["--source=-x"]),
        ("cat-file", &["--batch"]),
        ("config", &["--global", "--list"]),
    ] {
        assert!(
            refused_argument(sub, &args(list)).is_some(),
            "{sub} {list:?}"
        );
    }
}

/// The repository and refspecs of a fetch and a push follow `--` and are
/// still checked.
#[test]
fn refspecs_after_the_separator() {
    for (sub, list) in [
        (
            "push",
            &["--", "ssh://example.com/x.git", "+abc:refs/heads/main"][..],
        ),
        (
            "push",
            &["--", "ssh://example.com/x.git", ":refs/heads/main"],
        ),
        (
            "fetch",
            &[
                "--",
                "ssh://example.com/x.git",
                "+refs/heads/main:refs/heads/main",
            ],
        ),
        (
            "fetch",
            &["--", "ssh://example.com/x.git", "refs/heads/main"],
        ),
    ] {
        assert!(
            refused_argument(sub, &args(list)).is_some(),
            "{sub} {list:?}"
        );
    }
}

#[test]
fn ordinary_calls_pass() {
    for (sub, list) in [
        (
            "push",
            &[
                "--porcelain",
                "--no-verify",
                "--recurse-submodules=no",
                "--no-follow-tags",
                "origin",
                "0123abcd:refs/heads/main",
            ][..],
        ),
        (
            "merge",
            &["--no-edit", "--no-stat", "--no-ff", "origin/main"],
        ),
        ("merge", &["--abort"]),
        ("merge", &["--ff-only", "--no-stat", "origin/main"]),
        ("commit", &["--no-verify", "--only", "--", "--force", "-f"]),
        ("add", &["--all", "--", "-d", "+x", ":y"]),
        ("diff-tree", &["-r", "-M", "--name-status"]),
        ("fetch", &["--no-tags", "--quiet", "origin"]),
        (
            "fetch",
            &[
                "--no-tags",
                "--no-recurse-submodules",
                "--no-write-fetch-head",
                "--quiet",
                "--refmap=",
                "--",
                "ssh://example.com/x.git",
                "+refs/heads/main:refs/remotes/origin/main",
            ],
        ),
        (
            "push",
            &[
                "--porcelain",
                "--",
                "git@example.com:x.git",
                "0123abcd:refs/heads/main",
            ],
        ),
        ("merge", &["--ff-only", "--", "refs/remotes/origin/main"]),
        ("log", &["--max-count=50", "--follow", "--", "a.md"]),
        (
            "check-attr",
            &["-z", "--source=0123abcd", "merge", "--", "a"],
        ),
    ] {
        assert_eq!(refused_argument(sub, &args(list)), None, "{sub} {list:?}");
    }
}

/// A remote that another tool wrote with a password is named, not called
/// a non-SSH remote; a plain SSH remote and a refused form keep their words.
#[test]
fn a_stored_remote_with_a_password_is_named() {
    assert_eq!(
        remote_url("ssh://ann:Secret1@example.com/x.git").unwrap_err(),
        GitError::PasswordInUrl
    );
    assert!(remote_url("ssh://ann@example.com/x.git").is_ok());
    assert!(matches!(
        remote_url("git@[2001:db8::1]:x"),
        Err(GitError::UnsupportedRemote { .. })
    ));
}

#[test]
fn remote_urls() {
    let cases = [
        (
            "git@example.com:team/infra.git",
            "example.com:team/infra.git",
            "example.com",
            None,
        ),
        (
            "ssh://git@example.com/team/infra.git",
            "ssh://example.com/team/infra.git",
            "example.com",
            None,
        ),
        (
            "ssh://user@example.com:2222/x.git",
            "ssh://example.com:2222/x.git",
            "example.com",
            Some(2222),
        ),
        (
            "git+ssh://[2001:db8::1]:22/x",
            "ssh://[2001:db8::1]:22/x",
            "2001:db8::1",
            Some(22),
        ),
    ];
    for (url, shown, want_host, want_port) in cases {
        let parsed = RemoteUrl::parse(url);
        let RemoteUrl::Ssh { host, port, .. } = &parsed else {
            panic!("{url} is ssh");
        };
        assert_eq!(host, want_host, "{url}");
        assert_eq!(*port, want_port, "{url}");
        assert_eq!(parsed.shown(url), shown, "{url}");
        assert!(!parsed.shown(url).contains("user@"));
        assert!(!parsed.shown(url).contains("git@"));
    }
    // Git would read each of these another way than the host and port
    // Leyline shows, or hand `ssh` a password or a name it decodes.
    for url in [
        "[git.example.com:x@attacker.example.net]:team/ws.git",
        "[example.com:2222]:team/ws.git",
        "git@[2001:db8::1]:x",
        "ssh://ann:Secret1@example.com/x.git",
        "ssh://x%40attacker.example.net@example.com/x.git",
        "ssh://git@example.com%2fx/y.git",
        "ssh://[git@example.com:2222]/x",
        "ssh://[2001:db8::1]x/y",
        "ssh://example.com:x:22/y",
        "a@b@example.com:x",
        "@example.com:x",
        "-x@example.com:y",
        "ann;id@example.com:x",
    ] {
        assert_eq!(RemoteUrl::parse(url), RemoteUrl::Other, "{url}");
    }
    assert!(ssh_password("ssh://ann:Secret1@example.com/x.git"));
    assert!(ssh_password("git+ssh://ann:@example.com/x.git"));
    assert!(!ssh_password("ssh://ann@example.com:22/x.git"));
    assert!(!ssh_password("ssh://[2001:db8::1]:22/x"));
    assert!(!ssh_password("ann:x@example.com:y"));
    assert_eq!(RemoteUrl::parse("/srv/x.git"), RemoteUrl::Local);
    assert_eq!(RemoteUrl::parse("file:///srv/x.git"), RemoteUrl::Local);
    assert_eq!(RemoteUrl::parse("./x"), RemoteUrl::Local);
    assert_eq!(RemoteUrl::parse("ext::sh -c x"), RemoteUrl::Other);
    assert_eq!(RemoteUrl::parse("git://example.com/x"), RemoteUrl::Other);
    assert_eq!(
        RemoteUrl::parse("ssh://-oProxyCommand=x/y"),
        RemoteUrl::Other
    );
    assert_eq!(RemoteUrl::parse("-oProxyCommand=x:y"), RemoteUrl::Other);
    assert_eq!(
        strip_credentials("https://user:token@example.com/x.git"),
        "https://example.com/x.git"
    );
}

#[test]
fn https_urls_are_read_in_the_plain_forms_only() {
    assert_eq!(
        RemoteUrl::parse("https://Example.com/x.git"),
        RemoteUrl::Https {
            user: None,
            host: "example.com".to_owned(),
            port: None,
            path: "/x.git".to_owned(),
        }
    );
    assert_eq!(
        RemoteUrl::parse("https://ann@example.com:8443/team/x.git"),
        RemoteUrl::Https {
            user: Some("ann".to_owned()),
            host: "example.com".to_owned(),
            port: Some(8443),
            path: "/team/x.git".to_owned(),
        }
    );
    assert_eq!(
        RemoteUrl::parse("https://[2001:db8::1]:8443/x.git").shown("ignored"),
        "https://[2001:db8::1]:8443/x.git"
    );
    // A token never goes over plain HTTP, and the URL is read the one way
    // that git reads it.
    for url in [
        "http://example.com/x.git",
        "https://example.com",
        "https://example.com/",
        "https://example.com/x.git?a=1",
        "https://example.com/x.git#top",
        "https://example.com/x y.git",
        "https://example.com\\@evil.example/x.git",
        "https://exa%6dple.com/x.git",
        "https://example.com:0/x.git",
        "https://example.com:99999/x.git",
        "https://-x@example.com/y.git",
        "https://ann:secret@example.com/x.git",
        "https://@example.com/x.git",
        "https:///x.git",
    ] {
        assert_eq!(RemoteUrl::parse(url), RemoteUrl::Other, "{url}");
    }
    assert!(https_password("https://ann:secret@example.com/x.git"));
    assert!(https_password("HTTPS://ann:@example.com/x.git"));
    assert!(!https_password("https://ann@example.com/x.git"));
    assert!(!https_password("https://example.com:8443/x.git"));
    assert!(!https_password("ssh://ann:secret@example.com/x.git"));
}

#[test]
fn status_entries() {
    let bytes = b"# branch.oid 0123\0# branch.head main\0# branch.upstream origin/main\0# branch.ab +2 -3\0\
1 .M N... 100644 100644 100644 aa bb spaces/lab/notes/a b.md\0\
1 D. N... 100644 000000 000000 aa bb leyline.yml\0\
2 R. N... 100644 100644 100644 aa bb R100 new.md\0old.md\0\
u UU N... 100644 100644 100644 100644 aa bb cc spaces/lab/space.yml\0\
? README.md\0";
    let status = parse::status(bytes).expect("status");
    assert_eq!(status.head.as_deref(), Some("0123"));
    assert_eq!((status.ahead, status.behind), (2, 3));
    let got: Vec<(&str, ChangeKind, bool)> = status
        .entries
        .iter()
        .map(|e| (e.path.as_str(), e.kind, e.tracked))
        .collect();
    assert_eq!(
        got,
        vec![
            ("spaces/lab/notes/a b.md", ChangeKind::Modified, true),
            ("leyline.yml", ChangeKind::Deleted, true),
            ("new.md", ChangeKind::Renamed, true),
            ("spaces/lab/space.yml", ChangeKind::Unmerged, true),
            ("README.md", ChangeKind::Added, false),
        ]
    );
    let initial = parse::status(b"# branch.oid (initial)\0# branch.head main\0").expect("initial");
    assert_eq!(initial.head, None);
}

#[test]
fn commits_and_renames() {
    let bytes = b"abc\0Ann\0ann@example.com\x002026-12-08T10:00:00+01:00\0First line\0\ndef\0Bo\0bo@example.com\x002026-12-07T10:00:00+01:00\0Second\0\n";
    let commits = parse::commits(bytes);
    assert_eq!(commits.len(), 2);
    assert_eq!(commits[1].id, "def");
    assert_eq!(commits[1].message, "Second");
    let renames = parse::renames(b"M\0a.md\0R100\0old.md\0new.md\0D\0gone.md\0");
    assert_eq!(renames, vec![("old.md".to_owned(), "new.md".to_owned())]);
}

#[test]
fn fingerprints_match_ssh_keygen() {
    // A synthetic key blob: the ed25519 type and 32 made-up bytes.
    let blob = "AAAAC3NzaC1lZDI1NTE5AAAAIHBm9gzgThkmHzSKF9aBG2fBZ4xEKkkF0r0SRt1oZpmd";
    let decoded = ssh::base64_decode(blob).expect("base64");
    assert_eq!(ssh::base64_encode(&decoded), blob);
    let fp = ssh::fingerprint(&decoded);
    assert!(fp.starts_with("SHA256:"));
    assert_eq!(fp.len(), "SHA256:".len() + 43);
    assert!(ssh::base64_decode("not base64!").is_none());
}

#[test]
fn only_a_public_key_file_is_read() {
    let dir = tempfile::tempdir().expect("temp dir");
    let public = dir.path().join("id.pub");
    std::fs::write(
        &public,
        "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIHBm9gzgThkmHzSKF9aBG2fBZ4xEKkkF0r0SRt1oZpmd x@example.com\n",
    )
    .expect("write");
    assert!(ssh::public_key_fingerprint(&public).is_ok());
    // A file without `.pub` is never opened, whatever it holds.
    let other = dir.path().join("id");
    std::fs::write(&other, "ssh-ed25519 AAAA\n").expect("write");
    assert!(ssh::public_key_fingerprint(&other).is_err());
    let wrong = dir.path().join("wrong.pub");
    std::fs::write(&wrong, "not a key\n").expect("write");
    assert!(ssh::public_key_fingerprint(&wrong).is_err());
    assert!(ssh::public_key_fingerprint(std::path::Path::new("relative.pub")).is_err());
}

#[test]
fn ssh_command_quotes_paths() {
    let settings = GitSettings {
        git: PathBuf::from("/usr/bin/git"),
        ssh: PathBuf::from("/usr/bin/ssh"),
        known_hosts: PathBuf::from("/synthetic/Application Support/Leyline/known 100%"),
    };
    let key = PathBuf::from("/synthetic/keys/it's.pub");
    let command = ssh::command(&settings, &key).expect("command");
    assert!(command.starts_with("'/usr/bin/ssh' "));
    assert!(command.contains("'IdentitiesOnly=yes'"));
    assert!(command.contains("'BatchMode=yes'"));
    assert!(command.contains("'StrictHostKeyChecking=yes'"));
    assert!(command.contains("'ControlMaster=no'"));
    assert!(command.contains("'ControlPath=none'"));
    assert!(command.contains("'IdentityFile \"/synthetic/keys/it'\\''s.pub\"'"));
    assert!(command.contains("known 100%%"));
    let bad = GitSettings {
        known_hosts: PathBuf::from("/tmp/\"x"),
        ..settings.clone()
    };
    assert!(ssh::command(&bad, &key).is_err());
    let relative = GitSettings {
        ssh: PathBuf::from("ssh"),
        ..settings
    };
    assert!(ssh::command(&relative, &key).is_err());
}

#[test]
fn paths_given_to_git() {
    for good in ["leyline.yml", "spaces/lab/notes/a b.md", "-f", "+x"] {
        assert!(check_path(good).is_ok(), "{good}");
    }
    for bad in [
        "",
        "/etc/passwd",
        "../x",
        "a/../b",
        "a//b",
        ".git/config",
        "x/.GIT/y",
        "./a",
    ] {
        assert!(check_path(bad).is_err(), "{bad}");
    }
}

#[test]
fn leyline_files_by_path() {
    for path in [
        "leyline.yml",
        "spaces/lab/space.yml",
        "spaces/lab/resources/router.yml",
        "spaces/lab/notes/a/b.md",
        "procedures/restart.md",
    ] {
        assert!(crate::layout::is_workspace_file(path), "{path}");
    }
    for path in [
        "README.md",
        ".gitignore",
        "spaces/lab/notes/x.txt",
        "spaces/lab/other/x.yml",
    ] {
        assert!(!crate::layout::is_workspace_file(path), "{path}");
    }
}

/// Only a key for a host that Leyline did not know is kept; a changed key
/// is never replaced, also when the question is out of date.
#[test]
fn a_changed_host_key_is_never_confirmed() {
    const OLD: &str = "example.com ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIHBm9gzgThkmHzSKF9aBG2fBZ4xEKkkF0r0SRt1oZpmd";
    const NEW: &str =
        "example.com ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIGQ2NjYzMjE4YjJkNjVmZTQ5ZDk0NjQ5N2E0ZGM1";
    let temp = tempfile::tempdir().expect("temp dir");
    let known = temp.path().join("known_hosts");
    let settings = GitSettings {
        git: PathBuf::from("/usr/bin/git"),
        ssh: PathBuf::from("/usr/bin/ssh"),
        known_hosts: known.clone(),
    };
    let question = |line: &str, previous: &[&str]| super::HostKeyQuestion {
        host: "example.com".to_owned(),
        port: 22,
        key_type: "ssh-ed25519".to_owned(),
        fingerprint: "SHA256:new".to_owned(),
        previous: previous.iter().map(|p| (*p).to_owned()).collect(),
        line: line.to_owned(),
    };
    let changed = Err(GitError::HostKeyChanged {
        host: "example.com".to_owned(),
    });

    // Unknown: kept.
    ssh::confirm(&settings, &question(OLD, &[])).expect("unknown key");
    assert_eq!(std::fs::read_to_string(&known).expect("read").trim(), OLD);
    // Changed, as asked.
    assert_eq!(
        ssh::confirm(&settings, &question(NEW, &["SHA256:old"])),
        changed
    );
    // Asked as unknown, but another key was kept since.
    assert_eq!(ssh::confirm(&settings, &question(NEW, &[])), changed);
    assert_eq!(std::fs::read_to_string(&known).expect("read").trim(), OLD);
    // The same key again changes nothing.
    ssh::confirm(&settings, &question(OLD, &[])).expect("same key");
    assert_eq!(std::fs::read_to_string(&known).expect("read").trim(), OLD);
}

/// A merge that fails the check gives each problem's text id and
/// arguments, so a shell shows it in the interface language.
#[test]
fn merge_problems_carry_the_check_texts() {
    use crate::diagnostic::{Code, Diagnostic};
    use crate::message::{phrase, text};

    let problem = Diagnostic::new(
        Code::MissingReference,
        text::missing_reference("parent", "11111111-1111-4111-8111-111111111111"),
        text::missing_reference_fix(phrase::resource()),
    )
    .in_file("spaces/lab/resources/router01.yml");
    let merged = super::MergeProblem::from_diagnostic(&problem);
    assert_eq!(merged.path, "spaces/lab/resources/router01.yml");
    assert_eq!(merged.code, Code::MissingReference.to_string());
    assert_eq!(merged.message, problem.message);
    assert_eq!(merged.text.id(), "missing_reference");
    assert_eq!(merged.fix.id(), "missing_reference_fix");
    assert_eq!(merged.text, problem.text);
    assert_eq!(merged.fix, problem.fix);
}
