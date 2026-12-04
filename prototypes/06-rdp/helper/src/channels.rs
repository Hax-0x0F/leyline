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
//! allows files only under such an extension. The redirection switch
//! removes the device from the session (`RdpdrUnregisterDevice`, which also
//! closes FreeRDP's open files of it) and releases the extension, after
//! which the kernel refuses every new open under the folder.
use std::ffi::{CStr, CString, c_char, c_int, c_void};
use std::os::fd::RawFd;
use std::sync::Mutex;

use crate::clip;
use crate::event::{emit, jnum, jstr};
use crate::ffi;

/// What the session loads. Set before `freerdp_connect`.
#[derive(Clone, Default)]
pub struct Plan {
    pub clipboard: bool,
    /// The shared folder (a real path) and its Seatbelt extension token.
    pub drive: Option<(String, CString)>,
    pub gfx: bool,
    pub disp: bool,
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
/// before FreeRDP connects.
pub fn consume_extension() -> Result<(), String> {
    let token = with(|l| l.plan.drive.as_ref().map(|d| d.1.clone())).flatten();
    let Some(token) = token else {
        return Ok(());
    };
    // SAFETY: a NUL-terminated token from the app.
    let h = unsafe { ffi::sandbox_extension_consume(token.as_ptr()) };
    if h < 0 {
        return Err("the shared folder's sandbox extension was refused".into());
    }
    with(|l| l.extension = Some(h));
    emit("drive_extension", &[("consumed", "true".into())]);
    Ok(())
}

fn load(channels: *mut c_void, settings: *mut c_void, name: &CStr) -> bool {
    // SAFETY: FreeRDP's add-in lookup and loader, with live objects.
    unsafe {
        let entry = ffi::freerdp_load_channel_addin_entry(
            name.as_ptr(),
            std::ptr::null(),
            std::ptr::null(),
            ffi::ADDIN_CHANNEL_STATIC | ffi::ADDIN_CHANNEL_ENTRYEX,
        );
        !entry.is_null()
            && ffi::freerdp_channels_client_load_ex(channels, settings, entry, settings) == 0
    }
}

/// `instance->LoadChannels`.
pub unsafe extern "C" fn load_channels(instance: *mut c_void) -> ffi::BOOL {
    // freerdp_client_context_new registers the built-in channels; the
    // helper uses freerdp_new, so it does it here. Without it, FreeRDP
    // looks for channel plugins as files, which the sandbox refuses.
    // SAFETY: FreeRDP's own lookup function.
    unsafe {
        ffi::freerdp_register_addin_provider(ffi::freerdp_channels_load_static_addin_entry, 0)
    };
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
    if let Some((path, _)) = &plan.drive {
        // The drive goes into the settings' device list, which rdpdr reads
        // when the server is ready. A device registered earlier through
        // RdpdrRegisterDevice was freed when rdpdr started, and the
        // server's next request for it ended the whole session.
        with(|l| l.settings = settings as usize);
        ok &= add_drive(settings, path);
        ok &= load(channels, settings, c"rdpdr");
        loaded.push("rdpdr");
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

/// The id that rdpdr gave the drive: the first field of RDPDR_DEVICE.
fn drive_id() -> Option<u32> {
    let settings = with(|l| l.settings).unwrap_or(0);
    if settings == 0 {
        return None;
    }
    // SAFETY: live settings; the device stays in them for the session.
    unsafe {
        let d = ffi::freerdp_device_collection_find(settings as *mut c_void, c"Leyline".as_ptr());
        (!d.is_null()).then(|| *(d as *const u32))
    }
}

/// The redirection switch. One way: the helper never turns it back on in
/// this session; a person opens a new connection for that.
pub fn redirection_off() {
    let was_on = with(|l| std::mem::replace(&mut l.redirection_on, false)).unwrap_or(false);
    let clipboard = clip::off();
    let id = drive_id();
    let (ctx, ext) = with(|l| (l.rdpdr, l.extension.take())).unwrap_or((0, None));
    let mut drive_rc: i64 = -1;
    if let (true, Some(id)) = (ctx != 0, id) {
        // SAFETY: a live RdpdrClientContext and the id it gave us.
        unsafe {
            let f = ffi::read_ptr(ctx as *const c_void, ffi::OFF_RDPDR_UNREGISTER_DEVICE);
            if !f.is_null() {
                let unregister: ffi::RdpdrUnregisterDevice = std::mem::transmute(f);
                drive_rc = i64::from(unregister(ctx as *mut c_void, 1, &id));
            }
        }
    }
    let mut released: c_int = -1;
    if let Some(h) = ext {
        // SAFETY: the handle that sandbox_extension_consume returned.
        released = unsafe { ffi::sandbox_extension_release(h) };
    }
    emit(
        "redirection_off",
        &[
            ("was_on", (if was_on { "true" } else { "false" }).into()),
            (
                "clipboard",
                (if clipboard { "true" } else { "false" }).into(),
            ),
            ("drive_removed_rc", jnum(drive_rc)),
            (
                "extension_released",
                (if released == 0 { "true" } else { "false" }).into(),
            ),
        ],
    );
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
