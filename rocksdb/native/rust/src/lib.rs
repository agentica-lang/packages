//! The Rust side of src/native.agc, over the crate `rocksdb`. `agentica-native` catches a panic at the boundary of each
//! call, and drops a `Database` that the program did not close.

#[rustfmt::skip]
mod rocksdb_native;

use std::fs::{self, File};
use std::path::{Path, PathBuf};
use std::sync::{Mutex, PoisonError, RwLock};
use std::thread;

use agentica_native::{Env, Raise, ResourceArc};
use rocksdb::checkpoint::Checkpoint;
use rocksdb::{
    BlockBasedOptions, Cache, DB, DBCompressionType, ErrorKind, Options, ReadOptions, WriteBatch, WriteOptions,
};

use crate::rocksdb_native::{Entry, RocksdbNative, Write, module};

/// The keys and values of a page stop here, so that a scan of large values does not fill the memory.
const PAGE_BYTES: usize = 4 << 20;
const CACHE_BYTES: usize = 64 << 20;
const WRITE_BUFFER_BYTES: usize = 32 << 20;
const OPEN_FILES: i32 = 512;
const LOG_FILE_BYTES: usize = 10 << 20;
/// RocksDB adds the lengths of a key and its value in 32 bits, and writes past its buffer when the sum does not fit.
const ENTRY_BYTES: usize = 1 << 30;
/// With fewer free descriptors a C++ exception in the middle of an open can end the process.
const SPARE_DESCRIPTORS: usize = 32;

/// The value for the program, or a failure as `kind|message`.
type Outcome<T> = Result<Result<T, String>, Raise>;

pub struct Database {
    /// `None` once closed. A call holds the read side, so `close` waits for the calls under way.
    db: RwLock<Option<DB>>,
    /// Held by a checkpoint: two to one path would mix their files.
    checkpoint: Mutex<()>,
}

/// The program did not close it. The VM drops it on a thread that runs tasks, and closing can flush for seconds.
impl Drop for Database {
    fn drop(&mut self) {
        if let Some(db) = self.db.get_mut().unwrap_or_else(PoisonError::into_inner).take() {
            // With no thread to be had, the closure is dropped here, and the database with it.
            let _ = thread::Builder::new().name("rocksdb-close".to_string()).spawn(move || drop(db));
        }
    }
}

struct Rocks;

fn describe(error: rocksdb::Error) -> String {
    let text = error.to_string();
    let kind = match error.kind() {
        ErrorKind::IOError if text.contains("lock hold by current process") || text.contains("While lock file") => {
            "locked"
        }
        ErrorKind::IOError => "io",
        ErrorKind::Corruption => "corrupt",
        ErrorKind::InvalidArgument => "invalid",
        _ => "failed",
    };
    format!("{kind}|{text}")
}

fn using<T>(db: &Database, call: impl FnOnce(&DB) -> Result<T, String>) -> Outcome<T> {
    let open = db.db.read().map_err(|_| Raise::new("an earlier call panicked"))?;
    Ok(match open.as_ref() {
        Some(open) => call(open),
        None => Err("closed|the database is closed".to_string()),
    })
}

fn checked_path(path: &str) -> Result<&Path, String> {
    if path.contains('\0') { Err("invalid|the path has a NUL".to_string()) } else { Ok(Path::new(path)) }
}

/// The one name of the folder, made when it is missing: RocksDB keeps two opens of a folder apart by its name.
fn folder(path: &str) -> Result<PathBuf, String> {
    let path = checked_path(path)?;
    fs::create_dir_all(path)
        .and_then(|()| path.canonicalize())
        .map_err(|error| format!("io|cannot open the folder {}: {error}", path.display()))
}

fn spare_descriptors() -> Result<(), String> {
    (0..SPARE_DESCRIPTORS)
        .map(|_| File::open("/dev/null"))
        .collect::<Result<Vec<_>, _>>()
        .map(drop)
        .map_err(|error| format!("io|cannot open a database without {SPARE_DESCRIPTORS} free descriptors: {error}"))
}

/// RocksDB would start an empty database over the files of one that lost its `CURRENT`. A first open that was killed
/// leaves `MANIFEST-000001` alone; the later ones exist only after a `CURRENT`, so the folder is read before it.
fn lost_current(folder: &Path) -> bool {
    let Ok(mut files) = fs::read_dir(folder) else { return false };
    let was_open = files.any(|file| {
        file.ok()
            .and_then(|file| file.file_name().to_str()?.strip_prefix("MANIFEST-")?.parse::<u64>().ok())
            .is_some_and(|number| number > 1)
    });
    was_open && matches!(folder.join("CURRENT").try_exists(), Ok(false))
}

fn too_large(key: usize, value: usize) -> bool {
    key.saturating_add(value) > ENTRY_BYTES
}

/// RocksDB builds a checkpoint in this folder, and first deletes the files that it finds there.
fn staging(path: &str) -> PathBuf {
    PathBuf::from(format!("{}.tmp", path.trim_end_matches('/')))
}

fn inside(folder: &Path, path: &Path) -> bool {
    let parent = match path.parent() {
        Some(parent) if !parent.as_os_str().is_empty() => parent,
        _ => Path::new("."),
    };
    parent.canonicalize().is_ok_and(|parent| parent.starts_with(folder))
}

fn options() -> Options {
    let cache = Cache::new_lru_cache(CACHE_BYTES);
    let mut table = BlockBasedOptions::default();
    table.set_block_cache(&cache);
    table.set_bloom_filter(10.0, false);
    let mut options = Options::default();
    options.create_if_missing(true);
    options.set_compression_type(DBCompressionType::Lz4);
    options.set_write_buffer_size(WRITE_BUFFER_BYTES);
    options.set_max_open_files(OPEN_FILES);
    options.set_keep_log_file_num(2);
    options.set_max_log_file_size(LOG_FILE_BYTES);
    options.set_block_based_table_factory(&table);
    options
}

/// The first key above every key that starts with `prefix`; none when no key is (a prefix of 0xFF bytes only).
fn prefix_end(prefix: &[u8]) -> Option<Vec<u8>> {
    let last = prefix.iter().rposition(|byte| *byte != 0xFF)?;
    let mut end = prefix[..=last].to_vec();
    end[last] += 1;
    Some(end)
}

impl RocksdbNative for Rocks {
    type Db = Database;

    fn open(_env: Env<'_>, path: String) -> Outcome<ResourceArc<Database>> {
        Ok(folder(&path).and_then(|folder| {
            if lost_current(&folder) {
                return Err(format!("corrupt|the database in {} has no CURRENT file", folder.display()));
            }
            spare_descriptors()?;
            let db = DB::open(&options(), folder).map_err(describe)?;
            Ok(ResourceArc::new(Database { db: RwLock::new(Some(db)), checkpoint: Mutex::new(()) }))
        }))
    }

    fn close(_env: Env<'_>, db: ResourceArc<Database>) -> Outcome<()> {
        drop(db.db.write().map_err(|_| Raise::new("an earlier call panicked"))?.take());
        Ok(Ok(()))
    }

    fn get(_env: Env<'_>, db: ResourceArc<Database>, key: Vec<u8>) -> Outcome<Option<Vec<u8>>> {
        using(&db, |db| db.get(key).map_err(describe))
    }

    fn write(_env: Env<'_>, db: ResourceArc<Database>, writes: Vec<Write>, sync: bool) -> Outcome<()> {
        let refused = writes.iter().any(|write| match write {
            Write::Put(key, value) => too_large(key.len(), value.len()),
            Write::Delete(key) => too_large(key.len(), 0),
        });
        if refused {
            return Ok(Err("invalid|a key and its value have more than 1 GiB together".to_string()));
        }
        let mut batch = WriteBatch::default();
        for write in writes {
            match write {
                Write::Put(key, value) => batch.put(key, value),
                Write::Delete(key) => batch.delete(key),
            }
        }
        let mut options = WriteOptions::default();
        options.set_sync(sync);
        using(&db, |db| db.write_opt(batch, &options).map_err(describe))
    }

    fn scan(
        _env: Env<'_>,
        db: ResourceArc<Database>,
        prefix: Vec<u8>,
        after: Option<Vec<u8>>,
        limit: i64,
    ) -> Outcome<Vec<Entry>> {
        if limit < 1 {
            return Ok(Err(format!("invalid|the limit of a page must be at least 1, got {limit}")));
        }
        let mut options = ReadOptions::default();
        if let Some(end) = prefix_end(&prefix) {
            options.set_iterate_upper_bound(end);
        }
        let start = match after {
            // The next key in byte order.
            Some(mut after) => {
                after.push(0);
                prefix.max(after)
            }
            None => prefix,
        };
        using(&db, |db| {
            let mut page: Vec<Entry> = Vec::new();
            let mut size = 0;
            let mut entries = db.raw_iterator_opt(options);
            entries.seek(start);
            while let Some((key, value)) = entries.item() {
                size += key.len() + value.len();
                if page.len() as i64 == limit || (size > PAGE_BYTES && !page.is_empty()) {
                    break;
                }
                page.push(Entry { key: key.to_vec(), value: value.to_vec() });
                entries.next();
            }
            entries.status().map_err(describe)?;
            Ok(page)
        })
    }

    fn checkpoint(_env: Env<'_>, db: ResourceArc<Database>, path: String) -> Outcome<()> {
        let _one = db.checkpoint.lock().unwrap_or_else(PoisonError::into_inner);
        using(&db, |db| {
            let target = checked_path(&path)?;
            if inside(db.path(), target) {
                return Err("invalid|a checkpoint cannot be inside its database".to_string());
            }
            let staging = staging(&path);
            if staging.symlink_metadata().is_ok() {
                return Err(format!(
                    "invalid|a checkpoint is built in {}, which exists: remove it if a checkpoint that was cut left it",
                    staging.display()
                ));
            }
            Checkpoint::new(db).and_then(|checkpoint| checkpoint.create_checkpoint(target)).map_err(describe)
        })
    }
}

agentica_native::export!(module::<Rocks>());

#[cfg(test)]
mod tests {
    use super::{ENTRY_BYTES, too_large};

    #[test]
    fn a_key_and_its_value_are_limited_together() {
        assert!(!too_large(10, ENTRY_BYTES - 10));
        assert!(too_large(11, ENTRY_BYTES - 10));
        assert!(too_large(10, 4_294_967_280));
        assert!(too_large(usize::MAX, usize::MAX));
    }
}
