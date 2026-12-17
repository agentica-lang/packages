---
title: rocksdb
description: Keys and values on disk in key order, for many writes and more state than memory, over RocksDB as a prebuilt native module.
category: Storage
keywords: [rocksdb, key-value, database, embedded, lsm]
---

`rocksdb` keeps keys and values in a folder on disk, in key order, with [RocksDB](https://rocksdb.org) inside the program: batches that are done whole or not at all, scans by prefix in pages, and cheap copies. Keys and values are `Bytes`. No call stops the other tasks of the program.

## Install

It needs Agentica 0.45.2, and runs on `linux-x86_64` and `linux-arm64` (glibc 2.28 or later), `macos-x86_64` and `macos-arm64` (macOS 12 or later) and `windows-x86_64`. Version 0.1.0 runs on `linux-x86_64` only; the others come with 0.2.0. Add it in a project with an `agentica.toml`:

```sh
agentica add rocksdb agentica-lang/packages --tag rocksdb-0.1.0 --subdir rocksdb
```

That writes this line of `agentica.toml`, and the entry of `agentica.lock`:

```toml
[dependencies]
rocksdb = { git = "https://github.com/agentica-lang/packages", tag = "rocksdb-0.1.0", subdir = "rocksdb" }
```

`agentica install` downloads the library (5 to 11 MB), so there is nothing to compile.

## When to take SQLite

SQLite, through [agentica-db](https://www.agentica-lang.com/agentica-db/), is the better choice for most programs:

- the state is small, or you want queries, indexes or transactions that read;
- each write is synced on its own: SQLite did about 1,600 a second and RocksDB 200 in the table below;
- the program must run on another system than those above, or with no C++ library in it.

Take `rocksdb` for many writes in batches and for state larger than memory. One run of both with 100,000 keys of 16 bytes in random order and values of 100, on a laptop busy with other work (compare the columns, not the machine), SQLite through `agentica-db` 0.11.0 in WAL mode:

| A second | rocksdb | SQLite |
|---|---|---|
| puts in batches of 1000, each batch synced | 49,000 | 4,200 |
| puts one by one, not synced | 16,000 | 1,400 |
| puts one by one, synced | 200 | 1,600 |
| gets at random | 79,000 | 56,000 |
| entries of a scan, in pages of 1000 | 950,000 | 217,000 |

A Bloom filter and a cache of 64 MiB are always on. In another run, with 1,000,000 such keys, they took the gets at random from 43,000 to 62,000 a second, and the gets of a key that is not there from 38,000 to 97,000.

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

- **Memory:** about 130 MiB at most: a cache of 64 MiB for what it reads, and up to two buffers of 32 MiB for what it writes. The filters and indexes of the open files come on top, about 2 bytes for each key of 16 bytes with a value of 100. With 1,000,000 of those, a program grew by 100 to 140 MiB. A batch larger than the buffers takes a few times its own size while it is written, so split a large load into batches of a few MiB.
- **Disk:** values are compressed with LZ4. A value that was replaced or deleted goes away later, when RocksDB compacts its files in threads of its own. An open database that was written to also holds about 40 MB for its log, however small it is.
- **Files and threads:** up to 512 open files. `open` needs 32 free file descriptors (it is a `rocksdb.io` error without them, and Windows has no such limit) and about 20 free threads. With no thread or no memory left, an `open` can fail, hang, or end the whole program.
- **Tasks:** a call runs on the compute pool of the program, which has a thread for each scheduler. With `--schedulers 1`, a long call (a checkpoint of a large database) makes the other calls of the pool wait. The checkpoints of one database run one at a time, and each that waits holds a thread of the pool.

## Crashes and damage

- **The process dies:** every acknowledged write is there. A batch is never half done.
- **The power goes:** the writes since the last one with `sync: true` can be missing, the newest first. `close` does not sync.
- **The disk refuses a write** (it is full, or no file descriptor is free): the writes after it fail too, until you close the database and open it again. The gets go on.
- **The log is damaged:** `open` succeeds **with no error**, and the writes from the first damaged record on are missing. They are never wrong. RocksDB cannot tell such damage from a log that a power cut left half written, and refusing to open then would be worse.
- **A table or the list of files is damaged, or the file `CURRENT` is lost, alone or with all but the tables:** that is the `rocksdb.corrupt` error, of `open` or of the call that reads the damaged part. When the list of files (the `MANIFEST-*` that `CURRENT` names) is missing, it is `rocksdb.io`.
- **The end of the list of files is cut off:** `open` succeeds **with no error**, as RocksDB takes it for a write that a crash left half done. A table that only the lost part named is deleted, with its writes, the synced ones too. Keep a checkpoint on another disk if you cannot lose them.

## API

Any task can use a `Db`, but it belongs to the task that opened it. Open it in a task that lives as long as the database is used, such as `main`, and close it yourself:

- after the end of its task, a call of another task on it crashes with `RUNTIME-NATIVE-CLOSED`, which is not an error that you can handle;
- a database that its task did not close is closed by a thread a moment later, so an `open` right after can still be a `rocksdb.locked` error.

### `Rocksdb.open(path) -> Result[Db]`

Opens the database in the folder `path`, and makes the folder when it is missing. A folder that is open already, in this process or in another, is a `rocksdb.locked` error, also through a link or a relative path. A bind mount of the folder, or a folder that was renamed while it is open, is not recognised in the same process: do not open it a second time that way.

### `Rocksdb.close(db) -> Result[Void]`

Closes the database, once the calls on it have ended. A call after it is a `rocksdb.closed` error; a second close does nothing.

### `Rocksdb.get(db, key) -> Result[Optional[Bytes]]`

The value of `key`, or `none`.

```agentica
import Rocksdb from "pkg/rocksdb/rocksdb"

def main() -> Void
  path = "/tmp/rocksdb-example-#{OpenSSL.Random.uuid()}"
  db = Rocksdb.open(path).unwrap!
  Rocksdb.put(db, "color".bytes, "blue".bytes).unwrap!
  puts(Rocksdb.get(db, "color".bytes).unwrap! == some("blue".bytes))
  Rocksdb.delete(db, "color".bytes).unwrap!
  puts(Rocksdb.get(db, "color".bytes).unwrap! == none)
  Rocksdb.close(db).unwrap!
  Path.remove(path).unwrap!
end
```

```output
true
true
```

### `Rocksdb.put(db, key, value, sync = false) -> Result[Void]`

Sets the value of `key`. With `sync` it returns once the write, and every write before it, is on the disk.

### `Rocksdb.delete(db, key, sync = false) -> Result[Void]`

Removes `key`. A key that is not there is no failure.

### `Rocksdb.write(db, writes, sync = false) -> Result[Void]`

Does a list of `Rocksdb.Write`, in order: all of them or none. A key and its value that have more than 1 GiB together are a `rocksdb.invalid` error, here and in `put`.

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

Copies the database, as it is at that moment, to the folder `path`, which must not exist nor be inside the database, and opens as a database of its own. The parent folder of `path` must exist (`rocksdb.io`). On the same disk the large files are links, so a copy is quick and takes little space.

The copy is built in the folder `path` + `.tmp` and then renamed. When that folder exists the call is a `rocksdb.invalid` error and nothing in it is touched: a checkpoint that was cut may have left it, and then you can remove it.

```agentica
import Rocksdb from "pkg/rocksdb/rocksdb"

def main() -> Void
  path = "/tmp/rocksdb-example-#{OpenSSL.Random.uuid()}"
  db = Rocksdb.open("#{path}/live").unwrap!
  Rocksdb.put(db, "n".bytes, "1".bytes).unwrap!
  Rocksdb.checkpoint(db, "#{path}/copy").unwrap!
  Rocksdb.put(db, "n".bytes, "2".bytes).unwrap!
  copy = Rocksdb.open("#{path}/copy").unwrap!
  puts(String.from_bytes(Rocksdb.get(copy, "n".bytes).unwrap!.unwrap!).unwrap!)
  Rocksdb.close(copy).unwrap!
  Rocksdb.close(db).unwrap!
  Path.remove(path).unwrap!
end
```

```output
1
```

### `Rocksdb.Write`

A change of a batch: `Put(key, value)` or `Delete(key)`.

### `Rocksdb.Entry`

What a scan gives: `key` and `value`.

### Errors

| Kind | When |
|---|---|
| `rocksdb.closed` | the database is closed |
| `rocksdb.locked` | the folder is open already, or it is on a network disk that has no file locks; on Windows, also when its file `LOCK` cannot be made |
| `rocksdb.corrupt` | a table or the list of files is damaged, or the folder has tables and no `CURRENT` (a damaged log is [not an error](#crashes-and-damage)) |
| `rocksdb.invalid` | an argument is wrong, such as a `limit` of 0, a checkpoint to a folder that exists, a path with a NUL or an entry of more than 1 GiB |
| `rocksdb.io` | the system refused: no space, no permission, a path that cannot be a folder, a checkpoint whose parent folder does not exist, a missing list of files, too few file descriptors |
| `rocksdb.failed` | any other failure of RocksDB; its message says which |

## With no prebuilt file

On another system the package does not run: the first call fails to build the module. The script that makes the prebuilt files may build it there, which is not tested. It needs bash, git, cmake and a C++20 compiler, and takes about an hour of CPU. In the folder `rocksdb/` of a clone of this repository, with the header that the Agentica release has in `include/`:

```sh
mkdir -p .native-prebuilt/plan
cp "$(dirname "$(command -v agentica)")/../include/agentica_native.h" .native-prebuilt/plan/
CC=cc native/prepare.sh
cc -shared -fPIC -I.native-prebuilt/plan -DROCKSDB_LINKED native/rocksdb.c @.native-prebuilt/link -o native/librocksdb.so
```

Then put `linux = { file = "native/librocksdb.so" }` in place of the `build` and `prebuilt` lines under `[native.rocksdb]`, and depend on that folder by its path. RocksDB and LZ4 are git submodules in `third_party/`, pinned by `native/third_party.txt` too; the script fetches them. With the C++ library of GCC on Linux, `close` can wait long behind tasks that read without a pause.

## Licences

The library holds RocksDB (Apache-2.0 or GPL-2.0), LZ4 and xxHash (BSD-2-Clause), and the runtime of C++. The list and the texts are in the folder [`licenses/`](https://github.com/agentica-lang/packages/tree/main/rocksdb/licenses) of the package.
