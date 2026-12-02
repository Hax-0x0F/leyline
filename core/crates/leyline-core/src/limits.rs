//! Limits for reading untrusted workspaces and `.leyline` files.

/// Entries of a `.leyline` file up to this size, 1 MiB, are not checked
/// against [`Limits::max_compression_ratio`].
pub(crate) const RATIO_FROM_SIZE: u64 = 1024 * 1024;

/// Limits that keep a hostile or broken workspace from using too much time or
/// memory. The defaults fit a large shared workspace with many years of
/// events; a caller can lower them.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Limits {
    /// Largest single file, in bytes.
    pub max_file_size: u64,
    /// Largest total of all files read, in bytes.
    pub max_total_size: u64,
    /// Most directory entries looked at, including ones that are not read.
    pub max_entries: usize,
    /// Deepest directory under `notes/`.
    pub max_note_depth: usize,
    /// Longest path relative to the workspace, in bytes. It also bounds how
    /// deep a path can be. In a `.leyline` file a name is also at most
    /// 65 535 bytes, the most that ZIP can store.
    pub max_path_length: usize,
    /// Deepest nesting of YAML collections in one file.
    pub max_yaml_depth: usize,
    /// Most YAML values in one file.
    pub max_yaml_nodes: usize,
    /// Largest `.leyline` file, in bytes, before it is unpacked.
    pub max_archive_size: u64,
    /// Most bytes that one byte of an entry of a `.leyline` file may unpack
    /// to. It applies only to entries that unpack to more than 1 MiB
    /// ([`RATIO_FROM_SIZE`]): smaller ones are bounded by the file and total
    /// size limits, and a short note with a long repeated line can compress
    /// more than this. With the default file size limit it never applies.
    pub max_compression_ratio: u64,
}

impl Default for Limits {
    fn default() -> Self {
        Limits {
            max_file_size: 1024 * 1024,
            max_total_size: 256 * 1024 * 1024,
            max_entries: 200_000,
            max_note_depth: 16,
            max_path_length: 1024,
            max_yaml_depth: 32,
            max_yaml_nodes: 50_000,
            max_archive_size: 256 * 1024 * 1024,
            max_compression_ratio: 100,
        }
    }
}
