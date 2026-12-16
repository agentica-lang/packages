---
title: rocksdb
description: Keys and values on disk in key order, for many writes and more state than memory, over RocksDB as a prebuilt native module.
category: Storage
keywords: [rocksdb, key-value, database, embedded, lsm]
---

`rocksdb` keeps keys and values in a folder on disk, in key order, with [RocksDB](https://rocksdb.org) inside the program: batches that are done whole or not at all, scans by prefix in pages, and cheap copies. Keys and values are `Bytes`. No call stops the other tasks of the program.

## Install

It needs Agentica 0.45.2, and runs on `linux-x86_64` only (glibc 2.28 or later). It has no release yet; the first one is added in a project with an `agentica.toml` by:

```sh
agentica add rocksdb agentica-lang/packages --tag rocksdb-0.1.0 --subdir rocksdb
```

That writes this line of `agentica.toml`, and the entry of `agentica.lock`:

```toml
[dependencies]
rocksdb = { git = "https://github.com/agentica-lang/packages", tag = "rocksdb-0.1.0", subdir = "rocksdb" }
```

`agentica install` downloads the library (8 MB), so there is nothing to compile.

## When to take SQLite

SQLite, through [agentica-db](https://www.agentica-lang.com/agentica-db/), is the better choice for most programs:

- the state is small, or you want queries, indexes or transactions that read;
- each write is synced on its own: SQLite did about 2,600 a second and RocksDB 800 on the machine below;
- the program must run on more than `linux-x86_64`, or with no C++ library in it.

Take `rocksdb` for many writes in batches and for state larger than memory. With 100,000 keys of 16 bytes in random order and values of 100, on a busy laptop with an NVMe disk, through `agentica-db` 0.11.0 in WAL mode:

| A second | rocksdb | SQLite |
|---|---|---|
| puts in batches of 1000, each batch synced | 116,000 | 9,400 |
| puts one by one, not synced | 25,000 | 3,600 |
| puts one by one, synced | 730 | 2,700 |
| gets at random | 48,000 | 75,000 |
| entries of a scan, in pages of 1000 | 700,000 | 340,000 |

A Bloom filter and that cache are always on: at 1,000,000 keys they took the gets at random from 43,000 to 62,000 a second, and those of a key that is not there from 38,000 to 97,000. A cache of 256 MiB gave little more.

## Example

```agentica
import Rocksdb from "pkg/rocksdb/rocksdb"

def main() -> Void
  path = "/tmp/rocksdb-example-#{OpenSSL.Random.uuid()}"
  puts(visits(path))
  Path.remove(path).unwrap!
end

def visits(path: String) -> Result[Int]
  db = try Rocksdb.open(path)
  try Rocksdb.put(db, "visit/ana/1".bytes, "home".bytes)
  try Rocksdb.write(db, [
    Rocksdb.Write.Put("visit/ana/2".bytes, "docs".bytes),
    Rocksdb.Write.Put("visit/bob/1".bytes, "home".bytes),
  ], sync: true)
  page = try Rocksdb.scan(db, "visit/ana/".bytes)
  try Rocksdb.close(db)
  ok(page.size)
end
```

```output
ok(2)
```

## What a database takes

- **Memory:** up to about 200 MiB: a cache of 64 MiB for what it reads, and up to two buffers of 64 MiB for what it writes. On top of that, the filters and indexes of the open files, 2 to 3 bytes for each key. With 1,000,000 keys of 16 bytes and values of 100, a program grew by 145 MiB while it wrote and by 90 MiB while it read.
- **Disk:** values are compressed with LZ4. A value that was replaced or deleted goes away later, when RocksDB compacts its files in threads of its own.
- **Tasks:** a call runs on the compute pool of the program, which has a thread for each scheduler. With `--schedulers 1`, a long call (a checkpoint of a large database) makes the other calls of the pool wait.
- **A crash:** after the death of the process, every acknowledged write is there. After a power cut, the writes since the last one with `sync: true` can be missing, the newest first. A batch is never half done.

## API

A `Db` belongs to the task that opened it, and closes when that task ends: open it in a task that lives as long as it is used, such as `main`. Any task can use it.

### `Rocksdb.open(path) -> Result[Db]`

Opens the database in the folder `path`, and makes the folder when it is missing. A folder that is open already, in this process or in another, is a `rocksdb.locked` error.

### `Rocksdb.close(db) -> Result[Void]`

Closes the database, once the calls on it have ended. A call after it is a `rocksdb.closed` error; a second close does nothing.

### `Rocksdb.get(db, key) -> Result[Optional[Bytes]]`

The value of `key`, or `none`.

### `Rocksdb.put(db, key, value, sync = false) -> Result[Void]`

Sets the value of `key`. With `sync` it returns once the write, and every write before it, is on the disk.

### `Rocksdb.delete(db, key, sync = false) -> Result[Void]`

Removes `key`. A key that is not there is no failure.

### `Rocksdb.write(db, writes, sync = false) -> Result[Void]`

Does a list of `Rocksdb.Write`, in order: all of them or none.

### `Rocksdb.scan(db, prefix, after = none, limit = 1000) -> Result[List[Entry]]`

A page of the entries whose key starts with `prefix`, in the order of their bytes, from the first key above `after`. A page has at most `limit` entries and 4 MiB of keys and values; an entry larger than that comes alone. It can therefore have fewer than `limit` entries before the end: go on until a page is empty. Each page reads the database as it is at that moment. A `limit` below 1 is a `rocksdb.invalid` error. The prefix `"".bytes` is every key.

```agentica
import Rocksdb from "pkg/rocksdb/rocksdb"

def main() -> Void
  path = "/tmp/rocksdb-example-#{OpenSSL.Random.uuid()}"
  db = Rocksdb.open(path).unwrap!
  Rocksdb.write(db, (1..5).to_a.map(->(n) { Rocksdb.Write.Put("n#{n}".bytes, "".bytes) })).unwrap!
  page = Rocksdb.scan(db, "n".bytes, limit: 2).unwrap!
  while !page.empty?
    puts(page.map(->(entry) { String.from_bytes(entry.key).unwrap! }))
    page = Rocksdb.scan(db, "n".bytes, some(page[page.size - 1].key), limit: 2).unwrap!
  end

  Rocksdb.close(db).unwrap!
  Path.remove(path).unwrap!
end
```

```output
["n1", "n2"]
["n3", "n4"]
["n5"]
```

### `Rocksdb.checkpoint(db, path) -> Result[Void]`

Copies the database, as it is at that moment, to the folder `path`, which must not exist and opens as a database of its own. On the same disk the large files are links, so a copy is quick and takes little space.

### `Rocksdb.Write`

A change of a batch: `Put(key, value)` or `Delete(key)`.

### `Rocksdb.Entry`

What a scan gives: `key` and `value`.

### Errors

| Kind | When |
|---|---|
| `rocksdb.closed` | the database is closed |
| `rocksdb.locked` | the folder is open already |
| `rocksdb.corrupt` | the files are damaged |
| `rocksdb.invalid` | an argument is wrong, such as a `limit` of 0 or a checkpoint to a folder that exists |
| `rocksdb.io` | the disk refused: no space, no permission, a path that cannot be a folder |
| `rocksdb.failed` | any other failure of RocksDB; its message says which |

## With no prebuilt file

On another system the package does not run: the first call fails to build the module. To build it yourself, work on a clone of this repository with Rust 1.90, a C++20 compiler and `libclang`; it takes about an hour of CPU and 3 GB of memory. In the folder `rocksdb/`:

```sh
cargo rustc --release --locked --manifest-path native/rust/Cargo.toml --crate-type cdylib
cp native/rust/target/release/libagentica_rocksdb.so native/librocksdb.so
```

Then put `linux = { file = "native/librocksdb.so" }` in place of the `build` and `prebuilt` lines under `[native.rocksdb]`, and depend on that folder by its path. RocksDB is pinned by `native/rust/Cargo.lock`.

## Licences

The library holds RocksDB (Apache-2.0 or GPL-2.0), LZ4 (BSD-2-Clause) and the Rust crate `rocksdb` (Apache-2.0); their texts are in the folder [`licenses/`](https://github.com/agentica-lang/packages/tree/main/rocksdb/licenses) of the package.
