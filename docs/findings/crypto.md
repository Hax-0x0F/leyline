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

- Evidence: [CIRG statement](https://cirg.org/statements/1/) (30 November), [NCSC statement](https://ncsc.gov.uk/news/ncsc-statement-on-recent-post-quantum-cryptography-research) (1 December), [joint statement](https://www.cisa.gov/news-events/news/joint-statement-recent-advances-cryptographic-and-cybersecurity-capabilities) (2 December). The NSA advisory returned 403. Its content is from [The Record](https://therecord.media/cisa-oncd-nsa-cryptography-warnings-quantum-resistance-guidance) (updated 3 December). All checked on 2026-12-04.
- Confidence: confirmed (2026-12-04) for the statements, and the NSA details are likely.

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
OpenSSH 10.5p1, so Leyline's SSH tabs negotiate post-quantum key exchange
without any setting. They do not show the warning: see the next finding.

- Evidence: [OpenSSH release notes](https://www.openssh.org/releasenotes.html), checked on 2026-12-04. `ssh -V` on macOS 27.2.1 printed `OpenSSH_10.5p1, LibreSSL 3.3.6`.
- Confidence: confirmed (2026-12-04)

## Leyline's tabs never show the post-quantum warning

OpenSSH logs the warning at level INFO. Leyline's SSH tab starts `ssh` with
`-E <log file>` and `LogLevel=VERBOSE`, so the three warning lines go to
that log file and never reach the terminal. The SFTP tab runs with
`LogLevel=ERROR`, which drops the warning. So a person never learns from
Leyline that a connection lacks post-quantum key exchange. A setting that
silences the warning for one resource (#51) would change nothing today.
`WarnWeakCrypto=no-pq-kex` turns off only this warning, and `no` turns off
all of them. The user decided on 2026-12-05 to record this and build no
setting for now.

- Evidence: a throwaway `sshd` of OpenSSH 10.5p1 on 127.0.0.1 with `KexAlgorithms curve25519-sha256`, on 2026-12-05. `ssh` printed the warning on standard error with the default level and wrote it to the `-E` file instead with `-E`. With `LogLevel=ERROR`, `ssh` and `sftp` printed nothing, and with `WarnWeakCrypto=no-pq-kex` the warning was gone. `man ssh_config` of OpenSSH 10.5p1 on macOS 27.2.1 describes `WarnWeakCrypto` and its `no-pq-kex` flag. `SSHCommand.arguments` and `SSHCommand.sftpArguments` hold the options.
- Confidence: confirmed (2026-12-05)

## Weak keys and signatures

NIST SP 800-131A Rev. 2 (March 2019), Table 2, disallows signature
generation below 112 bits of security strength: RSA with a modulus below
2048 bits, and DSA outside its listed sizes. Such keys stay allowed only to
verify old signatures. Section 9 disallows SHA-1 for signature generation,
except where protocol guidance allows it. OpenSSH 10.5p1 still connects to
an RSA host key from 1024 bits (`RequiredRSASize`, default 1024) and stops
below that. Leyline asks OpenSSH for `rsa-sha2-512` or `rsa-sha2-256` with
an RSA host key, so an SSH host key never brings a SHA-1 signature, and
Leyline does not confirm DSA host keys at all. The note for RSA below 2048
bits is the only one an SSH confirmation can show today (#48).

- Evidence: [NIST SP 800-131A Rev. 2](https://doi.org/10.6028/NIST.SP.800-131Ar2), PDF read on 2026-12-05. `man ssh_config` of OpenSSH 10.5p1 on macOS 27.2.1, read on 2026-12-05. `SSHPublicKey.hostKeyAlgorithms` and `SSHPublicKey.types`.
- Confidence: confirmed (2026-12-05)

## What each library tells Leyline

- SSH: `ssh-keygen -lf` gives a host key's type and size, and `ssh -v` prints the negotiated key exchange (`debug1: kex: algorithm:`).
- Web: `WKWebView.serverTrust` gives the certificate chain, and `SecKeyCopyAttributes` the key size. WKWebView does not expose the TLS version or group. No public API for the negotiated group was found.
- RDP: FreeRDP 3's certificate callbacks give the chain as PEM, so the key size can be read. No callback gives the negotiated TLS group.

- Evidence: research on 2026-12-04 from Apple's documentation and [freerdp.h](https://github.com/FreeRDP/FreeRDP/blob/master/include/freerdp/freerdp.h) (master). None of it was run in Leyline yet.
- Confidence: likely
