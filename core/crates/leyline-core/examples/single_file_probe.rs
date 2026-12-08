//! Saves a `.leyline` file again and again, for tests that a person runs on
//! synced folders and network shares (prototype 12): see
//! `tests/manual/save-on-shared-folders.sh` and `core/docs/single-file.md`.
//!
//! ```text
//! single_file_probe <file.leyline> <store folder> <saves> <label>
//! ```
//!
//! Each save appends one line to `spaces/probe/notes/log.md`, with the label
//! and a counter, after a pause of up to a second. It prints one line per
//! save: `saved`, `conflict`, `locked`, `no-exchange` or another error, and
//! reopens the file after a conflict, as a person would after choosing.

use std::fmt::Write as _;
use std::path::Path;
use std::time::{Duration, SystemTime, UNIX_EPOCH};

use leyline_core::{Base, FileEdit, Limits, SaveError, SaveStore, SingleFile, Source, Version};

const NOTE: &str = "spaces/probe/notes/log.md";

fn main() {
    let args: Vec<String> = std::env::args().collect();
    if args.len() != 5 {
        eprintln!("usage: single_file_probe <file.leyline> <store folder> <saves> <label>");
        std::process::exit(2);
    }
    let path = Path::new(&args[1]);
    let store = SaveStore::open(Path::new(&args[2]), 5).expect("store");
    let count: u32 = args[3].parse().expect("a number of saves");
    let label = &args[4];
    let limits = Limits::default();
    let mut file = SingleFile::open(path, &limits).expect("opens");
    let mut counts = std::collections::BTreeMap::<&str, u32>::new();
    for n in 0..count {
        let nanos = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .map_or(0, |d| d.subsec_nanos());
        std::thread::sleep(Duration::from_millis(u64::from(nanos % 1000)));
        let old = file.source().read(NOTE, u64::MAX).expect("the note");
        let mut text = String::from_utf8(old.clone()).expect("utf-8");
        let _ = writeln!(text, "- {label} {n}");
        let edit = FileEdit::Put {
            path: NOTE,
            bytes: text.as_bytes(),
            base: Base::Read(Version::of(&old)),
        };
        let outcome = match file.save(&[edit], &store, &limits) {
            Ok(done) => {
                println!("saved {n} {}", done.version);
                "saved"
            }
            Err(SaveError::Conflict(conflict)) => {
                let choice = conflict
                    .comparison
                    .as_ref()
                    .is_some_and(leyline_core::Comparison::needs_choice);
                println!(
                    "conflict {n} restored_older={} needs_choice={choice} written={}",
                    conflict.restored_older, conflict.written
                );
                file = SingleFile::open(path, &limits).expect("opens again");
                "conflict"
            }
            Err(SaveError::Locked) => {
                println!("locked {n}");
                "locked"
            }
            Err(SaveError::NoExchange) => {
                println!("no-exchange {n}");
                "no-exchange"
            }
            Err(error) => {
                println!("error {n} {error}");
                "error"
            }
        };
        *counts.entry(outcome).or_default() += 1;
    }
    let left = file.clean_leftovers(&store, &limits).expect("leftovers");
    for leftover in &left {
        println!(
            "leftover {} removed={}",
            leftover.path.display(),
            leftover.removed
        );
    }
    println!("summary {counts:?}");
}
