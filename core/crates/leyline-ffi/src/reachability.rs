//! Reachability checks and the terminal's local settings for the shell
//! (ADR 0033, sections 5 and 7).
//!
//! **Reachability** is checked by the core, never by the shell: a TCP
//! connection to an access entry's address and port, closed after the
//! handshake, with no data and no login. Results stay in memory in
//! [`ReachabilityChecker`]; nothing here writes them anywhere. The per-
//! workspace off switch is local state, kept in [`crate::logins::Logins`]
//! (`reachability_checks_on`); the shell passes its value to each call.
//! `check` blocks for up to a few seconds: call it off the main thread.
//!
//! **Terminal settings** are local to this computer. The core encodes and
//! checks them; the shell keeps the bytes in its preferences.

use std::sync::Arc;

use leyline_core::model::Id;
use leyline_core::{
    LocalNetwork, Palette, Reachability, ReachabilityBoard, ReachabilityKey, ReachabilityReason,
    ReachabilitySettings, ReachabilityState, Rgb, TerminalSettings, TerminalSettingsError,
    reachability_summary,
};

use crate::OpenWorkspace;

/// What a check found.
#[derive(Clone, Copy, Debug, PartialEq, Eq, uniffi::Enum)]
pub enum ReachabilityMark {
    /// Something answered: a filled green circle.
    Reachable,
    /// Nothing answered: a filled red circle with a cross.
    Unreachable,
    /// Not checked, or no result: a hollow circle.
    Unknown,
}

/// Why, as a value that a shell can translate. `text` in
/// [`ReachabilityResult`] is the English text.
#[derive(Clone, Copy, Debug, PartialEq, Eq, uniffi::Enum)]
#[allow(missing_docs)]
pub enum ReachabilityWhy {
    Answered { port: u16 },
    Refused { port: u16 },
    NoAnswer { seconds: u64 },
    NoRoute,
    NameNotFound,
    Failed,
    ChecksOff,
    BehindJumpHost,
    ExternalRoute,
    RouteChosenLater,
    RouteUnreadable,
    NoAddress,
    Connector,
    Loopback,
    UntilFirstConnect,
}

/// A state and its reason.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct ReachabilityResult {
    /// What was found.
    pub mark: ReachabilityMark,
    /// Why.
    pub why: ReachabilityWhy,
    /// The reason in English, such as "Port 22 refused", "No answer in 3 s"
    /// or "Checks off".
    pub text: String,
}

/// The result for one access entry.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct EntryReachability {
    /// The access entry's id.
    pub access: String,
    /// The result.
    pub result: ReachabilityResult,
}

/// The results for one resource.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct ResourceReachability {
    /// The resource's id.
    pub resource: String,
    /// The mark for the resource: reachable if any entry answered,
    /// unreachable if some were checked and none answered, else unknown.
    pub summary: ReachabilityResult,
    /// The entries, in the order of the file.
    pub entries: Vec<EntryReachability>,
}

/// Whether a check may connect to the local network.
#[derive(Clone, Copy, Debug, PartialEq, Eq, uniffi::Enum)]
pub enum LocalNetworkPolicy {
    /// Yes: the person's first Connect to the local network has happened.
    Allowed,
    /// Not yet: a target on the local network is unknown ("Not checked until
    /// the first Connect"), so that the check never brings up macOS's Local
    /// Network permission dialog before that Connect. A name is looked up
    /// first and the address it gives counts.
    AfterFirstConnect,
}

fn why(reason: ReachabilityReason) -> ReachabilityWhy {
    match reason {
        ReachabilityReason::Answered { port } => ReachabilityWhy::Answered { port },
        ReachabilityReason::Refused { port } => ReachabilityWhy::Refused { port },
        ReachabilityReason::NoAnswer { seconds } => ReachabilityWhy::NoAnswer { seconds },
        ReachabilityReason::NoRoute => ReachabilityWhy::NoRoute,
        ReachabilityReason::NameNotFound => ReachabilityWhy::NameNotFound,
        ReachabilityReason::ChecksOff => ReachabilityWhy::ChecksOff,
        ReachabilityReason::BehindJumpHost => ReachabilityWhy::BehindJumpHost,
        ReachabilityReason::ExternalRoute => ReachabilityWhy::ExternalRoute,
        ReachabilityReason::RouteChosenLater => ReachabilityWhy::RouteChosenLater,
        ReachabilityReason::RouteUnreadable => ReachabilityWhy::RouteUnreadable,
        ReachabilityReason::NoAddress => ReachabilityWhy::NoAddress,
        ReachabilityReason::Connector => ReachabilityWhy::Connector,
        ReachabilityReason::Loopback => ReachabilityWhy::Loopback,
        ReachabilityReason::UntilFirstConnect => ReachabilityWhy::UntilFirstConnect,
        // The core's reasons are not exhaustive for other crates.
        _ => ReachabilityWhy::Failed,
    }
}

fn result(found: Reachability) -> ReachabilityResult {
    ReachabilityResult {
        mark: match found.state {
            ReachabilityState::Reachable => ReachabilityMark::Reachable,
            ReachabilityState::Unreachable => ReachabilityMark::Unreachable,
            ReachabilityState::Unknown => ReachabilityMark::Unknown,
        },
        why: why(found.reason),
        text: found.reason.text(),
    }
}

fn off() -> Reachability {
    Reachability {
        state: ReachabilityState::Unknown,
        reason: ReachabilityReason::ChecksOff,
    }
}

/// Checks a workspace's resources and keeps the last results in memory.
#[derive(uniffi::Object)]
pub struct ReachabilityChecker {
    workspace: Arc<OpenWorkspace>,
    board: ReachabilityBoard,
}

#[allow(clippy::needless_pass_by_value)]
#[uniffi::export]
impl ReachabilityChecker {
    /// A checker for `workspace`, with no results.
    #[uniffi::constructor]
    pub fn new(workspace: Arc<OpenWorkspace>) -> Arc<ReachabilityChecker> {
        Arc::new(ReachabilityChecker {
            workspace,
            board: ReachabilityBoard::new(),
        })
    }

    /// Checks every access entry of the resources with these ids now and
    /// returns the results, in the order of `resources`. The shell calls it
    /// when a workspace opens (the resources the sidebar shows), when a
    /// resource is selected, and every 2 minutes for the resources shown.
    /// `checks_on` is the per-workspace setting; off, nothing connects, every
    /// result is "Checks off" and kept results are dropped. At most 8
    /// connections run at a time, each for at most 3 seconds, with no
    /// retry. An id that is not a resource gives no result. **Blocks:
    /// worker-only.**
    pub fn check(
        &self,
        resources: Vec<String>,
        checks_on: bool,
        local: LocalNetworkPolicy,
    ) -> Vec<ResourceReachability> {
        let ids: Vec<Id> = resources.into_iter().map(Id).collect();
        let settings = ReachabilitySettings {
            on: checks_on,
            local: match local {
                LocalNetworkPolicy::Allowed => LocalNetwork::Allowed,
                LocalNetworkPolicy::AfterFirstConnect => LocalNetwork::AfterFirstConnect,
            },
        };
        let found = self
            .board
            .check_resources(self.workspace.view.workspace(), &ids, settings);
        group(&ids, &found)
    }

    /// The last results of these resources, without checking: entries that
    /// were not checked are missing, and with `checks_on` false every entry
    /// is "Checks off". Reads memory only.
    pub fn last(&self, resources: Vec<String>, checks_on: bool) -> Vec<ResourceReachability> {
        let ids: Vec<Id> = resources.into_iter().map(Id).collect();
        let mut found = Vec::new();
        for id in &ids {
            let Ok(resolved) = self.workspace.view.workspace().resolve_resource(id) else {
                continue;
            };
            for access in &resolved.access {
                let key = ReachabilityKey {
                    resource: id.clone(),
                    access: access.id.clone(),
                };
                let value = if checks_on {
                    self.board.get(&key)
                } else {
                    Some(off())
                };
                if let Some(value) = value {
                    found.push((key, value));
                }
            }
        }
        group(&ids, &found)
    }

    /// Forgets every result.
    pub fn forget(&self) {
        self.board.clear();
    }
}

fn group(ids: &[Id], found: &[(ReachabilityKey, Reachability)]) -> Vec<ResourceReachability> {
    let mut out = Vec::new();
    for id in ids {
        let entries: Vec<(&str, Reachability)> = found
            .iter()
            .filter(|(k, _)| &k.resource == id)
            .map(|(k, r)| (k.access.as_str(), *r))
            .collect();
        if entries.is_empty() {
            continue;
        }
        let all: Vec<Reachability> = entries.iter().map(|(_, r)| *r).collect();
        out.push(ResourceReachability {
            resource: id.to_string(),
            summary: result(reachability_summary(&all)),
            entries: entries
                .into_iter()
                .map(|(access, r)| EntryReachability {
                    access: access.to_owned(),
                    result: result(r),
                })
                .collect(),
        });
    }
    out
}

// ---------------------------------------------------------------------------
// Terminal settings
// ---------------------------------------------------------------------------

/// One palette, with colours as `#rrggbb`.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct TerminalPalette {
    /// ANSI colours 0 to 15 (0 to 7 normal, 8 to 15 bright).
    pub ansi: Vec<String>,
    /// The background.
    pub background: String,
    /// The text colour.
    pub foreground: String,
    /// The cursor.
    pub cursor: String,
    /// The background of selected text.
    pub selection: String,
}

/// The terminal's settings on this computer. Never workspace data.
#[derive(Clone, Debug, PartialEq, uniffi::Record)]
pub struct TerminalLook {
    /// The palette for a light appearance.
    pub light: TerminalPalette,
    /// The palette for a dark appearance.
    pub dark: TerminalPalette,
    /// The font's name; the shell offers monospaced fonts only.
    pub font: String,
    /// The size in points, 8 to 48.
    pub size: f64,
}

/// Why terminal settings are refused.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Error)]
pub enum TerminalLookError {
    /// The font name is empty, too long or has a control character.
    BadFont,
    /// The size is not from 8 to 48.
    BadSize,
    /// A colour is not `#rrggbb`, or a palette has not 16 ANSI colours.
    BadColour,
    /// The stored settings are too large.
    TooLarge,
    /// The stored settings are in a newer format.
    NewerFormat {
        /// The format that was found.
        format: String,
    },
    /// The stored settings are damaged or have a field this version does not
    /// know.
    Damaged,
}

impl std::fmt::Display for TerminalLookError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            TerminalLookError::BadFont => f.write_str("the font name cannot be used"),
            TerminalLookError::BadSize => f.write_str("the size must be from 8 to 48 points"),
            TerminalLookError::BadColour => f.write_str("a colour must be #rrggbb"),
            TerminalLookError::TooLarge => f.write_str("the stored settings are too large"),
            TerminalLookError::NewerFormat { format } => {
                write!(f, "the settings are in a newer format ({format})")
            }
            TerminalLookError::Damaged => f.write_str("the stored settings are damaged"),
        }
    }
}

impl std::error::Error for TerminalLookError {}

fn error(e: TerminalSettingsError) -> TerminalLookError {
    match e {
        TerminalSettingsError::BadFont => TerminalLookError::BadFont,
        TerminalSettingsError::BadSize => TerminalLookError::BadSize,
        TerminalSettingsError::TooLarge => TerminalLookError::TooLarge,
        TerminalSettingsError::NewerFormat(format) => TerminalLookError::NewerFormat { format },
        _ => TerminalLookError::Damaged,
    }
}

fn palette_out(p: &Palette) -> TerminalPalette {
    TerminalPalette {
        ansi: p.ansi.iter().map(ToString::to_string).collect(),
        background: p.background.to_string(),
        foreground: p.foreground.to_string(),
        cursor: p.cursor.to_string(),
        selection: p.selection.to_string(),
    }
}

fn palette_in(p: &TerminalPalette) -> Result<Palette, TerminalLookError> {
    let one = |text: &str| Rgb::parse(text).ok_or(TerminalLookError::BadColour);
    let ansi: Vec<Rgb> = p.ansi.iter().map(|c| one(c)).collect::<Result<_, _>>()?;
    Ok(Palette {
        ansi: ansi.try_into().map_err(|_| TerminalLookError::BadColour)?,
        background: one(&p.background)?,
        foreground: one(&p.foreground)?,
        cursor: one(&p.cursor)?,
        selection: one(&p.selection)?,
    })
}

fn look_out(s: &TerminalSettings) -> TerminalLook {
    TerminalLook {
        light: palette_out(&s.light),
        dark: palette_out(&s.dark),
        font: s.font.clone(),
        size: s.size,
    }
}

fn look_in(look: &TerminalLook) -> Result<TerminalSettings, TerminalLookError> {
    let settings = TerminalSettings {
        light: palette_in(&look.light)?,
        dark: palette_in(&look.dark)?,
        font: look.font.clone(),
        size: look.size,
    };
    settings.check().map_err(error)?;
    Ok(settings)
}

/// The default terminal settings: SF Mono at 13 pt and the two palettes.
#[uniffi::export]
#[must_use]
pub fn default_terminal_look() -> TerminalLook {
    look_out(&TerminalSettings::default())
}

/// The Increase Contrast variants of the two default palettes. They are not
/// stored: a shell shows them instead of the stored palettes while the system
/// asks for more contrast.
#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct TerminalContrastPalettes {
    /// The palette used in a light appearance.
    pub light: TerminalPalette,
    /// The palette used in a dark appearance.
    pub dark: TerminalPalette,
}

/// The Increase Contrast palettes.
#[uniffi::export]
#[must_use]
pub fn terminal_contrast_palettes() -> TerminalContrastPalettes {
    TerminalContrastPalettes {
        light: palette_out(&Palette::light_contrast()),
        dark: palette_out(&Palette::dark_contrast()),
    }
}

/// The settings in their stored form, to keep in the shell's preferences.
///
/// # Errors
///
/// [`TerminalLookError`] if a value is refused. Nothing is encoded then.
#[allow(clippy::needless_pass_by_value)]
#[uniffi::export]
pub fn encode_terminal_look(look: TerminalLook) -> Result<Vec<u8>, TerminalLookError> {
    Ok(look_in(&look)?.encode())
}

/// Reads stored settings, strictly.
///
/// # Errors
///
/// [`TerminalLookError`] if they are damaged, too large, in a newer format
/// or refused. The shell then uses [`default_terminal_look`] and keeps the
/// stored bytes as they are.
#[allow(clippy::needless_pass_by_value)]
#[uniffi::export]
pub fn decode_terminal_look(bytes: Vec<u8>) -> Result<TerminalLook, TerminalLookError> {
    TerminalSettings::decode(&bytes)
        .map(|s| look_out(&s))
        .map_err(error)
}

/// The WCAG contrast ratio of two `#rrggbb` colours, 1 to 21, for a shell's
/// own checks (Increase Contrast, for example).
///
/// # Errors
///
/// [`TerminalLookError::BadColour`] if a colour is not `#rrggbb`.
#[allow(clippy::needless_pass_by_value)]
#[uniffi::export]
pub fn contrast_ratio(a: String, b: String) -> Result<f64, TerminalLookError> {
    let a = Rgb::parse(&a).ok_or(TerminalLookError::BadColour)?;
    let b = Rgb::parse(&b).ok_or(TerminalLookError::BadColour)?;
    Ok(a.contrast(b))
}
