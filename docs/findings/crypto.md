# Cryptography on connections

What the news of late 2026 changes for keys and key exchange on SSH, web and
RDP connections, and which facts each library gives Leyline. Issues #48 to #51
come from it.

## RSA-2048 was not broken in late 2026

No public result breaks RSA-2048. Between 29 November and 2 December 2026,
research on a quantum algorithm against Module and Ring LWE (the mathematics
under ML-KEM and ML-DSA) led to rumours that RSA-2048 had fallen. The
Cryptography Incident Review Group found the attack far beyond ML-KEM-512 in
scale, with no better classical attack, and said nothing about RSA. NCSC kept
its advice and dates. A joint statement of ONCD, NSA and CISA said the
advances are no immediate and widespread threat. NSA advised moving to
post-quantum cryptography now, with RSA-3072 as an interim step. Nothing new
appeared on 3 or 4 December.

- Evidence: [CIRG statement](https://cirg.org/statements/1/) (30 November), [NCSC statement](https://ncsc.gov.uk/news/ncsc-statement-on-recent-post-quantum-cryptography-research) (1 December), [joint statement](https://www.cisa.gov/news-events/news/joint-statement-recent-advances-cryptographic-and-cybersecurity-capabilities) (2 December). The NSA advisory returned 403; its content is from [The Record](https://therecord.media/cisa-oncd-nsa-cryptography-warnings-quantum-resistance-guidance) (updated 3 December). All checked on 2026-12-04.
- Confidence: confirmed (2026-12-04) for the statements; the NSA details are likely.

## RSA and ECC are deprecated after 2030 and disallowed after 2035

NIST IR 8547, final on 27 October 2026, deprecates quantum-vulnerable
algorithms (RSA, ECDSA, EdDSA, DH) after 2030 and disallows them after 2035.
A host key or certificate is attacked only at connection time, so an RSA-2048
key is fine today. A classic key exchange can be recorded now and decrypted
later, which matters most where passwords or configuration cross the link.

- Evidence: [NIST news](https://www.nist.gov/news-events/news/2026/10/nist-report-provides-guidelines-transition-post-quantum-cryptography) (27 October 2026). The date table is from a [CSA summary](https://labs.cloudsecurityalliance.org/research/csa-research-note-nist-ir8547-pqc-transition-20261030-csa-st/), because csrc.nist.gov returned 522. Checked on 2026-12-04.
- Confidence: likely, until the NIST document itself is read.

## OpenSSH 10 negotiates post-quantum key exchange and warns without it

OpenSSH 10.0 uses `mlkem768x25519-sha256` by default and removed DSA. Since
10.1 the client warns on each connection whose key exchange is not
post-quantum (`WarnWeakCrypto`). Old devices that a person cannot change will
show this warning in every terminal. The macOS 27.2.1 system client is
OpenSSH 10.5p1, so Leyline's SSH tabs get both without any setting.

- Evidence: [OpenSSH release notes](https://www.openssh.org/releasenotes.html), checked on 2026-12-04; `ssh -V` on macOS 27.2.1 printed `OpenSSH_10.5p1, LibreSSL 3.3.6`.
- Confidence: confirmed (2026-12-04)

## What each library tells Leyline

- SSH: `ssh-keygen -lf` gives a host key's type and size, and `ssh -v` prints the negotiated key exchange (`debug1: kex: algorithm:`).
- Web: `WKWebView.serverTrust` gives the certificate chain, and `SecKeyCopyAttributes` the key size. WKWebView does not expose the TLS version or group. No public API for the negotiated group was found.
- RDP: FreeRDP 3's certificate callbacks give the chain as PEM, so the key size can be read. No callback gives the negotiated TLS group.

- Evidence: research on 2026-12-04 from Apple's documentation and [freerdp.h](https://github.com/FreeRDP/FreeRDP/blob/master/include/freerdp/freerdp.h) (master). None of it was run in Leyline yet.
- Confidence: likely
