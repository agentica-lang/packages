## The messages of Figure 2 of the Raft paper, the calls that a follower forwards to the leader and the answers, and
## their bytes. Pure: no socket, no clock.
##
## Every message travels in an `Envelope` that names the group and the sender, so one mailbox of a node can serve many
## groups. The bytes are `Term` (CBOR); a message that does not decode is a `raft.corrupt` error.

import Types from "../types"

# The most bytes that CBOR spends on the length of a list of entries (a 64-bit length: 1 + 8), reserved in every frame.
LIST_HEADER_BYTES = 9
# The largest Int, which `Term` writes in 9 bytes: a later frame chains to the last entry of the one before, so its
# `prev_index` and `prev_term` may be longer than the ones of the first.
WIDEST_INT = 9_223_372_036_854_775_807

## RequestVote RPC, arguments. `uid` is that of the data of the sender, as in every message of a member of the group
## that answers or asks: the receiver counts it only when it is the `uid` of the record of that name (`Types.Member`).
struct RequestVote
  term: Int
  candidate: String
  last_log_index: Int
  last_log_term: Int
  uid: String = ""
end

## RequestVote RPC, results.
struct VoteReply
  term: Int
  granted: Bool
  uid: String = ""
end

## AppendEntries RPC, arguments. A heartbeat has no entries. `round` numbers the rounds of heartbeats that confirm a
## read (thesis 6.4): the follower echoes it in its reply.
struct AppendEntries
  term: Int
  leader: String
  prev_index: Int
  prev_term: Int
  entries: List[Types.Entry]
  leader_commit: Int
  # The default is for the code that makes the message: the bytes of a message always have the field.
  round: Int = 0
end

## AppendEntries RPC, results. `match_index` is `prev_index` plus the entries that the message carried, when it
## succeeded: the last index known to match the leader, which is not always the last index of the follower's log.
## `version` is the newest version of the machine that the sender supports, which a leader needs from every member
## before it raises the version of the group.
struct AppendReply
  term: Int
  success: Bool
  match_index: Int
  round: Int = 0
  version: Int = 0
  uid: String = ""
end

## InstallSnapshot RPC, arguments (Figure 13): one chunk of the snapshot of the leader that holds the entries up to
## `last_index`, whose term is `last_term`, and the `members` of the group then. `offset` is where `data` starts in the
## bytes of the snapshot and `done` says that it is the last chunk. `round` is that of `AppendEntries`, and
## `machine_version` that of the snapshot.
struct InstallSnapshot
  term: Int
  leader: String
  last_index: Int
  last_term: Int
  members: List[Types.Member]
  offset: Int
  data: Bytes
  done: Bool
  round: Int = 0
  machine_version: Int = Types.MACHINE_VERSION
end

## InstallSnapshot RPC, results, for a chunk that did not finish the install: `received` is how many bytes of the
## snapshot that ends at `last_index` the follower holds from the start, so the leader sends the next chunk from there
## (and again from the start when the follower lost them). When the snapshot is installed and durable the answer is an
## `AppendReply` with `match_index` at `last_index`.
struct SnapshotReply
  term: Int
  last_index: Int
  received: Int
  round: Int = 0
  version: Int = 0
  uid: String = ""
end

## What a follower asks of the leader for a caller of its own: to take a command, to say how far the log must be
## applied for a read to be linearizable (the read index, thesis 6.4.1), or to make an edit of the members. The leader
## answers an edit with the index of its `Config` entry (`Answer.Index`) once that entry is applied.
## A member of a version that has no `Edit` does not decode the message and drops it, so the follower that asked gets
## `raft.timeout`.
enum Ask
  Command(Bytes)
  Read
  Edit(Types.Edit)
end

## A call that a follower hands to the leader. The `id` is the follower's and comes back in the answer. A node that
## gets one and is not the leader answers `raft.not_leader` and never passes it on: a call makes one hop.
struct Forward
  id: Int
  ask: Ask
end

## What the leader answers: the reply of `apply` for a command, the read index for a read, or the kind of the error
## (`decode` turns a kind that is not one of `Types.KINDS` into `raft.unknown`).
enum Answer
  Reply(Bytes)
  Index(Int)
  Failed(String)
end

struct Forwarded
  id: Int
  answer: Answer
end

enum Message
  Request(RequestVote)
  Voted(VoteReply)
  Append(AppendEntries)
  Appended(AppendReply)
  Install(InstallSnapshot)
  Installed(SnapshotReply)
  Forward(Forward)
  Forwarded(Forwarded)
end

struct Envelope
  group: String
  from: String
  message: Message
end

def encode(envelope: Envelope) -> Result[Bytes] = Term.encode(envelope)

def decode(bytes: Bytes) -> Result[Envelope]
  case Term.decode(bytes, Envelope)
    ok(envelope) -> ok(known_kind(envelope))
    error(e) -> error("raft: undecodable message: #{e.message}", kind: Types.CORRUPT)
  end
end

# A peer chooses the kind of a failed answer, and the caller of the call gets it: only the kinds of this package go on.
def known_kind(envelope: Envelope) -> Envelope
  case envelope.message
    Message.Forwarded(forwarded) ->
      case forwarded.answer
        Answer.Failed(kind) if not Types.KINDS.include?(kind) ->
          answer = Answer.Failed(Types.UNKNOWN)
          envelope.with(message: Message.Forwarded(forwarded.with(answer: answer)))

        _ -> envelope
      end

    Message.Request(_) -> envelope
    Message.Voted(_) -> envelope
    Message.Append(_) -> envelope
    Message.Appended(_) -> envelope
    Message.Install(_) -> envelope
    Message.Installed(_) -> envelope
    Message.Forward(_) -> envelope
  end
end

## The bytes that an entry takes in a frame: the one measure of size of the package, for the batches of the core and the
## frames below. It fails only for an entry that cannot be encoded.
def entry_size(entry: Types.Entry) -> Result[Int] = ok((try Term.encode(entry)).size)

## The frames of one AppendEntries, each at most `max_bytes` long, as the leader sends them: the entries are cut in
## order, and each frame after the first starts where the one before it ended (its `prev_index` and `prev_term` are the
## last entry of that one), so the follower accepts them one after another. No entries gives one frame, a heartbeat.
## An entry that cannot fit a frame alone is a `raft.too_large` error: the caller must refuse such a command when it
## takes it, and never cut an entry. A `max_bytes` too small for the message with no entries is `raft.too_large` as
## well, and so is any frame found over it, so the bound holds whatever the numbers in the message.
def append_frames(group: String, from: String, append: AppendEntries, max_bytes: Int) -> Result[List[Bytes]]
  widest = AppendEntries(
    term: append.term,
    leader: append.leader,
    prev_index: WIDEST_INT,
    prev_term: WIDEST_INT,
    entries: [],
    leader_commit: append.leader_commit,
    round: append.round,
  )

  budget = max_bytes - try frame_size(group, from, widest, []) - LIST_HEADER_BYTES
  if budget < 0
    return error("raft: the frame limit of #{max_bytes} bytes cannot hold a message", kind: Types.TOO_LARGE)
  end

  frames: List[Bytes] = []
  batch: List[Types.Entry] = []
  used = 0
  head = append
  for entry in append.entries
    size = try entry_size(entry)
    if size > budget
      return error("raft: an entry is over the frame limit of #{max_bytes} bytes", kind: Types.TOO_LARGE)
    end

    if used + size > budget
      frames = frames.push(try frame(group, from, head, batch))
      head = after(head, batch)
      batch = []
      used = 0
    end

    batch = batch.push(entry)
    used = used + size
  end

  frames = frames.push(try frame(group, from, head, batch))
  if frames.any?(->(bytes) { bytes.size > max_bytes })
    return error("raft: a frame is over the limit of #{max_bytes} bytes", kind: Types.TOO_LARGE)
  end

  ok(frames)
end

## What a frame of an AppendEntries from `leader` holds besides the bytes of its entries, whatever the numbers in it: the
## most that `append_frames` keeps for them. An entry whose `Term` bytes are over `max_bytes` less this cannot be sent.
def append_overhead(group: String, leader: String) -> Result[Int]
  widest = AppendEntries(
    term: WIDEST_INT,
    leader: leader,
    prev_index: WIDEST_INT,
    prev_term: WIDEST_INT,
    entries: [],
    leader_commit: WIDEST_INT,
    round: WIDEST_INT,
  )

  ok(try frame_size(group, leader, widest, []) + LIST_HEADER_BYTES)
end

## What a frame of an InstallSnapshot from `leader` holds besides the bytes of its chunk, whatever the numbers in it: a
## chunk of `max_bytes` less this fits a frame of `max_bytes`.
def install_overhead(group: String, leader: String, members: List[Types.Member]) -> Result[Int]
  widest = InstallSnapshot(
    term: WIDEST_INT,
    leader: leader,
    last_index: WIDEST_INT,
    last_term: WIDEST_INT,
    members: members,
    offset: WIDEST_INT,
    data: Bytes.from_list([]).unwrap!,
    done: true,
    round: WIDEST_INT,
    machine_version: WIDEST_INT,
  )

  envelope = Envelope(group: group, from: leader, message: Message.Install(widest))
  ok((try encode(envelope)).size + LIST_HEADER_BYTES)
end

def frame(group: String, from: String, append: AppendEntries, entries: List[Types.Entry]) -> Result[Bytes]
  encode(Envelope(group: group, from: from, message: Message.Append(with_entries(append, entries))))
end

def frame_size(group: String, from: String, append: AppendEntries, entries: List[Types.Entry]) -> Result[Int]
  ok((try frame(group, from, append, entries)).size)
end

def with_entries(append: AppendEntries, entries: List[Types.Entry]) -> AppendEntries
  AppendEntries(
    term: append.term,
    leader: append.leader,
    prev_index: append.prev_index,
    prev_term: append.prev_term,
    entries: entries,
    leader_commit: append.leader_commit,
    round: append.round,
  )
end

# The message that follows `append` once `sent` has gone: it starts at the last entry of `sent`.
def after(append: AppendEntries, sent: List[Types.Entry]) -> AppendEntries
  last = sent[sent.size - 1]
  AppendEntries(
    term: append.term,
    leader: append.leader,
    prev_index: last.index,
    prev_term: last.term,
    entries: [],
    leader_commit: append.leader_commit,
    round: append.round,
  )
end
