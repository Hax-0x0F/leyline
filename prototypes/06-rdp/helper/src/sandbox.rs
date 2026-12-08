//! Seatbelt, applied by the helper to itself before it reads the password
//! or any byte from the network.
//!
//! `sandbox_init` with a profile string is marked deprecated in
//! `<sandbox.h>` ("No longer supported", macOS 10.5 to 10.8), as is the
//! `sandbox-exec` command that wraps it, but both still work on macOS 27.2.
//! Applying it from the helper itself, rather than through `sandbox-exec`,
//! means that no other program decides the profile, and the profile can
//! name the helper's own folder. The App Sandbox, the supported mechanism,
//! cannot limit the network to one host: see `docs/findings/rdp.md`.
use std::ffi::{CStr, CString, c_char, c_int};
use std::io::Read;
use std::os::fd::{AsRawFd, FromRawFd};

unsafe extern "C" {
    fn sandbox_init(profile: *const c_char, flags: u64, errorbuf: *mut *mut c_char) -> c_int;
    fn sandbox_free_error(errorbuf: *mut c_char);
}

/// Reads the profile, replaces `@DIR@` with the helper's own folder and
/// `@EXE@`, `@EXEDIR@` with its executable and that file's folder (real
/// paths), `@LIBROOT@` with the folder that FreeRDP and its libraries were
/// built from (`FREERDP_PREFIX`, or `/opt/homebrew`; see build.rs), and
/// applies it. After this, the process cannot leave it.
pub fn apply(profile_path: &str, own_dir: &str) -> Result<(), String> {
    let mut text = String::new();
    std::fs::File::open(profile_path)
        .and_then(|mut f| f.read_to_string(&mut text))
        .map_err(|e| format!("cannot read the sandbox profile {profile_path}: {e}"))?;
    let dir =
        std::fs::canonicalize(own_dir).map_err(|e| format!("cannot resolve {own_dir}: {e}"))?;
    let dir = dir.to_str().ok_or("the folder name is not UTF-8")?;
    if dir.contains('"') || dir.contains('\\') {
        return Err("the folder name contains a quote or a backslash".into());
    }
    let exe = std::env::current_exe()
        .and_then(std::fs::canonicalize)
        .map_err(|e| e.to_string())?;
    let exe_dir = exe
        .parent()
        .ok_or("no folder")?
        .to_str()
        .ok_or("not UTF-8")?
        .to_string();
    let exe = exe.to_str().ok_or("not UTF-8")?.to_string();
    for p in [&exe, &exe_dir] {
        if p.contains('"') || p.contains('\\') {
            return Err("a path contains a quote or a backslash".into());
        }
    }
    let text = text
        .replace("@DIR@", dir)
        .replace("@EXEDIR@", &exe_dir)
        .replace("@EXE@", &exe)
        .replace("@LIBROOT@", env!("P6_LIBRARY_ROOT"));
    let profile = CString::new(text).map_err(|_| "NUL in profile")?;
    let mut err: *mut c_char = std::ptr::null_mut();
    // SAFETY: a valid C string and an out-pointer; flags 0 means a profile
    // string.
    let rc = unsafe { sandbox_init(profile.as_ptr(), 0, &mut err) };
    if rc == 0 {
        return Ok(());
    }
    let msg = if err.is_null() {
        "unknown error".to_string()
    } else {
        // SAFETY: sandbox_init set a C string that we free once.
        let m = unsafe { CStr::from_ptr(err) }
            .to_string_lossy()
            .into_owned();
        unsafe { sandbox_free_error(err) };
        m
    };
    Err(format!("sandbox_init failed: {msg}"))
}

/// One probe of the self-test: what was tried and whether it worked.
pub struct Probe {
    pub name: String,
    pub allowed: bool,
    pub detail: String,
}

fn read_probe(name: &str, path: &str) -> Probe {
    let r = std::fs::read(path);
    Probe {
        name: name.into(),
        allowed: r.is_ok(),
        detail: match r {
            Ok(b) => format!("read {} bytes", b.len()),
            Err(e) => e.to_string(),
        },
    }
}

fn write_probe(name: &str, path: &str) -> Probe {
    let r = std::fs::write(path, b"probe");
    Probe {
        name: name.into(),
        allowed: r.is_ok(),
        detail: match r {
            Ok(()) => "written".into(),
            Err(e) => e.to_string(),
        },
    }
}

fn list_probe(name: &str, path: &str) -> Probe {
    let r = std::fs::read_dir(path).map(|d| d.count());
    Probe {
        name: name.into(),
        allowed: r.is_ok(),
        detail: match r {
            Ok(n) => format!("{n} entries"),
            Err(e) => e.to_string(),
        },
    }
}

fn connect_probe(name: &str, addr: &str) -> Probe {
    let r = addr
        .parse::<std::net::SocketAddr>()
        .map_err(|e| std::io::Error::other(e.to_string()))
        .and_then(|a| std::net::TcpStream::connect_timeout(&a, std::time::Duration::from_secs(2)));
    Probe {
        name: name.into(),
        allowed: r.is_ok(),
        detail: match r {
            Ok(_) => "connected".into(),
            Err(e) => e.to_string(),
        },
    }
}

unsafe extern "C" {
    static bootstrap_port: u32;
    fn bootstrap_look_up(bp: u32, name: *const c_char, sp: *mut u32) -> c_int;
}

fn lookup_probe(name: &str, service: &str) -> Probe {
    let c = CString::new(service).unwrap();
    let mut port = 0u32;
    // SAFETY: a valid name and an out-pointer.
    let kr = unsafe { bootstrap_look_up(bootstrap_port, c.as_ptr(), &mut port) };
    Probe {
        name: name.into(),
        allowed: kr == 0,
        detail: if kr == 0 {
            "found".into()
        } else {
            format!("bootstrap_look_up: {kr}")
        },
    }
}

fn exec_probe(name: &str) -> Probe {
    let r = std::process::Command::new("/bin/echo").arg("hi").output();
    Probe {
        name: name.into(),
        allowed: r.as_ref().map(|o| o.status.success()).unwrap_or(false),
        detail: match r {
            Ok(o) => format!("exit {:?}", o.status.code()),
            Err(e) => e.to_string(),
        },
    }
}

fn surface_probe(name: &str) -> Probe {
    let r = crate::surface::Surfaces::new(64, 64);
    Probe {
        name: name.into(),
        allowed: r.is_ok(),
        detail: match r {
            Ok(_) => "created".into(),
            Err(e) => e,
        },
    }
}

fn inherited_socket_probe(name: &str, fd: c_int) -> Probe {
    // SAFETY: the test passes a connected socket at this descriptor.
    let mut s = unsafe { std::net::TcpStream::from_raw_fd(fd) };
    let r = std::io::Write::write_all(&mut s, b"ping\n").and_then(|_| {
        let mut b = [0u8; 5];
        s.read_exact(&mut b).map(|_| b)
    });
    let _ = s.as_raw_fd();
    Probe {
        name: name.into(),
        allowed: r.is_ok(),
        detail: match r {
            Ok(b) => format!("echo {:?}", String::from_utf8_lossy(&b).trim()),
            Err(e) => e.to_string(),
        },
    }
}

/// The probes that the sandbox test runs, with paths and ports from the
/// test. `home` is a synthetic home folder with `.ssh/id_test` and
/// `Library/Preferences/test.plist`; `other` is a file in another folder.
pub fn self_test(
    home: &str,
    other: &str,
    own_dir: &str,
    other_port: u16,
    socket_fd: Option<c_int>,
) -> Vec<Probe> {
    let mut v = vec![
        read_probe(
            "read ~/.ssh/id_test (synthetic home)",
            &format!("{home}/.ssh/id_test"),
        ),
        read_probe(
            "read ~/Library/Preferences/test.plist (synthetic home)",
            &format!("{home}/Library/Preferences/test.plist"),
        ),
        list_probe("list the synthetic home", home),
        read_probe("read a file in another temporary folder", other),
        write_probe("write into the synthetic home", &format!("{home}/written")),
        list_probe("list /Users", "/Users"),
        read_probe("read /etc/hosts", "/etc/hosts"),
        write_probe("write into its own folder", &format!("{own_dir}/probe")),
        read_probe("read back from its own folder", &format!("{own_dir}/probe")),
        connect_probe(
            "connect to another port on 127.0.0.1",
            &format!("127.0.0.1:{other_port}"),
        ),
        lookup_probe(
            "look up the DNS service (com.apple.dnssd.service)",
            "com.apple.dnssd.service",
        ),
        lookup_probe(
            "look up the pasteboard (com.apple.pasteboard.1)",
            "com.apple.pasteboard.1",
        ),
        lookup_probe(
            "look up the keychain server (com.apple.SecurityServer)",
            "com.apple.SecurityServer",
        ),
        lookup_probe(
            "look up the window server (com.apple.windowserver.active)",
            "com.apple.windowserver.active",
        ),
        exec_probe("run /bin/echo"),
        surface_probe("create an IOSurface"),
    ];
    if let Some(fd) = socket_fd {
        v.push(inherited_socket_probe(
            "use the inherited, connected socket",
            fd,
        ));
    }
    v
}
