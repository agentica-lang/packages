## The disk of a member on files: one directory for the member, with the term and the vote in `vote` and the
## log in segments (`disk/vote`, `disk/segments`). `Disk.storage(dir)` is the storage port; a directory belongs to one
## storage at a time (a lock file), and a member that runs on it has what it kept across the restart of its program.
##
## One writer task owns the files of the log: `write` encodes its entries (in the task of the member) and queues them,
## and the writer takes everything that is queued, writes it, fsyncs once, and then calls the `done` of each write in
## the order of the writes. So a batch of writes costs one fsync, and a write is reported only when it is on the disk.
## A disk that fails (a write or an fsync that gives an error) ends the store: the writer logs it, the writes that were
## not reported never are, and every call after it is `raft.closed`, so the member ends instead of waiting for them.
## What `fsync` left in an unknown state is not retried.
##
## What is durable, and when:
##
## - `save_vote` returns after the vote is fsynced in a new file, which is renamed over the old one, and the directory
##   is fsynced (`Path.replace`).
## - A `write` is reported (its `done`) after the fsync of the active segment, with every earlier segment sealed:
##   fsynced, and its directory entry too (see `disk/segments`). A write that cuts the log makes the cut durable first,
##   by the fsync of a rewritten segment and of the directory, as stale records that came back would be a log that
##   never was.
## - `save_commit` is queued behind the writes and is not durable when it returns: the writer keeps the latest pair
##   and writes the file `commit` (as the vote, `disk/commit`) at most once a second while it changes, when no job has
##   come for a second, before a `load` and at `close`. It is never in the fsync of the entries, and it is written
##   after them, so it is never ahead of the log on the disk. A kill loses at most the last second of it, and a
##   member that was removed in that second does not know it on its next start (see `Raft.start`).
## - `close` waits for the writes that it accepted, so they are durable, and their `done` was called, when it returns.
##
## A power loss leaves the log as the last fsync made it, plus maybe some of the later bytes of the active segment,
## which `load` cuts (see `Record`). The directory itself is made by `Dir.mkdir`, which std does not fsync in its
## parent: create it before you rely on the store (as the one `mkdir` of a deploy), or the first seconds of a new
## directory may be lost with it. The fsync of a directory is that of `Path.replace`, which is none on Windows, and a
## failure of it is not reported by std.
##
## `uid` is the data of the directory (`disk/identity`): the first open of an empty directory makes the file `uid` and
## fsyncs it and the directory before the storage is given, so the member has it before its first message, and a crash
## after it finds the same one. A directory with data and no such file (raft 0.2.0) has none and keeps none. Copy no
## directory of a member to another machine to start a second member: the copy has the same uid, and the group would
## see one member.
##
## `load` gives the commit that the file holds (0 for a directory of raft 0.2.0, or a file that is missing or damaged,
## with a warning), whatever the log is; the member refuses a commit past it.
##
## `Disk.storage` is `raft.corrupt` for a uid file that is damaged or cannot be read, and never makes a new uid for it.
## `load` is `raft.corrupt` for a sealed segment that is not whole, a gap or an overlap of the indexes, or a vote file
## that is damaged or cannot be read (only a missing one is no vote): the log was damaged after it was made durable,
## and nothing here repairs it. The operator keeps the directory and does not edit the segments by hand. Starting
## the member on an empty directory is a member with no memory: it may vote again in a term in which it voted (see
## the page of the package for when that is acceptable).

import Log from "../core/log"
import Ports from "../ports"
import Commit from "disk/commit"
import Identity from "disk/identity"
import Segments from "disk/segments"
import Snapshot from "disk/snapshot"
import Types from "../types"
import Vote from "disk/vote"
import Logger from "std/logger"

## `segment_bytes` is the size at which the active segment is sealed and the next one is started (a segment may be over
## it by a batch). A smaller segment is a smaller rewrite when a follower cuts its log, a larger one fewer files.
## `commit_ms` is the longest that a change of the commit index that `save_commit` gave waits for its file (it goes at
## once on `load` and `close`): a longer time is fewer files, and more of the commit lost to a kill.
struct Options
  segment_bytes: Int = 16_777_216
  commit_ms: Int = 1_000
end

## The storage on the directory `dir`, made if it is not there. An error is `raft.argument` for a bad option or a
## directory that another storage holds, or what the disk says. The writer is a task of the caller, so make the storage
## in the task that closes it; close it when the member is not going to run (`Raft.start` closes it after an ok).
def storage(dir: String, options: Options = Options()) -> Result[Ports.Storage]
  if options.segment_bytes < 1
    return error("raft: segment_bytes is #{options.segment_bytes}, it must be at least 1", kind: Types.ARGUMENT)
  end

  if options.commit_ms < 1
    return error("raft: commit_ms is #{options.commit_ms}, it must be at least 1", kind: Types.ARGUMENT)
  end

  # Unbounded: `write` must never wait, and what is queued is bounded by what the member has in flight.
  jobs: Channel[Job] = Channel.new()
  started: Channel[Bool] = Channel.new(1)
  flags: ATS[String, Int] = ATS.new()
  writer = Writer(
    dir: dir,
    limit: options.segment_bytes,
    commit_ms: options.commit_ms,
    jobs: jobs,
    started: started,
    flags: flags,
  )

  task = Task.spawn(&serve, writer)
  case started.recv(OPEN_MS)
    ok(_) -> nil
    error(e) ->
      jobs.close
      _ = Task.await(task)
      return error(e)
  end

  disk = Disk(dir: dir, jobs: jobs, flags: flags, task: task)
  ok(
    Ports.Storage(
      load: -> { load(disk) },
      save_vote: ->(term: Int, vote: Optional[String]) { save_vote(disk, term, vote) },
      write: ->(after: Optional[Int], entries: List[Types.Entry], done: Fn[Void]) {
        write(disk, after, entries, done)
      },
      save_snapshot: ->(snapshot: Types.Snapshot, tail: Types.Tail, done: Fn[Void]) {
        save_snapshot(disk, snapshot, tail, done)
      },
      save_commit: ->(index: Int, removed: Bool) { save_commit(disk, index, removed) },
      failed: -> { broken?(disk) },
      close: -> { close(disk) },
    ),
  )
end

private

IO_MS = 30_000
OPEN_MS = 60_000
# Recovery reads the whole log.
LOAD_MS = 600_000
SEND_MS = 1_000
IDLE_MS = 60_000
FAILED = "failed"
# The last index that the caller has handed over, so that a write that does not follow the log is refused at once, and
# the index of the last snapshot that it has.
LAST = "last"
SNAPSHOT = "snapshot"
# What the writer keeps of the commit it was given and has not written: the pair, and the time of the last write.
DIRTY = "dirty"
COMMIT_INDEX = "commit"
COMMIT_REMOVED = "removed"
COMMIT_AT = "commit_at"
COMMIT_FAILING = "commit_failing"

struct Disk
  dir: String
  jobs: Channel[Job]
  flags: ATS[String, Int]
  task: Task[Result[Void]]
end

struct Found
  snapshot: Optional[Snapshot.Stored]
  recovered: Segments.Recovered
end

enum Job
  Write(Optional[Int], List[Segments.Encoded], Fn[Void])
  Snapshot(Types.Snapshot, Types.Tail, Fn[Void])
  Load(Channel[Result[Ports.Saved]])
  Commit(Int, Bool)
end

struct Writer
  dir: String
  limit: Int
  commit_ms: Int
  jobs: Channel[Job]
  started: Channel[Bool]
  flags: ATS[String, Int]
end

def closed() -> Result[Void] = error("raft: the disk store is closed", kind: Types.CLOSED)

# The writer ended with no one asking it to, as a crash would end it: the store is as failed as after an error.
def broken?(disk: Disk) -> Bool = disk.flags.get(FAILED).ok? or (not disk.jobs.closed? and not disk.task.alive?)

def usable(disk: Disk) -> Result[Void]
  return closed() if disk.jobs.closed? or broken?(disk)

  ok()
end

def submit(disk: Disk, job: Job) -> Result[Void]
  try usable(disk)
  case disk.jobs.send(job, SEND_MS)
    ok(_) -> ok()
    error(_) -> closed()
  end
end

def load(disk: Disk) -> Result[Ports.Saved]
  reply: Channel[Result[Ports.Saved]] = Channel.new(1)
  try submit(disk, Job.Load(reply))
  case reply.recv(LOAD_MS)
    ok(result) ->
      saved = try result
      disk.flags.put(LAST, Log.last_index(saved.log))
      disk.flags.put(SNAPSHOT, Log.base_index(saved.log))
      ok(saved)

    error(_) -> error("raft: the disk store did not answer a load", kind: Types.CLOSED)
  end
end

def save_vote(disk: Disk, term: Int, vote: Optional[String]) -> Result[Void]
  try usable(disk)
  Vote.save(disk.dir, Vote.Vote(term: term, voted_for: vote))
end

# The commit is a hint: a store that cannot take it is closed or failed, which the member sees by its other calls.
def save_commit(disk: Disk, index: Int, removed: Bool) -> Void
  if usable(disk).ok?
    _ = disk.jobs.send(Job.Commit(index, removed), SEND_MS)
  end
end

def write(disk: Disk, after: Optional[Int], entries: List[Types.Entry], done: Fn[Void]) -> Result[Void]
  try usable(disk)
  try follows(disk, after, entries)
  try submit(disk, Job.Write(after, try Segments.encode(entries), done))
  remember(disk, after, entries)
  ok()
end

def save_snapshot(disk: Disk, snapshot: Types.Snapshot, tail: Types.Tail, done: Fn[Void]) -> Result[Void]
  try usable(disk)
  try replaces(disk, snapshot, tail)
  try submit(disk, Job.Snapshot(snapshot, tail, done))
  disk.flags.put(SNAPSHOT, snapshot.index)
  case tail
    Types.Tail.Keep -> nil
    Types.Tail.Drop -> disk.flags.put(LAST, snapshot.index)
  end

  ok()
end

# A snapshot goes past the one before it, and a tail that is kept is there. Before a load the store knows neither.
def replaces(disk: Disk, snapshot: Types.Snapshot, tail: Types.Tail) -> Result[Void]
  last = disk.flags.get(LAST)
  past = disk.flags.get(SNAPSHOT)
  if past.ok? and snapshot.index <= past.unwrap!
    return error("raft: a snapshot at #{snapshot.index} is not past the one at #{past.unwrap!}", kind: Types.ARGUMENT)
  end

  if tail == Types.Tail.Keep and last.ok? and last.unwrap! < snapshot.index
    return error(
      "raft: the log ends at #{last.unwrap!}, so the entries after a snapshot at #{snapshot.index} cannot be kept",
      kind: Types.ARGUMENT,
    )
  end

  ok()
end

# Before a load the store does not know the log, so only a cut that is given can be checked.
def follows(disk: Disk, after: Optional[Int], entries: List[Types.Entry]) -> Result[Void]
  known = disk.flags.get(LAST)
  return ok() if not known.ok? and after.none?

  base = after.unwrap_or(known.unwrap_or(0))
  if (
    base < disk.flags.get(SNAPSHOT).unwrap_or(0) or
    (known.ok? and base > known.unwrap!) or
    not Log.consecutive?(base, entries)
  )
    return error(
      "raft: a write of #{entries.size} entries after #{base} does not follow the log",
      kind: Types.ARGUMENT,
    )
  end

  ok()
end

def remember(disk: Disk, after: Optional[Int], entries: List[Types.Entry]) -> Void
  if not entries.empty?
    disk.flags.put(LAST, entries.last.index)
  elsif after.some?
    disk.flags.put(LAST, after.unwrap!)
  end
end

# Refuses later calls, waits for what was accepted and for the writer to free its files and its lock.
def close(disk: Disk) -> Void
  disk.jobs.close
  _ = Task.await(disk.task)
  nil
end

# The writer task: it owns the lock, the files of the log and every `done`.
def serve(writer: Writer) -> Result[Void]
  case lock(writer.dir)
    ok(_) ->
      case Identity.ensure(writer.dir)
        ok(_) ->
          _ = writer.started.send(true, SEND_MS)
          work(writer)

        error(e) ->
          writer.started.close(e)
          error(e)
      end

    error(e) ->
      writer.started.close(e)
      error(e)
  end
end

# The lock file is held while the task lives: a second storage on the directory is refused.
def lock(dir: String) -> Result[File.Handle]
  try Dir.mkdir(dir, IO_MS)
  file = try File.open("#{dir}/lock", "append", IO_MS)
  if not try File.try_lock(file, IO_MS)
    _ = File.close(file, IO_MS)
    return error("raft: the directory #{dir} is held by another storage", kind: Types.ARGUMENT)
  end

  ok(file)
end

def work(writer: Writer) -> Result[Void]
  state: Optional[Segments.Segments] = none
  while true
    first = writer.jobs.recv(wait_ms(writer))
    if not first.ok?
      break if writer.jobs.closed? and writer.jobs.empty?

      write_commit(writer, true)
      next
    end

    state = run(writer, state, drain(writer.jobs, [first.unwrap!]))
    write_commit(writer, false)
  end

  write_commit(writer, true)

  case state
    some(segments) -> _ = Segments.close(segments)
    none -> nil
  end

  ok()
end

def wait_ms(writer: Writer) -> Int
  if writer.flags.has_key?(DIRTY)
    writer.commit_ms
  else
    IDLE_MS
  end
end

def flag(on: Bool) -> Int
  if on
    1
  else
    0
  end
end

# The commit that was given and is not on the disk yet: written when `forced` or when `commit_ms` have passed since the
# last time, so a stream of writes that keeps changing it costs one file in that time. It goes after the entries of the
# batch, which `run` has fsynced, so the file is never ahead of them. A write that fails is no failure of the store, as
# the file is a hint: it stays pending and goes again every `commit_ms`, with one warning when it starts to fail and
# one when it works again.
def write_commit(writer: Writer, forced: Bool) -> Void
  now = Time.monotonic_ms()
  if writer.flags.has_key?(DIRTY) and not writer.flags.get(FAILED).ok? and (forced or due?(writer, now))
    commit = Commit.Commit(
      index: writer.flags.get(COMMIT_INDEX).unwrap_or(0),
      removed: writer.flags.get(COMMIT_REMOVED).unwrap_or(0) == 1,
    )

    writer.flags.put(COMMIT_AT, now)
    case Commit.save(writer.dir, commit)
      ok(_) ->
        writer.flags.delete(DIRTY)
        if writer.flags.has_key?(COMMIT_FAILING)
          writer.flags.delete(COMMIT_FAILING)
          Logger.warning("raft: the commit file is written again", {"dir": writer.dir})
        end

      error(e) ->
        if not writer.flags.has_key?(COMMIT_FAILING)
          writer.flags.put(COMMIT_FAILING, 1)
          Logger.warning(
            "raft: the commit file was not written, it will be tried again",
            {"dir": writer.dir, "error": e.message},
          )
        end
    end
  end
end

def due?(writer: Writer, now: Int) -> Bool = now - writer.flags.get(COMMIT_AT).unwrap_or(0) >= writer.commit_ms

# Everything that is queued now, after the first job.
def drain(jobs: Channel[Job], taken: List[Job]) -> List[Job]
  found = taken
  while true
    more = jobs.recv(0)
    break if not more.ok?

    found = found.push(more.unwrap!)
  end

  found
end

# The jobs in order, with one fsync for the writes that are not reported yet: a `Load` first reports them, so it
# sees them.
def run(writer: Writer, state: Optional[Segments.Segments], jobs: List[Job]) -> Optional[Segments.Segments]
  current = state
  waiting: List[Fn[Void]] = []
  for job in jobs
    if writer.flags.get(FAILED).ok?
      refuse(job)
      next
    end

    case job
      Job.Write(after, records, done) ->
        case apply(writer, current, after, records)
          ok(segments) ->
            current = some(segments)
            waiting = waiting.push(done)

          error(e) -> fail(writer, e)
        end

      Job.Snapshot(snapshot, tail, done) ->
        report(writer, current, waiting)
        waiting = []
        current = snapshot_done(writer, current, snapshot, tail, done)

      Job.Load(reply) ->
        report(writer, current, waiting)
        waiting = []
        write_commit(writer, true)
        current = recover(writer, current, reply)

      Job.Commit(index, removed) ->
        writer.flags.put(COMMIT_INDEX, index)
        writer.flags.put(COMMIT_REMOVED, flag(removed))
        writer.flags.put(DIRTY, 1)
    end
  end

  report(writer, current, waiting)
  current
end

# A load that was queued before the store failed is answered, and a write is dropped.
def refuse(job: Job) -> Void
  case job
    Job.Load(reply) -> _ = reply.send(error("raft: the disk store failed", kind: Types.CLOSED), SEND_MS)
    Job.Write(_, _, _) -> nil
    Job.Snapshot(_, _, _) -> nil
    Job.Commit(_, _) -> nil
  end
end

def apply(
  writer: Writer,
  current: Optional[Segments.Segments],
  after: Optional[Int],
  records: List[Segments.Encoded],
) -> Result[Segments.Segments]
  segments = try opened(writer, current)

  trimmed = case after
    some(index) -> try Segments.cut(segments, index)
    none -> segments
  end

  Segments.append(trimmed, records)
end

# The snapshot is durable (a file and its directory) before the segments below it are deleted, and only then reported.
def snapshot_done(
  writer: Writer,
  current: Optional[Segments.Segments],
  snapshot: Types.Snapshot,
  tail: Types.Tail,
  done: Fn[Void],
) -> Optional[Segments.Segments]
  case stored(writer, current, snapshot, tail)
    ok(segments) ->
      done.call()
      some(segments)

    error(e) ->
      fail(writer, e)
      current
  end
end

def stored(
  writer: Writer,
  current: Optional[Segments.Segments],
  snapshot: Types.Snapshot,
  tail: Types.Tail,
) -> Result[Segments.Segments]
  segments = try opened(writer, current)
  try Snapshot.save(writer.dir, snapshot, tail)
  Segments.trim(segments, snapshot, tail)
end

# The segments in use, or the ones that the directory holds when a write comes before a load.
def opened(writer: Writer, current: Optional[Segments.Segments]) -> Result[Segments.Segments]
  case current
    some(held) -> ok(held)
    none ->
      snapshot = try Snapshot.load(writer.dir)
      ok((try Segments.recover(writer.dir, writer.limit, snapshot)).segments)
  end
end

# One fsync for the writes of the batch, then their reports in the order of the writes.
def report(writer: Writer, current: Optional[Segments.Segments], waiting: List[Fn[Void]]) -> Void
  case current
    some(held) if not waiting.empty? and not writer.flags.get(FAILED).ok? ->
      case Segments.sync(held)
        ok(_) -> waiting.each(->(done) { done.call() })
        error(e) -> fail(writer, e)
      end

    _ -> nil
  end
end

# The store ends: nothing that is not reported yet will be, and a call to it is `raft.closed`.
def fail(writer: Writer, e: Error) -> Void
  Logger.err(
    "raft: the disk store failed and takes no more writes",
    {"dir": writer.dir, "kind": e.kind, "error": e.message},
  )

  writer.flags.put(FAILED, 1)
end

def recover(
  writer: Writer,
  current: Optional[Segments.Segments],
  reply: Channel[Result[Ports.Saved]],
) -> Optional[Segments.Segments]
  case current
    some(held) -> _ = Segments.close(held)
    none -> nil
  end

  case found(writer)
    ok(found) ->
      snapshot = found.snapshot.map(->(stored) { stored.snapshot })
      _ = reply.send(saved(writer.dir, snapshot, found.recovered.entries), SEND_MS)
      some(found.recovered.segments)

    error(e) ->
      _ = reply.send(error(e), SEND_MS)
      none
  end
end

def found(writer: Writer) -> Result[Found]
  snapshot = try Snapshot.load(writer.dir)
  ok(Found(snapshot: snapshot, recovered: try Segments.recover(writer.dir, writer.limit, snapshot)))
end

def saved(dir: String, snapshot: Optional[Types.Snapshot], entries: List[Types.Entry]) -> Result[Ports.Saved]
  vote = try Vote.load(dir)
  base = case snapshot
    some(held) -> Log.based(held.index, held.term)
    none -> Log.empty()
  end

  commit = Commit.load(dir)
  uid = try Identity.load(dir)
  ok(
    Ports.Saved(
      term: vote.term,
      voted_for: vote.voted_for,
      log: Log.append(base, entries),
      snapshot: snapshot,
      commit: commit.index,
      removed: commit.removed,
      uid: uid,
    ),
  )
end
