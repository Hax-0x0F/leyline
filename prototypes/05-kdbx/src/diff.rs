//! Two independent views of a database, flattened to `key -> value`.
//! A: `keepassxc-cli export`, decoded by KeePassXC. For KDBX4 it leaves out
//!    attachment contents, and every `Ref` is 0, so `Ref` is ignored here.
//!    View B and `T::attachments_ok` cover attachments.
//! B: the keepass-rs model as JSON, with the KDF, cipher and format version.
//!    The JSON leaves out the protected flags, so they are added.
//!
//! A key is a list of parts, not a joined string. A name that contains `/`
//! therefore cannot look like another place. In view A, a part that comes from
//! the data starts with `=`, which no XML name does.
use crate::{PW, key, kx::Kx, open};
use keepass::Database;
use roxmltree::Node;
use serde_json::Value;
use std::collections::BTreeMap;
use std::fmt;
use std::path::Path;
use std::time::{SystemTime, UNIX_EPOCH};
use uuid::Uuid;

pub const SLUG: &str = "KPXC_RANDOM_SLUG";
pub const MODIFIED: &str = "_LAST_MODIFIED";

pub type Key = Vec<String>;
pub type Map = BTreeMap<Key, String>;

pub struct Views {
    pub a: Map,
    pub b: Map,
    /// What the file stores, read from its XML without a data model. Only used
    /// to check view B.
    pub stored: Map,
    /// When reading started and ended, in Unix seconds.
    start: i64,
    end: i64,
}

pub fn now() -> i64 {
    let t = SystemTime::now().duration_since(UNIX_EPOCH).unwrap();
    t.as_secs() as i64
}

pub fn to_key(parts: &[&str]) -> Key {
    parts.iter().map(|p| p.to_string()).collect()
}

fn parts(key: &Key) -> Vec<&str> {
    key.iter().map(String::as_str).collect()
}

/// Stops if two values have the same key, because one would hide the other.
fn put(out: &mut Map, key: Key, value: String) {
    let shown = key.join("/");
    assert!(
        out.insert(key, value).is_none(),
        "two values at one place: {shown}"
    );
}

pub fn views(kx: &Kx, db: &Path) -> Views {
    let start = now();
    let xml = kx.must(&["export", "-q", db.to_str().unwrap()], &format!("{PW}\n"));
    let end = now();
    let mut a = xml_map(&xml);
    // KeePassXC sets this value when it reads a file, so two exports of the same
    // bytes differ. Only the value is left out, only in these places, and only
    // if it is the time of this export. `covers` checks that view B has what is
    // stored.
    for (k, v) in a.iter_mut() {
        if modified_in_a(k) && text_date(v).is_some_and(|t| (start..=end).contains(&t)) {
            *v = "(time of reading)".into();
        }
    }

    let model = open(db).unwrap();
    let mut b = Map::new();
    json(&serde_json::to_value(&model).unwrap(), &[], &mut b);
    let mut flag = |key: &[&str], on: bool| {
        let key = [&["protected"], key].concat();
        put(&mut b, to_key(&key), on.to_string());
    };
    for e in model.iter_all_entries() {
        let id = e.id().uuid().to_string();
        for (name, v) in &e.fields {
            flag(&["entries", &id, "fields", name], v.is_protected());
        }
        let old = e.history.iter().flat_map(|h| h.get_entries());
        for (i, h) in old.enumerate() {
            for (name, v) in &h.fields {
                let i = i.to_string();
                let place = ["entries", &id, "history", "entries", &i, "fields", name];
                flag(&place, v.is_protected());
            }
        }
    }
    for f in model.iter_all_attachments() {
        flag(
            &["attachments", &f.id().id().to_string()],
            f.data.is_protected(),
        );
    }
    // keepass-rs reads both AES-KDF ids as the same KDF, so compare the raw id
    // (KDBX4 only: "$UUID", a 4-byte length, then 16 bytes).
    let raw = std::fs::read(db).unwrap();
    let kdf = raw
        .windows(5)
        .position(|w| w == b"$UUID")
        .map(|i| Uuid::from_slice(&raw[i + 9..i + 25]).unwrap());
    put(&mut b, to_key(&["header", "kdf"]), format!("{kdf:?}"));

    let inner = Database::get_xml(&mut raw.as_slice(), key()).unwrap();
    let stored = xml_map(&String::from_utf8(inner).unwrap());
    let v = Views {
        a,
        b,
        stored,
        start,
        end,
    };
    assert!(
        v.covers(),
        "view B does not have every stored {MODIFIED} value"
    );
    v
}

impl Views {
    /// View B has exactly the `_LAST_MODIFIED` values that the file stores, at
    /// the same places. View A cannot show them.
    pub fn covers(&self) -> bool {
        let stored: Map = self
            .stored
            .iter()
            .filter(|(k, _)| {
                let item = |w: &[String]| w[0] == "Item" && w[1] == format!("={MODIFIED}");
                k.windows(2).any(item) && k.last().unwrap() == "Value"
            })
            .map(|(k, v)| (k.clone(), v.clone()))
            .collect();
        let found: Map = self
            .b
            .iter()
            .filter_map(|(k, v)| Some((modified_in_b(k)?, unquote(v)?)))
            .collect();
        stored == found
    }
}

fn xml_map(xml: &str) -> Map {
    let doc = roxmltree::Document::parse(xml).unwrap();
    let mut out = Map::new();
    walk(doc.root_element(), &[], &mut out);
    out
}

/// All the text directly in an element. `Node::text` returns only the first part.
fn text(n: Node) -> String {
    let parts = n.children().filter(Node::is_text);
    parts.filter_map(|t| t.text()).collect()
}

fn child_text(n: Node, tag: &str) -> Option<String> {
    n.children().find(|c| c.has_tag_name(tag)).map(text)
}

fn walk(n: Node, at: &[String], out: &mut Map) {
    let mut seen = BTreeMap::<Key, usize>::new();
    let mut order = Vec::new();
    for c in n.children().filter(Node::is_element) {
        let tag = c.tag_name().name();
        let in_history = n.has_tag_name("History");
        let id = if in_history {
            None
        } else {
            child_text(c, "UUID").or_else(|| child_text(c, "Key"))
        };
        let mut name = vec![tag.to_string()];
        name.extend(id.map(|id| format!("={id}")));
        let i = seen.entry(name.clone()).or_default();
        *i += 1;
        if *i > 1 {
            name.push(format!("#{i}"));
        }
        let mut k = [at, &name].concat();
        let sub = |k: &Key, part: String| [k.as_slice(), &[part]].concat();
        if !in_history && (tag == "Group" || tag == "Entry") {
            order.push(name.concat());
            // A key that does not depend on the position shows a move as one change.
            k = name;
            put(out, sub(&k, "@parent".into()), at.join("/"));
        }
        for attr in c.attributes().filter(|attr| attr.name() != "Ref") {
            put(
                out,
                sub(&k, format!("@{}", attr.name())),
                attr.value().into(),
            );
        }
        if c.children().any(|g| g.is_element()) {
            walk(c, &k, out);
        } else {
            put(out, k, text(c));
        }
    }
    if !order.is_empty() {
        put(out, [at, &["@order".to_string()]].concat(), order.join(" "));
    }
}

fn json(v: &Value, at: &[String], out: &mut Map) {
    let key = at.to_vec();
    let sub = |part: &str| [at, &[part.to_string()]].concat();
    let here = parts(&key);
    match v {
        // keepass-rs reads a custom data value as base64 if it can. KeePassXC's
        // slug can be either kind, so turn it back into the same stored text.
        // keepass-rs accepts only one base64 form for the same bytes.
        Value::Object(m) if custom_value(&here) && m.len() == 1 => {
            let value = match (m.get("String"), m.get("Binary")) {
                (Some(Value::String(s)), None) => s.clone(),
                (None, Some(Value::Array(l))) => {
                    let bytes = l.iter().map(|n| u8::try_from(n.as_u64().unwrap()).unwrap());
                    base64(&bytes.collect::<Vec<u8>>())
                }
                _ => panic!("unknown custom data value at {}", key.join("/")),
            };
            put(out, key, Value::String(value).to_string());
        }
        // The top-level maps are only empty when they have no members to compare.
        Value::Object(m) if m.is_empty() && at.len() > 1 => put(out, key, "{}".into()),
        Value::Object(m) => m.iter().for_each(|(k, v)| json(v, &sub(k), out)),
        Value::Array(l) if l.iter().any(Value::is_object) => l
            .iter()
            .enumerate()
            .for_each(|(i, v)| json(v, &sub(&i.to_string()), out)),
        Value::Array(l) => {
            let mut l: Vec<String> = l.iter().map(Value::to_string).collect();
            // Back references are sets, so they have no order.
            if matches!(
                here[..],
                ["attachments" | "custom_icons", _, "entries" | "groups"]
            ) {
                l.sort();
            }
            put(out, key, l.join(" "));
        }
        v => put(out, key, v.to_string()),
    }
}

fn unquote(v: &str) -> Option<String> {
    serde_json::from_str(v).ok()
}

// ---- KeePassXC's own fields ----
//
// The rules come from the KeePassXC 2.8.0 source, and test N0 checks them
// against a real save. A rule allows only a change of value, from one valid
// value to another. KeePassXC never removes these fields while other custom
// data is there. It can add missing ones, but the fixtures are already saved by
// KeePassXC, so an added field counts as a real change.

/// A place whose custom data KeePassXC keeps, in view B, as its place in view A.
fn place_in_b(place: &[&str]) -> Option<Key> {
    let id = |u: &str| Some(format!("={}", b64(&u.parse().ok()?)));
    Some(match place {
        ["meta"] => to_key(&["Meta"]),
        ["groups", u] => to_key(&["Group", &id(u)?]),
        ["entries", u] => to_key(&["Entry", &id(u)?]),
        ["entries", u, "history", "entries", "0"] => {
            to_key(&["Entry", &id(u)?, "History", "Entry"])
        }
        ["entries", u, "history", "entries", i] => {
            let n = format!("#{}", i.parse::<usize>().ok()? + 1);
            to_key(&["Entry", &id(u)?, "History", "Entry", &n])
        }
        _ => return None,
    })
}

fn custom_value(k: &[&str]) -> bool {
    matches!(k, [place @ .., "custom_data", _, "value"] if place_in_b(place).is_some())
}

/// The key in view A for a stored `_LAST_MODIFIED` value in view B.
fn modified_in_b(k: &Key) -> Option<Key> {
    match parts(k)[..] {
        [ref place @ .., "custom_data", MODIFIED, "value"] => {
            let tail = to_key(&["CustomData", "Item", &format!("={MODIFIED}"), "Value"]);
            Some([place_in_b(place)?, tail].concat())
        }
        _ => None,
    }
}

/// The places where KeePassXC sets `_LAST_MODIFIED` while reading: the custom
/// data of the database, a group, an entry and a history item
/// (`CustomData::set`, called by `KdbxXmlReader::parseCustomDataItem`).
fn modified_in_a(k: &Key) -> bool {
    let k = parts(k);
    let [place @ .., "CustomData", "Item", "=_LAST_MODIFIED", "Value"] = &k[..] else {
        return false;
    };
    match place {
        ["Meta"] => true,
        ["Group" | "Entry", id] | ["Entry", id, "History", "Entry"] => id.starts_with('='),
        ["Entry", id, "History", "Entry", n] => id.starts_with('=') && n.starts_with('#'),
        _ => false,
    }
}

/// `Database::saveAs`: 64 to 511 random bytes as lower-case hex.
/// `randomUIntRange(64, 512)` leaves out its upper limit.
fn slug(v: &str) -> bool {
    let hex = |c: u8| matches!(c, b'0'..=b'9' | b'a'..=b'f');
    v.len() % 2 == 0 && (128..=1022).contains(&v.len()) && v.bytes().all(hex)
}

/// True only for a change that KeePassXC itself makes. `window` is the time
/// between the two views, in which every save by KeePassXC happened.
fn own(c: &Change, window: &std::ops::RangeInclusive<i64>) -> bool {
    let (Some(old), Some(new)) = (&c.old, &c.new) else {
        return false;
    };
    let in_window = |read: fn(&str) -> Option<i64>, old: &str, new: &str| {
        read(old).is_some() && read(new).is_some_and(|t| window.contains(&t))
    };
    let k = parts(&c.key);
    if c.view == 'A' {
        return match k[..] {
            ["Meta", "CustomData", "Item", "=KPXC_RANDOM_SLUG", "Value"] => slug(old) && slug(new),
            // `KdbxXmlWriter` writes it only in 4.1, as base64.
            [
                "Meta",
                "CustomData",
                "Item",
                "=KPXC_RANDOM_SLUG",
                "LastModificationTime",
            ] => in_window(binary_date, old, new),
            _ => false,
        };
    }
    let (Some(old), Some(new)) = (unquote(old), unquote(new)) else {
        return false;
    };
    match k[..] {
        ["meta", "custom_data", SLUG, "value"] => slug(&old) && slug(&new),
        ["meta", "custom_data", SLUG, "last_modification_time"] => in_window(iso_date, &old, &new),
        _ => modified_in_b(&c.key).is_some() && in_window(text_date, &old, &new),
    }
}

// ---- Dates ----

const MONTHS: [&str; 12] = [
    "Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec",
];

/// Unix seconds. It accepts invalid dates, so callers format the result again
/// and compare it with the text.
fn seconds(y: i64, m: i64, d: i64, time: &str) -> Option<i64> {
    let hms: Vec<i64> = time
        .split(':')
        .map(|n| n.parse().ok())
        .collect::<Option<_>>()?;
    let [h, min, s] = hms[..] else { return None };
    if !((1..=9999).contains(&y) && (1..=12).contains(&m) && (1..=31).contains(&d)) {
        return None;
    }
    if !((0..24).contains(&h) && (0..60).contains(&min) && (0..60).contains(&s)) {
        return None;
    }
    // Days since 1970-01-01, with years that start in March.
    let (y, m) = if m > 2 { (y, m - 3) } else { (y - 1, m + 9) };
    let days = 365 * y + y / 4 - y / 100 + y / 400 + (153 * m + 2) / 5 + d - 719_469;
    Some(((days * 24 + h) * 60 + min) * 60 + s)
}

/// Year, month, day, day of the week (Sunday is 0) and the time.
fn civil(t: i64) -> (i64, i64, i64, usize, String) {
    let (days, s) = (t.div_euclid(86400), t.rem_euclid(86400));
    let week = (days + 4).rem_euclid(7) as usize;
    let year_of = |y: i64| seconds(y, 1, 1, "0:0:0").unwrap() / 86400;
    let mut y = 1970 + days / 366;
    while year_of(y + 1) <= days {
        y += 1;
    }
    let month_of = |m: i64| seconds(y, m, 1, "0:0:0").unwrap() / 86400;
    let m = (1..=12).rev().find(|m| month_of(*m) <= days).unwrap();
    let time = format!("{:02}:{:02}:{:02}", s / 3600, s / 60 % 60, s % 60);
    (y, m, days - month_of(m) + 1, week, time)
}

/// How KeePassXC writes `_LAST_MODIFIED` (`QDateTime::toString()` in UTC),
/// for example `Tue Dec 1 21:10:44 2026 GMT`.
pub fn show_text_date(t: i64) -> String {
    const DAYS: [&str; 7] = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"];
    let (y, m, d, week, time) = civil(t);
    format!(
        "{} {} {d} {time} {y} GMT",
        DAYS[week],
        MONTHS[m as usize - 1]
    )
}

pub fn show_iso_date(t: i64) -> String {
    let (y, m, d, _, time) = civil(t);
    format!("{y:04}-{m:02}-{d:02}T{time}")
}

/// Dates before 1970 are refused: KeePassXC does not write them here.
fn exact(t: i64, v: &str, show: fn(i64) -> String) -> Option<i64> {
    (t >= 0 && show(t) == v).then_some(t)
}

fn text_date(v: &str) -> Option<i64> {
    let [_, month, d, time, y, "GMT"] = v.split(' ').collect::<Vec<_>>()[..] else {
        return None;
    };
    let m = MONTHS.iter().position(|m| *m == month)? as i64 + 1;
    let t = seconds(y.parse().ok()?, m, d.parse().ok()?, time)?;
    exact(t, v, show_text_date)
}

fn iso_date(v: &str) -> Option<i64> {
    let (date, time) = v.split_once('T')?;
    let [y, m, d] = date.split('-').collect::<Vec<_>>()[..] else {
        return None;
    };
    let t = seconds(y.parse().ok()?, m.parse().ok()?, d.parse().ok()?, time)?;
    exact(t, v, show_iso_date)
}

/// KDBX4: base64 of the seconds since 0001-01-01, as 8 bytes.
fn binary_date(v: &str) -> Option<i64> {
    let show = |t: i64| base64(&(t + 62_135_596_800).to_le_bytes());
    let digits = v.strip_suffix('=').filter(|v| v.len() == 11)?.bytes();
    let mut n = 0u128;
    for c in digits {
        n = n << 6 | B64.iter().position(|b| *b == c)? as u128;
    }
    // 11 digits are 66 bits: the 8 bytes and 2 unused bits.
    let t = ((n >> 2) as u64).swap_bytes() as i64;
    let t = t.checked_sub(62_135_596_800)?;
    (t >= 0 && show(t) == v).then_some(t)
}

// ---- Comparison ----

/// What a method says it added. Only this object, and its place in one list of
/// children, is left out.
#[derive(Clone, Copy)]
pub enum Added {
    Entry(Uuid),
    Group(Uuid),
}

#[derive(Clone)]
pub struct Change {
    pub view: char,
    pub key: Key,
    pub old: Option<String>,
    pub new: Option<String>,
}

impl fmt::Display for Change {
    /// Long values are cut here only. The comparison uses whole values.
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        let show = |v: &Option<String>| {
            v.as_ref().map_or("absent".into(), |v| {
                format!("{:?}", v.chars().take(40).collect::<String>())
            })
        };
        let (old, new) = (show(&self.old), show(&self.new));
        write!(f, "{} {}: {old} -> {new}", self.view, self.key.join("/"))
    }
}

pub fn lines(list: &[Change]) -> String {
    let list: Vec<String> = list.iter().map(Change::to_string).collect();
    list.join("\n")
}

pub struct Changes {
    pub real: Vec<Change>,
    /// Changes to KeePassXC's own fields that `own` allows. They are listed
    /// apart, never hidden.
    pub own: Vec<Change>,
}

impl Changes {
    /// For steps in which KeePassXC saves the file.
    pub fn only_keepassxc(&self) -> bool {
        self.real.is_empty()
    }

    /// For steps in which it does not, so its own fields must not change either.
    pub fn none(&self) -> bool {
        self.real.is_empty() && self.own.is_empty()
    }

    pub fn all(&self) -> Vec<Change> {
        [&self.real[..], &self.own].concat()
    }
}

/// Removes `added` from a view. Also returns how often it was the object
/// itself (0 or 1) and how often a list of children had it.
fn without(m: &Map, view: char, added: Option<Added>) -> (Map, usize, usize) {
    let Some(added) = added else {
        return (m.clone(), 0, 0);
    };
    let (tag, map, u) = match added {
        Added::Entry(u) => ("Entry", "entries", u),
        Added::Group(u) => ("Group", "groups", u),
    };
    let (id, xml_id) = (u.to_string(), format!("={}", b64(&u)));
    let word = if view == 'A' {
        format!("{tag}{xml_id}")
    } else {
        Value::String(id.clone()).to_string()
    };
    let (mut out, mut object, mut listed) = (Map::new(), 0, 0);
    for (key, v) in m {
        let k = parts(key);
        let (inside, list) = if view == 'A' {
            (
                matches!(k[..], [t, i, ..] if t == tag && i == xml_id),
                k.last() == Some(&"@order"),
            )
        } else {
            (
                matches!(k[..], [t, i, ..] | ["protected", t, i, ..] if t == map && i == id),
                matches!(k[..], ["groups", _, t] if t == map),
            )
        };
        if inside {
            object = 1;
            continue;
        }
        let mut v = v.clone();
        if list {
            let words: Vec<&str> = v.split(' ').collect();
            let kept: Vec<&str> = words.iter().copied().filter(|w| *w != word).collect();
            listed += words.len() - kept.len();
            // Without the added object, view A has no list here at all.
            if view == 'A' && kept.is_empty() {
                continue;
            }
            v = kept.join(" ");
        }
        out.insert(key.clone(), v);
    }
    (out, object, listed)
}

/// All changes except the object `added`. That object must be new, and must be
/// in exactly one group. Otherwise this is a real change too, because the
/// comparison would ignore an existing object.
pub fn changes(before: &Views, after: &Views, added: Option<Added>) -> Changes {
    let window = before.end..=after.start;
    let mut out = Changes {
        real: Vec::new(),
        own: Vec::new(),
    };
    for (view, x, y) in [('A', &before.a, &after.a), ('B', &before.b, &after.b)] {
        let (x, old_object, old_listed) = without(x, view, added);
        let (y, new_object, new_listed) = without(y, view, added);
        let count = |object, listed| Some(format!("objects: {object}, lists: {listed}"));
        let found = [old_object, old_listed, new_object, new_listed];
        if added.is_some() && found != [0, 0, 1, 1] {
            out.real.push(Change {
                view,
                key: to_key(&["(added object)"]),
                old: count(old_object, old_listed),
                new: count(new_object, new_listed),
            });
        }
        let mut keys: Vec<_> = x.keys().chain(y.keys()).collect();
        keys.sort();
        keys.dedup();
        for k in keys.into_iter().filter(|k| x.get(*k) != y.get(*k)) {
            let change = Change {
                view,
                key: k.clone(),
                old: x.get(k).cloned(),
                new: y.get(k).cloned(),
            };
            if own(&change, &window) {
                out.own.push(change)
            } else {
                out.real.push(change)
            }
        }
    }
    out
}

/// The UUIDs of all entries that are not history items, from view B.
pub fn entry_ids(v: &Views) -> Vec<Uuid> {
    let id = |k: &Key| match parts(k)[..] {
        ["entries", id, "id"] => Some(id.parse().unwrap()),
        _ => None,
    };
    v.b.keys().filter_map(id).collect()
}

const B64: &[u8; 64] = b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";

/// Base64 of a UUID, as in the XML.
pub fn b64(u: &Uuid) -> String {
    base64(u.as_bytes())
}

fn base64(bytes: &[u8]) -> String {
    let mut s = String::new();
    for c in bytes.chunks(3) {
        let n = c.iter().fold(0u32, |n, b| n << 8 | *b as u32) << (8 * (3 - c.len()));
        (0..4).for_each(|i| {
            s.push(if i <= c.len() {
                B64[(n >> (18 - 6 * i) & 63) as usize] as char
            } else {
                '='
            })
        });
    }
    s
}
