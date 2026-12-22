//! Builds the plain types that the shell shows from a workspace in memory.
//!
//! Values come from the core as written. This module only selects and groups
//! them: which files belong to a space, a location or a resource, and in what
//! order to list them.

use std::collections::{BTreeMap, HashMap, HashSet};

use leyline_core::model::{self, Kind, Object};
use leyline_core::{
    Content, Document, EventFile, Expected, LookupError, ObjectFile, ProblemsByFile, Report,
    Workspace, model::Id,
};

use crate::convert::{self, count};
use crate::types::{
    CheckReport, DocumentKind, DocumentRef, EventChange, EventSummary, EvidenceInfo, Fact,
    FoundKind, GeneratedSource, Inheritance, InheritanceUnavailable, LinkInfo, LocationInfo,
    LocationNode, ObjectRef, OpenTarget, ProblemCounts, ProcedureChecked, ProcedureInfo,
    ReadingDocument, ResourceDetails, ResourceFields, ResourceNode, SearchHit, SearchOutcome,
    SpaceNode, SpaceOverview, WorkspaceInfo, WorkspaceTree,
};

/// A workspace, its report, and its problems counted by file once, when it
/// is opened.
pub(crate) struct View {
    path: String,
    workspace: Workspace,
    report: Report,
    /// While a merge waits, the check without the conflicts themselves
    /// ([`leyline_core::check_this_computers_side`]): the counts and the
    /// lists of the workspace and its spaces come from it. A file's own
    /// page still says why the file cannot be read.
    merging: Option<Report>,
    counts: ProblemsByFile,
    /// Whether notes can be written through the folder that the adapter
    /// keeps for this workspace.
    notes_editable: bool,
}

/// Sorts by name, ignoring case, then by file, so the order is stable.
fn by_name<T>(items: &mut [T], key: impl Fn(&T) -> (&str, &str)) {
    items.sort_by_cached_key(|item| {
        let (name, file) = key(item);
        (name.to_lowercase(), file.to_owned())
    });
}

fn raw_str<'a>(file: &'a ObjectFile, field: &str) -> Option<&'a str> {
    file.raw.get(field).and_then(|value| value.as_str())
}

impl View {
    pub(crate) fn new(
        path: String,
        workspace: Workspace,
        notes_editable: bool,
        merging: Option<Report>,
    ) -> Self {
        let report = workspace.check();
        let counts = merging.as_ref().unwrap_or(&report).counts_by_file();
        View {
            path,
            workspace,
            report,
            merging,
            counts,
            notes_editable,
        }
    }

    pub(crate) fn workspace(&self) -> &Workspace {
        &self.workspace
    }

    pub(crate) fn path(&self) -> &str {
        &self.path
    }

    fn counts(&self, file: &str) -> ProblemCounts {
        convert::counts(self.counts.file(file))
    }

    /// The one document with this id, if exactly one has it.
    fn unique(&self, id: &str) -> Option<&Document> {
        self.workspace.document_with_id(id)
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

    /// The display name of an object file: the core's title, which is its
    /// `name` or `title`, or its file name without extension.
    fn name_of(document: &Document) -> String {
        document.title().to_owned()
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

    /// The check that the workspace is judged by.
    fn counted(&self) -> &Report {
        self.merging.as_ref().unwrap_or(&self.report)
    }

    pub(crate) fn report(&self) -> CheckReport {
        convert::report(self.counted())
    }

    // --- Tree ------------------------------------------------------------

    /// Space folders in path order, each with its `space.yml`, if read.
    fn spaces(&self) -> BTreeMap<&str, Option<&Document>> {
        self.workspace
            .spaces()
            .map(|folder| (folder, self.workspace.space_file(folder)))
            .collect()
    }

    fn of_kind<'a>(&'a self, folder: &'a str, kind: Kind) -> impl Iterator<Item = &'a Document> {
        self.workspace
            .space_documents(folder)
            .filter(move |d| d.expected == Expected::Object(kind))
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
            parent: file.and_then(|f| raw_str(f, "parent")).map(str::to_owned),
            status: typed.map(|r| convert::resource_status(r.status)),
            description: file
                .and_then(|f| raw_str(f, "description"))
                .map(str::to_owned),
            colour: typed
                .and_then(|r| self.workspace.effective_colour(&r.id))
                .map(|c| convert::colour(c.colour)),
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
                colour: match d.object() {
                    Some(Object::Location(l)) => l.colour.map(convert::colour),
                    _ => None,
                },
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

        let problems = convert::counts(self.counts.space(folder));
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
            colour: match space_file.and_then(Document::object) {
                Some(Object::Space(s)) => s.colour.map(convert::colour),
                _ => None,
            },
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
            .workspace
            .shared_procedures()
            .map(Self::document_ref)
            .collect();
        by_name(&mut shared, |d| (&d.title, &d.path));
        let problems = convert::counts(self.counts.outside_spaces());
        WorkspaceTree {
            workspace: self.info(),
            spaces: nodes,
            shared_procedures: shared,
            problems,
        }
    }

    // --- Notes and procedures -------------------------------------------

    fn document_kind(document: &Document) -> Option<DocumentKind> {
        if document.is_procedure() {
            Some(DocumentKind::Procedure)
        } else if document.is_front_page() {
            Some(DocumentKind::FrontPage)
        } else if document.is_note() {
            Some(DocumentKind::Note)
        } else {
            None
        }
    }

    fn document_ref(document: &Document) -> DocumentRef {
        DocumentRef {
            path: document.path.clone(),
            space: document.space.clone(),
            kind: Self::document_kind(document).unwrap_or(DocumentKind::Note),
            title: document.title().to_owned(),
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
        self.workspace
            .document(path)
            .and_then(Self::document_kind)
            .is_some()
    }

    pub(crate) fn document(&self, path: &str) -> Option<ReadingDocument> {
        let document = self.workspace.document(path)?;
        let kind = Self::document_kind(document)?;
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
        // A procedure is edited only once it passes its checks: its front
        // matter is changed by a form.
        let editable = self.notes_editable
            && match kind {
                DocumentKind::Note | DocumentKind::FrontPage => true,
                DocumentKind::Procedure => procedure.is_some(),
            };
        Some(ReadingDocument {
            reference: Self::document_ref(document),
            markdown,
            first_line,
            procedure,
            problems: self
                .report
                .problems_in_file(path)
                .map(convert::problem)
                .collect(),
            version: document.version.to_string(),
            editable,
            conflict_copies: self
                .workspace
                .conflict_copies(path)
                .into_iter()
                .map(str::to_owned)
                .collect(),
        })
    }

    /// Sorts procedures: the space's own first, then shared ones, each by
    /// title, ignoring case.
    fn sort_procedures(found: &mut [DocumentRef]) {
        found.sort_by_cached_key(|d| (d.space.is_none(), d.title.to_lowercase(), d.path.clone()));
    }

    /// Procedures of the space `folder`, and shared ones, that apply to any of
    /// `resources` (id and platform, as written). With `all_of_space`, every
    /// procedure of the space is listed, whether it names a resource or not.
    fn procedures_for(
        &self,
        folder: &str,
        resources: &[(&str, Option<&str>)],
        all_of_space: bool,
    ) -> Vec<DocumentRef> {
        let applies = |d: &&Document| match d.object() {
            Some(Object::Procedure(p)) => resources
                .iter()
                .any(|(id, platform)| p.applies_to_resource(id, *platform)),
            _ => false,
        };
        let mut found: Vec<DocumentRef> = self
            .workspace
            .space_procedures(folder)
            .filter(|d| all_of_space || applies(d))
            .chain(self.workspace.shared_procedures().filter(applies))
            .map(Self::document_ref)
            .collect();
        Self::sort_procedures(&mut found);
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

    /// Summaries of events, in the core's order: newest first.
    fn summaries<'a>(&self, events: impl Iterator<Item = EventFile<'a>>) -> Vec<EventSummary> {
        events
            .map(|e| self.event_summary(e.document, e.event))
            .collect()
    }

    pub(crate) fn recent_events(&self, limit: usize) -> Vec<EventSummary> {
        self.summaries(self.workspace.events().take(limit))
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

        let problems = match narrowed {
            Some(l) => self
                .counted()
                .problems
                .iter()
                .filter(|p| {
                    p.file
                        .as_deref()
                        .is_some_and(|f| f == l.file || files.contains(f))
                })
                .map(convert::problem)
                .collect(),
            None => self
                .counted()
                .problems_in_space(folder)
                .map(convert::problem)
                .collect(),
        };
        let mut space_events = self
            .workspace
            .space_events(folder)
            .filter(|e| narrowed.is_none() || ids.contains(e.event.resource.as_str()));
        let events = self.summaries(space_events.by_ref().take(event_limit));
        let more_events = space_events.next().is_some();

        let mut notes: Vec<DocumentRef> = self
            .workspace
            .notes(folder)
            .filter(|d| !d.is_front_page())
            .map(Self::document_ref)
            .collect();
        by_name(&mut notes, |d| (&d.title, &d.path));

        let typed_space = match space_file.and_then(Document::object) {
            Some(Object::Space(s)) => Some(s),
            _ => None,
        };
        let location_info = narrowed.and_then(|l| {
            let document = self.workspace.document(&l.file)?;
            let (description, colour) = match document.object() {
                Some(Object::Location(loc)) => {
                    (loc.description.clone(), loc.colour.map(convert::colour))
                }
                _ => (None, None),
            };
            Some(LocationInfo {
                file: l.file.clone(),
                id: l.id.clone(),
                name: l.name.clone(),
                description,
                colour,
            })
        });
        Some(SpaceOverview {
            folder: folder.to_owned(),
            file: format!("spaces/{folder}/space.yml"),
            id: node.id.clone(),
            name: node.name.clone(),
            description: typed_space.and_then(|s| s.description.clone()),
            colour: typed_space.and_then(|s| s.colour.map(convert::colour)),
            tags: typed_space.map_or_default(|s| s.tags.clone()),
            location: location_info,
            front_page: match narrowed {
                None => self
                    .workspace
                    .front_page(folder)
                    .and_then(|d| self.document(&d.path)),
                Some(_) => None,
            },
            notes,
            procedures: self.procedures_for(folder, &keys, narrowed.is_none()),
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
            description: resource.description.clone(),
            colour: resource.colour.map(convert::colour),
            effective_colour: self
                .workspace
                .effective_colour(&resource.id)
                .map(|c| convert::colour(c.colour)),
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
        let document = self.workspace.document(file)?;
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
            Some(id) => self.summaries(self.workspace.resource_events(id)),
            None => Vec::new(),
        };
        let mut procedures: Vec<DocumentRef> = self
            .workspace
            .resource_procedures(document)
            .into_iter()
            .map(Self::document_ref)
            .collect();
        Self::sort_procedures(&mut procedures);
        Some(ResourceDetails {
            file: document.path.clone(),
            space_folder: folder,
            name: Self::name_of(document),
            fields: typed.map(|r| self.fields(r)),
            inheritance,
            problems: self
                .report
                .problems_in_file(file)
                .map(convert::problem)
                .collect(),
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
                let document = self.workspace.document(&m.file)?;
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
            too_many_words: results.too_many_words,
        }
    }
}
