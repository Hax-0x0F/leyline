//! A strict YAML reader for workspace files.
//!
//! Workspace files are untrusted, so this reader accepts only what the data
//! model needs: one document of mappings, sequences and scalars. It refuses
//! anchors and aliases (which can expand into huge values), tags, duplicate
//! keys and keys that are not scalars, and it limits nesting and size. Plain
//! scalars follow the YAML 1.2 core schema; quoted scalars are always text.
//! It also records where each value starts, so problems can name a line.

use std::collections::HashMap;

use saphyr_parser::{Event, Parser, ScalarStyle, ScanError, Span};
use serde_json::{Map, Number, Value};

use crate::diagnostic::{Code, Position, pointer_join};
use crate::limits::Limits;
use crate::message::{Arg, Text, text};

/// A parsed YAML document as a JSON value, with the position of each value.
#[derive(Clone, Debug)]
pub(crate) struct Parsed {
    pub value: Value,
    pub positions: Positions,
}

/// Where each value starts, by JSON Pointer. A field of a mapping points to
/// its key.
#[derive(Clone, Debug, Default)]
pub(crate) struct Positions {
    map: HashMap<String, Position>,
}

impl Positions {
    /// The position of the value at `pointer`, or of its nearest parent.
    pub(crate) fn find(&self, pointer: &str) -> Option<Position> {
        let mut pointer = pointer;
        loop {
            if let Some(position) = self.map.get(pointer) {
                return Some(*position);
            }
            pointer = &pointer[..pointer.rfind('/')?];
        }
    }

    /// Moves every position down by `lines`, for front matter after `---`.
    pub(crate) fn shift(&mut self, lines: u32) {
        for position in self.map.values_mut() {
            position.line = position.line.saturating_add(lines);
        }
    }
}

/// Why a YAML text could not be read.
#[derive(Clone, Debug)]
pub(crate) struct YamlError {
    pub code: Code,
    pub text: Text,
    pub fix: Text,
    pub position: Option<Position>,
}

impl YamlError {
    fn new(code: Code, position: Position, message: Text, fix: Text) -> Self {
        YamlError {
            code,
            text: message,
            fix,
            position: Some(position),
        }
    }
}

enum Frame {
    Sequence {
        pointer: String,
        items: Vec<Value>,
    },
    Mapping {
        pointer: String,
        map: Map<String, Value>,
        key: Option<String>,
    },
}

impl Frame {
    fn child_pointer(&self) -> String {
        match self {
            Frame::Sequence { pointer, items } => pointer_join(pointer, &items.len().to_string()),
            Frame::Mapping { pointer, key, .. } => {
                pointer_join(pointer, key.as_deref().unwrap_or(""))
            }
        }
    }
}

fn to_u32(n: usize) -> u32 {
    u32::try_from(n).unwrap_or(u32::MAX)
}

fn position(span: &Span) -> Position {
    Position {
        line: to_u32(span.start.line()),
        column: to_u32(span.start.col().saturating_add(1)),
    }
}

fn syntax_error(error: &ScanError) -> YamlError {
    let marker = error.marker();
    if error.info().contains("recursion limit") {
        return YamlError::new(
            Code::YamlTooDeep,
            Position {
                line: to_u32(marker.line()),
                column: to_u32(marker.col().saturating_add(1)),
            },
            text::yaml_too_deep_to_read(),
            text::yaml_too_deep_fix(),
        );
    }
    YamlError {
        code: Code::YamlSyntax,
        text: text::yaml_syntax(Arg::detail(error.info())),
        fix: text::yaml_syntax_fix(),
        position: Some(Position {
            line: to_u32(marker.line()),
            column: to_u32(marker.col().saturating_add(1)),
        }),
    }
}

/// Parses one YAML document.
pub(crate) fn parse(text: &str, limits: &Limits) -> Result<Parsed, YamlError> {
    let mut parser = Parser::new_from_str(text);
    let mut stack: Vec<Frame> = Vec::new();
    let mut root: Option<Value> = None;
    let mut positions = Positions::default();
    let mut documents = 0usize;
    let mut nodes = 0usize;

    while let Some(item) = parser.next_event() {
        let (event, span) = item.map_err(|error| syntax_error(&error))?;
        let at = position(&span);
        match event {
            Event::StreamStart | Event::Nothing | Event::DocumentEnd => {}
            Event::StreamEnd => break,
            Event::DocumentStart(_) => {
                documents += 1;
                if documents > 1 {
                    return Err(YamlError::new(
                        Code::YamlMultipleDocuments,
                        at,
                        text::yaml_multiple_documents(),
                        text::yaml_multiple_documents_fix(),
                    ));
                }
            }
            Event::Alias(_) => {
                return Err(YamlError::new(
                    Code::YamlAlias,
                    at,
                    text::yaml_alias(),
                    text::yaml_alias_fix(),
                ));
            }
            Event::Scalar(value, style, anchor, tag) => {
                refuse_anchor_and_tag(anchor, tag.is_some(), at)?;
                if take_key(&mut stack, &mut positions, &value, at)? {
                    continue;
                }
                count_node(&mut nodes, limits, at)?;
                let value = resolve(&value, style).map_err(|message| {
                    YamlError::new(
                        Code::YamlUnsupportedValue,
                        at,
                        message,
                        text::yaml_quote_value_fix(),
                    )
                })?;
                attach(&mut stack, &mut root, &mut positions, value, at);
            }
            Event::SequenceStart(anchor, ref tag) | Event::MappingStart(anchor, ref tag) => {
                refuse_anchor_and_tag(anchor, tag.is_some(), at)?;
                count_node(&mut nodes, limits, at)?;
                let mapping = matches!(event, Event::MappingStart(..));
                open_collection(&mut stack, &mut positions, mapping, limits, at)?;
            }
            Event::SequenceEnd | Event::MappingEnd => {
                let value = match stack.pop() {
                    Some(Frame::Sequence { items, .. }) => Value::Array(items),
                    Some(Frame::Mapping { map, .. }) => Value::Object(map),
                    None => continue,
                };
                attach(&mut stack, &mut root, &mut positions, value, at);
            }
        }
    }

    match root {
        Some(Value::Null) | None => Err(YamlError {
            code: Code::YamlEmpty,
            text: text::yaml_empty(),
            fix: text::yaml_empty_fix(),
            position: None,
        }),
        Some(value) => Ok(Parsed { value, positions }),
    }
}

/// Starts a sequence or a mapping inside the current one.
fn open_collection(
    stack: &mut Vec<Frame>,
    positions: &mut Positions,
    mapping: bool,
    limits: &Limits,
    at: Position,
) -> Result<(), YamlError> {
    if let Some(Frame::Mapping { key: None, .. }) = stack.last() {
        return Err(YamlError::new(
            Code::YamlUnsupportedValue,
            at,
            text::yaml_collection_key(),
            text::yaml_collection_key_fix(),
        ));
    }
    if stack.len() >= limits.max_yaml_depth {
        return Err(YamlError::new(
            Code::YamlTooDeep,
            at,
            text::yaml_too_deep(limits.max_yaml_depth),
            text::yaml_too_deep_fix(),
        ));
    }
    let pointer = stack.last().map_or_else(String::new, Frame::child_pointer);
    positions.map.entry(pointer.clone()).or_insert(at);
    stack.push(if mapping {
        Frame::Mapping {
            pointer,
            map: Map::new(),
            key: None,
        }
    } else {
        Frame::Sequence {
            pointer,
            items: Vec::new(),
        }
    });
    Ok(())
}

/// If a mapping waits for a key, takes `name` as that key and returns true.
fn take_key(
    stack: &mut [Frame],
    positions: &mut Positions,
    name: &str,
    at: Position,
) -> Result<bool, YamlError> {
    let Some(Frame::Mapping {
        pointer,
        map,
        key: key @ None,
    }) = stack.last_mut()
    else {
        return Ok(false);
    };
    if map.contains_key(name) {
        return Err(YamlError::new(
            Code::YamlDuplicateKey,
            at,
            text::yaml_duplicate_key(name),
            text::yaml_duplicate_key_fix(),
        ));
    }
    positions
        .map
        .entry(pointer_join(pointer, name))
        .or_insert(at);
    *key = Some(name.to_owned());
    Ok(true)
}

fn refuse_anchor_and_tag(anchor: usize, tagged: bool, at: Position) -> Result<(), YamlError> {
    if anchor != 0 {
        return Err(YamlError::new(
            Code::YamlAlias,
            at,
            text::yaml_anchor(),
            text::yaml_alias_fix(),
        ));
    }
    if tagged {
        return Err(YamlError::new(
            Code::YamlTag,
            at,
            text::yaml_tag(),
            text::yaml_tag_fix(),
        ));
    }
    Ok(())
}

fn count_node(nodes: &mut usize, limits: &Limits, at: Position) -> Result<(), YamlError> {
    *nodes += 1;
    if *nodes > limits.max_yaml_nodes {
        return Err(YamlError::new(
            Code::YamlTooManyNodes,
            at,
            text::yaml_too_many_nodes(limits.max_yaml_nodes),
            text::yaml_too_many_nodes_fix(),
        ));
    }
    Ok(())
}

fn attach(
    stack: &mut [Frame],
    root: &mut Option<Value>,
    positions: &mut Positions,
    value: Value,
    at: Position,
) {
    match stack.last_mut() {
        None => {
            positions.map.entry(String::new()).or_insert(at);
            *root = Some(value);
        }
        Some(Frame::Sequence { pointer, items }) => {
            positions
                .map
                .entry(pointer_join(pointer, &items.len().to_string()))
                .or_insert(at);
            items.push(value);
        }
        Some(Frame::Mapping { map, key, .. }) => {
            if let Some(key) = key.take() {
                map.insert(key, value);
            }
        }
    }
}

/// Resolves a scalar with the YAML 1.2 core schema. Quoted and block
/// scalars are always text.
fn resolve(text: &str, style: ScalarStyle) -> Result<Value, Text> {
    if style != ScalarStyle::Plain {
        return Ok(Value::String(text.to_owned()));
    }
    match text {
        "" | "~" | "null" | "Null" | "NULL" => return Ok(Value::Null),
        "true" | "True" | "TRUE" => return Ok(Value::Bool(true)),
        "false" | "False" | "FALSE" => return Ok(Value::Bool(false)),
        _ => {}
    }
    let unsigned = text.strip_prefix(['-', '+']).unwrap_or(text);
    if matches!(
        unsigned,
        ".inf" | ".Inf" | ".INF" | ".nan" | ".NaN" | ".NAN"
    ) {
        return Err(text::yaml_not_finite(text));
    }
    if !unsigned.is_empty() && unsigned.bytes().all(|b| b.is_ascii_digit()) {
        return text
            .parse::<i64>()
            .map(Value::from)
            .or_else(|_| text.parse::<u64>().map(Value::from))
            .map_err(|_| text::yaml_number_too_large(text));
    }
    for (prefix, radix) in [("0o", 8), ("0x", 16)] {
        if let Some(digits) = text.strip_prefix(prefix)
            && !digits.is_empty()
            && digits.chars().all(|c| c.is_digit(radix))
        {
            return i64::from_str_radix(digits, radix)
                .map(Value::from)
                .map_err(|_| text::yaml_number_too_large(text));
        }
    }
    if is_core_float(unsigned) {
        return match text.parse::<f64>().ok().and_then(Number::from_f64) {
            Some(number) => Ok(Value::Number(number)),
            None => Err(text::yaml_number_out_of_range(text)),
        };
    }
    Ok(Value::String(text.to_owned()))
}

/// `(\.[0-9]+|[0-9]+(\.[0-9]*)?)([eE][-+]?[0-9]+)?`, without the sign.
fn is_core_float(text: &str) -> bool {
    let (mantissa, exponent) = match text.find(['e', 'E']) {
        Some(index) => (&text[..index], Some(&text[index + 1..])),
        None => (text, None),
    };
    let digits = |s: &str| !s.is_empty() && s.bytes().all(|b| b.is_ascii_digit());
    let mantissa_ok = match mantissa.split_once('.') {
        Some(("", fraction)) => digits(fraction),
        Some((whole, fraction)) => digits(whole) && (fraction.is_empty() || digits(fraction)),
        None => digits(mantissa),
    };
    let exponent_ok = exponent.is_none_or(|e| digits(e.strip_prefix(['-', '+']).unwrap_or(e)));
    mantissa_ok && exponent_ok
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    fn parse_ok(text: &str) -> Parsed {
        parse(text, &Limits::default()).unwrap_or_else(|e| panic!("{}", e.text.english()))
    }

    fn parse_err(text: &str) -> Code {
        parse(text, &Limits::default()).expect_err("must fail").code
    }

    #[test]
    fn core_schema_scalars() {
        let parsed = parse_ok(
            "a: 10\nb: \"10\"\nc: 7.24.7\nd: 7.5\ne: true\nf: yes\ng: ~\nh: 2001:db8::10\n\
             i: 0x1f\nj: 2026-12-01\nk: -3\nl: 1e3\n",
        );
        assert_eq!(
            parsed.value,
            json!({"a": 10, "b": "10", "c": "7.24.7", "d": 7.5, "e": true, "f": "yes",
                   "g": null, "h": "2001:db8::10", "i": 31, "j": "2026-12-01", "k": -3, "l": 1000.0})
        );
    }

    // scripts/test_validate_schema.py has the same cases. Keep the two in step.
    #[test]
    fn yaml_1_1_values_are_text() {
        let parsed =
            parse_ok("a: on\nb: NO\nc: 1:20\nd: 2026-12-01 10:00:00\ne: 0b101\nf: 1_000\ng: y\n");
        assert_eq!(
            parsed.value,
            json!({"a": "on", "b": "NO", "c": "1:20", "d": "2026-12-01 10:00:00", "e": "0b101",
                   "f": "1_000", "g": "y"})
        );
    }

    #[test]
    fn quoted_and_block_scalars_are_text() {
        let parsed = parse_ok("a: 'true'\nb: |\n  10\nc: \"\"\nd:\n");
        assert_eq!(
            parsed.value,
            json!({"a": "true", "b": "10\n", "c": "", "d": null})
        );
    }

    #[test]
    fn numbers() {
        let parsed = parse_ok("a: 0o17\nb: +5\nc: 007\nd: .5\ne: 1.\nf: -0x1f\ng: 0X1F\n");
        assert_eq!(
            parsed.value,
            json!({"a": 15, "b": 5, "c": 7, "d": 0.5, "e": 1.0, "f": "-0x1f", "g": "0X1F"})
        );
    }

    #[test]
    fn refuses_more() {
        assert_eq!(parse_err("a: !local x\n"), Code::YamlTag);
        assert_eq!(parse_err("a: 1\n'a': 2\n"), Code::YamlDuplicateKey);
        assert_eq!(parse_err("a: 1e999\n"), Code::YamlUnsupportedValue);
    }

    #[test]
    fn positions_point_to_keys_and_items() {
        let parsed =
            parse_ok("schema: leyline/v0\naccess:\n  - id: ssh\n    protocol: ssh\n  - id: web\n");
        let line = |p: &str| parsed.positions.find(p).map(|p| p.line);
        assert_eq!(line(""), Some(1));
        assert_eq!(line("/access"), Some(2));
        assert_eq!(line("/access/0"), Some(3));
        assert_eq!(line("/access/0/protocol"), Some(4));
        assert_eq!(line("/access/1/id"), Some(5));
        assert_eq!(line("/access/1/missing"), Some(5));
    }

    #[test]
    fn refuses_hostile_and_ambiguous_yaml() {
        assert_eq!(parse_err("a: &x 1\nb: *x\n"), Code::YamlAlias);
        assert_eq!(parse_err("a: !!binary aGk=\n"), Code::YamlTag);
        assert_eq!(parse_err("a: 1\na: 2\n"), Code::YamlDuplicateKey);
        assert_eq!(parse_err("a: 1\n---\nb: 2\n"), Code::YamlMultipleDocuments);
        assert_eq!(parse_err("? [a]\n: 1\n"), Code::YamlUnsupportedValue);
        assert_eq!(parse_err("a: .inf\n"), Code::YamlUnsupportedValue);
        assert_eq!(
            parse_err("a: 99999999999999999999999\n"),
            Code::YamlUnsupportedValue
        );
        assert_eq!(parse_err("a: [1, 2\n"), Code::YamlSyntax);
        assert_eq!(parse_err(""), Code::YamlEmpty);
        assert_eq!(parse_err("# only a comment\n"), Code::YamlEmpty);
    }

    #[test]
    fn limits_depth_and_size() {
        let deep = format!("{}{}", "[".repeat(100), "]".repeat(100));
        assert_eq!(parse_err(&deep), Code::YamlTooDeep);
        let limits = Limits {
            max_yaml_nodes: 10,
            ..Limits::default()
        };
        let many = format!("[{}]", vec!["1"; 20].join(", "));
        assert_eq!(
            parse(&many, &limits).expect_err("too many").code,
            Code::YamlTooManyNodes
        );
    }

    #[test]
    fn floats() {
        for ok in ["1.5", ".5", "1.", "1e5", "1.5E-3"] {
            assert!(is_core_float(ok), "{ok}");
        }
        for not in ["1.2.3", "e5", ".", "1e", "1.5e+", "abc"] {
            assert!(!is_core_float(not), "{not}");
        }
    }
}
