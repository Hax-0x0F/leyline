//! One-to-one conversions from the core's types to the plain types of this
//! crate. Nothing here decides anything: each function copies a value.

use leyline_core::model;
use leyline_core::{self as core, readable_path};

use crate::types::{
    AccessDetails, AccessProtocol, CheckReport, CheckSummary, Effect, EventSource, EventType,
    ExpectedIdentity, FactValue, KeyReference, Level, LoginMethod, LoginSuggestion, OpenError,
    PlanResult, Problem, ProblemCounts, ReferenceInfo, RelatedPlace, Relation, ResolvedHost,
    ResolvedLogin, ResolvedPort, ResolvedRoute, ResourceStatus, ResourceType, SecretReference,
    Severity, SpaceRef, Unresolved, ValueSource, WorkspaceLimits,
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

impl ProblemCounts {
    pub(crate) fn add(&mut self, severity: core::Severity) {
        match severity {
            core::Severity::Error => self.errors = self.errors.saturating_add(1),
            core::Severity::Warning => self.warnings = self.warnings.saturating_add(1),
        }
    }

    pub(crate) fn merge(&mut self, other: ProblemCounts) {
        self.errors = self.errors.saturating_add(other.errors);
        self.warnings = self.warnings.saturating_add(other.warnings);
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
        model::Protocol::Rdp => AccessProtocol::Rdp,
        model::Protocol::Winbox => AccessProtocol::Winbox,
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

fn secret(value: &model::SecretRef) -> SecretReference {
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

fn key(value: &model::KeyRef) -> KeyReference {
    match value {
        model::KeyRef::SshAgent { fingerprint } => KeyReference::SshAgent {
            fingerprint: fingerprint.clone(),
        },
        model::KeyRef::Local { slot } => KeyReference::Local { slot: slot.clone() },
    }
}

fn login_method(value: model::LoginMethod) -> LoginMethod {
    match value {
        model::LoginMethod::Password => LoginMethod::Password,
        model::LoginMethod::Key => LoginMethod::Key,
        model::LoginMethod::Certificate => LoginMethod::Certificate,
        model::LoginMethod::Kerberos => LoginMethod::Kerberos,
    }
}

fn login(value: &model::Login) -> LoginSuggestion {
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
