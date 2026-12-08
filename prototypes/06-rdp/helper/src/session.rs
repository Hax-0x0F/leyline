//! One RDP session over FreeRDP: settings, callbacks and the event loop.
//!
//! Rules that this file enforces in its own code, not only through
//! FreeRDP's settings:
//! - **One TCP connection.** The app opens it and passes the socket; the
//!   helper's `TCPConnect` hands it to FreeRDP once and refuses any second
//!   call. FreeRDP's own retries (auto-reconnect, and the reconnect inside
//!   `freerdp_connect` after a transport error) therefore cannot reach the
//!   server again with the password.
//! - **No prompt.** `AuthenticateEx` and `RetryDialog` always refuse.
//! - **The server's identity.** `VerifyX509Certificate` is called for every
//!   certificate (`ExternalCertificateManagement`), also one that a CA would
//!   accept, and accepts only the expected fingerprint, for this session.
//! - **NLA only**, so the password goes only into CredSSP, after TLS.
//! - **Reconnection only with `--reconnect`**, as decided on 2026-12-08
//!   (docs/prototypes/6-to-11.md, "Reconnection"): after a lost link, and
//!   only when the server sent no reason of its own, the helper makes up to
//!   5 attempts with `freerdp_reconnect`. Each attempt gets one new socket
//!   from the app over the descriptor socket. The password is gone from
//!   FreeRDP's settings by then, so NLA asks `AuthenticateEx`, which asks
//!   the app for the password it holds for this session, and only when the
//!   server's certificate matched the confirmed identity in this attempt.
//!   A refused login, a changed identity or an app without the password
//!   ends the attempts at once; so does the fifth failure. The app then
//!   asks the person.
//! - **The person's input wins.** Input that the app marks as an agent's
//!   (`agent ...`) is queued and sent at a typing pace; any input of the
//!   person's drops what is left of the queue and refuses further agent
//!   input until the app sends `agent resume`.
use std::collections::VecDeque;
use std::ffi::{CStr, CString, c_char, c_int, c_void};
use std::sync::{Arc, Mutex};
use std::time::Instant;

use crate::channels;
use crate::clip;
use crate::errors::{self, Outcome};
use crate::event::{emit, jnum, jstr};
use crate::ffi::{self, BOOL, DWORD, HANDLE};
use crate::identity::{self, Fingerprints};
use crate::secret::{self, Secret};
use crate::surface::{self, Surfaces};

pub struct Options {
    pub host: String,
    pub port: u16,
    pub user: String,
    pub domain: Option<String>,
    pub expected: Option<[u8; 32]>,
    pub socket_fd: c_int,
    pub config_dir: String,
    pub width: u32,
    pub height: u32,
    /// Send the surfaces to the port that the app registered.
    pub to_app: bool,
    pub plan: channels::Plan,
    /// none, auto, raw, avc420, avc444, progressive or rfx.
    pub gfx: String,
    pub software_gdi: bool,
    pub keyboard_layout: Option<u32>,
    /// Reconnect after a lost link (`--reconnect`).
    pub reconnect: bool,
    /// At most 5 attempts.
    pub reconnect_attempts: u32,
    /// The wait before the first attempt; it doubles for each next one, up
    /// to 8 s.
    pub reconnect_delay_ms: u32,
    pub fd_sock: Option<c_int>,
    pub scale: u32,
}

#[derive(Clone, Copy, PartialEq, Eq)]
enum Cert {
    NotSeen,
    Matched,
    Mismatch,
    FirstUse,
}

struct State {
    start: Instant,
    socket_fd: c_int,
    tcp_used: bool,
    second_tcp_refused: bool,
    expected: Option<[u8; 32]>,
    cert: Cert,
    surfaces: Option<Surfaces>,
    /// Where the password waits until the certificate matched.
    password_fd: Option<c_int>,
    /// rdpSettings*, as an address: the state must be Send.
    settings: usize,
    password_error: Option<String>,
    password_taken: bool,
    app_port: Option<u32>,
    generation: u32,
    dirty: bool,
    /// The server sends frame markers: copy only after a frame's end.
    markers: bool,
    frame_complete: bool,
    gdi_frame_marker: Option<ffi::FrameMarkerCallback>,
    frames: u64,
    fd_sock: Option<c_int>,
    reconnect: bool,
    /// Set while the helper itself calls freerdp_reconnect.
    reconnecting: bool,
    reconnect_tcp_used: bool,
    /// The app refused the password in this attempt (it holds none).
    app_declined: bool,
    tag: u32,
}

static STATE: Mutex<Option<State>> = Mutex::new(None);

fn with_state<R>(f: impl FnOnce(&mut State) -> R) -> R {
    let mut g = STATE.lock().unwrap_or_else(|e| e.into_inner());
    f(g.as_mut().expect("session state"))
}

fn ms(start: Instant) -> String {
    format!("{:.1}", start.elapsed().as_secs_f64() * 1000.0)
}

fn cstr(p: *const c_char) -> String {
    if p.is_null() {
        String::new()
    } else {
        // SAFETY: FreeRDP passes NUL-terminated strings.
        unsafe { CStr::from_ptr(p) }.to_string_lossy().into_owned()
    }
}

fn sha256(data: &[u8]) -> [u8; 32] {
    let mut out = [0u8; 32];
    // SAFETY: valid input and a 32-byte output buffer.
    let ok = unsafe {
        ffi::winpr_Digest(
            ffi::WINPR_MD_SHA256 as c_int,
            data.as_ptr(),
            data.len(),
            out.as_mut_ptr(),
            out.len(),
        )
    };
    assert!(ok != 0, "winpr_Digest failed");
    out
}

// ---- callbacks -----------------------------------------------------------

unsafe extern "C" fn tcp_connect(
    _context: *mut c_void,
    _settings: *mut c_void,
    hostname: *const c_char,
    port: c_int,
    _timeout: DWORD,
) -> c_int {
    let host = cstr(hostname);
    // A reconnection that the helper started: the app opens the socket.
    let ask = with_state(|s| {
        if s.tcp_used && s.reconnecting && !s.reconnect_tcp_used && s.reconnect {
            s.reconnect_tcp_used = true;
            s.tag += 1;
            s.fd_sock.map(|f| (f, s.tag))
        } else {
            None
        }
    });
    if let Some((sock, tag)) = ask {
        emit(
            "socket_needed",
            &[
                ("tag", jnum(tag)),
                ("host", jstr(&host)),
                ("port", jnum(port)),
            ],
        );
        return match crate::fdpass::recv(sock, tag, 15_000) {
            Ok(fd) => {
                with_state(|s| {
                    emit(
                        "tcp_connect",
                        &[
                            ("host", jstr(&host)),
                            ("port", jnum(port)),
                            ("reconnect", "true".into()),
                            ("t_ms", ms(s.start)),
                        ],
                    )
                });
                fd
            }
            Err(e) => {
                emit("error", &[("what", jstr(&e))]);
                -1
            }
        };
    }
    with_state(|s| {
        if s.tcp_used {
            s.second_tcp_refused = true;
            emit(
                "second_connection_refused",
                &[
                    ("host", jstr(&host)),
                    ("port", jnum(port)),
                    ("t_ms", ms(s.start)),
                ],
            );
            -1
        } else {
            s.tcp_used = true;
            emit(
                "tcp_connect",
                &[
                    ("host", jstr(&host)),
                    ("port", jnum(port)),
                    ("t_ms", ms(s.start)),
                ],
            );
            s.socket_fd
        }
    })
}

unsafe extern "C" fn verify_x509(
    _instance: *mut c_void,
    data: *const u8,
    length: usize,
    hostname: *const c_char,
    port: u16,
    flags: DWORD,
) -> c_int {
    // SAFETY: FreeRDP passes `length` bytes of PEM.
    let pem = unsafe { std::slice::from_raw_parts(data, length) };
    let pem: Vec<u8> = pem.iter().copied().take_while(|&b| b != 0).collect();
    let fingerprints = CString::new(pem).ok().and_then(|pem| {
        // SAFETY: a NUL-terminated PEM string; the certificate and the DER
        // buffer are freed below.
        unsafe {
            let cert = ffi::freerdp_certificate_new_from_pem(pem.as_ptr());
            if cert.is_null() {
                return None;
            }
            let mut len = 0usize;
            let der = ffi::freerdp_certificate_get_der(cert, &mut len);
            let r = if der.is_null() {
                None
            } else {
                let r = Fingerprints::from_der(std::slice::from_raw_parts(der, len), sha256).ok();
                ffi::free(der.cast());
                r
            };
            ffi::freerdp_certificate_free(cert);
            r
        }
    });
    let host = cstr(hostname);
    with_state(|s| {
        let Some(f) = fingerprints else {
            s.cert = Cert::Mismatch;
            emit("certificate", &[("result", jstr("unreadable"))]);
            return 0;
        };
        let common = [
            ("host", jstr(&host)),
            ("port", jnum(port)),
            ("flags", jnum(flags)),
            ("certificate_sha256", jstr(&identity::hex(&f.certificate))),
            ("public_key_sha256", jstr(&identity::hex(&f.public_key))),
            ("t_ms", ms(s.start)),
        ];
        match s.expected {
            None => {
                s.cert = Cert::FirstUse;
                emit(
                    "certificate",
                    &[&common[..], &[("result", jstr("first_use"))]].concat(),
                );
                0
            }
            Some(want) => match f.matches(&want) {
                Some(which) => {
                    s.cert = Cert::Matched;
                    if let Err(e) = take_password(s) {
                        s.password_error = Some(e.clone());
                        emit("error", &[("what", jstr(&e))]);
                        return 0;
                    }
                    emit(
                        "certificate",
                        &[
                            &common[..],
                            &[("result", jstr("matched")), ("by", jstr(which))],
                        ]
                        .concat(),
                    );
                    2 // accept for this session only; nothing is stored
                }
                None => {
                    s.cert = Cert::Mismatch;
                    emit(
                        "certificate",
                        &[
                            &common[..],
                            &[
                                ("result", jstr("mismatch")),
                                ("expected", jstr(&identity::hex(&want))),
                            ],
                        ]
                        .concat(),
                    );
                    0
                }
            },
        }
    })
}

/// Reads the password from its descriptor (once) and gives it to FreeRDP,
/// which copies it. The helper's own copies are zeroed here.
fn take_password(s: &mut State) -> Result<(), String> {
    let Some(fd) = s.password_fd.take() else {
        return Ok(());
    };
    s.password_taken = true;
    let pw = Secret::read_fd(fd)?;
    if pw.is_empty() {
        return Err("empty password".into());
    }
    let cs = pw.to_cstring();
    let r = Settings(s.settings as *mut c_void).string(ffi::KEY_PASSWORD, Some(&cs));
    secret::wipe_cstring(cs);
    drop(pw);
    emit("password_read", &[("t_ms", ms(s.start))]);
    r
}

unsafe extern "C" fn verify_cert_ex(
    _i: *mut c_void,
    _h: *const c_char,
    _p: u16,
    _cn: *const c_char,
    _s: *const c_char,
    _is: *const c_char,
    _fp: *const c_char,
    _f: DWORD,
) -> DWORD {
    emit(
        "unexpected_callback",
        &[("name", jstr("VerifyCertificateEx"))],
    );
    0
}

unsafe extern "C" fn verify_changed_ex(
    _i: *mut c_void,
    _h: *const c_char,
    _p: u16,
    _cn: *const c_char,
    _s: *const c_char,
    _is: *const c_char,
    _nf: *const c_char,
    _os: *const c_char,
    _oi: *const c_char,
    _of: *const c_char,
    _f: DWORD,
) -> DWORD {
    emit(
        "unexpected_callback",
        &[("name", jstr("VerifyChangedCertificateEx"))],
    );
    0
}

unsafe extern "C" fn authenticate_ex(
    _instance: *mut c_void,
    _u: *mut *mut c_char,
    p: *mut *mut c_char,
    _d: *mut *mut c_char,
    reason: c_int,
) -> BOOL {
    // Only during the helper's own reconnection, and only after the
    // server's certificate matched the confirmed identity in this attempt
    // (TLS comes before CredSSP). The app sends a new pipe with the
    // password that it holds for this session, or refuses.
    let ask = with_state(|s| {
        if s.reconnecting && s.cert == Cert::Matched {
            s.tag += 1;
            s.fd_sock.map(|f| (f, s.tag))
        } else {
            None
        }
    });
    if let Some((sock, tag)) = ask {
        emit(
            "password_needed",
            &[("tag", jnum(tag)), ("reason", jnum(reason))],
        );
        if let Ok(fd) = crate::fdpass::recv(sock, tag, 15_000)
            && let Ok(pw) = Secret::read_fd(fd)
            && !pw.is_empty()
        {
            let cs = pw.to_cstring();
            // SAFETY: FreeRDP frees the returned string with free().
            unsafe { *p = strdup(cs.as_ptr()) };
            secret::wipe_cstring(cs);
            emit("password_read", &[("again", "true".into())]);
            return 1;
        }
        with_state(|s| s.app_declined = true);
    }
    emit("prompt_refused", &[("reason", jnum(reason))]);
    0
}

unsafe extern "C" {
    fn strdup(s: *const c_char) -> *mut c_char;
}

/// The server's auto-reconnect cookie (Save Session Info, logon extended).
unsafe extern "C" fn save_session_info(
    _context: *mut c_void,
    kind: u32,
    data: *mut c_void,
) -> BOOL {
    if kind == ffi::INFO_TYPE_LOGON_EXTENDED_INF && !data.is_null() {
        // SAFETY: FreeRDP passes a logon_info_ex for this type.
        let (have, id) = unsafe {
            (
                *(data
                    .cast::<u8>()
                    .add(ffi::OFF_LOGON_INFO_EX_HAVE_COOKIE as usize)
                    as *const BOOL),
                *(data
                    .cast::<u8>()
                    .add(ffi::OFF_LOGON_INFO_EX_LOGON_ID as usize) as *const u32),
            )
        };
        if have != 0 {
            emit("arc_cookie", &[("logon_id", jnum(id))]);
        }
    }
    1
}

unsafe extern "C" fn retry_dialog(
    _instance: *mut c_void,
    what: *const c_char,
    current: usize,
    _arg: *mut c_void,
) -> isize {
    emit(
        "retry_refused",
        &[("what", jstr(&cstr(what))), ("current", jnum(current))],
    );
    -1
}

unsafe extern "C" fn logon_error_info(_instance: *mut c_void, data: u32, kind: u32) -> c_int {
    emit(
        "logon_error_info",
        &[("data", jnum(data)), ("type", jnum(kind))],
    );
    1
}

unsafe extern "C" fn pre_connect(_instance: *mut c_void) -> BOOL {
    1
}

fn gdi_of(context: *mut c_void) -> *mut c_void {
    // SAFETY: a live rdpContext; gdi is set by gdi_init_ex.
    unsafe { ffi::read_ptr(context, ffi::OFF_CONTEXT_GDI) }
}

fn new_surfaces(context: *mut c_void) -> Result<(), String> {
    let gdi = gdi_of(context);
    // SAFETY: gdi is live after gdi_init_ex.
    let (w, h) = unsafe {
        (
            ffi::read_u32(gdi, ffi::OFF_GDI_WIDTH),
            ffi::read_u32(gdi, ffi::OFF_GDI_HEIGHT),
        )
    };
    let surfaces = Surfaces::new(w, h)?;
    with_state(|s| {
        s.generation += 1;
        if let Some(port) = s.app_port {
            surfaces.send(port, s.generation)?;
        }
        emit(
            "surfaces",
            &[
                ("generation", jnum(s.generation)),
                ("width", jnum(w)),
                ("height", jnum(h)),
                (
                    "sent",
                    (if s.app_port.is_some() {
                        "true"
                    } else {
                        "false"
                    })
                    .into(),
                ),
            ],
        );
        s.surfaces = Some(surfaces);
        s.dirty = true;
        Ok(())
    })
}

unsafe extern "C" fn post_connect(instance: *mut c_void) -> BOOL {
    // SAFETY: FreeRDP calls this with a live instance and context.
    unsafe {
        let context = ffi::read_ptr(instance, ffi::OFF_INSTANCE_CONTEXT);
        // Decode into a buffer of the helper's own (allocated by GDI).
        if ffi::gdi_init_ex(
            instance,
            ffi::PIXEL_FORMAT_BGRA32,
            0,
            std::ptr::null_mut(),
            None,
        ) == 0
        {
            emit("error", &[("what", jstr("gdi_init_ex failed"))]);
            return 0;
        }
        let update = ffi::read_ptr(context, ffi::OFF_CONTEXT_UPDATE);
        let end: ffi::PaintCallback = end_paint;
        let resize: ffi::PaintCallback = desktop_resize;
        ffi::write_ptr(update, ffi::OFF_UPDATE_END_PAINT, end as *const c_void);
        // GDI's own frame marker handler acknowledges frames; keep it and
        // note where each frame ends.
        let gdi_marker = ffi::read_ptr(update, ffi::OFF_UPDATE_SURFACE_FRAME_MARKER);
        if !gdi_marker.is_null() {
            let f: ffi::FrameMarkerCallback = std::mem::transmute(gdi_marker);
            with_state(|s| s.gdi_frame_marker = Some(f));
            let ours: ffi::FrameMarkerCallback = frame_marker;
            ffi::write_ptr(
                update,
                ffi::OFF_UPDATE_SURFACE_FRAME_MARKER,
                ours as *const c_void,
            );
        }
        ffi::write_ptr(
            update,
            ffi::OFF_UPDATE_DESKTOP_RESIZE,
            resize as *const c_void,
        );
        let ssi: unsafe extern "C" fn(*mut c_void, u32, *mut c_void) -> BOOL = save_session_info;
        ffi::write_ptr(
            update,
            ffi::OFF_UPDATE_SAVE_SESSION_INFO,
            ssi as *const c_void,
        );
        if let Err(e) = new_surfaces(context) {
            emit("error", &[("what", jstr(&e))]);
            return 0;
        }
    }
    with_state(|s| emit("connected", &[("t_ms", ms(s.start))]));
    1
}

unsafe extern "C" fn end_paint(_context: *mut c_void) -> BOOL {
    with_state(|s| s.dirty = true);
    1
}

unsafe extern "C" fn frame_marker(context: *mut c_void, marker: *const [u32; 2]) -> BOOL {
    // SAFETY: FreeRDP passes a valid marker.
    let action = unsafe { (*marker)[0] };
    let gdi = with_state(|s| {
        s.markers = true;
        if action == ffi::FRAMEACTION_END {
            s.frame_complete = true;
        }
        s.gdi_frame_marker
    });
    // SAFETY: GDI's handler, with the arguments FreeRDP gave.
    gdi.map_or(1, |f| unsafe { f(context, marker) })
}

unsafe extern "C" fn desktop_resize(context: *mut c_void) -> BOOL {
    // SAFETY: a live context during the session.
    unsafe {
        let settings = ffi::read_ptr(context, ffi::OFF_CONTEXT_SETTINGS);
        let w = ffi::freerdp_settings_get_uint32(settings, ffi::KEY_DESKTOP_WIDTH);
        let h = ffi::freerdp_settings_get_uint32(settings, ffi::KEY_DESKTOP_HEIGHT);
        if ffi::gdi_resize(gdi_of(context), w, h) == 0 {
            return 0;
        }
    }
    match new_surfaces(context) {
        Ok(()) => 1,
        Err(e) => {
            emit("error", &[("what", jstr(&e))]);
            0
        }
    }
}

/// The shortest time between two copies to the app: at most 120 frames per
/// second, so a burst of small updates becomes one frame.
const FRAME_INTERVAL: std::time::Duration = std::time::Duration::from_micros(8333);

/// Copies the decoded picture into the next IOSurface, if anything changed.
/// Returns whether it copied.
fn flush_frame(context: *mut c_void) -> bool {
    let gdi = gdi_of(context);
    if gdi.is_null() {
        return false;
    }
    with_state(|s| {
        if !s.dirty || (s.markers && !s.frame_complete) {
            return false;
        }
        s.dirty = false;
        s.frame_complete = false;
        let Some(surfaces) = s.surfaces.as_mut() else {
            return false;
        };
        // SAFETY: gdi is live; its buffer holds height rows of stride bytes.
        let (buf, stride) = unsafe {
            (
                ffi::read_ptr(gdi, ffi::OFF_GDI_PRIMARY_BUFFER) as *const u8,
                ffi::read_u32(gdi, ffi::OFF_GDI_STRIDE) as usize,
            )
        };
        if buf.is_null() {
            return false;
        }
        let i = surfaces.put(buf, stride);
        s.frames += 1;
        emit(
            "frame",
            &[
                ("n", jnum(s.frames)),
                ("surface", jnum(i)),
                ("t_ms", ms(s.start)),
            ],
        );
        true
    })
}

// ---- settings ------------------------------------------------------------

struct Settings(*mut c_void);

impl Settings {
    fn bool(&self, key: u32, v: bool) -> Result<(), String> {
        // SAFETY: live settings and a key of the bool kind from build.rs.
        let ok = unsafe { ffi::freerdp_settings_set_bool(self.0, key, v as BOOL) };
        if ok != 0 {
            Ok(())
        } else {
            Err(format!("setting {key} failed"))
        }
    }
    fn u32(&self, key: u32, v: u32) -> Result<(), String> {
        // SAFETY: as above, for a UINT32 key.
        let ok = unsafe { ffi::freerdp_settings_set_uint32(self.0, key, v) };
        if ok != 0 {
            Ok(())
        } else {
            Err(format!("setting {key} failed"))
        }
    }
    fn string(&self, key: u32, v: Option<&CStr>) -> Result<(), String> {
        let p = v.map_or(std::ptr::null(), CStr::as_ptr);
        // SAFETY: as above, for a string key; FreeRDP copies the value.
        let ok = unsafe { ffi::freerdp_settings_set_string(self.0, key, p) };
        if ok != 0 {
            Ok(())
        } else {
            Err(format!("setting {key} failed"))
        }
    }
}

fn c(s: &str) -> Result<CString, String> {
    CString::new(s).map_err(|_| format!("NUL in {s:?}"))
}

fn configure(st: &Settings, o: &Options) -> Result<(), String> {
    st.string(ffi::KEY_SERVER_HOSTNAME, Some(&c(&o.host)?))?;
    st.u32(ffi::KEY_SERVER_PORT, o.port as u32)?;
    st.string(ffi::KEY_USERNAME, Some(&c(&o.user)?))?;
    if let Some(d) = &o.domain {
        st.string(ffi::KEY_DOMAIN, Some(&c(d)?))?;
    }
    // FreeRDP's own folder (certificate store, known hosts) is the helper's
    // temporary folder, never the home folder.
    st.string(ffi::KEY_CONFIG_PATH, Some(&c(&o.config_dir)?))?;
    // NLA only: the password goes only into CredSSP, after TLS. No fallback.
    st.bool(ffi::KEY_NLA_SECURITY, true)?;
    st.bool(ffi::KEY_TLS_SECURITY, false)?;
    st.bool(ffi::KEY_RDP_SECURITY, false)?;
    st.bool(ffi::KEY_EXT_SECURITY, false)?;
    st.bool(ffi::KEY_RDSTLS_SECURITY, false)?;
    st.bool(ffi::KEY_AAD_SECURITY, false)?;
    // Every certificate goes to VerifyX509Certificate.
    st.bool(ffi::KEY_EXTERNAL_CERT_MGMT, true)?;
    st.bool(ffi::KEY_IGNORE_CERTIFICATE, false)?;
    st.bool(ffi::KEY_AUTO_ACCEPT_CERTIFICATE, false)?;
    // No reconnection by FreeRDP; the helper refuses a second connection,
    // except its own reconnection with --reconnect (see the top of this
    // file). The setting makes FreeRDP keep the server's ARC cookie.
    st.bool(ffi::KEY_AUTO_RECONNECTION_ENABLED, o.reconnect)?;
    st.u32(ffi::KEY_AUTO_RECONNECT_MAX_RETRIES, 0)?;
    // Picture: GDI at 32 bpp; GFX and its codecs as asked.
    let gfx = o.gfx.as_str();
    let (h264, avc444, progressive, rfx) = match gfx {
        "auto" => (true, true, true, true),
        "avc420" => (true, false, false, false),
        "avc444" => (true, true, false, false),
        "progressive" => (false, false, true, false),
        "rfx" => (false, false, false, true),
        _ => (false, false, false, false),
    };
    st.bool(ffi::KEY_SUPPORT_GRAPHICS_PIPELINE, gfx != "none")?;
    st.bool(ffi::KEY_GFX_H264, h264)?;
    st.bool(ffi::KEY_GFX_AVC444, avc444)?;
    st.bool(ffi::KEY_GFX_AVC444V2, avc444)?;
    st.bool(ffi::KEY_GFX_PROGRESSIVE, progressive)?;
    st.bool(ffi::KEY_GFX_PROGRESSIVE_V2, progressive)?;
    st.bool(ffi::KEY_REMOTE_FX_CODEC, rfx)?;
    st.bool(ffi::KEY_GFX_PLANAR, gfx == "auto")?;
    st.bool(ffi::KEY_NS_CODEC, false)?;
    // FreeRDP passes this to its H.264 decoder as "hardware off"; with
    // VideoToolbox it has no effect (h264.c, H264_CONTEXT_OPTION_HW_ACCEL).
    st.bool(ffi::KEY_SOFTWARE_GDI, o.software_gdi)?;
    st.bool(ffi::KEY_SUPPORT_DISPLAY_CONTROL, o.plan.disp)?;
    st.bool(ffi::KEY_DYNAMIC_RESOLUTION_UPDATE, o.plan.disp)?;
    st.bool(ffi::KEY_SUPPORT_DYNAMIC_CHANNELS, o.plan.gfx || o.plan.disp)?;
    if o.scale > 100 {
        st.u32(ffi::KEY_DESKTOP_SCALE_FACTOR, o.scale)?;
        st.u32(
            ffi::KEY_DEVICE_SCALE_FACTOR,
            if o.scale >= 200 { 180 } else { 140 },
        )?;
    }
    if let Some(layout) = o.keyboard_layout {
        st.u32(ffi::KEY_KEYBOARD_LAYOUT, layout)?;
    }
    // Channel callbacks run in the helper's own loop, so the picture is
    // never read while a channel thread writes it.
    st.bool(ffi::KEY_SYNCHRONOUS_STATIC_CHANNELS, true)?;
    st.bool(ffi::KEY_SYNCHRONOUS_DYNAMIC_CHANNELS, true)?;
    // UDP would need its own socket, which the helper cannot open.
    st.bool(ffi::KEY_SUPPORT_MULTITRANSPORT, false)?;
    st.u32(ffi::KEY_COLOR_DEPTH, 32)?;
    st.u32(ffi::KEY_DESKTOP_WIDTH, o.width)?;
    st.u32(ffi::KEY_DESKTOP_HEIGHT, o.height)?;
    st.bool(ffi::KEY_SURFACE_COMMANDS_ENABLED, true)?;
    st.bool(ffi::KEY_SURFACE_FRAME_MARKER_ENABLED, true)?;
    st.bool(ffi::KEY_FRAME_MARKER_COMMAND_ENABLED, true)?;
    // Redirection: only what the plan names, loaded by the helper's own
    // LoadChannels (channels.rs). Everything else stays off.
    st.bool(ffi::KEY_REDIRECT_CLIPBOARD, o.plan.clipboard)?;
    st.bool(ffi::KEY_DEVICE_REDIRECTION, o.plan.drive.is_some())?;
    for key in [
        ffi::KEY_AUDIO_PLAYBACK,
        ffi::KEY_AUDIO_CAPTURE,
        ffi::KEY_REDIRECT_DRIVES,
        ffi::KEY_REDIRECT_HOME_DRIVE,
        ffi::KEY_REDIRECT_PRINTERS,
        ffi::KEY_REDIRECT_SMART_CARDS,
        ffi::KEY_REDIRECT_SERIAL_PORTS,
        ffi::KEY_REDIRECT_PARALLEL_PORTS,
        ffi::KEY_REDIRECT_WEBAUTHN,
        ffi::KEY_MULTI_TOUCH_INPUT,
    ] {
        st.bool(key, false)?;
    }
    Ok(())
}

// ---- control from the app --------------------------------------------------

struct Control {
    event: HANDLE,
    lines: Mutex<VecDeque<String>>,
}

// SAFETY: a WinPR event handle may be signalled from any thread.
unsafe impl Send for Control {}
unsafe impl Sync for Control {}

fn start_control() -> Arc<Control> {
    // SAFETY: an auto-reset event without a name.
    let event = unsafe { ffi::CreateEventA(std::ptr::null_mut(), 0, 0, std::ptr::null()) };
    let ctl = Arc::new(Control {
        event,
        lines: Mutex::new(VecDeque::new()),
    });
    let c2 = ctl.clone();
    std::thread::spawn(move || {
        let stdin = std::io::stdin();
        let mut line = String::new();
        loop {
            line.clear();
            let n = std::io::BufRead::read_line(&mut stdin.lock(), &mut line).unwrap_or(0);
            let cmd = if n == 0 {
                "quit".to_string()
            } else {
                line.trim().to_string()
            };
            let quit = cmd == "quit";
            c2.lines.lock().unwrap().push_back(cmd);
            // SAFETY: a live event handle.
            unsafe { ffi::SetEvent(c2.event) };
            if quit {
                break;
            }
        }
    });
    ctl
}

/// One input action. Scan codes carry the extended bit as 0x100 (KBDEXT).
#[derive(Clone, Debug, PartialEq)]
enum Action {
    Move(u16, u16),
    Click(u16, u16),
    Unicode(u16, bool),
    Scan(u32, bool),
}

fn parse_scan(s: &str) -> Option<u32> {
    let s = s.trim();
    s.strip_prefix("0x")
        .map_or_else(|| s.parse().ok(), |h| u32::from_str_radix(h, 16).ok())
        .filter(|&c| c & !0x1FF == 0)
}

/// Parses an input command: move X Y, click X Y, text STRING, scan CODE
/// down|up. Text becomes Unicode key presses and releases.
fn parse_input(verb: &str, rest: &str) -> Option<Vec<Action>> {
    let xy = || -> Option<(u16, u16)> {
        let mut it = rest.split(' ').map(|v| v.parse::<u16>().ok());
        Some((it.next()??, it.next()??))
    };
    match verb {
        "move" => xy().map(|(x, y)| vec![Action::Move(x, y)]),
        "click" => xy().map(|(x, y)| vec![Action::Click(x, y)]),
        "text" => Some(
            rest.encode_utf16()
                .flat_map(|u| [Action::Unicode(u, true), Action::Unicode(u, false)])
                .collect(),
        ),
        "scan" => {
            let mut it = rest.split(' ');
            let code = parse_scan(it.next()?)?;
            let down = match it.next()? {
                "down" => true,
                "up" => false,
                _ => return None,
            };
            Some(vec![Action::Scan(code, down)])
        }
        _ => None,
    }
}

fn send_action(context: *mut c_void, a: &Action) {
    // SAFETY: a live context during the session.
    let input = unsafe { ffi::read_ptr(context, ffi::OFF_CONTEXT_INPUT) };
    // SAFETY: a live input object for each call below.
    unsafe {
        match *a {
            Action::Move(x, y) => {
                ffi::freerdp_input_send_mouse_event(input, ffi::PTR_FLAGS_MOVE as u16, x, y);
            }
            Action::Click(x, y) => {
                let b = ffi::PTR_FLAGS_BUTTON1 as u16;
                ffi::freerdp_input_send_mouse_event(input, b | ffi::PTR_FLAGS_DOWN as u16, x, y);
                ffi::freerdp_input_send_mouse_event(input, b, x, y);
            }
            Action::Unicode(u, down) => {
                let flags = if down {
                    0
                } else {
                    ffi::KBD_FLAGS_RELEASE as u16
                };
                ffi::freerdp_input_send_unicode_keyboard_event(input, flags, u);
            }
            Action::Scan(code, down) => {
                ffi::freerdp_input_send_keyboard_event_ex(input, down as BOOL, 0, code);
            }
        }
    }
}

/// Input from the app on behalf of an agent, and the person's priority.
#[derive(Default)]
struct Agent {
    queue: VecDeque<Action>,
    blocked: bool,
    next: Option<Instant>,
    sent: u64,
}

/// The pace of agent input: one action every 15 ms.
const AGENT_STEP: std::time::Duration = std::time::Duration::from_millis(15);

impl Agent {
    /// The person's input arrived: whatever the agent had queued is dropped.
    fn person_acted(&mut self) {
        if !self.queue.is_empty() || !self.blocked {
            let dropped = self.queue.len();
            self.queue.clear();
            if dropped > 0 || self.sent > 0 {
                self.blocked = true;
                emit(
                    "agent_stopped",
                    &[
                        ("reason", jstr("person_input")),
                        ("dropped", jnum(dropped)),
                        ("sent", jnum(self.sent)),
                    ],
                );
            }
        }
    }

    fn due(&self) -> Option<std::time::Duration> {
        if self.queue.is_empty() {
            return None;
        }
        Some(self.next.map_or(std::time::Duration::ZERO, |n| {
            n.saturating_duration_since(Instant::now())
        }))
    }

    fn step(&mut self, context: *mut c_void) {
        if self.due() != Some(std::time::Duration::ZERO) {
            return;
        }
        if let Some(a) = self.queue.pop_front() {
            send_action(context, &a);
            self.sent += 1;
            self.next = Some(Instant::now() + AGENT_STEP);
        }
    }
}

/// Handles one command. Returns false to end the session.
fn command(context: *mut c_void, agent: &mut Agent, cmd: &str) -> bool {
    let mut parts = cmd.splitn(2, ' ');
    let verb = parts.next().unwrap_or("");
    let rest = parts.next().unwrap_or("");
    match verb {
        "quit" => return false,
        // For the crash test: an abnormal end, as a parser bug would cause.
        "crash" => std::process::abort(),
        "move" | "click" | "text" | "scan" => match parse_input(verb, rest) {
            Some(actions) => {
                // The person's input: it goes first, and ends the agent's.
                agent.person_acted();
                for a in &actions {
                    send_action(context, a);
                }
            }
            None => emit("bad_command", &[("command", jstr(verb))]),
        },
        "agent" => {
            let mut p = rest.splitn(2, ' ');
            let v = p.next().unwrap_or("");
            let r = p.next().unwrap_or("");
            if v == "resume" {
                // Only after the person handed control back.
                agent.blocked = false;
                agent.sent = 0;
                emit("agent_resumed", &[]);
            } else if agent.blocked {
                emit("agent_refused", &[("why", jstr("the person took over"))]);
            } else if let Some(actions) = parse_input(v, r) {
                agent.queue.extend(actions);
            } else {
                emit("bad_command", &[("command", jstr(v))]);
            }
        }
        "resize" => {
            let n: Vec<u32> = rest.split(' ').filter_map(|v| v.parse().ok()).collect();
            if n.len() >= 2 {
                let r = channels::resize(n[0], n[1], n.get(2).copied().unwrap_or(100));
                emit(
                    "resize_sent",
                    &[
                        ("width", jnum(n[0])),
                        ("height", jnum(n[1])),
                        ("error", r.err().map_or("null".into(), |e| jstr(&e))),
                    ],
                );
            }
        }
        "clip" => clip::command(rest),
        "redirect" if rest == "off" => channels::redirection_off(),
        // For the tests: can the helper itself open this path now?
        "probe-path" => {
            let r = std::fs::read_dir(rest).map(|d| d.count());
            emit(
                "probe_path",
                &[
                    ("allowed", (if r.is_ok() { "true" } else { "false" }).into()),
                    (
                        "detail",
                        jstr(&match r {
                            Ok(n) => format!("{n} entries"),
                            Err(e) => e.to_string(),
                        }),
                    ),
                ],
            );
        }
        "stats" => emit(
            "stats",
            &[
                ("clip_ignored", jnum(clip::ignored())),
                (
                    "refused_drive_requests",
                    jnum(channels::refused_drive_requests()),
                ),
                (
                    "redirection",
                    (if channels::redirection_on() {
                        "true"
                    } else {
                        "false"
                    })
                    .into(),
                ),
            ],
        ),
        _ => emit("unknown_command", &[("command", jstr(verb))]),
    }
    true
}

// ---- the session -------------------------------------------------------------

/// Connects, runs the session and returns the outcome and the exit code.
pub fn run(o: Options, password_fd: Option<c_int>) -> i32 {
    let start = Instant::now();
    *STATE.lock().unwrap() = Some(State {
        start,
        socket_fd: o.socket_fd,
        tcp_used: false,
        second_tcp_refused: false,
        expected: o.expected,
        cert: Cert::NotSeen,
        surfaces: None,
        password_fd,
        settings: 0,
        password_error: None,
        password_taken: false,
        app_port: if o.to_app { surface::app_port() } else { None },
        generation: 0,
        dirty: false,
        markers: false,
        frame_complete: false,
        gdi_frame_marker: None,
        frames: 0,
        fd_sock: o.fd_sock,
        reconnect: o.reconnect,
        reconnecting: false,
        reconnect_tcp_used: false,
        app_declined: false,
        tag: 0x5243_0000,
    });
    channels::set_plan(o.plan.clone());
    if let Err(e) = channels::consume_extension() {
        emit("error", &[("what", jstr(&e))]);
        return 14;
    }
    with_state(|s| {
        emit(
            "start",
            &[
                (
                    "app_port",
                    (if s.app_port.is_some() {
                        "true"
                    } else {
                        "false"
                    })
                    .into(),
                ),
                (
                    "first_use",
                    (if o.expected.is_none() {
                        "true"
                    } else {
                        "false"
                    })
                    .into(),
                ),
            ],
        )
    });

    // SAFETY: the FreeRDP calls below follow the documented order: new,
    // callbacks, context_new, settings, connect, loop, disconnect, free.
    unsafe {
        let instance = ffi::freerdp_new();
        if instance.is_null() {
            emit("error", &[("what", jstr("freerdp_new failed"))]);
            return 14;
        }
        let cb: [(u32, *const c_void); 9] = [
            (
                ffi::OFF_INSTANCE_LOAD_CHANNELS,
                channels::load_channels as *const c_void,
            ),
            (ffi::OFF_INSTANCE_PRE_CONNECT, pre_connect as *const c_void),
            (
                ffi::OFF_INSTANCE_POST_CONNECT,
                post_connect as *const c_void,
            ),
            (ffi::OFF_INSTANCE_VERIFY_X509, verify_x509 as *const c_void),
            (
                ffi::OFF_INSTANCE_VERIFY_CERT_EX,
                verify_cert_ex as *const c_void,
            ),
            (
                ffi::OFF_INSTANCE_VERIFY_CHANGED_EX,
                verify_changed_ex as *const c_void,
            ),
            (
                ffi::OFF_INSTANCE_AUTHENTICATE_EX,
                authenticate_ex as *const c_void,
            ),
            (
                ffi::OFF_INSTANCE_RETRY_DIALOG,
                retry_dialog as *const c_void,
            ),
            (
                ffi::OFF_INSTANCE_LOGON_ERROR_INFO,
                logon_error_info as *const c_void,
            ),
        ];
        for (off, f) in cb {
            ffi::write_ptr(instance, off, f);
        }
        if ffi::freerdp_context_new(instance) == 0 {
            emit("error", &[("what", jstr("freerdp_context_new failed"))]);
            return 14;
        }
        let context = ffi::read_ptr(instance, ffi::OFF_INSTANCE_CONTEXT);

        // Our TCPConnect, every other transport function unchanged.
        let current = ffi::freerdp_get_io_callbacks(context);
        let mut io = vec![0u8; ffi::SIZEOF_TRANSPORT_IO as usize];
        std::ptr::copy_nonoverlapping(current.cast::<u8>(), io.as_mut_ptr(), io.len());
        let tcp: ffi::TcpConnect = tcp_connect;
        ffi::write_ptr(
            io.as_mut_ptr().cast(),
            ffi::OFF_IO_TCP_CONNECT,
            tcp as *const c_void,
        );
        if ffi::freerdp_set_io_callbacks(context, io.as_ptr().cast()) == 0 {
            emit(
                "error",
                &[("what", jstr("freerdp_set_io_callbacks failed"))],
            );
            return 14;
        }

        let st = Settings(ffi::read_ptr(context, ffi::OFF_CONTEXT_SETTINGS));
        if let Err(e) = configure(&st, &o) {
            emit("error", &[("what", jstr(&e))]);
            return 14;
        }
        with_state(|s| s.settings = st.0 as usize);

        let connected = ffi::freerdp_connect(instance) != 0;
        // FreeRDP frees its copy with winpr_zfree when the setting changes.
        let _ = st.string(ffi::KEY_PASSWORD, None);
        let code = ffi::freerdp_get_last_error(context);
        let (cert, refused, pw_err, taken) = with_state(|s| {
            (
                s.cert,
                s.second_tcp_refused,
                s.password_error.clone(),
                s.password_taken,
            )
        });

        if !connected {
            let outcome = match cert {
                Cert::FirstUse => Outcome::FirstUse,
                Cert::Mismatch => Outcome::IdentityMismatch,
                _ if pw_err.is_some() => Outcome::NoCredentials,
                _ => match errors::from_freerdp(code) {
                    Outcome::Network | Outcome::Other if refused => {
                        Outcome::SecondConnectionRefused
                    }
                    o => o,
                },
            };
            emit(
                "ended",
                &[
                    ("phase", jstr("connect")),
                    ("outcome", jstr(outcome.name())),
                    ("message", jstr(outcome.message())),
                    ("freerdp_error", jnum(code)),
                    (
                        "freerdp_error_name",
                        jstr(&cstr(ffi::freerdp_get_last_error_name(code))),
                    ),
                    (
                        "second_connection_refused",
                        (if refused { "true" } else { "false" }).into(),
                    ),
                    (
                        "password_read",
                        (if taken { "true" } else { "false" }).into(),
                    ),
                    ("t_ms", ms(start)),
                ],
            );
            ffi::freerdp_context_free(instance);
            ffi::freerdp_free(instance);
            return outcome.exit_code();
        }

        let ctl = start_control();
        let mut handles: Vec<HANDLE> = vec![std::ptr::null_mut(); 66];
        let mut reason = "server";
        let mut last_flush = Instant::now() - FRAME_INTERVAL;
        let mut agent = Agent::default();
        let mut reconnects = 0u32;
        // Set when the attempts stopped: the outcome that the app shows
        // when it asks the person.
        let mut stopped: Option<Outcome> = None;
        'session: loop {
            let n = ffi::freerdp_get_event_handles(context, handles.as_mut_ptr(), 64);
            if n == 0 {
                reason = "no_handles";
                break;
            }
            handles[n as usize] = ctl.event;
            // A picture waiting to be shown shortens the wait to the next
            // allowed copy; otherwise wait for the network or the app.
            let dirty = with_state(|s| s.dirty && (!s.markers || s.frame_complete));
            let since = last_flush.elapsed();
            let mut timeout = if dirty {
                FRAME_INTERVAL.saturating_sub(since).as_millis() as DWORD
            } else {
                1000
            };
            if let Some(d) = agent.due() {
                timeout = timeout.min(d.as_millis() as DWORD);
            }
            let r = ffi::WaitForMultipleObjects(n + 1, handles.as_ptr(), 0, timeout);
            if r == ffi::WAIT_FAILED {
                reason = "wait_failed";
                break;
            }
            let cmds: Vec<String> = ctl.lines.lock().unwrap().drain(..).collect();
            for cmd in cmds {
                if !command(context, &mut agent, &cmd) {
                    reason = "app";
                    break 'session;
                }
            }
            agent.step(context);
            if ffi::freerdp_check_event_handles(context) == 0 {
                // A lost link: the server sent no reason of its own (a
                // logoff or an administrator's disconnect sends one, and
                // the Windows client does not reconnect after it either).
                let info = ffi::freerdp_error_info(instance);
                if o.reconnect && info == 0 && ffi::freerdp_shall_disconnect_context(context) == 0 {
                    let code = ffi::freerdp_get_last_error(context);
                    emit(
                        "connection_lost",
                        &[
                            (
                                "freerdp_error_name",
                                jstr(&cstr(ffi::freerdp_get_last_error_name(code))),
                            ),
                            ("t_ms", ms(start)),
                        ],
                    );
                    match reconnect(instance, context, &st, &o, &ctl) {
                        Reconnect::Back => {
                            reconnects += 1;
                            continue;
                        }
                        Reconnect::Quit => {
                            reason = "app";
                            break;
                        }
                        Reconnect::Stopped(outcome) => {
                            stopped = Some(outcome);
                            reason = "reconnect_stopped";
                        }
                    }
                }
                break;
            }
            if last_flush.elapsed() >= FRAME_INTERVAL && flush_frame(context) {
                last_flush = Instant::now();
            }
            if ffi::freerdp_shall_disconnect_context(context) != 0 {
                break;
            }
        }
        let code = ffi::freerdp_get_last_error(context);
        let (frames, refused) = with_state(|s| (s.frames, s.second_tcp_refused));
        let (outcome, message) = match stopped {
            Some(o) => (o.name(), o.message()),
            None => ("disconnected", "disconnected"),
        };
        emit(
            "ended",
            &[
                ("phase", jstr("session")),
                ("outcome", jstr(outcome)),
                ("message", jstr(message)),
                // The app asks the person whether to connect again.
                (
                    "needs_person",
                    (if stopped.is_some() { "true" } else { "false" }).into(),
                ),
                ("by", jstr(reason)),
                ("freerdp_error", jnum(code)),
                (
                    "freerdp_error_name",
                    jstr(&cstr(ffi::freerdp_get_last_error_name(code))),
                ),
                ("frames", jnum(frames)),
                ("reconnects", jnum(reconnects)),
                (
                    "second_connection_refused",
                    (if refused { "true" } else { "false" }).into(),
                ),
                ("t_ms", ms(start)),
            ],
        );
        ffi::freerdp_disconnect(instance);
        ffi::gdi_free(instance);
        with_state(|s| s.surfaces = None);
        ffi::freerdp_context_free(instance);
        ffi::freerdp_free(instance);
        stopped.map_or(0, Outcome::exit_code)
    }
}

enum Reconnect {
    /// The session is back.
    Back,
    /// The app asked the helper to end during the attempts.
    Quit,
    /// No more attempts; the app asks the person.
    Stopped(Outcome),
}

/// The wait before attempt `n` (1-based): the base, doubled for each
/// attempt after the first, at most 8 s.
fn reconnect_delay(base_ms: u32, n: u32) -> u32 {
    base_ms
        .saturating_mul(1 << (n.saturating_sub(1)).min(16))
        .min(8_000)
}

/// Waits `ms` milliseconds for the app. Returns false if the app asked the
/// helper to end; other commands wait until the session is back.
fn pause(ctl: &Control, ms: u32) -> bool {
    let end = Instant::now() + std::time::Duration::from_millis(ms.into());
    loop {
        if ctl.lines.lock().unwrap().iter().any(|c| c == "quit") {
            return false;
        }
        let left = end.saturating_duration_since(Instant::now());
        if left.is_zero() {
            return true;
        }
        // SAFETY: a live event handle and a bounded wait.
        unsafe { ffi::WaitForMultipleObjects(1, &ctl.event, 0, left.as_millis() as DWORD) };
    }
}

/// Up to `reconnect_attempts` attempts after a lost link (the rule is at
/// the top of this file).
///
/// # Safety
/// `instance` and `context` are FreeRDP's live objects of this session.
unsafe fn reconnect(
    instance: *mut c_void,
    context: *mut c_void,
    st: &Settings,
    o: &Options,
    ctl: &Control,
) -> Reconnect {
    let of = o.reconnect_attempts.clamp(1, 5);
    for n in 1..=of {
        if !pause(ctl, reconnect_delay(o.reconnect_delay_ms, n)) {
            return Reconnect::Quit;
        }
        let start = with_state(|s| {
            s.reconnecting = true;
            s.reconnect_tcp_used = false;
            s.app_declined = false;
            // The identity is checked again in every attempt.
            s.cert = Cert::NotSeen;
            s.start
        });
        emit(
            "reconnect_attempt",
            &[("n", jnum(n)), ("of", jnum(of)), ("t_ms", ms(start))],
        );
        // SAFETY: the caller's live instance.
        let ok = unsafe { ffi::freerdp_reconnect(instance) } != 0;
        // FreeRDP keeps a password that AuthenticateEx returned in its
        // settings; clear it (freed with winpr_zfree).
        let _ = st.string(ffi::KEY_PASSWORD, None);
        let (cert, declined) = with_state(|s| {
            s.reconnecting = false;
            (s.cert, s.app_declined)
        });
        // SAFETY: as above.
        let code = unsafe { ffi::freerdp_get_last_error(context) };
        let name = cstr(unsafe { ffi::freerdp_get_last_error_name(code) });
        emit(
            "reconnect_result",
            &[
                ("n", jnum(n)),
                ("ok", (if ok { "true" } else { "false" }).into()),
                ("freerdp_error_name", jstr(&name)),
                ("t_ms", ms(start)),
            ],
        );
        if ok {
            emit("reconnected", &[("attempts", jnum(n)), ("t_ms", ms(start))]);
            return Reconnect::Back;
        }
        // Reasons to stop at once: no password goes to another server, a
        // refused password is never tried again, and an app without one
        // has nothing to try.
        let stop = match cert {
            Cert::Mismatch => Some(Outcome::IdentityMismatch),
            _ if declined => Some(Outcome::NoCredentials),
            _ => match errors::from_freerdp(code) {
                outcome if outcome.is_refused_login() => Some(outcome),
                _ => None,
            },
        };
        if let Some(outcome) = stop {
            emit(
                "reconnect_stopped",
                &[
                    ("attempts", jnum(n)),
                    ("outcome", jstr(outcome.name())),
                    ("t_ms", ms(start)),
                ],
            );
            return Reconnect::Stopped(outcome);
        }
    }
    emit(
        "reconnect_stopped",
        &[
            ("attempts", jnum(of)),
            ("outcome", jstr(Outcome::ReconnectFailed.name())),
        ],
    );
    Reconnect::Stopped(Outcome::ReconnectFailed)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_scan_codes_with_the_extended_bit() {
        assert_eq!(
            parse_input("scan", "0x138 down"),
            Some(vec![Action::Scan(0x138, true)])
        );
        assert_eq!(
            parse_input("scan", "30 up"),
            Some(vec![Action::Scan(30, false)])
        );
        assert_eq!(parse_input("scan", "0x400 down"), None);
        assert_eq!(parse_input("scan", "0x1E sideways"), None);
    }

    #[test]
    fn text_becomes_presses_and_releases() {
        let a = parse_input("text", "ą").unwrap();
        assert_eq!(
            a,
            vec![Action::Unicode(0x105, true), Action::Unicode(0x105, false)]
        );
    }

    #[test]
    fn reconnect_waits_double_up_to_eight_seconds() {
        let d: Vec<u32> = (1..=5).map(|n| reconnect_delay(1000, n)).collect();
        assert_eq!(d, [1000, 2000, 4000, 8000, 8000]);
        assert_eq!(reconnect_delay(200, 1), 200);
    }

    #[test]
    fn the_person_stops_the_agent() {
        let mut agent = Agent::default();
        agent.queue.extend(parse_input("text", "abc").unwrap());
        agent.person_acted();
        assert!(agent.queue.is_empty());
        assert!(agent.blocked);
    }
}
