//! Seatbelt, applied by the helper to itself before it reads the password
//! or any byte from the network.
//!
//! `sandbox_init` with a profile string is marked deprecated in
//! `<sandbox.h>` ("No longer supported", macOS 10.5 to 10.8), as is the
//! `sandbox-exec` command that wraps it, but both still work on macOS 27.2.
//! Applying it from the helper itself, rather than through `sandbox-exec`,
//! means that no other program decides the profile, and the profile can
//! name the helper's own folder. ADR 0026 chose this over the App Sandbox,
//! and says when Leyline switches.
//!
//! The profile is compiled into the helper (`helper.sb`), so neither an
//! argument nor a file next to the helper can change it.
use std::ffi::{CStr, CString, c_char, c_int};
use std::io::Read;
use std::os::fd::{AsRawFd, FromRawFd};
use std::path::Path;

unsafe extern "C" {
    fn sandbox_init(profile: *const c_char, flags: u64, errorbuf: *mut *mut c_char) -> c_int;
    fn sandbox_free_error(errorbuf: *mut c_char);
}

/// The profile, with `@...@` placeholders that `apply` fills in.
const PROFILE: &str = include_str!("../helper.sb");

/// The folder that FreeRDP's and OpenSSL's libraries are read from. Inside
/// an app bundle, where the helper is `Contents/Helpers/<name>`, it is the
/// bundle's `Contents/Frameworks`. Anywhere else (tests, development) it is
/// the prefix's `lib` folder that the helper was built against (build.rs).
fn library_root(exe_dir: &Path) -> String {
    if exe_dir.file_name().is_some_and(|n| n == "Helpers")
        && let Some(contents) = exe_dir.parent()
        && contents.file_name().is_some_and(|n| n == "Contents")
    {
        return contents.join("Frameworks").to_string_lossy().into_owned();
    }
    env!("LEYLINE_RDP_PREFIX_LIB").to_string()
}

/// Fills in the profile: `@DIR@` with the helper's own folder, `@EXEDIR@`
/// with the folder of its executable (real paths) and `@LIBROOT@` with the
/// folder of its libraries (`library_root`).
fn profile_text(own_dir: &str, exe_dir: &str, lib_root: &str) -> Result<String, String> {
    for p in [own_dir, exe_dir, lib_root] {
        if p.contains('"') || p.contains('\\') {
            return Err("a path contains a quote or a backslash".into());
        }
    }
    Ok(PROFILE
        .replace("@DIR@", own_dir)
        .replace("@EXEDIR@", exe_dir)
        .replace("@LIBROOT@", lib_root))
}

/// Applies the profile. After this, the process cannot leave it.
pub fn apply(own_dir: &str) -> Result<(), String> {
    let dir =
        std::fs::canonicalize(own_dir).map_err(|e| format!("cannot resolve {own_dir}: {e}"))?;
    let dir = dir.to_str().ok_or("the folder name is not UTF-8")?;
    let exe = std::env::current_exe()
        .and_then(std::fs::canonicalize)
        .map_err(|e| e.to_string())?;
    let exe_dir = exe.parent().ok_or("no folder")?;
    let lib_root = library_root(exe_dir);
    let text = profile_text(dir, exe_dir.to_str().ok_or("not UTF-8")?, &lib_root)?;
    let profile = CString::new(text).map_err(|_| "NUL in profile")?;
    let mut err: *mut c_char = std::ptr::null_mut();
    // SAFETY: a valid C string and an out-pointer; flags 0 means a profile
    // string.
    let rc = unsafe { sandbox_init(profile.as_ptr(), 0, &raw mut err) };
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

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn reads_libraries_from_the_bundle_when_inside_one() {
        let root = library_root(Path::new("/Applications/Leyline.app/Contents/Helpers"));
        assert_eq!(root, "/Applications/Leyline.app/Contents/Frameworks");
    }

    #[test]
    fn reads_libraries_from_the_build_prefix_outside_a_bundle() {
        let root = library_root(Path::new("/tmp/target/release"));
        assert_eq!(root, env!("LEYLINE_RDP_PREFIX_LIB"));
        assert!(root.ends_with("/lib"));
    }

    #[test]
    fn the_profile_denies_by_default_and_names_no_homebrew() {
        let text = profile_text("/d", "/e", "/l").unwrap();
        assert!(text.contains("(deny default)"));
        assert!(text.contains("(deny network*)"));
        assert!(text.contains("(subpath \"/l\")"));
        assert!(!text.contains('@'), "every placeholder is filled in");
        assert!(!text.contains("/opt/homebrew"));
    }

    #[test]
    fn refuses_a_path_that_would_break_out_of_the_profile() {
        assert!(profile_text("/a\") (allow default", "/e", "/l").is_err());
        assert!(profile_text("/d", "/e\\", "/l").is_err());
    }
}
