//! Vaultwarden through the `bw` command, in the helper only (ADR 0004).
//!
//! The rules decided after prototype 5:
//!
//! - **Its own `HOME`, `TMPDIR` and `BITWARDENCLI_APPDATA_DIR`** (mode 0700), and an environment built from nothing, so the person's own `BW_SESSION` and settings never reach this `bw`.
//! - **The master password goes through a pipe**, `--passwordfile /dev/fd/N`, never an argument or `--passwordenv`.
//! - **The session key goes only in `BW_SESSION`**, never `--session`.
//! - **`--nointeraction` first, and stdin closed**, so a locked vault or a bad key fails instead of waiting.
//! - **Items by id**, and the returned item's id is checked.
//! - **Never `bw serve`**: [`BwCommand`] has no such command.
//! - **`list items` never gets the query**: the helper filters metadata itself (S5).
//! - **The CA file** of a self-signed server is passed only to `bw`, through `NODE_EXTRA_CA_CERTS` (O3).

pub mod parse;

use std::ffi::OsString;
use std::fs;
use std::io::{self, Read, Write};
use std::os::fd::AsRawFd;
use std::os::unix::fs::{DirBuilderExt, PermissionsExt};
use std::path::{Path, PathBuf};
use std::process::{Child, Command, Stdio};
use std::thread;
use std::time::{Duration, Instant};

use leyline_sealed::{Delivery, Outcome, Permit, PermitIssuer, Sealed, TargetId, TargetSink};
use zeroize::Zeroizing;

use crate::error::VaultError;
use crate::session::SessionKey;
pub use parse::{BwStatus, ItemSummary, PASSWORD_FIELD};

/// The largest output read from `bw`. `list items` holds every item, values
/// included, so the buffer is cleared after parsing (S4).
pub const MAX_OUTPUT: usize = 16 * 1024 * 1024;

/// How long one `bw` command may take, by default.
pub const DEFAULT_TIMEOUT: Duration = Duration::from_mins(2);

/// The locale `bw` runs with. Prototype 5 passed with `C` on macOS 27.2.1.
pub const LANG: &str = "C";

/// One `bw` command. The set is closed: there is no `serve`, no
/// `--session`, and no way to give `list items` a search.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum BwCommand {
    /// `config server <url>`.
    ConfigServer(String),
    /// `login <email> --raw`, with the master password through a pipe.
    Login(String),
    /// `unlock --raw`, with the master password through a pipe.
    Unlock,
    /// `lock`.
    Lock,
    /// `sync`.
    Sync,
    /// `status`.
    Status,
    /// `list items`.
    ListItems,
    /// `get item <id>`.
    GetItem(String),
    /// `--version`.
    Version,
}

impl BwCommand {
    fn args(&self) -> Vec<String> {
        let s = |items: &[&str]| items.iter().map(|&i| i.to_owned()).collect::<Vec<_>>();
        match self {
            BwCommand::ConfigServer(url) => s(&["config", "server", url]),
            BwCommand::Login(email) => s(&["login", email, "--raw"]),
            BwCommand::Unlock => s(&["unlock", "--raw"]),
            BwCommand::Lock => s(&["lock"]),
            BwCommand::Sync => s(&["sync"]),
            BwCommand::Status => s(&["status"]),
            BwCommand::ListItems => s(&["list", "items"]),
            BwCommand::GetItem(id) => s(&["get", "item", id]),
            BwCommand::Version => s(&["--version"]),
        }
    }

    fn takes_password(&self) -> bool {
        matches!(self, BwCommand::Login(_) | BwCommand::Unlock)
    }
}

/// Where and how `bw` runs.
#[derive(Clone, Debug)]
pub struct BwConfig {
    /// The `bw` program, from the app's settings (O4).
    pub program: PathBuf,
    /// A folder only for this vault; `bw`'s home, temporary files and data
    /// go inside it.
    pub root: PathBuf,
    /// A CA file for a self-signed server, chosen for this vault (O3).
    pub ca_file: Option<PathBuf>,
    /// The time limit of one command.
    pub timeout: Duration,
    /// The target that unlocking deliveries name.
    pub unlock_target: TargetId,
    /// The target of the session key, the helper's own.
    pub session_target: TargetId,
}

/// The arguments and environment of one start of `bw`, built without
/// running it, so tests can check them.
#[derive(Debug)]
pub struct BwInvocation {
    /// The arguments, `--nointeraction` first.
    pub args: Vec<OsString>,
    /// The whole environment.
    pub env: Vec<(OsString, OsString)>,
}

impl BwInvocation {
    /// The invocation of `command`, with the password file's fd if the
    /// command takes a password, and the session key if there is one.
    #[must_use]
    pub fn new(
        config: &BwConfig,
        command: &BwCommand,
        password_fd: Option<i32>,
        session: Option<&SessionKey>,
    ) -> BwInvocation {
        let mut args: Vec<OsString> = vec!["--nointeraction".into()];
        args.extend(command.args().into_iter().map(OsString::from));
        if let Some(fd) = password_fd {
            args.push("--passwordfile".into());
            args.push(format!("/dev/fd/{fd}").into());
        }
        // `bw` is a Node.js program: its own folder is first in PATH, so
        // the `node` installed beside it is found.
        let mut path = OsString::new();
        if let Some(dir) = config.program.parent() {
            path.push(dir);
            path.push(":");
        }
        path.push("/usr/bin:/bin");
        let mut env = vec![
            ("PATH".into(), path),
            ("HOME".into(), config.root.join("home").into()),
            ("TMPDIR".into(), config.root.join("tmp").into()),
            (
                "BITWARDENCLI_APPDATA_DIR".into(),
                config.root.join("data").into(),
            ),
            ("LANG".into(), LANG.into()),
        ];
        if let Some(ca) = &config.ca_file {
            env.push(("NODE_EXTRA_CA_CERTS".into(), ca.into()));
        }
        if let Some(value) = session.and_then(SessionKey::env_value) {
            env.push(("BW_SESSION".into(), value));
        }
        BwInvocation { args, env }
    }
}

/// A sink that writes the master password into the pipe `bw` reads.
struct PasswordPipe {
    target: TargetId,
    writer: io::PipeWriter,
}

impl TargetSink for PasswordPipe {
    fn target(&self) -> TargetId {
        self.target
    }

    fn accept(&mut self, value: &[u8]) -> io::Result<()> {
        self.writer.write_all(value)
    }
}

/// One Vaultwarden account, through its own `bw`.
#[derive(Debug)]
pub struct BwVault {
    config: BwConfig,
    issuer: PermitIssuer,
    session: SessionKey,
}

impl BwVault {
    /// A vault for `config`. Makes its folders, each with mode 0700.
    ///
    /// # Errors
    ///
    /// [`VaultError::Io`] if a folder cannot be made or has other modes.
    pub fn new(config: BwConfig) -> Result<BwVault, VaultError> {
        check_program(&config.program)?;
        for part in ["", "home", "tmp", "data"] {
            let dir = config.root.join(part);
            fs::DirBuilder::new()
                .recursive(true)
                .mode(0o700)
                .create(&dir)
                .map_err(|e| VaultError::Io(e.kind()))?;
            fs::set_permissions(&dir, fs::Permissions::from_mode(0o700))
                .map_err(|e| VaultError::Io(e.kind()))?;
        }
        let session = SessionKey::new(config.session_target);
        Ok(BwVault {
            config,
            issuer: PermitIssuer::new(),
            session,
        })
    }

    /// Whether a session key is held.
    #[must_use]
    pub fn unlocked(&self) -> bool {
        self.session.is_set()
    }

    /// Sets the server, once, before logging in.
    ///
    /// # Errors
    ///
    /// See [`VaultError`].
    pub fn config_server(&mut self, url: &str) -> Result<(), VaultError> {
        self.run(&BwCommand::ConfigServer(url.to_owned()), None)
            .map(drop)
    }

    /// Logs in as `email`, with the master password from `password`, a
    /// delivery for this vault's unlock target, and keeps the session key.
    ///
    /// # Errors
    ///
    /// See [`VaultError`].
    pub fn login(&mut self, email: &str, password: Delivery) -> Result<(), VaultError> {
        self.unlock_with(&BwCommand::Login(email.to_owned()), password)
    }

    /// Unlocks with the master password from `password`, a delivery for
    /// this vault's unlock target, and keeps the session key.
    ///
    /// # Errors
    ///
    /// See [`VaultError`].
    pub fn unlock(&mut self, password: Delivery) -> Result<(), VaultError> {
        self.unlock_with(&BwCommand::Unlock, password)
    }

    fn unlock_with(&mut self, command: &BwCommand, password: Delivery) -> Result<(), VaultError> {
        let output = self.run(command, Some(password))?;
        let key = output
            .split(|&b| b == b'\n')
            .rfind(|l| !l.is_empty())
            .ok_or(VaultError::BadOutput)?;
        let delivery = Delivery::seal(
            self.issuer.issue(self.config.session_target),
            Sealed::from_vec(key.to_vec()),
        );
        let receipt = delivery.deliver(&mut self.session);
        let outcome = receipt.outcome();
        let _ = self.issuer.settle(receipt);
        if outcome == Outcome::Delivered {
            Ok(())
        } else {
            Err(VaultError::BadOutput)
        }
    }

    /// Locks `bw` and forgets the session key, also if `bw lock` fails.
    pub fn lock(&mut self) {
        let _ = self.run(&BwCommand::Lock, None);
        self.session.clear();
    }

    /// Syncs with the server, after unlocking and when asked; never in a
    /// loop.
    ///
    /// # Errors
    ///
    /// See [`VaultError`].
    pub fn sync(&mut self) -> Result<(), VaultError> {
        self.need_session()?;
        self.run(&BwCommand::Sync, None).map(drop)
    }

    /// The version `bw --version` prints, for the settings (decided on
    /// 2026-12-02). At most 64 printable characters.
    ///
    /// # Errors
    ///
    /// See [`VaultError`].
    pub fn version(&mut self) -> Result<String, VaultError> {
        let output = self.run(&BwCommand::Version, None)?;
        let text = String::from_utf8_lossy(&output);
        let line = text.trim();
        if line.is_empty() || line.len() > 64 || !line.chars().all(|c| c.is_ascii_graphic()) {
            return Err(VaultError::BadOutput);
        }
        Ok(line.to_owned())
    }

    /// What `bw status` says.
    ///
    /// # Errors
    ///
    /// See [`VaultError`].
    pub fn status(&mut self) -> Result<BwStatus, VaultError> {
        let output = self.run(&BwCommand::Status, None)?;
        parse::status(&output)
    }

    fn need_session(&self) -> Result<(), VaultError> {
        if self.session.is_set() {
            Ok(())
        } else {
            Err(VaultError::Locked)
        }
    }

    /// Every item, metadata only. A duplicate id is kept, so callers see it.
    ///
    /// # Errors
    ///
    /// See [`VaultError`].
    pub fn items(&mut self) -> Result<Vec<ItemSummary>, VaultError> {
        self.need_session()?;
        let output = self.run(&BwCommand::ListItems, None)?;
        parse::list(&output)
    }

    /// The item `id`: [`VaultError::Ambiguous`] if `list items` has it more
    /// than once, else its summary; an item in the trash comes from `get
    /// item`, which still finds it.
    ///
    /// # Errors
    ///
    /// [`VaultError::EntryMissing`], [`VaultError::Ambiguous`], and others.
    pub fn item(&mut self, id: &str) -> Result<ItemSummary, VaultError> {
        let mut matching = self.items()?.into_iter().filter(|i| i.id == id);
        let first = matching.next();
        if matching.next().is_some() {
            return Err(VaultError::Ambiguous);
        }
        if let Some(item) = first {
            return Ok(item);
        }
        let output = self
            .run(&BwCommand::GetItem(id.to_owned()), None)
            .map_err(|e| match e {
                VaultError::ProgramFailed => VaultError::EntryMissing,
                other => other,
            })?;
        parse::item(&output, id)
    }

    /// Items whose name, user name or URIs contain `query`, case ignored,
    /// at most `limit`. The query never becomes an argument (S5).
    ///
    /// # Errors
    ///
    /// See [`VaultError`].
    pub fn search(&mut self, query: &str, limit: usize) -> Result<Vec<ItemSummary>, VaultError> {
        let query = query.to_lowercase();
        let has = |text: &str| text.to_lowercase().contains(&query);
        let mut found: Vec<ItemSummary> = self
            .items()?
            .into_iter()
            .filter(|i| {
                has(&i.name) || i.user.as_deref().is_some_and(has) || i.uris.iter().any(|u| has(u))
            })
            .collect();
        found.truncate(limit);
        Ok(found)
    }

    /// Reads `field` of the item `id` and seals it under `permit`, after
    /// the duplicate check of [`BwVault::item`].
    ///
    /// # Errors
    ///
    /// See [`VaultError`]; the permit is used up either way.
    pub fn read(&mut self, permit: Permit, id: &str, field: &str) -> Result<Delivery, VaultError> {
        self.item(id)?;
        let output = self.run(&BwCommand::GetItem(id.to_owned()), None)?;
        let value = parse::value(&output, id, field)?;
        Ok(Delivery::seal(permit, value))
    }

    /// Runs one command and returns its standard output, in memory that is
    /// cleared on drop.
    fn run(
        &mut self,
        command: &BwCommand,
        password: Option<Delivery>,
    ) -> Result<Zeroizing<Vec<u8>>, VaultError> {
        // The read end stays open in this process until `bw` has started.
        let mut reader = None;
        if let Some(delivery) = password {
            if !command.takes_password() {
                let _ = self.issuer.settle(delivery.cancel());
                return Err(VaultError::BadOutput);
            }
            let (r, w) = io::pipe().map_err(|e| VaultError::Io(e.kind()))?;
            let mut sink = PasswordPipe {
                target: self.config.unlock_target,
                writer: w,
            };
            let outcome = delivery.deliver(&mut sink).outcome();
            drop(sink);
            if outcome != Outcome::Delivered {
                return Err(VaultError::WrongTarget);
            }
            // The child must inherit the read end: clear close-on-exec.
            rustix::io::fcntl_setfd(&r, rustix::io::FdFlags::empty())
                .map_err(|e| VaultError::Io(io::Error::from(e).kind()))?;
            reader = Some(r);
        }
        let invocation = BwInvocation::new(
            &self.config,
            command,
            reader.as_ref().map(AsRawFd::as_raw_fd),
            Some(&self.session),
        );
        let mut child = Command::new(&self.config.program)
            .args(&invocation.args)
            .env_clear()
            .envs(invocation.env.iter().map(|(k, v)| (k, v)))
            .current_dir(self.config.root.join("home"))
            .stdin(Stdio::null())
            .stdout(Stdio::piped())
            .stderr(Stdio::piped())
            .spawn()
            .map_err(|e| VaultError::Io(e.kind()))?;
        drop(reader);
        drop(invocation);
        collect(&mut child, self.config.timeout)
    }
}

/// Reads stdout up to [`MAX_OUTPUT`] and throws stderr away, under a time
/// limit. `bw`'s messages are never kept: they could quote a value.
fn collect(child: &mut Child, timeout: Duration) -> Result<Zeroizing<Vec<u8>>, VaultError> {
    let stdout = child.stdout.take();
    let stderr = child.stderr.take();
    let mut out = Some(thread::spawn(
        move || -> Result<Zeroizing<Vec<u8>>, VaultError> {
            let mut buffer = Zeroizing::new(Vec::new());
            if let Some(stdout) = stdout {
                stdout
                    .take(MAX_OUTPUT as u64 + 1)
                    .read_to_end(&mut buffer)
                    .map_err(|e| VaultError::Io(e.kind()))?;
            }
            if buffer.len() > MAX_OUTPUT {
                return Err(VaultError::OutputTooLarge);
            }
            Ok(buffer)
        },
    ));
    let err = thread::spawn(move || {
        if let Some(mut stderr) = stderr {
            let _ = io::copy(&mut stderr, &mut io::sink());
        }
    });
    let deadline = Instant::now() + timeout;
    let mut early = None;
    let status = loop {
        if let Some(handle) = out.take_if(|h| h.is_finished()) {
            // Over the output limit: stop the program at once.
            let result = handle.join().map_err(|_| VaultError::BadOutput)?;
            if let Err(e) = result {
                let _ = child.kill();
                let _ = child.wait();
                return Err(e);
            }
            early = Some(result);
            continue;
        }
        match child.try_wait() {
            Ok(Some(status)) => break Some(status),
            Ok(None) if Instant::now() < deadline => thread::sleep(Duration::from_millis(10)),
            Ok(None) | Err(_) => break None,
        }
    };
    let Some(status) = status else {
        // The reader threads end when the pipes close; they are not
        // waited for, in case a grandchild keeps a pipe open.
        let _ = child.kill();
        let _ = child.wait();
        return Err(VaultError::Timeout);
    };
    let _ = err.join();
    let output = match early {
        Some(result) => result?,
        None => match out.take() {
            Some(handle) => handle.join().map_err(|_| VaultError::BadOutput)??,
            None => return Err(VaultError::BadOutput),
        },
    };
    if !status.success() {
        return Err(VaultError::ProgramFailed);
    }
    Ok(output)
}

/// Checks the `bw` program before it is started (decided on 2026-12-02):
/// other users must not be able to change it, or the program it runs
/// with. Both the path as given and the file it links to are checked, from
/// `/` down:
///
/// - every folder and the file are owned by this user or root;
/// - none can be written by its group or others, except a folder owned by
///   root with the sticky bit, such as `/tmp`;
/// - none has an access control list that lets anyone write it (macOS; on
///   Linux the group bits show the mask of a POSIX ACL, so the mode check
///   covers it);
/// - below a folder that its group and others cannot enter (no `x`, and
///   no ACL that lets anyone in), such as a home folder of mode 0700,
///   nothing is reachable by other users, so the write bits there are not
///   checked;
/// - the file is an executable regular file;
/// - if it is a script, its interpreter passes the same checks: the
///   program on its `#!` line, and for `/usr/bin/env name`, the `name` that
///   `env` finds in `bw`'s own `PATH` (its folder, then `/usr/bin:/bin`).
///
/// Leyline keeps no hash, so updates need no action (O4). The JavaScript
/// files `bw` loads are not checked.
///
/// # Errors
///
/// [`VaultError::ProgramUnsafe`], or [`VaultError::Io`] if it cannot be
/// read.
pub fn check_program(path: &Path) -> Result<(), VaultError> {
    check_program_at(path, 0)
}

/// How many interpreters deep the check goes.
const MAX_INTERPRETERS: usize = 3;

fn check_program_at(path: &Path, depth: usize) -> Result<(), VaultError> {
    if depth > MAX_INTERPRETERS {
        return Err(VaultError::ProgramUnsafe);
    }
    let real = check_file_and_folders(path)?;
    if let Some(interpreter) = interpreter(path, &real)? {
        check_program_at(&interpreter, depth + 1)?;
    }
    Ok(())
}

/// Checks who owns and can change one program and its folders, and returns
/// the file it links to.
fn check_file_and_folders(path: &Path) -> Result<PathBuf, VaultError> {
    use std::os::unix::fs::MetadataExt;
    if !path.is_absolute() {
        return Err(VaultError::ProgramUnsafe);
    }
    let me = rustix::process::getuid().as_raw();
    let real = fs::canonicalize(path).map_err(|e| VaultError::Io(e.kind()))?;
    let file = fs::metadata(&real).map_err(|e| VaultError::Io(e.kind()))?;
    if !file.is_file() || file.permissions().mode() & 0o111 == 0 {
        return Err(VaultError::ProgramUnsafe);
    }
    for start in [path, real.as_path()] {
        let mut chain: Vec<&Path> = start.ancestors().collect();
        chain.reverse();
        for (i, step) in chain.iter().enumerate() {
            // `symlink_metadata` for the path as given, so a link itself is
            // checked where it sits; its target is the second chain.
            let meta = if i + 1 == chain.len() {
                fs::symlink_metadata(step)
            } else {
                fs::metadata(step)
            }
            .map_err(|e| VaultError::Io(e.kind()))?;
            let mode = meta.permissions().mode();
            if meta.uid() != me && meta.uid() != 0 {
                return Err(VaultError::ProgramUnsafe);
            }
            let sticky_root = meta.is_dir() && mode & 0o1000 != 0 && meta.uid() == 0;
            let link = meta.file_type().is_symlink();
            if !link && mode & 0o022 != 0 && !sticky_root {
                return Err(VaultError::ProgramUnsafe);
            }
            let acl = if link { Acl::default() } else { acl(step)? };
            if acl.lets_others_write && !sticky_root {
                return Err(VaultError::ProgramUnsafe);
            }
            if meta.is_dir() && mode & 0o011 == 0 && !acl.lets_others_in {
                // Nobody else can enter: what is below is this user's.
                break;
            }
        }
    }
    Ok(real)
}

/// What an access control list allows others.
#[derive(Clone, Copy, Debug, Default)]
struct Acl {
    /// An `allow` entry with any permission that changes the file or
    /// folder.
    lets_others_write: bool,
    /// Any `allow` entry.
    lets_others_in: bool,
}

/// The permissions of a macOS ACL entry that change a file or folder.
#[cfg(target_os = "macos")]
const ACL_WRITES: &[&str] = &[
    "write",
    "append",
    "add_file",
    "add_subdirectory",
    "delete",
    "delete_child",
    "writeattr",
    "writeextattr",
    "writesecurity",
    "chown",
];

/// The ACL of `path`, from `/bin/ls -lde`: macOS keeps ACLs where `stat`
/// does not show them, and a library call would need unsafe code. Each
/// entry is a line `N: principal [inherited] allow|deny perm,perm`. An
/// output that cannot be read is treated as unsafe.
#[cfg(target_os = "macos")]
fn acl(path: &Path) -> Result<Acl, VaultError> {
    let output = Command::new("/bin/ls")
        .env_clear()
        .env("LANG", "C")
        .arg("-lde")
        .arg("--")
        .arg(path)
        .stdin(Stdio::null())
        .stderr(Stdio::null())
        .output()
        .map_err(|e| VaultError::Io(e.kind()))?;
    if !output.status.success() {
        return Err(VaultError::ProgramUnsafe);
    }
    let text = String::from_utf8(output.stdout).map_err(|_| VaultError::ProgramUnsafe)?;
    parse_acl(&text)
}

#[cfg(target_os = "macos")]
fn parse_acl(text: &str) -> Result<Acl, VaultError> {
    let mut acl = Acl::default();
    for line in text.lines().skip(1) {
        let line = line.trim();
        if line.is_empty() {
            continue;
        }
        let (number, entry) = line.split_once(": ").ok_or(VaultError::ProgramUnsafe)?;
        if number.is_empty() || !number.bytes().all(|b| b.is_ascii_digit()) {
            return Err(VaultError::ProgramUnsafe);
        }
        let words: Vec<&str> = entry.split_whitespace().collect();
        let (kind, perms) = match words.as_slice() {
            [_, kind, perms] | [_, "inherited", kind, perms] => (*kind, *perms),
            _ => return Err(VaultError::ProgramUnsafe),
        };
        match kind {
            "deny" => {}
            "allow" => {
                acl.lets_others_in = true;
                if perms.split(',').any(|p| ACL_WRITES.contains(&p)) {
                    acl.lets_others_write = true;
                }
            }
            _ => return Err(VaultError::ProgramUnsafe),
        }
    }
    Ok(acl)
}

/// On Linux the group bits of a file with a POSIX ACL show its mask, so a
/// named entry can never allow more than the mode check sees.
#[cfg(not(target_os = "macos"))]
#[allow(clippy::unnecessary_wraps)]
fn acl(_: &Path) -> Result<Acl, VaultError> {
    Ok(Acl::default())
}

/// The interpreter a script runs with: the program on its `#!` line, or
/// for `env`, the program `env` finds in `bw`'s `PATH`. `None` for a
/// program that is not a script.
fn interpreter(given: &Path, real: &Path) -> Result<Option<PathBuf>, VaultError> {
    let mut head = [0u8; 256];
    let mut file = fs::File::open(real).map_err(|e| VaultError::Io(e.kind()))?;
    let n = file.read(&mut head).map_err(|e| VaultError::Io(e.kind()))?;
    let head = &head[..n];
    let Some(line) = head.strip_prefix(b"#!") else {
        return Ok(None);
    };
    let line = line.split(|&b| b == b'\n').next().unwrap_or_default();
    if line.len() + 2 == head.len() && n == 256 {
        // The `#!` line is longer than what was read.
        return Err(VaultError::ProgramUnsafe);
    }
    let line = std::str::from_utf8(line).map_err(|_| VaultError::ProgramUnsafe)?;
    let mut words = line.split_whitespace();
    let program = PathBuf::from(words.next().ok_or(VaultError::ProgramUnsafe)?);
    if program.file_name().and_then(|n| n.to_str()) != Some("env") {
        return Ok(Some(program));
    }
    // `env` itself must be safe, and so must what it starts.
    check_file_and_folders(&program)?;
    let name = words
        .find(|w| !w.starts_with('-'))
        .ok_or(VaultError::ProgramUnsafe)?;
    if name.contains('/') {
        return Ok(Some(PathBuf::from(name)));
    }
    let folders = given
        .parent()
        .into_iter()
        .chain([Path::new("/usr/bin"), Path::new("/bin")]);
    for folder in folders {
        let candidate = folder.join(name);
        if candidate.is_file() {
            return Ok(Some(candidate));
        }
    }
    Err(VaultError::ProgramUnsafe)
}

#[cfg(all(test, target_os = "macos"))]
mod acl_tests {
    use super::parse_acl;

    #[test]
    fn acl_entries_are_read_and_unknown_lines_refused() {
        let head = "drwx------@ 3 someone  staff  96 Dec  2 23:44 /tmp/x\n";
        let acl = parse_acl(&format!("{head} 0: group:everyone deny delete\n")).expect("ok");
        assert!(!acl.lets_others_in && !acl.lets_others_write);
        let acl = parse_acl(&format!(
            "{head} 0: user:nobody inherited allow list,search\n"
        ))
        .expect("ok");
        assert!(acl.lets_others_in && !acl.lets_others_write);
        let acl = parse_acl(&format!("{head} 0: user:nobody allow read,add_file\n")).expect("ok");
        assert!(acl.lets_others_write);
        assert!(parse_acl(&format!("{head} something else\n")).is_err());
        assert!(parse_acl(&format!("{head} 0: user:nobody permit write\n")).is_err());
    }
}
