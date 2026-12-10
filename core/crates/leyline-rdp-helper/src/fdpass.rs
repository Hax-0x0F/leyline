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

/// cmsghdr: 12 bytes (len, level, type), then the data, 4-byte aligned.
const CMSG_HEADER: usize = 12;
/// <sys/socket.h> on Darwin: the control data did not fit.
const MSG_CTRUNC: c_int = 0x20;
/// Room for all the control data that one message can carry, so it is
/// never cut short. When it is, Darwin still puts the descriptors that did
/// not fit into the process, without telling their numbers: they could not
/// be closed. The kernel refuses `sendmsg` with more than 254 descriptors
/// (EINVAL from 255 on, measured on Darwin 27.2: it keeps 8 bytes for each
/// in one 2048-byte cluster), which arrive as 12 + 254 * 4 = 1028 bytes.
/// `MSG_CTRUNC` is checked anyway.
const CONTROL: usize = 2048;

/// Waits up to `timeout_ms` for one descriptor tagged `tag`. Messages with
/// another tag are skipped, and every descriptor they carried is closed. A
/// message with the tag but more than one descriptor, or with control data
/// cut short, is refused, and its descriptors are closed too.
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
        let r = unsafe { poll(&mut p, 1, left.as_millis().max(1) as c_int) };
        if r < 0 {
            // An error other than a signal does not go away: retrying it
            // would spin until the deadline.
            let e = std::io::Error::last_os_error();
            if e.kind() == std::io::ErrorKind::Interrupted {
                continue;
            }
            return Err(format!("waiting for a descriptor from the app: {e}"));
        }
        if r == 0 {
            continue;
        }
        let mut data = [0u8; 4];
        let mut iov = IoVec {
            base: data.as_mut_ptr(),
            len: data.len(),
        };
        // u32s, so the buffer has cmsghdr's alignment.
        let mut control = [0u32; CONTROL / 4];
        let mut msg = MsgHdr {
            name: std::ptr::null_mut(),
            namelen: 0,
            iov: &mut iov,
            iovlen: 1,
            control: control.as_mut_ptr().cast(),
            controllen: CONTROL as u32,
            flags: 0,
        };
        // SAFETY: the message points to live local buffers.
        let n = unsafe { recvmsg(sock, &mut msg, 0) };
        if n < 0 && std::io::Error::last_os_error().kind() == std::io::ErrorKind::Interrupted {
            continue;
        }
        if n <= 0 {
            return Err("the app closed the descriptor socket".into());
        }
        // SAFETY: the u32 array seen as its bytes.
        let bytes: &[u8] = unsafe { std::slice::from_raw_parts(control.as_ptr().cast(), CONTROL) };
        let fds = descriptors(bytes, msg.controllen as usize);
        let truncated = msg.flags & MSG_CTRUNC != 0;
        let ours = n == 4 && u32::from_le_bytes(data) == tag;
        if ours && !truncated && fds.len() == 1 {
            return Ok(fds[0]);
        }
        for &fd in &fds {
            // SAFETY: a descriptor that we own and do not want.
            unsafe { libc_close(fd) };
        }
        if ours {
            return Err(if truncated || fds.len() > 1 {
                "the app sent more than one descriptor".into()
            } else {
                // The app answered without a descriptor: it refused.
                "the app refused".into()
            });
        }
    }
}

/// The descriptors of every `SCM_RIGHTS` message in the first `len` bytes
/// of `control`. A message cut short by `MSG_CTRUNC` gives those that fit.
fn descriptors(control: &[u8], len: usize) -> Vec<RawFd> {
    let len = len.min(control.len());
    let word = |at: usize| u32::from_ne_bytes(control[at..at + 4].try_into().unwrap());
    let mut out = Vec::new();
    let mut at = 0;
    while at + CMSG_HEADER <= len {
        let size = word(at) as usize;
        if size < CMSG_HEADER {
            break;
        }
        let end = (at + size).min(len);
        if word(at + 4) as c_int == SOL_SOCKET && word(at + 8) as c_int == SCM_RIGHTS {
            let mut i = at + CMSG_HEADER;
            while i + 4 <= end {
                out.push(word(i) as RawFd);
                i += 4;
            }
        }
        // Darwin aligns each message to 4 bytes (__DARWIN_ALIGN32).
        at += (size + 3) & !3;
    }
    out
}

unsafe extern "C" {
    #[link_name = "close"]
    fn libc_close(fd: c_int) -> c_int;
}

#[cfg(test)]
mod tests {
    use super::*;

    unsafe extern "C" {
        fn socketpair(domain: c_int, kind: c_int, protocol: c_int, fds: *mut c_int) -> c_int;
        fn sendmsg(fd: c_int, msg: *const MsgHdr, flags: c_int) -> isize;
        fn pipe(fds: *mut c_int) -> c_int;
    }

    // <sys/socket.h> on Darwin.
    const AF_UNIX: c_int = 1;
    const SOCK_STREAM: c_int = 1;

    /// A stream socket pair, like the app's (HelperProcess.swift).
    fn pair() -> (RawFd, RawFd) {
        let mut fds = [0 as c_int; 2];
        // SAFETY: room for two descriptors.
        assert_eq!(
            unsafe { socketpair(AF_UNIX, SOCK_STREAM, 0, fds.as_mut_ptr()) },
            0
        );
        (fds[0], fds[1])
    }

    /// A pipe: (read end, write end).
    fn pipe_pair() -> (RawFd, RawFd) {
        let mut fds = [0 as c_int; 2];
        // SAFETY: room for two descriptors.
        assert_eq!(unsafe { pipe(fds.as_mut_ptr()) }, 0);
        (fds[0], fds[1])
    }

    /// Whether some copy of the pipe's write end is still open anywhere:
    /// with none, the empty read end reports a hang-up at once.
    fn writer_open(read_end: RawFd) -> bool {
        let mut p = PollFd {
            fd: read_end,
            events: 1, // POLLIN
            revents: 0,
        };
        // SAFETY: one valid pollfd; no wait.
        unsafe { poll(&mut p, 1, 0) == 0 }
    }

    /// Sends `tag` with each of `fds` in one SCM_RIGHTS message.
    fn send(sock: RawFd, tag: u32, fds: &[RawFd]) {
        let mut data = tag.to_le_bytes();
        let mut iov = IoVec {
            base: data.as_mut_ptr(),
            len: 4,
        };
        let mut control: Vec<u32> = vec![
            (CMSG_HEADER + 4 * fds.len()) as u32,
            SOL_SOCKET as u32,
            SCM_RIGHTS as u32,
        ];
        control.extend(fds.iter().map(|&f| f as u32));
        let msg = MsgHdr {
            name: std::ptr::null_mut(),
            namelen: 0,
            iov: &mut iov,
            iovlen: 1,
            control: if fds.is_empty() {
                std::ptr::null_mut()
            } else {
                control.as_mut_ptr().cast()
            },
            controllen: if fds.is_empty() {
                0
            } else {
                (control.len() * 4) as u32
            },
            flags: 0,
        };
        // SAFETY: a message over live buffers.
        assert_eq!(unsafe { sendmsg(sock, &msg, 0) }, 4);
    }

    fn close(fd: RawFd) {
        // SAFETY: a descriptor the test owns.
        unsafe { libc_close(fd) };
    }

    #[test]
    fn takes_the_tagged_descriptor_and_closes_others() {
        let (app, helper) = pair();
        let (r, w) = pipe_pair();
        send(app, 1, &[w]);
        send(app, 2, &[w]);
        close(w);
        let got = recv(helper, 2, 1000).unwrap();
        // The one tagged 1 was closed; only the returned copy is open.
        assert!(writer_open(r), "the returned write end is open");
        close(got);
        assert!(!writer_open(r), "no other copy stayed open");
        for fd in [app, helper, r] {
            close(fd);
        }
    }

    #[test]
    fn a_reply_without_a_descriptor_is_a_refusal() {
        let (app, helper) = pair();
        send(app, 3, &[]);
        assert_eq!(recv(helper, 3, 1000).unwrap_err(), "the app refused");
        close(app);
        close(helper);
    }

    #[test]
    fn refuses_extra_descriptors_and_closes_every_one() {
        let (app, helper) = pair();
        let (r, w) = pipe_pair();
        for count in [2, 100] {
            send(app, 4, &vec![w; count]);
            assert_eq!(
                recv(helper, 4, 1000).unwrap_err(),
                "the app sent more than one descriptor"
            );
        }
        close(w);
        assert!(!writer_open(r), "a copy of the write end stayed open");
        for fd in [app, helper, r] {
            close(fd);
        }
    }

    #[test]
    fn a_closed_socket_ends_the_wait_at_once() {
        // Descriptor numbers are shared by the tests' threads, so no test
        // uses a number after closing it.
        let (app, helper) = pair();
        close(app);
        let start = std::time::Instant::now();
        assert!(recv(helper, 5, 5000).is_err());
        assert!(start.elapsed() < std::time::Duration::from_secs(1));
        close(helper);
    }
}
