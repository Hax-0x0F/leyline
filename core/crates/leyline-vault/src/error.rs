//! Why a vault value or its metadata could not be read.

use std::fmt;
use std::io;

/// Why a vault could not be opened or read. Every library error maps to a
/// fixed variant: no message from a parser, which could quote a value, is
/// ever kept.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum VaultError {
    /// The path is not a regular file (a folder, a pipe, a device).
    NotAFile,
    /// The file is larger than the limit.
    TooLarge,
    /// The file could not be read, or changed while it was read. A partial
    /// read never makes an entry look missing.
    Io(io::ErrorKind),
    /// The file is not a KDBX database.
    NotKdbx,
    /// A KDBX version, cipher, KDF or compression that is not supported.
    Unsupported,
    /// The KDF settings would cost more memory or time than the limits
    /// allow, so the key was not derived.
    KdfTooCostly,
    /// The password or key file is wrong, or the file is damaged. KDBX 3.1
    /// cannot tell these apart.
    WrongKeyOrDamaged,
    /// The key file could not be read.
    KeyFile,
    /// Two entries or groups have the same UUID, so the database is not
    /// used at all.
    DuplicateIds,
    /// The password given to unlock is not UTF-8.
    PasswordNotText,
    /// No entry has this UUID.
    EntryMissing,
    /// The entry is in the recycle bin.
    EntryDeleted,
    /// The entry has no such field.
    FieldMissing,
    /// The field is not one that is read as a secret: notes, TOTP, the user
    /// name, the title, the URL, or a field that is not protected (decided on
    /// 2026-12-02, O2).
    FieldRefused,
    /// The vault was not unlocked.
    Locked,
}

impl fmt::Display for VaultError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        let text = match self {
            VaultError::NotAFile => "the database path is not a regular file",
            VaultError::TooLarge => "the database file is too large",
            VaultError::Io(_) => "the database file could not be read",
            VaultError::NotKdbx => "the file is not a KeePass database",
            VaultError::Unsupported => {
                "the database uses a format or setting that is not supported"
            }
            VaultError::KdfTooCostly => {
                "the database's key derivation settings exceed the limits, so it was not opened"
            }
            VaultError::WrongKeyOrDamaged => {
                "the password or key file is wrong, or the file is damaged"
            }
            VaultError::KeyFile => "the key file could not be read",
            VaultError::DuplicateIds => "two entries or groups in the database have the same UUID",
            VaultError::PasswordNotText => "the password is not valid text",
            VaultError::EntryMissing => "no entry has this UUID",
            VaultError::EntryDeleted => "the entry is in the recycle bin",
            VaultError::FieldMissing => "the entry has no such field",
            VaultError::FieldRefused => "this field is not read as a secret",
            VaultError::Locked => "the database is locked",
        };
        f.write_str(text)
    }
}

impl std::error::Error for VaultError {}
