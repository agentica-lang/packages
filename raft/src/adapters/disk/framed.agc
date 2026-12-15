## A small file that holds one record: the 4 bytes of the crc32 of the body (big-endian), then the body. It is written
## whole beside the old one and renamed over it with `Path.replace`, which fsyncs the new file, renames it and then
## fsyncs the directory (on POSIX), so a power loss leaves the old record or the new one.

import Binary from "std/binary"
import Types from "../../types"

## The body of the file, or none when there is no file. A file that cannot be read, is too short or does not match its
## crc32 is `raft.corrupt`; `what` names the record in the error.
def read(path: String, what: String) -> Result[Optional[Bytes]]
  read = File.binread(path, IO_MS)
  if not read.ok?
    return ok(none) if kind_of(read) == "io.not_found"

    return error("raft: the #{what} file #{path} cannot be read: #{read.message}", kind: Types.CORRUPT)
  end

  bytes = read.unwrap!
  return error("raft: the #{what} file #{path} is too short", kind: Types.CORRUPT) if bytes.size < CRC
  return error("raft: the #{what} file #{path} is damaged", kind: Types.CORRUPT) if not sound?(bytes)

  ok(some(bytes.drop(CRC)))
end

## Makes the record durable: it is on the disk, and in the directory, when this returns.
def write(path: String, body: Bytes) -> Result[Void]
  crc = Binary.write_u32_be(try (try Zlib.crc32(body)).to_uint32)
  part = "#{path}.tmp"
  try File.open(part, "write", IO_MS) do |file| File.write_bytes(file, Bytes.concat([crc, body]), IO_MS) end

  replaced = Path.replace(part, path, IO_MS)
  if not replaced.ok?
    _ = Path.remove(part, IO_MS)
  end

  replaced
end

private

CRC = 4
IO_MS = 30_000

def kind_of[T](result: Result[T]) -> String
  case result
    ok(_) -> ""
    error(e) -> e.kind
  end
end

def sound?(bytes: Bytes) -> Bool
  wanted = Binary.read_u32_be(bytes, 0)
  crc = Zlib.crc32(bytes.drop(CRC))
  wanted.ok? and crc.ok? and wanted.unwrap!.to_i == crc.unwrap!
end
