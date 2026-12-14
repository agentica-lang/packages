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
UNSUPPORTED_VERSION = "raft.unsupported_version"
# The version that a group has before its first `Version` entry: 0, which every machine supports.
MACHINE_VERSION = 0
# The kinds that a peer may send as the answer to a forwarded call, for the code that gets one from outside and keeps
# only the ones that it knows. `UNSUPPORTED_VERSION` is not one: a member that ends with it answers no call, so a peer
# that sends it is wrong, and the caller gets `raft.unknown`.
KINDS = Set.new([TOO_LARGE, CORRUPT, ARGUMENT, NOT_LEADER, TIMEOUT, CLOSED, UNKNOWN, BUSY])

## A `Version` entry holds the version that the group applies its commands under from its index on (see `Versions`).
enum EntryKind
  Command
  Noop
  Config
  Version
end

## One entry of the log. As in the paper, indexes start at 1 and an entry carries the term of the leader that made it.
struct Entry
  index: Int
  term: Int
  kind: EntryKind
  data: Bytes
end

## The state machine of the user at `index`, as its own bytes: what a snapshot replaces the log up to and including
## `index` with. `term` is the term of the entry at `index`, and `members` the members of the group then.
## `machine_version` is the version that the group applied its commands under at `index`, which `restore` gets, so that
## a machine of a newer version reads the snapshot of an older one.
struct Snapshot
  index: Int
  term: Int
  members: List[String]
  bytes: Bytes
  machine_version: Int = MACHINE_VERSION
end

## What a storage keeps of the log after it saves a snapshot: `Keep` the entries after the snapshot (the log has the
## entry at `snapshot.index`, with its term), or `Drop` them all, for a log that the snapshot replaces (it is shorter
## than the snapshot, or has another entry at its index).
enum Tail
  Keep
  Drop
end

## What a member is now in the group.
enum Role
  Follower
  Candidate
  Leader
end

## A look at a member for an operator: its role and term, the leader it knows (itself when it leads, none during an
## election), the last index it knows to be committed and the last one its state machine applied (the same today: the member
## applies what it learns is committed in the same step), and the version of the group at that index, which an operator
## reads to see that a rolling upgrade is done.
struct Status
  role: Role
  term: Int
  leader: Optional[String]
  commit: Int
  applied: Int
  version: Int
end
