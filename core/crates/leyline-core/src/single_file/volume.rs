//! What kind of volume a `.leyline` file is on, as far as the core can tell
//! (ADR 0015). Saving is tested on local volumes only; synced folders and
//! network shares are allowed but untested, so the shell says so.

use std::os::fd::OwnedFd;
use std::path::Path;

use rustix::fs::{AtFlags, Mode, OFlags};

/// The volume of a `.leyline` file.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Volume {
    /// What kind of volume.
    pub kind: VolumeKind,
    /// The file system's name as the system gives it, such as `apfs`,
    /// `exfat` or `smbfs` on macOS; on Linux the hexadecimal magic number of
    /// `statfs`, such as `0xef53`. Empty if it is not known.
    pub file_system: String,
    /// Whether the file system can exchange two files in one step, which a
    /// save needs to replace the file.
    pub exchange: Exchange,
}

/// What kind of volume a file is on.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[non_exhaustive]
pub enum VolumeKind {
    /// A local volume, where saving was tested.
    Local,
    /// A network share. Saving was not tested there: another computer may
    /// not see the lock.
    Network,
    /// A folder that a sync tool keeps, found by its known place or marker.
    /// Saving was not tested there: a sync tool may restore or duplicate a
    /// version.
    Synced,
    /// The core cannot tell.
    Unknown,
}

/// Whether a file system can exchange two files in one step.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[non_exhaustive]
pub enum Exchange {
    /// It can (tested: APFS on macOS).
    Yes,
    /// It cannot, so every save ends with `NoExchange` and only a copy can
    /// be saved (tested: HFS+, exFAT and FAT on macOS).
    No,
    /// Not tested; a save finds out.
    Unknown,
}

/// The kind of the volume of the folder `dir`, at the real path `path`.
pub(crate) fn of(dir: &OwnedFd, path: &Path) -> Volume {
    let (file_system, network) = file_system(dir);
    let exchange = match file_system.as_str() {
        "apfs" => Exchange::Yes,
        "hfs" | "exfat" | "msdos" => Exchange::No,
        _ => Exchange::Unknown,
    };
    let kind = match network {
        Some(true) => VolumeKind::Network,
        _ if synced(dir, path) => VolumeKind::Synced,
        Some(false) => VolumeKind::Local,
        None => VolumeKind::Unknown,
    };
    Volume {
        kind,
        file_system,
        exchange,
    }
}

/// The file system's name and whether it is a network file system.
#[cfg(target_vendor = "apple")]
fn file_system(dir: &OwnedFd) -> (String, Option<bool>) {
    // MNT_LOCAL in <sys/mount.h>: "File system is stored locally" (statfs(2)).
    const MNT_LOCAL: u32 = 0x0000_1000;
    let Ok(stat) = rustix::fs::fstatfs(dir) else {
        return (String::new(), None);
    };
    let name: Vec<u8> = stat
        .f_fstypename
        .iter()
        .take_while(|c| **c != 0)
        .map(|c| c.to_ne_bytes()[0])
        .collect();
    (
        String::from_utf8_lossy(&name).into_owned(),
        Some(stat.f_flags & MNT_LOCAL == 0),
    )
}

/// The file system's magic number and whether it is a network file system.
#[cfg(not(target_vendor = "apple"))]
fn file_system(dir: &OwnedFd) -> (String, Option<bool>) {
    // Magic numbers from statfs(2) and <linux/magic.h>.
    const NETWORK: &[i64] = &[
        0x6969,      // NFS
        0xff53_4d42, // CIFS
        0xfe53_4d42, // SMB2
        0x517b,      // SMB
        0x0102_1997, // 9P
        0x6b41_4653, // AFS
        0x00c3_6400, // Ceph
        0x0bd0_0bd0, // Lustre
    ];
    const FUSE: i64 = 0x6573_5546;
    let Ok(stat) = rustix::fs::fstatfs(dir) else {
        return (String::new(), None);
    };
    #[allow(clippy::useless_conversion, clippy::unnecessary_cast)]
    let magic = i64::from(stat.f_type as i64) & 0xffff_ffff;
    let network = if NETWORK.contains(&magic) {
        Some(true)
    } else if magic == FUSE {
        // sshfs and local FUSE file systems look the same.
        None
    } else {
        Some(false)
    };
    (format!("{magic:#x}"), network)
}

/// Whether the folder is in a place that a sync tool keeps: on macOS
/// `~/Library/CloudStorage` (File Provider, such as Dropbox) or
/// `~/Library/Mobile Documents` (iCloud Drive), or below a folder with
/// Syncthing's default marker `.stfolder`. Best effort: other tools, and
/// Syncthing with another marker, are not found.
fn synced(dir: &OwnedFd, path: &Path) -> bool {
    let text = path.to_string_lossy();
    // `CloudStorage` is in Dropbox's help; `Mobile Documents` is iCloud
    // Drive's folder as observed, which Apple does not document. Either is
    // only a hint for the shell and blocks nothing.
    // docs/findings/single-file.md#icloud-drives-folder-is-found-by-an-undocumented-path
    if text.contains("/Library/CloudStorage/") || text.contains("/Library/Mobile Documents/") {
        return true;
    }
    let Ok(mut here) = rustix::io::dup(dir) else {
        return false;
    };
    for _ in 0..256 {
        if rustix::fs::statat(&here, ".stfolder", AtFlags::SYMLINK_NOFOLLOW).is_ok() {
            return true;
        }
        let Ok(stat) = rustix::fs::fstat(&here) else {
            return false;
        };
        let Ok(parent) = rustix::fs::openat(
            &here,
            "..",
            OFlags::RDONLY | OFlags::DIRECTORY | OFlags::CLOEXEC,
            Mode::empty(),
        ) else {
            return false;
        };
        match rustix::fs::fstat(&parent) {
            Ok(up) if up.st_dev == stat.st_dev && up.st_ino != stat.st_ino => here = parent,
            // The top of the file system, or another one mounted here.
            _ => return false,
        }
    }
    false
}
