//! The clipboard (cliprdr), between the app and the server.
//!
//! The helper never touches the Mac's pasteboard: the sandbox denies it.
//! The app owns the local clipboard and talks to the helper in commands
//! and events, with data in Base64 and each format already in its RDP form
//! (UTF-16 text, CF_HTML, a DIB, a FileGroupDescriptorW). Files never pass
//! as paths: the app sends a descriptor for each file over the descriptor
//! socket (`fdpass`), read-only to upload and write-only to download, so
//! the sandbox opens no path for a transfer.
//!
//! After the redirection switch (`off`), nothing passes in either
//! direction: the server gets an empty format list, every data and file
//! request is refused, the server's later format lists are answered and
//! dropped, and a copy in progress stops. FreeRDP cannot close a static
//! channel in a running session, so the channel itself stays open.
use std::collections::VecDeque;
use std::ffi::{CStr, CString, c_int, c_void};
use std::os::fd::RawFd;
use std::sync::Mutex;

use crate::b64;
use crate::event::{emit, jnum, jstr};
use crate::fdpass;
use crate::ffi::{self, CliprdrClientContext as Ctx, CliprdrHeader};

const CF_DIB: u32 = 8;
const CF_UNICODETEXT: u32 = 13;
/// Registered formats get ids of our choosing at or above 0xC000.
const ID_HTML: u32 = 0xC001;
const ID_FILES: u32 = 0xC002;
const FD_SIZE: usize = 592;
const CHUNK: u32 = 1 << 20;
const UPLOAD_CACHE: usize = 16;
/// How long the helper waits for a descriptor from the app.
const FD_TIMEOUT_MS: i32 = 10_000;

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum Kind {
    Text,
    Html,
    Dib,
    Files,
}

impl Kind {
    pub fn name(self) -> &'static str {
        match self {
            Kind::Text => "text",
            Kind::Html => "html",
            Kind::Dib => "dib",
            Kind::Files => "files",
        }
    }
    pub fn parse(s: &str) -> Option<Kind> {
        match s {
            "text" => Some(Kind::Text),
            "html" => Some(Kind::Html),
            "dib" => Some(Kind::Dib),
            "files" => Some(Kind::Files),
            _ => None,
        }
    }
    fn local_id(self) -> u32 {
        match self {
            Kind::Text => CF_UNICODETEXT,
            Kind::Html => ID_HTML,
            Kind::Dib => CF_DIB,
            Kind::Files => ID_FILES,
        }
    }
    fn registered_name(self) -> Option<&'static CStr> {
        match self {
            Kind::Html => Some(c"HTML Format"),
            Kind::Files => Some(c"FileGroupDescriptorW"),
            _ => None,
        }
    }
}

/// One entry of a FileGroupDescriptorW.
#[derive(Clone, Debug, PartialEq)]
pub struct FileDesc {
    pub name: String,
    pub dir: bool,
    pub size: u64,
}

/// Parses a FileGroupDescriptorW ([MS-RDPECLIP] 2.2.5.2.3.1). Names keep
/// their `\` separators; the app checks them before it creates anything.
pub fn parse_fgd(data: &[u8]) -> Result<Vec<FileDesc>, String> {
    let count = u32::from_le_bytes(data.get(0..4).ok_or("short")?.try_into().unwrap()) as usize;
    if count > 100_000 || data.len() < 4 + count * FD_SIZE {
        return Err(format!(
            "{count} entries do not fit in {} bytes",
            data.len()
        ));
    }
    let mut out = Vec::with_capacity(count);
    for i in 0..count {
        let d = &data[4 + i * FD_SIZE..4 + (i + 1) * FD_SIZE];
        let u = |o: usize| u32::from_le_bytes(d[o..o + 4].try_into().unwrap());
        let attrs = u(36);
        let size = (u64::from(u(64)) << 32) | u64::from(u(68));
        let units: Vec<u16> = d[72..72 + 520]
            .chunks(2)
            .map(|c| u16::from_le_bytes([c[0], c[1]]))
            .take_while(|&c| c != 0)
            .collect();
        let name = String::from_utf16(&units).map_err(|_| "a name is not UTF-16")?;
        if name.is_empty() {
            return Err("an empty name".into());
        }
        out.push(FileDesc {
            name,
            dir: attrs & 0x10 != 0,
            size,
        });
    }
    Ok(out)
}

struct Download {
    files: Vec<FileDesc>,
    index: usize,
    pos: u64,
    fd: Option<RawFd>,
    done: usize,
    total: u64,
    /// The one File Contents Request without a response: its stream id
    /// and the bytes it asked for. A response for any other stream is
    /// dropped, and no response writes more than was asked.
    pending: Option<(u32, u32)>,
}

struct Clip {
    ctx: usize,
    fd_sock: Option<RawFd>,
    on: bool,
    remote: Vec<(u32, Kind)>,
    server_request: Option<Kind>,
    paste: Option<Kind>,
    uploads: VecDeque<(u32, RawFd)>,
    download: Option<Download>,
    stream: u32,
    tag: u32,
    ignored: u32,
    /// The server sent Monitor Ready on this channel.
    ready: bool,
}

static CLIP: Mutex<Option<Clip>> = Mutex::new(None);

/// The formats of the local clipboard that the app offered last. It
/// outlives the channel, so the Monitor Ready of a reconnection announces
/// them again; the redirection switch empties it.
static OFFER: Mutex<Vec<Kind>> = Mutex::new(Vec::new());

fn offer() -> std::sync::MutexGuard<'static, Vec<Kind>> {
    OFFER.lock().unwrap_or_else(|e| e.into_inner())
}

fn with<R>(f: impl FnOnce(&mut Clip) -> R) -> Option<R> {
    let mut g = CLIP.lock().unwrap_or_else(|e| e.into_inner());
    g.as_mut().map(f)
}

fn ctx() -> Option<*mut Ctx> {
    with(|c| c.ctx as *mut Ctx).filter(|p| !p.is_null())
}

fn close(fd: RawFd) {
    // SAFETY: a descriptor the helper owns.
    unsafe { libc_close(fd) };
}

unsafe extern "C" {
    #[link_name = "close"]
    fn libc_close(fd: c_int) -> c_int;
    fn pread(fd: c_int, buf: *mut c_void, n: usize, off: i64) -> isize;
    fn pwrite(fd: c_int, buf: *const c_void, n: usize, off: i64) -> isize;
    fn lseek(fd: c_int, off: i64, whence: c_int) -> i64;
}

fn header(ok: bool, len: u32) -> CliprdrHeader {
    CliprdrHeader {
        msg_type: 0,
        msg_flags: if ok {
            ffi::CB_RESPONSE_OK as u16
        } else {
            ffi::CB_RESPONSE_FAIL as u16
        },
        data_len: len,
    }
}

/// Called when FreeRDP reports the cliprdr channel connected.
pub fn connected(iface: *mut c_void, fd_sock: Option<RawFd>, on: bool) {
    let c = iface as *mut Ctx;
    // SAFETY: FreeRDP passes a live CliprdrClientContext for this channel.
    unsafe {
        (*c).ServerCapabilities = Some(server_capabilities);
        (*c).MonitorReady = Some(monitor_ready);
        (*c).TempDirectory = Some(ignore);
        (*c).ServerFormatList = Some(server_format_list);
        (*c).ServerFormatListResponse = Some(server_format_list_response);
        (*c).ServerLockClipboardData = Some(ignore);
        (*c).ServerUnlockClipboardData = Some(ignore);
        (*c).ServerFormatDataRequest = Some(server_format_data_request);
        (*c).ServerFormatDataResponse = Some(server_format_data_response);
        (*c).ServerFileContentsRequest = Some(server_file_contents_request);
        (*c).ServerFileContentsResponse = Some(server_file_contents_response);
    }
    *CLIP.lock().unwrap_or_else(|e| e.into_inner()) = Some(Clip {
        ctx: c as usize,
        fd_sock,
        on,
        remote: Vec::new(),
        server_request: None,
        paste: None,
        uploads: VecDeque::new(),
        download: None,
        stream: 0,
        tag: 0x434C_0000,
        ignored: 0,
        ready: false,
    });
    emit(
        "channel",
        &[("name", jstr("cliprdr")), ("connected", "true".into())],
    );
}

pub fn disconnected() {
    let old = CLIP.lock().unwrap_or_else(|e| e.into_inner()).take();
    if let Some(mut c) = old {
        if let Some(d) = c.download.take() {
            if let Some(fd) = d.fd {
                close(fd);
            }
            emit(
                "clip_files_done",
                &[("result", jstr("disconnected")), ("files", jnum(d.done))],
            );
        }
        for (_, fd) in c.uploads.drain(..) {
            close(fd);
        }
    }
}

unsafe extern "C" fn ignore(_c: *mut Ctx, _p: *const c_void) -> u32 {
    0
}

unsafe extern "C" fn server_capabilities(
    _c: *mut Ctx,
    caps: *const ffi::CliprdrCapabilities,
) -> u32 {
    // SAFETY: FreeRDP passes the parsed capabilities; each set starts with
    // its type and length.
    let flags = unsafe {
        let caps = &*caps;
        let mut p = caps.sets as *const u8;
        let mut flags = 0;
        for _ in 0..caps.count {
            let set = &*(p as *const ffi::CliprdrCapabilitySet);
            if u32::from(set.kind) == ffi::CB_CAPSTYPE_GENERAL {
                flags = (*(p as *const ffi::CliprdrGeneralCapabilitySet)).general_flags;
            }
            p = p.add(set.length.max(4) as usize);
        }
        flags
    };
    emit("clip_server_caps", &[("flags", jnum(flags))]);
    0
}

unsafe extern "C" fn monitor_ready(c: *mut Ctx, _p: *const ffi::CliprdrHeaderOnly) -> u32 {
    let mut set = ffi::CliprdrGeneralCapabilitySet {
        kind: ffi::CB_CAPSTYPE_GENERAL as u16,
        length: ffi::CB_CAPSTYPE_GENERAL_LEN as u16,
        version: ffi::CB_CAPS_VERSION_2,
        general_flags: ffi::CB_USE_LONG_FORMAT_NAMES
            | ffi::CB_STREAM_FILECLIP_ENABLED
            | ffi::CB_FILECLIP_NO_FILE_PATHS
            | ffi::CB_HUGE_FILE_SUPPORT_ENABLED,
    };
    let caps = ffi::CliprdrCapabilities {
        common: header(true, 0),
        count: 1,
        sets: (&mut set as *mut ffi::CliprdrGeneralCapabilitySet).cast(),
    };
    // SAFETY: a live context; the capabilities live during the call.
    let rc = unsafe { (*c).ClientCapabilities.map_or(1, |f| f(c, &caps)) };
    // The client's first Format List follows Monitor Ready ([MS-RDPECLIP]
    // 1.3.2, the initialisation sequence). It announces what the app
    // offered so far: Windows starts rdpclip, which sends Monitor Ready,
    // seconds after the session connects, and an empty list here replaced
    // an earlier offer
    // (docs/findings/rdp.md#a-clipboard-offer-before-monitor-ready-is-lost).
    let on = with(|s| {
        s.ready = true;
        s.on
    })
    .unwrap_or(false);
    let kinds = if on { offer().clone() } else { Vec::new() };
    let rc2 = send_format_list(c, &kinds);
    emit(
        "clip_ready",
        &[
            ("caps_sent", jnum(rc)),
            ("format_list_sent", jnum(rc2)),
            ("formats", jnum(kinds.len())),
        ],
    );
    0
}

fn send_format_list(c: *mut Ctx, kinds: &[Kind]) -> u32 {
    let names: Vec<Option<CString>> = kinds
        .iter()
        .map(|k| k.registered_name().map(CStr::to_owned))
        .collect();
    let mut formats: Vec<ffi::CliprdrFormat> = kinds
        .iter()
        .zip(&names)
        .map(|(k, n)| ffi::CliprdrFormat {
            id: k.local_id(),
            name: n
                .as_ref()
                .map_or(std::ptr::null_mut(), |n| n.as_ptr().cast_mut()),
        })
        .collect();
    // A Format List carries no response flags; FreeRDP warns about them.
    let list = ffi::CliprdrFormatList {
        common: CliprdrHeader {
            msg_type: 0,
            msg_flags: 0,
            data_len: 0,
        },
        count: formats.len() as u32,
        formats: if formats.is_empty() {
            std::ptr::null_mut()
        } else {
            formats.as_mut_ptr()
        },
    };
    // SAFETY: a live context; the list and its names live during the call.
    unsafe { (*c).ClientFormatList.map_or(1, |f| f(c, &list)) }
}

unsafe extern "C" fn server_format_list(c: *mut Ctx, list: *const ffi::CliprdrFormatList) -> u32 {
    // The protocol needs an answer either way.
    let ok = ffi::CliprdrHeaderOnly {
        common: header(true, 0),
    };
    // SAFETY: a live context.
    unsafe { (*c).ClientFormatListResponse.map(|f| f(c, &ok)) };
    let mut kinds = Vec::new();
    // SAFETY: FreeRDP passes `count` formats with optional names.
    unsafe {
        let list = &*list;
        for i in 0..list.count as usize {
            let f = &*list.formats.add(i);
            let name = if f.name.is_null() {
                String::new()
            } else {
                CStr::from_ptr(f.name).to_string_lossy().into_owned()
            };
            let kind = match (f.id, name.as_str()) {
                (CF_UNICODETEXT, _) => Some(Kind::Text),
                (CF_DIB, _) => Some(Kind::Dib),
                (_, "HTML Format") => Some(Kind::Html),
                (_, "FileGroupDescriptorW") => Some(Kind::Files),
                _ => None,
            };
            if let Some(k) = kind {
                kinds.push((f.id, k));
            }
        }
    }
    let on = with(|s| {
        if s.on {
            s.remote = kinds.clone();
        } else {
            s.ignored += 1;
        }
        s.on
    })
    .unwrap_or(false);
    if on {
        let list: Vec<String> = kinds.iter().map(|(_, k)| jstr(k.name())).collect();
        emit(
            "clip_remote_formats",
            &[("formats", format!("[{}]", list.join(",")))],
        );
    } else {
        emit("clip_ignored", &[("what", jstr("server_format_list"))]);
    }
    0
}

unsafe extern "C" fn server_format_list_response(
    _c: *mut Ctx,
    r: *const ffi::CliprdrHeaderOnly,
) -> u32 {
    // SAFETY: FreeRDP passes the header.
    let ok = unsafe { (*r).common.msg_flags } as u32 & ffi::CB_RESPONSE_OK != 0;
    emit(
        "clip_format_list_response",
        &[("ok", (if ok { "true" } else { "false" }).into())],
    );
    0
}

fn respond_data(c: *mut Ctx, data: Option<&[u8]>) -> u32 {
    let r = ffi::CliprdrFormatDataResponse {
        common: header(data.is_some(), data.map_or(0, |d| d.len() as u32)),
        data: data.map_or(std::ptr::null(), <[u8]>::as_ptr),
    };
    // SAFETY: a live context; the data lives during the call.
    unsafe { (*c).ClientFormatDataResponse.map_or(1, |f| f(c, &r)) }
}

unsafe extern "C" fn server_format_data_request(
    c: *mut Ctx,
    req: *const ffi::CliprdrFormatDataRequest,
) -> u32 {
    // SAFETY: FreeRDP passes the request.
    let id = unsafe { (*req).format };
    let kind = [Kind::Text, Kind::Html, Kind::Dib, Kind::Files]
        .into_iter()
        .find(|k| k.local_id() == id);
    let on = with(|s| {
        if s.on && kind.is_some() {
            s.server_request = kind;
        } else if !s.on {
            s.ignored += 1;
        }
        s.on
    })
    .unwrap_or(false);
    match kind {
        Some(k) if on => emit("clip_request", &[("format", jstr(k.name()))]),
        _ => {
            emit(
                "clip_refused",
                &[
                    ("what", jstr("server_data_request")),
                    ("format", jnum(id)),
                    ("redirection", (if on { "true" } else { "false" }).into()),
                ],
            );
            respond_data(c, None);
        }
    }
    0
}

unsafe extern "C" fn server_format_data_response(
    _c: *mut Ctx,
    r: *const ffi::CliprdrFormatDataResponse,
) -> u32 {
    // SAFETY: FreeRDP passes `data_len` bytes.
    let (ok, data) = unsafe {
        let r = &*r;
        let ok = u32::from(r.common.msg_flags) & ffi::CB_RESPONSE_OK != 0;
        let data = if ok && !r.data.is_null() {
            std::slice::from_raw_parts(r.data, r.common.data_len as usize).to_vec()
        } else {
            Vec::new()
        };
        (ok, data)
    };
    let (on, kind) = with(|s| (s.on, s.paste.take())).unwrap_or((false, None));
    let Some(kind) = kind else {
        return 0;
    };
    if !on {
        emit("clip_ignored", &[("what", jstr("server_data_response"))]);
        return 0;
    }
    if kind == Kind::Files && ok {
        match parse_fgd(&data) {
            Ok(files) => start_download(files),
            Err(e) => emit(
                "clip_files_done",
                &[("result", jstr("bad_descriptor")), ("detail", jstr(&e))],
            ),
        }
        return 0;
    }
    emit(
        "clip_data",
        &[
            ("format", jstr(kind.name())),
            ("ok", (if ok { "true" } else { "false" }).into()),
            ("data", jstr(&b64::encode(&data))),
        ],
    );
    0
}

fn next_tag() -> u32 {
    with(|s| {
        s.tag = s.tag.wrapping_add(1);
        s.tag
    })
    .unwrap_or(0)
}

/// Asks the app for a descriptor of file `index` and waits for it.
fn ask_fd(index: usize, mode: &str) -> Result<RawFd, String> {
    let sock = with(|s| s.fd_sock)
        .flatten()
        .ok_or("no descriptor socket")?;
    let tag = next_tag();
    emit(
        "clip_file_needed",
        &[
            ("index", jnum(index)),
            ("mode", jstr(mode)),
            ("tag", jnum(tag)),
        ],
    );
    fdpass::recv(sock, tag, FD_TIMEOUT_MS)
}

fn start_download(files: Vec<FileDesc>) {
    let list: Vec<String> = files
        .iter()
        .enumerate()
        .map(|(i, f)| {
            format!(
                "{{\"index\":{i},\"name\":{},\"dir\":{},\"size\":{}}}",
                jstr(&f.name),
                f.dir,
                f.size
            )
        })
        .collect();
    emit(
        "clip_file_list",
        &[("files", format!("[{}]", list.join(",")))],
    );
    with(|s| {
        s.download = Some(Download {
            files,
            index: 0,
            pos: 0,
            fd: None,
            done: 0,
            total: 0,
            pending: None,
        })
    });
    next_file();
}

/// Ends the download, telling the app why.
fn end_download(result: &str) {
    let d = with(|s| s.download.take()).flatten();
    if let Some(d) = d {
        if let Some(fd) = d.fd {
            close(fd);
        }
        emit(
            "clip_files_done",
            &[
                ("result", jstr(result)),
                ("files", jnum(d.done)),
                ("of", jnum(d.files.iter().filter(|f| !f.dir).count())),
                ("bytes", jnum(d.total)),
            ],
        );
    }
}

/// Moves to the next file that needs bytes and asks the server for them.
fn next_file() {
    loop {
        enum Step {
            Done,
            Skip,
            NeedFd(usize),
            Request(usize, u64, u32),
            Finished(usize, u64),
        }
        let step = with(|s| {
            let Some(d) = s.download.as_mut() else {
                return Step::Done;
            };
            let Some(f) = d.files.get(d.index) else {
                return Step::Done;
            };
            if f.dir {
                d.index += 1;
                return Step::Skip;
            }
            if d.fd.is_none() {
                return Step::NeedFd(d.index);
            }
            if d.pos >= f.size {
                return Step::Finished(d.index, d.pos);
            }
            let left = f.size - d.pos;
            Step::Request(d.index, d.pos, left.min(u64::from(CHUNK)) as u32)
        })
        .unwrap_or(Step::Done);
        match step {
            Step::Done => {
                let has = with(|s| s.download.is_some()).unwrap_or(false);
                if has {
                    end_download("complete");
                }
                return;
            }
            Step::Skip => continue,
            Step::NeedFd(i) => match ask_fd(i, "write") {
                Ok(fd) => {
                    with(|s| {
                        if let Some(d) = s.download.as_mut() {
                            d.fd = Some(fd);
                            d.pos = 0;
                        } else {
                            close(fd);
                        }
                    });
                }
                Err(e) => {
                    emit("error", &[("what", jstr(&e))]);
                    end_download("no_descriptor");
                    return;
                }
            },
            Step::Finished(i, bytes) => {
                with(|s| {
                    if let Some(d) = s.download.as_mut() {
                        if let Some(fd) = d.fd.take() {
                            close(fd);
                        }
                        d.done += 1;
                        d.index += 1;
                    }
                });
                emit(
                    "clip_file_done",
                    &[("index", jnum(i)), ("bytes", jnum(bytes))],
                );
            }
            Step::Request(i, pos, n) => {
                let Some(c) = ctx() else { return };
                let stream = with(|s| {
                    s.stream = s.stream.wrapping_add(1);
                    if let Some(d) = s.download.as_mut() {
                        d.pending = Some((s.stream, n));
                    }
                    s.stream
                })
                .unwrap_or(1);
                let req = ffi::CliprdrFileContentsRequest {
                    common: header(true, 0),
                    stream_id: stream,
                    list_index: i as u32,
                    flags: ffi::FILECONTENTS_RANGE,
                    position_low: pos as u32,
                    position_high: (pos >> 32) as u32,
                    cb_requested: n,
                    have_clip_data_id: 0,
                    clip_data_id: 0,
                };
                // SAFETY: a live context.
                let rc = unsafe { (*c).ClientFileContentsRequest.map_or(1, |f| f(c, &req)) };
                if rc != 0 {
                    end_download("send_failed");
                }
                return;
            }
        }
    }
}

unsafe extern "C" fn server_file_contents_response(
    _c: *mut Ctx,
    r: *const ffi::CliprdrFileContentsResponse,
) -> u32 {
    // SAFETY: FreeRDP passes `cb_requested` bytes.
    let (ok, stream, data) = unsafe {
        let r = &*r;
        let ok = u32::from(r.common.msg_flags) & ffi::CB_RESPONSE_OK != 0;
        let data = if ok && !r.data.is_null() {
            std::slice::from_raw_parts(r.data, r.cb_requested as usize)
        } else {
            &[][..]
        };
        (ok, r.stream_id, data)
    };
    // Only the outstanding request's response counts. Any other, a late
    // one or one the server made up, is dropped and the download waits.
    let state = with(|s| {
        let on = s.on;
        let d = s.download.as_mut()?;
        let fd = d.fd?;
        let (_, asked) = d.pending.filter(|p| p.0 == stream)?;
        d.pending = None;
        Some((on, fd, d.pos, asked))
    })
    .flatten();
    let Some((on, fd, pos, asked)) = state else {
        emit("clip_response_dropped", &[("stream", jnum(stream))]);
        return 0;
    };
    if !on {
        return 0;
    }
    // A server that sends more than it was asked for does not write past
    // the range, or past the file's size, which the request kept to.
    let data = &data[..data.len().min(asked as usize)];
    if !ok || data.is_empty() {
        end_download(if ok { "short" } else { "refused" });
        return 0;
    }
    // SAFETY: a descriptor from the app and a live buffer.
    let n = unsafe { pwrite(fd, data.as_ptr().cast(), data.len(), pos as i64) };
    if n != data.len() as isize {
        end_download("write_failed");
        return 0;
    }
    with(|s| {
        if let Some(d) = s.download.as_mut() {
            d.pos += data.len() as u64;
            d.total += data.len() as u64;
        }
    });
    next_file();
    0
}

fn respond_file(c: *mut Ctx, stream: u32, data: Option<&[u8]>) {
    let r = ffi::CliprdrFileContentsResponse {
        common: header(data.is_some(), 4 + data.map_or(0, |d| d.len() as u32)),
        stream_id: stream,
        cb_requested: data.map_or(0, |d| d.len() as u32),
        data: data.map_or(std::ptr::null(), <[u8]>::as_ptr),
    };
    // SAFETY: a live context; the data lives during the call.
    unsafe { (*c).ClientFileContentsResponse.map(|f| f(c, &r)) };
}

/// The descriptor for an uploaded file, from the cache or from the app.
fn upload_fd(index: u32) -> Result<RawFd, String> {
    if let Some(fd) = with(|s| s.uploads.iter().find(|(i, _)| *i == index).map(|x| x.1)).flatten() {
        return Ok(fd);
    }
    let fd = ask_fd(index as usize, "read")?;
    with(|s| {
        if s.uploads.len() >= UPLOAD_CACHE
            && let Some((_, old)) = s.uploads.pop_front()
        {
            close(old);
        }
        s.uploads.push_back((index, fd));
    });
    Ok(fd)
}

unsafe extern "C" fn server_file_contents_request(
    c: *mut Ctx,
    req: *const ffi::CliprdrFileContentsRequest,
) -> u32 {
    // SAFETY: FreeRDP passes the request.
    let req = unsafe { &*req };
    let on = with(|s| {
        if !s.on {
            s.ignored += 1;
        }
        s.on
    })
    .unwrap_or(false);
    if !on {
        emit(
            "clip_refused",
            &[
                ("what", jstr("server_file_request")),
                ("index", jnum(req.list_index)),
                ("redirection", "false".into()),
            ],
        );
        respond_file(c, req.stream_id, None);
        return 0;
    }
    let fd = match upload_fd(req.list_index) {
        Ok(fd) => fd,
        Err(e) => {
            emit("error", &[("what", jstr(&e))]);
            respond_file(c, req.stream_id, None);
            return 0;
        }
    };
    if req.flags & ffi::FILECONTENTS_SIZE != 0 {
        // SAFETY: a descriptor from the app.
        let size = unsafe { lseek(fd, 0, 2) };
        if size < 0 {
            respond_file(c, req.stream_id, None);
        } else {
            respond_file(c, req.stream_id, Some(&(size as u64).to_le_bytes()));
        }
        return 0;
    }
    let pos = (u64::from(req.position_high) << 32) | u64::from(req.position_low);
    let mut buf = vec![0u8; req.cb_requested.min(16 << 20) as usize];
    // SAFETY: a descriptor from the app and a buffer of that size.
    let n = unsafe { pread(fd, buf.as_mut_ptr().cast(), buf.len(), pos as i64) };
    if n < 0 {
        respond_file(c, req.stream_id, None);
    } else {
        respond_file(c, req.stream_id, Some(&buf[..n as usize]));
    }
    0
}

// ---- commands from the app ---------------------------------------------------

/// `clip offer KIND...`, `clip data KIND BASE64`, `clip nodata`,
/// `clip paste KIND`, `clip cancel`.
pub fn command(rest: &str) {
    let mut parts = rest.split(' ');
    let verb = parts.next().unwrap_or("");
    let Some(c) = ctx() else {
        emit(
            "clip_refused",
            &[("what", jstr(verb)), ("why", jstr("no channel"))],
        );
        return;
    };
    let on = with(|s| s.on).unwrap_or(false);
    if !on {
        emit(
            "clip_refused",
            &[("what", jstr(verb)), ("why", jstr("redirection is off"))],
        );
        return;
    }
    match verb {
        "offer" => {
            let kinds: Vec<Kind> = parts.filter_map(Kind::parse).collect();
            // A new local clipboard: uploads of the old one end.
            let ready = with(|s| {
                for (_, fd) in s.uploads.drain(..) {
                    close(fd);
                }
                s.ready
            })
            .unwrap_or(false);
            offer().clone_from(&kinds);
            // Before Monitor Ready, the server is not listening yet:
            // Monitor Ready sends this list.
            let rc = if ready {
                send_format_list(c, &kinds)
            } else {
                0
            };
            emit(
                "clip_offered",
                &[
                    ("formats", jnum(kinds.len())),
                    ("rc", jnum(rc)),
                    ("deferred", (if ready { "false" } else { "true" }).into()),
                ],
            );
        }
        "data" | "nodata" => {
            let kind = parts.next().and_then(Kind::parse);
            let pending = with(|s| s.server_request.take()).flatten();
            if pending.is_none() || pending != kind {
                emit(
                    "clip_refused",
                    &[("what", jstr(verb)), ("why", jstr("no request"))],
                );
                return;
            }
            let data = if verb == "data" {
                match b64::decode(parts.next().unwrap_or("")) {
                    Ok(d) => Some(d),
                    Err(e) => {
                        emit("error", &[("what", jstr(&e))]);
                        None
                    }
                }
            } else {
                None
            };
            let rc = respond_data(c, data.as_deref());
            emit(
                "clip_answered",
                &[
                    ("ok", (if data.is_some() { "true" } else { "false" }).into()),
                    ("rc", jnum(rc)),
                ],
            );
        }
        "paste" => {
            let Some(kind) = parts.next().and_then(Kind::parse) else {
                return;
            };
            let id = with(|s| s.remote.iter().find(|(_, k)| *k == kind).map(|x| x.0)).flatten();
            let Some(id) = id else {
                emit(
                    "clip_data",
                    &[
                        ("format", jstr(kind.name())),
                        ("ok", "false".into()),
                        ("offered", "false".into()),
                    ],
                );
                return;
            };
            if kind == Kind::Files && with(|s| s.download.is_some()).unwrap_or(false) {
                emit(
                    "clip_refused",
                    &[("what", jstr("paste")), ("why", jstr("a copy is running"))],
                );
                return;
            }
            with(|s| s.paste = Some(kind));
            let req = ffi::CliprdrFormatDataRequest {
                common: header(true, 4),
                format: id,
            };
            // SAFETY: a live context.
            unsafe { (*c).ClientFormatDataRequest.map(|f| f(c, &req)) };
        }
        "cancel" => end_download("cancelled"),
        _ => emit("unknown_command", &[("command", jstr(verb))]),
    }
}

/// The redirection switch: from now on nothing passes. Returns whether the
/// channel was there.
pub fn off() -> bool {
    let Some(c) = ctx() else {
        return false;
    };
    offer().clear();
    let pending = with(|s| {
        s.on = false;
        s.remote.clear();
        s.paste = None;
        for (_, fd) in s.uploads.drain(..) {
            close(fd);
        }
        s.server_request.take()
    })
    .flatten();
    // The server's clipboard owner becomes an empty one: nothing to paste.
    let rc = send_format_list(c, &[]);
    if pending.is_some() {
        respond_data(c, None);
    }
    end_download("redirection_off");
    emit(
        "clip_off",
        &[
            ("empty_format_list_sent", jnum(rc)),
            (
                "pending_request_refused",
                (if pending.is_some() { "true" } else { "false" }).into(),
            ),
        ],
    );
    true
}

/// How many server messages were dropped after the switch.
pub fn ignored() -> u32 {
    with(|s| s.ignored).unwrap_or(0)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn fgd(entries: &[(&str, bool, u64)]) -> Vec<u8> {
        let mut b = (entries.len() as u32).to_le_bytes().to_vec();
        for (name, dir, size) in entries {
            let mut d = vec![0u8; FD_SIZE];
            d[36..40].copy_from_slice(&(if *dir { 0x10u32 } else { 0x80 }).to_le_bytes());
            d[64..68].copy_from_slice(&((size >> 32) as u32).to_le_bytes());
            d[68..72].copy_from_slice(&(*size as u32).to_le_bytes());
            for (i, u) in name.encode_utf16().enumerate() {
                d[72 + 2 * i..74 + 2 * i].copy_from_slice(&u.to_le_bytes());
            }
            b.extend(d);
        }
        b
    }

    #[test]
    fn parses_a_descriptor_with_a_large_file_and_polish_names() {
        let big = 5u64 << 30;
        let files = parse_fgd(&fgd(&[
            ("katalog", true, 0),
            ("katalog\\źdźbło.txt", false, 3),
            ("duży.bin", false, big),
        ]))
        .unwrap();
        assert_eq!(files.len(), 3);
        assert!(files[0].dir);
        assert_eq!(files[1].name, "katalog\\źdźbło.txt");
        assert_eq!(files[2].size, big);
    }

    /// The format ids of each Format List the helper sent.
    static SENT: Mutex<Vec<Vec<u32>>> = Mutex::new(Vec::new());

    unsafe extern "C" fn record_list(_c: *mut Ctx, list: *const ffi::CliprdrFormatList) -> u32 {
        // SAFETY: send_format_list passes `count` formats.
        let ids = unsafe {
            let list = &*list;
            (0..list.count as usize)
                .map(|i| (*list.formats.add(i)).id)
                .collect()
        };
        SENT.lock().unwrap().push(ids);
        0
    }

    unsafe extern "C" fn accept_caps(_c: *mut Ctx, _caps: *const ffi::CliprdrCapabilities) -> u32 {
        0
    }

    fn fake_channel() -> Box<Ctx> {
        // SAFETY: every field of the context is a pointer, an optional
        // function or a number, for which zero is valid.
        let mut c: Box<Ctx> = Box::new(unsafe { std::mem::zeroed() });
        c.ClientCapabilities = Some(accept_caps);
        c.ClientFormatList = Some(record_list);
        c
    }

    /// Held by each test that uses the channel's global state.
    static GLOBAL: Mutex<()> = Mutex::new(());

    #[test]
    fn an_offer_before_monitor_ready_is_announced_by_it() {
        let _g = GLOBAL.lock().unwrap_or_else(|e| e.into_inner());
        let mut c = fake_channel();
        let p: *mut Ctx = &mut *c;
        connected(p.cast(), None, true);
        // Windows starts rdpclip, which sends Monitor Ready, seconds after
        // the session connects; the app may offer before that.
        command("offer text html");
        assert!(
            SENT.lock().unwrap().is_empty(),
            "no Format List before Monitor Ready"
        );
        // SAFETY: the fake context lives until the end of the test.
        unsafe { monitor_ready(p, std::ptr::null()) };
        assert_eq!(*SENT.lock().unwrap(), vec![vec![CF_UNICODETEXT, ID_HTML]]);
        // After Monitor Ready an offer goes out at once.
        command("offer dib");
        assert_eq!(SENT.lock().unwrap().last(), Some(&vec![CF_DIB]));
        // A reconnection opens the channel again: its Monitor Ready
        // announces the local clipboard as it is.
        disconnected();
        connected(p.cast(), None, true);
        // SAFETY: as above.
        unsafe { monitor_ready(p, std::ptr::null()) };
        assert_eq!(SENT.lock().unwrap().last(), Some(&vec![CF_DIB]));
        // After the redirection switch the server gets an empty list, and
        // so does a later Monitor Ready.
        assert!(off());
        disconnected();
        connected(p.cast(), None, false);
        // SAFETY: as above.
        unsafe { monitor_ready(p, std::ptr::null()) };
        assert_eq!(SENT.lock().unwrap().last(), Some(&vec![]));
        disconnected();
    }

    /// (stream, list index, bytes) of each File Contents Request sent.
    static REQUESTS: Mutex<Vec<(u32, u32, u32)>> = Mutex::new(Vec::new());

    unsafe extern "C" fn record_request(
        _c: *mut Ctx,
        r: *const ffi::CliprdrFileContentsRequest,
    ) -> u32 {
        // SAFETY: next_file passes a live request.
        let r = unsafe { &*r };
        REQUESTS
            .lock()
            .unwrap()
            .push((r.stream_id, r.list_index, r.cb_requested));
        0
    }

    fn respond(c: *mut Ctx, stream: u32, data: &[u8]) {
        let r = ffi::CliprdrFileContentsResponse {
            common: header(true, 4 + data.len() as u32),
            stream_id: stream,
            cb_requested: data.len() as u32,
            data: data.as_ptr(),
        };
        // SAFETY: a live fake context and response.
        unsafe { server_file_contents_response(c, &r) };
    }

    #[test]
    fn a_download_takes_only_the_outstanding_stream_and_what_it_asked_for() {
        use std::os::fd::IntoRawFd;
        let _g = GLOBAL.lock().unwrap_or_else(|e| e.into_inner());
        let mut c = fake_channel();
        c.ClientFileContentsRequest = Some(record_request);
        let p: *mut Ctx = &mut *c;
        connected(p.cast(), None, true);
        let path = std::env::temp_dir().join(format!("leyline-clip-{}.bin", std::process::id()));
        let file = std::fs::OpenOptions::new()
            .read(true)
            .write(true)
            .create(true)
            .truncate(true)
            .open(&path)
            .unwrap();
        // The download owns the descriptor and closes it when it ends.
        let fd = file.into_raw_fd();
        with(|s| {
            s.download = Some(Download {
                files: vec![FileDesc {
                    name: "a.bin".into(),
                    dir: false,
                    size: 8,
                }],
                index: 0,
                pos: 0,
                fd: Some(fd),
                done: 0,
                total: 0,
                pending: None,
            })
        });
        next_file();
        let (first, index, asked) = *REQUESTS.lock().unwrap().last().unwrap();
        assert_eq!((index, asked), (0, 8));
        // A response for a stream that was never asked for writes nothing.
        respond(p, first.wrapping_add(7), b"XXXXXXXX");
        assert_eq!(std::fs::read(&path).unwrap(), b"");
        // A short answer is written, and the rest is asked for anew.
        respond(p, first, b"abc");
        let (second, _, asked) = *REQUESTS.lock().unwrap().last().unwrap();
        assert_ne!(second, first);
        assert_eq!(asked, 5);
        // The first stream again, now late: dropped.
        respond(p, first, b"zzzzz");
        assert_eq!(std::fs::read(&path).unwrap(), b"abc");
        // More than was asked for: only the 5 bytes asked for are written.
        respond(p, second, b"defgh and past the end");
        assert_eq!(std::fs::read(&path).unwrap(), b"abcdefgh");
        assert!(
            with(|s| s.download.is_none()).unwrap(),
            "the download ended complete"
        );
        // After the end, a response has nowhere to go.
        respond(p, second, b"ijk");
        assert_eq!(std::fs::read(&path).unwrap(), b"abcdefgh");
        disconnected();
        std::fs::remove_file(&path).unwrap();
    }

    #[test]
    fn refuses_a_short_descriptor() {
        let mut b = fgd(&[("a", false, 1)]);
        b.truncate(100);
        assert!(parse_fgd(&b).is_err());
        assert!(parse_fgd(&[]).is_err());
    }
}
