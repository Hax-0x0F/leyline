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
use crate::model::{Access, Id, Kind, Login, LoginMethod, Object, Protocol, Resource, RouteType};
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

    fn label(&self) -> String {
        match self.file.name() {
            Some(name) => format!("`{name}` ({})", self.document.path),
            None => self.document.path.clone(),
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
    space_defaults: HashMap<&'a str, &'a crate::model::Space>,
    locations: HashMap<&'a str, &'a crate::model::Location>,
    resources: HashMap<&'a str, (&'a Document, &'a Resource)>,
    out: Vec<Diagnostic>,
}

/// Runs the whole-workspace checks.
pub(crate) fn workspace(documents: &[Document]) -> Vec<Diagnostic> {
    let mut checker = Checker {
        by_id: BTreeMap::new(),
        space_defaults: HashMap::new(),
        locations: HashMap::new(),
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
        match &file.object {
            Some(Object::Space(space)) => {
                if let Some(dir) = document.space.as_deref() {
                    checker.space_defaults.insert(dir, space);
                }
            }
            Some(Object::Location(location)) => {
                checker.locations.insert(location.id.as_str(), location);
            }
            Some(Object::Resource(resource)) => {
                checker
                    .resources
                    .insert(resource.id.as_str(), (document, resource));
            }
            _ => {}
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
    checker.kerberos();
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
    message: String,
    hint: &str,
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
                        format!("Another file has the same id, {id}.")
                    } else {
                        format!("{} other files have the same id, {id}.", entries.len() - 1)
                    },
                    "Each object needs its own id. If one file is a copy, for example a sync conflict \
                     copy, merge the two and delete the copy; otherwise give one of them a new UUID.",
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
                format!("`{field}` names {id}, but no object in this workspace has that id."),
                &format!(
                    "Check the id, or add the missing {want}. References use ids, never names."
                ),
            ));
            return None;
        };
        let of_kind: Vec<&Entry<'a>> = entries.iter().filter(|e| e.kind() == Some(want)).collect();
        if of_kind.is_empty() {
            let other = &entries[0];
            let what = other.kind().map_or("an object", Kind::as_str);
            self.out.push(diagnostic(
                from,
                file,
                Code::WrongReferenceKind,
                pointer,
                format!(
                    "`{field}` names {}, which is a {what}, not a {want}.",
                    other.label()
                ),
                &format!("Use the id of a {want}."),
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
                format!("`{field}` names {}, which is not in the space that the entry names.", target.label()),
                "Give the id of the space that holds it, or correct the id.".to_owned(),
            ),
            _ => (
                format!(
                    "`{field}` names {}, which is in {}. It must be in the same space.",
                    target.label(),
                    target.space().map_or_else(|| "no space".to_owned(), |s| format!("space folder `{s}`"))
                ),
                "Spaces stay separate. To show a relation to a resource in another space, use `links`; \
                 to reach it through a jump host there, use a jump route that names its `space`."
                    .to_owned(),
            ),
        };
        self.out.push(diagnostic(
            from,
            file,
            Code::ReferenceOutsideSpace,
            pointer,
            message,
            &hint,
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
                format!("`{}` names this object's own space.", readable_path(pointer)),
                "Within a space, a jump route names only the resource, and a resource uses `parent` \
                 instead of a link. Remove `space`, or name a different space.",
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
                if let Some(id) = defaults.web.as_ref().and_then(|w| w.route.as_ref()) {
                    route(self, "/defaults/web/route", id);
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
                            format!("`{}` names another `any` route, `{}`.", readable_path(&pointer), option.name),
                            "List the routes of that `any` route here directly. An `any` route cannot \
                             contain another one.",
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
                                let ssh: Vec<String> = host
                                    .access
                                    .iter()
                                    .filter(|a| a.protocol == Protocol::Ssh)
                                    .map(|a| format!("`{}`", a.id))
                                    .collect();
                                self.out.push(diagnostic(
                                    document,
                                    file,
                                    Code::UnknownAccess,
                                    "/jump/access",
                                    format!("`{}` has no access entry `{}`.", host.name, jump.access),
                                    &if ssh.is_empty() {
                                        "Add an `ssh` access entry to the jump host, and name it here.".to_owned()
                                    } else {
                                        format!("Use one of its SSH entries: {}.", ssh.join(", "))
                                    },
                                ));
                            }
                            Some(access) if access.protocol != Protocol::Ssh => self.out.push(diagnostic(
                                document,
                                file,
                                Code::JumpAccessNotSsh,
                                "/jump/access",
                                format!(
                                    "The access entry `{}` of `{}` is not SSH, so it cannot be a jump.",
                                    access.id, host.name
                                ),
                                "Name an `ssh` access entry of the jump host.",
                            )),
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
                            "`extends` names a procedure of a space. A procedure can extend only a shared \
                             procedure."
                                .to_owned(),
                            "Name a procedure from the top-level procedures/ folder, or move the procedure \
                             that is extended there.",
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

    /// The inherited `ssh` defaults of a resource: location, then space.
    fn inherited_ssh<'b>(
        &'b self,
        document: &Document,
        resource: &Resource,
    ) -> [Option<&'b crate::model::ProtocolDefaults>; 2] {
        let location = resource
            .location
            .as_ref()
            .and_then(|id| self.locations.get(id.as_str()))
            .and_then(|l| l.defaults.as_ref())
            .and_then(|d| d.ssh.as_ref());
        let space = document
            .space
            .as_deref()
            .and_then(|dir| self.space_defaults.get(dir))
            .and_then(|s| s.defaults.as_ref())
            .and_then(|d| d.ssh.as_ref());
        [location, space]
    }

    fn effective_ssh_route(
        &self,
        document: &Document,
        resource: &Resource,
        access: &Access,
    ) -> Option<Id> {
        if let Some(route) = &access.route {
            return Some(route.clone());
        }
        self.inherited_ssh(document, resource)
            .into_iter()
            .flatten()
            .find_map(|d| d.route.clone())
    }

    fn kerberos(&mut self) {
        let mut found = Vec::new();
        for (document, resource) in self.resources.values() {
            let Some(file) = document.object_file() else {
                continue;
            };
            for (index, access) in resource.access.iter().enumerate() {
                if access.protocol != Protocol::Ssh {
                    continue;
                }
                let inherited = self.inherited_ssh(document, resource);
                let (login, from) = match &access.login {
                    Some(login) => (Some(login), ""),
                    None => match inherited {
                        [Some(d), _] if d.login.is_some() => (
                            d.login.as_ref(),
                            " (the login comes from the location defaults)",
                        ),
                        [_, Some(d)] => (
                            d.login.as_ref(),
                            " (the login comes from the space defaults)",
                        ),
                        _ => (None, ""),
                    },
                };
                let Some(Login::Personal {
                    method: Some(LoginMethod::Kerberos),
                    ..
                }) = login
                else {
                    continue;
                };
                let host = access.host.as_deref().or(resource.address.as_deref());
                let problem = match host {
                    None => format!(
                        "Access entry `{}` logs in with Kerberos, but has no host name{from}.",
                        access.id
                    ),
                    Some(host) if is_ip(host) => format!(
                        "Access entry `{}` logs in with Kerberos, but connects to {host}, an IP address{from}. \
                         Kerberos needs a host name.",
                        access.id
                    ),
                    Some(_) => continue,
                };
                let pointer = if access.host.is_some() {
                    format!("/access/{index}/host")
                } else {
                    format!("/access/{index}")
                };
                found.push(diagnostic(
                    document,
                    file,
                    Code::KerberosNeedsHostName,
                    &pointer,
                    problem,
                    "Set `host` on the access entry, or `address` on the resource, to the host name that \
                     the Kerberos service uses.",
                ));
            }
        }
        self.out.extend(found);
    }

    fn report_cycles(
        &mut self,
        graph: &BTreeMap<&'a str, Vec<&'a str>>,
        code: Code,
        what: &str,
        hint: &str,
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
                        .map_or_else(|| (*id).to_owned(), |n| format!("`{n}`"))
                })
                .collect();
            let mut problem = diagnostic(
                entry.document,
                entry.file,
                code,
                "/id",
                format!("{what} form a loop: {}.", names.join(" → ")),
                hint,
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
            "Parents",
            "A resource cannot be its own parent, directly or through others. Remove one `parent`.",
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
            "Procedures that extend each other",
            "A procedure cannot extend itself, directly or through others. Remove one `extends`.",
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
                && let Some(access) = host.access.iter().find(|a| a.id == jump.access)
                && let Some(via) = self.effective_ssh_route(host_document, host, access)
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
            "Routes",
            "A jump route cannot need itself to reach its jump host, and an `any` route cannot lead \
             back to itself. Give the jump host's SSH entry a route that does not lead back here.",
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
