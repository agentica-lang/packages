## The term and the vote of a member, in the file `vote` of its directory: the 4 bytes of the crc32 of the body
## (big-endian), then the `Term` bytes of `Vote`. The file is written whole beside the old one and renamed over it with
## `Path.replace`, which fsyncs the new file, renames it and then fsyncs the directory (on POSIX), so a power loss
## leaves the old vote or the new one. A directory with no file has term 0 and no vote.

import Binary from "std/binary"
import Types from "../../types"

struct Vote
  term: Int
  voted_for: Optional[String]
end

## The vote that the directory holds. No file is no vote; a file that cannot be read, or is not a vote, is
## `raft.corrupt`: a member that read it as no vote could vote twice in a term.
def load(dir: String) -> Result[Vote]
  path = file_of(dir)
  read = File.binread(path, IO_MS)
  if not read.ok?
    return ok(Vote(term: 0, voted_for: none)) if kind_of(read) == "io.not_found"

    return error("raft: the vote file #{path} cannot be read: #{read.message}", kind: Types.CORRUPT)
  end

  bytes = read.unwrap!
  return error("raft: the vote file #{path} is too short", kind: Types.CORRUPT) if bytes.size < CRC
  return error("raft: the vote file #{path} is damaged", kind: Types.CORRUPT) if not sound?(bytes)

  case Term.decode(bytes.drop(CRC), Vote)
    ok(vote) -> ok(vote)
    error(e) -> error("raft: the vote file #{path} is not a vote: #{e.message}", kind: Types.CORRUPT)
  end
end

## Makes the vote durable: it is on the disk, and in the directory, when this returns.
def save(dir: String, vote: Vote) -> Result[Void]
  body = try Term.encode(vote)
  crc = Binary.write_u32_be(try (try Zlib.crc32(body)).to_uint32)
  part = "#{file_of(dir)}.tmp"
  try write_part(part, Bytes.concat([crc, body]))
  replaced = Path.replace(part, file_of(dir), IO_MS)
  if not replaced.ok?
    _ = Path.remove(part, IO_MS)
  end

  replaced
end

private

CRC = 4
IO_MS = 30_000

def file_of(dir: String) -> String = "#{dir}/vote"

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

def write_part(path: String, bytes: Bytes) -> Result[Void]
  File.open(path, "write", IO_MS) do |file| File.write_bytes(file, bytes, IO_MS) end
end
