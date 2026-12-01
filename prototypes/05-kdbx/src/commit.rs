//! Replaces a database with a backup, a hash check and one atomic step.
//! `hook` runs between the steps, so a test can place another writer, or a
//! crash, at an exact point. It is not a proposal for the app's code.
use rustix::fs::{Access, CWD, RenameFlags, access, renameat_with};
use sha2::{Digest, Sha256};
use std::fs::{self, File, OpenOptions};
use std::io::{self, Write};
use std::os::unix::fs::{MetadataExt, OpenOptionsExt, PermissionsExt};
use std::path::{Path, PathBuf};

#[derive(Clone, Copy, PartialEq, Debug)]
pub enum Step {
    BackupWritten,
    TempHalfWritten,
    TempSynced,
    Checked,
    Replaced,
    DisplacedChecked,
}

pub const STEPS: [Step; 6] = [
    Step::BackupWritten,
    Step::TempHalfWritten,
    Step::TempSynced,
    Step::Checked,
    Step::Replaced,
    Step::DisplacedChecked,
];

#[derive(Clone, Copy, PartialEq, Debug)]
pub enum Swap {
    /// rename(2): replaces whatever is at the target.
    Rename,
    /// renameatx_np(RENAME_SWAP) or renameat2(RENAME_EXCHANGE): the replaced
    /// file stays under the temporary name, so it can be checked as well.
    Exchange,
}

#[derive(PartialEq, Debug)]
pub enum Outcome {
    Committed,
    /// Found before the replacement. The target was not touched.
    Conflict,
    /// Found after an exchange, which was then undone. If a third writer was
    /// also active, its version is kept in the given file.
    Undone(Option<PathBuf>),
    Refused(&'static str),
}

pub fn hash(path: &Path) -> io::Result<[u8; 32]> {
    Ok(Sha256::digest(fs::read(path)?).into())
}

fn write_new(path: &Path, mode: u32) -> io::Result<File> {
    OpenOptions::new()
        .write(true)
        .create_new(true)
        .mode(mode)
        .open(path)
}

fn sync_dir(path: &Path) -> io::Result<()> {
    File::open(path.parent().unwrap())?.sync_all()
}

pub fn temp_path(real: &Path) -> PathBuf {
    real.with_file_name(format!(
        ".{}.leyline-tmp",
        real.file_name().unwrap().to_str().unwrap()
    ))
}

/// `base` is what the caller read, and `new` was made from it. `state` is a
/// private directory for the backup and for a copy of `new`.
pub fn commit(
    target: &Path,
    base: &[u8],
    new: &[u8],
    state: &Path,
    swap: Swap,
    hook: &mut dyn FnMut(Step),
) -> io::Result<Outcome> {
    let base_hash: [u8; 32] = Sha256::digest(base).into();
    let new_hash: [u8; 32] = Sha256::digest(new).into();
    let real = fs::canonicalize(target)?; // a symlink stays a symlink
    let meta = fs::metadata(&real)?;
    // rename(2) needs no write access to the file that it replaces.
    if access(&real, Access::WRITE_OK).is_err() {
        return Ok(Outcome::Refused("read-only"));
    }
    if meta.nlink() > 1 {
        return Ok(Outcome::Refused("hard links"));
    }
    for (name, bytes) in [("backup", base), ("candidate", new)] {
        let path = state.join(name);
        let mut f = write_new(&path, 0o600)?;
        f.write_all(bytes)?;
        f.sync_all()?;
        sync_dir(&path)?;
    }
    hook(Step::BackupWritten);

    let temp = temp_path(&real);
    let mut f = write_new(&temp, 0o600)?;
    let (first, second) = new.split_at(new.len() / 2);
    f.write_all(first)?;
    hook(Step::TempHalfWritten);
    f.write_all(second)?;
    for name in xattr::list(&real)? {
        if let Some(value) = xattr::get(&real, &name)? {
            xattr::set(&temp, &name, &value)?;
        }
    }
    fs::set_permissions(&temp, fs::Permissions::from_mode(meta.mode() & 0o7777))?;
    f.sync_all()?; // F_FULLFSYNC on macOS
    hook(Step::TempSynced);

    if hash(&real)? != base_hash {
        fs::remove_file(&temp)?;
        return Ok(Outcome::Conflict);
    }
    hook(Step::Checked);
    // The race: another writer can still replace or change the target here.

    if swap == Swap::Rename {
        fs::rename(&temp, &real)?;
        sync_dir(&real)?;
        hook(Step::Replaced);
        return Ok(Outcome::Committed);
    }
    let exchange = || renameat_with(CWD, &temp, CWD, &real, RenameFlags::EXCHANGE);
    exchange()?;
    sync_dir(&real)?;
    hook(Step::Replaced);
    if hash(&temp)? != base_hash {
        exchange()?;
        sync_dir(&real)?;
        if hash(&temp)? == new_hash {
            fs::remove_file(&temp)?;
            return Ok(Outcome::Undone(None));
        }
        return Ok(Outcome::Undone(Some(temp)));
    }
    hook(Step::DisplacedChecked);
    fs::remove_file(&temp)?;
    sync_dir(&real)?;
    Ok(Outcome::Committed)
}
