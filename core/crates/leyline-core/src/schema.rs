//! Validation against `schema/v0/leyline.schema.json`.
//!
//! The schema file is the contract (ADR 0013), so it is embedded as it is and
//! evaluated here, instead of copying its rules into code. This evaluator
//! supports the JSON Schema 2020-12 keywords that the schema uses. Loading
//! fails on any other keyword, so a schema change that needs more cannot be
//! ignored silently.

use std::collections::{BTreeSet, HashMap};
use std::sync::OnceLock;

use regex::Regex;
use serde_json::{Map, Value};

use crate::diagnostic::pointer_join;

/// The schema v0 file, exactly as in the repository.
pub(crate) const V0_SOURCE: &str = include_str!("../../../../schema/v0/leyline.schema.json");

/// The value of the `schema` field that this version reads.
pub const SCHEMA_V0: &str = "leyline/v0";

/// Keywords this evaluator understands. Annotations are listed too.
const KEYWORDS: &[&str] = &[
    "$schema",
    "$id",
    "$defs",
    "$ref",
    "title",
    "description",
    "default",
    "type",
    "const",
    "enum",
    "required",
    "properties",
    "additionalProperties",
    "propertyNames",
    "minProperties",
    "maxProperties",
    "dependentRequired",
    "dependentSchemas",
    "items",
    "minItems",
    "maxItems",
    "uniqueItems",
    "pattern",
    "minLength",
    "maxLength",
    "format",
    "minimum",
    "maximum",
    "allOf",
    "anyOf",
    "oneOf",
    "if",
    "then",
    "else",
];

/// One way in which a value does not match the schema.
#[derive(Clone, Debug, PartialEq)]
pub(crate) struct SchemaError {
    /// JSON Pointer to the value.
    pub pointer: String,
    pub kind: ErrorKind,
}

#[derive(Clone, Debug, PartialEq)]
pub(crate) enum ErrorKind {
    Type {
        expected: Vec<String>,
    },
    Required {
        field: String,
    },
    /// A field that `additionalProperties: false` does not allow. The pointer
    /// is the field's own.
    Unexpected {
        field: String,
    },
    /// A field whose schema is `false`. The pointer is the field's own.
    NotAllowed {
        field: String,
    },
    DependentRequired {
        field: String,
        because: String,
    },
    Const {
        expected: Value,
    },
    Enum {
        allowed: Vec<Value>,
    },
    Pattern {
        /// The name of the `$defs` entry the pattern comes from, if any.
        def: Option<String>,
        pattern: String,
    },
    MinLength(u64),
    MaxLength(u64),
    Minimum(f64),
    Maximum(f64),
    MinItems(u64),
    MaxItems(u64),
    UniqueItems,
    MinProperties(u64),
    MaxProperties(u64),
    PropertyName {
        name: String,
    },
    Format {
        format: String,
    },
    /// `false` as a schema, outside `properties`.
    False,
    /// No branch of `oneOf` or `anyOf` matched. Each branch keeps its errors.
    NoBranch {
        branches: Vec<Vec<SchemaError>>,
    },
    /// More than one branch of `oneOf` matched.
    SeveralBranches,
    /// Summary of `anyOf` branches that each need one field: at least one of
    /// these fields is needed.
    RequiredOneOf {
        fields: Vec<String>,
    },
    /// Summary of branches with nothing in common.
    NoMatch,
}

/// A loaded schema.
pub(crate) struct Schema {
    root: Value,
    patterns: HashMap<String, Regex>,
    pattern_defs: HashMap<String, String>,
    property_names: BTreeSet<String>,
}

impl Schema {
    /// Schema v0, loaded once.
    pub(crate) fn v0() -> &'static Schema {
        static V0: OnceLock<Schema> = OnceLock::new();
        V0.get_or_init(|| {
            Schema::load(V0_SOURCE)
                .unwrap_or_else(|error| panic!("the embedded schema v0 cannot be loaded: {error}"))
        })
    }

    /// Loads a schema and checks that every keyword is supported.
    pub(crate) fn load(text: &str) -> Result<Schema, String> {
        let root: Value = serde_json::from_str(text).map_err(|e| e.to_string())?;
        let mut schema = Schema {
            root: Value::Null,
            patterns: HashMap::new(),
            pattern_defs: HashMap::new(),
            property_names: BTreeSet::new(),
        };
        schema.prepare(&root, "", &root)?;
        if let Some(defs) = root.get("$defs").and_then(Value::as_object) {
            for (name, def) in defs {
                if let Some(pattern) = def.get("pattern").and_then(Value::as_str) {
                    schema.pattern_defs.insert(pattern.to_owned(), name.clone());
                }
            }
        }
        schema.root = root;
        Ok(schema)
    }

    fn prepare(&mut self, node: &Value, at: &str, root: &Value) -> Result<(), String> {
        let map = match node {
            Value::Bool(_) => return Ok(()),
            Value::Object(map) => map,
            _ => return Err(format!("{at}: a schema must be an object or a boolean")),
        };
        for (keyword, value) in map {
            if !KEYWORDS.contains(&keyword.as_str()) {
                return Err(format!("{at}: unsupported keyword `{keyword}`"));
            }
            let here = pointer_join(at, keyword);
            match keyword.as_str() {
                "$defs" | "properties" | "dependentSchemas" => {
                    let children = value
                        .as_object()
                        .ok_or_else(|| format!("{here}: must be an object"))?;
                    for (name, child) in children {
                        if keyword == "properties" {
                            self.property_names.insert(name.clone());
                        }
                        self.prepare(child, &pointer_join(&here, name), root)?;
                    }
                }
                "allOf" | "anyOf" | "oneOf" => {
                    let children = value
                        .as_array()
                        .ok_or_else(|| format!("{here}: must be an array"))?;
                    for (index, child) in children.iter().enumerate() {
                        self.prepare(child, &pointer_join(&here, &index.to_string()), root)?;
                    }
                }
                "additionalProperties" | "propertyNames" | "items" | "if" | "then" | "else" => {
                    self.prepare(value, &here, root)?;
                }
                "$ref" => {
                    let target = value
                        .as_str()
                        .ok_or_else(|| format!("{here}: must be a string"))?;
                    resolve_ref(root, target)
                        .ok_or_else(|| format!("{here}: cannot resolve {target}"))?;
                }
                "pattern" => {
                    let pattern = value
                        .as_str()
                        .ok_or_else(|| format!("{here}: must be a string"))?;
                    let regex = Regex::new(pattern).map_err(|e| format!("{here}: {e}"))?;
                    self.patterns.insert(pattern.to_owned(), regex);
                }
                "format" if value.as_str() != Some("date") => {
                    return Err(format!("{here}: only the `date` format is supported"));
                }
                _ => {}
            }
        }
        Ok(())
    }

    /// Whether schema v0 declares a field with this name anywhere.
    pub(crate) fn knows_field(&self, name: &str) -> bool {
        self.property_names.contains(name)
    }

    /// The kinds that the schema allows, from its top-level `kind` enum.
    pub(crate) fn kinds(&self) -> Vec<&str> {
        self.root
            .pointer("/properties/kind/enum")
            .and_then(Value::as_array)
            .map_or_else(Vec::new, |kinds| {
                kinds.iter().filter_map(Value::as_str).collect()
            })
    }

    /// Validates against the whole schema.
    #[cfg(test)]
    pub(crate) fn validate(&self, instance: &Value) -> Vec<SchemaError> {
        let mut out = Vec::new();
        self.eval(&self.root, instance, "", &mut out);
        out
    }

    /// Validates an object of a known kind: the top-level rules, then the
    /// `$defs` entry for its kind. This is equivalent to the whole schema,
    /// whose `oneOf` picks that entry by `kind`, but the errors are specific.
    pub(crate) fn validate_kind(&self, kind: &str, instance: &Value) -> Vec<SchemaError> {
        let mut out = Vec::new();
        if let Some(root) = self.root.as_object() {
            for (keyword, value) in root {
                if keyword != "oneOf" {
                    self.keyword(keyword, value, root, instance, "", &mut out);
                }
            }
        }
        if let Some(def) = self.root.pointer(&format!("/$defs/{kind}")) {
            self.eval(def, instance, "", &mut out);
        }
        out
    }

    fn eval(&self, schema: &Value, instance: &Value, at: &str, out: &mut Vec<SchemaError>) {
        match schema {
            Value::Bool(false) => out.push(SchemaError {
                pointer: at.to_owned(),
                kind: ErrorKind::False,
            }),
            Value::Object(map) => {
                for (keyword, value) in map {
                    self.keyword(keyword, value, map, instance, at, out);
                }
            }
            _ => {}
        }
    }

    fn is_valid(&self, schema: &Value, instance: &Value, at: &str) -> Result<(), Vec<SchemaError>> {
        let mut errors = Vec::new();
        self.eval(schema, instance, at, &mut errors);
        if errors.is_empty() {
            Ok(())
        } else {
            Err(errors)
        }
    }

    #[allow(clippy::too_many_lines)]
    fn keyword(
        &self,
        keyword: &str,
        value: &Value,
        schema: &Map<String, Value>,
        instance: &Value,
        at: &str,
        out: &mut Vec<SchemaError>,
    ) {
        let mut push = |kind| {
            out.push(SchemaError {
                pointer: at.to_owned(),
                kind,
            });
        };
        match keyword {
            "$ref" => {
                if let Some(target) = value.as_str().and_then(|t| resolve_ref(&self.root, t)) {
                    self.eval(target, instance, at, out);
                }
            }
            "type" => {
                let expected: Vec<String> = match value {
                    Value::String(one) => vec![one.clone()],
                    Value::Array(many) => many
                        .iter()
                        .filter_map(|t| t.as_str().map(str::to_owned))
                        .collect(),
                    _ => Vec::new(),
                };
                if !expected.iter().any(|t| has_type(instance, t)) {
                    push(ErrorKind::Type { expected });
                }
            }
            "const" => {
                if !json_equal(instance, value) {
                    push(ErrorKind::Const {
                        expected: value.clone(),
                    });
                }
            }
            "enum" => {
                let allowed = value.as_array().cloned().unwrap_or_default();
                if !allowed.iter().any(|v| json_equal(instance, v)) {
                    push(ErrorKind::Enum { allowed });
                }
            }
            "required" => {
                if let (Some(object), Some(names)) = (instance.as_object(), value.as_array()) {
                    for name in names.iter().filter_map(Value::as_str) {
                        if !object.contains_key(name) {
                            push(ErrorKind::Required {
                                field: name.to_owned(),
                            });
                        }
                    }
                }
            }
            "properties" => {
                if let (Some(object), Some(properties)) = (instance.as_object(), value.as_object())
                {
                    for (name, sub) in properties {
                        if let Some(child) = object.get(name) {
                            let here = pointer_join(at, name);
                            if sub == &Value::Bool(false) {
                                out.push(SchemaError {
                                    pointer: here,
                                    kind: ErrorKind::NotAllowed {
                                        field: name.clone(),
                                    },
                                });
                            } else {
                                self.eval(sub, child, &here, out);
                            }
                        }
                    }
                }
            }
            "additionalProperties" => {
                if let Some(object) = instance.as_object() {
                    let declared = schema.get("properties").and_then(Value::as_object);
                    for (name, child) in object {
                        if declared.is_some_and(|d| d.contains_key(name)) {
                            continue;
                        }
                        let here = pointer_join(at, name);
                        if value == &Value::Bool(false) {
                            out.push(SchemaError {
                                pointer: here,
                                kind: ErrorKind::Unexpected {
                                    field: name.clone(),
                                },
                            });
                        } else {
                            self.eval(value, child, &here, out);
                        }
                    }
                }
            }
            "propertyNames" => {
                if let Some(object) = instance.as_object() {
                    for name in object.keys() {
                        let here = pointer_join(at, name);
                        if self
                            .is_valid(value, &Value::String(name.clone()), &here)
                            .is_err()
                        {
                            out.push(SchemaError {
                                pointer: here,
                                kind: ErrorKind::PropertyName { name: name.clone() },
                            });
                        }
                    }
                }
            }
            "minProperties" | "maxProperties" => {
                if let (Some(object), Some(limit)) = (instance.as_object(), value.as_u64()) {
                    let count = object.len() as u64;
                    if keyword == "minProperties" && count < limit {
                        push(ErrorKind::MinProperties(limit));
                    } else if keyword == "maxProperties" && count > limit {
                        push(ErrorKind::MaxProperties(limit));
                    }
                }
            }
            "dependentRequired" => {
                if let (Some(object), Some(rules)) = (instance.as_object(), value.as_object()) {
                    for (name, needs) in rules {
                        if !object.contains_key(name) {
                            continue;
                        }
                        for need in needs
                            .as_array()
                            .into_iter()
                            .flatten()
                            .filter_map(Value::as_str)
                        {
                            if !object.contains_key(need) {
                                push(ErrorKind::DependentRequired {
                                    field: need.to_owned(),
                                    because: name.clone(),
                                });
                            }
                        }
                    }
                }
            }
            "dependentSchemas" => {
                if let (Some(object), Some(rules)) = (instance.as_object(), value.as_object()) {
                    for (name, sub) in rules {
                        if object.contains_key(name) {
                            self.eval(sub, instance, at, out);
                        }
                    }
                }
            }
            "items" => {
                if let Some(items) = instance.as_array() {
                    for (index, item) in items.iter().enumerate() {
                        self.eval(value, item, &pointer_join(at, &index.to_string()), out);
                    }
                }
            }
            "minItems" | "maxItems" => {
                if let (Some(items), Some(limit)) = (instance.as_array(), value.as_u64()) {
                    let count = items.len() as u64;
                    if keyword == "minItems" && count < limit {
                        push(ErrorKind::MinItems(limit));
                    } else if keyword == "maxItems" && count > limit {
                        push(ErrorKind::MaxItems(limit));
                    }
                }
            }
            "uniqueItems" => {
                if let (Some(items), Some(true)) = (instance.as_array(), value.as_bool()) {
                    let repeated = items
                        .iter()
                        .enumerate()
                        .any(|(i, a)| items[..i].iter().any(|b| json_equal(a, b)));
                    if repeated {
                        push(ErrorKind::UniqueItems);
                    }
                }
            }
            "pattern" => {
                if let (Some(text), Some(pattern)) = (instance.as_str(), value.as_str())
                    && let Some(regex) = self.patterns.get(pattern)
                    && !regex.is_match(text)
                {
                    push(ErrorKind::Pattern {
                        def: self.pattern_defs.get(pattern).cloned(),
                        pattern: pattern.to_owned(),
                    });
                }
            }
            "minLength" | "maxLength" => {
                if let (Some(text), Some(limit)) = (instance.as_str(), value.as_u64()) {
                    let count = text.chars().count() as u64;
                    if keyword == "minLength" && count < limit {
                        push(ErrorKind::MinLength(limit));
                    } else if keyword == "maxLength" && count > limit {
                        push(ErrorKind::MaxLength(limit));
                    }
                }
            }
            "minimum" | "maximum" => {
                if let (Some(number), Some(limit)) = (instance.as_f64(), value.as_f64())
                    && instance.is_number()
                {
                    if keyword == "minimum" && number < limit {
                        push(ErrorKind::Minimum(limit));
                    } else if keyword == "maximum" && number > limit {
                        push(ErrorKind::Maximum(limit));
                    }
                }
            }
            "format" => {
                if let (Some(text), Some("date")) = (instance.as_str(), value.as_str())
                    && !is_date(text)
                {
                    push(ErrorKind::Format {
                        format: "date".to_owned(),
                    });
                }
            }
            "allOf" => {
                for sub in value.as_array().into_iter().flatten() {
                    self.eval(sub, instance, at, out);
                }
            }
            "anyOf" | "oneOf" => {
                let mut branches = Vec::new();
                let mut matched = 0;
                for sub in value.as_array().into_iter().flatten() {
                    match self.is_valid(sub, instance, at) {
                        Ok(()) => matched += 1,
                        Err(errors) => branches.push(errors),
                    }
                }
                if matched == 0 {
                    push(ErrorKind::NoBranch { branches });
                } else if keyword == "oneOf" && matched > 1 {
                    push(ErrorKind::SeveralBranches);
                }
            }
            "if" => {
                let branch = if self.is_valid(value, instance, at).is_ok() {
                    schema.get("then")
                } else {
                    schema.get("else")
                };
                if let Some(branch) = branch {
                    self.eval(branch, instance, at, out);
                }
            }
            // Annotations, and keywords handled with another one.
            _ => {}
        }
    }
}

fn resolve_ref<'a>(root: &'a Value, target: &str) -> Option<&'a Value> {
    root.pointer(target.strip_prefix('#')?)
}

fn has_type(instance: &Value, name: &str) -> bool {
    match name {
        "object" => instance.is_object(),
        "array" => instance.is_array(),
        "string" => instance.is_string(),
        "boolean" => instance.is_boolean(),
        "null" => instance.is_null(),
        "number" => instance.is_number(),
        "integer" => match instance {
            Value::Number(n) => {
                n.is_i64() || n.is_u64() || n.as_f64().is_some_and(|f| f.fract() == 0.0)
            }
            _ => false,
        },
        _ => false,
    }
}

/// JSON equality, where 1 and 1.0 are the same number.
fn json_equal(a: &Value, b: &Value) -> bool {
    match (a, b) {
        (Value::Number(x), Value::Number(y)) => {
            match (x.as_i64(), y.as_i64(), x.as_u64(), y.as_u64()) {
                (Some(x), Some(y), _, _) => x == y,
                (_, _, Some(x), Some(y)) => x == y,
                _ => x.as_f64() == y.as_f64(),
            }
        }
        (Value::Array(x), Value::Array(y)) => {
            x.len() == y.len() && x.iter().zip(y).all(|(a, b)| json_equal(a, b))
        }
        (Value::Object(x), Value::Object(y)) => {
            x.len() == y.len()
                && x.iter()
                    .all(|(k, v)| y.get(k).is_some_and(|w| json_equal(v, w)))
        }
        _ => a == b,
    }
}

/// An RFC 3339 full date: `YYYY-MM-DD` with a real day of the month.
pub(crate) fn is_date(text: &str) -> bool {
    let bytes = text.as_bytes();
    if bytes.len() != 10 || bytes[4] != b'-' || bytes[7] != b'-' {
        return false;
    }
    let number = |range: std::ops::Range<usize>| -> Option<u32> {
        let part = &text[range];
        if part.bytes().all(|b| b.is_ascii_digit()) {
            part.parse().ok()
        } else {
            None
        }
    };
    let (Some(year), Some(month), Some(day)) = (number(0..4), number(5..7), number(8..10)) else {
        return false;
    };
    let leap = (year % 4 == 0 && year % 100 != 0) || year % 400 == 0;
    let days = match month {
        1 | 3 | 5 | 7 | 8 | 10 | 12 => 31,
        4 | 6 | 9 | 11 => 30,
        2 if leap => 29,
        2 => 28,
        _ => return false,
    };
    (1..=days).contains(&day)
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn schema_v0_loads_with_supported_keywords_only() {
        let schema = Schema::v0();
        assert!(schema.knows_field("access"));
        assert!(!schema.knows_field("password"));
        assert_eq!(schema.kinds().len(), 8);
    }

    #[test]
    fn unsupported_keywords_are_refused() {
        let error = Schema::load(r#"{"patternProperties": {}}"#)
            .err()
            .unwrap_or_default();
        assert!(error.contains("patternProperties"), "{error}");
        let error = Schema::load(r#"{"format": "email"}"#)
            .err()
            .unwrap_or_default();
        assert!(error.contains("date"), "{error}");
    }

    #[test]
    fn dates() {
        assert!(is_date("2026-12-01"));
        assert!(is_date("2024-02-29"));
        assert!(!is_date("2026-02-29"));
        assert!(!is_date("2026-13-01"));
        assert!(!is_date("2026-1-01"));
        assert!(!is_date("２026-12-01"));
    }

    #[test]
    fn numbers_compare_by_value() {
        assert!(json_equal(&json!(1), &json!(1.0)));
        assert!(!json_equal(&json!(1), &json!("1")));
    }

    #[test]
    fn kind_validation_matches_the_whole_schema() {
        let schema = Schema::v0();
        let object = json!({"schema": "leyline/v0", "kind": "route", "id": "11111111-1111-4111-8111-111111111111",
                            "name": "x", "type": "direct", "expected": {"vpn": "netbird", "network": "x"}});
        assert_eq!(schema.validate(&object).len(), 1);
        assert_eq!(schema.validate_kind("route", &object).len(), 1);
    }
}
