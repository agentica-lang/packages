## The pure core of a member: one input in, the next node and its effects out. No task, no I/O, no clock.
##
## Time comes in as `Tick(now)`, a count of ticks that never goes back, and the randomness of the election timeouts
## from the seed that the node carries, so the same inputs always give the same outputs. A node that crashes and comes
## back with `recover` has only what `SaveVote` told the shell to keep.
##
## This part has the elections of sections 5.2 and 5.4.1 of the Raft paper, the replication of the log (5.3), the
## commit rule of 5.4.2 and the reads of the leader (thesis 6.4).
##
## The disk is the shell's, and it is slow: `Persist` tells the shell to write entries, and the shell tells the core with
## `Persisted(index, term)` when they are durable, in the order it wrote them. A follower sends its reply to an
## AppendEntries only once the entries it vouches for are durable; a leader sends at once (its disk and the network work
## in parallel, thesis 10.2.1) but counts itself in a majority only up to what is durable. A new leader appends an entry
## of its term, a no-op, so that it can commit the entries of the terms before it (thesis 6.4).
##
## A read does not touch the log. The leader takes its commit index as the read index, once an entry of its term is
## committed, confirms that it still leads with a round of heartbeats that it sends after the read came (a reply that
## echoes the number of the round, or a later one, from a majority), and then tells the shell that the read may go
## ahead once the state machine has applied up to the read index. Reads that come while a round is out share the next.

import Log from "log"
import Ports from "ports"
import Rng from "rng"
import Rpc from "rpc"
import Types from "types"

export Ports.Saved

## The options of a node. The times are in ticks: a follower that hears nothing for a time between `election_min` and
## `election_max` (drawn again each time) starts an election, and a leader sends a heartbeat every `heartbeat`. For the
## paper's rule that the heartbeat is much shorter than the timeout, `heartbeat` must be below `election_min`.
##
## `me` is one of `members`, which lists every member of the group once. `seed` starts the random numbers of the
## timeouts; only its low 32 bits count, and the name `me` is mixed in. See `recover` for what to pass.
##
## An AppendEntries carries at most `max_entries` entries and, after the first, at most `max_bytes` of their `Term` bytes.
## The shell sets `max_bytes` to what one frame can hold (see `Rpc.append_frames`), and a leader refuses a command whose
## entry is over it, so that no entry is too large to send.
struct Config
  me: String
  members: List[String]
  election_min: Int
  election_max: Int
  heartbeat: Int
  seed: Int
  max_entries: Int = 64
  max_bytes: Int = 262_144
end

## `Follower` holds the leader it follows, when it knows one; `Candidate` holds the members that voted for it, itself
## included.
enum Role
  Follower(Optional[String])
  Candidate(List[String])
  Leader
end

## What a leader knows of a peer: the next index to send it, the last index known to be the same in its log and in the
## leader's, and whether a message of it is out without a reply: a new entry is sent only to a peer that has none, and
## the heartbeat sends again whatever the reply.
struct Progress
  next_index: Int
  match_index: Int
  inflight: Bool = false
  acked_round: Int = 0
end

## The success reply of a follower that waits for its disk: the leader, the index that the reply vouches for and the
## round of the message it answers.
struct Ack
  leader: String
  match_index: Int
  round: Int
end

## A read that waits for a majority to confirm the leader: it may go ahead at `index` once the round of heartbeats of
## that number, or a later one, is acked by a majority.
struct Read
  id: Int
  index: Int
  round: Int
end

## `peers` are the members but `me`. `deadline` is the tick at which a follower or a candidate starts an election and
## `heartbeat_at` the tick of the next heartbeat of a leader. `commit_index` is the last entry known to be committed
## and `persisted` the last index such that the disk has the log up to it. A leader has a `progress` for each peer, and
## a follower may have an `ack` to send; both go when the term changes. `round` is the last round of heartbeats that a
## leader started for its reads, `queued` are the reads that wait for an entry of its term to be committed and `reads`
## those that wait for a majority; they are failed, and the round starts over, when it steps down.
struct Node
  config: Config
  peers: List[String]
  term: Int
  voted_for: Optional[String]
  role: Role
  log: Log.Log
  commit_index: Int
  persisted: Int
  progress: Map[String, Progress]
  ack: Optional[Ack]
  round: Int
  queued: List[Int]
  reads: List[Read]
  now: Int
  deadline: Int
  heartbeat_at: Int
  rng: Int
end

## What a node is told: the clock reached `now` ticks (never backwards: an earlier `now` changes nothing), a message
## came from a member, a command to put in the log (only a leader takes it), or the disk is caught up to the entry at
## an index and term. The shell reports each `Persist` with the index and term of its last entry, in the order it wrote
## them, and drops the reports that are still to come when it calls `recover` (a node that came back has what the disk
## has, and nothing else is on the way). A report for an entry that the log has since replaced changes nothing.
## `Read(id)` is a read that a caller asks for, whose `id` the shell chooses and keeps apart from the others, and
## `Abandon(ids)` drops the reads that nobody waits for any more, without an effect. `Reached(peer)` says that the way
## to a member came up: a leader sends it what it lacks at once, to it alone, and does not move the next heartbeat.
enum Input
  Tick(Int)
  Received(String, Rpc.Message)
  Propose(Bytes)
  Persisted(Int, Int)
  Read(Int)
  Abandon(List[Int])
  Reached(String)
end

## `SaveVote` is the term and the vote to write to disk. The shell writes it before it carries out the effects that
## follow it, so a message never leaves before the term and vote it depends on are safe. `Persist` is the entries to
## write to the disk after cutting the log after an index, when there is one: the shell does not wait for it to carry
## out the effects that follow, and tells the core with `Persisted` when it is done. `Send` is a message to send to a
## member, at most once. `Apply(entries)` are the entries that are now committed and that the state machine applies in
## order, none empty and the indexes consecutive: the shell does it after the sends, so a slow state machine never
## delays a reply. `Accepted(index, term)` is where a command went in the log of the leader
## that took it, `NotLeader(leader)` that the node is not the leader, and who it follows, if it knows, and
## `Rejected(kind)` that the leader did not take the command, with the error kind: `raft.too_large` for an entry over
## `max_bytes`. `ReadReady(id, index)` says that a read may be answered with the state of the machine once it has
## applied up to `index` (a majority has confirmed that the leader still led after the read came), and
## `ReadFailed(id, leader)` that it cannot be: the node does not lead (`leader` is who it follows, if it knows), or it
## stopped leading before the read was ready. A read has no effect to undo, so the caller may ask again. The order of
## the effects of a step is `SaveVote`, `Persist`, `Send`, `Apply`, and then the reads.
##
## A follower that is asked to delete a committed entry refuses with a failure reply and keeps its log, with no effect
## of its own: the sender is wrong, which Raft cannot make happen, and only its replies show it.
enum Effect
  SaveVote(Int, Optional[String])
  Persist(Optional[Int], List[Types.Entry])
  Send(String, Rpc.Message)
  Apply(List[Types.Entry])
  Accepted(Int, Int)
  NotLeader(Optional[String])
  Rejected(String)
  ReadReady(Int, Int)
  ReadFailed(Int, Optional[String])
end

## The node after an input, and what the shell must do, in order.
struct Stepped
  node: Node
  effects: List[Effect]
end

## A node that starts at tick `now` with an empty log, as a follower in term 0. An error of kind `raft.argument` when
## the options do not hold: `me` is not one of the `members`, a member is twice in them, or the times are not
## `0 < heartbeat < election_min <= election_max`.
def start(config: Config, now: Int) -> Result[Node]
  recover(config, now, Ports.Saved(term: 0, voted_for: none, log: Log.empty()))
end

## A node that comes back after a crash: a follower with what it had saved, and a new election timeout. An error of
## kind `raft.corrupt` when what was saved cannot be: a vote for a node that is not a member, a term below the last
## term of the log, or an entry that cannot be encoded.
##
## Its commit index is 0, so the shell applies the entries again from index 1 as they are committed (until there are
## snapshots), starting its state machine over.
##
## The core does not keep its random numbers across a crash, so the member passes fresh entropy as `config.seed` on
## every start and every recover (a time or a random number, never a constant). The same seed gives the same
## timeouts as before the crash, and members that restart together would then tie again.
def recover(config: Config, now: Int, saved: Ports.Saved) -> Result[Node]
  try check(config)
  try verify(config, saved)
  node = Node(
    config: config,
    peers: config.members.select(->(member) { member != config.me }),
    term: saved.term,
    voted_for: saved.voted_for,
    role: Role.Follower(none),
    log: saved.log,
    commit_index: 0,
    persisted: Log.last_index(saved.log),
    progress: {},
    ack: none,
    round: 0,
    queued: [],
    reads: [],
    now: now,
    deadline: now,
    heartbeat_at: now,
    rng: Rng.seed(config.seed, config.me),
  )

  ok(arm(node))
end

## What `recover` needs to bring the node back.
def saved(node: Node) -> Ports.Saved = Ports.Saved(term: node.term, voted_for: node.voted_for, log: node.log)

## The name of the node in its group.
def me(node: Node) -> String = node.config.me

def term(node: Node) -> Int = node.term

## The tick that the node has reached.
def now(node: Node) -> Int = node.now

## The last index known to be committed.
def commit(node: Node) -> Int = node.commit_index

## Whether `peer` is a member of the group other than the node itself.
def knows?(node: Node, peer: String) -> Bool = node.peers.include?(peer)

## The tick that is `timeouts` election timeouts (the longest) from now.
def after(node: Node, timeouts: Int) -> Int = node.now + timeouts * node.config.election_max

## What the node is in the group, without the data that its `Role` keeps.
def role(node: Node) -> Types.Role
  case node.role
    Role.Follower(_) -> Types.Role.Follower
    Role.Candidate(_) -> Types.Role.Candidate
    Role.Leader -> Types.Role.Leader
  end
end

## The leader that the node knows: itself when it leads, none during an election.
def leader(node: Node) -> Optional[String]
  case node.role
    Role.Leader -> some(node.config.me)
    Role.Follower(known) -> known
    Role.Candidate(_) -> none
  end
end

## The leader that a follower follows: none for a leader, which follows nobody.
def follows(node: Node) -> Optional[String]
  case node.role
    Role.Follower(known) -> known
    _ -> none
  end
end

## A look at the node for an operator, with the last index that the state machine of the shell applied.
def status(node: Node, applied: Int) -> Types.Status
  Types.Status(role: role(node), term: node.term, leader: leader(node), commit: node.commit_index, applied: applied)
end

## The next node and the effects of one input.
def step(node: Node, input: Input) -> Stepped
  stepped = case input
    Input.Tick(now) -> tick(node.with(now: max(node.now, now)))
    Input.Received(from, message) -> received(node, from, message)
    Input.Propose(data) -> propose(node, data)
    Input.Persisted(index, term) -> written(node, index, term)
    Input.Read(id) -> read(node, id)
    Input.Abandon(ids) -> abandoned(node, ids)
    Input.Reached(peer) -> reached(node, peer)
  end

  Stepped(node: stepped.node, effects: saving(node, stepped.node) + stepped.effects)
end

private

def check(config: Config) -> Result[Void]
  if not config.members.include?(config.me)
    error("raft: #{config.me} is not one of the members #{config.members}", kind: Types.ARGUMENT)
  elsif config.members.uniq.size != config.members.size
    error("raft: a member is twice in #{config.members}", kind: Types.ARGUMENT)
  elsif config.max_entries < 1 or config.max_bytes < 1
    error("raft: max_entries and max_bytes must be at least 1", kind: Types.ARGUMENT)
  elsif config.heartbeat < 1 or config.heartbeat >= config.election_min or config.election_min > config.election_max
    error(
      "raft: the times must be 0 < heartbeat < election_min <= election_max, not " +
      "#{config.heartbeat}, #{config.election_min}, #{config.election_max}",
      kind: Types.ARGUMENT,
    )
  else
    ok()
  end
end

def verify(config: Config, saved: Ports.Saved) -> Result[Void]
  if saved.voted_for.some? and not config.members.include?(saved.voted_for.unwrap!)
    error("raft: the saved vote #{saved.voted_for} is not a member of #{config.members}", kind: Types.CORRUPT)
  elsif saved.term < Log.last_term(saved.log)
    error("raft: the saved term #{saved.term} is below the last term of the log", kind: Types.CORRUPT)
  elsif Log.to_list(saved.log).any?(->(entry) { not entry_bytes(entry).ok? })
    error("raft: the saved log has an entry that cannot be encoded", kind: Types.CORRUPT)
  else
    ok()
  end
end

def max(a: Int, b: Int) -> Int
  if a > b
    a
  else
    b
  end
end

def min(a: Int, b: Int) -> Int
  if a < b
    a
  else
    b
  end
end

# The term and the vote are saved once per step, with their final values and ahead of every message.
def saving(before: Node, after: Node) -> List[Effect]
  if before.term == after.term and before.voted_for == after.voted_for
    []
  else
    [Effect.SaveVote(after.term, after.voted_for)]
  end
end

def idle(node: Node) -> Stepped = Stepped(node: node, effects: [])

# A new election timeout from now, drawn from the seed of the node.
def arm(node: Node) -> Node
  draw = Rng.between(node.rng, node.config.election_min, node.config.election_max)
  node.with(deadline: node.now + draw.value, rng: draw.state)
end

def majority(node: Node) -> Int = (node.peers.size + 1) / 2 + 1

def tick(node: Node) -> Stepped
  if not due?(node)
    idle(node)
  else
    case node.role
      Role.Leader -> heartbeat(node)
      Role.Follower(_) -> campaign(node)
      Role.Candidate(_) -> campaign(node)
    end
  end
end

# What a leader sends a peer whose link is new is what it sends at a heartbeat, to that peer only.
def reached(node: Node, peer: String) -> Stepped
  case node.role
    Role.Leader if node.peers.include?(peer) -> send_to(node, peer)
    _ -> idle(node)
  end
end

def due?(node: Node) -> Bool
  case node.role
    Role.Leader -> node.now >= node.heartbeat_at
    Role.Follower(_) -> node.now >= node.deadline
    Role.Candidate(_) -> node.now >= node.deadline
  end
end

# A new term in which the node asks for the votes of its peers, after voting for itself. Only a leader has a progress,
# and `catch_up` is the only way out of leading, so there is none to clear.
def campaign(node: Node) -> Stepped
  candidate = arm(
    node.with(term: node.term + 1, voted_for: some(node.config.me), role: Role.Candidate([node.config.me]), ack: none),
  )

  if majority(candidate) <= 1
    lead(candidate)
  else
    request = Rpc.RequestVote(
      term: candidate.term,
      candidate: candidate.config.me,
      last_log_index: Log.last_index(candidate.log),
      last_log_term: Log.last_term(candidate.log),
    )

    Stepped(
      node: candidate,
      effects: candidate.peers.map(->(peer) { Effect.Send(peer, Rpc.Message.Request(request)) }),
    )
  end
end

# The leader starts with a no-op of its term (thesis 6.4): it cannot commit an entry of an earlier term by counting
# (5.4.2), and this entry of its own, once committed, commits them all.
def lead(node: Node) -> Stepped
  start = Log.last_index(node.log) + 1
  progress: Map[String, Progress] = {}
  for peer in node.peers
    progress = progress.put(peer, Progress(next_index: start, match_index: 0))
  end

  leader = node.with(role: Role.Leader, progress: progress)
  own_entry(leader, next_entry(leader, Types.EntryKind.Noop, Bytes.from_list([]).unwrap!))
end

# The leader's own entry goes in its log, to its disk and to every peer that has nothing in flight, without waiting for
# the disk.
def own_entry(node: Node, entry: Types.Entry) -> Stepped
  leader = node.with(log: Log.append(node.log, [entry]), heartbeat_at: node.now + node.config.heartbeat)

  sent = broadcast(leader, false)
  Stepped(node: sent.node, effects: [Effect.Persist(none, [entry])] + sent.effects)
end

def next_entry(node: Node, kind: Types.EntryKind, data: Bytes) -> Types.Entry
  Types.Entry(index: Log.last_index(node.log) + 1, term: node.term, kind: kind, data: data)
end

# The heartbeat is the retry: it goes to every peer, whether it answered the last message or not.
def heartbeat(node: Node) -> Stepped
  beat = node.with(heartbeat_at: node.now + node.config.heartbeat)
  broadcast(beat, true)
end

def broadcast(node: Node, all: Bool) -> Stepped
  current = node
  effects: List[Effect] = []
  for peer in node.peers
    if all or not progress_of(current, peer).inflight
      sent = send_to(current, peer)
      current = sent.node
      effects = effects + sent.effects
    end
  end

  Stepped(node: current, effects: effects)
end

def progress_of(node: Node, peer: String) -> Progress
  node.progress.get(peer, Progress(next_index: 1, match_index: 0))
end

# What the leader sends a peer: the entries from its next index, after the one before it, and the commit index. The
# peer has a message in flight until it replies.
def send_to(node: Node, peer: String) -> Stepped
  before = progress_of(node, peer)
  prev = before.next_index - 1
  append = Rpc.AppendEntries(
    term: node.term,
    leader: node.config.me,
    prev_index: prev,
    prev_term: Log.term_at(node.log, prev).unwrap_or(0),
    entries: batch(node, before.next_index),
    leader_commit: node.commit_index,
    round: node.round,
  )

  Stepped(
    node: node.with(progress: node.progress.put(peer, before.with(inflight: true))),
    effects: [Effect.Send(peer, Rpc.Message.Append(append))],
  )
end

# The entries from `start` that fit the options: the first always goes, so that an entry over `max_bytes` is not stuck.
def batch(node: Node, start: Int) -> List[Types.Entry]
  taken: List[Types.Entry] = []
  used = 0
  for entry in Log.from(node.log, start).take(node.config.max_entries)
    used = used + entry_bytes(entry).unwrap_or(node.config.max_bytes + 1)
    break if used > node.config.max_bytes and not taken.empty?

    taken = taken.push(entry)
  end

  taken
end

# Encoding an entry of the log cannot fail unless the log is corrupt: `propose` refuses a command that would, and
# `recover` a saved log that holds one. If it happens, the entry counts as over the limit and goes alone, and
# `Rpc.append_frames` fails the send.
def entry_bytes(entry: Types.Entry) -> Result[Int] = ok((try Term.encode(entry)).size)

def propose(node: Node, data: Bytes) -> Stepped
  case node.role
    Role.Leader ->
      entry = next_entry(node, Types.EntryKind.Command, data)
      case entry_bytes(entry)
        ok(size) if size <= node.config.max_bytes ->
          own = own_entry(node, entry)
          Stepped(node: own.node, effects: [Effect.Accepted(entry.index, node.term)] + own.effects)

        _ -> Stepped(node: node, effects: [Effect.Rejected(Types.TOO_LARGE)])
      end

    Role.Follower(leader) -> Stepped(node: node, effects: [Effect.NotLeader(leader)])
    Role.Candidate(_) -> Stepped(node: node, effects: [Effect.NotLeader(none)])
  end
end

def received(node: Node, from: String, message: Rpc.Message) -> Stepped
  return idle(node) if not node.peers.include?(from)

  current = catch_up(node, message_term(message))
  stepped = dispatch(current, from, message)
  Stepped(node: stepped.node, effects: stepped.effects + failures(node, current))
end

def dispatch(node: Node, from: String, message: Rpc.Message) -> Stepped
  case message
    Rpc.Message.Request(request) -> vote(node, from, request)
    Rpc.Message.Voted(reply) -> counted(node, from, reply)
    Rpc.Message.Append(append) -> heard(node, from, append)
    Rpc.Message.Appended(reply) -> acked(node, from, reply)
    # The forwarded calls are the shell's: it handles them before they reach the core.
    Rpc.Message.Forward(_) -> idle(node)
    Rpc.Message.Forwarded(_) -> idle(node)
  end
end

def message_term(message: Rpc.Message) -> Int
  case message
    Rpc.Message.Request(request) -> request.term
    Rpc.Message.Voted(reply) -> reply.term
    Rpc.Message.Append(append) -> append.term
    Rpc.Message.Appended(reply) -> reply.term
    # The forwarded calls are the shell's and carry no term.
    Rpc.Message.Forward(_) -> 0
    Rpc.Message.Forwarded(_) -> 0
  end
end

# A leader that stopped leading fails every read that it still held.
def failures(before: Node, after: Node) -> List[Effect]
  if before.role == Role.Leader and after.role != Role.Leader
    (before.queued + before.reads.map(->(read) { read.id })).map(->(id) { Effect.ReadFailed(id, none) })
  else
    []
  end
end

# Figure 2, all servers: a term ahead of ours makes us a follower in it, with no vote there yet. The timer re-arms on
# any higher term on purpose, as etcd and LogCabin do; the pre-vote of P3.3 stops a disruptive server.
def catch_up(node: Node, term: Int) -> Node
  if term > node.term
    arm(
      node.with(
        term: term,
        voted_for: none,
        role: Role.Follower(none),
        progress: {},
        ack: none,
        round: 0,
        queued: [],
        reads: [],
      ),
    )
  else
    node
  end
end

# RequestVote receiver (Figure 2, with the election restriction of 5.4.1).
def vote(node: Node, candidate: String, request: Rpc.RequestVote) -> Stepped
  free = node.voted_for == none or node.voted_for == some(candidate)
  granted = request.term == node.term and free and up_to_date?(node.log, request)
  # Granting a vote restarts the timer: the candidate may win, and we should give it time.
  voter = grant(node, candidate, granted)

  reply = Rpc.VoteReply(term: voter.term, granted: granted)
  Stepped(node: voter, effects: [Effect.Send(candidate, Rpc.Message.Voted(reply))])
end

def grant(node: Node, candidate: String, granted: Bool) -> Node
  if granted
    arm(node.with(voted_for: some(candidate)))
  else
    node
  end
end

# The candidate's log is at least as up to date as ours: the later last term wins, and with the same one the
# longer log.
def up_to_date?(log: Log.Log, request: Rpc.RequestVote) -> Bool
  later = request.last_log_term > Log.last_term(log)
  longer = request.last_log_term == Log.last_term(log) and request.last_log_index >= Log.last_index(log)
  later or longer
end

def counted(node: Node, voter: String, reply: Rpc.VoteReply) -> Stepped
  case node.role
    Role.Candidate(votes) if reply.term == node.term and reply.granted and not votes.include?(voter) ->
      won = votes.push(voter)
      candidate = node.with(role: Role.Candidate(won))
      if won.size >= majority(candidate)
        lead(candidate)
      else
        idle(candidate)
      end

    _ -> idle(node)
  end
end

# AppendEntries receiver (Figure 2). A message of an older term is refused, and the reply carries ours so that the
# sender steps down.
def heard(node: Node, leader: String, append: Rpc.AppendEntries) -> Stepped
  if append.term < node.term
    reply = Rpc.AppendReply(term: node.term, success: false, match_index: 0)
    Stepped(node: node, effects: [Effect.Send(leader, Rpc.Message.Appended(reply))])
  else
    case node.role
      # Two leaders in one term cannot be: the votes of a term go to one candidate.
      Role.Leader -> idle(node)
      _ -> replicate(arm(node.with(role: Role.Follower(some(leader)))), leader, append)
    end
  end
end

def replicate(node: Node, leader: String, append: Rpc.AppendEntries) -> Stepped
  case Log.accept(node.log, append.prev_index, append.prev_term, append.entries)
    some(merge) if cuts_above_commit?(node, merge) -> accepted(node, leader, append, merge)
    # A leader that asks us to delete a committed entry is wrong: it is refused like a log that does not match, and
    # the log is kept. Raft cannot make it happen.
    _ ->
      # Where the leader should look next: nothing of ours past its prev_index can match, nor past our last entry.
      # It goes
      # back one entry for each reply when our log is longer and differs; the term of the entry at its prev_index
      # in the
      # reply (etcd's conflict term) would let it skip that term at once. Later, if a log is ever long and divergent.
      hint = max(0, min(Log.last_index(node.log), append.prev_index - 1))
      reply = Rpc.AppendReply(term: node.term, success: false, match_index: hint, round: append.round)
      Stepped(node: node, effects: [Effect.Send(leader, Rpc.Message.Appended(reply))])
  end
end

def cuts_above_commit?(node: Node, merge: Log.Merge) -> Bool
  merge.truncated_after.unwrap_or(node.commit_index) >= node.commit_index
end

# The log takes the entries, the commit index follows the leader's (up to the last entry of this message, which is the
# last that we know is the leader's), and the entries go to the disk. The reply waits for the disk when it vouches for
# entries that are not on it yet.
def accepted(node: Node, leader: String, append: Rpc.AppendEntries, merge: Log.Merge) -> Stepped
  match = append.prev_index + append.entries.size
  committed = max(node.commit_index, min(append.leader_commit, match))
  durable = min(node.persisted, merge.truncated_after.unwrap_or(node.persisted))
  follower = node.with(
    log: merge.log,
    commit_index: committed,
    persisted: durable,
    ack: waiting(node, leader, match, durable, append.round),
  )

  Stepped(
    node: follower,
    effects: (
      writes(merge) +
      replies(follower, leader, match, append.round) +
      applies(follower.log, node.commit_index, committed)
    ),
  )
end

def applies(log: Log.Log, before: Int, after: Int) -> List[Effect]
  if after > before
    [Effect.Apply(Log.from(log, before + 1).take(after - before))]
  else
    []
  end
end

def writes(merge: Log.Merge) -> List[Effect]
  if merge.added.empty?
    []
  else
    [Effect.Persist(merge.truncated_after, merge.added)]
  end
end

def replies(node: Node, leader: String, match: Int, round: Int) -> List[Effect]
  if match <= node.persisted
    [success(node, leader, match, round)]
  else
    []
  end
end

# The reply that waits for the disk: the one for the highest index, with the latest round of the messages it covers.
def waiting(node: Node, leader: String, match: Int, durable: Int, round: Int) -> Optional[Ack]
  older = node.ack.map(->(ack) { ack.round }).unwrap_or(0)
  if match <= durable
    node.ack
  elsif node.ack.some? and node.ack.unwrap!.match_index >= match
    some(node.ack.unwrap!.with(round: max(older, round)))
  else
    some(Ack(leader: leader, match_index: match, round: max(older, round)))
  end
end

def success(node: Node, leader: String, match: Int, round: Int) -> Effect
  reply = Rpc.AppendReply(term: node.term, success: true, match_index: match, round: round)
  Effect.Send(leader, Rpc.Message.Appended(reply))
end

# The disk has the log up to `index`, unless the entry there was replaced since it was written. A follower sends the
# reply that waited for it; a leader may have a majority now.
def written(node: Node, index: Int, term: Int) -> Stepped
  if index <= node.persisted or Log.term_at(node.log, index) != some(term)
    idle(node)
  else
    durable = node.with(persisted: index)
    case durable.ack
      some(ack) if ack.match_index <= index ->
        Stepped(node: durable.with(ack: none), effects: [success(durable, ack.leader, ack.match_index, ack.round)])
      _ -> committing(durable)
    end
  end
end

# The reply of a follower to our AppendEntries, in our term (a later term has made us a follower, and an older one is
# late).
def acked(node: Node, from: String, reply: Rpc.AppendReply) -> Stepped
  if node.role != Role.Leader or reply.term != node.term
    idle(node)
  else
    # Any reply in our term, a refusal too, shows that the peer took us for the leader when it got the round.
    known = progress_of(node, from)
    noted = node.with(progress: node.progress.put(from, known.with(acked_round: max(known.acked_round, reply.round))))
    if reply.success
      matched(noted, from, reply.match_index)
    else
      serving(backed_off(noted, from, reply.match_index))
    end
  end
end

def matched(node: Node, peer: String, index: Int) -> Stepped
  before = progress_of(node, peer)
  match = max(before.match_index, min(index, Log.last_index(node.log)))
  progress = before.with(next_index: max(before.next_index, match + 1), match_index: match, inflight: false)
  leader = node.with(progress: node.progress.put(peer, progress))
  counted = committing(leader)
  # A peer that moved and is still behind gets the next entries at once; a repeated reply is not an answer to resend.
  behind = match > before.match_index and match < Log.last_index(leader.log)
  # A round of heartbeats that the commit started has sent the entries to the peer already.
  more = behind and not progress_of(counted.node, peer).inflight
  if more
    sent = send_to(counted.node, peer)
    Stepped(node: sent.node, effects: sent.effects + counted.effects)
  else
    counted
  end
end

# The follower's log does not match at our `prev_index`: go back to where it says to look, and one at least, but never
# to or below what we know matches.
def backed_off(node: Node, peer: String, hint: Int) -> Stepped
  before = progress_of(node, peer)
  start = max(before.match_index + 1, min(before.next_index - 1, hint + 1))
  if start < before.next_index
    send_to(node.with(progress: node.progress.put(peer, before.with(next_index: start))), peer)
  else
    idle(node.with(progress: node.progress.put(peer, before.with(inflight: false))))
  end
end

# Figure 2, leaders: commit the highest index that a majority holds, if it is an entry of this term (5.4.2). The leader
# counts itself up to what is on its disk.
def committing(node: Node) -> Stepped
  return idle(node) if node.role != Role.Leader

  held = node.peers.map(->(peer) { progress_of(node, peer).match_index }) + [node.persisted]
  agreed = held.sort[held.size - majority(node)]
  if agreed > node.commit_index and Log.term_at(node.log, agreed) == some(node.term)
    serving(Stepped(node: node.with(commit_index: agreed), effects: applies(node.log, node.commit_index, agreed)))
  else
    serving(idle(node))
  end
end

def read(node: Node, id: Int) -> Stepped
  case node.role
    Role.Leader -> serving(idle(node.with(queued: node.queued.push(id))))
    Role.Follower(leader) -> Stepped(node: node, effects: [Effect.ReadFailed(id, leader)])
    Role.Candidate(_) -> Stepped(node: node, effects: [Effect.ReadFailed(id, none)])
  end
end

def abandoned(node: Node, ids: List[Int]) -> Stepped
  # The next round, if reads wait for it, starts with the next ack: the heartbeats are answered every time.
  idle(
    node.with(
      queued: node.queued.select(->(id) { not ids.include?(id) }),
      reads: node.reads.select(->(read) { not ids.include?(read.id) }),
    ),
  )
end

# What the reads of a leader can do now: those that wait for the entry of its term get their read index once one is
# committed, those that a majority has confirmed are ready, and the next round of heartbeats starts for the reads that
# wait for it. Its sends go before the effects of `stepped`, which end with `Apply`, and `ReadReady` after them.
def serving(stepped: Stepped) -> Stepped
  return stepped if stepped.node.role != Role.Leader

  freed = release(index(stepped.node))
  started = round(freed.node)
  Stepped(node: started.node, effects: started.effects + stepped.effects + freed.effects)
end

# The commit index is the read index only after an entry of the term is committed, as an earlier leader may have
# committed more than this one knows until then (thesis 6.4).
def index(node: Node) -> Node
  if node.queued.empty? or Log.term_at(node.log, node.commit_index) != some(node.term)
    node
  else
    taken = node.queued.map(->(id) { Read(id: id, index: node.commit_index, round: node.round + 1) })
    node.with(queued: [], reads: node.reads + taken)
  end
end

def release(node: Node) -> Stepped
  ready = node.reads.select(->(read) { confirmed?(node, read.round) })
  Stepped(
    node: node.with(reads: node.reads.select(->(read) { not confirmed?(node, read.round) })),
    effects: ready.map(->(read) { Effect.ReadReady(read.id, read.index) }),
  )
end

# A majority, the leader included, has acked a round of this number or a later one.
def confirmed?(node: Node, round: Int) -> Bool
  acked = node.peers.select(->(peer) { progress_of(node, peer).acked_round >= round }).size
  acked + 1 >= majority(node)
end

# A round starts only when none is out, so the reads that come meanwhile share the next one.
def round(node: Node) -> Stepped
  out = node.reads.any?(->(read) { read.round <= node.round })
  if not out and not node.reads.empty?
    broadcast(node.with(round: node.round + 1), true)
  else
    idle(node)
  end
end
