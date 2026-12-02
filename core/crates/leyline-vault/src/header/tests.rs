use super::*;

/// A KDBX 4 header with these variant-dictionary items, then the end field.
fn kdbx4(items: &[(&[u8], &[u8])], kdf: [u8; 16]) -> Vec<u8> {
    let mut dict = vec![0x00, 0x01];
    let mut item = |kind: u8, key: &[u8], value: &[u8]| {
        dict.push(kind);
        dict.extend(u32::try_from(key.len()).expect("short").to_le_bytes());
        dict.extend(key);
        dict.extend(u32::try_from(value.len()).expect("short").to_le_bytes());
        dict.extend(value);
    };
    item(0x42, b"$UUID", &kdf);
    for (key, value) in items {
        item(if value.len() == 4 { 0x04 } else { 0x05 }, key, value);
    }
    dict.push(0);
    let mut out = Vec::new();
    out.extend(SIG1.to_le_bytes());
    out.extend(SIG2_KDBX.to_le_bytes());
    out.extend(1u16.to_le_bytes());
    out.extend(4u16.to_le_bytes());
    out.push(11);
    out.extend(u32::try_from(dict.len()).expect("short").to_le_bytes());
    out.extend(dict);
    out.push(0);
    out.extend(4u32.to_le_bytes());
    out.extend([0x0d, 0x0a, 0x0d, 0x0a]);
    out
}

fn argon2(memory: u64, iterations: u64, lanes: u32) -> Vec<u8> {
    kdbx4(
        &[
            (b"M", &memory.to_le_bytes()),
            (b"I", &iterations.to_le_bytes()),
            (b"P", &lanes.to_le_bytes()),
        ],
        ARGON2ID,
    )
}

fn kdbx3(rounds: u64) -> Vec<u8> {
    let mut out = Vec::new();
    out.extend(SIG1.to_le_bytes());
    out.extend(SIG2_KDBX.to_le_bytes());
    out.extend(1u16.to_le_bytes());
    out.extend(3u16.to_le_bytes());
    out.push(6);
    out.extend(8u16.to_le_bytes());
    out.extend(rounds.to_le_bytes());
    out.push(0);
    out.extend(4u16.to_le_bytes());
    out.extend([0x0d, 0x0a, 0x0d, 0x0a]);
    out
}

#[test]
fn ordinary_settings_pass() {
    let limits = KdfLimits::default();
    let header = check(&argon2(64 << 20, 10, 4), &limits).expect("ok");
    assert_eq!(header.major, 4);
    assert!(check(&kdbx3(6_000_000), &limits).is_ok());
    let aes4 = kdbx4(&[(b"R", &6_000_000u64.to_le_bytes())], AES_KDF_4);
    assert!(check(&aes4, &limits).is_ok());
}

#[test]
fn runaway_settings_are_refused_before_deriving() {
    let limits = KdfLimits::default();
    for data in [
        argon2(64 << 30, 2, 1),
        argon2(64 << 20, 1_000_000, 1),
        argon2(64 << 20, 2, 64),
        argon2(1 << 30, 200, 1),
        kdbx3(u64::MAX),
    ] {
        assert_eq!(check(&data, &limits), Err(VaultError::KdfTooCostly));
    }
}

#[test]
fn other_files_are_not_kdbx() {
    let limits = KdfLimits::default();
    assert_eq!(check(b"", &limits), Err(VaultError::NotKdbx));
    assert_eq!(
        check(b"not a database at all", &limits),
        Err(VaultError::NotKdbx)
    );
    let mut kdb1 = Vec::new();
    kdb1.extend(SIG1.to_le_bytes());
    kdb1.extend(SIG2_KDB1.to_le_bytes());
    kdb1.extend([0; 8]);
    assert_eq!(check(&kdb1, &limits), Err(VaultError::Unsupported));
    // Every truncation up to the end of the KDF field is refused, never
    // read past. (The check stops after that field; the end field and the
    // rest are keepass-rs's to check.)
    let full = argon2(64 << 20, 10, 4);
    for end in 0..full.len() - 9 {
        assert!(check(&full[..end], &limits).is_err(), "{end}");
    }
}

#[test]
fn an_unknown_kdf_is_unsupported() {
    let data = kdbx4(&[], [7; 16]);
    assert_eq!(
        check(&data, &KdfLimits::default()),
        Err(VaultError::Unsupported)
    );
}
