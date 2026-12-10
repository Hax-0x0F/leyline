//! Checks of the workspace as a whole: unique ids, references, spaces,
//! jump routes, cycles and Kerberos host names.
//!
//! A reference must stay inside its space, except: `links` and jump routes
//! that name another `space`, which must be a different space of the same
//! workspace, and `extends`, which names a shared procedure. A shared
//! procedure belongs to no space, so it can name resources in any space.

use std::collections::{BTreeMap, BTreeSet, HashMap};
use std::net::IpAddr;

use crate::diagnostic::{Code, Diagnostic, readable_path};
use crate::message::{Arg, Join, Phrase, Text, phrase, text};
use crate::model::{Id, Kind, Login, LoginMethod, Object, Protocol, Resource, RouteType};
use crate::resolve::{Index, Level, Resolved, Resolver};
use crate::workspace::{Document, ObjectFile};

struct Entry<'a> {
    document: &'a Document,
    file: &'a ObjectFile,
}

impl<'a> Entry<'a> {
    fn kind(&self) -> Option<Kind> {
        self.file.kind
    }

    fn space(&self) -> Option<&'a str> {
        self.document.space.as_deref()
    }

    fn label(&self) -> Phrase {
        match self.file.name() {
            Some(name) => phrase::named_object(name, &self.document.path),
            None => phrase::object_at(&self.document.path),
        }
    }
}

/// Which objects a reference may name.
#[derive(Clone, Copy)]
enum Scope<'a> {
    /// Only objects in the same space as the referring file.
    Same,
    /// Only objects in this space folder.
    Space(&'a str),
    /// Any object of the workspace.
    Anywhere,
}

struct Checker<'a> {
    by_id: BTreeMap<&'a str, Vec<Entry<'a>>>,
    /// Inherited values. A location that does not exist counts as no
    /// location here, because `missing-reference` already reports it.
    resolver: Resolver<'a>,
    resources: HashMap<&'a str, (&'a Document, &'a Resource)>,
    out: Vec<Diagnostic>,
}

/// Runs the whole-workspace checks.
pub(crate) fn workspace(documents: &[Document], index: &Index) -> Vec<Diagnostic> {
    let mut checker = Checker {
        by_id: BTreeMap::new(),
        resolver: Resolver::for_check(documents, index),
        resources: HashMap::new(),
        out: Vec::new(),
    };
    for document in documents {
        let Some(file) = document.object_file() else {
            continue;
        };
        if let Some(id) = file.id() {
            checker
                .by_id
                .entry(id)
                .or_default()
                .push(Entry { document, file });
        }
        if let Some(Object::Resource(resource)) = &file.object {
            checker
                .resources
                .insert(resource.id.as_str(), (document, resource));
        }
    }
    checker.duplicate_ids();
    for document in documents {
        let Some(file) = document.object_file() else {
            continue;
        };
        if let Some(object) = &file.object {
            checker.references(document, file, object);
        }
    }
    checker.kerberos(documents);
    checker.parent_cycles();
    checker.extends_cycles();
    checker.route_cycles(documents);
    checker.out
}

fn diagnostic(
    document: &Document,
    file: &ObjectFile,
    code: Code,
    pointer: &str,
    message: Text,
    hint: Text,
) -> Diagnostic {
    Diagnostic::new(code, message, hint)
        .in_file(&document.path)
        .at(file.position(pointer))
        .field(pointer)
}

impl<'a> Checker<'a> {
    fn duplicate_ids(&mut self) {
        for (id, entries) in &self.by_id {
            if entries.len() < 2 {
                continue;
            }
            for entry in entries {
                let mut problem = diagnostic(
                    entry.document,
                    entry.file,
                    Code::DuplicateId,
                    "/id",
                    if entries.len() == 2 {
                        text::same_id_once(*id)
                    } else {
                        text::same_id(entries.len() - 1, *id)
                    },
                    text::same_id_fix(),
                );
                for other in entries
                    .iter()
                    .filter(|o| o.document.path != entry.document.path)
                {
                    problem = problem.related(
                        &other.document.path,
                        other.file.position("/id").map(|p| p.line),
                    );
                }
                self.out.push(problem);
            }
        }
    }

    /// Finds the object that a reference names, or reports why it cannot.
    fn resolve(
        &mut self,
        from: &'a Document,
        file: &'a ObjectFile,
        pointer: &str,
        id: &Id,
        want: Kind,
        scope: Scope<'_>,
    ) -> Option<&'a ObjectFile> {
        let field = readable_path(pointer);
        let Some(entries) = self.by_id.get(id.as_str()) else {
            self.out.push(diagnostic(
                from,
                file,
                Code::MissingReference,
                pointer,
                text::missing_reference(&field, id.as_str()),
                text::missing_reference_fix(want.phrase()),
            ));
            return None;
        };
        let of_kind: Vec<&Entry<'a>> = entries.iter().filter(|e| e.kind() == Some(want)).collect();
        if of_kind.is_empty() {
            let other = &entries[0];
            let what = other
                .kind()
                .map_or_else(phrase::an_object, Kind::with_article);
            self.out.push(diagnostic(
                from,
                file,
                Code::WrongReferenceKind,
                pointer,
                text::wrong_reference_kind(&field, other.label(), what, want.with_article()),
                text::wrong_reference_kind_fix(want.with_article()),
            ));
            return None;
        }
        let in_scope = of_kind.iter().find(|e| match scope {
            Scope::Same => e.space() == from.space.as_deref(),
            Scope::Space(dir) => e.space() == Some(dir),
            Scope::Anywhere => true,
        });
        if let Some(entry) = in_scope {
            return Some(entry.file);
        }
        let target = of_kind[0];
        let (message, hint) = match scope {
            Scope::Space(_) => (
                text::not_in_named_space(&field, target.label()),
                text::not_in_named_space_fix(),
            ),
            _ => (
                text::outside_space(
                    &field,
                    target.label(),
                    target
                        .space()
                        .map_or_else(phrase::no_space, phrase::space_folder),
                ),
                text::outside_space_fix(),
            ),
        };
        self.out.push(diagnostic(
            from,
            file,
            Code::ReferenceOutsideSpace,
            pointer,
            message,
            hint,
        ));
        None
    }

    /// Resolves a `space` field that must name another space. Returns its folder.
    fn other_space(
        &mut self,
        from: &'a Document,
        file: &'a ObjectFile,
        pointer: &str,
        id: &Id,
    ) -> Option<&'a str> {
        let target = self.resolve(from, file, pointer, id, Kind::Space, Scope::Anywhere)?;
        let dir = self
            .by_id
            .get(id.as_str())?
            .iter()
            .find(|e| std::ptr::eq(e.file, target))?
            .space()?;
        if Some(dir) == from.space.as_deref() {
            self.out.push(diagnostic(
                from,
                file,
                Code::SameSpaceReference,
                pointer,
                text::same_space_reference(readable_path(pointer)),
                text::same_space_reference_fix(),
            ));
            return None;
        }
        Some(dir)
    }

    #[allow(clippy::too_many_lines)]
    fn references(&mut self, document: &'a Document, file: &'a ObjectFile, object: &'a Object) {
        let route = |checker: &mut Self, pointer: &str, id: &Id| {
            checker.resolve(document, file, pointer, id, Kind::Route, Scope::Same)
        };
        match object {
            Object::Space(crate::model::Space { defaults, .. })
            | Object::Location(crate::model::Location { defaults, .. }) => {
                let Some(defaults) = defaults else { return };
                for (name, protocol) in [
                    ("ssh", &defaults.ssh),
                    ("rdp", &defaults.rdp),
                    ("winbox", &defaults.winbox),
                ] {
                    if let Some(id) = protocol.as_ref().and_then(|p| p.route.as_ref()) {
                        route(self, &format!("/defaults/{name}/route"), id);
                    }
                }
                for (name, protocol) in [
                    ("web", &defaults.web),
                    ("sftp", &defaults.sftp),
                    ("telnet", &defaults.telnet),
                    ("vnc", &defaults.vnc),
                ] {
                    if let Some(id) = protocol.as_ref().and_then(|p| p.route.as_ref()) {
                        route(self, &format!("/defaults/{name}/route"), id);
                    }
                }
            }
            Object::Network(network) => {
                if let Some(id) = &network.location {
                    self.resolve(document, file, "/location", id, Kind::Location, Scope::Same);
                }
                if let Some(id) = &network.route {
                    route(self, "/route", id);
                }
            }
            Object::Route(r) => {
                for (index, id) in r.options.iter().enumerate() {
                    let pointer = format!("/options/{index}");
                    if let Some(target) = route(self, &pointer, id)
                        && let Some(Object::Route(option)) = &target.object
                        && option.route_type == RouteType::Any
                    {
                        self.out.push(diagnostic(
                            document,
                            file,
                            Code::NestedAnyRoute,
                            &pointer,
                            text::nested_any_route(readable_path(&pointer), &option.name),
                            text::nested_any_route_fix(),
                        ));
                    }
                }
                if let Some(jump) = &r.jump {
                    let scope_dir = match &jump.space {
                        Some(space) => match self.other_space(document, file, "/jump/space", space)
                        {
                            Some(dir) => Some(dir),
                            None => return,
                        },
                        None => None,
                    };
                    let scope = scope_dir.map_or(Scope::Same, Scope::Space);
                    let Some(target) = self.resolve(
                        document,
                        file,
                        "/jump/resource",
                        &jump.resource,
                        Kind::Resource,
                        scope,
                    ) else {
                        return;
                    };
                    if let Some(Object::Resource(host)) = &target.object {
                        match host.access.iter().find(|a| a.id == jump.access) {
                            None => {
                                let ssh: Vec<&str> = host
                                    .access
                                    .iter()
                                    .filter(|a| a.protocol == Protocol::Ssh)
                                    .map(|a| a.id.as_str())
                                    .collect();
                                self.out.push(diagnostic(
                                    document,
                                    file,
                                    Code::UnknownAccess,
                                    "/jump/access",
                                    text::unknown_access(&host.name, &jump.access),
                                    if ssh.is_empty() {
                                        text::add_ssh_entry_fix()
                                    } else {
                                        text::use_ssh_entry_fix(Arg::values(ssh, Join::List))
                                    },
                                ));
                            }
                            Some(access) if access.protocol != Protocol::Ssh => {
                                self.out.push(diagnostic(
                                    document,
                                    file,
                                    Code::JumpAccessNotSsh,
                                    "/jump/access",
                                    text::jump_access_not_ssh(&access.id, &host.name),
                                    text::jump_access_not_ssh_fix(),
                                ));
                            }
                            Some(_) => {}
                        }
                    }
                }
            }
            Object::Resource(resource) => {
                if let Some(id) = &resource.location {
                    self.resolve(document, file, "/location", id, Kind::Location, Scope::Same);
                }
                if let Some(id) = &resource.parent {
                    self.resolve(document, file, "/parent", id, Kind::Resource, Scope::Same);
                }
                for (index, access) in resource.access.iter().enumerate() {
                    if let Some(id) = &access.route {
                        route(self, &format!("/access/{index}/route"), id);
                    }
                }
                for (index, link) in resource.links.iter().enumerate() {
                    if let Some(dir) = self.other_space(
                        document,
                        file,
                        &format!("/links/{index}/space"),
                        &link.space,
                    ) {
                        self.resolve(
                            document,
                            file,
                            &format!("/links/{index}/resource"),
                            &link.resource,
                            Kind::Resource,
                            Scope::Space(dir),
                        );
                    }
                }
                for (index, evidence) in resource.evidence.iter().enumerate() {
                    if let Some(id) = &evidence.resource {
                        let pointer = format!("/evidence/{index}/resource");
                        self.resolve(document, file, &pointer, id, Kind::Resource, Scope::Same);
                    }
                }
            }
            Object::Procedure(procedure) => {
                if let Some(id) = &procedure.extends
                    && let Some(target) = self.resolve(
                        document,
                        file,
                        "/extends",
                        id,
                        Kind::Procedure,
                        Scope::Anywhere,
                    )
                {
                    let shared = self
                        .by_id
                        .get(id.as_str())
                        .and_then(|e| e.iter().find(|e| std::ptr::eq(e.file, target)))
                        .is_some_and(|e| e.space().is_none());
                    if !shared {
                        self.out.push(diagnostic(
                            document,
                            file,
                            Code::ExtendsNotShared,
                            "/extends",
                            text::extends_not_shared(),
                            text::extends_not_shared_fix(),
                        ));
                    }
                }
                let scope = if document.space.is_some() {
                    Scope::Same
                } else {
                    Scope::Anywhere
                };
                let resources = procedure
                    .applies_to
                    .as_ref()
                    .map_or(&[][..], |a| a.resources.as_slice());
                for (index, id) in resources.iter().enumerate() {
                    let pointer = format!("/applies_to/resources/{index}");
                    self.resolve(document, file, &pointer, id, Kind::Resource, scope);
                }
            }
            Object::Event(event) => {
                self.resolve(
                    document,
                    file,
                    "/resource",
                    &event.resource,
                    Kind::Resource,
                    Scope::Same,
                );
                if let Some(id) = &event.undoes {
                    self.resolve(document, file, "/undoes", id, Kind::Event, Scope::Same);
                }
            }
            Object::Workspace(_) => {}
        }
    }

    /// The route that an access entry uses, set or inherited.
    fn route_of(&self, document: &'a Document, resource: &'a Resource, access: &str) -> Option<Id> {
        let folder = document.space.as_deref()?;
        self.resolver
            .resolve(folder, document, resource)
            .access
            .into_iter()
            .find(|a| a.id == access)?
            .route
            .value()
            .map(|r| r.id.clone())
    }

    fn kerberos(&mut self, documents: &'a [Document]) {
        let mut found = Vec::new();
        for document in documents {
            let (Some(file), Some(Object::Resource(resource)), Some(folder)) = (
                document.object_file(),
                document.object(),
                document.space.as_deref(),
            ) else {
                continue;
            };
            let resolved = self.resolver.resolve(folder, document, resource);
            for (index, access) in resolved.access.iter().enumerate() {
                if access.protocol != Protocol::Ssh {
                    continue;
                }
                let Resolved::Set {
                    value:
                        Login::Personal {
                            method: Some(LoginMethod::Kerberos),
                            ..
                        },
                    from,
                } = &access.login
                else {
                    continue;
                };
                let id = access.id.as_str();
                let problem = match (access.host.value(), from.level) {
                    (None, Level::Location) => text::kerberos_no_host_from_location(id),
                    (None, Level::Space) => text::kerberos_no_host_from_space(id),
                    (None, Level::Access | Level::Resource) => text::kerberos_no_host(id),
                    (Some(host), level) if is_ip(host) => match level {
                        Level::Location => text::kerberos_ip_from_location(id, host.as_str()),
                        Level::Space => text::kerberos_ip_from_space(id, host.as_str()),
                        Level::Access | Level::Resource => text::kerberos_ip(id, host.as_str()),
                    },
                    (Some(_), _) => continue,
                };
                let pointer = match access.host.source() {
                    Some(place) if place.level == Level::Access => format!("/access/{index}/host"),
                    _ => format!("/access/{index}"),
                };
                found.push(diagnostic(
                    document,
                    file,
                    Code::KerberosNeedsHostName,
                    &pointer,
                    problem,
                    text::kerberos_fix(),
                ));
            }
        }
        self.out.extend(found);
    }

    fn report_cycles(
        &mut self,
        graph: &BTreeMap<&'a str, Vec<&'a str>>,
        code: Code,
        message: fn(Arg) -> Text,
        hint: fn() -> Text,
    ) {
        for cycle in find_cycles(graph) {
            let Some(first) = cycle.first() else { continue };
            let Some(entry) = self.by_id.get(first).and_then(|e| e.first()) else {
                continue;
            };
            let names: Vec<String> = cycle
                .iter()
                .chain(std::iter::once(first))
                .map(|id| {
                    self.by_id
                        .get(id)
                        .and_then(|e| e.first())
                        .and_then(|e| e.file.name())
                        .map_or_else(|| (*id).to_owned(), str::to_owned)
                })
                .collect();
            let mut problem = diagnostic(
                entry.document,
                entry.file,
                code,
                "/id",
                message(Arg::values(names, Join::Path)),
                hint(),
            );
            for id in cycle.iter().skip(1) {
                if let Some(other) = self.by_id.get(id).and_then(|e| e.first()) {
                    problem = problem.related(
                        &other.document.path,
                        other.file.position("/id").map(|p| p.line),
                    );
                }
            }
            self.out.push(problem);
        }
    }

    fn parent_cycles(&mut self) {
        let graph: BTreeMap<&str, Vec<&str>> = self
            .resources
            .iter()
            .map(|(id, (_, r))| (*id, r.parent.iter().map(Id::as_str).collect()))
            .collect();
        self.report_cycles(
            &graph,
            Code::ParentCycle,
            text::parent_cycle,
            text::parent_cycle_fix,
        );
    }

    fn extends_cycles(&mut self) {
        let mut graph: BTreeMap<&'a str, Vec<&'a str>> = BTreeMap::new();
        for entries in self.by_id.values() {
            for entry in entries {
                if let Some(Object::Procedure(p)) = &entry.file.object {
                    graph.insert(p.id.as_str(), p.extends.iter().map(Id::as_str).collect());
                }
            }
        }
        self.report_cycles(
            &graph,
            Code::ExtendsCycle,
            text::extends_cycle,
            text::extends_cycle_fix,
        );
    }

    fn route_cycles(&mut self, documents: &'a [Document]) {
        let mut graph: BTreeMap<&'a str, Vec<&'a str>> = BTreeMap::new();
        let mut owned: Vec<(&'a str, Id)> = Vec::new();
        for document in documents {
            let Some(Object::Route(route)) = document.object() else {
                continue;
            };
            let mut next: Vec<&'a str> = route.options.iter().map(Id::as_str).collect();
            if let Some(jump) = &route.jump
                && let Some((host_document, host)) = self.resources.get(jump.resource.as_str())
                && let Some(via) = self.route_of(host_document, host, &jump.access)
            {
                owned.push((route.id.as_str(), via));
            }
            next.sort_unstable();
            graph.insert(route.id.as_str(), next);
        }
        for (from, via) in &owned {
            // The id comes from a typed route, so the graph holds a key for it.
            if let Some((key, _)) = self.by_id.get_key_value(via.as_str())
                && let Some(edges) = graph.get_mut(from)
            {
                edges.push(key);
            }
        }
        self.report_cycles(
            &graph,
            Code::RouteCycle,
            text::route_cycle,
            text::route_cycle_fix,
        );
    }
}

fn is_ip(host: &str) -> bool {
    let host = host.split('%').next().unwrap_or(host);
    host.parse::<IpAddr>().is_ok()
}

/// Every cycle in a directed graph, each once, without recursion.
fn find_cycles<'a>(graph: &BTreeMap<&'a str, Vec<&'a str>>) -> Vec<Vec<&'a str>> {
    const ON_PATH: u8 = 1;
    const DONE: u8 = 2;
    let mut state: HashMap<&str, u8> = HashMap::new();
    let mut seen: BTreeSet<Vec<&str>> = BTreeSet::new();
    let mut cycles = Vec::new();
    for &start in graph.keys() {
        if state.contains_key(start) {
            continue;
        }
        let mut path: Vec<(&str, usize)> = vec![(start, 0)];
        state.insert(start, ON_PATH);
        while let Some(&(node, index)) = path.last() {
            let next = graph.get(node).and_then(|edges| edges.get(index)).copied();
            if let Some(top) = path.last_mut() {
                top.1 += 1;
            }
            match next {
                None => {
                    state.insert(node, DONE);
                    path.pop();
                }
                Some(next) => match state.get(next) {
                    Some(&ON_PATH) => {
                        if let Some(at) = path.iter().position(|(n, _)| *n == next) {
                            let cycle: Vec<&str> = path[at..].iter().map(|(n, _)| *n).collect();
                            let mut key = cycle.clone();
                            key.sort_unstable();
                            if seen.insert(key) {
                                cycles.push(cycle);
                            }
                        }
                    }
                    Some(_) => {}
                    None => {
                        state.insert(next, ON_PATH);
                        path.push((next, 0));
                    }
                },
            }
        }
    }
    cycles
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn cycles() {
        let graph: BTreeMap<&str, Vec<&str>> = [
            ("a", vec!["b"]),
            ("b", vec!["c"]),
            ("c", vec!["a"]),
            ("d", vec!["d"]),
            ("e", vec!["a"]),
        ]
        .into();
        let found = find_cycles(&graph);
        assert_eq!(found, vec![vec!["a", "b", "c"], vec!["d"]]);
        let chain: BTreeMap<&str, Vec<&str>> = (0..10_000)
            .map(|i| (Box::leak(i.to_string().into_boxed_str()) as &str, vec![]))
            .collect();
        assert_eq!(find_cycles(&chain), Vec::<Vec<&str>>::new());
    }

    #[test]
    fn ip_addresses() {
        assert!(is_ip("192.0.2.1"));
        assert!(is_ip("2001:db8::1"));
        assert!(is_ip("fe80::1%en0"));
        assert!(!is_ip("server01.example.com"));
    }
}
