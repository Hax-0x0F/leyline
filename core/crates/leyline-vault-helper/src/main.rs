//! Leyline's vault helper (ADR 0004): one process for each vault, started
//! by `leyline-helpers`, speaking `leyline-vault-protocol` on its standard
//! input and output. It never links the workspace code.
//!
//! - **KDBX:** the first request opens the database (`kdbx-open`, with the password in a value frame); the helper keeps the opened database and answers until its input ends.
//! - **Vaultwarden:** the first request sets up `bw` (`bw-start`); the helper keeps the session key while unlocked and answers until its input ends.
//!
//! One helper runs for each vault while it is unlocked; locking ends it, and
//! its memory goes with it (decided on 2026-12-02). It gives metadata, and a
//! value only through a delivery.
//!
//! Hardening: no core files (`RLIMIT_CORE` 0), and on Linux not dumpable,
//! so other processes cannot attach to it. On macOS the hardened runtime of
//! a signed release, without `get-task-allow`, does that. Same-user malware
//! is out of scope.

use std::io::{self, Read, Write};
use std::process::ExitCode;

use leyline_sealed::{Delivery, PermitIssuer, Sealed, TargetId};
use leyline_vault::{
    BwConfig, BwVault, EntryState, KdbxFile, KdbxUnlock, KdbxUuid, OpenKdbx, VaultError,
};
use leyline_vault_protocol::{
    Frame, ItemState, Op, Outcome, Request, Response, Summary, ValueFrameSink, VaultRef,
    read_frame, read_message, write_message,
};

/// The helper's own targets: values it receives are sealed for these
/// before they reach a database or `bw`, and values it sends leave through
/// `OUT`.
const UNLOCK: TargetId = TargetId::from_digest([0xa1; 32]);
const SESSION: TargetId = TargetId::from_digest([0xa2; 32]);
const OUT: TargetId = TargetId::from_digest([0xa3; 32]);

fn main() -> ExitCode {
    harden();
    let mut input = io::stdin().lock();
    let mut output = io::stdout().lock();
    let mut helper = Helper {
        issuer: PermitIssuer::new(),
        output: &mut output,
    };
    let Ok(first) = read_message::<Request>(&mut input) else {
        return ExitCode::FAILURE;
    };
    let result = match first.op {
        Op::KdbxOpen { .. } => helper.kdbx(first, &mut input),
        Op::BwStart { .. } => helper.bw(first, &mut input),
        Op::Hardening => helper.answer(first.id, None, hardening()),
        _ => helper.answer(first.id, None, error("protocol")),
    };
    if result.is_ok() {
        ExitCode::SUCCESS
    } else {
        ExitCode::FAILURE
    }
}

/// No core files; on Linux, not dumpable. Failures are reported by
/// `hardening` when asked, never ignored silently by tests.
fn harden() {
    use rustix::process::{Resource, Rlimit, setrlimit};
    let _ = setrlimit(
        Resource::Core,
        Rlimit {
            current: Some(0),
            maximum: Some(0),
        },
    );
    #[cfg(target_os = "linux")]
    let _ = rustix::process::set_dumpable_behavior(rustix::process::DumpableBehavior::NotDumpable);
}

fn hardening() -> Outcome {
    let limit = rustix::process::getrlimit(rustix::process::Resource::Core);
    #[cfg(target_os = "linux")]
    let dumpable = rustix::process::dumpable_behavior()
        .ok()
        .map(|d| d != rustix::process::DumpableBehavior::NotDumpable);
    #[cfg(not(target_os = "linux"))]
    let dumpable = None;
    Outcome::Hardening {
        core_limit: limit.current.unwrap_or(u64::MAX),
        dumpable,
    }
}

fn error(code: &str) -> Outcome {
    Outcome::Error {
        code: code.to_owned(),
    }
}

/// A fixed code for an error: the variant's name, never its contents.
fn vault_error(e: VaultError) -> Outcome {
    match e {
        VaultError::Io(_) => error("Io"),
        other => error(&format!("{other:?}")),
    }
}

struct Helper<'a> {
    issuer: PermitIssuer,
    output: &'a mut dyn Write,
}

/// The value frame that must follow a request that takes one.
fn read_value(input: &mut dyn Read) -> Option<Sealed> {
    match read_frame(input) {
        Ok(Frame::Value(value)) => Some(value),
        _ => None,
    }
}

impl Helper<'_> {
    fn answer(&mut self, id: u64, reference: Option<VaultRef>, outcome: Outcome) -> io::Result<()> {
        write_message(
            self.output,
            &Response {
                id,
                reference,
                outcome,
            },
        )
        .map_err(|_| io::Error::from(io::ErrorKind::BrokenPipe))
    }

    /// Sends a value: the response, then the delivery into a value frame.
    fn send_value(&mut self, id: u64, reference: VaultRef, delivery: Delivery) -> io::Result<()> {
        self.answer(id, Some(reference), Outcome::Value)?;
        let receipt = delivery.deliver(&mut ValueFrameSink::new(OUT, self.output));
        let ok = receipt.outcome() == leyline_sealed::Outcome::Delivered;
        let _ = self.issuer.settle(receipt);
        if ok {
            Ok(())
        } else {
            Err(io::Error::from(io::ErrorKind::BrokenPipe))
        }
    }

    fn kdbx(&mut self, first: Request, input: &mut dyn Read) -> io::Result<()> {
        let Op::KdbxOpen { path, key_file } = first.op else {
            return Err(io::Error::from(io::ErrorKind::InvalidInput));
        };
        let Some(password) = read_value(input) else {
            return self.answer(first.id, None, error("protocol"));
        };
        let mut file = KdbxFile::new(path);
        file.key_file = key_file.map(Into::into);
        let opened = file.read_file().and_then(|data| {
            let mut sink = KdbxUnlock::new(&file, data, UNLOCK);
            let receipt = Delivery::seal(self.issuer.issue(UNLOCK), password).deliver(&mut sink);
            let _ = self.issuer.settle(receipt);
            sink.finish()
        });
        let db = match opened {
            Ok(db) => db,
            Err(e) => return self.answer(first.id, None, vault_error(e)),
        };
        self.answer(first.id, None, Outcome::Done)?;
        // The database stays open until the input ends: the vault is locked.
        while let Ok(request) = read_message::<Request>(input) {
            self.kdbx_request(&db, request)?;
        }
        Ok(())
    }

    fn kdbx_request(&mut self, db: &OpenKdbx, request: Request) -> io::Result<()> {
        let reference = request.op.reference().cloned();
        let entry = |r: &VaultRef| match r {
            VaultRef::Kdbx { entry, field } => {
                KdbxUuid::parse(entry).ok().map(|u| (u, field.clone()))
            }
            VaultRef::Vaultwarden { .. } => None,
        };
        match request.op {
            Op::State { reference } => {
                let Some((uuid, field)) = entry(&reference) else {
                    return self.answer(request.id, Some(reference), error("BadReference"));
                };
                let state = match db.state(uuid, &field) {
                    EntryState::Ok { user } => ItemState::Ok { user },
                    EntryState::Missing => ItemState::Missing,
                    EntryState::Deleted => ItemState::Deleted,
                    EntryState::FieldMissing => ItemState::FieldMissing,
                    EntryState::FieldRefused => ItemState::FieldRefused,
                };
                self.answer(request.id, Some(reference), Outcome::State { state })
            }
            Op::Read { reference } => {
                let Some((uuid, field)) = entry(&reference) else {
                    return self.answer(request.id, Some(reference), error("BadReference"));
                };
                match db.read(self.issuer.issue(OUT), uuid, &field) {
                    Ok(delivery) => self.send_value(request.id, reference, delivery),
                    Err(e) => self.answer(request.id, Some(reference), vault_error(e)),
                }
            }
            Op::Search { query, limit } => {
                let items = db
                    .search(&query, limit)
                    .into_iter()
                    .map(|s| Summary {
                        id: s.uuid.to_string(),
                        title: s.title,
                        user: s.user,
                        urls: s.url.into_iter().collect(),
                        deleted: s.deleted,
                        secret_fields: s.secret_fields,
                    })
                    .collect();
                self.answer(request.id, None, Outcome::Items { items })
            }
            Op::Hardening => self.answer(request.id, None, hardening()),
            _ => self.answer(request.id, reference, error("protocol")),
        }
    }

    fn bw(&mut self, first: Request, input: &mut dyn Read) -> io::Result<()> {
        let Op::BwStart {
            program,
            root,
            ca_file,
        } = first.op
        else {
            return Err(io::Error::from(io::ErrorKind::InvalidInput));
        };
        let config = BwConfig {
            program: program.into(),
            root: root.into(),
            ca_file: ca_file.map(Into::into),
            timeout: leyline_vault::bw::DEFAULT_TIMEOUT,
            unlock_target: UNLOCK,
            session_target: SESSION,
        };
        let mut vault = match BwVault::new(config) {
            Ok(vault) => vault,
            Err(e) => return self.answer(first.id, None, vault_error(e)),
        };
        self.answer(first.id, None, Outcome::Done)?;
        while let Ok(request) = read_message::<Request>(input) {
            self.bw_request(&mut vault, request, input)?;
        }
        vault.lock();
        Ok(())
    }

    fn bw_request(
        &mut self,
        vault: &mut BwVault,
        request: Request,
        input: &mut dyn Read,
    ) -> io::Result<()> {
        let id = request.id;
        let done = |r: Result<(), VaultError>| r.map_or_else(vault_error, |()| Outcome::Done);
        match request.op {
            Op::BwServer { url } => {
                let outcome = done(vault.config_server(&url));
                self.answer(id, None, outcome)
            }
            Op::BwLogin { email } => {
                let Some(password) = read_value(input) else {
                    return self.answer(id, None, error("protocol"));
                };
                let delivery = Delivery::seal(self.issuer.issue(UNLOCK), password);
                let outcome = done(vault.login(&email, delivery));
                self.answer(id, None, outcome)
            }
            Op::BwUnlock => {
                let Some(password) = read_value(input) else {
                    return self.answer(id, None, error("protocol"));
                };
                let delivery = Delivery::seal(self.issuer.issue(UNLOCK), password);
                let outcome = done(vault.unlock(delivery));
                self.answer(id, None, outcome)
            }
            Op::BwLock => {
                vault.lock();
                self.answer(id, None, Outcome::Done)
            }
            Op::BwSync => {
                let outcome = done(vault.sync());
                self.answer(id, None, outcome)
            }
            Op::BwVersion => {
                let outcome = vault
                    .version()
                    .map_or_else(vault_error, |version| Outcome::Version { version });
                self.answer(id, None, outcome)
            }
            Op::BwStatus => {
                let outcome = match vault.status() {
                    Ok(status) => Outcome::Status {
                        status: format!("{status:?}").to_lowercase(),
                    },
                    Err(e) => vault_error(e),
                };
                self.answer(id, None, outcome)
            }
            Op::State { reference } => {
                let VaultRef::Vaultwarden { item, field } = &reference else {
                    return self.answer(id, Some(reference), error("BadReference"));
                };
                let state = match vault.item(item) {
                    Ok(summary) if summary.deleted => Ok(ItemState::Deleted),
                    Ok(summary) if summary.secret_fields.iter().any(|f| f == field) => {
                        Ok(ItemState::Ok { user: summary.user })
                    }
                    Ok(_) if matches!(field.as_str(), "username" | "totp" | "notes" | "uri") => {
                        Ok(ItemState::FieldRefused)
                    }
                    Ok(_) => Ok(ItemState::FieldMissing),
                    Err(VaultError::EntryMissing) => Ok(ItemState::Missing),
                    Err(VaultError::Ambiguous) => Ok(ItemState::Ambiguous),
                    Err(e) => Err(e),
                };
                let outcome = state.map_or_else(vault_error, |state| Outcome::State { state });
                self.answer(id, Some(reference), outcome)
            }
            Op::Read { reference } => {
                let VaultRef::Vaultwarden { item, field } = &reference else {
                    return self.answer(id, Some(reference), error("BadReference"));
                };
                match vault.read(self.issuer.issue(OUT), item, field) {
                    Ok(delivery) => self.send_value(id, reference, delivery),
                    Err(e) => self.answer(id, Some(reference), vault_error(e)),
                }
            }
            Op::Search { query, limit } => {
                let outcome = match vault.search(&query, limit) {
                    Ok(found) => Outcome::Items {
                        items: found
                            .into_iter()
                            .map(|s| Summary {
                                id: s.id,
                                title: s.name,
                                user: s.user,
                                urls: s.uris,
                                deleted: s.deleted,
                                secret_fields: s.secret_fields,
                            })
                            .collect(),
                    },
                    Err(e) => vault_error(e),
                };
                self.answer(id, None, outcome)
            }
            Op::Hardening => self.answer(id, None, hardening()),
            other => {
                let reference = other.reference().cloned();
                self.answer(id, reference, error("protocol"))
            }
        }
    }
}
