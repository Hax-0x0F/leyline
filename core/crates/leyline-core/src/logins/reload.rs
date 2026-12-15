//! A reload of the workspace while logins are open: whether attempts
//! chosen before it may go on (issue #79).
//!
//! An attempt carries the generation of the load it was chosen in, and a
//! permit names it, so an attempt of an earlier generation sends nothing.
//! Since every write in the app reads the workspace again, a new generation
//! on each reload ended attempts that nothing had changed: an RDP
//! reconnection or a deferred web fill. A reload keeps the generation only
//! when every value that the choice of logins reads from the workspace is
//! the same in both loads, and so are the emergency marks this computer
//! remembers. Then the new load would choose the same login for the same
//! target, and the attempt may go on. Anything else is a new generation.

use crate::binding::WorkspacePlace;
use crate::emergency::{EmergencyMemory, OpenError, Opened, resources};
use crate::local::{EmergencyRecord, LocalState, LocalStateStore};
use crate::model::{Id, Identity, Kind, Login, Object, Protocol};
use crate::resolve::{Level, Reference, Resolved, ResolvedAccess, ResolvedResource, SpaceInfo};
use crate::workspace::Workspace;

use super::LoginChooser;

/// What the choice of logins reads from one load of a workspace, as values:
/// every resource that resolves, with each access entry's values after
/// inheritance; every route, network and the workspace file as parsed; and
/// the emergency marks of local state.
///
/// Where a value is written (file, JSON Pointer, line) is left out, so a
/// change elsewhere in the same file, such as a fact, keeps the load
/// equal. Notes, procedures and events are left out: no login reads them.
#[derive(Debug, PartialEq)]
struct LoginInputs {
    place: WorkspacePlace,
    resources: Vec<ResourceValues>,
    objects: Vec<(String, Option<Kind>, Option<Object>)>,
    emergency: EmergencyRecord,
}

impl LoginInputs {
    fn of(workspace: &Workspace, local: &LocalState) -> LoginInputs {
        let objects = workspace
            .documents()
            .iter()
            .filter_map(|d| d.object_file().map(|f| (d, f)))
            .filter(|(_, f)| {
                matches!(
                    f.kind,
                    Some(Kind::Workspace | Kind::Route | Kind::Network) | None
                )
            })
            .map(|(d, f)| (d.path.clone(), f.kind, f.object.clone()))
            .collect();
        LoginInputs {
            place: local.workspace.clone(),
            resources: resources(workspace)
                .into_iter()
                .map(ResourceValues::from)
                .collect(),
            objects,
            emergency: local.emergency.clone(),
        }
    }
}

/// A [`ResolvedResource`] without the places of its values.
#[derive(Debug, PartialEq)]
struct ResourceValues {
    id: Id,
    name: String,
    file: String,
    space: SpaceInfo,
    location: Option<Reference>,
    access: Vec<AccessValues>,
}

impl From<ResolvedResource> for ResourceValues {
    fn from(r: ResolvedResource) -> ResourceValues {
        ResourceValues {
            id: r.id,
            name: r.name,
            file: r.file,
            space: r.space,
            location: r.location,
            access: r.access.into_iter().map(AccessValues::from).collect(),
        }
    }
}

/// A [`ResolvedAccess`] without the places of its values.
#[derive(Debug, PartialEq)]
struct AccessValues {
    id: String,
    label: Option<String>,
    protocol: Protocol,
    emergency: bool,
    host: Value<String>,
    port: Value<u16>,
    route: Value<Reference>,
    login: Value<Login>,
    url: Option<String>,
    connector: Option<String>,
    identity: Option<Identity>,
}

impl From<ResolvedAccess> for AccessValues {
    fn from(a: ResolvedAccess) -> AccessValues {
        AccessValues {
            id: a.id,
            label: a.label,
            protocol: a.protocol,
            emergency: a.emergency,
            host: a.host.into(),
            port: a.port.into(),
            route: a.route.into(),
            login: a.login.into(),
            url: a.url,
            connector: a.connector,
            identity: a.identity,
        }
    }
}

/// A [`Resolved`] value without its place. The level that could not be
/// read stays: it decides whether the value is unknown.
#[derive(Debug, PartialEq)]
enum Value<T> {
    Set(T),
    NotSet,
    Unknown(Level),
}

impl<T> From<Resolved<T>> for Value<T> {
    fn from(r: Resolved<T>) -> Value<T> {
        match r {
            Resolved::Set { value, .. } => Value::Set(value),
            Resolved::NotSet => Value::NotSet,
            Resolved::Unknown { level } => Value::Unknown(level),
        }
    }
}

impl LoginChooser {
    /// Uses `after`, a new load of the workspace that `opened` was made
    /// for from `before`: remembers its emergency marks and saves them
    /// first, as after any load, and keeps the generation when nothing the
    /// choice of logins reads changed (see the module). Otherwise the
    /// generation becomes `next_generation()`, and every attempt chosen
    /// before sends nothing. Returns whether the generation was kept.
    ///
    /// # Errors
    ///
    /// As [`EmergencyMemory::observe`]: another workspace id, or the marks
    /// could not be saved. `opened` is then unchanged.
    pub fn reload_workspace(
        store: &mut dyn LocalStateStore,
        opened: &mut Opened,
        before: &Workspace,
        after: &Workspace,
        next_generation: impl FnOnce() -> u64,
    ) -> Result<bool, OpenError> {
        let was = LoginInputs::of(before, &opened.local);
        let mut local = opened.local.clone();
        let (mut observed, mut version) = EmergencyMemory::observe(
            after,
            opened.observed.generation(),
            &mut local,
            store,
            opened.version,
        )?;
        // Compared after the new load's marks were added: a mark that only
        // this load has, or an account that a slot mapped since now adds,
        // is a change.
        let kept = LoginInputs::of(after, &local) == was;
        if !kept {
            // The marks were added and saved above, so this adds and saves
            // nothing: it only makes the proof for the new generation.
            (observed, version) =
                EmergencyMemory::observe(after, next_generation(), &mut local, store, version)?;
        }
        opened.local = local;
        opened.version = version;
        opened.observed = observed;
        Ok(kept)
    }
}
