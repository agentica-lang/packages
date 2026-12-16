//! The Rust side of src/native.agc, over the crate `rocksdb`. `agentica-native` catches a panic at the boundary of each
//! call, and drops a `Database` that the program did not close.

#[rustfmt::skip]
mod rocksdb_native;

use std::fs::{self, File};
use std::path::{Path, PathBuf};
use std::sync::{PoisonError, RwLock};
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
/// RocksDB keeps the length of a key or a value in 32 bits, and takes some bytes of a key for itself.
const ENTRY_BYTES: usize = u32::MAX as usize - 8;
/// With fewer free descriptors a C++ exception in the middle of an open can end the process.
const SPARE_DESCRIPTORS: usize = 32;

/// The value for the program, or a failure as `kind|message`.
type Outcome<T> = Result<Result<T, String>, Raise>;

/// `None` once closed. A call holds the read side, so `close` waits for the calls under way.
pub struct Database(RwLock<Option<DB>>);

/// The program did not close it. The VM drops it on a thread that runs tasks, and closing can flush for seconds.
impl Drop for Database {
    fn drop(&mut self) {
        if let Some(db) = self.0.get_mut().unwrap_or_else(PoisonError::into_inner).take() {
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
    let open = db.0.read().map_err(|_| Raise::new("an earlier call panicked"))?;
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
            spare_descriptors()?;
            let db = DB::open(&options(), folder).map_err(describe)?;
            Ok(ResourceArc::new(Database(RwLock::new(Some(db)))))
        }))
    }

    fn close(_env: Env<'_>, db: ResourceArc<Database>) -> Outcome<()> {
        drop(db.0.write().map_err(|_| Raise::new("an earlier call panicked"))?.take());
        Ok(Ok(()))
    }

    fn get(_env: Env<'_>, db: ResourceArc<Database>, key: Vec<u8>) -> Outcome<Option<Vec<u8>>> {
        using(&db, |db| db.get(key).map_err(describe))
    }

    fn write(_env: Env<'_>, db: ResourceArc<Database>, writes: Vec<Write>, sync: bool) -> Outcome<()> {
        let too_large = writes.iter().any(|write| match write {
            Write::Put(key, value) => key.len().max(value.len()) > ENTRY_BYTES,
            Write::Delete(key) => key.len() > ENTRY_BYTES,
        });
        // The batch would leave it out and say nothing.
        if too_large {
            return Ok(Err("invalid|a key or a value has 4 GiB or more".to_string()));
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
        using(&db, |db| {
            let path = checked_path(&path)?;
            if inside(db.path(), path) {
                return Err("invalid|a checkpoint cannot be inside its database".to_string());
            }
            Checkpoint::new(db).and_then(|checkpoint| checkpoint.create_checkpoint(path)).map_err(describe)
        })
    }
}

agentica_native::export!(module::<Rocks>());
