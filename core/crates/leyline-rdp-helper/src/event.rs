//! Events for the app: one JSON object per line on standard output.
use std::io::Write;

/// A JSON string literal.
pub fn jstr(s: &str) -> String {
    let mut o = String::with_capacity(s.len() + 2);
    o.push('"');
    for ch in s.chars() {
        match ch {
            '"' => o.push_str("\\\""),
            '\\' => o.push_str("\\\\"),
            '\n' => o.push_str("\\n"),
            c if (c as u32) < 0x20 => o.push_str(&format!("\\u{:04x}", c as u32)),
            c => o.push(c),
        }
    }
    o.push('"');
    o
}

/// A JSON number.
pub fn jnum(n: impl std::fmt::Display) -> String {
    n.to_string()
}

/// Writes `{"event":name, key:value, ...}`. Values are already JSON.
pub fn emit(name: &str, fields: &[(&str, String)]) {
    let mut line = format!("{{\"event\":{}", jstr(name));
    for (k, v) in fields {
        line.push_str(&format!(",{}:{}", jstr(k), v));
    }
    line.push_str("}\n");
    let mut out = std::io::stdout().lock();
    let _ = out.write_all(line.as_bytes());
    let _ = out.flush();
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn escapes() {
        assert_eq!(jstr("a\"b\\c\n\u{1}"), "\"a\\\"b\\\\c\\n\\u0001\"");
    }
}
