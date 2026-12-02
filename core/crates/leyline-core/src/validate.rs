//! Checks of one object file: its schema version, kind, schema v0 and the
//! rules for one object that JSON Schema cannot express.

use std::collections::BTreeSet;
use std::net::IpAddr;

use serde_json::Value;

use crate::diagnostic::{Code, Diagnostic, pointer_join, readable_path};
use crate::layout::kind_folder;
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
    fn diagnostic(&self, code: Code, pointer: &str, message: String, hint: String) -> Diagnostic {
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
    message: String,
    hint: &str,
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
    let mut report = |code, pointer: &str, message: String, hint: &str| {
        checked
            .diagnostics
            .push(base(file, positions, code, pointer, message, hint));
    };
    match raw.get("schema") {
        None => {
            report(
                Code::SchemaMissing,
                "",
                "The file has no `schema` field, so its version is not known.".to_owned(),
                "Add `schema: leyline/v0` as the first line.",
            );
            return None;
        }
        Some(Value::String(version)) if version == SCHEMA_V0 => checked.version = SchemaVersion::V0,
        Some(other) => {
            let text = other
                .as_str()
                .map_or_else(|| other.to_string(), str::to_owned);
            let newer = text
                .strip_prefix("leyline/v")
                .is_some_and(|n| !n.is_empty() && n.bytes().all(|b| b.is_ascii_digit()));
            if newer {
                report(
                    Code::UnsupportedSchemaVersion,
                    "/schema",
                    format!(
                        "The file uses schema `{}`, which this version of Leyline does not read. It is \
                         kept as it is and never rewritten, and the workspace would open read-only.",
                        short(&text)
                    ),
                    "Update Leyline to a version that supports this schema.",
                );
            } else {
                report(
                    Code::InvalidValue,
                    "/schema",
                    format!(
                        "`schema` is `{}`, which is not a Leyline schema version.",
                        short(&text)
                    ),
                    "Use `schema: leyline/v0`.",
                );
            }
            checked.version = SchemaVersion::Unsupported(text);
            return None;
        }
    }
    let kinds = Schema::v0().kinds().join(", ");
    let Some(value) = raw.get("kind") else {
        report(
            Code::KindMissing,
            "",
            "The file has no `kind` field.".to_owned(),
            &format!("Add `kind` with one of: {kinds}."),
        );
        return None;
    };
    let Some(kind) = value.as_str().and_then(Kind::parse) else {
        report(
            Code::UnknownKind,
            "/kind",
            format!(
                "`kind` is `{}`, which schema v0 does not have.",
                short(&display(value))
            ),
            &format!("Use one of: {kinds}."),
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
            format!(
                "The file is a {kind}, but this place in the workspace holds a {expected} ({}).",
                kind_folder(expected)
            ),
            &format!(
                "Move the file to {} of its space, or correct `kind`.",
                kind_folder(kind)
            ),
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
                format!("The object passed schema v0 but could not be read: {error}."),
                "Report this as a bug in Leyline, with a copy of the file without private data.",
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

fn list(values: &[Value]) -> String {
    values
        .iter()
        .map(|v| format!("`{}`", display(v)))
        .collect::<Vec<_>>()
        .join(", ")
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

fn type_name(value: &Value) -> &'static str {
    match value {
        Value::Null => "empty",
        Value::Bool(_) => "true or false",
        Value::Number(_) => "a number",
        Value::String(_) => "text",
        Value::Array(_) => "a list",
        Value::Object(_) => "a mapping",
    }
}

fn type_list(types: &[String]) -> String {
    let names: Vec<&str> = types
        .iter()
        .map(|t| match t.as_str() {
            "string" => "text",
            "integer" => "a whole number",
            "number" => "a number",
            "boolean" => "true or false",
            "array" => "a list",
            "object" => "a mapping",
            _ => "empty",
        })
        .collect();
    match names.as_slice() {
        [] => "another type".to_owned(),
        [one] => (*one).to_owned(),
        [rest @ .., final_one] => format!("{} or {final_one}", rest.join(", ")),
    }
}

impl Context<'_> {
    fn value(&self, pointer: &str) -> Option<&Value> {
        self.raw.pointer(pointer)
    }

    fn access_id(&self, pointer: &str) -> String {
        self.value(&format!("{pointer}/id"))
            .and_then(Value::as_str)
            .map_or_else(
                || readable_path(pointer),
                |id| format!("access entry `{id}`"),
            )
    }

    /// Describes the object at `pointer` for a message.
    fn describe(&self, pointer: &str) -> String {
        let parts: Vec<&str> = pointer.split('/').skip(1).collect();
        match parts.as_slice() {
            [] => format!("this {}", self.kind),
            ["access", _] => self.access_id(pointer),
            ["access", _, "login"] => format!("the login of {}", self.access_id(parent(pointer))),
            ["access", _, "identity"] => {
                format!("the identity of {}", self.access_id(parent(pointer)))
            }
            [.., "login", "secret"] => "the secret reference".to_owned(),
            [.., "login", "key"] => "the key reference".to_owned(),
            ["defaults", protocol] => format!("the `{protocol}` defaults"),
            ["defaults", protocol, "login"] => format!("the login in the `{protocol}` defaults"),
            ["links", _] => "the link".to_owned(),
            ["evidence", _] => "the evidence".to_owned(),
            ["changes", _] => "the change".to_owned(),
            _ => format!("`{}`", readable_path(pointer)),
        }
    }

    fn login_account(&self, login_pointer: &str) -> Option<&str> {
        self.value(&format!("{login_pointer}/account"))
            .and_then(Value::as_str)
    }
}

fn not_allowed_hint(context: &Context<'_>, field: &str, pointer: &str) -> String {
    let holder = parent(pointer);
    let in_login = holder.ends_with("/login");
    let in_defaults = holder.starts_with("/defaults/");
    let hint = match field {
        "user" | "secret" | "key"
            if in_login && context.login_account(holder) == Some("personal") =>
        {
            "A personal login has only `slot` and `method`, and each person maps the slot to their own \
             account. To suggest one account for everyone, use `account: shared`."
        }
        "slot" | "method" if in_login && context.login_account(holder) == Some("shared") => {
            "`slot` and `method` belong to personal logins. A shared login has `user`, `secret` and `key`."
        }
        "key" if in_login => {
            "Only SSH can log in with a key. Remove `key`, or put this login on an `ssh` entry."
        }
        "method" if in_login => "Only SSH logins can name a method. Remove `method`.",
        "user" | "secret" | "key" | "slot" | "method" | "password" => {
            "Account details belong inside `login`, for example `login: {account: shared, user: admin}`."
        }
        "emergency" if in_defaults => {
            "Emergency access is set on one access entry, with its own login. It is never inherited, so it \
             cannot be a default."
        }
        "emergency" => "Emergency access is not allowed on `mcp` entries. Remove `emergency`.",
        "verified" => {
            "A discovered resource is not confirmed yet, so it has no `verified` date. Remove `verified`, \
             and change `status` when a person has confirmed the resource."
        }
        "url" | "login" if in_defaults => {
            "Web defaults hold only a route. Each panel keeps its own URL and login."
        }
        "url" => "Only `web` entries have a URL. Other protocols use `host` and `port`.",
        "host" | "port" => "A web entry is reached by its URL. Put the host and port in `url`.",
        "connector" => "Only `mcp` entries name a connector.",
        "jump" => "Only a route with `type: jump` has `jump`.",
        "profile" | "expected" => "Only an `external` route has `profile` and `expected`.",
        "options" => "Only an `any` route lists `options`.",
        "undoes" => "Only an `undo` event names the event that it undoes.",
        "tls_spki" => {
            "SSH entries expect SSH host key fingerprints, in `ssh`. TLS key hashes are for web and RDP entries."
        }
        "ssh" => {
            "Web and RDP entries expect TLS key hashes, in `tls_spki`. SSH fingerprints are for SSH entries."
        }
        "access" => "A link is for information only and gives no access. Remove `access`.",
        _ => "Remove it, or move it to the object it belongs to.",
    };
    hint.to_owned()
}

fn unknown_field_hint(field: &str) -> String {
    let lower = field.to_lowercase();
    let hint = if [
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
        "Shared data never holds secret values. Remove it, and refer to the secret in a vault from \
         `login.secret` instead."
    } else if ["command", "exec", "script", "proxy", "shell", "run"]
        .iter()
        .any(|w| lower.contains(w))
    {
        "Workspace data cannot run anything. Remove it."
    } else if ["approv", "trust", "grant", "allow"]
        .iter()
        .any(|w| lower.contains(w))
    {
        "Workspace data cannot approve, trust or grant anything. Remove it."
    } else {
        "Check the spelling, or remove it. If a newer version of Leyline added it, update Leyline. \
         The file is kept as it is and never rewritten."
    };
    hint.to_owned()
}

fn required_hint(field: &str, because: Option<&str>) -> String {
    let hint = match (field, because) {
        ("login", Some("emergency")) => {
            "Emergency access needs its own login. It is never inherited."
        }
        ("user", Some("key")) => {
            "A shared login with a key needs the user name that the key logs in as."
        }
        ("evidence", _) => {
            "A discovered resource needs at least one piece of evidence, with a date, a source and a finding."
        }
        ("changes", _) => {
            "Events of this type list what changed in `changes`, each with `field` and `from` or `to`."
        }
        ("undoes", _) => "An `undo` event names the id of the event that it undoes.",
        ("url", _) => "A web entry needs the URL of its panel.",
        ("connector", _) => "An `mcp` entry names a connector, which each user approves locally.",
        ("jump", _) => {
            "A jump route names the SSH access entry to pass through, for example \
                        `jump: {resource: <id>, access: ssh}`."
        }
        ("profile", _) => {
            "An external route names a profile, which each user maps to a local check."
        }
        ("options", _) => "An `any` route lists at least two other routes in `options`.",
        ("slot", _) => {
            "A personal login names a slot, which each person maps to their own account."
        }
        ("account", _) => {
            "A login says whose account it is: `account: personal` or `account: shared`."
        }
        ("id", _) => {
            "Add an id. Objects use a lowercase UUID; access entries use a short name such as `ssh`."
        }
        _ => "",
    };
    if hint.is_empty() {
        match because {
            Some(because) => format!("Add `{field}`, or remove `{because}`."),
            None => format!("Add `{field}`."),
        }
    } else {
        hint.to_owned()
    }
}

/// What a pattern means, and how to fix a value that does not match it.
fn pattern_meaning(def: Option<&str>, field: &str, pointer: &str) -> (&'static str, &'static str) {
    match (def, field) {
        (Some("uuid"), "entry") if pointer.ends_with("/secret/entry") => (
            "a lowercase UUID, such as 11111111-1111-4111-8111-111111111111",
            "KeePassXC shows an entry's UUID as 32 hex digits. Write it in lowercase, with a hyphen \
             after the 8th, 12th, 16th and 20th digit. References use the UUID, never the title.",
        ),
        (Some("uuid"), _) => (
            "a lowercase UUID, such as 11111111-1111-4111-8111-111111111111",
            "References use ids, never names. Copy the id of the object you mean.",
        ),
        (Some("slug"), _) => (
            "a short name of lowercase letters, digits and hyphens",
            "Use a short name such as `lab` or `admin`. Paths and other local details stay on each computer.",
        ),
        (Some("host"), _) => (
            "a host name or IP address that does not start with a hyphen",
            "Keep only the host name or address.",
        ),
        (Some("user"), _) => (
            "a user name without spaces that does not start with a hyphen",
            "Keep only the user name.",
        ),
        (Some("sshFingerprint"), _) => (
            "an SSH key fingerprint: SHA256: followed by 43 characters of base64",
            "Copy the fingerprint as `ssh-keygen -l` shows it.",
        ),
        (Some("spkiHash"), _) => (
            "a TLS public key hash: sha256/ followed by 44 characters of base64",
            "Copy the hash of the certificate's public key.",
        ),
        (Some("wireguardKey"), _) => (
            "a WireGuard public key: 44 characters of base64 ending in =",
            "Peers are listed by public key, never by name. Private and preshared keys never belong here.",
        ),
        (_, "url") => (
            "an http or https URL with no user name or password",
            "Remove any user name or password from the URL. The login belongs in `login`.",
        ),
        (_, "task") => (
            "an https link without a login, query or fragment",
            "Remove the part from ? or #. Tokens never belong in the workspace.",
        ),
        (_, "cidr") => (
            "an address range such as 192.0.2.0/24",
            "Write the range as address/prefix.",
        ),
        (_, "field") => (
            "`version`, `model`, `serial`, `macs`, `facts.<name>` or `intended.<name>`",
            "Events record changes to these fields only.",
        ),
        _ if parent(pointer).ends_with("/macs") || field == "macs" => (
            "a lowercase MAC address with colons, such as 00:00:5e:00:53:01",
            "Write it in lowercase, with colons.",
        ),
        _ => (
            "in the form that schema v0 gives",
            "Compare it with the examples in the data model.",
        ),
    }
}

#[allow(clippy::too_many_lines)]
fn explain(context: &Context<'_>, error: &SchemaError) -> Diagnostic {
    let pointer = error.pointer.as_str();
    let field = last(pointer);
    let shown = context.value(pointer);
    let make =
        |code, message: String, hint: String| context.diagnostic(code, pointer, message, hint);
    match &error.kind {
        ErrorKind::Unexpected { field } if !Schema::v0().knows_field(field) => make(
            Code::UnknownField,
            format!(
                "`{field}` is not a field in schema v0 ({}).",
                context.describe(parent(pointer))
            ),
            unknown_field_hint(field),
        ),
        ErrorKind::Unexpected { field } | ErrorKind::NotAllowed { field } => make(
            Code::FieldNotAllowed,
            format!("`{field}` is not allowed in {}.", context.describe(parent(pointer))),
            not_allowed_hint(context, field, pointer),
        ),
        ErrorKind::Required { field } => make(
            Code::MissingField,
            format!("{} needs `{field}`.", capitalise(&context.describe(pointer))),
            required_hint(field, None),
        ),
        ErrorKind::DependentRequired { field, because } => make(
            Code::MissingField,
            format!(
                "{} has `{because}`, so it also needs `{field}`.",
                capitalise(&context.describe(pointer))
            ),
            required_hint(field, Some(because)),
        ),
        ErrorKind::RequiredOneOf { fields } => make(
            Code::MissingField,
            format!(
                "{} needs at least one of {}.",
                capitalise(&context.describe(pointer)),
                fields.iter().map(|f| format!("`{f}`")).collect::<Vec<_>>().join(", ")
            ),
            "A shared login suggests one account: give its user name, a secret reference, a key \
             reference, or more than one of them."
                .to_owned(),
        ),
        ErrorKind::Const { expected } => {
            if field == "emergency" {
                make(
                    Code::InvalidValue,
                    "`emergency` can only be `true`.".to_owned(),
                    "To make the entry an ordinary one, remove the field. Computers that have already seen \
                     it keep its limits."
                        .to_owned(),
                )
            } else if field == "source" && context.raw.get("result").is_some() {
                make(
                    Code::InvalidValue,
                    format!(
                        "`result` is only for events from a plan, but this event has `source: {}`.",
                        shown.map_or_else(String::new, display)
                    ),
                    "Remove `result`. Leyline sets it for plans that it ran.".to_owned(),
                )
            } else {
                make(
                    Code::InvalidValue,
                    format!("`{field}` must be `{}`.", display(expected)),
                    format!("Change the value to `{}`.", display(expected)),
                )
            }
        }
        ErrorKind::Enum { allowed } => {
            let value = shown.map_or_else(String::new, display);
            let holder = parent(pointer);
            if field == "protocol" && context.value(&format!("{holder}/identity")).is_some() {
                make(
                    Code::InvalidValue,
                    format!("An expected identity is only for `ssh`, `web` and `rdp` entries, not `{value}`."),
                    "Remove `identity` from this entry.".to_owned(),
                )
            } else if field == "provider" && holder.ends_with("/secret") && value == "ssh-agent" {
                make(
                    Code::InvalidValue,
                    "An `ssh-agent` fingerprint is a key, not a secret.".to_owned(),
                    "Move it to `key`.".to_owned(),
                )
            } else if field == "provider" && holder.ends_with("/key") {
                make(
                    Code::InvalidValue,
                    format!("`{value}` cannot hold an SSH key. A vault item is never a key."),
                    "Use `ssh-agent` with the key's fingerprint, or `local` with a slot that each person \
                     maps to their own key."
                        .to_owned(),
                )
            } else if field == "method" && shown.is_some_and(Value::is_array) {
                make(
                    Code::InvalidValue,
                    "`method` names one way to log in, never a list to try.".to_owned(),
                    format!("Choose one of: {}.", list(allowed)),
                )
            } else {
                make(
                    Code::InvalidValue,
                    format!("`{field}` is `{}`, which is not allowed here.", short(&value)),
                    format!("Use one of: {}.", list(allowed)),
                )
            }
        }
        ErrorKind::Type { expected } => {
            let in_values = matches!(
                pointer.split('/').nth(1),
                Some("facts" | "intended")
            ) || pointer.contains("/changes/");
            if in_values && expected.len() > 1 {
                make(
                    Code::InvalidValue,
                    format!(
                        "`{field}` is {}, but values must be short text, a number, true or false, or a list of texts.",
                        shown.map_or("empty", type_name)
                    ),
                    "Keep values short. Full configuration never belongs in facts; use a note for longer text."
                        .to_owned(),
                )
            } else {
                make(
                    Code::InvalidValue,
                    format!(
                        "`{field}` must be {}, not {}.",
                        type_list(expected),
                        shown.map_or("empty", type_name)
                    ),
                    "Change the value. Put text in quotes if YAML reads it as something else, for \
                     example \"7.10\"."
                        .to_owned(),
                )
            }
        }
        ErrorKind::Pattern { def, pattern } => {
            if field == "url" && pattern == "^https://" {
                make(
                    Code::InvalidValue,
                    "A web entry with an expected identity must use HTTPS.".to_owned(),
                    "Change the URL to https://, or remove `identity`.".to_owned(),
                )
            } else {
                let (meaning, hint) = pattern_meaning(def.as_deref(), &field, pointer);
                make(
                    Code::InvalidValue,
                    format!("`{}` must be {meaning}.", readable_path(pointer)),
                    hint.to_owned(),
                )
            }
        }
        ErrorKind::Format { .. } => make(
            Code::InvalidValue,
            format!("`{field}` is not a date in the form YYYY-MM-DD."),
            "Write the date in quotes, for example \"2026-12-01\".".to_owned(),
        ),
        ErrorKind::MinLength(_) => make(
            Code::InvalidValue,
            format!("`{field}` is empty."),
            "Add a value, or remove the field.".to_owned(),
        ),
        ErrorKind::MaxLength(n) => make(
            Code::InvalidValue,
            format!("`{field}` is longer than {n} characters."),
            "Shorten it. Longer text belongs in a note.".to_owned(),
        ),
        ErrorKind::Minimum(n) => make(
            Code::InvalidValue,
            format!("`{field}` must be at least {n}."),
            "Change the value.".to_owned(),
        ),
        ErrorKind::Maximum(n) => make(
            Code::InvalidValue,
            format!("`{field}` must be at most {n}."),
            "Change the value.".to_owned(),
        ),
        ErrorKind::MinItems(1) | ErrorKind::MinProperties(1) => make(
            Code::InvalidValue,
            format!("`{field}` is empty."),
            "Add at least one item, or remove the field.".to_owned(),
        ),
        ErrorKind::MinItems(n) | ErrorKind::MinProperties(n) => make(
            Code::InvalidValue,
            format!("`{field}` needs at least {n} items."),
            if field == "options" {
                "An `any` route chooses between at least two routes. With one, use that route directly."
            } else {
                "Add the missing items."
            }
            .to_owned(),
        ),
        ErrorKind::MaxItems(n) | ErrorKind::MaxProperties(n) => make(
            Code::InvalidValue,
            format!("`{field}` has more than {n} items."),
            "Keep only what is needed. Longer content belongs in a note.".to_owned(),
        ),
        ErrorKind::UniqueItems => make(
            Code::InvalidValue,
            format!("`{field}` lists the same value more than once."),
            "Remove the repeated value.".to_owned(),
        ),
        ErrorKind::PropertyName { name } => make(
            Code::InvalidValue,
            format!("`{name}` is not a valid name in `{}`.", readable_path(parent(pointer))),
            "Names are lowercase letters, digits and hyphens, for example `memory-mib`.".to_owned(),
        ),
        ErrorKind::False => make(
            Code::FieldNotAllowed,
            format!("`{field}` is not allowed here."),
            "Remove it.".to_owned(),
        ),
        ErrorKind::SeveralBranches => make(
            Code::InvalidValue,
            format!("{} matches more than one form, so its meaning is unclear.", capitalise(&context.describe(pointer))),
            "Remove the fields that make it ambiguous.".to_owned(),
        ),
        ErrorKind::NoMatch | ErrorKind::NoBranch { .. } => make(
            Code::InvalidValue,
            format!(
                "{} does not match any form that schema v0 allows.",
                capitalise(&context.describe(pointer))
            ),
            "Compare it with the examples in the data model.".to_owned(),
        ),
    }
}

fn capitalise(text: &str) -> String {
    let mut chars = text.chars();
    match chars.next() {
        Some(first) => first.to_uppercase().chain(chars).collect(),
        None => String::new(),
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
                        format!("Two access entries are called `{id}`."),
                        "Give each access entry of a resource its own id.".to_owned(),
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
                        format!("`{name}` is in both `facts` and `intended`."),
                        "Keep it in `facts` if it says what the resource is, or in `intended` if it says how \
                         the resource should be."
                            .to_owned(),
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
                    format!("`cidr` is `{}`, which is not a valid range: {reason}", short(cidr)),
                    "Write the network address and the prefix length, for example 192.0.2.0/24.".to_owned(),
                ));
            }
        }
        _ => {}
    }
}

/// Parses a CIDR range strictly: no bits may be set after the prefix.
pub(crate) fn parse_cidr(text: &str) -> Result<(IpAddr, u8), String> {
    let (address, prefix) = text
        .split_once('/')
        .ok_or_else(|| "it has no prefix length.".to_owned())?;
    let address: IpAddr = address
        .parse()
        .map_err(|_| "the address is not a valid IP address.".to_owned())?;
    let prefix: u8 = prefix
        .parse()
        .map_err(|_| "the prefix length is not a number.".to_owned())?;
    let (bits, value): (u8, u128) = match address {
        IpAddr::V4(v4) => (32, u128::from(u32::from(v4))),
        IpAddr::V6(v6) => (128, u128::from(v6)),
    };
    if prefix > bits {
        return Err(format!("the prefix length is more than {bits}."));
    }
    let host_bits = u32::from(bits - prefix);
    let host_mask = if host_bits == 0 {
        0
    } else {
        u128::MAX >> (128 - host_bits)
    };
    if value & host_mask != 0 {
        return Err(
            "the address has bits set after the prefix; use the network address.".to_owned(),
        );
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
