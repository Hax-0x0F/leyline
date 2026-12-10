//! Which virtual channels the helper loads, and what it does when FreeRDP
//! connects them.
//!
//! The helper's own `LoadChannels` loads exactly the channels that the
//! session's options name, each by its add-in entry: `cliprdr` for the
//! clipboard, `rdpdr` for one shared folder, and `drdynvc` with `rdpgfx` and
//! `disp` for the picture. FreeRDP's `freerdp_client_load_addins` is not
//! used: it always adds `ainput`, and with `rdpdr` it also adds `rdpsnd`.
//! No printer, smart card, serial or parallel port, USB, camera, audio
//! input or anything else is ever loaded, so a server that asks for one
//! finds no channel.
//!
//! The shared folder: the app issues a Seatbelt extension for that one
//! folder, the helper consumes it after `sandbox_init`, and the profile
//! allows files only under such an extension. The token itself is wiped as
//! soon as it is consumed: only the handle stays, so after the release
//! below the helper has nothing left to consume again. The redirection switch
//! removes the device from the session (`RdpdrUnregisterDevice`, which also
//! closes FreeRDP's open files of it) and releases the extension, after
//! which the kernel refuses every new open under the folder.
//!
//! In FreeRDP 3.34, a server request for a device id that rdpdr no longer
//! knows ends the whole session (`irp_new` fails with 55,
//! `ERROR_DEV_NOT_EXIST`, and the channel error stops the connection). A
//! running copy or an open file on the server makes such requests. So after
//! the removal the helper puts a stand-in under the same id into rdpdr's
//! device manager (`DEVMAN`, a public struct), which answers every request
//! with access denied, and a close with success. The helper reaches the
//! device manager through its own add-in provider, which wraps the drive's
//! `DeviceServiceEntry`. The drive also leaves the settings' device list,
//! so a reconnection does not announce it again.
use std::ffi::{CStr, CString, c_char, c_int, c_void};
use std::os::fd::RawFd;
use std::sync::Mutex;
use std::sync::atomic::{AtomicU32, AtomicUsize, Ordering};

use crate::clip;
use crate::event::{emit, jnum, jstr};
use crate::ffi;
use crate::secret::{self, Secret};

/// What the session loads. Set before `freerdp_connect`.
#[derive(Clone, Default)]
pub struct Plan {
    pub clipboard: bool,
    /// The shared folder, a real path. Its Seatbelt extension token is
    /// not here: [`consume_extension`] takes it and wipes it.
    pub drive: Option<String>,
    pub gfx: bool,
    pub disp: bool,
    /// Join the static `rdpsnd` channel with FreeRDP's fake audio backend,
    /// which plays nothing: on whenever the drive is, never otherwise
    /// (decision of 2026-12-09). Windows Server 2025 sends rdpdr's Server
    /// Announce only to a client that also joined rdpsnd
    /// (docs/findings/rdp.md#windows-starts-drive-redirection-only-with-rdpsnd).
    pub fake_audio: bool,
    pub fd_sock: Option<RawFd>,
}

struct Live {
    plan: Plan,
    rdpdr: usize,
    settings: usize,
    extension: Option<i64>,
    disp: usize,
    gfx: usize,
    gdi: usize,
    redirection_on: bool,
}

static LIVE: Mutex<Option<Live>> = Mutex::new(None);

fn with<R>(f: impl FnOnce(&mut Live) -> R) -> Option<R> {
    LIVE.lock()
        .unwrap_or_else(|e| e.into_inner())
        .as_mut()
        .map(f)
}

pub fn set_plan(plan: Plan) {
    *LIVE.lock().unwrap_or_else(|e| e.into_inner()) = Some(Live {
        redirection_on: plan.clipboard || plan.drive.is_some(),
        plan,
        rdpdr: 0,
        settings: 0,
        extension: None,
        disp: 0,
        gfx: 0,
        gdi: 0,
    });
}

/// Consumes the shared folder's extension. Called after `sandbox_init`,
/// before FreeRDP connects. The token is wiped here, consumed or refused,
/// and only the handle is kept: a token can be consumed again after its
/// handle was released, so a copy would give the folder back after the
/// redirection switch.
pub fn consume_extension(token: Option<Secret>) -> Result<(), String> {
    let Some(token) = token else {
        return Ok(());
    };
    let c = token.to_cstring();
    drop(token);
    // SAFETY: a NUL-terminated token from the app.
    let h = unsafe { ffi::sandbox_extension_consume(c.as_ptr()) };
    secret::wipe_cstring(c);
    if h < 0 {
        return Err("the shared folder's sandbox extension was refused".into());
    }
    with(|l| l.extension = Some(h));
    emit("drive_extension", &[("consumed", "true".into())]);
    Ok(())
}

fn load(channels: *mut c_void, settings: *mut c_void, name: &CStr) -> bool {
    load_with(channels, settings, name, settings)
}

/// Loads a static channel, passing `data` as its entry's extended data.
fn load_with(channels: *mut c_void, settings: *mut c_void, name: &CStr, data: *mut c_void) -> bool {
    // SAFETY: FreeRDP's add-in lookup and loader, with live objects.
    unsafe {
        let entry = ffi::freerdp_load_channel_addin_entry(
            name.as_ptr(),
            std::ptr::null(),
            std::ptr::null(),
            ffi::ADDIN_CHANNEL_STATIC | ffi::ADDIN_CHANNEL_ENTRYEX,
        );
        !entry.is_null()
            && ffi::freerdp_channels_client_load_ex(channels, settings, entry, data) == 0
    }
}

/// `instance->LoadChannels`.
pub unsafe extern "C" fn load_channels(instance: *mut c_void) -> ffi::BOOL {
    // freerdp_client_context_new registers the built-in channels; the
    // helper uses freerdp_new, so it does it here. Without it, FreeRDP
    // looks for channel plugins as files, which the sandbox refuses.
    // SAFETY: FreeRDP's own lookup function.
    unsafe { ffi::freerdp_register_addin_provider(addin_provider, 0) };
    let plan = with(|l| l.plan.clone()).unwrap_or_default();
    // SAFETY: a live instance and context.
    let (context, channels, settings) = unsafe {
        let context = ffi::read_ptr(instance, ffi::OFF_INSTANCE_CONTEXT);
        (
            context,
            ffi::read_ptr(context, ffi::OFF_CONTEXT_CHANNELS),
            ffi::read_ptr(context, ffi::OFF_CONTEXT_SETTINGS),
        )
    };
    let mut loaded = Vec::new();
    let mut ok = true;
    if plan.clipboard {
        ok &= load(channels, settings, c"cliprdr");
        loaded.push("cliprdr");
    }
    if let Some(path) = &plan.drive {
        // The drive goes into the settings' device list, which rdpdr reads
        // when the server is ready. A device registered earlier through
        // RdpdrRegisterDevice was freed when rdpdr started, and the
        // server's next request for it ended the whole session.
        with(|l| l.settings = settings as usize);
        ok &= add_drive(settings, path);
        ok &= load(channels, settings, c"rdpdr");
        loaded.push("rdpdr");
    }
    if plan.fake_audio {
        // rdpsnd reads its arguments as ADDIN_ARGV from the entry's data;
        // without "sys:fake" it would pick the Mac's audio backend. The
        // argv lives as long as the channel, so it is not freed.
        let argv = [c"rdpsnd".as_ptr(), c"sys:fake".as_ptr()];
        // SAFETY: FreeRDP copies the strings into a new ADDIN_ARGV.
        let args = unsafe { ffi::freerdp_addin_argv_new(argv.len(), argv.as_ptr()) };
        ok &= !args.is_null() && load_with(channels, settings, c"rdpsnd", args);
        loaded.push("rdpsnd");
    }
    if plan.gfx || plan.disp {
        let mut dynamic = Vec::new();
        if plan.gfx {
            dynamic.push(c"rdpgfx");
        }
        if plan.disp {
            dynamic.push(c"disp");
        }
        for d in &dynamic {
            let p = [d.as_ptr()];
            // SAFETY: live settings; FreeRDP copies the name.
            ok &= unsafe { ffi::freerdp_client_add_dynamic_channel(settings, 1, p.as_ptr()) } != 0;
            loaded.push(if *d == c"rdpgfx" { "rdpgfx" } else { "disp" });
        }
        ok &= load(channels, settings, c"drdynvc");
        loaded.push("drdynvc");
    }
    // SAFETY: a live context; the pub/sub object lives as long as it.
    unsafe {
        let pubsub = ffi::read_ptr(context, ffi::OFF_CONTEXT_PUBSUB);
        let on: ffi::PubSubHandler = channel_connected;
        let off: ffi::PubSubHandler = channel_disconnected;
        ok &= ffi::PubSub_Subscribe(pubsub, c"ChannelConnected".as_ptr(), on) >= 0;
        ok &= ffi::PubSub_Subscribe(pubsub, c"ChannelDisconnected".as_ptr(), off) >= 0;
    }
    let names: Vec<String> = loaded.iter().map(|n| jstr(n)).collect();
    emit(
        "channels_loaded",
        &[
            ("names", format!("[{}]", names.join(","))),
            ("ok", (if ok { "true" } else { "false" }).into()),
        ],
    );
    ok as ffi::BOOL
}

fn event_name(e: *const c_void, offset: u32) -> String {
    // SAFETY: FreeRDP's event arguments hold a C string at this offset.
    unsafe {
        let p = ffi::read_ptr(e, offset) as *const c_char;
        if p.is_null() {
            String::new()
        } else {
            CStr::from_ptr(p).to_string_lossy().into_owned()
        }
    }
}

unsafe extern "C" fn channel_connected(context: *mut c_void, e: *const c_void) {
    let name = event_name(e, ffi::OFF_CHANNEL_EVENT_NAME);
    // SAFETY: as above, for the interface pointer.
    let iface = unsafe { ffi::read_ptr(e, ffi::OFF_CHANNEL_EVENT_INTERFACE) };
    match name.as_str() {
        "cliprdr" => {
            let (sock, on) = with(|l| (l.plan.fd_sock, l.redirection_on)).unwrap_or((None, false));
            clip::connected(iface, sock, on);
        }
        "rdpdr" => {
            with(|l| l.rdpdr = iface as usize);
            emit(
                "channel",
                &[("name", jstr("rdpdr")), ("connected", "true".into())],
            );
        }
        "Microsoft::Windows::RDS::Graphics" => {
            // SAFETY: a live context; GDI was set up in PostConnect.
            let gdi = unsafe { ffi::read_ptr(context, ffi::OFF_CONTEXT_GDI) };
            // SAFETY: FreeRDP's own GFX handlers on its GDI.
            let ok = unsafe { ffi::gdi_graphics_pipeline_init(gdi, iface) } != 0;
            with(|l| {
                l.gfx = iface as usize;
                l.gdi = gdi as usize;
            });
            emit(
                "channel",
                &[
                    ("name", jstr("rdpgfx")),
                    ("connected", "true".into()),
                    ("ok", (if ok { "true" } else { "false" }).into()),
                ],
            );
        }
        "Microsoft::Windows::RDS::DisplayControl" => {
            with(|l| l.disp = iface as usize);
            emit(
                "channel",
                &[("name", jstr("disp")), ("connected", "true".into())],
            );
        }
        other => emit(
            "channel",
            &[("name", jstr(other)), ("connected", "true".into())],
        ),
    }
}

unsafe extern "C" fn channel_disconnected(_context: *mut c_void, e: *const c_void) {
    let name = event_name(e, ffi::OFF_CHANNEL_DISCONNECTED_NAME);
    match name.as_str() {
        "cliprdr" => clip::disconnected(),
        "rdpdr" => {
            with(|l| l.rdpdr = 0);
        }
        "Microsoft::Windows::RDS::Graphics" => {
            let (gdi, gfx) = with(|l| (l.gdi, std::mem::take(&mut l.gfx))).unwrap_or((0, 0));
            if gdi != 0 && gfx != 0 {
                // SAFETY: the pair given to gdi_graphics_pipeline_init.
                unsafe {
                    ffi::gdi_graphics_pipeline_uninit(gdi as *mut c_void, gfx as *mut c_void)
                };
            }
        }
        "Microsoft::Windows::RDS::DisplayControl" => {
            with(|l| l.disp = 0);
        }
        _ => {}
    }
    emit(
        "channel",
        &[("name", jstr(&name)), ("connected", "false".into())],
    );
}

/// Adds the shared folder to the settings' device list as one drive.
fn add_drive(settings: *mut c_void, path: &str) -> bool {
    let Ok(cpath) = CString::new(path) else {
        return false;
    };
    let args = [c"Leyline".as_ptr(), cpath.as_ptr()];
    // SAFETY: FreeRDP copies the arguments; the collection takes the device.
    unsafe {
        let device = ffi::freerdp_device_new(ffi::RDPDR_DTYP_FILESYSTEM, 2, args.as_ptr());
        if device.is_null() {
            return false;
        }
        if ffi::freerdp_device_collection_add(settings, device) == 0 {
            ffi::freerdp_device_free(device);
            return false;
        }
    }
    true
}

/// The drive in the settings' device list, and the id that rdpdr gave it
/// (the first field of RDPDR_DEVICE).
fn drive_in_settings() -> Option<(*mut c_void, u32)> {
    let settings = with(|l| l.settings).unwrap_or(0);
    if settings == 0 {
        return None;
    }
    // SAFETY: live settings; the device stays in them until the switch.
    unsafe {
        let d = ffi::freerdp_device_collection_find(settings as *mut c_void, c"Leyline".as_ptr());
        (!d.is_null()).then(|| (d, *(d as *const u32)))
    }
}

// ---- the removed drive's stand-in ------------------------------------------

/// rdpdr's device manager, from the drive's entry points.
static DEVMAN: AtomicUsize = AtomicUsize::new(0);
/// FreeRDP's own `DeviceServiceEntry` of the drive.
static DRIVE_ENTRY: AtomicUsize = AtomicUsize::new(0);
/// Server requests that the stand-in answered.
static REFUSED: AtomicU32 = AtomicU32::new(0);

/// The add-in provider: FreeRDP's built-in table, except that the drive's
/// `DeviceServiceEntry` goes through [`drive_entry`].
unsafe extern "C" fn addin_provider(
    name: *const c_char,
    subsystem: *const c_char,
    kind: *const c_char,
    flags: ffi::DWORD,
) -> *const c_void {
    // SAFETY: FreeRDP's own lookup, with its arguments.
    let entry =
        unsafe { ffi::freerdp_channels_load_static_addin_entry(name, subsystem, kind, flags) };
    // SAFETY: FreeRDP passes NUL-terminated names or null.
    let is = |p: *const c_char, v: &CStr| !p.is_null() && unsafe { CStr::from_ptr(p) } == v;
    if !entry.is_null() && is(name, c"drive") && is(kind, c"DeviceServiceEntry") {
        DRIVE_ENTRY.store(entry as usize, Ordering::SeqCst);
        let ours: ffi::DeviceServiceEntry = drive_entry;
        return ours as *const c_void;
    }
    entry
}

/// Notes rdpdr's device manager, then runs FreeRDP's drive entry unchanged.
unsafe extern "C" fn drive_entry(ep: *mut ffi::DeviceServiceEntryPoints) -> u32 {
    // SAFETY: rdpdr passes live entry points; the real entry was stored
    // before this function was handed out.
    unsafe {
        DEVMAN.store((*ep).devman as usize, Ordering::SeqCst);
        let real: ffi::DeviceServiceEntry =
            std::mem::transmute(DRIVE_ENTRY.load(Ordering::SeqCst) as *const c_void);
        let rc = real(ep);
        emit(
            "drive_entry",
            &[("rc", jnum(rc)), ("devman", "true".into())],
        );
        rc
    }
}

/// Answers a request for the removed drive. A close succeeds (FreeRDP
/// closed the file already); everything else is access denied, with the
/// fields that MS-RDPEFS gives each reply (its device I/O responses), all
/// zero.
unsafe extern "C" fn stand_in_irp(_device: *mut ffi::Device, irp: *mut c_void) -> u32 {
    REFUSED.fetch_add(1, Ordering::SeqCst);
    // SAFETY: rdpdr passes a live IRP whose output stream holds the reply
    // header; the offsets come from the headers (build.rs).
    unsafe {
        let major = ffi::read_u32(irp, ffi::OFF_IRP_MAJOR);
        let output = ffi::read_ptr(irp, ffi::OFF_IRP_OUTPUT);
        let fields: usize = match major {
            ffi::IRP_MJ_CREATE => 5,                           // FileId, Information
            ffi::IRP_MJ_CLOSE | ffi::IRP_MJ_LOCK_CONTROL => 5, // padding
            ffi::IRP_MJ_DEVICE_CONTROL => 4,                   // OutputBufferLength
            _ => 5,                                            // Length, padding
        };
        if ffi::Stream_EnsureRemainingCapacity(output, fields) != 0 {
            let p = ffi::read_ptr(output, ffi::OFF_STREAM_POINTER) as *mut u8;
            std::ptr::write_bytes(p, 0, fields);
            ffi::write_ptr(
                output,
                ffi::OFF_STREAM_POINTER,
                p.add(fields) as *const c_void,
            );
        }
        let status = if major == ffi::IRP_MJ_CLOSE {
            0
        } else {
            ffi::STATUS_ACCESS_DENIED
        };
        *(irp.cast::<u8>().add(ffi::OFF_IRP_IO_STATUS as usize) as *mut u32) = status;
        emit(
            "removed_drive_request",
            &[("major", jnum(major)), ("status", jnum(status))],
        );
        let complete: ffi::IrpResponse =
            std::mem::transmute(ffi::read_ptr(irp, ffi::OFF_IRP_COMPLETE));
        complete(irp)
    }
}

unsafe extern "C" fn stand_in_free(device: *mut ffi::Device) -> u32 {
    // SAFETY: made by Box::into_raw in put_stand_in; rdpdr frees it once.
    drop(unsafe { Box::from_raw(device) });
    0
}

/// Puts the stand-in under the removed drive's id. Returns whether it is
/// in place.
fn put_stand_in(id: u32) -> bool {
    let devman = DEVMAN.load(Ordering::SeqCst) as *mut ffi::Devman;
    if devman.is_null() {
        return false;
    }
    let device = Box::into_raw(Box::new(ffi::Device {
        id,
        kind: ffi::RDPDR_DTYP_FILESYSTEM,
        name: c"Leyline".as_ptr(),
        data: std::ptr::null_mut(),
        custom_component_request: std::ptr::null(),
        irp_request: Some(stand_in_irp),
        init: std::ptr::null(),
        free: Some(stand_in_free),
    }));
    // The key is the id itself, as devman_register_device stores it.
    let key = id as usize as *const c_void;
    // SAFETY: the live device manager of this session's rdpdr.
    unsafe {
        let devices = (*devman).devices;
        if ffi::ListDictionary_Contains(devices, key) != 0 {
            drop(Box::from_raw(device));
            return false;
        }
        if ffi::ListDictionary_Add(devices, key, device.cast()) == 0 {
            drop(Box::from_raw(device));
            return false;
        }
    }
    true
}

/// Requests for the removed drive that the stand-in answered.
pub fn refused_drive_requests() -> u32 {
    REFUSED.load(Ordering::SeqCst)
}

/// The redirection switch. One way: the helper never turns it back on in
/// this session; a person opens a new connection for that.
pub fn redirection_off() {
    let was_on = with(|l| std::mem::replace(&mut l.redirection_on, false)).unwrap_or(false);
    let clipboard = clip::off();
    let drive = drive_in_settings();
    let (ctx, ext, settings) =
        with(|l| (l.rdpdr, l.extension.take(), l.settings)).unwrap_or((0, None, 0));
    let mut drive_rc: i64 = -1;
    let mut stand_in = false;
    let mut left_settings = false;
    if let Some((d, id)) = drive {
        if ctx != 0 {
            // SAFETY: a live RdpdrClientContext and the id it gave us.
            unsafe {
                let f = ffi::read_ptr(ctx as *const c_void, ffi::OFF_RDPDR_UNREGISTER_DEVICE);
                if !f.is_null() {
                    let unregister: ffi::RdpdrUnregisterDevice = std::mem::transmute(f);
                    drive_rc = i64::from(unregister(ctx as *mut c_void, 1, &id));
                }
            }
            if drive_rc == 0 {
                stand_in = put_stand_in(id);
            }
        }
        // Out of the settings, so that a reconnection does not announce it
        // again. The device is not freed: rdpdr may still point at it.
        // SAFETY: live settings and the device found in them.
        left_settings =
            unsafe { ffi::freerdp_device_collection_del(settings as *mut c_void, d) } != 0;
    }
    let released = ext.map_or(-1, release);
    emit(
        "redirection_off",
        &[
            ("was_on", (if was_on { "true" } else { "false" }).into()),
            (
                "clipboard",
                (if clipboard { "true" } else { "false" }).into(),
            ),
            ("drive_removed_rc", jnum(drive_rc)),
            ("stand_in", (if stand_in { "true" } else { "false" }).into()),
            (
                "drive_left_settings",
                (if left_settings { "true" } else { "false" }).into(),
            ),
            (
                "extension_released",
                (if released == 0 { "true" } else { "false" }).into(),
            ),
        ],
    );
}

/// Releases a consumed extension: the kernel refuses every new open under
/// the folder from then on.
fn release(handle: i64) -> c_int {
    // SAFETY: the handle that sandbox_extension_consume returned.
    unsafe { ffi::sandbox_extension_release(handle) }
}

pub fn redirection_on() -> bool {
    with(|l| l.redirection_on).unwrap_or(false)
}

/// Asks the server for a new desktop size (display control).
pub fn resize(width: u32, height: u32, scale: u32) -> Result<(), String> {
    let ctx = with(|l| l.disp).unwrap_or(0);
    if ctx == 0 {
        return Err("no display control channel".into());
    }
    let mut m = ffi::MonitorLayout {
        flags: ffi::DISPLAY_CONTROL_MONITOR_PRIMARY,
        width: width & !1,
        height,
        physical_width: 0,
        physical_height: 0,
        desktop_scale: scale,
        device_scale: if scale >= 200 {
            180
        } else if scale >= 140 {
            140
        } else {
            100
        },
        ..Default::default()
    };
    // SAFETY: a live DispClientContext; one monitor.
    let rc = unsafe {
        let f = ffi::read_ptr(ctx as *const c_void, ffi::OFF_DISP_SEND_MONITOR_LAYOUT);
        if f.is_null() {
            return Err("SendMonitorLayout is not set".into());
        }
        let send: ffi::DispSendMonitorLayout = std::mem::transmute(f);
        send(ctx as *mut c_void, 1, &mut m)
    };
    if rc == 0 {
        Ok(())
    } else {
        Err(format!("SendMonitorLayout: {rc}"))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    unsafe extern "C" {
        // libsystem_sandbox, as the app issues it (RDPSession.swift).
        fn sandbox_extension_issue_file(
            cls: *const c_char,
            path: *const c_char,
            flags: u32,
        ) -> *mut c_char;
    }

    /// A token for `path` in the class that helper.sb names. The test
    /// process is not sandboxed, so it may issue one like the app does.
    fn issue(path: &str) -> Vec<u8> {
        let p = CString::new(path).unwrap();
        // SAFETY: two NUL-terminated strings; the result is malloc'ed.
        unsafe {
            let t = sandbox_extension_issue_file(c"leyline.rdp.drive".as_ptr(), p.as_ptr(), 0);
            assert!(!t.is_null(), "sandbox_extension_issue_file failed");
            let v = CStr::from_ptr(t).to_bytes().to_vec();
            ffi::free(t.cast());
            v
        }
    }

    // The only test that uses LIVE.
    #[test]
    fn the_drive_token_is_consumed_into_a_handle_and_kept_nowhere() {
        let dir = std::fs::canonicalize(std::env::temp_dir()).unwrap();
        let path = dir.to_str().unwrap().to_owned();
        set_plan(Plan {
            drive: Some(path.clone()),
            ..Plan::default()
        });
        let token = issue(&path);
        consume_extension(Some(Secret::for_test(&token))).unwrap();
        // Only the handle stays. The plan has no field for the token, and
        // consume_extension took the only copy by value.
        let (h, drive) = with(|l| (l.extension, l.plan.drive.clone())).unwrap();
        let h = h.expect("the handle of the consumed extension");
        assert_eq!(drive.as_deref(), Some(path.as_str()));
        // The switch takes the handle and releases it once; nothing is
        // left to release or consume after it.
        let taken = with(|l| l.extension.take()).flatten();
        assert_eq!(taken, Some(h));
        assert_eq!(release(h), 0);
        assert_eq!(with(|l| l.extension).flatten(), None);
        // A token that the kernel refuses is an error, and is wiped too.
        assert!(consume_extension(Some(Secret::for_test(b"not-a-token"))).is_err());
        assert_eq!(with(|l| l.extension).flatten(), None);
        // No drive, no token: nothing to do.
        assert!(consume_extension(None).is_ok());
        *LIVE.lock().unwrap() = None;
    }
}
