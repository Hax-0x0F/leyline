//! Checks of one object file: its schema version, kind, schema v0 and the
//! rules for one object that JSON Schema cannot express.

use std::collections::BTreeSet;
use std::net::IpAddr;

use serde_json::Value;

use crate::diagnostic::{Code, Diagnostic, pointer_join, readable_path};
use crate::layout::kind_folder;
use crate::message::{Arg, Join, Phrase, Text, phrase, text};
use crate::model::{Kind, Object};
use crate::schema::{ErrorKind, SCHEMA_V0, Schema, SchemaError};
use crate::yaml::Positions;

/// The schema version of an object file.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum SchemaVersion {
    /// `leyline/v0`, which this version reads.
    V0,
    /// Another version or value. The file is kept as it is.
    Unsupported(String),
    /// No `schema` field.
    Missing,
}

/// The result of checking one object file.
pub(crate) struct Checked {
    pub object: Option<Object>,
    pub version: SchemaVersion,
    pub kind: Option<Kind>,
    pub diagnostics: Vec<Diagnostic>,
}

struct Context<'a> {
    file: &'a str,
    raw: &'a Value,
    positions: &'a Positions,
    kind: Kind,
}

impl Context<'_> {
    fn diagnostic(&self, code: Code, pointer: &str, message: Text, hint: Text) -> Diagnostic {
        Diagnostic::new(code, message, hint)
            .in_file(self.file)
            .at(self.positions.find(pointer))
            .field(pointer)
    }
}

/// A diagnostic at a field of the file being checked.
fn base(
    file: &str,
    positions: &Positions,
    code: Code,
    pointer: &str,
    message: Text,
    hint: Text,
) -> Diagnostic {
    Diagnostic::new(code, message, hint)
        .in_file(file)
        .at(positions.find(pointer))
        .field(pointer)
}

/// Reads `schema` and `kind`. Returns the kind if the file can be validated.
fn version_and_kind(
    file: &str,
    raw: &Value,
    positions: &Positions,
    checked: &mut Checked,
) -> Option<Kind> {
    let mut report = |code, pointer: &str, message: Text, hint: Text| {
        checked
            .diagnostics
            .push(base(file, positions, code, pointer, message, hint));
    };
    match raw.get("schema") {
        None => {
            report(
                Code::SchemaMissing,
                "",
                text::schema_missing(),
                text::schema_missing_fix(),
            );
            return None;
        }
        Some(Value::String(version)) if version == SCHEMA_V0 => checked.version = SchemaVersion::V0,
        Some(other) => {
            let version_text = other
                .as_str()
                .map_or_else(|| other.to_string(), str::to_owned);
            let newer = version_text
                .strip_prefix("leyline/v")
                .is_some_and(|n| !n.is_empty() && n.bytes().all(|b| b.is_ascii_digit()));
            if newer {
                report(
                    Code::UnsupportedSchemaVersion,
                    "/schema",
                    text::unsupported_schema_version(short(&version_text)),
                    text::unsupported_schema_version_fix(),
                );
            } else {
                report(
                    Code::InvalidValue,
                    "/schema",
                    text::not_a_schema_version(short(&version_text)),
                    text::not_a_schema_version_fix(),
                );
            }
            checked.version = SchemaVersion::Unsupported(version_text);
            return None;
        }
    }
    let kinds = || Arg::values(Schema::v0().kinds(), Join::List);
    let Some(value) = raw.get("kind") else {
        report(
            Code::KindMissing,
            "",
            text::kind_missing(),
            text::kind_missing_fix(kinds()),
        );
        return None;
    };
    let Some(kind) = value.as_str().and_then(Kind::parse) else {
        report(
            Code::UnknownKind,
            "/kind",
            text::unknown_kind(short(&display(value))),
            text::use_one_of_fix(kinds()),
        );
        return None;
    };
    Some(kind)
}

/// Checks one parsed object. `expected` is the kind that its place in the
/// layout requires, if it has a place.
pub(crate) fn check_object(
    file: &str,
    raw: &Value,
    positions: &Positions,
    expected: Option<Kind>,
) -> Checked {
    let mut checked = Checked {
        object: None,
        version: SchemaVersion::Missing,
        kind: None,
        diagnostics: Vec::new(),
    };
    let Some(kind) = version_and_kind(file, raw, positions, &mut checked) else {
        return checked;
    };
    checked.kind = Some(kind);
    if let Some(expected) = expected
        && expected != kind
    {
        checked.diagnostics.push(base(
            file,
            positions,
            Code::WrongKind,
            "/kind",
            text::wrong_kind(
                kind.with_article(),
                expected.with_article(),
                kind_folder(expected),
            ),
            text::wrong_kind_fix(kind_folder(kind)),
        ));
    }

    let context = Context {
        file,
        raw,
        positions,
        kind,
    };
    let mut errors = Vec::new();
    flatten(Schema::v0().validate_kind(kind.as_str(), raw), &mut errors);
    let schema_errors = errors.len();
    for error in errors {
        checked.diagnostics.push(explain(&context, &error));
    }
    if schema_errors == 0 {
        semantic(&context, &mut checked.diagnostics);
    }
    if checked.diagnostics.is_empty() {
        match Object::from_value(kind, raw.clone()) {
            Ok(object) => checked.object = Some(object),
            Err(error) => checked.diagnostics.push(base(
                file,
                positions,
                Code::InvalidValue,
                "",
                text::object_not_read(Arg::detail(error.to_string())),
                text::object_not_read_fix(),
            )),
        }
    }
    checked
}

// ---------------------------------------------------------------------------
// Picking the useful errors out of `oneOf` and `anyOf`.

fn is_child(parent: &str, pointer: &str) -> bool {
    pointer
        .strip_prefix(parent)
        .and_then(|rest| rest.strip_prefix('/'))
        .is_some_and(|rest| !rest.contains('/'))
}

/// Replaces each failed `oneOf` or `anyOf` with the errors of the branch
/// that the value most likely meant, or with one summary.
pub(crate) fn flatten(errors: Vec<SchemaError>, out: &mut Vec<SchemaError>) {
    for error in errors {
        match error.kind {
            ErrorKind::NoBranch { branches } => out.extend(best_branch(&error.pointer, &branches)),
            _ => out.push(error),
        }
    }
}

fn best_branch(at: &str, branches: &[Vec<SchemaError>]) -> Vec<SchemaError> {
    let error = |kind| {
        vec![SchemaError {
            pointer: at.to_owned(),
            kind,
        }]
    };
    let wrong_shape = |b: &Vec<SchemaError>| {
        b.iter()
            .any(|e| e.pointer == at && matches!(e.kind, ErrorKind::Type { .. }))
    };
    let wrong_discriminator = |b: &Vec<SchemaError>| {
        b.iter()
            .any(|e| matches!(e.kind, ErrorKind::Const { .. }) && is_child(at, &e.pointer))
    };
    if branches.is_empty() {
        return error(ErrorKind::NoMatch);
    }
    // The value has the wrong type for every branch.
    if branches.iter().all(wrong_shape) {
        let mut expected: Vec<String> = Vec::new();
        for e in branches.iter().flatten() {
            if let (true, ErrorKind::Type { expected: types }) = (e.pointer == at, &e.kind) {
                for t in types {
                    if !expected.contains(t) {
                        expected.push(t.clone());
                    }
                }
            }
        }
        return error(ErrorKind::Type { expected });
    }
    // A field that every branch needs is missing, such as `account`.
    let required_everywhere: Option<String> = branches[0].iter().find_map(|e| match &e.kind {
        ErrorKind::Required { field }
            if e.pointer == at
                && branches.iter().all(|b| {
                    b.iter().any(|f| {
                        f.pointer == at
                            && f.kind
                                == ErrorKind::Required {
                                    field: field.clone(),
                                }
                    })
                }) =>
        {
            Some(field.clone())
        }
        _ => None,
    });
    if let Some(field) = required_everywhere {
        return error(ErrorKind::Required { field });
    }
    // Each branch needs one field, as in `anyOf: [{required: [user]}, ...]`.
    let fields: Option<Vec<String>> = branches
        .iter()
        .map(|branch| match branch.as_slice() {
            [
                SchemaError {
                    pointer,
                    kind: ErrorKind::Required { field },
                },
            ] if pointer == at => Some(field.clone()),
            _ => None,
        })
        .collect();
    if let Some(fields) = fields {
        return error(ErrorKind::RequiredOneOf { fields });
    }
    if let Some(best) = branches
        .iter()
        .filter(|b| !wrong_shape(b) && !wrong_discriminator(b))
        .min_by_key(|b| b.len())
    {
        let mut out = Vec::new();
        flatten(best.clone(), &mut out);
        return out;
    }
    // Every branch has another value for the same field, such as `provider`.
    let discriminators: Vec<(&str, &Value)> = branches
        .iter()
        .filter_map(|b| {
            b.iter().find_map(|e| match &e.kind {
                ErrorKind::Const { expected } if is_child(at, &e.pointer) => {
                    Some((e.pointer.as_str(), expected))
                }
                _ => None,
            })
        })
        .collect();
    if discriminators.len() == branches.len()
        && let Some((pointer, _)) = discriminators.first()
        && discriminators.iter().all(|(p, _)| p == pointer)
    {
        return vec![SchemaError {
            pointer: (*pointer).to_owned(),
            kind: ErrorKind::Enum {
                allowed: discriminators.iter().map(|(_, v)| (*v).clone()).collect(),
            },
        }];
    }
    error(ErrorKind::NoMatch)
}

// ---------------------------------------------------------------------------
// Messages.

fn short(text: &str) -> String {
    const MAX: usize = 60;
    if text.chars().count() > MAX {
        let cut: String = text.chars().take(MAX).collect();
        format!("{cut}…")
    } else {
        text.to_owned()
    }
}

fn display(value: &Value) -> String {
    match value {
        Value::String(s) => s.clone(),
        other => other.to_string(),
    }
}

fn list(values: &[Value]) -> Arg {
    Arg::values(values.iter().map(display), Join::List)
}

fn parent(pointer: &str) -> &str {
    pointer.rfind('/').map_or("", |i| &pointer[..i])
}

fn last(pointer: &str) -> String {
    pointer
        .rsplit('/')
        .next()
        .unwrap_or_default()
        .replace("~1", "/")
        .replace("~0", "~")
}

fn type_name(value: &Value) -> Phrase {
    match value {
        Value::Null => phrase::empty(),
        Value::Bool(_) => phrase::true_or_false(),
        Value::Number(_) => phrase::a_number(),
        Value::String(_) => phrase::text(),
        Value::Array(_) => phrase::a_list(),
        Value::Object(_) => phrase::a_mapping(),
    }
}

fn shown_type(value: Option<&Value>) -> Phrase {
    value.map_or_else(phrase::empty, type_name)
}

fn type_list(types: &[String]) -> Arg {
    let names: Vec<Phrase> = types
        .iter()
        .map(|t| match t.as_str() {
            "string" => phrase::text(),
            "integer" => phrase::a_whole_number(),
            "number" => phrase::a_number(),
            "boolean" => phrase::true_or_false(),
            "array" => phrase::a_list(),
            "object" => phrase::a_mapping(),
            _ => phrase::empty(),
        })
        .collect();
    if names.is_empty() {
        Arg::Phrase(phrase::another_type())
    } else {
        Arg::Phrases(names, Join::Or)
    }
}

impl Context<'_> {
    fn value(&self, pointer: &str) -> Option<&Value> {
        self.raw.pointer(pointer)
    }

    fn access_id(&self, pointer: &str) -> Option<&str> {
        self.value(&format!("{pointer}/id")).and_then(Value::as_str)
    }

    /// Describes the object at `pointer` for a message.
    fn describe(&self, pointer: &str) -> Phrase {
        let parts: Vec<&str> = pointer.split('/').skip(1).collect();
        match parts.as_slice() {
            [] => self.kind.this(),
            ["access", _] => match self.access_id(pointer) {
                Some(id) => phrase::access_entry(id),
                None => phrase::field(readable_path(pointer)),
            },
            ["access", _, "login"] => match self.access_id(parent(pointer)) {
                Some(id) => phrase::login_of_entry(id),
                None => phrase::login_of_field(readable_path(parent(pointer))),
            },
            ["access", _, "identity"] => match self.access_id(parent(pointer)) {
                Some(id) => phrase::identity_of_entry(id),
                None => phrase::identity_of_field(readable_path(parent(pointer))),
            },
            [.., "login", "secret"] => phrase::secret_reference(),
            [.., "login", "key"] => phrase::key_reference(),
            ["defaults", protocol] => phrase::protocol_defaults(*protocol),
            ["defaults", protocol, "login"] => phrase::login_in_defaults(*protocol),
            ["links", _] => phrase::the_link(),
            ["evidence", _] => phrase::the_evidence(),
            ["changes", _] => phrase::the_change(),
            _ => phrase::field(readable_path(pointer)),
        }
    }

    fn login_account(&self, login_pointer: &str) -> Option<&str> {
        self.value(&format!("{login_pointer}/account"))
            .and_then(Value::as_str)
    }
}

fn not_allowed_hint(context: &Context<'_>, field: &str, pointer: &str) -> Text {
    let holder = parent(pointer);
    let in_login = holder.ends_with("/login");
    let in_defaults = holder.starts_with("/defaults/");
    match field {
        "user" | "secret" | "key"
            if in_login && context.login_account(holder) == Some("personal") =>
        {
            text::personal_login_fields_fix()
        }
        "slot" | "method" if in_login && context.login_account(holder) == Some("shared") => {
            text::shared_login_fields_fix()
        }
        "key" if in_login => text::key_only_ssh_fix(),
        "method" if in_login => text::method_only_ssh_fix(),
        "user" | "secret" | "key" | "slot" | "method" | "password" => text::account_in_login_fix(),
        "emergency" if in_defaults => text::emergency_not_default_fix(),
        "emergency" => text::emergency_not_mcp_fix(),
        "verified" => text::verified_not_discovered_fix(),
        "url" | "login" if in_defaults => text::web_defaults_fix(),
        "url" => text::url_only_web_fix(),
        "host" | "port" => text::web_host_port_fix(),
        "connector" => text::connector_only_mcp_fix(),
        "jump" => text::jump_only_jump_fix(),
        "profile" | "expected" => text::profile_only_external_fix(),
        "options" => text::options_only_any_fix(),
        "undoes" => text::undoes_only_undo_fix(),
        "tls_spki" => text::tls_spki_not_ssh_fix(),
        "ssh" => text::ssh_not_web_fix(),
        "access" => text::link_no_access_fix(),
        _ => text::move_or_remove_fix(),
    }
}

fn unknown_field_hint(field: &str) -> Text {
    let lower = field.to_lowercase();
    if [
        "password",
        "passwd",
        "token",
        "private",
        "secret",
        "credential",
    ]
    .iter()
    .any(|w| lower.contains(w))
    {
        text::secret_field_fix()
    } else if ["command", "exec", "script", "proxy", "shell", "run"]
        .iter()
        .any(|w| lower.contains(w))
    {
        text::command_field_fix()
    } else if ["approv", "trust", "grant", "allow"]
        .iter()
        .any(|w| lower.contains(w))
    {
        text::grant_field_fix()
    } else {
        text::unknown_field_fix()
    }
}

fn required_hint(field: &str, because: Option<&str>) -> Text {
    match (field, because) {
        ("login", Some("emergency")) => text::emergency_login_fix(),
        ("user", Some("key")) => text::key_user_fix(),
        ("evidence", _) => text::evidence_fix(),
        ("changes", _) => text::changes_fix(),
        ("undoes", _) => text::undoes_fix(),
        ("url", _) => text::url_fix(),
        ("connector", _) => text::connector_fix(),
        ("jump", _) => text::jump_fix(),
        ("profile", _) => text::profile_fix(),
        ("options", _) => text::options_fix(),
        ("slot", _) => text::slot_fix(),
        ("account", _) => text::account_fix(),
        ("id", _) => text::id_fix(),
        (_, Some(because)) => text::add_field_or_remove_fix(field, because),
        (_, None) => text::add_field_fix(field),
    }
}

/// What a pattern means, and how to fix a value that does not match it.
fn pattern_meaning(def: Option<&str>, field: &str, pointer: &str) -> (Phrase, Text) {
    match (def, field) {
        (Some("uuid"), "entry") if pointer.ends_with("/secret/entry") => {
            (phrase::lowercase_uuid(), text::entry_uuid_fix())
        }
        (Some("uuid"), _) => (phrase::lowercase_uuid(), text::uuid_fix()),
        (Some("slug"), _) => (phrase::slug(), text::slug_fix()),
        (Some("host"), _) => (phrase::host_form(), text::host_fix()),
        (Some("user"), _) => (phrase::user_form(), text::user_fix()),
        (Some("sshFingerprint"), _) => (phrase::ssh_fingerprint(), text::ssh_fingerprint_fix()),
        (Some("spkiHash"), _) => (phrase::spki_hash(), text::spki_hash_fix()),
        (Some("wireguardKey"), _) => (phrase::wireguard_key(), text::wireguard_key_fix()),
        (_, "url") => (phrase::http_url(), text::url_form_fix()),
        (_, "task") => (phrase::task_link(), text::task_link_fix()),
        (_, "cidr") => (phrase::address_range(), text::cidr_form_fix()),
        (_, "field") => (phrase::change_field(), text::change_field_fix()),
        _ if parent(pointer).ends_with("/macs") || field == "macs" => {
            (phrase::mac_address(), text::mac_fix())
        }
        _ => (phrase::schema_form(), text::compare_examples_fix()),
    }
}

#[allow(clippy::too_many_lines)]
fn explain(context: &Context<'_>, error: &SchemaError) -> Diagnostic {
    let pointer = error.pointer.as_str();
    let field = last(pointer);
    let shown = context.value(pointer);
    let make = |code, message: Text, hint: Text| context.diagnostic(code, pointer, message, hint);
    match &error.kind {
        ErrorKind::Unexpected { field } if !Schema::v0().knows_field(field) => make(
            Code::UnknownField,
            text::unknown_field(field, context.describe(parent(pointer))),
            unknown_field_hint(field),
        ),
        ErrorKind::Unexpected { field } | ErrorKind::NotAllowed { field } => make(
            Code::FieldNotAllowed,
            text::field_not_allowed(field, context.describe(parent(pointer))),
            not_allowed_hint(context, field, pointer),
        ),
        ErrorKind::Required { field } => make(
            Code::MissingField,
            text::missing_field(context.describe(pointer), field),
            required_hint(field, None),
        ),
        ErrorKind::DependentRequired { field, because } => make(
            Code::MissingField,
            text::missing_field_because(context.describe(pointer), because, field),
            required_hint(field, Some(because)),
        ),
        ErrorKind::RequiredOneOf { fields } => make(
            Code::MissingField,
            text::missing_one_of(context.describe(pointer), Arg::values(fields, Join::List)),
            text::missing_one_of_fix(),
        ),
        ErrorKind::Const { expected } => {
            if field == "emergency" {
                make(
                    Code::InvalidValue,
                    text::emergency_only_true(),
                    text::emergency_only_true_fix(),
                )
            } else if field == "source" && context.raw.get("result").is_some() {
                make(
                    Code::InvalidValue,
                    text::result_only_plans(shown.map_or_else(String::new, display)),
                    text::result_only_plans_fix(),
                )
            } else {
                make(
                    Code::InvalidValue,
                    text::must_be(&field, display(expected)),
                    text::change_to_fix(display(expected)),
                )
            }
        }
        ErrorKind::Enum { allowed } => {
            let value = shown.map_or_else(String::new, display);
            let holder = parent(pointer);
            if field == "protocol" && context.value(&format!("{holder}/identity")).is_some() {
                make(
                    Code::InvalidValue,
                    text::identity_protocol(value),
                    text::identity_protocol_fix(),
                )
            } else if field == "provider" && holder.ends_with("/secret") && value == "ssh-agent" {
                make(
                    Code::InvalidValue,
                    text::agent_not_secret(),
                    text::agent_not_secret_fix(),
                )
            } else if field == "provider" && holder.ends_with("/key") {
                make(
                    Code::InvalidValue,
                    text::vault_not_key(value),
                    text::vault_not_key_fix(),
                )
            } else if field == "method" && shown.is_some_and(Value::is_array) {
                make(
                    Code::InvalidValue,
                    text::method_not_list(),
                    text::choose_one_of_fix(list(allowed)),
                )
            } else {
                make(
                    Code::InvalidValue,
                    text::value_not_allowed(&field, short(&value)),
                    text::use_one_of_fix(list(allowed)),
                )
            }
        }
        ErrorKind::Type { expected } => {
            let in_values = matches!(pointer.split('/').nth(1), Some("facts" | "intended"))
                || pointer.contains("/changes/");
            if in_values && expected.len() > 1 {
                make(
                    Code::InvalidValue,
                    text::value_not_simple(&field, shown_type(shown)),
                    text::value_not_simple_fix(),
                )
            } else {
                make(
                    Code::InvalidValue,
                    text::wrong_type(&field, type_list(expected), shown_type(shown)),
                    text::wrong_type_fix(),
                )
            }
        }
        ErrorKind::Pattern { def, pattern } => {
            if field == "url" && pattern == "^https://" {
                make(
                    Code::InvalidValue,
                    text::identity_needs_https(),
                    text::identity_needs_https_fix(),
                )
            } else {
                let (meaning, hint) = pattern_meaning(def.as_deref(), &field, pointer);
                make(
                    Code::InvalidValue,
                    text::wrong_form(readable_path(pointer), meaning),
                    hint,
                )
            }
        }
        ErrorKind::Format { .. } => make(
            Code::InvalidValue,
            text::not_a_date(&field),
            text::not_a_date_fix(),
        ),
        ErrorKind::MinLength(_) => make(
            Code::InvalidValue,
            text::value_empty(&field),
            text::add_value_fix(),
        ),
        ErrorKind::MaxLength(n) => make(
            Code::InvalidValue,
            text::too_long(&field, *n),
            text::too_long_fix(),
        ),
        ErrorKind::Minimum(n) => make(
            Code::InvalidValue,
            text::at_least(&field, Arg::Value(n.to_string())),
            text::change_value_fix(),
        ),
        ErrorKind::Maximum(n) => make(
            Code::InvalidValue,
            text::at_most(&field, Arg::Value(n.to_string())),
            text::change_value_fix(),
        ),
        ErrorKind::MinItems(1) | ErrorKind::MinProperties(1) => make(
            Code::InvalidValue,
            text::value_empty(&field),
            text::add_item_fix(),
        ),
        ErrorKind::MinItems(n) | ErrorKind::MinProperties(n) => make(
            Code::InvalidValue,
            text::too_few_items(&field, *n),
            if field == "options" {
                text::any_two_routes_fix()
            } else {
                text::add_items_fix()
            },
        ),
        ErrorKind::MaxItems(n) | ErrorKind::MaxProperties(n) => make(
            Code::InvalidValue,
            text::too_many_items(&field, *n),
            text::too_many_items_fix(),
        ),
        ErrorKind::UniqueItems => make(
            Code::InvalidValue,
            text::repeated_value(&field),
            text::repeated_value_fix(),
        ),
        ErrorKind::PropertyName { name } => make(
            Code::InvalidValue,
            text::invalid_name(name, readable_path(parent(pointer))),
            text::invalid_name_fix(),
        ),
        ErrorKind::False => make(
            Code::FieldNotAllowed,
            text::field_not_allowed_here(&field),
            text::remove_it_fix(),
        ),
        ErrorKind::SeveralBranches => make(
            Code::InvalidValue,
            text::ambiguous(context.describe(pointer)),
            text::ambiguous_fix(),
        ),
        ErrorKind::NoMatch | ErrorKind::NoBranch { .. } => make(
            Code::InvalidValue,
            text::no_form(context.describe(pointer)),
            text::compare_examples_fix(),
        ),
    }
}

// ---------------------------------------------------------------------------
// Rules for one object that JSON Schema cannot express.

fn semantic(context: &Context<'_>, out: &mut Vec<Diagnostic>) {
    match context.kind {
        Kind::Resource => {
            let mut seen = BTreeSet::new();
            let access = context.raw.get("access").and_then(Value::as_array);
            for (index, entry) in access.into_iter().flatten().enumerate() {
                if let Some(id) = entry.get("id").and_then(Value::as_str)
                    && !seen.insert(id)
                {
                    out.push(context.diagnostic(
                        Code::DuplicateAccessId,
                        &format!("/access/{index}/id"),
                        text::duplicate_access_id(id),
                        text::duplicate_access_id_fix(),
                    ));
                }
            }
            let facts = context.raw.get("facts").and_then(Value::as_object);
            let intended = context.raw.get("intended").and_then(Value::as_object);
            if let (Some(facts), Some(intended)) = (facts, intended) {
                for name in intended.keys().filter(|k| facts.contains_key(*k)) {
                    out.push(context.diagnostic(
                        Code::FactsIntendedOverlap,
                        &pointer_join("/intended", name),
                        text::facts_intended_overlap(name),
                        text::facts_intended_overlap_fix(),
                    ));
                }
            }
        }
        Kind::Network => {
            if let Some(cidr) = context.raw.get("cidr").and_then(Value::as_str)
                && let Err(reason) = parse_cidr(cidr)
            {
                out.push(context.diagnostic(
                    Code::InvalidCidr,
                    "/cidr",
                    text::invalid_cidr(short(cidr), reason),
                    text::invalid_cidr_fix(),
                ));
            }
        }
        _ => {}
    }
}

/// Parses a CIDR range strictly: no bits may be set after the prefix.
pub(crate) fn parse_cidr(text: &str) -> Result<(IpAddr, u8), Phrase> {
    let (address, prefix) = text.split_once('/').ok_or_else(phrase::no_prefix_length)?;
    let address: IpAddr = address.parse().map_err(|_| phrase::address_not_ip())?;
    let prefix: u8 = prefix.parse().map_err(|_| phrase::prefix_not_number())?;
    let (bits, value): (u8, u128) = match address {
        IpAddr::V4(v4) => (32, u128::from(u32::from(v4))),
        IpAddr::V6(v6) => (128, u128::from(v6)),
    };
    if prefix > bits {
        return Err(phrase::prefix_too_long(bits.to_string()));
    }
    let host_bits = u32::from(bits - prefix);
    let host_mask = if host_bits == 0 {
        0
    } else {
        u128::MAX >> (128 - host_bits)
    };
    if value & host_mask != 0 {
        return Err(phrase::host_bits_set());
    }
    Ok((address, prefix))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn cidr() {
        assert!(parse_cidr("192.0.2.0/24").is_ok());
        assert!(parse_cidr("2001:db8::/32").is_ok());
        assert!(parse_cidr("0.0.0.0/0").is_ok());
        assert!(parse_cidr("192.0.2.1/32").is_ok());
        assert!(parse_cidr("192.0.2.0/99").is_err());
        assert!(parse_cidr("192.0.2.1/24").is_err());
        assert!(parse_cidr("192.0.2.0").is_err());
        assert!(parse_cidr("example/24").is_err());
    }
}
