//! One-to-one conversions from the core's types to the plain types of this
//! crate. Nothing here decides anything: each function copies a value.

use leyline_core::message;
use leyline_core::model;
use leyline_core::{self as core, readable_path};

use crate::types::{
    AccessDetails, AccessProtocol, CheckReport, CheckSummary, Colour, ConflictKind, DraftFailure,
    Effect, EventSource, EventType, ExpectedIdentity, FactValue, GitOperationKind, KeyReference,
    Level, LoginMethod, LoginSuggestion, NotANoteReason, NoteDraft, NoteWriteError, OpenError,
    PlanResult, Problem, ProblemArg, ProblemArgValue, ProblemCounts, ProblemListJoin,
    ProblemPhrase, ProblemPhraseArg, ProblemText, ReadOnlyReason, ReferenceInfo, RelatedPlace,
    Relation, ResolvedHost, ResolvedLogin, ResolvedPort, ResolvedRoute, ResourceStatus,
    ResourceType, SecretKind, SecretReference, Severity, SpaceRef, SuspectedSecret, Unresolved,
    UnsafeKind, ValueSource, WorkspaceLimits, WriteRefusal,
};

/// Clamps a count to `u32` for the boundary. Counts this large cannot occur
/// within the core's limits, so clamping never hides a real value.
pub(crate) fn count(n: usize) -> u32 {
    u32::try_from(n).unwrap_or(u32::MAX)
}

fn count64(n: usize) -> u64 {
    u64::try_from(n).unwrap_or(u64::MAX)
}

fn size(n: u64) -> usize {
    usize::try_from(n).unwrap_or(usize::MAX)
}

impl From<&core::Limits> for WorkspaceLimits {
    fn from(limits: &core::Limits) -> Self {
        WorkspaceLimits {
            max_file_size: limits.max_file_size,
            max_total_size: limits.max_total_size,
            max_entries: count64(limits.max_entries),
            max_note_depth: count(limits.max_note_depth),
            max_path_length: count(limits.max_path_length),
            max_yaml_depth: count(limits.max_yaml_depth),
            max_yaml_nodes: count64(limits.max_yaml_nodes),
        }
    }
}

impl From<&WorkspaceLimits> for core::Limits {
    fn from(limits: &WorkspaceLimits) -> Self {
        core::Limits {
            max_file_size: limits.max_file_size,
            max_total_size: limits.max_total_size,
            max_entries: size(limits.max_entries),
            max_note_depth: size(limits.max_note_depth.into()),
            max_path_length: size(limits.max_path_length.into()),
            max_yaml_depth: size(limits.max_yaml_depth.into()),
            max_yaml_nodes: size(limits.max_yaml_nodes),
            // The shell does not open `.leyline` files yet (ADR 0015).
            ..core::Limits::default()
        }
    }
}

impl From<std::io::Error> for OpenError {
    fn from(error: std::io::Error) -> Self {
        use std::io::ErrorKind;
        let message = error.to_string();
        match error.kind() {
            ErrorKind::NotFound => OpenError::NotFound { message },
            ErrorKind::PermissionDenied => OpenError::PermissionDenied { message },
            ErrorKind::NotADirectory => OpenError::NotAFolder { message },
            _ => OpenError::Other { message },
        }
    }
}

pub(crate) fn severity(severity: core::Severity) -> Severity {
    match severity {
        core::Severity::Error => Severity::Error,
        core::Severity::Warning => Severity::Warning,
    }
}

fn list_join(join: message::Join) -> ProblemListJoin {
    match join {
        message::Join::List => ProblemListJoin::List,
        message::Join::Or => ProblemListJoin::Or,
        message::Join::Path => ProblemListJoin::Path,
    }
}

fn problem_phrase(phrase: &message::Phrase) -> ProblemPhrase {
    ProblemPhrase {
        id: phrase.template.id.to_owned(),
        english: phrase.template.english.to_owned(),
        args: phrase
            .args
            .iter()
            .map(|(name, value)| ProblemPhraseArg {
                name: (*name).to_owned(),
                value: value.clone(),
            })
            .collect(),
    }
}

pub(crate) fn problem_text(text: &message::Text) -> ProblemText {
    ProblemText {
        id: text.template.id.to_owned(),
        english: text.template.english.to_owned(),
        args: text
            .args
            .iter()
            .map(|(name, arg)| ProblemArg {
                name: (*name).to_owned(),
                value: match arg {
                    message::Arg::Value(value) => ProblemArgValue::Value {
                        value: value.clone(),
                    },
                    message::Arg::Number(value) => ProblemArgValue::Number { value: *value },
                    message::Arg::Detail(text) => ProblemArgValue::Detail { text: text.clone() },
                    message::Arg::Values(values, join) => ProblemArgValue::Values {
                        values: values.clone(),
                        join: list_join(*join),
                    },
                    message::Arg::Phrase(phrase) => ProblemArgValue::Phrase {
                        phrase: problem_phrase(phrase),
                    },
                    message::Arg::Phrases(phrases, join) => ProblemArgValue::Phrases {
                        phrases: phrases.iter().map(problem_phrase).collect(),
                        join: list_join(*join),
                    },
                },
            })
            .collect(),
    }
}

pub(crate) fn problem(diagnostic: &core::Diagnostic) -> Problem {
    Problem {
        code: diagnostic.code.as_str().to_owned(),
        severity: severity(diagnostic.severity()),
        file: diagnostic.file.clone(),
        line: diagnostic.line,
        column: diagnostic.column,
        field: diagnostic.field_path(),
        pointer: diagnostic.pointer.clone(),
        message: diagnostic.message.clone(),
        hint: diagnostic.hint.clone(),
        text: problem_text(&diagnostic.text),
        fix: problem_text(&diagnostic.fix),
        related: diagnostic
            .related
            .iter()
            .map(|r| RelatedPlace {
                file: r.file.clone(),
                line: r.line,
            })
            .collect(),
    }
}

/// Problem counts as the shell shows them.
pub(crate) fn counts(counts: core::ProblemCounts) -> ProblemCounts {
    ProblemCounts {
        errors: count(counts.errors),
        warnings: count(counts.warnings),
    }
}

pub(crate) fn report(report: &core::Report) -> CheckReport {
    CheckReport {
        summary: CheckSummary {
            files: count64(report.files),
            objects: count64(report.objects),
            notes: count64(report.notes),
            problems: ProblemCounts {
                errors: count(report.errors()),
                warnings: count(report.warnings()),
            },
            passed: report.passed(),
            read_only: report.read_only(),
        },
        problems: report.problems.iter().map(problem).collect(),
    }
}

pub(crate) fn colour(value: model::Colour) -> Colour {
    match value {
        model::Colour::Red => Colour::Red,
        model::Colour::Orange => Colour::Orange,
        model::Colour::Yellow => Colour::Yellow,
        model::Colour::Green => Colour::Green,
        model::Colour::Blue => Colour::Blue,
        model::Colour::Purple => Colour::Purple,
        model::Colour::Grey => Colour::Grey,
    }
}

pub(crate) fn core_colour(value: Colour) -> model::Colour {
    match value {
        Colour::Red => model::Colour::Red,
        Colour::Orange => model::Colour::Orange,
        Colour::Yellow => model::Colour::Yellow,
        Colour::Green => model::Colour::Green,
        Colour::Blue => model::Colour::Blue,
        Colour::Purple => model::Colour::Purple,
        Colour::Grey => model::Colour::Grey,
    }
}

pub(crate) fn resource_type(value: model::ResourceType) -> ResourceType {
    match value {
        model::ResourceType::Device => ResourceType::Device,
        model::ResourceType::Service => ResourceType::Service,
    }
}

pub(crate) fn resource_status(value: model::Status) -> ResourceStatus {
    match value {
        model::Status::Discovered => ResourceStatus::Discovered,
        model::Status::Active => ResourceStatus::Active,
        model::Status::Planned => ResourceStatus::Planned,
        model::Status::Retired => ResourceStatus::Retired,
    }
}

pub(crate) fn effect(value: model::Effect) -> Effect {
    match value {
        model::Effect::Read => Effect::Read,
        model::Effect::Change => Effect::Change,
        model::Effect::Destructive => Effect::Destructive,
    }
}

pub(crate) fn event_type(value: model::EventType) -> EventType {
    match value {
        model::EventType::Update => EventType::Update,
        model::EventType::Replacement => EventType::Replacement,
        model::EventType::Change => EventType::Change,
        model::EventType::Drift => EventType::Drift,
        model::EventType::Incident => EventType::Incident,
        model::EventType::Undo => EventType::Undo,
    }
}

pub(crate) fn event_source(value: model::EventSource) -> EventSource {
    match value {
        model::EventSource::Reading => EventSource::Reading,
        model::EventSource::Plan => EventSource::Plan,
        model::EventSource::Person => EventSource::Person,
    }
}

pub(crate) fn plan_result(value: model::PlanResult) -> PlanResult {
    match value {
        model::PlanResult::Done => PlanResult::Done,
        model::PlanResult::Stopped => PlanResult::Stopped,
        model::PlanResult::Unknown => PlanResult::Unknown,
    }
}

pub(crate) fn relation(value: model::Relation) -> Relation {
    match value {
        model::Relation::RunsOn => Relation::RunsOn,
        model::Relation::DependsOn => Relation::DependsOn,
        model::Relation::Related => Relation::Related,
    }
}

pub(crate) fn fact_value(value: &model::FactValue) -> FactValue {
    match value {
        model::FactValue::Text(value) => FactValue::Text {
            value: value.clone(),
        },
        model::FactValue::Number(value) => FactValue::Number {
            value: value.to_string(),
        },
        model::FactValue::Bool(value) => FactValue::Bool { value: *value },
        model::FactValue::List(values) => FactValue::List {
            values: values.clone(),
        },
    }
}

pub(crate) fn protocol(value: model::Protocol) -> AccessProtocol {
    match value {
        model::Protocol::Web => AccessProtocol::Web,
        model::Protocol::Ssh => AccessProtocol::Ssh,
        model::Protocol::Sftp => AccessProtocol::Sftp,
        model::Protocol::Rdp => AccessProtocol::Rdp,
        model::Protocol::Winbox => AccessProtocol::Winbox,
        model::Protocol::Telnet => AccessProtocol::Telnet,
        model::Protocol::Vnc => AccessProtocol::Vnc,
        model::Protocol::Mcp => AccessProtocol::Mcp,
    }
}

fn level(value: core::Level) -> Level {
    match value {
        core::Level::Access => Level::Access,
        core::Level::Resource => Level::Resource,
        core::Level::Location => Level::Location,
        core::Level::Space => Level::Space,
    }
}

pub(crate) fn unresolved(value: core::Unresolved) -> Unresolved {
    match value {
        core::Unresolved::NotFound => Unresolved::NotFound,
        core::Unresolved::DuplicateId => Unresolved::DuplicateId,
        core::Unresolved::WrongKind => Unresolved::WrongKind,
        core::Unresolved::OutsideSpace => Unresolved::OutsideSpace,
        core::Unresolved::FileHasErrors => Unresolved::FileHasErrors,
        core::Unresolved::FileMissing => Unresolved::FileMissing,
    }
}

fn source(place: &core::Place) -> ValueSource {
    ValueSource {
        level: level(place.level),
        object_id: place.id.to_string(),
        file: place.file.clone(),
        pointer: place.pointer.clone(),
        field: readable_path(&place.pointer),
        line: place.line,
    }
}

pub(crate) fn reference(value: &core::Reference) -> ReferenceInfo {
    ReferenceInfo {
        id: value.id.to_string(),
        name: value.name.clone(),
        file: value.file.clone(),
        problem: value.problem.map(unresolved),
    }
}

pub(crate) fn space_ref(value: &core::SpaceInfo) -> SpaceRef {
    SpaceRef {
        folder: value.folder.clone(),
        file: value.file.clone(),
        id: value.id.as_ref().map(ToString::to_string),
        name: value.name.clone(),
        problem: value.problem.map(unresolved),
    }
}

pub(crate) fn secret(value: &model::SecretRef) -> SecretReference {
    match value {
        model::SecretRef::Keepass {
            database,
            entry,
            field,
        } => SecretReference::Keepass {
            database: database.clone(),
            entry: entry.to_string(),
            field: field.clone(),
        },
        model::SecretRef::Vaultwarden { item, field } => SecretReference::Vaultwarden {
            item: item.to_string(),
            field: field.clone(),
        },
        model::SecretRef::Local { slot } => SecretReference::Local { slot: slot.clone() },
    }
}

pub(crate) fn key(value: &model::KeyRef) -> KeyReference {
    match value {
        model::KeyRef::SshAgent { fingerprint } => KeyReference::SshAgent {
            fingerprint: fingerprint.clone(),
        },
        model::KeyRef::Local { slot } => KeyReference::Local { slot: slot.clone() },
    }
}

pub(crate) fn login_method(value: model::LoginMethod) -> LoginMethod {
    match value {
        model::LoginMethod::Password => LoginMethod::Password,
        model::LoginMethod::Key => LoginMethod::Key,
        model::LoginMethod::Certificate => LoginMethod::Certificate,
        model::LoginMethod::Kerberos => LoginMethod::Kerberos,
    }
}

pub(crate) fn login(value: &model::Login) -> LoginSuggestion {
    match value {
        model::Login::Personal { slot, method } => LoginSuggestion::Personal {
            slot: slot.clone(),
            method: method.map(login_method),
        },
        model::Login::Shared {
            user,
            secret: s,
            key: k,
        } => LoginSuggestion::Shared {
            user: user.clone(),
            secret: s.as_ref().map(secret),
            key: k.as_ref().map(key),
        },
    }
}

// `Resolved<T>` is generic, which UniFFI cannot export, so each field gets its
// own concrete enum. The four functions below are the same mapping.

fn host(value: &core::Resolved<String>) -> ResolvedHost {
    match value {
        core::Resolved::Set { value, from } => ResolvedHost::Set {
            value: value.clone(),
            from: source(from),
        },
        core::Resolved::NotSet => ResolvedHost::NotSet,
        core::Resolved::Unknown { level: l } => ResolvedHost::Unknown { level: level(*l) },
    }
}

fn port(value: &core::Resolved<u16>) -> ResolvedPort {
    match value {
        core::Resolved::Set { value, from } => ResolvedPort::Set {
            value: *value,
            from: source(from),
        },
        core::Resolved::NotSet => ResolvedPort::NotSet,
        core::Resolved::Unknown { level: l } => ResolvedPort::Unknown { level: level(*l) },
    }
}

fn route(value: &core::Resolved<core::Reference>) -> ResolvedRoute {
    match value {
        core::Resolved::Set { value, from } => ResolvedRoute::Set {
            value: reference(value),
            from: source(from),
        },
        core::Resolved::NotSet => ResolvedRoute::NotSet,
        core::Resolved::Unknown { level: l } => ResolvedRoute::Unknown { level: level(*l) },
    }
}

fn login_resolved(value: &core::Resolved<model::Login>) -> ResolvedLogin {
    match value {
        core::Resolved::Set { value, from } => ResolvedLogin::Set {
            value: login(value),
            from: source(from),
        },
        core::Resolved::NotSet => ResolvedLogin::NotSet,
        core::Resolved::Unknown { level: l } => ResolvedLogin::Unknown { level: level(*l) },
    }
}

pub(crate) fn access(value: &core::ResolvedAccess) -> AccessDetails {
    AccessDetails {
        id: value.id.clone(),
        label: value.label.clone(),
        protocol: protocol(value.protocol),
        emergency: value.emergency,
        host: host(&value.host),
        port: port(&value.port),
        route: route(&value.route),
        login: login_resolved(&value.login),
        url: value.url.clone(),
        connector: value.connector.clone(),
        identity: value.identity.as_ref().map(|i| ExpectedIdentity {
            ssh: i.ssh.clone(),
            tls_spki: i.tls_spki.clone(),
        }),
        complete: value.complete(),
    }
}

// --- Writing notes ---------------------------------------------------------

pub(crate) fn refusal(reason: &core::NotWritable) -> WriteRefusal {
    match reason {
        core::NotWritable::Archive => WriteRefusal::Archive,
        core::NotWritable::ReadOnly(reasons) => WriteRefusal::ReadOnly {
            reasons: reasons
                .iter()
                .map(|r| match r {
                    core::ReadOnly::Refused => ReadOnlyReason::Refused,
                    core::ReadOnly::NewerSchema => ReadOnlyReason::NewerSchema,
                    // `ReadOnly` is non-exhaustive; a reason added later is
                    // still a reason not to write.
                    _ => ReadOnlyReason::NotRead,
                })
                .collect(),
        },
        core::NotWritable::OtherFolder => WriteRefusal::OtherFolder,
        _ => WriteRefusal::NotFromFolder,
    }
}

pub(crate) fn secret_kind(kind: core::SecretKind) -> SecretKind {
    match kind {
        core::SecretKind::PrivateKey => SecretKind::PrivateKey,
        core::SecretKind::Assignment => SecretKind::Assignment,
        core::SecretKind::UrlCredentials => SecretKind::UrlCredentials,
        core::SecretKind::PasswordHash => SecretKind::PasswordHash,
        _ => SecretKind::Token,
    }
}

impl From<core::WriteError> for NoteWriteError {
    fn from(error: core::WriteError) -> Self {
        match error {
            core::WriteError::NotWritable(reason) => NoteWriteError::NotWritable {
                refusal: refusal(&reason),
            },
            core::WriteError::NotANote(reason) => NoteWriteError::NotANote {
                reason: match reason {
                    core::NotANote::BadPath => NotANoteReason::BadPath,
                    core::NotANote::NoSuchSpace => NotANoteReason::NoSuchSpace,
                    core::NotANote::BadName => NotANoteReason::BadName,
                    _ => NotANoteReason::OutsideNotes,
                },
            },
            core::WriteError::Conflict(conflict) => NoteWriteError::Conflict {
                kind: match conflict.kind {
                    core::ConflictKind::Changed => ConflictKind::Changed,
                    core::ConflictKind::Removed => ConflictKind::Removed,
                    core::ConflictKind::Exists => ConflictKind::Exists,
                    _ => ConflictKind::SimilarName,
                },
                current_version: conflict.current.map(|v| v.to_string()),
                other_name: conflict.other_name,
                other_is_folder: conflict.other_is_folder,
                kept_file: conflict.kept,
                written: conflict.written,
            },
            core::WriteError::SuspectedSecrets(found) => NoteWriteError::SuspectedSecrets {
                found: found
                    .into_iter()
                    .map(|s| SuspectedSecret {
                        line: s.line,
                        kind: secret_kind(s.kind),
                    })
                    .collect(),
            },
            core::WriteError::TooLarge { limit } => NoteWriteError::TooLarge { limit },
            core::WriteError::Unsafe(kind) => NoteWriteError::Unsafe {
                kind: match kind {
                    core::Unsafe::Link => UnsafeKind::Link,
                    core::Unsafe::HardLink => UnsafeKind::HardLink,
                    core::Unsafe::NotAFolder => UnsafeKind::NotAFolder,
                    core::Unsafe::ReadOnlyFile => UnsafeKind::ReadOnlyFile,
                    core::Unsafe::Locked => UnsafeKind::Locked,
                    _ => UnsafeKind::SpecialFile,
                },
            },
            core::WriteError::NotText => NoteWriteError::NotText,
            core::WriteError::NoSpace => NoteWriteError::NoSpace,
            core::WriteError::GitOperation(operation) => NoteWriteError::GitOperation {
                operation: git_operation(operation),
            },
            core::WriteError::ConflictMarkers { line, on_disk } => {
                NoteWriteError::ConflictMarkers { line, on_disk }
            }
            core::WriteError::LeftInTrash { current } => NoteWriteError::LeftInTrash {
                current_version: current.map(|v| v.to_string()),
            },
            core::WriteError::NotTrashed { now } => NoteWriteError::NotTrashed { now },
            other => NoteWriteError::Other {
                message: other.to_string(),
            },
        }
    }
}

pub(crate) fn git_operation(operation: core::GitOperation) -> GitOperationKind {
    match operation {
        core::GitOperation::Merge => GitOperationKind::Merge,
        core::GitOperation::Rebase => GitOperationKind::Rebase,
        core::GitOperation::CherryPick => GitOperationKind::CherryPick,
        // `GitOperation` is non-exhaustive; any other is still an operation.
        _ => GitOperationKind::Revert,
    }
}

impl From<core::DraftError> for DraftFailure {
    fn from(error: core::DraftError) -> Self {
        match error {
            core::DraftError::InsideWorkspace => DraftFailure::InsideWorkspace,
            core::DraftError::TooLarge => DraftFailure::TooLarge,
            core::DraftError::BadNote => DraftFailure::BadNote,
            other => DraftFailure::Other {
                message: other.to_string(),
            },
        }
    }
}

pub(crate) fn draft(draft: core::Draft) -> NoteDraft {
    NoteDraft {
        note: draft.note,
        base_version: draft.base.map(|v| v.to_string()),
        saved: draft.saved,
        text: draft.text,
    }
}
