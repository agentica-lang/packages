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
