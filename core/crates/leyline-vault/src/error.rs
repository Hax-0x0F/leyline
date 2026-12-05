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
    /// More than one item has the id, so none is used.
    Ambiguous,
    /// The program's output is not what was expected.
    BadOutput,
    /// The program returned another item than the one asked for.
    WrongItem,
    /// A delivery named another target than this vault's.
    WrongTarget,
    /// The program did not finish in time and was stopped.
    Timeout,
    /// The program wrote more than the limit and was stopped.
    OutputTooLarge,
    /// The program ended with an error. Its messages are never kept.
    ProgramFailed,
    /// The program, or a folder on its path, can be changed by other
    /// users, or it is not an executable file owned by this user or root.
    ProgramUnsafe,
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
            VaultError::Locked => "the vault is locked",
            VaultError::Ambiguous => "more than one item has this id",
            VaultError::BadOutput => "the vault program's output was not understood",
            VaultError::WrongItem => "the vault program returned another item",
            VaultError::WrongTarget => "the value was not for this vault",
            VaultError::Timeout => "the vault program did not answer in time",
            VaultError::OutputTooLarge => "the vault program's output was too large",
            VaultError::ProgramFailed => "the vault program reported an error",
            VaultError::ProgramUnsafe => {
                "the vault program, or a folder on its path, can be changed by other users"
            }
        };
        f.write_str(text)
    }
}

impl std::error::Error for VaultError {}

#[cfg(feature = "reading")]
impl From<leyline_program_check::ProgramProblem> for VaultError {
    fn from(problem: leyline_program_check::ProgramProblem) -> Self {
        match problem {
            leyline_program_check::ProgramProblem::Unsafe => VaultError::ProgramUnsafe,
            leyline_program_check::ProgramProblem::Io(kind) => VaultError::Io(kind),
        }
    }
}
