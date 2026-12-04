//! The server's identity: SHA-256 of its certificate, or of its public key
//! (the DER SubjectPublicKeyInfo), as ADR 0008's first connection describes.
//! A pinned public key survives a certificate renewal with the same key.

/// The two fingerprints of one certificate.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Fingerprints {
    pub certificate: [u8; 32],
    pub public_key: [u8; 32],
}

impl Fingerprints {
    pub fn from_der(der: &[u8], sha256: impl Fn(&[u8]) -> [u8; 32]) -> Result<Self, String> {
        let spki =
            subject_public_key_info(der).ok_or("cannot read the certificate's public key")?;
        Ok(Fingerprints {
            certificate: sha256(der),
            public_key: sha256(spki),
        })
    }

    /// Which of the two the expected value matches, if any.
    pub fn matches(&self, expected: &[u8; 32]) -> Option<&'static str> {
        if ct_eq(&self.certificate, expected) {
            Some("certificate")
        } else if ct_eq(&self.public_key, expected) {
            Some("public key")
        } else {
            None
        }
    }
}

fn ct_eq(a: &[u8; 32], b: &[u8; 32]) -> bool {
    a.iter().zip(b).fold(0u8, |acc, (x, y)| acc | (x ^ y)) == 0
}

/// Upper-case hex with colons, as people compare it.
pub fn hex(bytes: &[u8]) -> String {
    bytes
        .iter()
        .map(|b| format!("{b:02X}"))
        .collect::<Vec<_>>()
        .join(":")
}

/// Accepts 64 hex digits, with or without colons or spaces, and an optional
/// `sha256:` prefix.
pub fn parse_expected(s: &str) -> Result<[u8; 32], String> {
    let s = s.trim();
    let s = s
        .strip_prefix("sha256:")
        .or_else(|| s.strip_prefix("SHA256:"))
        .unwrap_or(s);
    let digits: Vec<u8> = s.bytes().filter(|c| !matches!(c, b':' | b' ')).collect();
    if digits.len() != 64 {
        return Err(format!(
            "a SHA-256 fingerprint has 64 hex digits, this one has {}",
            digits.len()
        ));
    }
    let mut out = [0u8; 32];
    for (i, pair) in digits.chunks(2).enumerate() {
        let txt = std::str::from_utf8(pair).map_err(|_| "not hex")?;
        out[i] = u8::from_str_radix(txt, 16).map_err(|_| format!("not hex: {txt}"))?;
    }
    Ok(out)
}

/// One DER element: (tag, header length, content length).
fn element(d: &[u8]) -> Option<(u8, usize, usize)> {
    let tag = *d.first()?;
    let first = *d.get(1)? as usize;
    if first < 0x80 {
        return Some((tag, 2, first));
    }
    let n = first & 0x7f;
    if n == 0 || n > 4 {
        return None;
    }
    let mut len = 0usize;
    for i in 0..n {
        len = (len << 8) | *d.get(2 + i)? as usize;
    }
    Some((tag, 2 + n, len))
}

/// Splits `d` into its first element (whole, with header) and the rest.
fn take(d: &[u8]) -> Option<(&[u8], &[u8])> {
    let (_, h, l) = element(d)?;
    let end = h.checked_add(l)?;
    (end <= d.len()).then(|| d.split_at(end))
}

fn content(d: &[u8]) -> Option<&[u8]> {
    let (_, h, l) = element(d)?;
    d.get(h..h.checked_add(l)?)
}

/// Certificate ::= SEQUENCE { tbsCertificate, ... }
/// TBSCertificate ::= SEQUENCE { [0] version OPTIONAL, serialNumber,
///   signature, issuer, validity, subject, subjectPublicKeyInfo, ... }
pub fn subject_public_key_info(der: &[u8]) -> Option<&[u8]> {
    let (cert, _) = take(der)?;
    let (tbs, _) = take(content(cert)?)?;
    let mut rest = content(tbs)?;
    if *rest.first()? == 0xA0 {
        rest = take(rest)?.1; // version
    }
    for _ in 0..5 {
        rest = take(rest)?.1; // serial, signature, issuer, validity, subject
    }
    let (spki, _) = take(rest)?;
    (spki.first() == Some(&0x30)).then_some(spki)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_fingerprints() {
        let want = [0xABu8; 32];
        let colons = hex(&want);
        assert_eq!(parse_expected(&colons).unwrap(), want);
        assert_eq!(
            parse_expected(&format!("sha256:{}", "ab".repeat(32))).unwrap(),
            want
        );
        assert!(parse_expected("abcd").is_err());
        assert!(parse_expected(&"zz".repeat(32)).is_err());
    }

    #[test]
    fn walks_a_minimal_certificate() {
        // SEQ { SEQ { [0]{INT 2}, INT 1, SEQ{}, SEQ{}, SEQ{}, SEQ{}, SEQ{05 00} } }
        let spki = [0x30, 0x02, 0x05, 0x00];
        let mut tbs = vec![0xA0, 0x03, 0x02, 0x01, 0x02, 0x02, 0x01, 0x01];
        tbs.extend_from_slice(&[0x30, 0x00, 0x30, 0x00, 0x30, 0x00, 0x30, 0x00]);
        tbs.extend_from_slice(&spki);
        let mut tbs_el = vec![0x30, tbs.len() as u8];
        tbs_el.extend_from_slice(&tbs);
        let mut cert = vec![0x30, tbs_el.len() as u8];
        cert.extend_from_slice(&tbs_el);
        assert_eq!(subject_public_key_info(&cert), Some(&spki[..]));
        assert_eq!(subject_public_key_info(&cert[..cert.len() - 1]), None);
    }

    #[test]
    fn matches_either_fingerprint() {
        let f = Fingerprints {
            certificate: [1; 32],
            public_key: [2; 32],
        };
        assert_eq!(f.matches(&[1; 32]), Some("certificate"));
        assert_eq!(f.matches(&[2; 32]), Some("public key"));
        assert_eq!(f.matches(&[3; 32]), None);
    }
}
