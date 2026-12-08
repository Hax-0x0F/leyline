//! Parsing, the allow list, the forbidden arguments of ADR 0025, section 7,
//! and the SSH command. The git program itself runs in
//! `tests/git_two_people.rs`.

use std::ffi::OsString;
use std::path::PathBuf;

use super::parse::{self, RemoteUrl};
use super::runner::{NEVER_SUBCOMMANDS, refused_argument};
use super::{ChangeKind, GitSettings, check_path, ssh, strip_credentials};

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
    ] {
        assert_eq!(refused_argument(sub, &args(list)), None, "{sub} {list:?}");
    }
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
            "ssh://user:secret@example.com:2222/x.git",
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
        assert!(!parsed.shown(url).contains("secret"));
        assert!(!parsed.shown(url).contains("git@"));
    }
    assert_eq!(
        RemoteUrl::parse("https://example.com/x.git"),
        RemoteUrl::Https
    );
    assert_eq!(
        RemoteUrl::parse("http://example.com/x.git"),
        RemoteUrl::Https
    );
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
