## The native side, which native/rust/src/lib.rs implements. Every call can reach the disk or wait for the database, so
## each one is a `compute def`. The text of an error is `kind|message`.

## A key and its value.
struct Entry
  key: Bytes
  value: Bytes
end

## One change of a batch.
enum Write
  Put(Bytes, Bytes)
  Delete(Bytes)
end

extern module "rocksdb"
  resource Db
  compute def open(path: String) -> Result[Db]
  compute def close(db: Db) -> Result[Void]
  compute def get(db: Db, key: Bytes) -> Result[Optional[Bytes]]
  compute def write(db: Db, writes: List[Write], sync: Bool) -> Result[Void]
  compute def scan(db: Db, prefix: Bytes, after: Optional[Bytes], limit: Int) -> Result[List[Entry]]
  compute def checkpoint(db: Db, path: String) -> Result[Void]
end
