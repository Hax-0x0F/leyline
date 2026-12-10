//! The words of every check problem, in one place.
//!
//! Each text has a stable id and an English template. A template names its
//! arguments in braces, such as `{field}`: a lowercase name, nothing else, so
//! that other braces are plain text. Backquotes mark a value as written in the
//! workspace; the CLI prints them, and a shell shows the value in quotes.
//!
//! The core gives the shells the id and the arguments, not only the English
//! sentence. A shell keeps its own translations, keyed by id, in its string
//! catalogues, and falls back to the English template. A phrase is a part of a
//! sentence, such as "the login of access entry `ssh`", with plain text
//! arguments only, so that a shell can put it in its own word order.

use std::fmt::Write as _;

/// The id and the English template of one text or phrase.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Template {
    /// The stable id, such as `missing_reference`.
    pub id: &'static str,
    /// The English template.
    pub english: &'static str,
    /// The names of its arguments, in the order the function takes them.
    pub args: &'static [&'static str],
}

/// How the items of a list are joined.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Join {
    /// `a, b, c`.
    List,
    /// `a, b or c`.
    Or,
    /// `a → b → a`, a path through a loop.
    Path,
}

/// One argument of a text.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Arg {
    /// A value as written in the workspace, such as an id or a field name.
    Value(String),
    /// A number, such as a limit.
    Number(u64),
    /// Words from the system or a library, in English. They are shown as
    /// they are.
    Detail(String),
    /// Values as written in the workspace. Each is shown as a value.
    Values(Vec<String>, Join),
    /// A part of the sentence, translated on its own.
    Phrase(Phrase),
    /// Parts of the sentence, joined.
    Phrases(Vec<Phrase>, Join),
}

impl Arg {
    /// A list of values.
    pub fn values<S: Into<String>>(values: impl IntoIterator<Item = S>, join: Join) -> Arg {
        Arg::Values(values.into_iter().map(Into::into).collect(), join)
    }

    /// English from the system or a library.
    pub fn detail(text: impl Into<String>) -> Arg {
        Arg::Detail(text.into())
    }
}

impl From<&str> for Arg {
    fn from(value: &str) -> Self {
        Arg::Value(value.to_owned())
    }
}

impl From<String> for Arg {
    fn from(value: String) -> Self {
        Arg::Value(value)
    }
}

impl From<&String> for Arg {
    fn from(value: &String) -> Self {
        Arg::Value(value.clone())
    }
}

impl From<u64> for Arg {
    fn from(value: u64) -> Self {
        Arg::Number(value)
    }
}

impl From<usize> for Arg {
    fn from(value: usize) -> Self {
        Arg::Number(value as u64)
    }
}

impl From<u32> for Arg {
    fn from(value: u32) -> Self {
        Arg::Number(u64::from(value))
    }
}

impl From<Phrase> for Arg {
    fn from(value: Phrase) -> Self {
        Arg::Phrase(value)
    }
}

/// A part of a sentence, with plain text arguments.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Phrase {
    /// Its id and English template.
    pub template: &'static Template,
    /// The arguments by name: values as written in the workspace.
    pub args: Vec<(&'static str, String)>,
}

impl Phrase {
    /// The phrase in English.
    #[must_use]
    pub fn english(&self) -> String {
        fill(self.template.english, |name| {
            self.args
                .iter()
                .find(|(n, _)| *n == name)
                .map(|(_, v)| v.clone())
        })
    }
}

/// What is wrong, or how to fix it: a template and its arguments.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Text {
    /// Its id and English template.
    pub template: &'static Template,
    /// The arguments by name.
    pub args: Vec<(&'static str, Arg)>,
}

impl Text {
    /// The text in English, as the CLI prints it.
    #[must_use]
    pub fn english(&self) -> String {
        let text = fill(self.template.english, |name| {
            self.args
                .iter()
                .find(|(n, _)| *n == name)
                .map(|(_, arg)| english_arg(arg))
        });
        capitalise(&text)
    }

    /// The id, such as `missing_reference`.
    #[must_use]
    pub fn id(&self) -> &'static str {
        self.template.id
    }
}

fn english_arg(arg: &Arg) -> String {
    match arg {
        Arg::Value(value) | Arg::Detail(value) => value.clone(),
        Arg::Number(n) => n.to_string(),
        Arg::Values(values, join) => {
            let items: Vec<String> = values.iter().map(|v| format!("`{v}`")).collect();
            join_english(&items, *join)
        }
        Arg::Phrase(phrase) => phrase.english(),
        Arg::Phrases(phrases, join) => {
            let items: Vec<String> = phrases.iter().map(Phrase::english).collect();
            join_english(&items, *join)
        }
    }
}

fn join_english(items: &[String], join: Join) -> String {
    match join {
        Join::List => items.join(", "),
        Join::Path => items.join(" → "),
        Join::Or => match items {
            [] => String::new(),
            [one] => one.clone(),
            [rest @ .., last] => phrase::list_or(rest.join(", "), last.clone()).english(),
        },
    }
}

fn capitalise(text: &str) -> String {
    let mut chars = text.chars();
    match chars.next() {
        Some(first) => first.to_uppercase().chain(chars).collect(),
        None => String::new(),
    }
}

/// Whether `name` can be the name of an argument: lowercase letters and `_`.
fn is_name(name: &str) -> bool {
    !name.is_empty() && name.bytes().all(|b| b.is_ascii_lowercase() || b == b'_')
}

/// The argument names in a template, in order.
#[must_use]
pub fn placeholders(template: &str) -> Vec<&str> {
    let mut names = Vec::new();
    let mut rest = template;
    while let Some(start) = rest.find('{') {
        let after = &rest[start + 1..];
        match after.find('}') {
            Some(end) if is_name(&after[..end]) => {
                names.push(&after[..end]);
                rest = &after[end + 1..];
            }
            _ => rest = after,
        }
    }
    names
}

/// Puts the arguments into a template. A placeholder without an argument
/// stays as it is.
fn fill(template: &str, mut arg: impl FnMut(&str) -> Option<String>) -> String {
    let mut out = String::new();
    let mut rest = template;
    while let Some(start) = rest.find('{') {
        out.push_str(&rest[..start]);
        let after = &rest[start + 1..];
        match after.find('}') {
            Some(end) if is_name(&after[..end]) => {
                let name = &after[..end];
                match arg(name) {
                    Some(value) => out.push_str(&value),
                    None => {
                        let _ = write!(out, "{{{name}}}");
                    }
                }
                rest = &after[end + 1..];
            }
            _ => {
                out.push('{');
                rest = after;
            }
        }
    }
    out.push_str(rest);
    out
}

macro_rules! texts {
    ($( $name:ident ( $($arg:ident),* ) = $english:literal; )*) => {
        $(
            #[doc = concat!("```text\n", $english, "\n```")]
            #[must_use]
            pub fn $name($($arg: impl Into<Arg>),*) -> Text {
                Text {
                    template: &Template { id: stringify!($name), english: $english, args: &[$(stringify!($arg)),*] },
                    args: vec![$((stringify!($arg), $arg.into())),*],
                }
            }
        )*

        /// Every text, in the order of this file.
        pub const ALL: &[Template] = &[
            $( Template { id: stringify!($name), english: $english, args: &[$(stringify!($arg)),*] }, )*
        ];
    };
}

macro_rules! phrases {
    ($( $name:ident ( $($arg:ident),* ) = $english:literal; )*) => {
        $(
            #[doc = concat!("```text\n", $english, "\n```")]
            #[must_use]
            pub fn $name($($arg: impl Into<String>),*) -> Phrase {
                Phrase {
                    template: &Template {
                        id: concat!("phrase_", stringify!($name)),
                        english: $english,
                        args: &[$(stringify!($arg)),*],
                    },
                    args: vec![$((stringify!($arg), $arg.into())),*],
                }
            }
        )*

        /// Every phrase, in the order of this file.
        pub const ALL: &[Template] = &[
            $( Template {
                id: concat!("phrase_", stringify!($name)),
                english: $english,
                args: &[$(stringify!($arg)),*],
            }, )*
        ];
    };
}

/// Every text and phrase: what the shells must translate.
#[must_use]
pub fn all_templates() -> Vec<Template> {
    text::ALL.iter().chain(phrase::ALL).copied().collect()
}

/// Texts: what is wrong, and how to fix it. A name that ends in `_fix` is a
/// hint.
pub mod text {
    use super::{Arg, Template, Text};

    texts! {
        // Words from the system or a library, in English, kept as they are.
        untranslated(detail) = "{detail}";

        // Reading the workspace folder.
        too_many_files(limit) = "The workspace has more than {limit} files and folders. The rest was not read.";
        too_many_files_fix() = "Check that the path is a workspace and not a larger folder. Remove files that do not belong in it.";
        file_name_not_utf8() = "The name is not valid UTF-8, so it was not read.";
        file_name_not_utf8_fix() = "Rename it with a UTF-8 name.";
        path_too_long(limit) = "The path is longer than {limit} bytes or not a plain name, so it was not read.";
        path_too_long_fix() = "Use shorter file and folder names.";
        link_may_leave() = "This is a symbolic link that may lead outside the workspace. It was not followed.";
        link_not_followed() = "This is a symbolic link. It was not followed.";
        link_appeared() = "This became a symbolic link while the workspace was read. It was not followed.";
        link_fix() = "Replace the link with the file or folder itself, or remove it. Leyline never follows links in a workspace.";
        unknown_file() = "This file is not part of the workspace layout, so it was not read.";
        unknown_folder() = "This folder is not part of the workspace layout, so it was not read.";
        unknown_file_in_archive() = "This file is not part of the workspace layout, so it was not read. Saving would lose it, so the workspace opens read-only.";
        unknown_folder_in_archive() = "This folder is not part of the workspace layout, so it was not read. Saving would lose it, so the workspace opens read-only.";
        unknown_fix() = "Leyline reads only the files that the workspace layout gives. Move it out of the workspace, or to the place where that kind of data belongs.";
        yaml_extension_fix() = "Workspace objects use the .yml extension. Rename the file.";
        markdown_only_fix() = "Only Markdown files (.md) are read here.";
        notes_markdown_fix() = "Notes are Markdown files (.md). Other files, such as images, are not read.";
        archive_layout_only_fix() = "A .leyline file holds only the workspace layout. Remove it from the folder the file was made from, and make the file again.";
        too_deep(limit) = "Note folders are nested more than {limit} levels deep. This folder was not read.";
        too_deep_fix() = "Move the notes to a folder that is less deep.";
        workspace_file_missing() = "The folder has no leyline.yml, so it is not a Leyline workspace.";
        workspace_file_missing_fix() = "Check the path. A workspace has leyline.yml at its top level, with `kind: workspace`, its id and its name.";
        space_file_missing() = "This space folder has no space.yml.";
        space_file_missing_fix() = "Add space.yml with `kind: space`, an id and a name, or move the folder out of spaces/.";
        hard_link() = "This file has more than one hard link, so it may be a file from outside the workspace. It was not read.";
        hard_link_fix() = "Replace it with a copy of its own.";
        workspace_too_large(limit) = "The workspace files add up to more than {limit} MiB. This file and the rest were not read.";
        workspace_too_large_fix() = "Check that the path is a workspace. Remove large files that do not belong in it.";
        file_name_collision(names) = "The names {names} differ only in case or Unicode form. On systems that ignore case, only one of them can exist, so a copy can lose one.";
        file_name_collision_fix() = "Rename all but one of them.";
        special_file() = "This is a device, socket, pipe or other special file, so it was not read.";
        special_file_fix() = "Remove it from the workspace.";
        read_failed(detail) = "It could not be read: {detail}.";
        read_failed_fix() = "Check the permissions of the file or folder.";
        file_too_large(limit) = "The file is larger than {limit} KiB, so it was not read.";
        file_too_large_fix() = "Workspace objects and notes are small. Split the content, or move large files out of the workspace.";
        object_file_too_large_fix() = "Workspace objects are small. Check that this is a workspace object.";
        conflict_copy(note) = "This is a sync tool's conflict copy of the note {note}. It is not read as a note.";
        conflict_copy_fix() = "Compare it with the note, copy what is still needed into the note, then remove the copy. Leyline never merges or deletes it.";
        conflict_copy_of_unknown() = "This is a sync tool's conflict copy, but its name does not say of which note. It is not read as a note.";
        conflict_copy_of_unknown_fix() = "Compare it with the notes in its folder, copy what is still needed, then remove the copy. Leyline never merges or deletes it.";

        // Reading one file.
        not_utf8() = "The file is not valid UTF-8 text.";
        not_utf8_fix() = "Save it as UTF-8.";
        front_matter_missing() = "The procedure has no front matter.";
        front_matter_missing_fix() = "Start the file with a line `---`, the procedure's fields in YAML, and another line `---`.";
        not_a_mapping() = "The file is not a mapping of fields.";
        not_a_mapping_fix() = "Write one object per file, with fields such as `schema`, `kind` and `id`.";
        procedure_missing_section(sections) = "The procedure is missing these sections: {sections}.";
        procedure_missing_section_fix() = "Add the missing sections as level-2 headings: when to use it, steps, expected result, verification and rollback. Write \"Not needed\" and why, if a section does not apply.";

        // YAML.
        yaml_syntax(detail) = "The YAML cannot be read: {detail}.";
        yaml_syntax_fix() = "Fix the syntax near this line. Quote values that contain \": \" or \" #\", or that start with a character such as @, `, *, &, ! or %.";
        yaml_too_deep_to_read() = "Values are nested too deeply to read.";
        yaml_too_deep(limit) = "Values are nested more than {limit} levels deep.";
        yaml_too_deep_fix() = "Workspace objects need only a few levels. Flatten the structure.";
        yaml_multiple_documents() = "The file holds more than one YAML document.";
        yaml_multiple_documents_fix() = "Keep one object per file. Move the second document to a file of its own.";
        yaml_alias() = "The file uses a YAML alias (*).";
        yaml_anchor() = "The file uses a YAML anchor (&).";
        yaml_alias_fix() = "Write the value out in full. Anchors (&) and aliases (*) are not supported in workspace files.";
        yaml_tag() = "The file uses a YAML tag.";
        yaml_tag_fix() = "Remove the tag (the part that starts with !). Use quotes for text.";
        yaml_too_many_nodes(limit) = "The file has more than {limit} values.";
        yaml_too_many_nodes_fix() = "Split the data, or check that the file is a workspace object.";
        yaml_not_finite(value) = "`{value}` is an infinite or not-a-number value, which workspace files cannot hold.";
        yaml_number_too_large(value) = "The number `{value}` is too large.";
        yaml_number_out_of_range(value) = "The number `{value}` is out of range.";
        yaml_quote_value_fix() = "Put the value in quotes to keep it as text.";
        yaml_collection_key() = "A list or mapping is used as a key.";
        yaml_collection_key_fix() = "Use plain text as each key.";
        yaml_duplicate_key(key) = "The key `{key}` appears twice in the same mapping.";
        yaml_duplicate_key_fix() = "Keep one of them. YAML readers disagree on which one wins.";
        yaml_empty() = "The file has no content.";
        yaml_empty_fix() = "Add the object's fields, or delete the file.";

        // Schema version and kind.
        schema_missing() = "The file has no `schema` field, so its version is not known.";
        schema_missing_fix() = "Add `schema: leyline/v0` as the first line.";
        unsupported_schema_version(schema) = "The file uses schema `{schema}`, which this version of Leyline does not read. It is kept as it is and never rewritten, and the workspace would open read-only.";
        unsupported_schema_version_fix() = "Update Leyline to a version that supports this schema.";
        not_a_schema_version(schema) = "`schema` is `{schema}`, which is not a Leyline schema version.";
        not_a_schema_version_fix() = "Use `schema: leyline/v0`.";
        kind_missing() = "The file has no `kind` field.";
        kind_missing_fix(kinds) = "Add `kind` with one of: {kinds}.";
        unknown_kind(kind) = "`kind` is `{kind}`, which schema v0 does not have.";
        wrong_kind(kind, expected, folder) = "The file is {kind}, but this place in the workspace holds {expected} ({folder}).";
        wrong_kind_fix(folder) = "Move the file to {folder} of its space, or correct `kind`.";
        object_not_read(detail) = "The object passed schema v0 but could not be read: {detail}.";
        object_not_read_fix() = "Report this as a bug in Leyline, with a copy of the file without private data.";

        // Fields that schema v0 does not know, or does not allow here.
        unknown_field(field, holder) = "`{field}` is not a field in schema v0 ({holder}).";
        secret_field_fix() = "Shared data never holds secret values. Remove it, and refer to the secret in a vault from `login.secret` instead.";
        command_field_fix() = "Workspace data cannot run anything. Remove it.";
        grant_field_fix() = "Workspace data cannot approve, trust or grant anything. Remove it.";
        unknown_field_fix() = "Check the spelling, or remove it. If a newer version of Leyline added it, update Leyline. The file is kept as it is and never rewritten.";
        field_not_allowed(field, holder) = "`{field}` is not allowed in {holder}.";
        field_not_allowed_here(field) = "`{field}` is not allowed here.";
        personal_login_fields_fix() = "A personal login has only `slot` and `method`, and each person maps the slot to their own account. To suggest one account for everyone, use `account: shared`.";
        shared_login_fields_fix() = "`slot` and `method` belong to personal logins. A shared login has `user`, `secret` and `key`.";
        key_only_ssh_fix() = "Only SSH can log in with a key. Remove `key`, or put this login on an `ssh` entry.";
        method_only_ssh_fix() = "Only SSH logins can name a method. Remove `method`.";
        account_in_login_fix() = "Account details belong inside `login`, for example `login: {account: shared, user: admin}`.";
        emergency_not_default_fix() = "Emergency access is set on one access entry, with its own login. It is never inherited, so it cannot be a default.";
        emergency_not_mcp_fix() = "Emergency access is not allowed on `mcp` entries. Remove `emergency`.";
        verified_not_discovered_fix() = "A discovered resource is not confirmed yet, so it has no `verified` date. Remove `verified`, and change `status` when a person has confirmed the resource.";
        web_defaults_fix() = "Web defaults hold only a route. Each panel keeps its own URL and login.";
        url_only_web_fix() = "Only `web` entries have a URL. Other protocols use `host` and `port`.";
        web_host_port_fix() = "A web entry is reached by its URL. Put the host and port in `url`.";
        connector_only_mcp_fix() = "Only `mcp` entries name a connector.";
        jump_only_jump_fix() = "Only a route with `type: jump` has `jump`.";
        profile_only_external_fix() = "Only an `external` route has `profile` and `expected`.";
        options_only_any_fix() = "Only an `any` route lists `options`.";
        undoes_only_undo_fix() = "Only an `undo` event names the event that it undoes.";
        tls_spki_not_ssh_fix() = "SSH entries expect SSH host key fingerprints, in `ssh`. TLS key hashes are for web and RDP entries.";
        ssh_not_web_fix() = "Web and RDP entries expect TLS key hashes, in `tls_spki`. SSH fingerprints are for SSH entries.";
        link_no_access_fix() = "A link is for information only and gives no access. Remove `access`.";
        move_or_remove_fix() = "Remove it, or move it to the object it belongs to.";
        remove_it_fix() = "Remove it.";

        // Required fields.
        missing_field(holder, field) = "{holder} needs `{field}`.";
        missing_field_because(holder, because, field) = "{holder} has `{because}`, so it also needs `{field}`.";
        missing_one_of(holder, fields) = "{holder} needs at least one of {fields}.";
        missing_one_of_fix() = "A shared login suggests one account: give its user name, a secret reference, a key reference, or more than one of them.";
        emergency_login_fix() = "Emergency access needs its own login. It is never inherited.";
        key_user_fix() = "A shared login with a key needs the user name that the key logs in as.";
        evidence_fix() = "A discovered resource needs at least one piece of evidence, with a date, a source and a finding.";
        changes_fix() = "Events of this type list what changed in `changes`, each with `field` and `from` or `to`.";
        undoes_fix() = "An `undo` event names the id of the event that it undoes.";
        url_fix() = "A web entry needs the URL of its panel.";
        connector_fix() = "An `mcp` entry names a connector, which each user approves locally.";
        jump_fix() = "A jump route names the SSH access entry to pass through, for example `jump: {resource: <id>, access: ssh}`.";
        profile_fix() = "An external route names a profile, which each user maps to a local check.";
        options_fix() = "An `any` route lists at least two other routes in `options`.";
        slot_fix() = "A personal login names a slot, which each person maps to their own account.";
        account_fix() = "A login says whose account it is: `account: personal` or `account: shared`.";
        id_fix() = "Add an id. Objects use a lowercase UUID; access entries use a short name such as `ssh`.";
        add_field_or_remove_fix(field, because) = "Add `{field}`, or remove `{because}`.";
        add_field_fix(field) = "Add `{field}`.";

        // Values.
        emergency_only_true() = "`emergency` can only be `true`.";
        emergency_only_true_fix() = "To make the entry an ordinary one, remove the field. Computers that have already seen it keep its limits.";
        result_only_plans(source) = "`result` is only for events from a plan, but this event has `source: {source}`.";
        result_only_plans_fix() = "Remove `result`. Leyline sets it for plans that it ran.";
        must_be(field, value) = "`{field}` must be `{value}`.";
        change_to_fix(value) = "Change the value to `{value}`.";
        identity_protocol(protocol) = "An expected identity is only for `ssh`, `web` and `rdp` entries, not `{protocol}`.";
        identity_protocol_fix() = "Remove `identity` from this entry.";
        agent_not_secret() = "An `ssh-agent` fingerprint is a key, not a secret.";
        agent_not_secret_fix() = "Move it to `key`.";
        vault_not_key(provider) = "`{provider}` cannot hold an SSH key. A vault item is never a key.";
        vault_not_key_fix() = "Use `ssh-agent` with the key's fingerprint, or `local` with a slot that each person maps to their own key.";
        method_not_list() = "`method` names one way to log in, never a list to try.";
        choose_one_of_fix(values) = "Choose one of: {values}.";
        value_not_allowed(field, value) = "`{field}` is `{value}`, which is not allowed here.";
        use_one_of_fix(values) = "Use one of: {values}.";
        value_not_simple(field, actual) = "`{field}` is {actual}, but values must be short text, a number, true or false, or a list of texts.";
        value_not_simple_fix() = "Keep values short. Full configuration never belongs in facts; use a note for longer text.";
        wrong_type(field, expected, actual) = "`{field}` must be {expected}, not {actual}.";
        wrong_type_fix() = "Change the value. Put text in quotes if YAML reads it as something else, for example \"7.10\".";
        identity_needs_https() = "A web entry with an expected identity must use HTTPS.";
        identity_needs_https_fix() = "Change the URL to https://, or remove `identity`.";
        wrong_form(field, form) = "`{field}` must be {form}.";
        entry_uuid_fix() = "KeePassXC shows an entry's UUID as 32 hex digits. Write it in lowercase, with a hyphen after the 8th, 12th, 16th and 20th digit. References use the UUID, never the title.";
        uuid_fix() = "References use ids, never names. Copy the id of the object you mean.";
        slug_fix() = "Use a short name such as `lab` or `admin`. Paths and other local details stay on each computer.";
        host_fix() = "Keep only the host name or address.";
        user_fix() = "Keep only the user name.";
        ssh_fingerprint_fix() = "Copy the fingerprint as `ssh-keygen -l` shows it.";
        spki_hash_fix() = "Copy the hash of the certificate's public key.";
        wireguard_key_fix() = "Peers are listed by public key, never by name. Private and preshared keys never belong here.";
        url_form_fix() = "Remove any user name or password from the URL. The login belongs in `login`.";
        task_link_fix() = "Remove the part from ? or #. Tokens never belong in the workspace.";
        cidr_form_fix() = "Write the range as address/prefix.";
        change_field_fix() = "Events record changes to these fields only.";
        mac_fix() = "Write it in lowercase, with colons.";
        compare_examples_fix() = "Compare it with the examples in the data model.";
        not_a_date(field) = "`{field}` is not a date in the form YYYY-MM-DD.";
        not_a_date_fix() = "Write the date in quotes, for example \"2026-12-01\".";
        value_empty(field) = "`{field}` is empty.";
        add_value_fix() = "Add a value, or remove the field.";
        add_item_fix() = "Add at least one item, or remove the field.";
        too_long(field, max) = "`{field}` is longer than {max} characters.";
        too_long_fix() = "Shorten it. Longer text belongs in a note.";
        at_least(field, min) = "`{field}` must be at least {min}.";
        at_most(field, max) = "`{field}` must be at most {max}.";
        change_value_fix() = "Change the value.";
        too_few_items(field, min) = "`{field}` needs at least {min} items.";
        any_two_routes_fix() = "An `any` route chooses between at least two routes. With one, use that route directly.";
        add_items_fix() = "Add the missing items.";
        too_many_items(field, max) = "`{field}` has more than {max} items.";
        too_many_items_fix() = "Keep only what is needed. Longer content belongs in a note.";
        repeated_value(field) = "`{field}` lists the same value more than once.";
        repeated_value_fix() = "Remove the repeated value.";
        invalid_name(name, holder) = "`{name}` is not a valid name in `{holder}`.";
        invalid_name_fix() = "Names are lowercase letters, digits and hyphens, for example `memory-mib`.";
        ambiguous(holder) = "{holder} matches more than one form, so its meaning is unclear.";
        ambiguous_fix() = "Remove the fields that make it ambiguous.";
        no_form(holder) = "{holder} does not match any form that schema v0 allows.";
        duplicate_access_id(id) = "Two access entries are called `{id}`.";
        duplicate_access_id_fix() = "Give each access entry of a resource its own id.";
        facts_intended_overlap(name) = "`{name}` is in both `facts` and `intended`.";
        facts_intended_overlap_fix() = "Keep it in `facts` if it says what the resource is, or in `intended` if it says how the resource should be.";
        invalid_cidr(value, reason) = "`cidr` is `{value}`, which is not a valid range: {reason}";
        invalid_cidr_fix() = "Write the network address and the prefix length, for example 192.0.2.0/24.";

        // The workspace as a whole.
        same_id_once(id) = "Another file has the same id, {id}.";
        same_id(count, id) = "{count} other files have the same id, {id}.";
        same_id_fix() = "Each object needs its own id. If one file is a copy, for example a sync conflict copy, merge the two and delete the copy; otherwise give one of them a new UUID.";
        missing_reference(field, id) = "`{field}` names {id}, but no object in this workspace has that id.";
        missing_reference_fix(kind) = "Check the id, or add the missing {kind}. References use ids, never names.";
        wrong_reference_kind(field, target, actual, wanted) = "`{field}` names {target}, which is {actual}, not {wanted}.";
        wrong_reference_kind_fix(wanted) = "Use the id of {wanted}.";
        not_in_named_space(field, target) = "`{field}` names {target}, which is not in the space that the entry names.";
        not_in_named_space_fix() = "Give the id of the space that holds it, or correct the id.";
        outside_space(field, target, place) = "`{field}` names {target}, which is in {place}. It must be in the same space.";
        outside_space_fix() = "Spaces stay separate. To show a relation to a resource in another space, use `links`; to reach it through a jump host there, use a jump route that names its `space`.";
        same_space_reference(field) = "`{field}` names this object's own space.";
        same_space_reference_fix() = "Within a space, a jump route names only the resource, and a resource uses `parent` instead of a link. Remove `space`, or name a different space.";
        nested_any_route(field, route) = "`{field}` names another `any` route, `{route}`.";
        nested_any_route_fix() = "List the routes of that `any` route here directly. An `any` route cannot contain another one.";
        unknown_access(resource, access) = "`{resource}` has no access entry `{access}`.";
        add_ssh_entry_fix() = "Add an `ssh` access entry to the jump host, and name it here.";
        use_ssh_entry_fix(entries) = "Use one of its SSH entries: {entries}.";
        jump_access_not_ssh(access, resource) = "The access entry `{access}` of `{resource}` is not SSH, so it cannot be a jump.";
        jump_access_not_ssh_fix() = "Name an `ssh` access entry of the jump host.";
        extends_not_shared() = "`extends` names a procedure of a space. A procedure can extend only a shared procedure.";
        extends_not_shared_fix() = "Name a procedure from the top-level procedures/ folder, or move the procedure that is extended there.";
        kerberos_no_host(access) = "Access entry `{access}` logs in with Kerberos, but has no host name.";
        kerberos_no_host_from_location(access) = "Access entry `{access}` logs in with Kerberos, but has no host name (the login comes from the location defaults).";
        kerberos_no_host_from_space(access) = "Access entry `{access}` logs in with Kerberos, but has no host name (the login comes from the space defaults).";
        kerberos_ip(access, host) = "Access entry `{access}` logs in with Kerberos, but connects to {host}, an IP address. Kerberos needs a host name.";
        kerberos_ip_from_location(access, host) = "Access entry `{access}` logs in with Kerberos, but connects to {host}, an IP address (the login comes from the location defaults). Kerberos needs a host name.";
        kerberos_ip_from_space(access, host) = "Access entry `{access}` logs in with Kerberos, but connects to {host}, an IP address (the login comes from the space defaults). Kerberos needs a host name.";
        kerberos_fix() = "Set `host` on the access entry, or `address` on the resource, to the host name that the Kerberos service uses.";
        parent_cycle(names) = "Parents form a loop: {names}.";
        parent_cycle_fix() = "A resource cannot be its own parent, directly or through others. Remove one `parent`.";
        extends_cycle(names) = "Procedures that extend each other form a loop: {names}.";
        extends_cycle_fix() = "A procedure cannot extend itself, directly or through others. Remove one `extends`.";
        route_cycle(names) = "Routes form a loop: {names}.";
        route_cycle_fix() = "A jump route cannot need itself to reach its jump host, and an `any` route cannot lead back to itself. Give the jump host's SSH entry a route that does not lead back here.";

        // `.leyline` files. What is wrong inside a refused file stays in
        // English (`untranslated`); how to fix it is translated.
        archive_too_large(limit) = "The file is larger than {limit} MiB, so it was not opened.";
        archive_age_encrypted() = "This file uses encryption that this version of Leyline cannot read.";
        archive_read_failed(detail) = "The archive could not be read: {detail}.";
        archive_read_failed_fix() = "Open the file again.";
        archive_path_too_long() = "A path is longer than a ZIP archive can store.";
        archive_path_too_long_fix() = "Use a shorter name.";
        archive_size_fix() = "Check that this is a Leyline file. A workspace this large can be kept as a folder or a git repository instead.";
        archive_ratio_fix() = "Workspace files compress far less than this. The file may be a ZIP bomb; do not open it with other tools either.";
        archive_unsafe_fix() = "A Leyline file holds only plain files with relative names. It may have been made to write outside a folder when unpacked; do not unpack it with other tools.";
        archive_name_not_utf8_fix() = "Make the file again with a tool that writes UTF-8 names, or let Leyline convert the folder.";
        archive_duplicate_name_fix() = "Each name must be unique, even when case and Unicode form are ignored. Rename one of them in the folder it was made from, and make the file again.";
        archive_encrypted_fix() = "Leyline files are not encrypted. Make the file again without a password.";
        archive_age_encrypted_fix() = "Update Leyline, or open a copy that is not encrypted.";
        archive_unsupported_fix() = "Make the file again with Leyline, or with a ZIP tool that uses only deflate or no compression, in one file.";
        archive_damaged_fix() = "The file is damaged, or it is not a Leyline file. Open a backup copy, or make the file again from the workspace.";
    }
}

/// Parts of sentences.
pub mod phrase {
    use super::{Phrase, Template};

    phrases! {
        // The end of a list of choices: "a, b or c".
        list_or(rest, last) = "{rest} or {last}";

        // Kinds of object, alone and with an article.
        workspace() = "workspace";
        space() = "space";
        location() = "location";
        network() = "network";
        route() = "route";
        resource() = "resource";
        procedure() = "procedure";
        event() = "event";
        a_workspace() = "a workspace";
        a_space() = "a space";
        a_location() = "a location";
        a_network() = "a network";
        a_route() = "a route";
        a_resource() = "a resource";
        a_procedure() = "a procedure";
        an_event() = "an event";
        an_object() = "an object";

        // The object or part of it that a problem is about.
        this_workspace() = "this workspace";
        this_space() = "this space";
        this_location() = "this location";
        this_network() = "this network";
        this_route() = "this route";
        this_resource() = "this resource";
        this_procedure() = "this procedure";
        this_event() = "this event";
        access_entry(id) = "access entry `{id}`";
        field(path) = "`{path}`";
        login_of_entry(id) = "the login of access entry `{id}`";
        login_of_field(path) = "the login of `{path}`";
        identity_of_entry(id) = "the identity of access entry `{id}`";
        identity_of_field(path) = "the identity of `{path}`";
        secret_reference() = "the secret reference";
        key_reference() = "the key reference";
        protocol_defaults(protocol) = "the `{protocol}` defaults";
        login_in_defaults(protocol) = "the login in the `{protocol}` defaults";
        the_link() = "the link";
        the_evidence() = "the evidence";
        the_change() = "the change";

        // Another object, named in a problem.
        named_object(name, path) = "`{name}` ({path})";
        object_at(path) = "{path}";
        no_space() = "no space";
        space_folder(folder) = "space folder `{folder}`";

        // Types of value.
        empty() = "empty";
        true_or_false() = "true or false";
        a_number() = "a number";
        a_whole_number() = "a whole number";
        text() = "text";
        a_list() = "a list";
        a_mapping() = "a mapping";
        another_type() = "another type";

        // The forms that a value must have.
        lowercase_uuid() = "a lowercase UUID, such as 11111111-1111-4111-8111-111111111111";
        slug() = "a short name of lowercase letters, digits and hyphens";
        host_form() = "a host name or IP address that does not start with a hyphen";
        user_form() = "a user name without spaces that does not start with a hyphen";
        ssh_fingerprint() = "an SSH key fingerprint: SHA256: followed by 43 characters of base64";
        spki_hash() = "a TLS public key hash: sha256/ followed by 44 characters of base64";
        wireguard_key() = "a WireGuard public key: 44 characters of base64 ending in =";
        http_url() = "an http or https URL with no user name or password";
        task_link() = "an https link without a login, query or fragment";
        address_range() = "an address range such as 192.0.2.0/24";
        change_field() = "`version`, `model`, `serial`, `macs`, `facts.<name>` or `intended.<name>`";
        mac_address() = "a lowercase MAC address with colons, such as 00:00:5e:00:53:01";
        schema_form() = "in the form that schema v0 gives";

        // Why a network range is not valid.
        no_prefix_length() = "it has no prefix length.";
        address_not_ip() = "the address is not a valid IP address.";
        prefix_not_number() = "the prefix length is not a number.";
        prefix_too_long(bits) = "the prefix length is more than {bits}.";
        host_bits_set() = "the address has bits set after the prefix; use the network address.";
    }
}

impl crate::model::Kind {
    /// The kind's name, as in "add the missing resource".
    pub(crate) fn phrase(self) -> Phrase {
        use crate::model::Kind;
        match self {
            Kind::Workspace => phrase::workspace(),
            Kind::Space => phrase::space(),
            Kind::Location => phrase::location(),
            Kind::Network => phrase::network(),
            Kind::Route => phrase::route(),
            Kind::Resource => phrase::resource(),
            Kind::Procedure => phrase::procedure(),
            Kind::Event => phrase::event(),
        }
    }

    /// The kind with an article, as in "it is a resource".
    pub(crate) fn with_article(self) -> Phrase {
        use crate::model::Kind;
        match self {
            Kind::Workspace => phrase::a_workspace(),
            Kind::Space => phrase::a_space(),
            Kind::Location => phrase::a_location(),
            Kind::Network => phrase::a_network(),
            Kind::Route => phrase::a_route(),
            Kind::Resource => phrase::a_resource(),
            Kind::Procedure => phrase::a_procedure(),
            Kind::Event => phrase::an_event(),
        }
    }

    /// "this resource", for the object as a whole.
    pub(crate) fn this(self) -> Phrase {
        use crate::model::Kind;
        match self {
            Kind::Workspace => phrase::this_workspace(),
            Kind::Space => phrase::this_space(),
            Kind::Location => phrase::this_location(),
            Kind::Network => phrase::this_network(),
            Kind::Route => phrase::this_route(),
            Kind::Resource => phrase::this_resource(),
            Kind::Procedure => phrase::this_procedure(),
            Kind::Event => phrase::this_event(),
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::collections::BTreeSet;

    /// An argument that the template does not name would never be shown,
    /// and a name without an argument would be shown as it is.
    #[test]
    fn every_template_names_exactly_its_arguments() {
        for template in all_templates() {
            let found = placeholders(template.english);
            let unique: BTreeSet<&str> = found.iter().copied().collect();
            assert_eq!(
                unique.len(),
                found.len(),
                "{} repeats an argument",
                template.id
            );
            let given: BTreeSet<&str> = template.args.iter().copied().collect();
            assert_eq!(unique, given, "{}", template.id);
        }
    }

    #[test]
    fn ids_are_unique_and_texts_are_not_empty() {
        let mut seen = BTreeSet::new();
        for template in all_templates() {
            assert!(seen.insert(template.id), "duplicate id {}", template.id);
            assert!(!template.english.trim().is_empty(), "{}", template.id);
            assert!(
                template
                    .id
                    .bytes()
                    .all(|b| b.is_ascii_lowercase() || b.is_ascii_digit() || b == b'_'),
                "{}",
                template.id
            );
        }
    }

    #[test]
    fn english_fills_arguments_and_keeps_other_braces() {
        let text = text::missing_field(phrase::login_of_entry("ssh"), "account");
        assert_eq!(
            text.english(),
            "The login of access entry `ssh` needs `account`."
        );
        assert_eq!(
            text::account_in_login_fix().english(),
            "Account details belong inside `login`, for example `login: {account: shared, user: admin}`."
        );
        let list = text::wrong_type(
            "port",
            Arg::Phrases(vec![phrase::a_whole_number(), phrase::text()], Join::Or),
            phrase::a_list(),
        );
        assert_eq!(
            list.english(),
            "`port` must be a whole number or text, not a list."
        );
        let values = text::use_one_of_fix(Arg::values(["ssh", "web", "rdp"], Join::List));
        assert_eq!(values.english(), "Use one of: `ssh`, `web`, `rdp`.");
        let path = text::route_cycle(Arg::values(["a", "b", "a"], Join::Path));
        assert_eq!(path.english(), "Routes form a loop: `a` → `b` → `a`.");
        assert_eq!(
            text::too_many_files(10_000u64).english().split(' ').nth(5),
            Some("10000")
        );
    }
}
