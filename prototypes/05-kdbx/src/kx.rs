//! Runs keepassxc-cli with its own HOME and config. Without this, the CLI
//! reads (and may migrate) the user's KeePassXC config at every start.
use std::ffi::OsString;
use std::io::Write;
use std::path::{Path, PathBuf};
use std::process::{Child, Command, Stdio};

pub struct Kx {
    bin: OsString,
    home: PathBuf,
}

pub struct Out {
    pub ok: bool,
    pub out: String,
    pub err: String,
}

impl Kx {
    pub fn new(work: &Path) -> Kx {
        let home = work.join("home");
        std::fs::create_dir_all(&home).unwrap();
        let bin = std::env::var_os("KEEPASSXC_CLI").expect("run through run.sh");
        Kx { bin, home }
    }

    /// Secrets go in through `stdin` only, never through `args`.
    pub fn spawn(&self, args: &[&str]) -> Child {
        Command::new(&self.bin)
            .args(args)
            .env_clear()
            .env("PATH", "/usr/bin:/bin")
            .env("LC_ALL", "en_US.UTF-8")
            .env("HOME", &self.home)
            .env("KPXC_CONFIG", self.home.join("config.ini"))
            .env("KPXC_CONFIG_LOCAL", self.home.join("local.ini"))
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .stderr(Stdio::piped())
            .spawn()
            .unwrap()
    }

    pub fn run(&self, args: &[&str], stdin: &str) -> Out {
        let mut child = self.spawn(args);
        // The CLI may exit before it reads stdin, so a broken pipe is fine.
        let _ = child.stdin.take().unwrap().write_all(stdin.as_bytes());
        let o = child.wait_with_output().unwrap();
        Out {
            ok: o.status.success(),
            // Replacing invalid bytes could make two different values equal.
            out: String::from_utf8(o.stdout).expect("the output must be UTF-8"),
            err: String::from_utf8_lossy(&o.stderr).into(),
        }
    }

    /// Like `run`, but stops the harness on failure. For test setup.
    pub fn must(&self, args: &[&str], stdin: &str) -> String {
        let o = self.run(args, stdin);
        assert!(o.ok, "keepassxc-cli {args:?} failed: {}", o.err);
        o.out
    }
}
