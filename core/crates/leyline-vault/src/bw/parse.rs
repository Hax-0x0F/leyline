//! Parsing `bw` JSON output. Only the metadata that Leyline needs is
//! kept; values are borrowed from the output buffer, which is cleared, and
//! only the one value asked for is copied, straight into `Sealed`. Every
//! parse error is a fixed variant: `serde_json`'s messages quote the input
//! and are never kept (S4).

use std::borrow::Cow;

use leyline_sealed::Sealed;
use serde::Deserialize;
use serde::de::IgnoredAny;

use crate::error::VaultError;

/// A Vaultwarden field type: hidden fields are protected (O2).
const FIELD_TEXT: u8 = 0;
const FIELD_HIDDEN: u8 = 1;

/// The type of a login item.
const ITEM_LOGIN: u8 = 1;

/// The field that holds a login's password.
pub const PASSWORD_FIELD: &str = "password";

#[derive(Deserialize)]
struct Uri<'a> {
    #[serde(borrow, default)]
    uri: Option<Cow<'a, str>>,
}

#[derive(Deserialize)]
struct Login<'a> {
    #[serde(borrow, default)]
    username: Option<Cow<'a, str>>,
    #[serde(borrow, default)]
    password: Option<Cow<'a, str>>,
    #[serde(borrow, default)]
    uris: Option<Vec<Uri<'a>>>,
}

#[derive(Deserialize)]
struct Field<'a> {
    #[serde(borrow, default)]
    name: Option<Cow<'a, str>>,
    #[serde(borrow, default)]
    value: Option<Cow<'a, str>>,
    #[serde(rename = "type", default)]
    kind: u8,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Item<'a> {
    #[serde(borrow)]
    id: Cow<'a, str>,
    #[serde(borrow, default)]
    name: Option<Cow<'a, str>>,
    #[serde(rename = "type", default)]
    kind: u8,
    #[serde(borrow, default)]
    login: Option<Login<'a>>,
    #[serde(borrow, default)]
    fields: Option<Vec<Field<'a>>>,
    #[serde(default)]
    deleted_date: Option<IgnoredAny>,
}

/// One item for the picker or a state check: metadata only.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct ItemSummary {
    /// The item id.
    pub id: String,
    /// The name.
    pub name: String,
    /// The login's user name.
    pub user: Option<String>,
    /// The login's URIs.
    pub uris: Vec<String>,
    /// Whether it is in the trash.
    pub deleted: bool,
    /// Whether it is a login item.
    pub login: bool,
    /// The fields that can be read as secrets, by name.
    pub secret_fields: Vec<String>,
}

fn owned(text: Option<&Cow<'_, str>>) -> Option<String> {
    text.map(ToString::to_string)
}

impl Item<'_> {
    fn summary(&self) -> ItemSummary {
        let login = self.login.as_ref();
        let mut secret_fields: Vec<String> = Vec::new();
        if login.is_some_and(|l| l.password.is_some()) {
            secret_fields.push(PASSWORD_FIELD.to_owned());
        }
        for field in self.fields.iter().flatten() {
            if field.kind == FIELD_HIDDEN
                && let Some(name) = &field.name
            {
                secret_fields.push(name.to_string());
            }
        }
        ItemSummary {
            id: self.id.to_string(),
            name: owned(self.name.as_ref()).unwrap_or_default(),
            user: owned(login.and_then(|l| l.username.as_ref())),
            uris: login
                .and_then(|l| l.uris.as_ref())
                .map_or_else(Vec::new, |uris| {
                    uris.iter().filter_map(|u| owned(u.uri.as_ref())).collect()
                }),
            deleted: self.deleted_date.is_some(),
            login: self.kind == ITEM_LOGIN,
            secret_fields,
        }
    }
}

/// The items of `bw list items`, metadata only.
///
/// # Errors
///
/// [`VaultError::BadOutput`] for anything that is not a list of items.
pub fn list(output: &[u8]) -> Result<Vec<ItemSummary>, VaultError> {
    let items: Vec<Item<'_>> = serde_json::from_slice(output).map_err(|_| VaultError::BadOutput)?;
    Ok(items.iter().map(Item::summary).collect())
}

/// The item of `bw get item <id>`: its summary, after checking that it is
/// the item asked for.
///
/// # Errors
///
/// [`VaultError::BadOutput`], or [`VaultError::WrongItem`] for another id.
pub fn item(output: &[u8], id: &str) -> Result<ItemSummary, VaultError> {
    let item: Item<'_> = serde_json::from_slice(output).map_err(|_| VaultError::BadOutput)?;
    if item.id != id {
        return Err(VaultError::WrongItem);
    }
    Ok(item.summary())
}

/// One field of the item of `bw get item <id>`, sealed: the login's
/// password, or a hidden custom field (O2). Notes, TOTP, the user name and
/// text fields are refused.
///
/// # Errors
///
/// [`VaultError::BadOutput`], [`VaultError::WrongItem`],
/// [`VaultError::EntryDeleted`], [`VaultError::FieldMissing`],
/// [`VaultError::FieldRefused`], or [`VaultError::Ambiguous`] when two
/// custom fields have the name.
pub fn value(output: &[u8], id: &str, field: &str) -> Result<Sealed, VaultError> {
    let item: Item<'_> = serde_json::from_slice(output).map_err(|_| VaultError::BadOutput)?;
    if item.id != id {
        return Err(VaultError::WrongItem);
    }
    if item.deleted_date.is_some() {
        return Err(VaultError::EntryDeleted);
    }
    let value = if field == PASSWORD_FIELD {
        item.login.as_ref().and_then(|l| l.password.as_ref())
    } else {
        let mut named = item
            .fields
            .iter()
            .flatten()
            .filter(|f| f.name.as_deref() == Some(field));
        let found = named.next();
        if named.next().is_some() {
            return Err(VaultError::Ambiguous);
        }
        match found {
            Some(f) if f.kind == FIELD_HIDDEN => f.value.as_ref(),
            Some(f) if f.kind == FIELD_TEXT || f.value.is_some() => {
                return Err(VaultError::FieldRefused);
            }
            Some(_) => return Err(VaultError::FieldRefused),
            None if matches!(field, "username" | "totp" | "notes" | "uri") => {
                return Err(VaultError::FieldRefused);
            }
            None => None,
        }
    };
    let value = value.ok_or(VaultError::FieldMissing)?;
    Ok(Sealed::from_vec(value.as_bytes().to_vec()))
}

#[derive(Deserialize)]
struct Status {
    status: String,
}

/// What `bw status` says.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum BwStatus {
    /// No account is logged in.
    Unauthenticated,
    /// Logged in and locked.
    Locked,
    /// Unlocked.
    Unlocked,
}

/// The status of `bw status`.
///
/// # Errors
///
/// [`VaultError::BadOutput`].
pub fn status(output: &[u8]) -> Result<BwStatus, VaultError> {
    let line = output
        .split(|&b| b == b'\n')
        .rfind(|l| !l.is_empty())
        .ok_or(VaultError::BadOutput)?;
    let status: Status = serde_json::from_slice(line).map_err(|_| VaultError::BadOutput)?;
    match status.status.as_str() {
        "unauthenticated" => Ok(BwStatus::Unauthenticated),
        "locked" => Ok(BwStatus::Locked),
        "unlocked" => Ok(BwStatus::Unlocked),
        _ => Err(VaultError::BadOutput),
    }
}
