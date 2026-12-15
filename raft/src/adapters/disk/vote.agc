## The term and the vote of a member, in the file `vote` of its directory, as a record of `Framed` (a crc32, then the
## `Term` bytes of `Vote`). A directory with no file has term 0 and no vote.

import Framed from "framed"
import Types from "../../types"

struct Vote
  term: Int
  voted_for: Optional[String]
end

## The vote that the directory holds. No file is no vote; a file that cannot be read, or is not a vote, is
## `raft.corrupt`: a member that read it as no vote could vote twice in a term.
def load(dir: String) -> Result[Vote]
  path = file_of(dir)
  case try Framed.read(path, "vote")
    some(body) ->
      case Term.decode(body, Vote)
        ok(vote) -> ok(vote)
        error(e) -> error("raft: the vote file #{path} is not a vote: #{e.message}", kind: Types.CORRUPT)
      end

    none -> ok(Vote(term: 0, voted_for: none))
  end
end

## Makes the vote durable: it is on the disk, and in the directory, when this returns.
def save(dir: String, vote: Vote) -> Result[Void] = Framed.write(file_of(dir), try Term.encode(vote))

private

def file_of(dir: String) -> String = "#{dir}/vote"
