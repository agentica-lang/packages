## The record format of the log on disk: one entry is one record, and a file holds records one after another.
##
## A record is `length` (4 bytes), `crc` (4 bytes) and `body`, the `Term` bytes of the entry, with both numbers unsigned
## and big-endian (the order of `Binary.frame`, and of a hex dump). The crc is `Zlib.crc32` over the 4 bytes of the
## length and then the body, so a damaged length is caught as a damaged body is, and a record of zeros (what a file
## system can leave after a crash) is never whole, as the crc of four zero bytes is not 0. A body is 1 byte to
## `MAX_BODY`, the largest number of 3 bytes: the bound is checked before anything is read, so a garbage length costs
## nothing, and the first byte of a length is always 0. There is no magic or version byte: the stream is what follows
## the header of its file, which the disk store owns.
##
## `decode_all` reports facts and does not judge them. It reads the whole records from the start and stops at the first
## bytes that are not one; `Decoded.tail` says what is there: `Clean` (nothing is left), `Torn` (bad bytes, and no whole
## record starts after them) or `Hole` (bad bytes, and a whole record starts after them). A bad record is never an
## error, and nothing after it is read as an entry. The search for a whole record after the bad bytes is a diagnostic
## with a bound: it looks only at the starts within `SCAN` bytes after the start of the bad record, and only for a
## record with a body of up to `SCAN` bytes, so a long zero or random tail costs a few thousand steps and never more
## than the same size of crc work; a whole record farther away is not seen, and the tail is `Torn`.
##
## The policy of the disk store (P2.2), which owns the files:
##
## - A sealed segment (its file and its directory entry were fsynced) with any tail but `Clean` is corrupt: nothing
##   was left unsynced in it.
## - The active (last) segment is the only one a crash can tear. After a power loss the file system may keep later
##   blocks of an unsynced batch and lose earlier ones, which gives a `Hole`; the unsynced tail was never acknowledged
##   and is expendable, as in etcd, Postgres, SQLite and ra. So the store truncates the file at `offset`, fsyncs it,
##   opens it for appends, and logs a warning with the number of bytes dropped and whether a hole was seen. The fsync
##   after the truncate comes before the first append: a lost truncate would bring the stale bytes back.
##
## `raft.corrupt` is for a whole record, whose crc proves that it was written whole, that is wrong: a body that is not
## an entry, an index below 1, an index that is not the one after the record before, or a term below that of the record
## before (the terms of a log never fall). Such a record can only be a bug, a stale record that a lost truncate left, or
## damage that the crc missed, wherever it is in the stream.

import Binary from "std/binary"
import Types from "../types"

## The most `Term` bytes in a record. Far above a frame of the network (`max_bytes` of the core is 256 KiB).
MAX_BODY = 16_777_215

## The most bytes after a bad record that `decode_all` searches for a whole record, and the most body of that record.
SCAN = 1_048_576

## What follows the whole records of a stream.
enum Tail
  Clean
  Torn
  Hole
end

## What `decode_all` reads: the entries of the valid prefix, the number of bytes that prefix takes (where a store cuts
## its file) and what follows it.
struct Decoded
  entries: List[Types.Entry]
  offset: Int
  tail: Tail
end

## The record of an entry. A body over `MAX_BODY` is `raft.too_large`.
def encode(entry: Types.Entry) -> Result[Bytes]
  body = try Term.encode(entry)
  if body.size > MAX_BODY
    return error("raft: an entry of #{body.size} bytes is over the record limit of #{MAX_BODY}", kind: Types.TOO_LARGE)
  end

  length = Binary.write_u32_be(try body.size.to_uint32)
  crc = Binary.write_u32_be(try (try checksum(length, body)).to_uint32)
  ok(Bytes.concat([length, crc, body]))
end

## The entries of the whole records at the start of a stream, as above, with consecutive indexes from the first one. It
## never halts, whatever the bytes.
def decode_all(bytes: Bytes) -> Result[Decoded]
  entries: List[Types.Entry] = []
  at = 0
  while true
    case try frame_at(bytes, at, MAX_BODY)
      Frame.End -> return ok(Decoded(entries: entries, offset: at, tail: Tail.Clean))
      Frame.Bad -> return ok(Decoded(entries: entries, offset: at, tail: try tail_of(bytes, at)))
      Frame.Whole(body, next) ->
        entry = try entry_of(body, at)
        try follows(entries, entry, at)
        entries = entries.push(entry)
        at = next
    end
  end

  error("raft: unreachable", kind: Types.CORRUPT)
end

private

HEADER = 8
# `Zlib.crc32` takes at most 1 MiB a call.
CRC_CHUNK = 1_048_576
ZEROS = Bytes.from_list(List.repeat(0, 256)).unwrap!

enum Frame
  End
  Bad
  Whole(Bytes, Int)
end

def checksum(length: Bytes, body: Bytes) -> Result[Int]
  crc = try Zlib.crc32(length)
  at = 0
  while at < body.size
    crc = try Zlib.crc32(body.slice(at, (body.size - at).clamp(0, CRC_CHUNK)), crc)
    at = at + CRC_CHUNK
  end

  ok(crc)
end

# What the bytes at `at` are: the end of the stream, a whole record (its body and where the next one starts) or
# anything else.
def frame_at(bytes: Bytes, at: Int, most: Int) -> Result[Frame]
  left = bytes.size - at
  return ok(Frame.End) if left == 0
  return ok(Frame.Bad) if left < HEADER

  size = (try Binary.read_u32_be(bytes, at)).to_i
  return ok(Frame.Bad) if size == 0 or size > most or size > left - HEADER

  body = bytes.slice(at + HEADER, size)
  wanted = (try Binary.read_u32_be(bytes, at + 4)).to_i
  return ok(Frame.Bad) if wanted != try checksum(bytes.slice(at, 4), body)

  ok(Frame.Whole(body, at + HEADER + size))
end

# Whether a whole record starts in the `SCAN` starts after `at`. A length is below 2^24, so a record starts at a zero
# byte, and one of the next three bytes is not zero: the scan jumps over a run of zeros, and from one zero byte to the
# next.
def tail_of(bytes: Bytes, at: Int) -> Result[Tail]
  stop = [bytes.size - HEADER, at + 1 + SCAN].min.unwrap_or(0)
  start = at + 1
  while start < stop
    run = (bytes.size - start).clamp(0, ZEROS.size)
    if bytes.slice(start, run) == ZEROS.take(run)
      start = start + run - 3
    else
      case bytes.index(0, start)
        some(found) if found < stop ->
          return ok(Tail.Hole) if try whole?(bytes, found)

          start = found + 1

        _ -> return ok(Tail.Torn)
      end
    end
  end

  ok(Tail.Torn)
end

def whole?(bytes: Bytes, at: Int) -> Result[Bool]
  case try frame_at(bytes, at, SCAN)
    Frame.Whole(_, _) -> ok(true)
    _ -> ok(false)
  end
end

def entry_of(body: Bytes, at: Int) -> Result[Types.Entry]
  case Term.decode(body, Types.Entry)
    ok(entry) -> ok(entry)
    error(e) -> error("raft: the record at byte #{at} is not an entry: #{e.message}", kind: Types.CORRUPT)
  end
end

# `entry.index - 1` cannot overflow once the index is known to be at least 1.
def follows(entries: List[Types.Entry], entry: Types.Entry, at: Int) -> Result[Void]
  return error("raft: the record at byte #{at} has the index #{entry.index}", kind: Types.CORRUPT) if entry.index < 1

  return ok() if entries.empty?

  before = entries.last
  if before.index != entry.index - 1
    message = "raft: the record at byte #{at} has the index #{entry.index} after #{before.index}"
    return error(message, kind: Types.CORRUPT)
  end

  return ok() if entry.term >= before.term

  error("raft: the record at byte #{at} has the term #{entry.term} after #{before.term}", kind: Types.CORRUPT)
end
