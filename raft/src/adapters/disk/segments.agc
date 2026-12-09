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
import Record from "../record"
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
## The first segment starts at 1. An empty directory gets its first segment.
def recover(dir: String, limit: Int) -> Result[Recovered]
  try Dir.mkdir(dir, IO_MS)
  names = try Dir.list(dir, IO_MS)
  for name in names.select(&leftover?)
    try Path.remove("#{dir}/#{name}", IO_MS)
  end

  firsts = try firsts_of(names)
  if firsts.empty?
    active = try create(dir, 1)
    return ok(
      Recovered(
        segments: Segments(dir: dir, limit: limit, firsts: [1], last: 0, size: 0, active: active),
        entries: [],
      ),
    )
  end

  entries: List[Types.Entry] = []
  size = 0
  for at in 0...firsts.size
    sealed = at < firsts.size - 1
    found = try read_segment(dir, firsts[at], sealed, entries)
    entries = entries + found.entries
    size = found.offset
  end

  active = try File.open(path_of(dir, firsts.last), "append", IO_MS)
  segments = Segments(dir: dir, limit: limit, firsts: firsts, last: entries.size, size: size, active: active)
  ok(Recovered(segments: segments, entries: entries))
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
    if waiting_size >= CHUNK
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
    active = try create(dir, 1)
    return ok(segments.with(firsts: [1], last: 0, size: 0, active: active))
  end

  path = path_of(dir, kept.last)
  bytes = try read_all(path)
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

## Makes what was appended durable.
def sync(segments: Segments) -> Result[Void] = File.sync(segments.active, IO_MS)

def close(segments: Segments) -> Result[Void] = File.close(segments.active, IO_MS)

private

SEGMENT = ".log"
IO_MS = 30_000
TEMP = ".tmp"
# `File.write_bytes` and `File.read_bytes` take up to 1 MiB.
CHUNK = 1_048_576
DIGITS = 20
ZEROS = "0" * DIGITS
DIR_MARK = ".sync"

struct Found
  entries: List[Types.Entry]
  offset: Int
end

# What a rewrite or `sync_dir` that was cut short leaves. The `vote.tmp` of `Vote` is not here: a vote is saved by the
# member while the writer recovers, and the next save overwrites it.
def leftover?(name: String) -> Bool = name.end_with?("#{SEGMENT}#{TEMP}") or name == "#{DIR_MARK}#{TEMP}"

def name_of(first: Int) -> String
  digits = first.to_s
  "#{ZEROS.slice(0, DIGITS - digits.length)}#{digits}#{SEGMENT}"
end

def path_of(dir: String, first: Int) -> String = "#{dir}/#{name_of(first)}"

# The first indexes of the segments in `names`, in order. A name that ends in `.log` and is not a segment is a
# mistake of
# an operator, and a log with a file missing would be worse than one that does not start.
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

def read_segment(dir: String, first: Int, sealed: Bool, before: List[Types.Entry]) -> Result[Found]
  path = path_of(dir, first)
  bytes = try read_all(path)
  found = try Record.decode_all(bytes)
  try check(path, first, sealed, before, found)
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

def check(path: String, first: Int, sealed: Bool, before: List[Types.Entry], found: Record.Decoded) -> Result[Void]
  if first != before.size + 1
    return error("raft: the segment #{path} starts at #{first}, after #{before.size} entries", kind: Types.CORRUPT)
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

def flush(segments: Segments, waiting: List[Bytes]) -> Result[Segments]
  return ok(segments) if waiting.empty?

  bytes = Bytes.concat(waiting)
  try write_chunks(segments.active, bytes)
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

def read_all(path: String) -> Result[Bytes]
  File.open(path, "read", IO_MS) do |file|
    parts: List[Bytes] = []
    while true
      part = try File.read_bytes(file, CHUNK, IO_MS)
      break if part.empty?

      parts = parts.push(part)
    end

    ok(Bytes.concat(parts))
  end
end

def write_chunks(file: File.Handle, bytes: Bytes) -> Result[Void]
  at = 0
  while at < bytes.size
    try File.write_bytes(file, bytes.slice(at, (bytes.size - at).clamp(0, CHUNK)), IO_MS)
    at = at + CHUNK
  end

  ok()
end

# The file with `bytes` in its place, whole or not at all, and fsynced with its directory.
def rewrite(path: String, bytes: Bytes) -> Result[Void]
  part = "#{path}#{TEMP}"
  try File.open(part, "write", IO_MS) do |file| write_chunks(file, bytes) end

  Path.replace(part, path, IO_MS)
end

# The directory is fsynced after the rename of `Path.replace`, so what was made or deleted in it before is durable.
def sync_dir(dir: String) -> Result[Void]
  part = "#{dir}/#{DIR_MARK}#{TEMP}"
  try File.write_text(part, "", IO_MS)
  Path.replace(part, "#{dir}/#{DIR_MARK}", IO_MS)
end
