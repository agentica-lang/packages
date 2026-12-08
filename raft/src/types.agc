## The records and error kinds that the modules of the package share.
##
## Commands travel as bytes: a package cannot encode a type variable, so the state machine of the user carries its own
## codec (`Machine.encode` and `decode`) and the log holds what it wrote.

# The error kinds: a caller branches on the kind, never on the message.
TOO_LARGE = "raft.too_large"
CORRUPT = "raft.corrupt"
ARGUMENT = "raft.argument"
NOT_LEADER = "raft.not_leader"
TIMEOUT = "raft.timeout"
CLOSED = "raft.closed"
UNKNOWN = "raft.unknown"
BUSY = "raft.busy"
# Every kind above, for the code that gets one from outside and keeps only the ones that it knows.
KINDS = Set.new([TOO_LARGE, CORRUPT, ARGUMENT, NOT_LEADER, TIMEOUT, CLOSED, UNKNOWN, BUSY])

enum EntryKind
  Command
  Noop
  Config
end

## One entry of the log. As in the paper, indexes start at 1 and an entry carries the term of the leader that made it.
struct Entry
  index: Int
  term: Int
  kind: EntryKind
  data: Bytes
end

## What a member is now in the group.
enum Role
  Follower
  Candidate
  Leader
end

## A look at a member for an operator: its role and term, the leader it knows (itself when it leads, none during an
## election), the last index it knows to be committed and the last one its state machine applied (the same today: the member
## applies what it learns is committed in the same step).
struct Status
  role: Role
  term: Int
  leader: Optional[String]
  commit: Int
  applied: Int
end
