//! `leyline`: the command line interface to the Leyline core.
//!
//! It reads and checks workspaces and never changes them. The output shapes
//! and exit codes are documented in `core/README.md`.

use std::fs::File;
use std::io::{self, Read, Write};
use std::path::{Path, PathBuf};
use std::process::ExitCode;

use clap::{Parser, Subcommand};
use leyline_core::model::{Id, KeyRef, Login, LoginMethod, Protocol, SecretRef};
use leyline_core::{
    Code, Diagnostic, Level, Limits, Place, Reference, Report, Resolved, ResolvedAccess,
    ResolvedResource, SearchResults, SourceKind, Unresolved, Workspace, check_file, readable_path,
};
use serde_json::{Value, json};

/// Exit code: the check passed, the search found something, or every value
/// was shown.
const EXIT_OK: u8 = 0;
/// Exit code: the check found errors, the search found nothing, or some
/// values are unknown or name objects that do not resolve.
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
    /// Check a workspace folder or .leyline file, or one object file on its
    /// own.
    ///
    /// Exit code 0: no errors (warnings are allowed). 1: errors were found.
    /// 2: the check could not run.
    Check {
        /// A workspace folder, a .leyline file, or one .yml or .md object
        /// file.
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
        /// A workspace folder or .leyline file.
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
    /// Show what each access entry of a resource uses, with inherited
    /// values and where each one comes from.
    ///
    /// Exit code 0: every value is known. 1: some values are unknown or name
    /// objects that do not resolve. 2: the resource could not be shown.
    Show {
        /// A workspace folder or .leyline file.
        path: PathBuf,
        /// The resource's id, or a name that only one resource has.
        resource: String,
        /// Print JSON instead of text.
        #[arg(long)]
        json: bool,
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
        Command::Show {
            path,
            resource,
            json,
        } => (json, show(&path, &resource, json)),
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
    let (target, report, identity) = if metadata.is_dir() || is_leyline_file(path) {
        let workspace = open_workspace(path, &limits)?;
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
            return Err(format!(
                "{name} is not a folder, a .leyline file, a .yml file or a .md file"
            ));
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

/// Whether the path names a `.leyline` file, by its extension.
fn is_leyline_file(path: &Path) -> bool {
    path.extension()
        .is_some_and(|e| e.eq_ignore_ascii_case("leyline"))
}

/// Opens a workspace folder, or a `.leyline` file in memory. A refused
/// `.leyline` file still opens, with the reason in its report.
fn open_workspace(path: &Path, limits: &Limits) -> Result<Workspace, String> {
    let opened = if is_leyline_file(path) && !path.is_dir() {
        Workspace::open_archive(path, limits)
    } else {
        Workspace::open(path, limits)
    };
    opened.map_err(|e| format!("cannot open {}: {e}", path.display()))
}

/// Opens a workspace to search or show. A refused `.leyline` file has
/// nothing to search, so the command cannot run.
fn open_readable(path: &Path) -> Result<Workspace, String> {
    let workspace = open_workspace(path, &Limits::default())?;
    let report = workspace.check();
    if report.refused() {
        let reason = report
            .problems
            .iter()
            .find(|p| p.code.refuses_archive())
            .map_or_else(String::new, |p| format!("{} ({})", p.message, p.code));
        return Err(format!(
            "{} was refused, and nothing in it was read: {reason}",
            path.display()
        ));
    }
    Ok(workspace)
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
    let workspace = open_readable(path)?;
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

fn show(path: &Path, query: &str, json: bool) -> Result<u8, String> {
    let workspace = open_readable(path)?;
    let resolved = workspace
        .find_resource(query)
        .and_then(|id| workspace.resolve_resource(&id))
        .map_err(|e| e.to_string())?;
    let report = workspace.check();
    if json {
        emit(&show_json(&resolved, &report));
    } else {
        print_show(&resolved, &report);
    }
    Ok(if resolved.complete() {
        EXIT_OK
    } else {
        EXIT_FOUND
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
        "source": (target == "workspace").then_some(match report.source {
            SourceKind::Folder => "folder",
            SourceKind::Archive => "archive",
        }),
        "passed": report.passed(),
        "read_only": report.read_only(),
        "refused": report.refused(),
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

fn place_json(place: &Place) -> Value {
    json!({
        "level": place.level.as_str(),
        "id": place.id.as_str(),
        "file": place.file,
        "line": place.line,
        "field": readable_path(&place.pointer),
        "pointer": place.pointer,
    })
}

fn resolved_json<T>(resolved: &Resolved<T>, value: impl Fn(&T) -> Value) -> Value {
    match resolved {
        Resolved::Set { value: set, from } => json!({
            "state": "set",
            "value": value(set),
            "level": from.level.as_str(),
            "from": place_json(from),
        }),
        Resolved::NotSet => {
            json!({"state": "not-set", "value": null, "level": null, "from": null})
        }
        Resolved::Unknown { level } => {
            json!({"state": "unknown", "value": null, "level": level.as_str(), "from": null})
        }
    }
}

fn reference_json(reference: &Reference) -> Value {
    json!({
        "id": reference.id.as_str(),
        "name": reference.name,
        "file": reference.file,
        "problem": reference.problem.map(Unresolved::as_str),
    })
}

fn secret_json(secret: &SecretRef) -> Value {
    match secret {
        SecretRef::Keepass {
            database,
            entry,
            field,
        } => {
            json!({"provider": "keepass", "database": database, "entry": entry.as_str(), "field": field})
        }
        SecretRef::Vaultwarden { item, field } => {
            json!({"provider": "vaultwarden", "item": item.as_str(), "field": field})
        }
        SecretRef::Local { slot } => json!({"provider": "local", "slot": slot}),
    }
}

fn key_json(key: &KeyRef) -> Value {
    match key {
        KeyRef::SshAgent { fingerprint } => {
            json!({"provider": "ssh-agent", "fingerprint": fingerprint})
        }
        KeyRef::Local { slot } => json!({"provider": "local", "slot": slot}),
    }
}

fn login_json(login: &Login) -> Value {
    match login {
        Login::Personal { slot, method } => json!({
            "account": "personal",
            "slot": slot,
            "method": method.map(LoginMethod::as_str),
        }),
        Login::Shared { user, secret, key } => json!({
            "account": "shared",
            "user": user,
            "secret": secret.as_ref().map(secret_json),
            "key": key.as_ref().map(key_json),
        }),
    }
}

fn access_json(access: &ResolvedAccess) -> Value {
    json!({
        "id": access.id,
        "label": access.label,
        "protocol": access.protocol.as_str(),
        "emergency": access.emergency,
        "host": resolved_json(&access.host, |h| json!(h)),
        "port": resolved_json(&access.port, |p| json!(p)),
        "route": resolved_json(&access.route, reference_json),
        "login": resolved_json(&access.login, login_json),
        "url": access.url,
        "connector": access.connector,
        "identity": access.identity.as_ref().map(|i| json!({"ssh": i.ssh, "tls_spki": i.tls_spki})),
    })
}

fn show_json(resource: &ResolvedResource, report: &Report) -> Value {
    let space = &resource.space;
    json!({
        "format": "leyline.show/1",
        "resource": {
            "id": resource.id.as_str(),
            "name": resource.name,
            "file": resource.file,
            "space": {
                "folder": space.folder,
                "id": space.id.as_ref().map(Id::as_str),
                "name": space.name,
                "file": space.file,
                "problem": space.problem.map(Unresolved::as_str),
            },
            "location": resource.location.as_ref().map(reference_json),
        },
        "complete": resource.complete(),
        "access": resource.access.iter().map(access_json).collect::<Vec<_>>(),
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
    if report.refused() {
        let _ = writeln!(
            out,
            "The .leyline file was refused as a whole, and nothing in it was read."
        );
    } else if report.read_only() {
        let _ = writeln!(out, "{}", read_only_reason(report));
    }
}

fn read_only_reason(report: &Report) -> &'static str {
    let newer = report
        .problems
        .iter()
        .any(|p| matches!(p.code, Code::UnsupportedSchemaVersion | Code::UnknownField));
    let unknown = report.source == SourceKind::Archive
        && report.problems.iter().any(|p| {
            matches!(
                p.code,
                Code::UnknownFile | Code::TooDeep | Code::TooManyFiles | Code::WorkspaceTooLarge
            )
        });
    match (newer, unknown) {
        (true, true) => {
            "Some files use a newer schema or unknown fields, and the .leyline file holds files \
             that were not read. They are kept as they are, and an editor would open this \
             workspace read-only."
        }
        (false, true) => {
            "The .leyline file holds files that were not read, which saving would lose, so an \
             editor would open this workspace read-only."
        }
        _ => {
            "Some files use a newer schema or unknown fields. They are kept as they are, and an \
             editor would open this workspace read-only."
        }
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

fn reference_text(reference: &Reference) -> String {
    let what = match &reference.name {
        Some(name) => format!("`{name}` ({}", reference.id),
        None => format!("({}", reference.id),
    };
    match (reference.problem, &reference.file) {
        (None, Some(file)) => format!("{what}, {file})"),
        (None, None) => format!("{what})"),
        (Some(problem), _) => format!("{what}), which does not resolve: {}", problem.describe()),
    }
}

fn secret_text(secret: &SecretRef) -> String {
    let field = |field: &Option<String>| {
        field
            .as_ref()
            .map_or_else(String::new, |f| format!(", field `{f}`"))
    };
    match secret {
        SecretRef::Keepass {
            database,
            entry,
            field: f,
        } => format!("KeePass database `{database}`, entry {entry}{}", field(f)),
        SecretRef::Vaultwarden { item, field: f } => {
            format!("Vaultwarden item {item}{}", field(f))
        }
        SecretRef::Local { slot } => format!("local slot `{slot}`"),
    }
}

fn login_text(login: &Login) -> String {
    match login {
        Login::Personal { slot, method } => {
            let method = method.map_or_else(String::new, |m| format!(", method {}", m.as_str()));
            format!("personal account, slot `{slot}`{method}")
        }
        Login::Shared { user, secret, key } => {
            let mut parts = vec!["shared account".to_owned()];
            if let Some(user) = user {
                parts.push(format!("user `{user}`"));
            }
            if let Some(secret) = secret {
                parts.push(format!("secret in {}", secret_text(secret)));
            }
            match key {
                Some(KeyRef::SshAgent { fingerprint }) => {
                    parts.push(format!("key {fingerprint} in ssh-agent"));
                }
                Some(KeyRef::Local { slot }) => parts.push(format!("key in local slot `{slot}`")),
                None => {}
            }
            parts.join(", ")
        }
    }
}

/// Where a value comes from, for people.
fn source_text(place: &Place, resource: &ResolvedResource) -> String {
    let named = |name: Option<&str>| name.map_or_else(String::new, |n| format!(" `{n}`"));
    let level = match place.level {
        Level::Access => "this access entry".to_owned(),
        Level::Resource => "the resource's address".to_owned(),
        Level::Location => format!(
            "the defaults of location{}",
            named(resource.location.as_ref().and_then(|l| l.name.as_deref()))
        ),
        Level::Space => format!(
            "the defaults of space{}",
            named(resource.space.name.as_deref())
        ),
    };
    let line = place.line.map_or_else(String::new, |l| format!(":{l}"));
    format!("from {level}, {}{line}", place.file)
}

/// Why a value is unknown, from the problem of the level that it names.
fn unknown_text(level: Level, resource: &ResolvedResource) -> String {
    let problem = match level {
        Level::Location => resource.location.as_ref().and_then(|l| l.problem),
        Level::Space => resource.space.problem,
        Level::Access | Level::Resource => None,
    };
    let why = problem.map_or_else(String::new, |p| format!(": {}", p.describe()));
    match level {
        Level::Space => format!(
            "unknown, because {} cannot be read{why}",
            resource.space.file
        ),
        _ => format!("unknown, because the {level} does not resolve{why}"),
    }
}

fn print_value<T>(
    out: &mut impl Write,
    resource: &ResolvedResource,
    label: &str,
    resolved: &Resolved<T>,
    text: impl Fn(&T) -> String,
) {
    let _ = match resolved {
        Resolved::Set { value, from } => writeln!(
            out,
            "  {label:<9} {}\n            {}",
            clean(&text(value)),
            clean(&source_text(from, resource))
        ),
        Resolved::NotSet => writeln!(out, "  {label:<9} not set"),
        Resolved::Unknown { level } => writeln!(
            out,
            "  {label:<9} {}",
            clean(&unknown_text(*level, resource))
        ),
    };
}

fn print_show(resource: &ResolvedResource, report: &Report) {
    let mut out = io::stdout().lock();
    let space = &resource.space;
    let _ = writeln!(out, "{} ({})", clean(&resource.name), resource.id);
    let _ = writeln!(out, "  file      {}", clean(&resource.file));
    let space_text = match (space.problem, &space.name) {
        (None, Some(name)) => format!("`{name}` ({})", space.file),
        (None, None) => space.file.clone(),
        (Some(problem), _) => format!(
            "folder `{}`, whose defaults cannot be read ({}: {})",
            space.folder,
            space.file,
            problem.describe()
        ),
    };
    let _ = writeln!(out, "  space     {}", clean(&space_text));
    if let Some(location) = &resource.location {
        let _ = writeln!(out, "  location  {}", clean(&reference_text(location)));
    }
    if resource.access.is_empty() {
        let _ = writeln!(out, "\nNo access entries.");
    }
    for access in &resource.access {
        let mut title = format!("Access entry `{}`, {}", access.id, access.protocol);
        if access.emergency {
            title.push_str(", emergency access");
        }
        if let Some(label) = &access.label {
            title.push_str(": ");
            title.push_str(label);
        }
        let _ = writeln!(out, "\n{}", clean(&title));
        if let Some(url) = &access.url {
            let _ = writeln!(out, "  {:<9} {}", "url", clean(url));
        }
        if let Some(connector) = &access.connector {
            let _ = writeln!(out, "  {:<9} {}", "connector", clean(connector));
        }
        // A web entry has a URL instead of a host and a port.
        if access.protocol != Protocol::Web {
            print_value(&mut out, resource, "host", &access.host, String::clone);
            print_value(&mut out, resource, "port", &access.port, u16::to_string);
        }
        print_value(&mut out, resource, "route", &access.route, reference_text);
        print_value(&mut out, resource, "login", &access.login, login_text);
    }
    if !resource.complete() {
        let _ = writeln!(
            out,
            "\nSome values are unknown, or name objects that do not resolve. Run `leyline check`."
        );
    }
    if report.errors() > 0 {
        eprintln!(
            "Note: the workspace has {}. Run `leyline check`.",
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
