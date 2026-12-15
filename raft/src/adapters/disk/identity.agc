## The uid of a directory, in the file `uid` of it, as a record of `Framed`: 32 hex digits made when the storage first
## opens an empty directory, and never made again. A directory that holds data of raft 0.2.0 and no such file has
## none (""), and stays so, as its member is held by its name. A file that cannot be read or is not a uid is
## `raft.corrupt`: a member that took a new uid for it would be another member under the same name.

import Logger from "std/logger"
import Framed from "framed"
import Segments from "segments"
import Types from "../../types"

## The uid that the directory holds, "" when it has no file.
def load(dir: String) -> Result[String]
  path = file_of(dir)
  case try Framed.read(path, "uid")
    some(body) ->
      case String.from_bytes(body)
        ok(text) if valid?(text) -> ok(text)
        _ -> error("raft: the uid file #{path} does not hold a uid", kind: Types.CORRUPT)
      end

    none -> ok("")
  end
end

## Makes the uid of an empty directory durable (the file and its directory are fsynced when this returns), so a member
## sends nothing before it. A directory that has the file keeps it. One that has data of a member (`Segments.data?`)
## and no file is of raft 0.2.0: it stays with none, with a warning, as its member is held by its name. Any other file
## (`lost+found`, a lock, a `uid.tmp` that a crash left) is not data.
def ensure(dir: String) -> Result[Void]
  return ok() if not (try load(dir)).empty?

  if try holds_data?(dir)
    Logger.warning("raft: the directory holds data and no uid, so its member has none", {"dir": dir})
    return ok()
  end

  Framed.write(file_of(dir), OpenSSL.Random.hex(16).bytes)
end

private

DIGITS = 32

def file_of(dir: String) -> String = "#{dir}/uid"

def valid?(text: String) -> Bool = text.size == DIGITS and text.bytes.to_a.all?(->(byte) { hex?(byte) })

def hex?(byte: Int) -> Bool = (byte >= 48 and byte <= 57) or (byte >= 97 and byte <= 102)

def holds_data?(dir: String) -> Result[Bool] = ok((try Dir.list(dir, 30_000)).any?(&Segments.data?))
