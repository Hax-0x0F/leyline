//! Descriptors from the app. The app holds the other end of a UNIX socket
//! pair and sends descriptors with `SCM_RIGHTS`: a file to read or write
//! for the clipboard, or a new TCP socket for a reconnection. The helper
//! opens no path and no connection for these: the sandbox does not need to
//! allow them. Each message carries a 4-byte tag, so a reply cannot be
//! taken for another.
use std::ffi::c_int;
use std::os::fd::RawFd;

// <sys/socket.h> on Darwin.
const SOL_SOCKET: c_int = 0xffff;
const SCM_RIGHTS: c_int = 1;

#[repr(C)]
struct IoVec {
    base: *mut u8,
    len: usize,
}

#[repr(C)]
struct MsgHdr {
    name: *mut u8,
    namelen: u32,
    iov: *mut IoVec,
    iovlen: c_int,
    control: *mut u8,
    controllen: u32,
    flags: c_int,
}

#[repr(C)]
struct PollFd {
    fd: c_int,
    events: i16,
    revents: i16,
}

unsafe extern "C" {
    fn recvmsg(fd: c_int, msg: *mut MsgHdr, flags: c_int) -> isize;
    fn poll(fds: *mut PollFd, n: u32, timeout: c_int) -> c_int;
}

/// cmsghdr (12 bytes: len, level, type) and one int, 4-byte aligned.
const CMSG_HEADER: usize = 12;

/// Waits up to `timeout_ms` for one descriptor tagged `tag`. Messages with
/// another tag are closed and skipped.
pub fn recv(sock: RawFd, tag: u32, timeout_ms: i32) -> Result<RawFd, String> {
    let deadline = std::time::Instant::now() + std::time::Duration::from_millis(timeout_ms as u64);
    loop {
        let left = deadline.saturating_duration_since(std::time::Instant::now());
        if left.is_zero() {
            return Err("no descriptor from the app in time".into());
        }
        let mut p = PollFd {
            fd: sock,
            events: 1, // POLLIN
            revents: 0,
        };
        // SAFETY: one valid pollfd.
        let r = unsafe { poll(&mut p, 1, left.as_millis() as c_int) };
        if r <= 0 {
            continue;
        }
        let mut data = [0u8; 4];
        let mut iov = IoVec {
            base: data.as_mut_ptr(),
            len: data.len(),
        };
        let mut control = [0u8; 32];
        let mut msg = MsgHdr {
            name: std::ptr::null_mut(),
            namelen: 0,
            iov: &mut iov,
            iovlen: 1,
            control: control.as_mut_ptr(),
            controllen: control.len() as u32,
            flags: 0,
        };
        // SAFETY: the message points to live local buffers.
        let n = unsafe { recvmsg(sock, &mut msg, 0) };
        if n <= 0 {
            return Err("the app closed the descriptor socket".into());
        }
        let len = u32::from_ne_bytes(control[0..4].try_into().unwrap()) as usize;
        let level = i32::from_ne_bytes(control[4..8].try_into().unwrap());
        let kind = i32::from_ne_bytes(control[8..12].try_into().unwrap());
        if msg.controllen < (CMSG_HEADER + 4) as u32
            || len < CMSG_HEADER + 4
            || level != SOL_SOCKET
            || kind != SCM_RIGHTS
        {
            // The app answered without a descriptor: it refused.
            if n == 4 && u32::from_le_bytes(data) == tag {
                return Err("the app refused".into());
            }
            continue;
        }
        let fd = i32::from_ne_bytes(control[12..16].try_into().unwrap());
        if n == 4 && u32::from_le_bytes(data) == tag {
            return Ok(fd);
        }
        // SAFETY: a descriptor that we own and do not want.
        unsafe { libc_close(fd) };
    }
}

unsafe extern "C" {
    #[link_name = "close"]
    fn libc_close(fd: c_int) -> c_int;
}
