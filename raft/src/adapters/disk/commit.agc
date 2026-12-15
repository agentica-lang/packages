## The commit index of a member, and whether the group removed it, in the file `commit` of its directory, as a record of
## `Framed`. It is a hint that may be behind: a file that is missing, or cannot be read or is damaged, is no commit (0)
## and a warning, never an error, as a member that knows less applies more and campaigns longer, and neither breaks
## what it promised. A directory of raft 0.2.0 has no such file.

import Logger from "std/logger"
import Framed from "framed"

struct Commit
  index: Int
  removed: Bool
end

## The commit that the directory holds.
def load(dir: String) -> Commit
  none_kept = Commit(index: 0, removed: false)
  case Framed.read(file_of(dir), "commit")
    ok(some(body)) ->
      case Term.decode(body, Commit)
        ok(commit) -> commit
        error(e) ->
          Logger.warning("raft: the commit file is not a commit and is ignored", {"dir": dir, "error": e.message})
          none_kept
      end

    ok(none) -> none_kept
    error(e) ->
      Logger.warning("raft: the commit file is ignored", {"dir": dir, "error": e.message})
      none_kept
  end
end

## Makes the commit durable.
def save(dir: String, commit: Commit) -> Result[Void] = Framed.write(file_of(dir), try Term.encode(commit))

private

def file_of(dir: String) -> String = "#{dir}/commit"
