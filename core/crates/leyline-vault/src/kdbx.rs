//! Reading KDBX databases with keepass-rs, by entry UUID only, and never
//! writing (ADR 0004).
//!
//! A helper opens a database once and keeps it open while the vault is
//! unlocked, until locking ends the helper (decided on 2026-12-02, which
//! replaced "one request, then exit"): [`KdbxFile::read_file`] reads the
//! bytes, [`KdbxUnlock`] receives the password as a delivery for the
//! database's own unlock target and opens it, and [`OpenKdbx`] answers
//! metadata questions or seals one field under a permit, as often as asked.
//! The decrypted database, and any buffer keepass-rs does not clear, stay
//! in the helper's memory for that whole time.

use std::fs::{File, OpenOptions};
use std::io::{self, Read};
use std::os::unix::fs::OpenOptionsExt;
use std::path::{Path, PathBuf};

use keepass::db::{EntryId, EntryRef};
use keepass::{Database, DatabaseKey};
use leyline_sealed::{Delivery, Permit, Sealed, TargetId, TargetSink};

use crate::error::VaultError;
use crate::header::{self, KdfLimits};
use crate::uuid::KdbxUuid;

/// The largest database file read.
pub const MAX_DATABASE: u64 = 64 * 1024 * 1024;

/// The largest key file read.
pub const MAX_KEY_FILE: u64 = 1024 * 1024;

/// The field that holds an entry's password.
pub const PASSWORD_FIELD: &str = "Password";

/// One database: its path, its key file if it has one, and the limits.
#[derive(Clone, Debug)]
pub struct KdbxFile {
    /// The database file.
    pub path: PathBuf,
    /// The key file, if the database needs one. Its contents are a secret
    /// too, but they stay in this process.
    pub key_file: Option<PathBuf>,
    /// The KDF limits.
    pub limits: KdfLimits,
}

impl KdbxFile {
    /// A database at `path`, without a key file, with the default limits.
    #[must_use]
    pub fn new(path: impl Into<PathBuf>) -> KdbxFile {
        KdbxFile {
            path: path.into(),
            key_file: None,
            limits: KdfLimits::default(),
        }
    }

    /// Reads the whole file, after checking that it is a regular file under
    /// the size limit, and checks its header against the KDF limits. The
    /// file is opened read-only and never changed.
    ///
    /// # Errors
    ///
    /// [`VaultError::NotAFile`], [`VaultError::TooLarge`],
    /// [`VaultError::Io`] (also when the file changed size while it was
    /// read), and the header's errors.
    pub fn read_file(&self) -> Result<Vec<u8>, VaultError> {
        let data = read_regular(&self.path, MAX_DATABASE)?;
        header::check(&data, &self.limits)?;
        Ok(data)
    }
}

/// Reads a regular file whole. A pipe or device is refused before it is
/// read; opening does not wait on a pipe.
fn read_regular(path: &Path, limit: u64) -> Result<Vec<u8>, VaultError> {
    let mut file = OpenOptions::new()
        .read(true)
        .custom_flags(rustix::fs::OFlags::NONBLOCK.bits().cast_signed())
        .open(path)
        .map_err(|e| VaultError::Io(e.kind()))?;
    let size = regular_size(&file)?;
    if size > limit {
        return Err(VaultError::TooLarge);
    }
    let mut data = Vec::with_capacity(usize::try_from(size).map_err(|_| VaultError::TooLarge)?);
    (&mut file)
        .take(limit + 1)
        .read_to_end(&mut data)
        .map_err(|e| VaultError::Io(e.kind()))?;
    if data.len() as u64 != size || regular_size(&file)? != size {
        // It changed while it was read: never parse half a file.
        return Err(VaultError::Io(io::ErrorKind::Interrupted));
    }
    Ok(data)
}

fn regular_size(file: &File) -> Result<u64, VaultError> {
    let meta = file.metadata().map_err(|e| VaultError::Io(e.kind()))?;
    if !meta.is_file() {
        return Err(VaultError::NotAFile);
    }
    Ok(meta.len())
}

/// Unlocks one database: a sink for the database's own unlock target,
/// which receives the password from a delivery and opens the bytes read
/// before. The password reaches keepass-rs only; this type keeps the open
/// database, never the password.
pub struct KdbxUnlock<'a> {
    file: &'a KdbxFile,
    data: Vec<u8>,
    target: TargetId,
    result: Option<Result<OpenKdbx, VaultError>>,
}

impl<'a> KdbxUnlock<'a> {
    /// Ready to unlock `data`, read from `file`, for a delivery whose
    /// permit names `target`.
    #[must_use]
    pub fn new(file: &'a KdbxFile, data: Vec<u8>, target: TargetId) -> KdbxUnlock<'a> {
        KdbxUnlock {
            file,
            data,
            target,
            result: None,
        }
    }

    /// The open database, after a delivery.
    ///
    /// # Errors
    ///
    /// [`VaultError::Locked`] if no delivery reached this sink, and the
    /// error of opening otherwise.
    pub fn finish(self) -> Result<OpenKdbx, VaultError> {
        self.result.unwrap_or(Err(VaultError::Locked))
    }
}

impl TargetSink for KdbxUnlock<'_> {
    fn target(&self) -> TargetId {
        self.target
    }

    fn accept(&mut self, value: &[u8]) -> io::Result<()> {
        let result = open(self.file, &self.data, value);
        let failed = result.is_err();
        self.result = Some(result);
        if failed {
            // The kind only: the receipt keeps nothing else.
            return Err(io::Error::from(io::ErrorKind::PermissionDenied));
        }
        Ok(())
    }
}

fn open(file: &KdbxFile, data: &[u8], password: &[u8]) -> Result<OpenKdbx, VaultError> {
    let password = std::str::from_utf8(password).map_err(|_| VaultError::PasswordNotText)?;
    let mut key = DatabaseKey::new();
    if !password.is_empty() {
        key = key.with_password(password);
    }
    if let Some(path) = &file.key_file {
        let bytes = read_regular(path, MAX_KEY_FILE).map_err(|_| VaultError::KeyFile)?;
        key = key
            .with_keyfile(&mut bytes.as_slice())
            .map_err(|_| VaultError::KeyFile)?;
    }
    let db = Database::parse(data, key).map_err(map_open_error)?;
    Ok(OpenKdbx { db })
}

/// Every keepass-rs error as a fixed variant, with no source text (S4).
fn map_open_error(error: keepass::error::DatabaseOpenError) -> VaultError {
    use keepass::error::{DatabaseFormatError, DatabaseOpenError as E};
    match error {
        E::Io(e) => VaultError::Io(e.kind()),
        E::VersionParse(_) => VaultError::NotKdbx,
        E::UnsupportedVersion => VaultError::Unsupported,
        E::Format(format) => {
            // keepass-rs does not export the error that holds a duplicate
            // UUID, and its `source` chain skips it, so the variant is found
            // by its name. The text is dropped at once; nothing of it is kept
            // or shown. The database's values are in this process anyway.
            let text = format!("{format:?}");
            if text.contains("DuplicateEntryId") || text.contains("DuplicateGroupId") {
                VaultError::DuplicateIds
            } else if matches!(format, DatabaseFormatError::Kdb(_)) {
                VaultError::Unsupported
            } else {
                VaultError::WrongKeyOrDamaged
            }
        }
        // A wrong key, a decryption error or an early end of the file.
        _ => VaultError::WrongKeyOrDamaged,
    }
}

/// The state of one entry's field, without its value.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum EntryState {
    /// The field can be read; the entry's user name, if it has one.
    Ok {
        /// The user name. Untrusted text.
        user: Option<String>,
    },
    /// No entry has this UUID.
    Missing,
    /// The entry is in the recycle bin.
    Deleted,
    /// The entry has no such field.
    FieldMissing,
    /// The field is never read as a secret.
    FieldRefused,
}

/// One entry for the picker: metadata only, never a value.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct EntrySummary {
    /// The UUID.
    pub uuid: KdbxUuid,
    /// The title.
    pub title: String,
    /// The user name.
    pub user: Option<String>,
    /// The URL.
    pub url: Option<String>,
    /// The tags.
    pub tags: Vec<String>,
    /// Whether it is in the recycle bin.
    pub deleted: bool,
    /// The fields that can be read as secrets, by name.
    pub secret_fields: Vec<String>,
}

/// An unlocked database, kept while the vault is unlocked.
pub struct OpenKdbx {
    db: Database,
}

impl std::fmt::Debug for OpenKdbx {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("OpenKdbx")
            .field("entries", &self.db.num_entries())
            .finish_non_exhaustive()
    }
}

/// Whether a field is read as a secret (decided on 2026-12-02, O2): the
/// password, and other fields only when they are protected. Never the
/// title, user name, URL or notes, or a TOTP field.
fn readable(name: &str, protected: bool) -> bool {
    const NEVER: [&str; 4] = ["Title", "UserName", "URL", "Notes"];
    let totp = name.eq_ignore_ascii_case("otp")
        || name.starts_with("TOTP ")
        || name.starts_with("TimeOtp-")
        || name.starts_with("HmacOtp-");
    if NEVER.contains(&name) || totp {
        return false;
    }
    name == PASSWORD_FIELD || protected
}

impl OpenKdbx {
    fn entry(&self, uuid: KdbxUuid) -> Option<EntryRef<'_>> {
        self.db.entry(EntryId::from(uuid.uuid()))
    }

    /// Whether the entry is in the recycle bin, or a group inside it.
    fn deleted(&self, entry: &EntryRef<'_>) -> bool {
        let Some(bin) = self.db.meta.recyclebin_uuid else {
            return false;
        };
        let mut group = Some(entry.parent().id());
        while let Some(id) = group {
            if id.uuid() == bin {
                return true;
            }
            group = self
                .db
                .group(id)
                .and_then(|g| g.parent().map(|parent| parent.id()));
        }
        false
    }

    /// The state of `field` of the entry `uuid`.
    #[must_use]
    pub fn state(&self, uuid: KdbxUuid, field: &str) -> EntryState {
        let Some(entry) = self.entry(uuid) else {
            return EntryState::Missing;
        };
        if self.deleted(&entry) {
            return EntryState::Deleted;
        }
        match entry.fields.get(field) {
            None => EntryState::FieldMissing,
            Some(value) if !readable(field, value.is_protected()) => EntryState::FieldRefused,
            Some(_) => EntryState::Ok {
                user: entry.get_username().map(str::to_owned),
            },
        }
    }

    /// Seals `field` of the entry `uuid` under `permit`. The permit is used
    /// up either way.
    ///
    /// # Errors
    ///
    /// [`VaultError::EntryMissing`], [`VaultError::EntryDeleted`],
    /// [`VaultError::FieldMissing`] or [`VaultError::FieldRefused`].
    pub fn read(
        &self,
        permit: Permit,
        uuid: KdbxUuid,
        field: &str,
    ) -> Result<Delivery, VaultError> {
        match self.state(uuid, field) {
            EntryState::Ok { .. } => {}
            EntryState::Missing => return Err(VaultError::EntryMissing),
            EntryState::Deleted => return Err(VaultError::EntryDeleted),
            EntryState::FieldMissing => return Err(VaultError::FieldMissing),
            EntryState::FieldRefused => return Err(VaultError::FieldRefused),
        }
        let entry = self.entry(uuid).ok_or(VaultError::EntryMissing)?;
        let value = entry.fields.get(field).ok_or(VaultError::FieldMissing)?;
        let sealed = Sealed::from_vec(value.get().as_bytes().to_vec());
        Ok(Delivery::seal(permit, sealed))
    }

    /// Entries whose title, user name, URL or tags contain `query`, case
    /// ignored, at most `limit`. A password or any other field is never
    /// searched (S5).
    #[must_use]
    pub fn search(&self, query: &str, limit: usize) -> Vec<EntrySummary> {
        let query = query.to_lowercase();
        let mut found: Vec<EntrySummary> = self
            .db
            .iter_all_entries()
            .filter(|entry| {
                let in_text =
                    |text: Option<&str>| text.is_some_and(|t| t.to_lowercase().contains(&query));
                in_text(entry.get_title())
                    || in_text(entry.get_username())
                    || in_text(entry.get_url())
                    || entry.tags.iter().any(|t| t.to_lowercase().contains(&query))
            })
            .map(|entry| {
                let mut secret_fields: Vec<String> = entry
                    .fields
                    .iter()
                    .filter(|(name, value)| readable(name, value.is_protected()))
                    .map(|(name, _)| name.clone())
                    .collect();
                secret_fields.sort();
                EntrySummary {
                    uuid: KdbxUuid::from_uuid(entry.id().uuid()),
                    title: entry.get_title().unwrap_or_default().to_owned(),
                    user: entry.get_username().map(str::to_owned),
                    url: entry.get_url().map(str::to_owned),
                    tags: entry.tags.clone(),
                    deleted: self.deleted(&entry),
                    secret_fields,
                }
            })
            .collect();
        found.sort_by(|a, b| a.title.cmp(&b.title).then(a.uuid.cmp(&b.uuid)));
        found.truncate(limit);
        found
    }
}
