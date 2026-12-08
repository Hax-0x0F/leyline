//! Any bytes given to `ArchiveSource::from_bytes`: it must never panic, never
//! use more memory than its limits allow, and an archive it accepts must read
//! as a workspace whose every file is within the limits.

#![no_main]

use leyline_core::{ArchiveError, ArchiveSource, Limits, Source, Workspace};
use libfuzzer_sys::fuzz_target;

fn limits() -> Limits {
    // Small limits, so that the fuzzer reaches each of them.
    Limits {
        max_file_size: 64 * 1024,
        max_total_size: 256 * 1024,
        max_entries: 64,
        max_path_length: 128,
        max_archive_size: 1024 * 1024,
        ..Limits::default()
    }
}

fuzz_target!(|data: &[u8]| {
    let limits = limits();
    match ArchiveSource::from_bytes(data.to_vec(), &limits) {
        Err(ArchiveError::Refused(problem)) => assert!(problem.code.refuses_archive()),
        Err(ArchiveError::Io(error)) => panic!("checking bytes did input or output: {error}"),
        Ok(source) => {
            let workspace = Workspace::read(&source, &limits);
            let report = workspace.check();
            assert!(!report.refused());
            let mut total = 0u64;
            for document in workspace.documents() {
                let bytes = source
                    .read(&document.path, limits.max_file_size)
                    .expect("a checked entry reads again");
                assert!(bytes.len() as u64 <= limits.max_file_size);
                assert!(document.path.len() <= limits.max_path_length);
                total += bytes.len() as u64;
            }
            assert!(total <= limits.max_total_size);
        }
    }
});
