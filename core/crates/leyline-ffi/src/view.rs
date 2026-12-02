//! Builds the plain types that the shell shows from a workspace in memory.
//!
//! Values come from the core as written. This module only selects and groups
//! them: which files belong to a space, a location or a resource, and in what
//! order to list them.

use std::collections::{BTreeMap, HashMap, HashSet};

use leyline_core::model::{self, Kind, Object};
use leyline_core::{
    Content, Document, Expected, LookupError, ObjectFile, Report, Workspace, model::Id,
};

use crate::convert::{self, count};
use crate::types::{
    CheckReport, DocumentKind, DocumentRef, EventChange, EventSummary, EvidenceInfo, Fact,
    FoundKind, GeneratedSource, Inheritance, InheritanceUnavailable, LinkInfo, LocationInfo,
    LocationNode, ObjectRef, OpenTarget, ProblemCounts, ProcedureChecked, ProcedureInfo,
    ReadingDocument, ResourceDetails, ResourceFields, ResourceNode, SearchHit, SearchOutcome,
    SpaceNode, SpaceOverview, WorkspaceInfo, WorkspaceTree,
};

/// A workspace, its report, and indexes built once when it is opened.
pub(crate) struct View {
    path: String,
    workspace: Workspace,
    report: Report,
    /// Documents by path.
    by_path: HashMap<String, usize>,
    /// Object documents by the `id` written in them. More than one entry
    /// means that the id is not unique.
    by_id: HashMap<String, Vec<usize>>,
    /// Problems counted by file.
    counts: HashMap<String, ProblemCounts>,
}

/// The file name without its folder and extension.
fn stem(path: &str) -> &str {
    let name = path.rsplit('/').next().unwrap_or(path);
    name.rsplit_once('.').map_or(name, |(stem, _)| stem)
}

/// Sorts by name, ignoring case, then by file, so the order is stable.
fn by_name<T>(items: &mut [T], key: impl Fn(&T) -> (&str, &str)) {
    items.sort_by_cached_key(|item| {
        let (name, file) = key(item);
        (name.to_lowercase(), file.to_owned())
    });
}

/// The column where a line's text starts, with a tab going to the next
/// multiple of 4, as Markdown counts it (and the shell's reader).
fn indent(line: &str) -> usize {
    let mut column = 0;
    for c in line.chars() {
        match c {
            ' ' => column += 1,
            '\t' => column += 4 - column % 4,
            _ => break,
        }
    }
    column
}

/// An opening or closing code fence: its character and length, and the text
/// after it.
fn fence(line: &str) -> Option<(char, usize, &str)> {
    if indent(line) > 3 {
        return None;
    }
    let rest = line.trim_start_matches([' ', '\t']);
    let marker = rest.chars().next().filter(|c| *c == '`' || *c == '~')?;
    let length = rest.chars().take_while(|c| *c == marker).count();
    (length >= 3).then(|| (marker, length, rest[length..].trim()))
}

/// The first level-1 ATX heading of a note, outside fenced code blocks.
fn note_title(text: &str) -> Option<String> {
    let mut open: Option<(char, usize)> = None;
    for line in text.lines() {
        if let Some((marker, length)) = open {
            // A closing fence has the same character, at least as many, and
            // nothing after it.
            if let Some((m, l, info)) = fence(line)
                && m == marker
                && l >= length
                && info.is_empty()
            {
                open = None;
            }
            continue;
        }
        // A backtick fence's text cannot contain a backtick.
        if let Some((marker, length, info)) = fence(line)
            && !(marker == '`' && info.contains('`'))
        {
            open = Some((marker, length));
            continue;
        }
        if indent(line) > 3 {
            continue;
        }
        let trimmed = line.trim_start_matches([' ', '\t']);
        if let Some(rest) = trimmed.strip_prefix('#')
            && (rest.is_empty() || rest.starts_with([' ', '\t']))
        {
            let title = rest.trim().trim_end_matches('#').trim();
            if !title.is_empty() {
                return Some(title.to_owned());
            }
        }
    }
    None
}

/// The folder prefix of a space's files.
fn space_prefix(folder: &str) -> String {
    format!("spaces/{folder}/")
}

fn front_page_path(folder: &str) -> String {
    format!("spaces/{folder}/notes/README.md")
}

fn raw_str<'a>(file: &'a ObjectFile, field: &str) -> Option<&'a str> {
    file.raw.get(field).and_then(|value| value.as_str())
}

impl View {
    pub(crate) fn new(path: String, workspace: Workspace) -> Self {
        let report = workspace.check();
        let mut by_path = HashMap::new();
        let mut by_id: HashMap<String, Vec<usize>> = HashMap::new();
        for (index, document) in workspace.documents().iter().enumerate() {
            by_path.insert(document.path.clone(), index);
            if let Some(id) = document.object_file().and_then(ObjectFile::id) {
                by_id.entry(id.to_owned()).or_default().push(index);
            }
        }
        let mut counts: HashMap<String, ProblemCounts> = HashMap::new();
        for problem in &report.problems {
            if let Some(file) = &problem.file {
                counts
                    .entry(file.clone())
                    .or_default()
                    .add(problem.severity());
            }
        }
        View {
            path,
            workspace,
            report,
            by_path,
            by_id,
            counts,
        }
    }

    fn documents(&self) -> &[Document] {
        self.workspace.documents()
    }

    fn document_at(&self, path: &str) -> Option<&Document> {
        self.by_path.get(path).map(|&i| &self.documents()[i])
    }

    fn counts(&self, file: &str) -> ProblemCounts {
        self.counts.get(file).copied().unwrap_or_default()
    }

    /// The one document with this id, if exactly one has it.
    fn unique(&self, id: &str) -> Option<&Document> {
        match self.by_id.get(id).map(Vec::as_slice) {
            Some([index]) => Some(&self.documents()[*index]),
            _ => None,
        }
    }

    fn object_ref(&self, id: &str) -> ObjectRef {
        let found = self.unique(id);
        ObjectRef {
            id: id.to_owned(),
            name: found
                .and_then(Document::object_file)
                .and_then(ObjectFile::name)
                .map(str::to_owned),
            file: found.map(|d| d.path.clone()),
        }
    }

    /// The display name of an object file: its `name` or `title`, or its file
    /// name without extension.
    fn name_of(document: &Document) -> String {
        document
            .object_file()
            .and_then(ObjectFile::name)
            .map_or_else(|| stem(&document.path).to_owned(), str::to_owned)
    }

    fn problems_where(&self, keep: impl Fn(&str) -> bool) -> Vec<crate::types::Problem> {
        self.report
            .problems
            .iter()
            .filter(|p| p.file.as_deref().is_some_and(&keep))
            .map(convert::problem)
            .collect()
    }

    // --- Workspace -------------------------------------------------------

    pub(crate) fn info(&self) -> WorkspaceInfo {
        let identity = self.workspace.identity();
        WorkspaceInfo {
            path: self.path.clone(),
            id: identity.map(|(id, _)| id.to_string()),
            name: identity.map(|(_, name)| name.to_owned()),
        }
    }

    pub(crate) fn report(&self) -> CheckReport {
        convert::report(&self.report)
    }

    // --- Tree ------------------------------------------------------------

    /// Space folders in path order, each with its `space.yml`, if read.
    fn spaces(&self) -> BTreeMap<&str, Option<&Document>> {
        let mut spaces: BTreeMap<&str, Option<&Document>> = BTreeMap::new();
        for document in self.documents() {
            if let Some(folder) = &document.space {
                let entry = spaces.entry(folder.as_str()).or_default();
                if document.expected == Expected::Object(Kind::Space) {
                    *entry = Some(document);
                }
            }
        }
        spaces
    }

    fn of_kind<'a>(&'a self, folder: &'a str, kind: Kind) -> impl Iterator<Item = &'a Document> {
        self.documents().iter().filter(move |d| {
            d.space.as_deref() == Some(folder) && d.expected == Expected::Object(kind)
        })
    }

    fn resource_node(&self, document: &Document) -> ResourceNode {
        let file = document.object_file();
        let typed = match document.object() {
            Some(Object::Resource(r)) => Some(r),
            _ => None,
        };
        ResourceNode {
            file: document.path.clone(),
            id: file.and_then(ObjectFile::id).map(str::to_owned),
            name: Self::name_of(document),
            resource_type: typed.map(|r| convert::resource_type(r.resource_type)),
            category: file.and_then(|f| raw_str(f, "category")).map(str::to_owned),
            platform: file.and_then(|f| raw_str(f, "platform")).map(str::to_owned),
            address: file.and_then(|f| raw_str(f, "address")).map(str::to_owned),
            status: typed.map(|r| convert::resource_status(r.status)),
            problems: self.counts(&document.path),
        }
    }

    /// The location id that a resource names, as written.
    fn location_of(document: &Document) -> Option<&str> {
        document.object_file().and_then(|f| raw_str(f, "location"))
    }

    fn space_node(&self, folder: &str, space_file: Option<&Document>) -> SpaceNode {
        let mut locations: Vec<LocationNode> = self
            .of_kind(folder, Kind::Location)
            .map(|d| LocationNode {
                file: d.path.clone(),
                id: d.object_file().and_then(ObjectFile::id).map(str::to_owned),
                name: Self::name_of(d),
                problems: self.counts(&d.path),
                resources: Vec::new(),
            })
            .collect();
        // A resource is placed under a location only when its `location`
        // names exactly one file in the workspace, and that file is this
        // location: the rule the core uses to resolve the reference. An id
        // that another file also has, in any space and of any kind, places
        // nothing, because the core cannot tell which one is meant.
        let slots: HashMap<String, usize> = locations
            .iter()
            .enumerate()
            .filter_map(|(i, l)| {
                let id = l.id.as_deref()?;
                let only = self.unique(id)?;
                (only.path == l.file).then(|| (id.to_owned(), i))
            })
            .collect();
        let mut loose = Vec::new();
        for document in self.of_kind(folder, Kind::Resource) {
            let node = self.resource_node(document);
            match Self::location_of(document).and_then(|id| slots.get(id)) {
                Some(&i) => locations[i].resources.push(node),
                None => loose.push(node),
            }
        }
        for location in &mut locations {
            by_name(&mut location.resources, |r| (&r.name, &r.file));
        }
        by_name(&mut locations, |l| (&l.name, &l.file));
        by_name(&mut loose, |r| (&r.name, &r.file));

        let prefix = space_prefix(folder);
        let mut problems = ProblemCounts::default();
        for (file, counts) in &self.counts {
            if file.starts_with(&prefix) || file == &prefix[..prefix.len() - 1] {
                problems.merge(*counts);
            }
        }
        SpaceNode {
            folder: folder.to_owned(),
            id: space_file
                .and_then(Document::object_file)
                .and_then(ObjectFile::id)
                .map(str::to_owned),
            name: space_file
                .and_then(Document::object_file)
                .and_then(ObjectFile::name)
                .unwrap_or(folder)
                .to_owned(),
            problems,
            locations,
            resources: loose,
        }
    }

    pub(crate) fn tree(&self) -> WorkspaceTree {
        let spaces = self.spaces();
        let mut nodes: Vec<SpaceNode> = spaces
            .iter()
            .map(|(folder, file)| self.space_node(folder, *file))
            .collect();
        by_name(&mut nodes, |s| (&s.name, &s.folder));
        let mut shared: Vec<DocumentRef> = self
            .documents()
            .iter()
            .filter(|d| d.space.is_none() && d.expected == Expected::Object(Kind::Procedure))
            .map(Self::document_ref)
            .collect();
        by_name(&mut shared, |d| (&d.title, &d.path));
        let mut problems = ProblemCounts::default();
        for problem in &self.report.problems {
            let in_space = problem
                .file
                .as_deref()
                .is_some_and(|f| f.starts_with("spaces/"));
            if !in_space {
                problems.add(problem.severity());
            }
        }
        WorkspaceTree {
            workspace: self.info(),
            spaces: nodes,
            shared_procedures: shared,
            problems,
        }
    }

    // --- Notes and procedures -------------------------------------------

    fn document_kind(document: &Document) -> Option<DocumentKind> {
        match (&document.expected, &document.space) {
            (Expected::Object(Kind::Procedure), _) => Some(DocumentKind::Procedure),
            (Expected::Note, Some(folder)) if document.path == front_page_path(folder) => {
                Some(DocumentKind::FrontPage)
            }
            (Expected::Note, _) => Some(DocumentKind::Note),
            _ => None,
        }
    }

    fn document_ref(document: &Document) -> DocumentRef {
        let kind = Self::document_kind(document).unwrap_or(DocumentKind::Note);
        let title = match &document.content {
            Content::Note(text) => note_title(text),
            Content::Object(file) => file.name().map(str::to_owned),
            Content::Unreadable => None,
        };
        DocumentRef {
            path: document.path.clone(),
            space: document.space.clone(),
            kind,
            title: title.unwrap_or_else(|| stem(&document.path).to_owned()),
        }
    }

    fn procedure_info(&self, procedure: &model::Procedure) -> ProcedureInfo {
        let applies = procedure.applies_to.as_ref();
        ProcedureInfo {
            id: procedure.id.to_string(),
            effect: convert::effect(procedure.effect),
            owner: procedure.owner.clone(),
            extends: procedure
                .extends
                .as_ref()
                .map(|id| self.object_ref(id.as_str())),
            platforms: applies.map_or_default(|a| a.platforms.clone()),
            versions: applies.and_then(|a| a.versions.clone()),
            resources: applies.map_or_default(|a| {
                a.resources
                    .iter()
                    .map(|id| self.object_ref(id.as_str()))
                    .collect()
            }),
            checked: procedure.checked.as_ref().map(|c| ProcedureChecked {
                date: c.date.clone(),
                environment: c.environment.clone(),
            }),
            sources: procedure.sources.clone(),
            tags: procedure.tags.clone(),
        }
    }

    /// Whether `path` is a note or procedure, without copying its text.
    pub(crate) fn has_document(&self, path: &str) -> bool {
        self.document_at(path)
            .and_then(Self::document_kind)
            .is_some()
    }

    pub(crate) fn document(&self, path: &str) -> Option<ReadingDocument> {
        let document = self.document_at(path)?;
        Self::document_kind(document)?;
        let (markdown, first_line, procedure) = match &document.content {
            Content::Note(text) => (text.clone(), 1, None),
            Content::Object(file) => {
                let procedure = match &file.object {
                    Some(Object::Procedure(p)) => Some(self.procedure_info(p)),
                    _ => None,
                };
                match &file.body {
                    Some(body) => (body.text.clone(), body.first_line, procedure),
                    None => (String::new(), 1, procedure),
                }
            }
            Content::Unreadable => (String::new(), 1, None),
        };
        Some(ReadingDocument {
            reference: Self::document_ref(document),
            markdown,
            first_line,
            procedure,
            problems: self.problems_where(|f| f == path),
        })
    }

    /// Whether a procedure names this resource, or its platform.
    fn applies(procedure: &model::Procedure, id: &str, platform: Option<&str>) -> bool {
        procedure.applies_to.as_ref().is_some_and(|a| {
            a.resources.iter().any(|r| r.as_str() == id)
                || platform.is_some_and(|p| a.platforms.iter().any(|q| q == p))
        })
    }

    /// Procedures of the space `folder`, and shared ones, that apply to any of
    /// `resources` (id and platform). With `all_of_space`, every procedure of
    /// the space is listed, whether it names a resource or not.
    fn procedures_for(
        &self,
        folder: Option<&str>,
        resources: &[(&str, Option<&str>)],
        all_of_space: bool,
    ) -> Vec<DocumentRef> {
        let mut found: Vec<DocumentRef> = self
            .documents()
            .iter()
            .filter(|d| d.expected == Expected::Object(Kind::Procedure))
            .filter(|d| d.space.is_none() || d.space.as_deref() == folder)
            .filter(|d| {
                if all_of_space && d.space.is_some() {
                    return true;
                }
                match d.object() {
                    Some(Object::Procedure(p)) => resources
                        .iter()
                        .any(|(id, platform)| Self::applies(p, id, *platform)),
                    _ => false,
                }
            })
            .map(Self::document_ref)
            .collect();
        // The space's own procedures first, then shared ones, each by title.
        found.sort_by_cached_key(|d| (d.space.is_none(), d.title.to_lowercase(), d.path.clone()));
        found
    }

    // --- Events ----------------------------------------------------------

    /// The file of the resource with this id, if exactly one file has the id
    /// and it is a resource file.
    pub(crate) fn resource_file(&self, id: &str) -> Option<String> {
        self.unique(id)
            .filter(|d| d.expected == Expected::Object(Kind::Resource))
            .map(|d| d.path.clone())
    }

    fn event_summary(&self, document: &Document, event: &model::Event) -> EventSummary {
        EventSummary {
            file: document.path.clone(),
            id: event.id.to_string(),
            resource: self.object_ref(event.resource.as_str()),
            resource_file: self.resource_file(event.resource.as_str()),
            noticed: event.noticed.clone(),
            event_type: convert::event_type(event.event_type),
            source: convert::event_source(event.source),
            summary: event.summary.clone(),
            reason: event.reason.clone(),
            changes: event
                .changes
                .iter()
                .map(|c| EventChange {
                    field: c.field.clone(),
                    from: c.from.as_ref().map(convert::fact_value),
                    to: c.to.as_ref().map(convert::fact_value),
                })
                .collect(),
            undoes: event.undoes.as_ref().map(ToString::to_string),
            task: event.task.clone(),
            result: event.result.map(convert::plan_result),
        }
    }

    /// Events that pass `keep`, newest first. `noticed` is a date
    /// (YYYY-MM-DD), so text order is date order. Events of one day are in
    /// file order.
    fn events(&self, keep: impl Fn(&Document, &model::Event) -> bool) -> Vec<EventSummary> {
        let mut events: Vec<EventSummary> = self
            .documents()
            .iter()
            .filter_map(|d| match d.object() {
                Some(Object::Event(e)) if keep(d, e) => Some(self.event_summary(d, e)),
                _ => None,
            })
            .collect();
        events.sort_by(|a, b| b.noticed.cmp(&a.noticed).then_with(|| a.file.cmp(&b.file)));
        events
    }

    pub(crate) fn recent_events(&self, limit: usize) -> Vec<EventSummary> {
        let mut events = self.events(|_, _| true);
        events.truncate(limit);
        events
    }

    // --- Overview ----------------------------------------------------------

    pub(crate) fn overview(
        &self,
        folder: &str,
        location_file: Option<&str>,
        event_limit: usize,
    ) -> Option<SpaceOverview> {
        let spaces = self.spaces();
        let space_file = *spaces.get(folder)?;
        let node = self.space_node(folder, space_file);
        let narrowed = match location_file {
            Some(file) => Some(node.locations.iter().find(|l| l.file == file)?),
            None => None,
        };
        let resources: Vec<&ResourceNode> = match narrowed {
            Some(l) => l.resources.iter().collect(),
            None => node
                .locations
                .iter()
                .flat_map(|l| l.resources.iter())
                .chain(node.resources.iter())
                .collect(),
        };
        let keys: Vec<(&str, Option<&str>)> = resources
            .iter()
            .filter_map(|r| Some((r.id.as_deref()?, r.platform.as_deref())))
            .collect();
        let ids: HashSet<&str> = keys.iter().map(|(id, _)| *id).collect();
        let files: HashSet<&str> = resources.iter().map(|r| r.file.as_str()).collect();

        let prefix = space_prefix(folder);
        let front = front_page_path(folder);
        let problems = match narrowed {
            Some(l) => self.problems_where(|f| f == l.file || files.contains(f)),
            None => {
                self.problems_where(|f| f.starts_with(&prefix) || f == &prefix[..prefix.len() - 1])
            }
        };
        let space_events = self.events(|d, e| {
            d.space.as_deref() == Some(folder)
                && (narrowed.is_none() || ids.contains(e.resource.as_str()))
        });
        let more_events = space_events.len() > event_limit;
        let mut events = space_events;
        events.truncate(event_limit);

        let mut notes: Vec<DocumentRef> = self
            .documents()
            .iter()
            .filter(|d| d.space.as_deref() == Some(folder) && d.expected == Expected::Note)
            .filter(|d| d.path != front)
            .map(Self::document_ref)
            .collect();
        by_name(&mut notes, |d| (&d.title, &d.path));

        let typed_space = match space_file.and_then(Document::object) {
            Some(Object::Space(s)) => Some(s),
            _ => None,
        };
        let location_info = narrowed.and_then(|l| {
            let document = self.document_at(&l.file)?;
            let description = match document.object() {
                Some(Object::Location(loc)) => loc.description.clone(),
                _ => None,
            };
            Some(LocationInfo {
                file: l.file.clone(),
                id: l.id.clone(),
                name: l.name.clone(),
                description,
            })
        });
        Some(SpaceOverview {
            folder: folder.to_owned(),
            file: format!("{prefix}space.yml"),
            id: node.id.clone(),
            name: node.name.clone(),
            description: typed_space.and_then(|s| s.description.clone()),
            tags: typed_space.map_or_default(|s| s.tags.clone()),
            location: location_info,
            front_page: if narrowed.is_none() {
                self.document(&front)
            } else {
                None
            },
            notes,
            procedures: self.procedures_for(Some(folder), &keys, narrowed.is_none()),
            problems,
            events,
            more_events,
            resource_count: count(resources.len()),
            location_count: count(node.locations.len()),
        })
    }

    // --- Resource details -----------------------------------------------

    fn fields(&self, resource: &model::Resource) -> ResourceFields {
        let facts = |map: &BTreeMap<String, model::FactValue>| {
            map.iter()
                .map(|(name, value)| Fact {
                    name: name.clone(),
                    value: convert::fact_value(value),
                })
                .collect()
        };
        ResourceFields {
            id: resource.id.to_string(),
            resource_type: convert::resource_type(resource.resource_type),
            category: resource.category.clone(),
            platform: resource.platform.clone(),
            version: resource.version.clone(),
            model: resource.model.clone(),
            serial: resource.serial.clone(),
            macs: resource.macs.clone(),
            status: convert::resource_status(resource.status),
            verified: resource.verified.clone(),
            address: resource.address.clone(),
            tags: resource.tags.clone(),
            facts: facts(&resource.facts),
            intended: facts(&resource.intended),
            parent: resource
                .parent
                .as_ref()
                .map(|id| self.object_ref(id.as_str())),
            links: resource
                .links
                .iter()
                .map(|link| LinkInfo {
                    relation: convert::relation(link.relation),
                    space: self.object_ref(link.space.as_str()),
                    resource: {
                        let mut found = self.object_ref(link.resource.as_str());
                        // A link names a resource. Anything else is missing.
                        if self.resource_file(link.resource.as_str()).is_none() {
                            found.file = None;
                        }
                        found
                    },
                })
                .collect(),
            source: resource.source.as_ref().map(|s| GeneratedSource {
                system: s.system.clone(),
                key: s.key.clone(),
            }),
            evidence: resource
                .evidence
                .iter()
                .map(|e| EvidenceInfo {
                    date: e.date.clone(),
                    source: e.source.clone(),
                    resource: e.resource.as_ref().map(|id| self.object_ref(id.as_str())),
                    finding: e.finding.clone(),
                })
                .collect(),
        }
    }

    fn inheritance(&self, id: Option<&str>) -> Inheritance {
        let Some(id) = id else {
            return Inheritance::Unavailable {
                reason: InheritanceUnavailable::NoId,
            };
        };
        match self.workspace.resolve_resource(&Id(id.to_owned())) {
            Ok(resolved) => Inheritance::Resolved {
                space: convert::space_ref(&resolved.space),
                location: resolved.location.as_ref().map(convert::reference),
                access: resolved.access.iter().map(convert::access).collect(),
                complete: resolved.complete(),
            },
            Err(LookupError::DuplicateId { files, .. }) => Inheritance::Unavailable {
                reason: InheritanceUnavailable::DuplicateId { files },
            },
            // The file was found by its path and is a resource file, so the
            // only other way to fail is that it has errors.
            Err(_) => Inheritance::Unavailable {
                reason: InheritanceUnavailable::FileHasErrors,
            },
        }
    }

    pub(crate) fn resource(&self, file: &str) -> Option<ResourceDetails> {
        let document = self.document_at(file)?;
        if document.expected != Expected::Object(Kind::Resource) {
            return None;
        }
        let folder = document.space.clone()?;
        let typed = match document.object() {
            Some(Object::Resource(r)) => Some(r),
            _ => None,
        };
        let id = document.object_file().and_then(ObjectFile::id);
        let inheritance = match typed {
            Some(_) => self.inheritance(id),
            None => Inheritance::Unavailable {
                reason: InheritanceUnavailable::FileHasErrors,
            },
        };
        let events = match id {
            Some(id) => self.events(|_, e| e.resource.as_str() == id),
            None => Vec::new(),
        };
        let procedures = match typed {
            Some(r) => self.procedures_for(
                Some(&folder),
                &[(r.id.as_str(), r.platform.as_deref())],
                false,
            ),
            None => Vec::new(),
        };
        Some(ResourceDetails {
            file: document.path.clone(),
            space_folder: folder,
            name: Self::name_of(document),
            fields: typed.map(|r| self.fields(r)),
            inheritance,
            problems: self.problems_where(|f| f == file),
            events,
            procedures,
        })
    }

    // --- Search -----------------------------------------------------------

    fn target(&self, document: &Document) -> OpenTarget {
        let space = document.space.clone();
        let overview = |location_file: Option<String>| match &space {
            Some(space) => OpenTarget::Overview {
                space: space.clone(),
                location_file,
            },
            None => OpenTarget::Workspace,
        };
        match &document.expected {
            Expected::Note | Expected::Object(Kind::Procedure) => OpenTarget::Document {
                path: document.path.clone(),
            },
            Expected::Object(Kind::Resource) => OpenTarget::Resource {
                file: document.path.clone(),
            },
            Expected::Object(Kind::Location) => overview(Some(document.path.clone())),
            Expected::Object(Kind::Event) => match document.object() {
                Some(Object::Event(e)) => self
                    .resource_file(e.resource.as_str())
                    .map_or_else(|| overview(None), |file| OpenTarget::Resource { file }),
                _ => overview(None),
            },
            Expected::Object(_) => overview(None),
        }
    }

    pub(crate) fn search(&self, query: &str, limit: usize) -> SearchOutcome {
        let results = self.workspace.search(query, limit);
        let hits = results
            .matches
            .into_iter()
            .filter_map(|m| {
                let document = self.document_at(&m.file)?;
                let kind = match m.kind.as_deref() {
                    Some("note") => FoundKind::Note,
                    Some(text) => match Kind::parse(text) {
                        Some(Kind::Workspace) => FoundKind::Workspace,
                        Some(Kind::Space) => FoundKind::Space,
                        Some(Kind::Location) => FoundKind::Location,
                        Some(Kind::Network) => FoundKind::Network,
                        Some(Kind::Route) => FoundKind::Route,
                        Some(Kind::Resource) => FoundKind::Resource,
                        Some(Kind::Procedure) => FoundKind::Procedure,
                        Some(Kind::Event) => FoundKind::Event,
                        None => FoundKind::Unknown,
                    },
                    None => FoundKind::Unknown,
                };
                let name = match kind {
                    FoundKind::Note => Some(Self::document_ref(document).title),
                    _ => m.name,
                };
                Some(SearchHit {
                    target: self.target(document),
                    file: m.file,
                    line: m.line,
                    space: m.space,
                    kind,
                    id: m.id,
                    name,
                    field: m.field,
                    text: m.text,
                })
            })
            .collect();
        SearchOutcome {
            query: query.to_owned(),
            hits,
            truncated: results.truncated,
        }
    }
}

#[cfg(test)]
mod tests {
    use super::{note_title, stem};

    #[test]
    fn stem_drops_folder_and_extension() {
        assert_eq!(stem("spaces/lab/resources/router01.yml"), "router01");
        assert_eq!(stem("notes/README.md"), "README");
        assert_eq!(stem("plain"), "plain");
    }

    #[test]
    fn note_title_is_the_first_level_one_heading() {
        assert_eq!(note_title("# Title\n\ntext").as_deref(), Some("Title"));
        assert_eq!(note_title("intro\n\n# Later #\n").as_deref(), Some("Later"));
        assert_eq!(note_title("## Not level one\n").as_deref(), None);
        assert_eq!(note_title("#hashtag\n").as_deref(), None);
        assert_eq!(note_title("    # indented code\n").as_deref(), None);
        assert_eq!(
            note_title("```\n# in code\n```\n# After").as_deref(),
            Some("After")
        );
        assert_eq!(
            note_title("~~~\n```\n# still code\n~~~\n# Out").as_deref(),
            Some("Out")
        );
        assert_eq!(note_title("#\n# \n").as_deref(), None);
        // A tab is four columns, so this is indented code, not a heading.
        assert_eq!(note_title("\t# Tabbed\n# Real").as_deref(), Some("Real"));
        assert_eq!(note_title("  \t# Tabbed\n").as_deref(), None);
        // A fence closes only with as many marks, or more, and nothing after.
        assert_eq!(
            note_title("````\n```\n# in code\n````\n# After").as_deref(),
            Some("After")
        );
        assert_eq!(note_title("```\n``` rust\n# in code").as_deref(), None);
    }
}
