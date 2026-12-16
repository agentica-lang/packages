## A key-value store on disk, in key order, over RocksDB. A failure has one of the kinds `rocksdb.closed`,
## `rocksdb.locked`, `rocksdb.corrupt`, `rocksdb.invalid`, `rocksdb.io` and `rocksdb.failed`.

import Native from "native"

export Native.Db
export Native.Entry
export Native.Write

## Opens the database in the folder `path`, which it makes when it is missing. One process opens a folder at a time,
## once. The database closes when the task that opened it ends.
def open(path: String) -> Result[Native.Db] = checked(Native.open(path))

## Closes the database once the calls on it have ended. Closing it again does nothing.
def close(db: Native.Db) -> Result[Void] = checked(Native.close(db))

## The value of `key`.
def get(db: Native.Db, key: Bytes) -> Result[Optional[Bytes]] = checked(Native.get(db, key))

## Sets the value of `key`. With `sync` it returns once the write is on the disk.
def put(db: Native.Db, key: Bytes, value: Bytes, sync: Bool = false) -> Result[Void]
  write(db, [Native.Write.Put(key, value)], sync)
end

## Removes `key`; one that is not there is no failure.
def delete(db: Native.Db, key: Bytes, sync: Bool = false) -> Result[Void] = write(db, [Native.Write.Delete(key)], sync)

## Does all the changes, in order, or none.
def write(db: Native.Db, writes: List[Native.Write], sync: Bool = false) -> Result[Void]
  checked(Native.write(db, writes, sync))
end

## A page of the entries whose key starts with `prefix`, in key order, from the first key above `after`. It has at
## most `limit` entries and 4 MiB (a larger entry comes alone), and it is empty after the last one.
def scan(db: Native.Db, prefix: Bytes, after: Optional[Bytes] = none, limit: Int = 1000) -> Result[List[Native.Entry]]
  checked(Native.scan(db, prefix, after, limit))
end

## Copies the database as it is now to the new folder `path`, which opens as a database of its own.
def checkpoint(db: Native.Db, path: String) -> Result[Void] = checked(Native.checkpoint(db, path))

private

def checked[T](result: Result[T]) -> Result[T]
  case result
    ok(value) -> ok(value)
    error(failure) ->
      parts = failure.message.split("|")
      error(parts.drop(1).join("|"), kind: "rocksdb.#{parts[0]}")
  end
end
