//! The Rust side of src/native.agc, over the crate `rocksdb`. `agentica-native` catches a panic at the boundary of each
//! call, and drops a `Database` that the program did not close.

#[rustfmt::skip]
mod rocksdb_native;

use std::sync::RwLock;

use agentica_native::{Env, Raise, ResourceArc};
use rocksdb::checkpoint::Checkpoint;
use rocksdb::{
    BlockBasedOptions, Cache, DB, DBCompressionType, ErrorKind, Options, ReadOptions, WriteBatch, WriteOptions,
};

use crate::rocksdb_native::{Entry, RocksdbNative, Write, module};

/// The keys and values of a page stop here, so that a scan of large values does not fill the memory.
const PAGE_BYTES: usize = 4 << 20;
const CACHE_BYTES: usize = 64 << 20;

/// The value for the program, or a failure as `kind|message`.
type Outcome<T> = Result<Result<T, String>, Raise>;

/// `None` once closed. A call holds the read side, so `close` waits for the calls under way.
pub struct Database(RwLock<Option<DB>>);

struct Rocks;

fn describe(error: rocksdb::Error) -> String {
    let text = error.to_string();
    let kind = match error.kind() {
        ErrorKind::IOError if text.contains("lock hold by current process") || text.contains("While lock file") => {
            "locked"
        }
        ErrorKind::IOError => "io",
        _ if text.starts_with("Failed to create RocksDB directory") => "io",
        ErrorKind::Corruption => "corrupt",
        ErrorKind::InvalidArgument => "invalid",
        _ => "failed",
    };
    format!("{kind}|{text}")
}

fn using<T>(db: &Database, call: impl FnOnce(&DB) -> Result<T, rocksdb::Error>) -> Outcome<T> {
    let open = db.0.read().map_err(|_| Raise::new("an earlier call panicked"))?;
    Ok(match open.as_ref() {
        Some(open) => call(open).map_err(describe),
        None => Err("closed|the database is closed".to_string()),
    })
}

fn options() -> Options {
    let cache = Cache::new_lru_cache(CACHE_BYTES);
    let mut table = BlockBasedOptions::default();
    table.set_block_cache(&cache);
    table.set_bloom_filter(10.0, false);
    let mut options = Options::default();
    options.create_if_missing(true);
    options.set_compression_type(DBCompressionType::Lz4);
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
        Ok(match DB::open(&options(), path) {
            Ok(db) => Ok(ResourceArc::new(Database(RwLock::new(Some(db))))),
            Err(error) => Err(describe(error)),
        })
    }

    fn close(_env: Env<'_>, db: ResourceArc<Database>) -> Outcome<()> {
        drop(db.0.write().map_err(|_| Raise::new("an earlier call panicked"))?.take());
        Ok(Ok(()))
    }

    fn get(_env: Env<'_>, db: ResourceArc<Database>, key: Vec<u8>) -> Outcome<Option<Vec<u8>>> {
        using(&db, |db| db.get(key))
    }

    fn write(_env: Env<'_>, db: ResourceArc<Database>, writes: Vec<Write>, sync: bool) -> Outcome<()> {
        let mut batch = WriteBatch::default();
        for write in writes {
            match write {
                Write::Put(key, value) => batch.put(key, value),
                Write::Delete(key) => batch.delete(key),
            }
        }
        let mut options = WriteOptions::default();
        options.set_sync(sync);
        using(&db, |db| db.write_opt(batch, &options))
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
            entries.status()?;
            Ok(page)
        })
    }

    fn checkpoint(_env: Env<'_>, db: ResourceArc<Database>, path: String) -> Outcome<()> {
        using(&db, |db| Checkpoint::new(db)?.create_checkpoint(path))
    }
}

agentica_native::export!(module::<Rocks>());
