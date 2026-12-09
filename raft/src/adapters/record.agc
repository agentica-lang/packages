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
## `decode_all` reads a whole stream. A record is whole when its header and body are there and its crc matches. At the
## first record that is not whole, what is after it says what happened:
##
## - No whole record starts at any later offset: a crash left a torn tail (a partial record, zeros or garbage) or
##   damaged the last record. The stream is cut there, and `Decoded.offset` says where.
## - A whole record starts at a later offset (every offset after the start of the bad record is tried, as its length
##   cannot be trusted): the bad record is in the middle of the log, and that is `raft.corrupt`. Nothing is skipped.
##
## The rule fails closed, so a limit of it is an error and never a wrong entry. A write that a crash cut may leave a
## hole before the later blocks of the same batch (the file system does not order them): the later records are whole,
## and the open stops with `raft.corrupt` for the operator. A tail that holds a whole record inside the data of an
## entry (a command that is itself a record stream) is the same. In the other direction, two damaged records in a row at
## the end, with no whole one after them, are cut together.
##
## A whole record whose body is not an entry, whose index is below 1 or is not the one after the record before is
## `raft.corrupt` wherever it is: its crc proves that it was written whole, so it is not a torn write.

import Binary from "std/binary"
import Types from "../types"

## The most `Term` bytes in a record. Far above a frame of the network (`max_bytes` of the core is 256 KiB).
MAX_BODY = 16_777_215

## What `decode_all` reads: the entries of the valid prefix, and the number of bytes that prefix takes, which is where
## a store cuts its file when it is less than the size of the stream.
struct Decoded
  entries: List[Types.Entry]
  offset: Int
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

## The entries of a stream of records, up to the first record that is not whole when it is the tail, as above. The
## entries have consecutive indexes from the first one. It never halts, whatever the bytes.
def decode_all(bytes: Bytes) -> Result[Decoded]
  entries: List[Types.Entry] = []
  at = 0
  while true
    case try frame_at(bytes, at)
      Frame.End -> return ok(Decoded(entries: entries, offset: at))
      Frame.Bad -> return cut(bytes, at, entries)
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
def frame_at(bytes: Bytes, at: Int) -> Result[Frame]
  left = bytes.size - at
  return ok(Frame.End) if left == 0
  return ok(Frame.Bad) if left < HEADER

  size = (try Binary.read_u32_be(bytes, at)).to_i
  return ok(Frame.Bad) if size == 0 or size > MAX_BODY or size > left - HEADER

  body = bytes.slice(at + HEADER, size)
  wanted = (try Binary.read_u32_be(bytes, at + 4)).to_i
  return ok(Frame.Bad) if wanted != try checksum(bytes.slice(at, 4), body)

  ok(Frame.Whole(body, at + HEADER + size))
end

# The stream is cut at `at` when no whole record starts after it, and corrupt when one does. A length is below 2^24, so
# a record starts at a zero byte: the scan jumps from one zero byte to the next.
def cut(bytes: Bytes, at: Int, entries: List[Types.Entry]) -> Result[Decoded]
  last = bytes.size - HEADER
  later = bytes.index(0, at + 1)
  while true
    case later
      some(start) if start < last ->
        case try frame_at(bytes, start)
          Frame.Whole(_, _) ->
            message = "raft: the record at byte #{at} is damaged and a whole record follows at byte #{start}"
            return error(message, kind: Types.CORRUPT)

          Frame.End -> later = none
          Frame.Bad -> later = bytes.index(0, start + 1)
        end

      _ -> return ok(Decoded(entries: entries, offset: at))
    end
  end

  error("raft: unreachable", kind: Types.CORRUPT)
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

  return ok() if entries.empty? or entries.last.index == entry.index - 1

  message = "raft: the record at byte #{at} has the index #{entry.index} after #{entries.last.index}"
  error(message, kind: Types.CORRUPT)
end
