//! Prototype 6's RDP helper: one session over FreeRDP 3, started by the app.
//! See ../README.md. Not Leyline code.
//!
//! Descriptors from the app: 0 commands, 1 events (JSON lines), 2 FreeRDP's
//! log, `--password-fd` (default 3) the password until end of file, and
//! `--socket-fd` (default 4) a connected TCP socket to the server. The
//! password never comes through arguments or the environment.
//!
//! ```text
//! rdp-helper --host H --port P --user U [--domain D]
//!            (--fingerprint SHA256 | --first-use)
//!            --config-dir DIR [--sandbox PROFILE] [--size WxH] [--to-app]
//! rdp-helper --sandbox-selftest --sandbox PROFILE --config-dir DIR
//!            --home H --other FILE --other-port P [--socket-fd N]
//! rdp-helper --version
//! ```
mod errors;
mod event;
mod ffi;
mod identity;
mod sandbox;
mod secret;
mod session;
mod surface;

use std::collections::HashMap;
use std::ffi::{CStr, c_int};

use event::{emit, jstr};

fn usage(msg: &str) -> ! {
    eprintln!("rdp-helper: {msg}");
    std::process::exit(2)
}

fn parse() -> (HashMap<String, String>, Vec<String>) {
    let mut values = HashMap::new();
    let mut flags = Vec::new();
    let mut it = std::env::args().skip(1);
    while let Some(a) = it.next() {
        match a.as_str() {
            "--first-use" | "--sandbox-selftest" | "--version" | "--to-app" => flags.push(a),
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

    // Seatbelt first: before the password, before any byte from the server.
    if let Some(profile) = get("--sandbox") {
        if let Err(e) = sandbox::apply(&profile, &config_dir) {
            emit("error", &[("what", jstr(&e))]);
            std::process::exit(20);
        }
        emit("sandboxed", &[]);
    }

    if has("--sandbox-selftest") {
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
    // The password is read only once the server's certificate matched, so
    // first use and a wrong server never even read it.
    let password_fd = (!first_use).then(|| fd("--password-fd", 3));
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
    };
    std::process::exit(session::run(opts, password_fd));
}
