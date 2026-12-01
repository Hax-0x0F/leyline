//! Two independent views of a database, flattened to `path -> value`.
//! A: `keepassxc-cli export`, decoded by KeePassXC. For KDBX4 it leaves out
//!    attachment contents, and every `Ref` is 0, so `Ref` is ignored here.
//!    View B and `T::attachments_ok` cover attachments.
//! B: the keepass-rs model as JSON, with the KDF, cipher and format version.
use crate::{PW, kx::Kx, open};
use roxmltree::Node;
use serde_json::Value;
use std::collections::BTreeMap;
use std::path::Path;
use uuid::Uuid;

type Map = BTreeMap<String, String>;
pub struct Views {
    pub a: Map,
    pub b: Map,
}

pub fn views(kx: &Kx, db: &Path) -> Views {
    let xml = kx.must(&["export", "-q", db.to_str().unwrap()], &format!("{PW}\n"));
    let doc = roxmltree::Document::parse(&xml).unwrap();
    let mut a = Map::new();
    walk(doc.root_element(), "", &mut a);
    let mut b = Map::new();
    json(
        &serde_json::to_value(open(db).unwrap()).unwrap(),
        "",
        &mut b,
    );
    // keepass-rs reads both AES-KDF ids as the same KDF, so compare the raw id
    // (KDBX4 only: "$UUID", a 4-byte length, then 16 bytes).
    let raw = std::fs::read(db).unwrap();
    let kdf = raw
        .windows(5)
        .position(|w| w == b"$UUID")
        .map(|i| Uuid::from_slice(&raw[i + 9..i + 25]).unwrap());
    b.insert("/header/kdf".into(), format!("{kdf:?}"));
    Views { a, b }
}

fn text<'a>(n: Node<'a, 'a>, tag: &str) -> Option<&'a str> {
    n.children()
        .find(|c| c.has_tag_name(tag))
        .map(|c| c.text().unwrap_or(""))
}

fn walk(n: Node, path: &str, out: &mut Map) {
    let mut seen = BTreeMap::<String, usize>::new();
    let mut order = Vec::new();
    for c in n.children().filter(Node::is_element) {
        let tag = c.tag_name().name();
        // KeePassXC sets this when it reads a file, so two exports of the same
        // bytes differ. View B has the stored value.
        if text(c, "Key") == Some("_LAST_MODIFIED") {
            continue;
        }
        let in_history = n.has_tag_name("History");
        let id = if in_history {
            None
        } else {
            text(c, "UUID").or(text(c, "Key"))
        };
        let mut name = id.map_or(tag.to_string(), |id| format!("{tag}[{id}]"));
        let i = seen.entry(name.clone()).or_default();
        *i += 1;
        if *i > 1 {
            name = format!("{name}#{i}");
        }
        let mut p = format!("{path}/{name}");
        if !in_history && (tag == "Group" || tag == "Entry") {
            order.push(name.clone());
            // A path that does not depend on the position shows a move as one change.
            p = name.clone();
            out.insert(format!("{p}/@parent"), path.into());
        }
        for at in c.attributes().filter(|at| at.name() != "Ref") {
            out.insert(format!("{p}/@{}", at.name()), at.value().into());
        }
        if c.children().any(|g| g.is_element()) {
            walk(c, &p, out);
        } else {
            out.insert(p, c.text().unwrap_or("").into());
        }
    }
    if !order.is_empty() {
        out.insert(format!("{path}/@order"), order.join(" "));
    }
}

fn json(v: &Value, path: &str, out: &mut Map) {
    match v {
        Value::Object(m) => m
            .iter()
            .for_each(|(k, v)| json(v, &format!("{path}/{k}"), out)),
        Value::Array(l) if l.iter().any(Value::is_object) => l
            .iter()
            .enumerate()
            .for_each(|(i, v)| json(v, &format!("{path}/{i}"), out)),
        Value::Array(l) => {
            let mut l: Vec<String> = l.iter().map(Value::to_string).collect();
            // The back references of an attachment are a set, so they have no order.
            if path.starts_with("/attachments") && path.ends_with("/entries") {
                l.sort();
            }
            out.insert(path.into(), l.join(" "));
        }
        v => _ = out.insert(path.into(), v.to_string()),
    }
}

/// KeePassXC's own fields, which it also changes in a save without an edit by
/// us (test A0). They are listed apart from other changes, never hidden.
fn bookkeeping(key: &str) -> bool {
    key.contains("/custom_data/_LAST_MODIFIED") || key.contains("KPXC_RANDOM_SLUG")
}

/// All changes except the entry or group `added`: first the real ones, then the
/// `bookkeeping` ones.
pub fn changes(before: &Views, after: &Views, added: Option<Uuid>) -> (Vec<String>, Vec<String>) {
    let mut list = Vec::new();
    let mut own = Vec::new();
    for (view, x, y) in [("A", &before.a, &after.a), ("B", &before.b, &after.b)] {
        let ids: Vec<String> = added
            .iter()
            .flat_map(|u| {
                [
                    format!("Entry[{}]", b64(u)),
                    format!("Group[{}]", b64(u)),
                    format!("\"{u}\""),
                    format!("/entries/{u}/"),
                    format!("/groups/{u}/"),
                ]
            })
            .collect();
        let clean = |m: &Map| -> Map {
            m.iter()
                .filter(|(k, _)| !ids.iter().any(|id| k.starts_with(id.as_str())))
                .map(|(k, v)| {
                    let list =
                        k.ends_with("/@order") || k.ends_with("/entries") || k.ends_with("/groups");
                    let keep = |w: &&str| !ids.iter().any(|id| id == w);
                    (
                        k.clone(),
                        if list {
                            v.split(' ').filter(keep).collect::<Vec<_>>().join(" ")
                        } else {
                            v.clone()
                        },
                    )
                })
                .filter(|(k, v)| !(k.ends_with("/@order") && v.is_empty()))
                .collect()
        };
        let (x, y) = (clean(x), clean(y));
        let mut keys: Vec<_> = x.keys().chain(y.keys()).collect();
        keys.sort();
        keys.dedup();
        for k in keys.into_iter().filter(|k| x.get(*k) != y.get(*k)) {
            let show = |v: Option<&String>| {
                v.map_or("absent".into(), |v| {
                    format!("{:?}", v.chars().take(40).collect::<String>())
                })
            };
            let change = format!("{view} {k}: {} -> {}", show(x.get(k)), show(y.get(k)));
            if bookkeeping(k) {
                own.push(change)
            } else {
                list.push(change)
            }
        }
    }
    (list, own)
}

/// The UUIDs of all entries that are not history items, from view B.
pub fn entry_ids(v: &Views) -> Vec<Uuid> {
    let ids =
        v.b.keys()
            .filter_map(|k| k.strip_prefix("/entries/")?.strip_suffix("/id"));
    let ids = ids.filter(|id| !id.contains('/')); // not history
    ids.map(|id| id.parse().unwrap()).collect()
}

/// Base64 of a UUID, as in the XML.
pub fn b64(u: &Uuid) -> String {
    const T: &[u8] = b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
    let mut s = String::new();
    for c in u.as_bytes().chunks(3) {
        let n = c.iter().fold(0u32, |n, b| n << 8 | *b as u32) << (8 * (3 - c.len()));
        (0..4).for_each(|i| {
            s.push(if i <= c.len() {
                T[(n >> (18 - 6 * i) & 63) as usize] as char
            } else {
                '='
            })
        });
    }
    s
}
