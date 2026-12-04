//! Frames for the shell: two IOSurfaces, written in turn, handed to the app
//! once as Mach send rights. The app shows the one named by each frame
//! event as a layer's contents.
//!
//! The app gives the helper a send right to its own port before the helper
//! starts, through the task's registered ports (`mach_ports_register` in the
//! app, `mach_ports_lookup` here). No name is registered with launchd, so
//! the sandbox can deny every Mach lookup that the helper does not need.
#![allow(non_upper_case_globals)]

use std::ffi::c_void;

type CFTypeRef = *const c_void;
type IOSurfaceRef = *mut c_void;
type MachPort = u32;

#[repr(C)]
struct CFDictionaryCallBacks([usize; 6]);

#[link(name = "CoreFoundation", kind = "framework")]
unsafe extern "C" {
    static kCFTypeDictionaryKeyCallBacks: CFDictionaryCallBacks;
    static kCFTypeDictionaryValueCallBacks: CFDictionaryCallBacks;
    fn CFDictionaryCreateMutable(
        alloc: CFTypeRef,
        capacity: isize,
        keys: *const CFDictionaryCallBacks,
        values: *const CFDictionaryCallBacks,
    ) -> *mut c_void;
    fn CFDictionarySetValue(dict: *mut c_void, key: CFTypeRef, value: CFTypeRef);
    fn CFNumberCreate(alloc: CFTypeRef, kind: isize, value: *const c_void) -> CFTypeRef;
    fn CFRelease(cf: CFTypeRef);
}

#[link(name = "IOSurface", kind = "framework")]
unsafe extern "C" {
    static kIOSurfaceWidth: CFTypeRef;
    static kIOSurfaceHeight: CFTypeRef;
    static kIOSurfaceBytesPerElement: CFTypeRef;
    static kIOSurfaceBytesPerRow: CFTypeRef;
    static kIOSurfacePixelFormat: CFTypeRef;
    fn IOSurfaceCreate(properties: *const c_void) -> IOSurfaceRef;
    fn IOSurfaceAlignProperty(property: CFTypeRef, value: usize) -> usize;
    fn IOSurfaceLock(surface: IOSurfaceRef, options: u32, seed: *mut u32) -> i32;
    fn IOSurfaceUnlock(surface: IOSurfaceRef, options: u32, seed: *mut u32) -> i32;
    fn IOSurfaceGetBaseAddress(surface: IOSurfaceRef) -> *mut u8;
    fn IOSurfaceGetBytesPerRow(surface: IOSurfaceRef) -> usize;
    fn IOSurfaceCreateMachPort(surface: IOSurfaceRef) -> MachPort;
}

unsafe extern "C" {
    static mach_task_self_: MachPort;
    fn mach_ports_lookup(task: MachPort, ports: *mut *mut MachPort, count: *mut u32) -> i32;
    fn mach_msg(
        msg: *mut c_void,
        option: i32,
        send_size: u32,
        rcv_size: u32,
        rcv_name: MachPort,
        timeout: u32,
        notify: MachPort,
    ) -> i32;
}

const MACH_SEND_MSG: i32 = 1;
const MACH_SEND_TIMEOUT: i32 = 0x10;
const MACH_MSGH_BITS_COMPLEX: u32 = 0x8000_0000;
const MACH_MSG_TYPE_MOVE_SEND: u8 = 17;
const MACH_MSG_TYPE_COPY_SEND: u32 = 19;
const MACH_MSG_PORT_DESCRIPTOR: u8 = 0;
const PIXEL_FORMAT_BGRA: i32 = 0x4247_5241; // 'BGRA'
/// The message id that the app checks.
pub const MSG_ID_SURFACES: i32 = 0x4C59_0006;

#[repr(C, packed(4))]
#[derive(Clone, Copy)]
struct PortDescriptor {
    name: MachPort,
    pad1: u32,
    pad2: u16,
    disposition: u8,
    kind: u8,
}

#[repr(C, packed(4))]
struct SurfacesMessage {
    bits: u32,
    size: u32,
    remote: MachPort,
    local: MachPort,
    voucher: MachPort,
    id: i32,
    descriptor_count: u32,
    ports: [PortDescriptor; 2],
    generation: u32,
    width: u32,
    height: u32,
}

/// The app's port, from the registered ports that the helper inherited.
pub fn app_port() -> Option<MachPort> {
    let mut ports: *mut MachPort = std::ptr::null_mut();
    let mut count = 0u32;
    // SAFETY: out-pointers to locals; the kernel allocates the array.
    let kr = unsafe { mach_ports_lookup(mach_task_self_, &mut ports, &mut count) };
    if kr != 0 || count == 0 || ports.is_null() {
        return None;
    }
    // SAFETY: the kernel returned `count` (at least 1) entries.
    let first = unsafe { *ports };
    (first != 0).then_some(first)
}

pub struct Surfaces {
    surfaces: [IOSurfaceRef; 2],
    pub width: u32,
    pub height: u32,
    next: usize,
}

fn number(v: i32) -> CFTypeRef {
    // SAFETY: kCFNumberSInt32Type (3) with a pointer to an i32.
    unsafe { CFNumberCreate(std::ptr::null(), 3, (&v as *const i32).cast()) }
}

fn create(width: u32, height: u32) -> Option<IOSurfaceRef> {
    // SAFETY: CoreFoundation and IOSurface calls with valid arguments; every
    // created object is released after it is put in the dictionary.
    unsafe {
        let row = IOSurfaceAlignProperty(kIOSurfaceBytesPerRow, width as usize * 4);
        let dict = CFDictionaryCreateMutable(
            std::ptr::null(),
            0,
            &kCFTypeDictionaryKeyCallBacks,
            &kCFTypeDictionaryValueCallBacks,
        );
        for (k, v) in [
            (kIOSurfaceWidth, width as i32),
            (kIOSurfaceHeight, height as i32),
            (kIOSurfaceBytesPerElement, 4),
            (kIOSurfaceBytesPerRow, row as i32),
            (kIOSurfacePixelFormat, PIXEL_FORMAT_BGRA),
        ] {
            let n = number(v);
            CFDictionarySetValue(dict, k, n);
            CFRelease(n);
        }
        let s = IOSurfaceCreate(dict);
        CFRelease(dict);
        (!s.is_null()).then_some(s)
    }
}

// SAFETY: IOSurface objects are thread-safe reference-counted objects; the
// helper uses them from one thread at a time, under the session's lock.
unsafe impl Send for Surfaces {}

impl Surfaces {
    pub fn new(width: u32, height: u32) -> Result<Surfaces, String> {
        let a = create(width, height).ok_or("IOSurfaceCreate failed")?;
        let b = create(width, height).ok_or("IOSurfaceCreate failed")?;
        Ok(Surfaces {
            surfaces: [a, b],
            width,
            height,
            next: 0,
        })
    }

    /// Sends both surfaces to the app as Mach send rights.
    pub fn send(&self, app: MachPort, generation: u32) -> Result<(), String> {
        // SAFETY: each surface is live; the result is a new send right that
        // the message moves to the app.
        let p0 = unsafe { IOSurfaceCreateMachPort(self.surfaces[0]) };
        let p1 = unsafe { IOSurfaceCreateMachPort(self.surfaces[1]) };
        let desc = |name| PortDescriptor {
            name,
            pad1: 0,
            pad2: 0,
            disposition: MACH_MSG_TYPE_MOVE_SEND,
            kind: MACH_MSG_PORT_DESCRIPTOR,
        };
        let mut msg = SurfacesMessage {
            bits: MACH_MSGH_BITS_COMPLEX | MACH_MSG_TYPE_COPY_SEND,
            size: std::mem::size_of::<SurfacesMessage>() as u32,
            remote: app,
            local: 0,
            voucher: 0,
            id: MSG_ID_SURFACES,
            descriptor_count: 2,
            ports: [desc(p0), desc(p1)],
            generation,
            width: self.width,
            height: self.height,
        };
        // SAFETY: a complete, correctly sized message; a timeout keeps a
        // stuck app from blocking the helper.
        let kr = unsafe {
            mach_msg(
                (&mut msg as *mut SurfacesMessage).cast(),
                MACH_SEND_MSG | MACH_SEND_TIMEOUT,
                msg.size,
                0,
                0,
                2000,
                0,
            )
        };
        if kr == 0 {
            Ok(())
        } else {
            Err(format!("mach_msg send failed: {kr:#x}"))
        }
    }

    /// Copies a frame (BGRA, `stride` bytes per row) into the next surface
    /// and returns its index.
    pub fn put(&mut self, src: *const u8, stride: usize) -> usize {
        let i = self.next;
        self.next = 1 - i;
        let s = self.surfaces[i];
        // SAFETY: the surface is locked while it is written; `src` holds
        // `height` rows of `stride` bytes (FreeRDP's GDI buffer), and each
        // copied row fits both buffers.
        unsafe {
            IOSurfaceLock(s, 0, std::ptr::null_mut());
            let dst = IOSurfaceGetBaseAddress(s);
            let drow = IOSurfaceGetBytesPerRow(s);
            let n = (self.width as usize * 4).min(stride).min(drow);
            for y in 0..self.height as usize {
                std::ptr::copy_nonoverlapping(src.add(y * stride), dst.add(y * drow), n);
            }
            IOSurfaceUnlock(s, 0, std::ptr::null_mut());
        }
        i
    }
}

impl Drop for Surfaces {
    fn drop(&mut self) {
        for s in self.surfaces {
            // SAFETY: created by IOSurfaceCreate, released once.
            unsafe { CFRelease(s) };
        }
    }
}
