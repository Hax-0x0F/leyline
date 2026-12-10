//! The password, read from an inherited file descriptor and zeroed on drop.
//!
//! Zeroing is best effort. This type zeroes its own buffer with volatile
//! writes. It cannot reach: the kernel's pipe buffer (emptied by the read),
//! FreeRDP's copy in its settings (FreeRDP frees it with `winpr_zfree` when
//! the helper clears the setting), WinPR's UTF-16 copy in the NTLM identity
//! and the NT hash derived from it, and anything the allocator or the
//! compiler copied before the drop (registers, spilled stack).
use std::ffi::{CString, c_int};
use std::io::Read;
use std::os::fd::FromRawFd;
use std::sync::atomic::{Ordering, compiler_fence};

/// The longest password accepted, in bytes. The buffer is allocated once at
/// this size, so reading never reallocates and leaves no copy behind.
const MAX: usize = 1024;

pub struct Secret {
    buf: Vec<u8>,
    len: usize,
}

impl Secret {
    /// Reads the whole of `fd` (until end of file) and closes it. A single
    /// trailing newline is removed, so `echo` and a terminal both work.
    pub fn read_fd(fd: c_int) -> Result<Secret, String> {
        // SAFETY: the caller passes a descriptor that this process owns and
        // no one else uses; File closes it on drop.
        let mut file = unsafe { std::fs::File::from_raw_fd(fd) };
        let mut s = Secret {
            buf: vec![0u8; MAX + 1],
            len: 0,
        };
        loop {
            if s.len > MAX {
                return Err("the password is longer than 1024 bytes".into());
            }
            match file.read(&mut s.buf[s.len..]) {
                Ok(0) => break,
                Ok(n) => s.len += n,
                Err(e) if e.kind() == std::io::ErrorKind::Interrupted => {}
                Err(e) => return Err(format!("reading the password failed: {e}")),
            }
        }
        if s.len > 0 && s.buf[s.len - 1] == b'\n' {
            s.len -= 1;
            s.buf[s.len] = 0;
        }
        if s.len > 0 && s.buf[s.len - 1] == b'\r' {
            s.len -= 1;
            s.buf[s.len] = 0;
        }
        if s.buf[..s.len].contains(&0) {
            return Err("the password contains a NUL byte".into());
        }
        Ok(s)
    }

    /// A secret from bytes, for tests of the code that consumes one.
    #[cfg(test)]
    pub fn for_test(bytes: &[u8]) -> Secret {
        assert!(bytes.len() <= MAX && !bytes.contains(&0));
        let mut buf = vec![0u8; MAX + 1];
        buf[..bytes.len()].copy_from_slice(bytes);
        Secret {
            buf,
            len: bytes.len(),
        }
    }

    pub fn is_empty(&self) -> bool {
        self.len == 0
    }

    /// A NUL-terminated copy for FreeRDP. The copy is a separate allocation:
    /// the caller must pass it to [`wipe_cstring`] as soon as FreeRDP has
    /// copied it.
    pub fn to_cstring(&self) -> CString {
        let mut v = Vec::with_capacity(self.len + 1);
        v.extend_from_slice(&self.buf[..self.len]);
        // SAFETY: read_fd refused NUL bytes.
        unsafe { CString::from_vec_unchecked(v) }
    }
}

fn wipe(bytes: &mut [u8]) {
    for b in bytes.iter_mut() {
        // SAFETY: a valid, aligned &mut u8.
        unsafe { std::ptr::write_volatile(b, 0) };
    }
    compiler_fence(Ordering::SeqCst);
}

/// Zeroes and frees a C string made by [`Secret::to_cstring`].
pub fn wipe_cstring(s: CString) {
    let mut v = s.into_bytes_with_nul();
    wipe(&mut v);
}

impl Drop for Secret {
    fn drop(&mut self) {
        wipe(&mut self.buf);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn pipe_with(data: &[u8]) -> c_int {
        let mut fds = [0 as c_int; 2];
        // SAFETY: fds has room for two descriptors.
        assert_eq!(unsafe { libc_pipe(fds.as_mut_ptr()) }, 0);
        let mut w = unsafe { std::fs::File::from_raw_fd(fds[1]) };
        std::io::Write::write_all(&mut w, data).unwrap();
        drop(w);
        fds[0]
    }

    unsafe extern "C" {
        #[link_name = "pipe"]
        fn libc_pipe(fds: *mut c_int) -> c_int;
    }

    #[test]
    fn reads_and_strips_one_newline() {
        let s = Secret::read_fd(pipe_with(b"p\xc3\xb3l\n")).unwrap();
        assert_eq!(&s.buf[..s.len], "pól".as_bytes());
    }

    #[test]
    fn refuses_nul_and_too_long() {
        assert!(Secret::read_fd(pipe_with(b"a\0b")).is_err());
        assert!(Secret::read_fd(pipe_with(&[b'x'; MAX + 1])).is_err());
        assert!(Secret::read_fd(pipe_with(&[b'x'; MAX])).is_ok());
    }

    #[test]
    fn wipe_zeroes() {
        let mut v = b"secret".to_vec();
        wipe(&mut v);
        assert!(v.iter().all(|&b| b == 0));
    }
}
