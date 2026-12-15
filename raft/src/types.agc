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
# A change of the members that the leader cannot start yet: another is not committed, or no entry of its term is.
CHANGE_NOT_PERMITTED = "raft.change_not_permitted"
# An addition of a name that the group has under another uid: the data of a name is replaced by a removal and
# an addition.
ALREADY_MEMBER = "raft.already_member"
UNSUPPORTED_VERSION = "raft.unsupported_version"
# A member whose storage says that the group removed it: it never starts again on that storage.
REMOVED = "raft.removed"
# A member that starts as one that the group lists under its name with other data: its storage is not the one of that
# member.
IDENTITY = "raft.identity"
# The version that a group has before its first `Version` entry: 0, which every machine supports.
MACHINE_VERSION = 0
# The most bytes of a uid of a storage; it has letters, digits, `-`, `_` and `.` (see `uid?`).
UID_BYTES = 64
# The most bytes of the name of a member that is added: any bytes but control ones and the space.
NAME_BYTES = 255
NAME_TEXT = "raft: not a name of a member: 1 to 255 bytes, none a control character or a space"
# The kinds that a peer may send as the answer to a forwarded call, for the code that gets one from outside and keeps
# only the ones that it knows. `UNSUPPORTED_VERSION` is not one: a member that ends with it answers no call, so a peer
# that sends it is wrong, and the caller gets `raft.unknown`.
KINDS = Set.new([
  TOO_LARGE, CORRUPT, ARGUMENT, NOT_LEADER, TIMEOUT, CLOSED, UNKNOWN, BUSY, CHANGE_NOT_PERMITTED, ALREADY_MEMBER,
])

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

## How a member takes part in the group, as in ra. A `Voter` counts in elections, commits and reads. A `NonVoter` gets
## the log and applies it (so it holds the version of the group back) but is not counted. A `Promotable` is a `NonVoter`
## that becomes a `Voter` once its match index reaches its `target` (a later change of the members does it).
enum Membership
  Voter
  Promotable
  NonVoter
end

## A member of a group in a `Config` entry and in a snapshot. `uid` names the data of the member, so that the same
## `name` on a fresh storage is another member: a vote and a reply count only from the `uid` of the record, and a
## record with no `uid` (the members of the options of `Raft.start`, and the data of 0.2.0) is not checked. A change
## never alters the `uid` of a member that stays: the data of a name is replaced by removing it and adding it again.
struct Member
  name: String
  membership: Membership = Membership.Voter
  target: Optional[Int] = none
  uid: String = ""
end

## Why a member that has the log up to its `target` is not made a voter: its machine supports less than the version of
## the group, or the change that makes it a voter is over `max_bytes` or leaves no room for a chunk of a snapshot.
enum Blocker
  OlderMachine
  TooLarge
end

## A member that cannot be made a voter, and why.
struct Blocked
  name: String
  why: Blocker
end

## The state machine of the user at `index`, as its own bytes: what a snapshot replaces the log up to and including
## `index` with. `term` is the term of the entry at `index`, and `members` the members of the group then, or empty when
## the snapshot is of a version that did not write them (0.2.0): the options say.
## `machine_version` is the version that the group applied its commands under at `index`, which `restore` gets, so that
## a machine of a newer version reads the snapshot of an older one.
struct Snapshot
  index: Int
  term: Int
  members: List[Member]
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
## election), the last index it knows to be committed and the last one its state machine applied (the same, but for a
## member that started on a commit index that its storage kept: it applies those entries with its first step), and the
## version of the group at that index, which an operator reads to see that a rolling upgrade is done. `blocked` are the
## members that have the log up to their target and are not made voters, and why. `refused` counts the messages dropped
## since this member started because their `uid` is not the one that the record of their sender holds (a member that
## lost its data, or a name that was replaced): a number that keeps growing says that a node talks as a member that it
## is not. `joined` is whether the last list that the node knows to be committed holds it: false for a member that
## started with `join` and has not been added, which waits (it never campaigns), and for one that the group removed.
## `members` are the members of the group as this node has them in force: the last list in its log or snapshot, with
## its uid and `Membership` each, committed or not.
struct Status
  role: Role
  term: Int
  leader: Optional[String]
  commit: Int
  applied: Int
  version: Int
  blocked: List[Blocked] = []
  refused: Int = 0
  joined: Bool = true
  members: List[Member] = []
end

## What a caller asks to change in the group: to add the member `name` whose data has the uid, or to remove the member
## `name`. The leader makes the list of the change from the one it has when it takes it (see `Members.plan`).
enum Edit
  Add(String, String)
  Remove(String)
end

## Whether `uid` is one that a storage may keep: none (a storage that keeps none), or up to `UID_BYTES` bytes of letters,
## digits, `-`, `_` and `.`.
def uid?(uid: String) -> Bool = uid.bytes.size <= UID_BYTES and uid.bytes.to_a.all?(->(byte) { uid_byte?(byte) })

def uid_byte?(byte: Int) -> Bool
  (
    (byte >= 48 and byte <= 57) or
    (byte >= 65 and byte <= 90) or
    (byte >= 97 and byte <= 122) or
    byte == 45 or
    byte == 46 or
    byte == 95
  )
end

## Whether the data of `uid` is the one that the record of `member` names: a record with no `uid` names any.
def same_data?(member: Member, uid: String) -> Bool = member.uid.empty? or member.uid == uid

## Whether `name` is the name of a member that may be added: 1 to `NAME_BYTES` bytes, none a control byte or a space.
def name?(name: String) -> Bool
  bytes = name.bytes.to_a
  not bytes.empty? and bytes.size <= NAME_BYTES and bytes.all?(->(byte) { byte > 32 and byte != 127 })
end

## `raft.argument` when an edit has a name that is not one (`name?`), or an addition has no uid or one that `uid?`
## refuses: a caller and a leader both check, as a peer is not trusted with sizes.
def check_edit(edit: Edit) -> Result[Void]
  case edit
    Edit.Add(name, uid) ->
      if not name?(name)
        error(NAME_TEXT, kind: ARGUMENT)
      elsif uid.empty? or not uid?(uid)
        error(
          "raft: an added member needs the uid of its storage, up to #{UID_BYTES} bytes of - _ . and alphanumerics",
          kind: ARGUMENT,
        )
      else
        ok()
      end

    Edit.Remove(name) ->
      if name?(name)
        ok()
      else
        error(NAME_TEXT, kind: ARGUMENT)
      end
  end
end

## The members that are all voters, with no `uid`: the group of the options of a member.
def voters(names: List[String]) -> List[Member] = names.map(->(name) { Member(name: name) })

## The names of the members.
def names(members: List[Member]) -> List[String] = members.map(->(member) { member.name })

## How many of the members count in quorums and elections.
def voter_count(members: List[Member]) -> Int = members.select(&voter?).size

## Whether the member counts in quorums and elections.
def voter?(member: Member) -> Bool = member.membership == Membership.Voter
