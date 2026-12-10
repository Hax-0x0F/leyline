//! Leyline's RDP helper: one session over FreeRDP 3, started by the app.
//! What runs where: platform/macos/docs/rdp.md. It began as prototype 6
//! (prototypes/06-rdp/README.md).
//!
//! Descriptors from the app: 0 commands, 1 events (JSON lines), 2 FreeRDP's
//! log, `--password-fd` (default 3) the password until end of file, and
//! `--socket-fd` (default 4) a connected TCP socket to the server. The
//! password never comes through arguments or the environment.
//!
//! The helper applies its Seatbelt profile to itself before anything else
//! (`sandbox.rs`). No argument turns it off.
//!
//! With `--gateway`, the socket on `--socket-fd` goes to RD Gateway, and the
//! app opens each further one on request over `--fd-socket`. Without
//! `--gateway-user`, the gateway gets the session's account and password;
//! with it, its own password comes on `--gateway-password-fd` (default 7).
//!
//! With `--fd-socket`, a UNIX socket from the app carries descriptors: files
//! for the clipboard and, with `--reconnect`, a new TCP socket for a
//! reconnection (`fdpass.rs`) and, after the identity matched again, the
//! password that the app holds for this session. `--drive-token-fd` holds the Seatbelt
//! extension for the shared folder until end of file (`channels.rs`).
//!
//! ```text
//! leyline-rdp-helper --host H --port P --user U [--domain D]
//!            (--fingerprint SHA256 | --first-use)
//!            --config-dir DIR [--size WxH] [--to-app]
//!            [--gfx none|auto|raw|avc420|avc444|progressive|rfx] [--disp]
//!            [--hardware-gdi] [--keyboard-layout HEX] [--scale PERCENT]
//!            [--clipboard] [--drive PATH --drive-token-fd N]
//!            [--fd-socket N] [--reconnect [--reconnect-attempts 1..5]
//!            [--reconnect-delay-ms MS] [--ask-reconnect]]
//!            [--gateway HOST [--gateway-port P] --gateway-transport
//!             http|websocket|rpc (--gateway-fingerprint SHA256 |
//!             --gateway-first-use) [--gateway-user U --gateway-password-fd N]]
//!            [--link default|minimum] [--color-depth 32|24|16|15]
//! leyline-rdp-helper --sandbox-selftest [--control] --config-dir DIR
//!            --home H --other FILE --other-port P [--socket-fd N]
//! leyline-rdp-helper --version
//! ```
//!
//! `--control` runs the self-test's probes without the sandbox, to show
//! that each probe works at all. It applies only to the self-test, which
//! reads no password and connects to no server.
//!
//! Without FreeRDP (any system but macOS, or no `FREERDP_PREFIX` at build
//! time) this crate builds a stub that only says so: see build.rs.
#[cfg(freerdp)]
mod b64;
#[cfg(freerdp)]
mod channels;
#[cfg(freerdp)]
mod clip;
#[cfg(freerdp)]
mod errors;
#[cfg(freerdp)]
mod event;
#[cfg(freerdp)]
mod fdpass;
#[cfg(freerdp)]
mod ffi;
#[cfg(freerdp)]
mod identity;
#[cfg(freerdp)]
mod sandbox;
#[cfg(freerdp)]
mod secret;
#[cfg(freerdp)]
mod session;
#[cfg(freerdp)]
mod surface;

#[cfg(freerdp)]
use std::collections::HashMap;
#[cfg(freerdp)]
use std::ffi::{CStr, c_int};

#[cfg(freerdp)]
use event::{emit, jstr};

/// The stub, built without FreeRDP.
#[cfg(not(freerdp))]
fn main() {
    eprintln!(
        "leyline-rdp-helper was built without FreeRDP: it builds only on macOS, \
         with FREERDP_PREFIX from platform/macos/scripts/build-freerdp.sh"
    );
    std::process::exit(2)
}

#[cfg(freerdp)]
fn usage(msg: &str) -> ! {
    eprintln!("leyline-rdp-helper: {msg}");
    std::process::exit(2)
}

#[cfg(freerdp)]
fn parse() -> (HashMap<String, String>, Vec<String>) {
    let mut values = HashMap::new();
    let mut flags = Vec::new();
    let mut it = std::env::args().skip(1);
    while let Some(a) = it.next() {
        match a.as_str() {
            "--first-use"
            | "--sandbox-selftest"
            | "--version"
            | "--to-app"
            | "--clipboard"
            | "--disp"
            | "--hardware-gdi"
            | "--reconnect"
            | "--ask-reconnect"
            | "--gateway-first-use"
            | "--control" => flags.push(a),
            k if k.starts_with("--") => {
                let v = it
                    .next()
                    .unwrap_or_else(|| usage(&format!("{k} needs a value")));
                values.insert(k.to_string(), v);
            }
            _ => usage(&format!("unexpected argument {a:?}")),
        }
    }
    (values, flags)
}

#[cfg(freerdp)]
fn version() {
    // SAFETY: FreeRDP returns static strings.
    let (v, cfg) = unsafe {
        (
            CStr::from_ptr(ffi::freerdp_get_version_string()).to_string_lossy(),
            CStr::from_ptr(ffi::freerdp_get_build_config()).to_string_lossy(),
        )
    };
    println!("headers: FreeRDP {}", ffi::FREERDP_VERSION);
    println!("library: FreeRDP {v}");
    println!("{cfg}");
}

#[cfg(freerdp)]
/// FreeRDP's log goes to standard error, which C does not buffer. By
/// default WLog's console writes up to INFO to standard output: through a
/// buffered pipe there, its lines reached the app only when the helper
/// exited, mixed into the event lines (test R12, and the fourth live run
/// on 2026-12-08). Standard output then carries only events.
fn log_to_stderr() {
    // SAFETY: WinPR's root logger and its console appender; the setting
    // and value are NUL-terminated strings that WinPR only reads.
    unsafe {
        let appender = ffi::WLog_GetLogAppender(ffi::WLog_GetRoot());
        if !appender.is_null() {
            ffi::WLog_ConfigureAppender(
                appender,
                c"outputstream".as_ptr(),
                c"stderr".as_ptr() as *mut _,
            );
        }
    }
}

#[cfg(freerdp)]
fn main() {
    let (v, flags) = parse();
    let has = |f: &str| flags.iter().any(|x| x == f);
    if has("--version") {
        version();
        return;
    }
    let get = |k: &str| v.get(k).cloned();
    let need = |k: &str| get(k).unwrap_or_else(|| usage(&format!("{k} is required")));
    let fd = |k: &str, d: c_int| -> c_int {
        get(k).map_or(d, |s| {
            s.parse()
                .unwrap_or_else(|_| usage(&format!("{k}: a number")))
        })
    };
    let config_dir = need("--config-dir");
    log_to_stderr();

    // Seatbelt first: before the password, before any byte from the server.
    // Only the self-test's control run goes without it.
    let selftest = has("--sandbox-selftest");
    if has("--control") && !selftest {
        usage("--control is only for --sandbox-selftest");
    }
    if !(selftest && has("--control")) {
        if let Err(e) = sandbox::apply(&config_dir) {
            emit("error", &[("what", jstr(&e))]);
            std::process::exit(20);
        }
        emit("sandboxed", &[]);
    }

    if selftest {
        let port = need("--other-port")
            .parse()
            .unwrap_or_else(|_| usage("--other-port"));
        let sock = get("--socket-fd").map(|s| s.parse().unwrap_or_else(|_| usage("--socket-fd")));
        for p in sandbox::self_test(&need("--home"), &need("--other"), &config_dir, port, sock) {
            emit(
                "probe",
                &[
                    ("name", jstr(&p.name)),
                    ("allowed", (if p.allowed { "true" } else { "false" }).into()),
                    ("detail", jstr(&p.detail)),
                ],
            );
        }
        return;
    }

    let first_use = has("--first-use");
    let expected = match (first_use, get("--fingerprint")) {
        (true, None) => None,
        (false, Some(f)) => Some(identity::parse_expected(&f).unwrap_or_else(|e| usage(&e))),
        _ => usage("give either --fingerprint or --first-use"),
    };
    let gateway = get("--gateway").map(|host| {
        let transport = get("--gateway-transport")
            .and_then(|t| session::GwTransport::parse(&t))
            .unwrap_or_else(|| usage("--gateway-transport: http, websocket or rpc"));
        let expected = match (has("--gateway-first-use"), get("--gateway-fingerprint")) {
            (true, None) => None,
            (false, Some(f)) => Some(identity::parse_expected(&f).unwrap_or_else(|e| usage(&e))),
            _ => usage("give either --gateway-fingerprint or --gateway-first-use"),
        };
        let (domain, user) = match get("--gateway-user") {
            None => (None, None),
            Some(u) => match u.split_once('\\') {
                Some((d, u)) => (Some(d.to_string()), Some(u.to_string())),
                None => (None, Some(u)),
            },
        };
        let password_fd = user
            .is_some()
            .then(|| fd("--gateway-password-fd", 7))
            .filter(|_| expected.is_some());
        session::Gateway {
            host,
            port: get("--gateway-port").map_or(443, |s| {
                s.parse()
                    .unwrap_or_else(|_| usage("--gateway-port: a number"))
            }),
            transport,
            expected,
            user,
            domain,
            password_fd,
        }
    });
    if has("--ask-reconnect") && !has("--reconnect") {
        usage("--ask-reconnect needs --reconnect");
    }
    if gateway.is_some() && get("--fd-socket").is_none() {
        usage("--gateway needs --fd-socket: the app opens the gateway's connections");
    }
    // The password is read only once the server's certificate matched, so
    // first use and a wrong server never even read it. With a gateway and
    // the same credentials, it is read once the gateway's matched.
    let same_for_gateway = gateway
        .as_ref()
        .is_some_and(|g| g.user.is_none() && g.expected.is_some());
    let password_fd = (!first_use || same_for_gateway).then(|| fd("--password-fd", 3));
    let (w, h) = get("--size")
        .and_then(|s| {
            let (a, b) = s.split_once('x')?;
            Some((a.parse().ok()?, b.parse().ok()?))
        })
        .unwrap_or((1024, 768));
    let user = need("--user");
    // DOMAIN\user and user@domain are both accepted; the second goes to
    // FreeRDP whole, as a UPN.
    let (domain, user) = match user.split_once('\\') {
        Some((d, u)) => (Some(d.to_string()), u.to_string()),
        None => (get("--domain"), user),
    };
    // The shared folder's Seatbelt extension, read after the sandbox.
    // It stays a Secret until channels::consume_extension wipes it.
    let (drive, drive_token) = match get("--drive") {
        None => (None, None),
        Some(path) => {
            let fdn = fd("--drive-token-fd", 6);
            let token = secret::Secret::read_fd(fdn).unwrap_or_else(|e| usage(&e));
            (Some(path), Some(token))
        }
    };
    let gfx = get("--gfx").unwrap_or_else(|| "none".into());
    let fake_audio = drive.is_some();
    let plan = channels::Plan {
        clipboard: has("--clipboard"),
        drive,
        gfx: gfx != "none",
        disp: has("--disp"),
        fake_audio,
        fd_sock: get("--fd-socket").map(|s| s.parse().unwrap_or_else(|_| usage("--fd-socket"))),
    };
    let opts = session::Options {
        host: need("--host"),
        port: need("--port")
            .parse()
            .unwrap_or_else(|_| usage("--port: a number")),
        user,
        domain,
        expected,
        socket_fd: fd("--socket-fd", 4),
        config_dir,
        width: w,
        height: h,
        to_app: has("--to-app"),
        fd_sock: plan.fd_sock,
        plan,
        drive_token,
        gfx,
        software_gdi: !has("--hardware-gdi"),
        keyboard_layout: get("--keyboard-layout").map(|s| {
            u32::from_str_radix(s.trim_start_matches("0x"), 16)
                .unwrap_or_else(|_| usage("--keyboard-layout: hex"))
        }),
        reconnect: has("--reconnect"),
        ask_reconnect: has("--ask-reconnect"),
        reconnect_attempts: get("--reconnect-attempts").map_or(5, |s| {
            s.parse()
                .ok()
                .filter(|n| (1..=5).contains(n))
                .unwrap_or_else(|| usage("--reconnect-attempts: 1 to 5"))
        }),
        reconnect_delay_ms: get("--reconnect-delay-ms").map_or(1000, |s| {
            s.parse()
                .unwrap_or_else(|_| usage("--reconnect-delay-ms: a number"))
        }),
        scale: get("--scale").map_or(100, |s| s.parse().unwrap_or_else(|_| usage("--scale"))),
        gateway,
        link: match get("--link").as_deref() {
            None | Some("default") => "default".into(),
            Some("minimum") => "minimum".into(),
            Some(_) => usage("--link: default or minimum"),
        },
        color_depth: get("--color-depth").map_or(32, |s| {
            s.parse()
                .ok()
                .filter(|d| [32, 24, 16, 15].contains(d))
                .unwrap_or_else(|| usage("--color-depth: 32, 24, 16 or 15"))
        }),
    };
    std::process::exit(session::run(opts, password_fd));
}
