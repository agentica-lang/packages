## The snapshot of a member in the file `snapshot` of its directory: the 4 bytes of the crc32 of the body (big-endian),
## then the `Term` bytes of a `Stored`, as the vote is. The file is written whole beside the old one and
## renamed over it with `Path.replace`, which fsyncs the new file, renames it and then fsyncs the directory (on POSIX),
## so a power loss leaves the old snapshot or the new one. A directory with no file has no snapshot.

import Binary from "std/binary"
import ChunkedIo from "chunked_io"
import Types from "../../types"

## The name of the file in the directory.
FILE = "snapshot"

## A snapshot and what it did to the log: a load tells a `Tail.Drop` that was cut short by it, not by the terms, since
## a `Tail.Keep` is told by the index only.
struct Stored
  snapshot: Types.Snapshot
  tail: Types.Tail
end

## The snapshot that the directory holds, or none. A file of raft 0.2.0, whose members were names, is read with no
## members: the options of the member say which they are. A file that cannot be read, is not whole (its crc) or is not a
## snapshot is `raft.corrupt`: a member that read it as none would start from an empty state with a log that begins
## after it.
def load(dir: String) -> Result[Optional[Stored]]
  path = file_of(dir)
  read = ChunkedIo.read_all(path)
  if not read.ok?
    return ok(none) if kind_of(read) == "io.not_found"

    return error("raft: the snapshot file #{path} cannot be read: #{read.message}", kind: Types.CORRUPT)
  end

  bytes = read.unwrap!
  return error("raft: the snapshot file #{path} is too short", kind: Types.CORRUPT) if bytes.size < CRC
  return error("raft: the snapshot file #{path} is damaged", kind: Types.CORRUPT) if not sound?(bytes)

  case Term.decode(bytes.drop(CRC), Stored)
    ok(stored) -> ok(some(stored))
    error(e) ->
      case Term.decode(bytes.drop(CRC), Old)
        ok(old) -> ok(some(upgraded(old)))
        error(_) -> error("raft: the snapshot file #{path} is not a snapshot: #{e.message}", kind: Types.CORRUPT)
      end
  end
end

## Makes the snapshot durable: it is on the disk, and in the directory, when this returns.
def save(dir: String, snapshot: Types.Snapshot, tail: Types.Tail) -> Result[Void]
  body = try Term.encode(Stored(snapshot: snapshot, tail: tail))
  crc = Binary.write_u32_be(try (try checksum(body)).to_uint32)
  part = "#{file_of(dir)}.tmp"
  try File.open(part, "write", IO_MS) do |file| ChunkedIo.write_chunks(file, Bytes.concat([crc, body])) end

  replaced = Path.replace(part, file_of(dir), IO_MS)
  if not replaced.ok?
    _ = Path.remove(part, IO_MS)
  end

  replaced
end

private

CRC = 4
IO_MS = 30_000

# The shape of raft 0.2.0: the members of the group were names.
struct OldSnapshot
  index: Int
  term: Int
  members: List[String]
  bytes: Bytes
  machine_version: Int
end

struct Old
  snapshot: OldSnapshot
  tail: Types.Tail
end

def upgraded(old: Old) -> Stored
  held = old.snapshot
  made = Types.Snapshot(
    index: held.index,
    term: held.term,
    members: [],
    bytes: held.bytes,
    machine_version: held.machine_version,
  )

  Stored(snapshot: made, tail: old.tail)
end

def file_of(dir: String) -> String = "#{dir}/#{FILE}"

# The crc32 of bytes that may be over what `Zlib.crc32` takes at a time, which chains from the one before.
def checksum(bytes: Bytes) -> Result[Int]
  crc = 0
  at = 0
  while at < bytes.size
    crc = try Zlib.crc32(bytes.slice(at, (bytes.size - at).clamp(0, ChunkedIo.CHUNK)), crc)
    at = at + ChunkedIo.CHUNK
  end

  ok(crc)
end

def kind_of[T](result: Result[T]) -> String
  case result
    ok(_) -> ""
    error(e) -> e.kind
  end
end

def sound?(bytes: Bytes) -> Bool
  wanted = Binary.read_u32_be(bytes, 0)
  crc = checksum(bytes.drop(CRC))
  wanted.ok? and crc.ok? and wanted.unwrap!.to_i == crc.unwrap!
end
