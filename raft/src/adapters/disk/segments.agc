## The log of the disk store in segment files of one directory. A segment is `NNNNNNNNNNNNNNNNNNNN.log`, with the index
## of its first entry in 20 digits, so the order of the names is the order of the log, and its bytes are the records of
## `Record`. The last segment is the active one: the only one that is written, and the only one that a crash can tear.
## A segment is sealed when the next one is made: it is fsynced, and then the directory is, before a byte goes to the
## next, so a sealed segment is whole in its directory, with nothing left in the cache.
##
## std has no `fsync` of a directory, but `Path.replace` fsyncs the one that holds its target after the rename, on
## POSIX. `sync_dir` renames a small file over another in the directory to get that: the one way to make a new or a
## deleted file durable in its directory.

import Logger from "std/logger"
import ChunkedIo from "chunked_io"
import Record from "../record"
import Snapshot from "snapshot"
import Types from "../../types"

## The segments of a log: the first index of each, the number of the last entry and the open active segment.
struct Segments
  private

  dir: String
  limit: Int
  firsts: List[Int]
  last: Int
  size: Int
  active: File.Handle
end

## An entry as a record, with its index.
struct Encoded
  index: Int
  bytes: Bytes
end

## What `recover` found: the segments, open for appends, and the entries of the log.
struct Recovered
  segments: Segments
  entries: List[Types.Entry]
end

## The records of `entries`. An entry over the limit of a record is `raft.too_large`.
def encode(entries: List[Types.Entry]) -> Result[List[Encoded]]
  records: List[Encoded] = []
  for entry in entries
    records = records.push(Encoded(index: entry.index, bytes: try Record.encode(entry)))
  end

  ok(records)
end

## Reads the segments of `dir` (made if it is not there) by the policy of `Record`: a sealed segment must be whole, the
## active one is cut at the first bad record, with a warning. A log that is not one is `raft.corrupt`: a segment that
## does not start where the one before ended, one that is not what its name says, one that is empty and not the last.
## The first segment starts at 1, or at or below the index after the `snapshot` (the segments below it may not have
## been deleted yet, and the entries in them are not given). A log that the snapshot has replaced, because it ends
## below it or the snapshot dropped it (a `Tail.Drop` that was cut short), is deleted with a warning. An empty
## directory gets its first segment.
def recover(dir: String, limit: Int, snapshot: Optional[Snapshot.Stored]) -> Result[Recovered]
  try Dir.mkdir(dir, IO_MS)
  names = try Dir.list(dir, IO_MS)
  for name in names.select(&leftover?)
    try Path.remove("#{dir}/#{name}", IO_MS)
  end

  base = snapshot.map(->(held) { held.snapshot.index }).unwrap_or(0)
  firsts = try firsts_of(names)
  return fresh(dir, limit, base) if firsts.empty?

  if firsts[0] > base + 1
    return error(
      "raft: the first segment #{name_of(firsts[0])} starts after the entry #{base} that precedes the log",
      kind: Types.CORRUPT,
    )
  end

  entries: List[Types.Entry] = []
  size = 0
  for at in 0...firsts.size
    sealed = at < firsts.size - 1
    found = try read_segment(dir, firsts, at, sealed, entries)
    entries = entries + found.entries
    size = found.offset
  end

  last = firsts[0] - 1 + entries.size
  if replaced?(snapshot, firsts[0], last)
    Logger.warning(
      "raft: the disk store deleted the log that its snapshot replaced",
      {"snapshot_index": base.to_s, "last": last.to_s},
    )

    for first in firsts.reverse
      try Path.remove(path_of(dir, first), IO_MS)
    end

    try sync_dir(dir)
    return fresh(dir, limit, base)
  end

  active = try File.open(path_of(dir, firsts.last), "append", IO_MS)
  segments = Segments(dir: dir, limit: limit, firsts: firsts, last: last, size: size, active: active)
  ok(Recovered(segments: segments, entries: entries.select(->(entry) { entry.index > base })))
end

## Appends the records, which carry the indexes after the last one, rolling to a new segment when the active one is
## over the limit. Nothing is durable until `sync`; a segment that is left behind is, as it is sealed.
def append(segments: Segments, records: List[Encoded]) -> Result[Segments]
  if not records.empty? and records[0].index != segments.last + 1
    message = "raft: the disk store has #{segments.last} entries and was given an entry at #{records[0].index}"
    return error(message, kind: Types.ARGUMENT)
  end

  held = segments
  waiting: List[Bytes] = []
  waiting_size = 0
  for record in records
    if held.size + waiting_size >= held.limit
      held = try flush(held, waiting)
      waiting = []
      waiting_size = 0
      held = try roll(held, record.index)
    end

    waiting = waiting.push(record.bytes)
    waiting_size = waiting_size + record.bytes.size
    held = held.with(last: record.index)
    if waiting_size >= ChunkedIo.CHUNK
      held = try flush(held, waiting)
      waiting = []
      waiting_size = 0
    end
  end

  flush(held, waiting)
end

## Deletes the entries after `after`, and makes that durable (the rewrite of a file is, and so is `sync_dir`) before
## the caller appends: a stale record that came back would be a log that never was.
def cut(segments: Segments, after: Int) -> Result[Segments]
  return ok(segments) if after >= segments.last

  try File.close(segments.active, IO_MS)
  dir = segments.dir
  kept = segments.firsts.select(->(first) { first <= after })
  for first in segments.firsts.select(->(first) { first > after }).reverse
    try Path.remove(path_of(dir, first), IO_MS)
  end

  if kept.empty?
    active = try create(dir, after + 1)
    return ok(segments.with(firsts: [after + 1], last: after, size: 0, active: active))
  end

  path = path_of(dir, kept.last)
  bytes = try ChunkedIo.read_all(path)
  found = try Record.decode_all(bytes)
  if found.tail != Record.Tail.Clean
    return error("raft: the segment #{path} is damaged: it cannot be cut", kind: Types.CORRUPT)
  end

  offset = 0
  for entry in found.entries.take(after - kept.last + 1)
    offset = offset + (try Record.encode(entry)).size
  end

  if offset < bytes.size
    try rewrite(path, bytes.take(offset))
  end

  try sync_dir(dir)
  active = try File.open(path, "append", IO_MS)
  ok(segments.with(firsts: kept, last: after, size: offset, active: active))
end

## Drops what a snapshot that is durable replaces: with `Tail.Keep` the segments that hold only entries at or below its
## index, oldest first, so that what is left is always a log that starts at or below the index after it; with
## `Tail.Drop` all the segments, newest first, and the log starts again after the snapshot. The deletes are durable when
## this returns (`sync_dir`).
def trim(segments: Segments, snapshot: Types.Snapshot, tail: Types.Tail) -> Result[Segments]
  if tail == Types.Tail.Keep and segments.last < snapshot.index
    message = "raft: the disk store has #{segments.last} entries and cannot keep those after #{snapshot.index}"
    return error(message, kind: Types.ARGUMENT)
  end

  return restart_after(segments, snapshot.index) if tail == Types.Tail.Drop or segments.last == snapshot.index

  below = segments.firsts.drop(1).take_while(->(next_first) { next_first <= snapshot.index + 1 }).size
  for first in segments.firsts.take(below)
    try Path.remove(path_of(segments.dir, first), IO_MS)
  end

  try sync_dir(segments.dir)
  ok(segments.with(firsts: segments.firsts.drop(below)))
end

## Makes what was appended durable.
def sync(segments: Segments) -> Result[Void] = File.sync(segments.active, IO_MS)

def close(segments: Segments) -> Result[Void] = File.close(segments.active, IO_MS)

## Whether a file of a directory is one that a storage wrote with data of a member: a vote, a commit, a snapshot, a
## segment of the log (whole or not) or the mark of the directory. What it makes to be thrown away (`leftover?`), its
## lock, its uid, and what else a directory may hold (`lost+found` of a new volume) are not.
def data?(name: String) -> Bool = DATA.include?(name) or name.end_with?(SEGMENT)

private

# The files of a directory that hold what a member kept, by name (the segments end in `.log`).
DATA = ["vote", "commit", Snapshot.FILE, DIR_MARK]

SEGMENT = ".log"
IO_MS = 30_000
TEMP = ".tmp"
DIGITS = 20
ZEROS = "0" * DIGITS
DIR_MARK = ".sync"

struct Found
  entries: List[Types.Entry]
  offset: Int
end

# What a rewrite or `sync_dir` that was cut short leaves. The `vote.tmp` of `Vote` is not here: a vote is saved by the
# member while the writer recovers, and the next save overwrites it.
def leftover?(name: String) -> Bool
  name.end_with?("#{SEGMENT}#{TEMP}") or name == "#{DIR_MARK}#{TEMP}" or name == "#{Snapshot.FILE}#{TEMP}"
end

def name_of(first: Int) -> String
  digits = first.to_s
  "#{ZEROS.slice(0, DIGITS - digits.length)}#{digits}#{SEGMENT}"
end

def path_of(dir: String, first: Int) -> String = "#{dir}/#{name_of(first)}"

# The first indexes of the segments in `names`, in order. A name that ends in `.log` and is not a segment is a mistake
# of an operator, and a log that skips a file would be worse than one that does not start.
def firsts_of(names: List[String]) -> Result[List[Int]]
  firsts: List[Int] = []
  for name in names.select(->(name) { name.end_with?(SEGMENT) })
    first = name.slice(0, name.length - SEGMENT.length).to_i
    if not first.ok? or name_of(first.unwrap!) != name
      return error("raft: #{name} is not the name of a segment", kind: Types.CORRUPT)
    end

    firsts = firsts.push(first.unwrap!)
  end

  ok(firsts.sort)
end

def read_segment(dir: String, firsts: List[Int], at: Int, sealed: Bool, before: List[Types.Entry]) -> Result[Found]
  first = firsts[at]
  path = path_of(dir, first)
  bytes = try ChunkedIo.read_all(path)
  found = try Record.decode_all(bytes)
  try check(path, first, firsts[0] + before.size, sealed, before, found)
  if found.tail != Record.Tail.Clean and not sealed
    dropped = bytes.size - found.offset
    hole = found.tail == Record.Tail.Hole
    Logger.warning(
      "raft: the disk store cut the bad end of its last segment",
      {"segment": name_of(first), "dropped_bytes": dropped.to_s, "hole": hole.to_s},
    )

    try rewrite(path, bytes.take(found.offset))
  end

  ok(Found(entries: found.entries, offset: found.offset))
end

def check(
  path: String,
  first: Int,
  expected: Int,
  sealed: Bool,
  before: List[Types.Entry],
  found: Record.Decoded,
) -> Result[Void]
  if first != expected
    return error("raft: the segment #{path} starts at #{first}, after #{expected - 1} entries", kind: Types.CORRUPT)
  end

  if sealed and found.tail != Record.Tail.Clean
    return error("raft: the segment #{path} is damaged but it is not the last", kind: Types.CORRUPT)
  end

  if sealed and found.entries.empty?
    return error("raft: the segment #{path} is empty but it is not the last", kind: Types.CORRUPT)
  end

  return ok() if found.entries.empty?

  if found.entries[0].index != first
    return error("raft: the segment #{path} starts with the entry #{found.entries[0].index}", kind: Types.CORRUPT)
  end

  if not before.empty? and found.entries[0].term < before.last.term
    return error("raft: the segment #{path} has a term below the one before it", kind: Types.CORRUPT)
  end

  ok()
end

# The directory has no segments or has only the first one of a log that starts after `base`.
def fresh(dir: String, limit: Int, base: Int) -> Result[Recovered]
  active = try create(dir, base + 1)
  segments = Segments(dir: dir, limit: limit, firsts: [base + 1], last: base, size: 0, active: active)
  ok(Recovered(segments: segments, entries: []))
end

# The log does not reach the snapshot, or the snapshot dropped it: a `Tail.Drop` deletes every segment before it makes
# the first one after the snapshot, and the oldest segment of a log starts at or below the snapshot before it.
def replaced?(snapshot: Optional[Snapshot.Stored], first: Int, last: Int) -> Bool
  case snapshot
    none -> false
    some(held) -> last < held.snapshot.index or (held.tail == Types.Tail.Drop and first <= held.snapshot.index)
  end
end

# Every segment is deleted, newest first, and the log starts again at `base`.
def restart_after(segments: Segments, base: Int) -> Result[Segments]
  try File.close(segments.active, IO_MS)
  for first in segments.firsts.reverse
    try Path.remove(path_of(segments.dir, first), IO_MS)
  end

  try sync_dir(segments.dir)
  active = try create(segments.dir, base + 1)
  ok(segments.with(firsts: [base + 1], last: base, size: 0, active: active))
end

def flush(segments: Segments, waiting: List[Bytes]) -> Result[Segments]
  return ok(segments) if waiting.empty?

  bytes = Bytes.concat(waiting)
  try ChunkedIo.write_chunks(segments.active, bytes)
  ok(segments.with(size: segments.size + bytes.size))
end

# Seals the active segment and starts the one that begins at `first`.
def roll(segments: Segments, first: Int) -> Result[Segments]
  try File.sync(segments.active, IO_MS)
  try File.close(segments.active, IO_MS)
  active = try create(segments.dir, first)
  ok(segments.with(firsts: segments.firsts.push(first), size: 0, active: active))
end

# A new empty segment, in its directory before anything is written to it.
def create(dir: String, first: Int) -> Result[File.Handle]
  file = try File.open(path_of(dir, first), "append", IO_MS)
  try sync_dir(dir)
  ok(file)
end

# The file with `bytes` in its place, whole or not at all, and fsynced with its directory.
def rewrite(path: String, bytes: Bytes) -> Result[Void]
  part = "#{path}#{TEMP}"
  try File.open(part, "write", IO_MS) do |file| ChunkedIo.write_chunks(file, bytes) end

  Path.replace(part, path, IO_MS)
end

# The directory is fsynced after the rename of `Path.replace`, so what was made or deleted in it before is durable.
def sync_dir(dir: String) -> Result[Void]
  part = "#{dir}/#{DIR_MARK}#{TEMP}"
  try File.write_text(part, "", IO_MS)
  Path.replace(part, "#{dir}/#{DIR_MARK}", IO_MS)
end
