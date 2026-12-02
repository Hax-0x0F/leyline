//! `leyline`: the command line interface to the Leyline core.
//!
//! It reads and checks workspaces and never changes them. The output shapes
//! and exit codes are documented in `core/README.md`.

use std::fs::File;
use std::io::{self, Read, Write};
use std::path::{Path, PathBuf};
use std::process::ExitCode;

use clap::{Parser, Subcommand};
use leyline_core::{Diagnostic, Limits, Report, SearchResults, Workspace, check_file};
use serde_json::{Value, json};

/// Exit code: the check passed, or the search found something.
const EXIT_OK: u8 = 0;
/// Exit code: the check found errors, or the search found nothing.
const EXIT_FOUND: u8 = 1;
/// Exit code: the command could not run.
const EXIT_FAILED: u8 = 2;

#[derive(Parser)]
#[command(
    name = "leyline",
    version,
    about = "Reads and checks Leyline workspaces. It never changes them."
)]
struct Cli {
    #[command(subcommand)]
    command: Command,
}

#[derive(Subcommand)]
enum Command {
    /// Check a workspace folder, or one object file on its own.
    ///
    /// Exit code 0: no errors (warnings are allowed). 1: errors were found.
    /// 2: the check could not run.
    Check {
        /// A workspace folder, or one .yml or .md object file.
        path: PathBuf,
        /// Print JSON instead of text.
        #[arg(long)]
        json: bool,
    },
    /// Search names, ids, addresses, tags, notes and procedure text.
    ///
    /// Exit code 0: something was found. 1: nothing was found. 2: the search
    /// could not run.
    Search {
        /// A workspace folder.
        path: PathBuf,
        /// The text to find. Case does not matter.
        query: String,
        /// Print JSON instead of text.
        #[arg(long)]
        json: bool,
        /// The most matches to show.
        #[arg(long, default_value_t = 200)]
        limit: usize,
    },
}

fn main() -> ExitCode {
    let cli = Cli::parse();
    let (json, result) = match cli.command {
        Command::Check { path, json } => (json, check(&path, json)),
        Command::Search {
            path,
            query,
            json,
            limit,
        } => (json, search(&path, &query, json, limit)),
    };
    match result {
        Ok(code) => ExitCode::from(code),
        Err(message) => {
            if json {
                emit(&json!({"format": "leyline.error/1", "error": message}));
            } else {
                eprintln!("leyline: {}", clean(&message));
            }
            ExitCode::from(EXIT_FAILED)
        }
    }
}

fn check(path: &Path, json: bool) -> Result<u8, String> {
    let limits = Limits::default();
    let metadata =
        std::fs::metadata(path).map_err(|e| format!("cannot open {}: {e}", path.display()))?;
    let (target, report, identity) = if metadata.is_dir() {
        let workspace = Workspace::open(path, &limits)
            .map_err(|e| format!("cannot open {}: {e}", path.display()))?;
        let identity = workspace
            .identity()
            .map(|(id, name)| json!({"id": id.as_str(), "name": name}));
        ("workspace", workspace.check(), identity)
    } else {
        let name = path.to_string_lossy();
        let extension = path
            .extension()
            .and_then(|e| e.to_str())
            .unwrap_or_default();
        if !["yml", "yaml", "md"].contains(&extension) {
            return Err(format!("{name} is not a folder, a .yml file or a .md file"));
        }
        let bytes = read_file(path, limits.max_file_size)
            .map_err(|e| format!("cannot read {name}: {e}"))?;
        ("file", check_file(&name, bytes, &limits), None)
    };
    if json {
        emit(&check_json(target, &report, identity.as_ref()));
    } else {
        print_report(target, &report);
    }
    Ok(if report.passed() { EXIT_OK } else { EXIT_FOUND })
}

fn read_file(path: &Path, limit: u64) -> io::Result<Vec<u8>> {
    let mut bytes = Vec::new();
    File::open(path)?
        .take(limit.saturating_add(1))
        .read_to_end(&mut bytes)?;
    Ok(bytes)
}

fn search(path: &Path, query: &str, json: bool, limit: usize) -> Result<u8, String> {
    if query.trim().is_empty() {
        return Err("the query is empty".to_owned());
    }
    let workspace = Workspace::open(path, &Limits::default())
        .map_err(|e| format!("cannot open {}: {e}", path.display()))?;
    let results = workspace.search(query, limit);
    let report = workspace.check();
    if json {
        emit(&search_json(query, &results, &report));
    } else {
        print_search(&results, &report);
    }
    Ok(if results.matches.is_empty() {
        EXIT_FOUND
    } else {
        EXIT_OK
    })
}

fn emit(value: &Value) {
    let text = serde_json::to_string_pretty(value).unwrap_or_default();
    let mut out = io::stdout().lock();
    // A closed pipe is not an error worth reporting.
    let _ = writeln!(out, "{text}");
}

fn problem_json(problem: &Diagnostic) -> Value {
    json!({
        "code": problem.code.as_str(),
        "severity": problem.severity().as_str(),
        "file": problem.file,
        "line": problem.line,
        "column": problem.column,
        "field": problem.field_path(),
        "pointer": problem.pointer,
        "message": problem.message,
        "hint": problem.hint,
        "related": problem.related.iter().map(|r| json!({"file": r.file, "line": r.line})).collect::<Vec<_>>(),
    })
}

fn check_json(target: &str, report: &Report, workspace: Option<&Value>) -> Value {
    json!({
        "format": "leyline.check/1",
        "target": target,
        "workspace": workspace,
        "passed": report.passed(),
        "read_only": report.read_only(),
        "summary": {
            "files": report.files,
            "objects": report.objects,
            "notes": report.notes,
            "errors": report.errors(),
            "warnings": report.warnings(),
        },
        "problems": report.problems.iter().map(problem_json).collect::<Vec<_>>(),
    })
}

fn search_json(query: &str, results: &SearchResults, report: &Report) -> Value {
    json!({
        "format": "leyline.search/1",
        "query": query,
        "matches": results.matches.iter().map(|m| json!({
            "file": m.file,
            "line": m.line,
            "space": m.space,
            "kind": m.kind,
            "id": m.id,
            "name": m.name,
            "field": m.field,
            "text": m.text,
        })).collect::<Vec<_>>(),
        "truncated": results.truncated,
        "problems": {"errors": report.errors(), "warnings": report.warnings()},
    })
}

/// Replaces control and bidirectional formatting characters, so text from a
/// workspace cannot move the cursor, change colours or reorder a line in a
/// terminal.
fn clean(text: &str) -> String {
    text.chars()
        .map(|c| {
            if c.is_control() || matches!(c, '\u{200e}' | '\u{200f}' | '\u{202a}'..='\u{202e}' | '\u{2066}'..='\u{2069}') {
                '\u{fffd}'
            } else {
                c
            }
        })
        .collect()
}

fn plural(n: usize, one: &str, many: &str) -> String {
    format!("{n} {}", if n == 1 { one } else { many })
}

fn print_report(target: &str, report: &Report) {
    let mut out = io::stdout().lock();
    for problem in &report.problems {
        let file = problem.file.as_deref().unwrap_or("(workspace)");
        let place = match (problem.line, problem.column) {
            (Some(line), Some(column)) => format!("{file}:{line}:{column}"),
            (Some(line), None) => format!("{file}:{line}"),
            _ => file.to_owned(),
        };
        let _ = writeln!(
            out,
            "{}: {}[{}] {}",
            clean(&place),
            problem.severity(),
            problem.code,
            clean(&problem.message)
        );
        if let Some(field) = problem.field_path() {
            let _ = writeln!(out, "    field: {}", clean(&field));
        }
        let _ = writeln!(out, "    fix: {}", clean(&problem.hint));
        for related in &problem.related {
            let line = related.line.map_or_else(String::new, |l| format!(":{l}"));
            let _ = writeln!(out, "    see also: {}{line}", clean(&related.file));
        }
    }
    let counted = if target == "file" {
        "in the file; references to other files were not checked".to_owned()
    } else {
        format!(
            "in {} ({}, {})",
            plural(report.files, "file", "files"),
            plural(report.objects, "object", "objects"),
            plural(report.notes, "note", "notes")
        )
    };
    if report.problems.is_empty() {
        let _ = writeln!(out, "No problems {counted}.");
    } else {
        let _ = writeln!(
            out,
            "\n{} and {} {counted}.",
            plural(report.errors(), "error", "errors"),
            plural(report.warnings(), "warning", "warnings")
        );
    }
    if report.read_only() {
        let _ = writeln!(
            out,
            "Some files use a newer schema or unknown fields. They are kept as they are, and an editor \
             would open this workspace read-only."
        );
    }
}

fn print_search(results: &SearchResults, report: &Report) {
    let mut out = io::stdout().lock();
    for m in &results.matches {
        let line = m.line.map_or_else(String::new, |l| format!(":{l}"));
        let what = match (&m.kind, &m.name) {
            (Some(kind), Some(name)) => format!("{kind} {name}"),
            (Some(kind), None) => kind.clone(),
            (None, Some(name)) => name.clone(),
            (None, None) => String::new(),
        };
        let _ = writeln!(
            out,
            "{}{line}  {}  {}: {}",
            clean(&m.file),
            clean(&what),
            clean(&m.field),
            clean(&m.text)
        );
    }
    if results.matches.is_empty() {
        let _ = writeln!(out, "No matches.");
    } else if results.truncated {
        let _ = writeln!(
            out,
            "\nShowing the first {}. Use --limit to see more.",
            plural(results.matches.len(), "match", "matches")
        );
    } else {
        let _ = writeln!(
            out,
            "\n{}.",
            plural(results.matches.len(), "match", "matches")
        );
    }
    if report.errors() > 0 {
        eprintln!(
            "Note: the workspace has {}, so some data may be missing. Run `leyline check`.",
            plural(report.errors(), "error", "errors")
        );
    }
}

#[cfg(test)]
mod tests {
    use super::clean;

    #[test]
    fn cleans_terminal_controls() {
        assert_eq!(
            clean("a\u{1b}[31mb\nc\u{202e}d"),
            "a\u{fffd}[31mb\u{fffd}c\u{fffd}d"
        );
        assert_eq!(clean("zażółć"), "zażółć");
    }
}
