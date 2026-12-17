## The steps of `rocksdb.feature`. The package runs in the step itself; the databases of a scenario are in a folder of
## its own, and `fixtures/writer.agc` is the process that is killed.

import BDD from "std/bdd"
import Rocksdb from "../src/rocksdb"

def main() -> Void
  BDD.run([
    BDD.step("an empty database", &make_folder),
    BDD.step("I put {string} as {string}", &put_one),
    BDD.step("I put each of {string}", &put_each),
    BDD.step("I put 3 MiB in each of {string} and 5 MiB in {string}", &put_large),
    BDD.step("I delete {string}", &delete_one),
    BDD.step("I write the batch", &write_batch),
    BDD.step("{string} holds {string}", &holds),
    BDD.step("{string} is missing", &missing),
    BDD.step("the pages of {int} with the prefix {string} are {string}", &pages_are),
    BDD.step("the page of the prefix {string} after {string} is {string}", &page_after),
    BDD.step("a page of {int} entries fails as {string}", &page_fails),
    BDD.step("I make a checkpoint {string}", &make_checkpoint),
    BDD.step("a checkpoint {string} fails as {string}", &checkpoint_fails),
    BDD.step("in the database {string} {string} holds {string}", &other_holds),
    BDD.step("while the database is open, an open of it as {string} fails as {string}", &second_open),
    BDD.step("the file {string} of the database is damaged", &damage),
    BDD.step("an open of {string} fails as {string}", &open_fails),
    BDD.step("an open with a NUL in its path fails as {string}", &open_nul),
    BDD.step("an open in a process with 20 free file descriptors fails as {string}", &open_few_descriptors),
    BDD.step("the file {string} of the database is lost", &lose),
    BDD.step("the first bytes of each table are damaged", &damage_tables),
    BDD.step("reading {string} fails as {string}", &read_fails),
    BDD.step("only the tables of the database are left", &keep_tables),
    BDD.step("a folder {string} with the file {string}", &folder_with_file),
    BDD.step("the folder {string} still has the file {string}", &has_file),
    BDD.step("an open of a path under a file fails as {string}", &open_under_file),
    BDD.step("after two closes a get and a scan fail as {string}", &closed_calls),
    BDD.step("{int} tasks write until the database is closed", &write_until_closed),
    BDD.step("each of them ended with {string}", &ended_with),
    BDD.step("a task opens the database {string}, puts {string} as {string} and ends", &task_without_close),
    BDD.step("a process that writes batches of two keys to the database {string}", &start_writer),
    BDD.step("I kill it after {int} batches", &kill_writer),
    BDD.step("{string} holds both keys of each acknowledged batch, and no half batch", &whole_batches),
  ])
end

private

MAIN = "main"
FOLDER = "folder"
WRITER = "writer"
ENDINGS = "endings"
ACKNOWLEDGED = "acknowledged"
LINK = "a link to the first"
MIB = 1_048_576

def make_folder(ctx: BDD.Context, _args: List[String]) -> BDD.Context
  path = "#{System.env("TMPDIR").unwrap_or("/tmp")}/rocksdb-spec-#{OpenSSL.Random.uuid()}"
  Dir.mkdir(path).unwrap!
  BDD.after(BDD.set(ctx, FOLDER, JSON.from(path))) do |_done| Path.remove(path) end
end

def path_of(ctx: BDD.Context, name: String) -> String = "#{JSON.string(BDD.get(ctx, FOLDER).unwrap!).unwrap!}/#{name}"

# Opens the database `name` for one piece of work.
def using[T](ctx: BDD.Context, name: String, work: Fn[Rocksdb.Db, Result[T]]) -> T
  db = Rocksdb.open(path_of(ctx, name)).unwrap!
  value = work.call(db).unwrap!
  Rocksdb.close(db).unwrap!
  value
end

def hex(text: String) -> Bytes = OpenSSL.Digest.hexdecode(text).unwrap!

def keys_of(entries: List[Rocksdb.Entry]) -> String
  entries.map(->(entry) { OpenSSL.Digest.hexencode(entry.key) }).join(" ")
end

def fails_as[T](ctx: BDD.Context, result: Result[T], kind: String) -> BDD.Context
  case result
    ok(_) -> BDD.assert(ctx, false, "expected #{kind}, and the call succeeded")
    error(failure) ->
      BDD.assert(ctx, failure.kind == kind, "expected #{kind}, got #{failure.kind}: #{failure.message}")
  end
end

def put_one(ctx: BDD.Context, args: List[String]) -> BDD.Context
  using(ctx, MAIN) do |db| Rocksdb.put(db, hex(args[0]), hex(args[1])) end
  ctx
end

def put_each(ctx: BDD.Context, args: List[String]) -> BDD.Context
  using(ctx, MAIN) do |db|
    Rocksdb.write(db, args[0].split(" ").map(->(key) { Rocksdb.Write.Put(hex(key), hex(key)) }))
  end

  ctx
end

def put_large(ctx: BDD.Context, args: List[String]) -> BDD.Context
  large = OpenSSL.Random.random_bytes(MIB)
  three = Bytes.concat([large, large, large])
  small = args[0].split(" ").map(->(key) { Rocksdb.Write.Put(hex(key), three) })
  five = Rocksdb.Write.Put(hex(args[1]), Bytes.concat([three, large, large]))
  using(ctx, MAIN) do |db| Rocksdb.write(db, small.push(five)) end
  ctx
end

def delete_one(ctx: BDD.Context, args: List[String]) -> BDD.Context
  using(ctx, MAIN) do |db| Rocksdb.delete(db, hex(args[0]), true) end
  ctx
end

def write_batch(ctx: BDD.Context, _args: List[String]) -> BDD.Context
  writes = BDD.table(ctx).map do |row: List[String]|
    case row[0]
      "put" -> Rocksdb.Write.Put(hex(row[1]), hex(row[2]))
      _ -> Rocksdb.Write.Delete(hex(row[1]))
    end
  end

  using(ctx, MAIN) do |db| Rocksdb.write(db, writes, true) end
  ctx
end

def holds(ctx: BDD.Context, args: List[String]) -> BDD.Context = other_holds(ctx, [MAIN, args[0], args[1]])

def other_holds(ctx: BDD.Context, args: List[String]) -> BDD.Context
  found = using(ctx, args[0]) do |db| Rocksdb.get(db, hex(args[1])) end
  BDD.assert(ctx, found == some(hex(args[2])), "#{args[1]} holds #{found}")
end

def missing(ctx: BDD.Context, args: List[String]) -> BDD.Context
  found = using(ctx, MAIN) do |db| Rocksdb.get(db, hex(args[0])) end
  BDD.assert(ctx, found == none, "#{args[0]} holds #{found}")
end

def all_pages(db: Rocksdb.Db, prefix: Bytes, limit: Int) -> Result[List[List[Rocksdb.Entry]]]
  pages: List[List[Rocksdb.Entry]] = []
  page = try Rocksdb.scan(db, prefix, limit: limit)
  while !page.empty?
    pages = pages.push(page)
    page = try Rocksdb.scan(db, prefix, some(page[page.size - 1].key), limit)
  end

  ok(pages)
end

def pages_are(ctx: BDD.Context, args: List[String]) -> BDD.Context
  pages = using(ctx, MAIN) do |db| all_pages(db, hex(args[1]), args[0].to_i!) end
  shown = pages.map(&keys_of).join(", ")
  BDD.assert(ctx, shown == args[2], "the pages are #{shown}")
end

def page_after(ctx: BDD.Context, args: List[String]) -> BDD.Context
  page = using(ctx, MAIN) do |db| Rocksdb.scan(db, hex(args[0]), some(hex(args[1]))) end
  BDD.assert(ctx, keys_of(page) == args[2], "the page is #{keys_of(page)}")
end

def page_fails(ctx: BDD.Context, args: List[String]) -> BDD.Context
  result = using(ctx, MAIN) do |db| ok(Rocksdb.scan(db, hex(""), limit: args[0].to_i!)) end
  fails_as(ctx, result, args[1])
end

def make_checkpoint(ctx: BDD.Context, args: List[String]) -> BDD.Context
  using(ctx, MAIN) do |db| Rocksdb.checkpoint(db, path_of(ctx, args[0])) end
  ctx
end

def checkpoint_fails(ctx: BDD.Context, args: List[String]) -> BDD.Context
  result = using(ctx, MAIN) do |db| ok(Rocksdb.checkpoint(db, path_of(ctx, args[0]))) end
  fails_as(ctx, result, args[1])
end

def second_open(ctx: BDD.Context, args: List[String]) -> BDD.Context
  Dir.mkdir(path_of(ctx, "other")).unwrap!
  using(ctx, MAIN) do |_db|
    try File.symlink(path_of(ctx, MAIN), path_of(ctx, LINK))
    ok(open_fails(ctx, args))
  end
end

def damage(ctx: BDD.Context, args: List[String]) -> BDD.Context
  File.write_text(path_of(ctx, "#{MAIN}/#{args[0]}"), "damaged").unwrap!
  ctx
end

def lose(ctx: BDD.Context, args: List[String]) -> BDD.Context
  Path.remove(path_of(ctx, "#{MAIN}/#{args[0]}")).unwrap!
  ctx
end

def table?(file: String) -> Bool = file.end_with?(".sst")

def keep_tables(ctx: BDD.Context, _args: List[String]) -> BDD.Context
  files = Dir.list(path_of(ctx, MAIN)).unwrap!
  for file in files.filter(->(name) { !table?(name) })
    Path.remove(path_of(ctx, "#{MAIN}/#{file}")).unwrap!
  end

  BDD.assert(ctx, files.any?(&table?), "the database has no table")
end

def damage_tables(ctx: BDD.Context, _args: List[String]) -> BDD.Context
  tables = Dir.list(path_of(ctx, MAIN)).unwrap!.filter(&table?)
  for table in tables
    path = path_of(ctx, "#{MAIN}/#{table}")
    bytes = File.binread(path).unwrap!
    File.replace(path, Bytes.concat([hex("ffffffffffffffff"), bytes.slice(8, bytes.size - 8)])).unwrap!
  end

  BDD.assert(ctx, !tables.empty?, "the database has no table")
end

def read_fails(ctx: BDD.Context, args: List[String]) -> BDD.Context
  fails_as(ctx, read(path_of(ctx, MAIN), hex(args[0])), args[1])
end

# RocksDB finds a damaged part in the open or in the get.
def read(path: String, key: Bytes) -> Result[Optional[Bytes]]
  db = try Rocksdb.open(path)
  value = Rocksdb.get(db, key)
  try Rocksdb.close(db)
  value
end

def folder_with_file(ctx: BDD.Context, args: List[String]) -> BDD.Context
  Dir.mkdir(path_of(ctx, args[0])).unwrap!
  File.write_text(path_of(ctx, "#{args[0]}/#{args[1]}"), "text").unwrap!
  ctx
end

def has_file(ctx: BDD.Context, args: List[String]) -> BDD.Context
  BDD.assert(ctx, File.read_text(path_of(ctx, "#{args[0]}/#{args[1]}")) == ok("text"), "the file is gone")
end

def open_nul(ctx: BDD.Context, args: List[String]) -> BDD.Context
  open_fails(ctx, ["a#{String.from_bytes(hex("00")).unwrap!}b", args[0]])
end

def open_few_descriptors(ctx: BDD.Context, args: List[String]) -> BDD.Context
  return BDD.skip(ctx, "Windows has no limit of file descriptors") if System.os() == "windows"

  script = "ulimit -n 256; exec agentica specs/fixtures/descriptors.agc \"$0\""
  child = Process.spawn_captured("sh", ["-c", script, path_of(ctx, "few")]).unwrap!
  printed = Process.output(child, 20_000).unwrap!.stdout.strip
  BDD.assert(ctx, printed == args[0], "it printed #{printed}")
end

def open_fails(ctx: BDD.Context, args: List[String]) -> BDD.Context
  fails_as(ctx, Rocksdb.open(path_of(ctx, args[0])), args[1])
end

def open_under_file(ctx: BDD.Context, args: List[String]) -> BDD.Context
  File.write_text(path_of(ctx, "file"), "text").unwrap!
  open_fails(ctx, ["file/database", args[0]])
end

def closed_calls(ctx: BDD.Context, args: List[String]) -> BDD.Context
  db = Rocksdb.open(path_of(ctx, MAIN)).unwrap!
  Rocksdb.close(db).unwrap!
  Rocksdb.close(db).unwrap!
  fails_as(fails_as(ctx, Rocksdb.get(db, hex("01")), args[0]), Rocksdb.scan(db, hex("")), args[0])
end

def write_until_closed(ctx: BDD.Context, args: List[String]) -> BDD.Context
  db = Rocksdb.open(path_of(ctx, MAIN)).unwrap!
  writers = (0...args[0].to_i!).to_a.map do |_| Task.spawn(&keep_writing, db) end
  Task.sleep(50)
  Rocksdb.close(db).unwrap!
  BDD.set(ctx, ENDINGS, JSON.from(writers.map(->(writer) { Task.await(writer) })))
end

def keep_writing(db: Rocksdb.Db) -> String
  result: Result[Void] = ok()
  while result.ok?
    result = Rocksdb.put(db, "key".bytes, "value".bytes)
  end

  case result
    ok(_) -> "no error"
    error(failure) -> failure.kind
  end
end

def ended_with(ctx: BDD.Context, args: List[String]) -> BDD.Context
  endings = JSON.encode(BDD.get(ctx, ENDINGS).unwrap!)
  BDD.assert(ctx, endings == JSON.encode([args[0], args[0], args[0], args[0]]), "they ended with #{endings}")
end

def task_without_close(ctx: BDD.Context, args: List[String]) -> BDD.Context
  path = path_of(ctx, args[0])
  task = Task.spawn do
    db = Rocksdb.open(path).unwrap!
    Rocksdb.put(db, hex(args[1]), hex(args[2])).unwrap!
  end

  Task.await(task)
  wait_closed(ctx, path, Time.monotonic_ms() + 10_000)
end

# A thread closes the database after the end of its task.
def wait_closed(ctx: BDD.Context, path: String, deadline: Int) -> BDD.Context
  case Rocksdb.open(path)
    ok(db) -> BDD.assert(ctx, Rocksdb.close(db).ok?, "cannot close it")
    error(failure) if failure.kind == "rocksdb.locked" and Time.monotonic_ms() < deadline ->
      Task.sleep(10)
      wait_closed(ctx, path, deadline)
    error(failure) -> BDD.assert(ctx, false, failure.message)
  end
end

# The service gives the next number that the writer printed, and kills it when asked to.
def start_writer(ctx: BDD.Context, args: List[String]) -> BDD.Context
  writer = Process.spawn("agentica", ["specs/fixtures/writer.agc", path_of(ctx, args[0])]).unwrap!
  kept = BDD.keep(ctx, WRITER) do |request|
    if JSON.bool(request).unwrap!
      try Process.signal(writer, System.Signal.Kill)
    end

    ok(JSON.from(try Process.read_line(writer, 20_000)))
  end

  BDD.call(kept, WRITER, JSON.from(false)).unwrap!
  kept
end

def kill_writer(ctx: BDD.Context, args: List[String]) -> BDD.Context
  for _ in 1...args[0].to_i!
    ctx = BDD.set(ctx, ACKNOWLEDGED, BDD.call(ctx, WRITER, JSON.from(false)).unwrap!)
  end

  last = BDD.call(ctx, WRITER, JSON.from(true))
  while last.ok?
    ctx = BDD.set(ctx, ACKNOWLEDGED, last.unwrap!)
    last = BDD.call(ctx, WRITER, JSON.from(false))
  end

  ctx
end

def whole_batches(ctx: BDD.Context, args: List[String]) -> BDD.Context
  acknowledged = JSON.string(BDD.get(ctx, ACKNOWLEDGED).unwrap!).unwrap!.to_i!
  first = using(ctx, args[0]) do |db| all_pages(db, "a".bytes, 1000) end
  second = using(ctx, args[0]) do |db| all_pages(db, "b".bytes, 1000) end
  counts = [first, second].map(->(pages) { pages.map(->(page) { page.size }).sum })
  BDD.assert(ctx, counts[0] >= acknowledged and counts[0] == counts[1], "#{acknowledged} acknowledged, kept #{counts}")
end
