//! The outer header of a KDBX file, read before any key is derived, so a
//! file that asks for runaway KDF memory or time is refused first.
//!
//! Only what the limits need is read: the signatures, the version, and the
//! KDF settings (KDBX 3.1 `TransformRounds`; KDBX 4 `KdfParameters`). The
//! header is not authenticated yet at this point; that is fine, since this
//! only refuses, and keepass-rs checks the header's hash or HMAC itself.
//!
//! **The settings checked must be the ones keepass-rs uses.** keepass-rs
//! reads every header field up to the end field and keeps the last copy of
//! a repeated one, and the header's hash is not keyed, so anyone who can
//! write the file can add a second KDF field after a harmless one. A header
//! that repeats any field, or a KDF dictionary that repeats any key, is
//! therefore refused, and the whole header is read up to its end field.

use crate::error::VaultError;

const SIG1: u32 = 0x9AA2_D903;
const SIG2_KDBX: u32 = 0xB54B_FB67;
const SIG2_KDB1: u32 = 0xB54B_FB65;

const AES_KDF_3: [u8; 16] = uuid_bytes("c9d9f39a-628a-4460-bf74-0d08c18a4fea");
const AES_KDF_4: [u8; 16] = uuid_bytes("7c02bb82-79a7-4ac0-927d-114a00648238");
const ARGON2D: [u8; 16] = uuid_bytes("ef636ddf-8c29-444b-91f7-a9a403e30a0c");
const ARGON2ID: [u8; 16] = uuid_bytes("9e298b19-56db-4773-b23d-fc3ec6f0a1e6");

/// The most a database may ask the key derivation for. A file over any
/// limit is refused before the key is derived (S7).
///
/// The defaults allow `KeePassXC`'s own defaults with a wide margin (see
/// `leyline-vault/README.md`, "KDF limits", for the measured values) and
/// stop a file that asks for gigabytes or minutes.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct KdfLimits {
    /// Argon2 memory, in bytes.
    pub argon2_memory: u64,
    /// Argon2 lanes.
    pub argon2_lanes: u32,
    /// Argon2 iterations.
    pub argon2_iterations: u64,
    /// Argon2 work: iterations times memory in MiB.
    pub argon2_work: u64,
    /// AES-KDF rounds.
    pub aes_rounds: u64,
}

impl Default for KdfLimits {
    fn default() -> Self {
        KdfLimits {
            argon2_memory: 1 << 30,
            argon2_lanes: 16,
            argon2_iterations: 256,
            argon2_work: 16 * 1024,
            aes_rounds: 1 << 30,
        }
    }
}

/// The KDF a header asks for.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Kdf {
    /// AES-KDF with this many rounds.
    Aes {
        /// Rounds.
        rounds: u64,
    },
    /// Argon2d or Argon2id.
    Argon2 {
        /// Memory in bytes.
        memory: u64,
        /// Iterations.
        iterations: u64,
        /// Lanes.
        lanes: u32,
    },
}

/// What the header says, as far as the limits need.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Header {
    /// The major version: 3 or 4.
    pub major: u16,
    /// The minor version.
    pub minor: u16,
    /// The KDF.
    pub kdf: Kdf,
}

/// Reads the header of `data` and checks it against `limits`.
///
/// # Errors
///
/// [`VaultError::NotKdbx`], [`VaultError::Unsupported`] (KDB 1, an unknown
/// version or KDF), or [`VaultError::KdfTooCostly`].
pub fn check(data: &[u8], limits: &KdfLimits) -> Result<Header, VaultError> {
    let header = read(data)?;
    match header.kdf {
        Kdf::Aes { rounds } if rounds > limits.aes_rounds => Err(VaultError::KdfTooCostly),
        Kdf::Argon2 {
            memory,
            iterations,
            lanes,
        } if memory > limits.argon2_memory
            || lanes > limits.argon2_lanes
            || iterations > limits.argon2_iterations
            || iterations.saturating_mul(memory >> 20) > limits.argon2_work =>
        {
            Err(VaultError::KdfTooCostly)
        }
        _ => Ok(header),
    }
}

struct Reader<'a> {
    data: &'a [u8],
    at: usize,
}

impl<'a> Reader<'a> {
    fn take(&mut self, n: usize) -> Result<&'a [u8], VaultError> {
        let end = self.at.checked_add(n).ok_or(VaultError::NotKdbx)?;
        let bytes = self.data.get(self.at..end).ok_or(VaultError::NotKdbx)?;
        self.at = end;
        Ok(bytes)
    }

    fn u8(&mut self) -> Result<u8, VaultError> {
        Ok(self.take(1)?[0])
    }

    fn u16(&mut self) -> Result<u16, VaultError> {
        Ok(u16::from_le_bytes(
            self.take(2)?.try_into().map_err(|_| VaultError::NotKdbx)?,
        ))
    }

    fn u32(&mut self) -> Result<u32, VaultError> {
        Ok(u32::from_le_bytes(
            self.take(4)?.try_into().map_err(|_| VaultError::NotKdbx)?,
        ))
    }
}

fn read(data: &[u8]) -> Result<Header, VaultError> {
    let mut r = Reader { data, at: 0 };
    if r.u32()? != SIG1 {
        return Err(VaultError::NotKdbx);
    }
    match r.u32()? {
        SIG2_KDBX => {}
        SIG2_KDB1 => return Err(VaultError::Unsupported),
        _ => return Err(VaultError::NotKdbx),
    }
    let minor = r.u16()?;
    let major = r.u16()?;
    let kdf = match major {
        3 => kdbx3(&mut r)?,
        4 => kdbx4(&mut r)?,
        _ => return Err(VaultError::Unsupported),
    };
    Ok(Header { major, minor, kdf })
}

/// KDBX 3.1: fields with a 2-byte size; AES-KDF only, rounds in field 6.
fn kdbx3(r: &mut Reader<'_>) -> Result<Kdf, VaultError> {
    let mut seen = [false; 256];
    let mut rounds = None;
    loop {
        let id = r.u8()?;
        let size = usize::from(r.u16()?);
        let value = r.take(size)?;
        once(&mut seen, id)?;
        match id {
            0 => break,
            6 => {
                let bytes: [u8; 8] = value.try_into().map_err(|_| VaultError::NotKdbx)?;
                rounds = Some(u64::from_le_bytes(bytes));
            }
            _ => {}
        }
    }
    rounds
        .map(|rounds| Kdf::Aes { rounds })
        .ok_or(VaultError::NotKdbx)
}

/// KDBX 4: fields with a 4-byte size up to the end field; the KDF in field
/// 11, a variant dictionary.
fn kdbx4(r: &mut Reader<'_>) -> Result<Kdf, VaultError> {
    let mut seen = [false; 256];
    let mut kdf = None;
    loop {
        let id = r.u8()?;
        let size = usize::try_from(r.u32()?).map_err(|_| VaultError::NotKdbx)?;
        let value = r.take(size)?;
        once(&mut seen, id)?;
        match id {
            0 => break,
            11 => kdf = Some(kdf_parameters(value)?),
            _ => {}
        }
    }
    kdf.ok_or(VaultError::NotKdbx)
}

/// Refuses a header field that came before: keepass-rs would use the last
/// copy, and the check must see the one it uses.
fn once(seen: &mut [bool; 256], id: u8) -> Result<(), VaultError> {
    let slot = &mut seen[usize::from(id)];
    if *slot {
        return Err(VaultError::NotKdbx);
    }
    *slot = true;
    Ok(())
}

fn kdf_parameters(data: &[u8]) -> Result<Kdf, VaultError> {
    let mut r = Reader { data, at: 0 };
    // Version 1.x: the high byte is the major version.
    if r.u16()? >> 8 != 1 {
        return Err(VaultError::Unsupported);
    }
    let (mut kind, mut rounds, mut memory, mut iterations, mut lanes) =
        (None, None, None, None, None);
    let mut keys: Vec<&[u8]> = Vec::new();
    loop {
        let kind_byte = r.u8()?;
        if kind_byte == 0 {
            break;
        }
        let key_len = usize::try_from(r.u32()?).map_err(|_| VaultError::NotKdbx)?;
        let key = r.take(key_len)?;
        let value_len = usize::try_from(r.u32()?).map_err(|_| VaultError::NotKdbx)?;
        let value = r.take(value_len)?;
        // A repeated key may be read differently by keepass-rs.
        if keys.contains(&key) {
            return Err(VaultError::NotKdbx);
        }
        keys.push(key);
        let number = || -> Option<u64> {
            match value.len() {
                4 => Some(u64::from(u32::from_le_bytes(value.try_into().ok()?))),
                8 => Some(u64::from_le_bytes(value.try_into().ok()?)),
                _ => None,
            }
        };
        match key {
            b"$UUID" => kind = Some(<[u8; 16]>::try_from(value).map_err(|_| VaultError::NotKdbx)?),
            b"R" => rounds = number(),
            b"M" => memory = number(),
            b"I" => iterations = number(),
            b"P" => lanes = number(),
            _ => {}
        }
    }
    match kind.ok_or(VaultError::NotKdbx)? {
        AES_KDF_3 | AES_KDF_4 => Ok(Kdf::Aes {
            rounds: rounds.ok_or(VaultError::NotKdbx)?,
        }),
        ARGON2D | ARGON2ID => Ok(Kdf::Argon2 {
            memory: memory.ok_or(VaultError::NotKdbx)?,
            iterations: iterations.ok_or(VaultError::NotKdbx)?,
            // A lane count that does not fit is over any limit.
            lanes: u32::try_from(lanes.ok_or(VaultError::NotKdbx)?).unwrap_or(u32::MAX),
        }),
        _ => Err(VaultError::Unsupported),
    }
}

/// The 16 bytes of a UUID written as text, at compile time.
const fn uuid_bytes(text: &str) -> [u8; 16] {
    let text = text.as_bytes();
    let mut out = [0u8; 16];
    let (mut i, mut o) = (0, 0);
    while i < text.len() {
        if text[i] == b'-' {
            i += 1;
            continue;
        }
        out[o] = hex(text[i]) << 4 | hex(text[i + 1]);
        o += 1;
        i += 2;
    }
    out
}

const fn hex(c: u8) -> u8 {
    match c {
        b'0'..=b'9' => c - b'0',
        b'a'..=b'f' => c - b'a' + 10,
        _ => panic!("not a hex digit"),
    }
}

#[cfg(test)]
mod tests;
