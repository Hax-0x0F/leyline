//! Handing one password to OpenSSH's askpass helper over a private unix
//! socket (prototype 5's method, ADR 0004).
//!
//! The shell starts `ssh` with `SSH_ASKPASS` naming `leyline-askpass`,
//! `SSH_ASKPASS_REQUIRE=force` and [`SOCKET_ENV`] naming the socket that
//! [`AskpassHandoff::start`] made. When `ssh` asks for the password, the
//! helper connects, and the value goes **once** through a
//! [`TargetSink`] for its target, then the socket is removed. The value is
//! never an argument or an environment value of `ssh`, and the shell never
//! sees it.
//!
//! - **Private:** the socket is in a new folder of mode 0700 with a socket
//!   of mode 0600, made in a parent the caller names (the user's temporary
//!   folder). Another user cannot connect. A process of the same user can;
//!   same-user malware is out of scope (threat model). The peer is not
//!   checked: the standard library has no portable call for it.
//! - **Once:** the first connection takes the value; the socket is removed
//!   before the value is written, so a second ask finds nothing and `ssh`
//!   gets no password.
//! - **Bounded in time:** without a connection within the wait, or when the
//!   caller finishes first (`ssh` ended without asking), the value is
//!   cleared and the receipt says `NotSent`.
//! - **Nothing `ssh` would cut:** a value with a line break or a zero byte
//!   is refused (`InvalidData`) and nothing is written, because the askpass
//!   protocol ends the password at the first line break.

use std::fs::DirBuilder;
use std::io::{self, Write};
use std::os::unix::fs::{DirBuilderExt, PermissionsExt};
use std::os::unix::net::{UnixListener, UnixStream};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::{Arc, Mutex, PoisonError};
use std::thread::{self, JoinHandle};
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

use leyline_sealed::{Delivery, Receipt, TargetId, TargetSink};

/// The environment variable that names the socket for `leyline-askpass`.
/// Its value is a path, never a secret.
pub const SOCKET_ENV: &str = "LEYLINE_ASKPASS_SOCKET";

/// How long a handoff waits for `ssh` to ask, by default.
pub const DEFAULT_WAIT: Duration = Duration::from_mins(2);

/// How long writing the value to the helper may take.
const WRITE_TIMEOUT: Duration = Duration::from_secs(5);

/// How often the waiting thread looks for a connection or a cancel.
const POLL: Duration = Duration::from_millis(20);

static NEXT_FOLDER: AtomicU64 = AtomicU64::new(1);

/// The value of one approved attempt, waiting for OpenSSH's askpass helper.
#[derive(Debug)]
pub struct AskpassHandoff {
    socket: PathBuf,
    cancel: CancelOnDrop,
    worker: JoinHandle<Receipt>,
}

/// Stops the waiting thread when a handoff is dropped without `finish`:
/// its value is then cleared, and its receipt lost, so the permit stays
/// outstanding and the attempt counts as unknown.
#[derive(Debug)]
struct CancelOnDrop(Arc<AtomicBool>);

impl Drop for CancelOnDrop {
    fn drop(&mut self) {
        self.0.store(true, Ordering::SeqCst);
    }
}

/// Why a handoff could not start. The delivery was cancelled: its receipt
/// says `NotSent`, for the caller to settle.
#[derive(Debug)]
pub struct StartError {
    /// What failed.
    pub kind: io::ErrorKind,
    /// The cancelled delivery's receipt.
    pub receipt: Receipt,
}

impl AskpassHandoff {
    /// Makes a private folder in `parent`, a socket in it, and waits on a
    /// thread, for up to `wait`, for one connection, which gets `delivery`
    /// through a sink for `target`. A delivery for another target never
    /// reaches the helper (its receipt says `WrongTarget`).
    ///
    /// # Errors
    ///
    /// If the folder or socket cannot be made, for example when the path is
    /// too long for a unix socket, or no thread can start. The delivery is
    /// then cancelled.
    ///
    /// # Panics
    ///
    /// Never: the delivery is taken once, by the thread or, when no thread
    /// started, here.
    pub fn start(
        parent: &Path,
        target: TargetId,
        delivery: Delivery,
        wait: Duration,
    ) -> Result<AskpassHandoff, StartError> {
        let (folder, listener) = match bind(parent) {
            Ok(made) => made,
            Err(e) => {
                return Err(StartError {
                    kind: e.kind(),
                    receipt: delivery.cancel(),
                });
            }
        };
        let socket = folder.join("s");
        let cancel = Arc::new(AtomicBool::new(false));
        // Shared, so the delivery can be taken back if no thread starts.
        let held = Arc::new(Mutex::new(Some(delivery)));
        let worker = {
            let cancel = Arc::clone(&cancel);
            let held = Arc::clone(&held);
            let (socket, folder) = (socket.clone(), folder.clone());
            thread::Builder::new()
                .name("leyline-askpass".to_owned())
                .spawn(move || {
                    let delivery = taken(&held).expect("the delivery is here once");
                    serve(&listener, &socket, &folder, target, delivery, &cancel, wait)
                })
        };
        match worker {
            Ok(worker) => Ok(AskpassHandoff {
                socket,
                cancel: CancelOnDrop(cancel),
                worker,
            }),
            Err(e) => {
                remove(&socket, &folder);
                let delivery = taken(&held).expect("no thread took the delivery");
                Err(StartError {
                    kind: e.kind(),
                    receipt: delivery.cancel(),
                })
            }
        }
    }

    /// The socket's path, for [`SOCKET_ENV`]. Not secret.
    #[must_use]
    pub fn socket_path(&self) -> &Path {
        &self.socket
    }

    /// Stops waiting if the helper has not asked yet, and returns what
    /// happened: `Delivered` if the helper took the value, `NotSent` if it
    /// never asked, or the sink's failure. A panic of the waiting thread is
    /// passed on; the value was cleared while it unwound.
    pub fn finish(self) -> Receipt {
        let AskpassHandoff { cancel, worker, .. } = self;
        drop(cancel);
        match worker.join() {
            Ok(receipt) => receipt,
            Err(panic) => std::panic::resume_unwind(panic),
        }
    }
}

fn taken(held: &Mutex<Option<Delivery>>) -> Option<Delivery> {
    held.lock().unwrap_or_else(PoisonError::into_inner).take()
}

/// A new folder of mode 0700 in `parent`, and a socket of mode 0600 in it.
///
/// `parent` is the app's own temporary folder (`std::env::temp_dir()`, from
/// the person's own `TMPDIR`): whoever sets it already runs as that user,
/// which the threat model leaves out of scope. The names below it are made
/// here, never taken from input. In a shared parent such as `/tmp`, another
/// user's file, folder or link of the same name makes the creation fail
/// (`mkdir` never follows a link), and everything else is made inside the
/// new folder, which only this user can enter.
fn bind(parent: &Path) -> io::Result<(PathBuf, UnixListener)> {
    let mut builder = DirBuilder::new();
    builder.mode(0o700);
    let mut last = io::Error::from(io::ErrorKind::AlreadyExists);
    for _ in 0..8 {
        let folder = parent.join(folder_name());
        match builder.create(&folder) {
            Ok(()) => {}
            Err(e) if e.kind() == io::ErrorKind::AlreadyExists => {
                last = e;
                continue;
            }
            Err(e) => return Err(e),
        }
        let socket = folder.join("s");
        let made = UnixListener::bind(&socket).and_then(|listener| {
            std::fs::set_permissions(&socket, std::fs::Permissions::from_mode(0o600))?;
            listener.set_nonblocking(true)?;
            Ok(listener)
        });
        return match made {
            Ok(listener) => Ok((folder, listener)),
            Err(e) => {
                remove(&socket, &folder);
                Err(e)
            }
        };
    }
    Err(last)
}

/// A short name, so the socket's path stays under the 104 bytes that macOS
/// allows. It is not secret: the folder's mode keeps other users out.
fn folder_name() -> String {
    let nanos = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map_or(0, |d| d.subsec_nanos());
    let n = NEXT_FOLDER.fetch_add(1, Ordering::Relaxed);
    format!("ley-{:x}-{n:x}-{nanos:x}", std::process::id())
}

fn remove(socket: &Path, folder: &Path) {
    let _ = std::fs::remove_file(socket);
    let _ = std::fs::remove_dir(folder);
}

fn serve(
    listener: &UnixListener,
    socket: &Path,
    folder: &Path,
    target: TargetId,
    delivery: Delivery,
    cancel: &AtomicBool,
    wait: Duration,
) -> Receipt {
    let deadline = Instant::now() + wait;
    loop {
        if cancel.load(Ordering::SeqCst) || Instant::now() >= deadline {
            remove(socket, folder);
            return delivery.cancel();
        }
        match listener.accept() {
            Ok((stream, _)) => {
                // Nobody else can ask now.
                remove(socket, folder);
                let mut sink = AskpassSink { target, stream };
                return delivery.deliver(&mut sink);
            }
            Err(e) if e.kind() == io::ErrorKind::WouldBlock => thread::sleep(POLL),
            Err(e) if e.kind() == io::ErrorKind::Interrupted => {}
            Err(_) => {
                remove(socket, folder);
                return delivery.cancel();
            }
        }
    }
}

/// The one connection of the askpass helper, for one target. It keeps
/// nothing: the bytes go to the stream and are cleared by the delivery.
struct AskpassSink {
    target: TargetId,
    stream: UnixStream,
}

impl TargetSink for AskpassSink {
    fn target(&self) -> TargetId {
        self.target
    }

    fn accept(&mut self, value: &[u8]) -> io::Result<()> {
        if value.iter().any(|b| matches!(b, b'\n' | b'\r' | 0)) {
            return Err(io::ErrorKind::InvalidData.into());
        }
        self.stream.set_nonblocking(false)?;
        self.stream.set_write_timeout(Some(WRITE_TIMEOUT))?;
        self.stream.write_all(value)?;
        self.stream.write_all(b"\n")?;
        self.stream.flush()?;
        self.stream.shutdown(std::net::Shutdown::Write)
    }
}
