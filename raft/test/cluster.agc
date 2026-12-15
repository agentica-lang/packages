## A small simulated cluster for the tests of the core: nodes, a network that keeps the messages in flight, a disk for
## each node that takes its time, and the rules of `invariants.agc` checked after every step. The ops of a test move it
## one step at a time; `sim.agc` is the simulator, which has a clock and faults and moves this cluster by `drive`,
## `flush` and `restart`.

import Calls from "../src/core/calls"
import Core from "../src/core/core"
import Invariants from "invariants"
import Log from "../src/core/log"
import Rpc from "../src/core/rpc"
import Shell from "shell"
import Types from "../src/types"

## A step of a run: tick a node by some ticks, deliver, drop or duplicate the message at an index of the network
## (modulo its size), restart a node from what its disk has, let the disk of a node finish its first write, give a node
## a command, or `Settle` for some rounds of a fair network.
enum Op
  Tick(Int, Int)
  Deliver(Int)
  Drop(Int)
  Duplicate(Int)
  Restart(Int)
  Flush(Int)
  Propose(Int)
  Read(Int)
  Settle(Int)
end

## A message in flight, from and to the index of a node.
struct Flight
  to: Int
  from: Int
  message: Rpc.Message
end

## `every` is the `snapshot_every` of the nodes and `bytes` their `max_bytes` (which is the size of a chunk of a
## snapshot too).
##
## `initial` is how many of the nodes, the first ones, are members of the group at the start: the others know it but
## are not in it, and wait for a `Config` entry that has them: they start as nodes that are joining.
##
## `installs` counts the snapshots of a leader that a node restored. `versions` is the newest version of the state
## machine that each node supports, and a restart upgrades the node by one up to `newest`, as a rolling upgrade does.
##
## `saved` is the disk of each node: what the effects `SaveVote` wrote, and what a restart keeps. A `Persist` or
## `SaveSnapshot` effect waits in `writes` until the disk gets to it (`Flush`), and a restart loses what waits;
## `enqueued` counts what was put there, for the node. `reports` are the pairs of commit index and flag that the node
## asked its storage to keep (the file of a restart is any of them, or none), and `forgot` that a restart of the node
## took an older one. `history` is what the rules remember of the run. `starts` counts the restarts, which give the
## entropy of the seed of the new node, `proposals` the commands given, `reads` the reads asked, and `batch` is the most
## entries of a message. `shells` hold what each node does for the callers that wait (see `shell.agc`) and `ledger` the
## calls that clients made to them.
struct Cluster
  names: List[String]
  initial: Int
  seed: Int
  batch: Int
  every: Int
  bytes: Int
  versions: List[Int]
  newest: Int
  starts: Int
  installs: Int
  proposals: Int
  reads: Int
  nodes: List[Core.Node]
  saved: List[Core.Saved]
  writes: List[List[Core.Effect]]
  reports: List[List[Core.Saved]]
  forgot: List[Bool]
  enqueued: List[Int]
  wire: List[Flight]
  history: Invariants.History
  shells: List[Shell.Shell]
  ledger: Shell.Ledger
end

def config(
  names: List[String],
  me: String,
  seed: Int,
  batch: Int = 64,
  every: Int = 4_096,
  bytes: Int = 262_144,
  version: Int = 0,
  joining: Bool = false,
  uid: String = "",
) -> Core.Config
  Core.Config(
    me: me,
    members: names,
    election_min: 5,
    election_max: 10,
    heartbeat: 2,
    seed: seed,
    max_entries: batch,
    max_bytes: bytes,
    snapshot_every: every,
    version: version,
    joining: joining,
    uid: uid,
  )
end

def log_of(terms: List[Int]) -> Log.Log
  entries = (0...terms.size).map(
    ->(k) {
      Types.Entry(index: k + 1, term: terms[k], kind: Types.EntryKind.Command, data: Bytes.from_list([k]).unwrap!)
    },
  )

  Log.append(Log.empty(), entries)
end

## Persisted terms are at least the term of the last entry, as in a real node.
def saved_of(terms: List[Int]) -> Core.Saved
  log = log_of(terms)
  Core.Saved(term: Log.last_term(log), voted_for: none, log: log)
end

## `size` nodes named n0, n1, ..., each with the log of the terms in `logs` (sorted), at tick 0, and a silent network.
## Every node has seen the highest term of any log, so that no election is in a term that has entries of its own.
def cluster(size: Int, seed: Int, logs: List[List[Int]]) -> Cluster = batched(size, seed, logs, 64)

## The same, with at most `batch` entries in a message.
def batched(size: Int, seed: Int, logs: List[List[Int]], batch: Int) -> Cluster
  saved = (0...size).map(->(k) { saved_of(logs[k].sort) })
  top = saved.map(->(each) { each.term }).max.unwrap_or(0)
  build(seed, batch, saved.map(->(each) { each.with(term: top) }))
end

## Five logs of terms that a cluster could hold: each is a prefix of one of three branches, a leader of term 1, 2 or 3
## that started from a prefix of the branch before it, so that the same term at an index means the same entries. The
## `shape` is the five numbers that make the branches (the entries of the first, where the second leaves it and its
## own entries, where the third leaves the second and its own), a `hold` is a branch and the length that a node keeps.
def branch_logs(shape: List[Int], holds: List[List[Int]]) -> List[List[Int]]
  one = List.repeat(1, shape[0])
  two = one.take(shape[1]) + List.repeat(2, shape[2])
  three = two.take(shape[3]) + List.repeat(3, shape[4])
  branches = [one, two, three]
  held = holds.map(->(hold) { branches[hold[0]].take(hold[1]) })
  held + List.repeat([], 5 - held.size)
end

## The nodes n0, n1, ... with what each has on its disk, at tick 0, and a silent network.
def build(seed: Int, batch: Int, saved: List[Core.Saved]) -> Cluster = shaped(seed, batch, saved, 4_096, 262_144)

## The same, with a node that asks for a snapshot every `every` entries and sends at most `bytes` of a snapshot or of
## the entries of a message.
def shaped(
  seed: Int,
  batch: Int,
  saved: List[Core.Saved],
  every: Int,
  bytes: Int,
  versions: List[Int] = [],
  newest: Int = 0,
  spare: Int = 0,
) -> Cluster
  names = (0...saved.size).map(->(k) { "n#{k}" })
  initial = saved.size - spare
  named = names.take(initial)
  supported = (0...saved.size).map(->(k) { version_of(versions, k) })
  nodes = (0...saved.size).map(
    ->(k) {
      Core.recover(
        config(named, names[k], seed, batch, every, bytes, supported[k], k >= initial, Invariants.uid_of(k, 0)),
        0,
        saved[k],
      ).unwrap!
    },
  )

  Cluster(
    names: names,
    initial: initial,
    seed: seed,
    batch: batch,
    every: every,
    bytes: bytes,
    versions: supported,
    newest: newest,
    starts: 0,
    installs: 0,
    proposals: 0,
    reads: 0,
    nodes: nodes,
    saved: saved,
    writes: saved.map(->(_) { [] }),
    reports: saved.map(->(_) { [] }),
    forgot: saved.map(->(_) { false }),
    enqueued: saved.map(->(_) { 0 }),
    wire: [],
    history: Invariants.empty(saved.size).with(initial: named),
    shells: saved.map(->(_) { Shell.new(0) }),
    ledger: Shell.empty(),
  )
end

## The ops in order, or the first rule that one of them breaks.
def run(start: Cluster, ops: List[Op]) -> Result[Cluster]
  current = start
  for op in ops
    current = try apply(current, op)
  end

  ok(current)
end

def apply(c: Cluster, op: Op) -> Result[Cluster]
  case op
    Op.Tick(i, dt) -> drive(c, i, Core.Input.Tick(c.nodes[i].now + dt))
    Op.Deliver(k) -> deliver(c, k)
    Op.Drop(k) -> ok(taken(c, k).cluster)
    Op.Duplicate(k) -> ok(duplicated(c, k))
    Op.Restart(i) -> restart(c, i)
    Op.Flush(i) -> flush(c, i)
    Op.Propose(i) -> drive(c.with(proposals: c.proposals + 1), i, Core.Input.Propose(command(c.proposals)))
    Op.Read(i) -> drive(c.with(reads: c.reads + 1), i, Core.Input.Read(c.reads))
    Op.Settle(rounds) -> fair(c, rounds)
  end
end

## A fair network and fair disks: every message that is in flight is delivered, in order, with those that it causes,
## and when none is left, the disk of a node does its first write, and so on until nothing is left. When `live` is
## given, a message to or from another node is lost; the disks of all the nodes still write.
def drain(start: Cluster, live: Optional[List[Int]] = none) -> Result[Cluster]
  current = start
  for _ in 0...2000
    current = silenced(current, live)
    return ok(current) if current.wire.empty? and current.writes.all?(->(waiting) { waiting.empty? })

    if current.wire.empty?
      current = try flush(current, current.writes.find_index(->(waiting) { not waiting.empty? }).unwrap!)
    else
      current = try deliver(current, 0)
    end
  end

  error("the network never went quiet")
end

## The command of the n-th proposal.
def command(n: Int) -> Bytes = Bytes.from_list([n % 256]).unwrap!

## The heartbeat of the leader `leader` of `term`, which holds nothing.
def append(term: Int, leader: String) -> Rpc.Message
  Rpc.Message.Append(
    Rpc.AppendEntries(term: term, leader: leader, prev_index: 0, prev_term: 0, entries: [], leader_commit: 0),
  )
end

## The no-op that a leader of `term` writes at `index`.
def noop(index: Int, term: Int) -> Types.Entry
  Types.Entry(index: index, term: term, kind: Types.EntryKind.Noop, data: Bytes.from_list([]).unwrap!)
end

## The disk of a node does its first write, and the node is told.
def flush(c: Cluster, i: Int) -> Result[Cluster]
  return ok(c) if c.writes[i].empty?

  case c.writes[i][0]
    Core.Effect.Persist(cut, entries) ->
      disk = c.saved[i]
      kept = Log.truncate_after(disk.log, cut.unwrap_or(Log.last_index(disk.log)))
      try must(entries[0].index == Log.last_index(kept) + 1, "#{c.names[i]} wrote entries that do not follow its disk")
      written = c.saved[i].with(log: Log.append(kept, entries))
      last = entries[entries.size - 1]
      moved = c.with(saved: c.saved.set(i, written), writes: c.writes.set(i, c.writes[i].drop(1)))
      if cut.some?
        try Invariants.durable(moved.history, moved.saved)
      end

      drive(moved, i, Core.Input.Persisted(last.index, last.term))

    Core.Effect.SaveSnapshot(snapshot, tail) ->
      disk = c.saved[i]
      try must(
        tail == Types.Tail.Drop or Log.term_at(disk.log, snapshot.index) == some(snapshot.term),
        "#{c.names[i]} saved a snapshot at #{snapshot.index} that keeps the entries after an entry that its disk has not",
      )

      log = case tail
        Types.Tail.Keep -> Log.compact(disk.log, snapshot.index, snapshot.term)
        Types.Tail.Drop -> Log.based(snapshot.index, snapshot.term)
      end

      written = disk.with(log: log, snapshot: some(snapshot))
      moved = c.with(saved: c.saved.set(i, written), writes: c.writes.set(i, c.writes[i].drop(1)))
      try Invariants.durable(moved.history, moved.saved)
      drive(moved, i, Core.Input.Persisted(snapshot.index, snapshot.term))

    _ -> error("a write that is not a Persist or a SaveSnapshot")
  end
end

def deliver(c: Cluster, k: Int) -> Result[Cluster]
  t = taken(c, k)
  case t.flight
    none -> ok(c)
    some(f) -> hear(t.cluster, f.to, f.from, f.message)
  end
end

## `rounds` ticks of every node (of the nodes in `live`, when it is given), each followed by the delivery of what it
## sent.
def fair(start: Cluster, rounds: Int, live: Optional[List[Int]] = none) -> Result[Cluster]
  running = live.unwrap_or((0...start.nodes.size).map(->(i) { i }))
  current = start
  for _ in 0...rounds
    for i in running
      current = try drain(try apply(current, Op.Tick(i, 1)), live)
    end
  end

  ok(current)
end

def leaders_now(c: Cluster) -> List[String]
  c.nodes.select(->(node) { node.role == Core.Role.Leader }).map(->(node) { node.config.me })
end

## The shorthands of the tests of single rules: a RequestVote message, a follower `v` of the group v, a, b at tick 0
## with what it saved, a log that has nothing, and whether the effects of a step grant a vote.
def request(term: Int, candidate: String, last_index: Int, last_term: Int) -> Rpc.Message
  Rpc.Message.Request(
    Rpc.RequestVote(term: term, candidate: candidate, last_log_index: last_index, last_log_term: last_term),
  )
end

def voter(saved: Core.Saved) -> Core.Node = Core.recover(config(["v", "a", "b"], "v", 7), 0, saved).unwrap!

def fresh() -> Core.Saved = saved_of([])

def granted?(stepped: Core.Stepped) -> Bool
  stepped.effects.any?(
    ->(effect) {
      case effect
        Core.Effect.Send(_, Rpc.Message.Voted(reply)) -> reply.granted
        _ -> false
      end
    },
  )
end

def must(condition: Bool, text: String) -> Result[Void] = Invariants.must(condition, text)

## The step of a generated schedule: a kind from 0 to 15, a node and a number. Most kinds are ticks, and the rest are
## drops, duplicates, restarts, disk writes, commands, rounds of the fair network and deliveries.
def op_of(kind: Int, node: Int, arg: Int, size: Int) -> Op
  at = node % size
  case kind
    0 -> Op.Tick(at, arg % 7 + 1)
    1 -> Op.Tick(at, arg % 7 + 1)
    2 -> Op.Tick(at, arg % 7 + 1)
    3 -> Op.Drop(arg)
    4 -> Op.Duplicate(arg)
    5 -> Op.Restart(at)
    6 -> Op.Flush(at)
    7 -> Op.Flush(at)
    8 -> Op.Propose(at)
    9 -> Op.Propose(at)
    10 -> Op.Settle(arg % 3 + 1)
    11 -> Op.Read(at)
    _ -> Op.Deliver(arg)
  end
end

def ops_text(ops: List[Op]) -> String = ops.map(->(op) { "#{op}" }).join(" ")

## Rounds of the fair network (`fair`, with `live`) until `done` holds of the cluster, or the rounds are over: the
## cluster is given then, and `done` says whether it holds.
def fair_until(
  start: Cluster,
  rounds: Int,
  done: Fn[Cluster, Bool],
  live: Optional[List[Int]] = none,
) -> Result[Cluster]
  current = start
  for _ in 0...rounds
    return ok(current) if done.call(current)

    current = try fair(current, 1, live)
  end

  ok(current)
end

## Rounds of the fair network, one tick of every node each, until some node leads.
def elected(start: Cluster, rounds: Int) -> Result[Cluster]
  current = try fair_until(start, rounds, ->(c) { not leaders_now(c).empty? })
  try must(not leaders_now(current).empty?, "no leader after #{rounds} rounds")
  ok(current)
end

## The names of the nodes that are members at the start.
def initial_names(c: Cluster) -> List[String] = c.names.take(c.initial)

## The uid of the data of node `i`: it is another each time that its disk is wiped.
def uid(c: Cluster, i: Int) -> String = Invariants.uid_of(i, c.history.wipes[i])

## The node comes back with new entropy for its seed, as the member does, with what its disk has: the writes that were
## waiting are lost, and its state machine starts over.
def restart(c: Cluster, i: Int) -> Result[Cluster] = come_back(c, i, true)

## The node comes back on an empty disk with another uid, having lost its votes and its entries. The simulator wipes
## only the nodes that the group does not list now (a record of the options has no uid, so it would hold the new disk).
def wipe(c: Cluster, i: Int) -> Result[Cluster]
  lost = c.with(saved: c.saved.set(i, fresh()), history: Invariants.wiped(c.history, i, c.saved[i]))

  come_back(lost, i, false)
end

## The node goes for good: the calls and the reads that it held end, as they do when a node ends.
def retire(c: Cluster, i: Int) -> Result[Cluster]
  gone = c.with(history: Invariants.restarted(c.history, i, c.saved[i]))
  shelled(gone, i, try Shell.closing(held_by(gone, i), i, gone.history, gone.starts, gone.nodes[i].commit_index))
end

## A message comes to node `j` from node `from`. The calls that members forward are the shell's, as in `Inbound`; the
## others are for the core.
def hear(c: Cluster, j: Int, from: Int, message: Rpc.Message) -> Result[Cluster]
  case message
    Rpc.Message.Forward(forward) ->
      shelled(c, j, try Shell.forwarded(held_by(c, j), j, c.history, c.nodes[j], c.names[from], forward))

    Rpc.Message.Forwarded(reply) ->
      shelled(c, j, try Shell.answered(held_by(c, j), j, c.history, c.nodes[j], c.names[from], reply))

    Rpc.Message.Request(_) -> drive(c, j, Core.Input.Received(c.names[from], message))
    Rpc.Message.Voted(_) -> drive(c, j, Core.Input.Received(c.names[from], message))
    Rpc.Message.Append(_) -> drive(c, j, Core.Input.Received(c.names[from], message))
    Rpc.Message.Appended(_) -> drive(c, j, Core.Input.Received(c.names[from], message))
    Rpc.Message.Install(_) -> drive(c, j, Core.Input.Received(c.names[from], message))
    Rpc.Message.Installed(_) -> drive(c, j, Core.Input.Received(c.names[from], message))
  end
end

## A client makes a call to node `i`: a read, a command with bytes of its own, or an edit of the members.
def call(c: Cluster, i: Int, read: Bool, edit: Optional[Types.Edit] = none) -> Result[Cluster]
  asking = Shell.asking(c.shells[i], c.ledger, i, read, c.history.committed.size, edit)
  held = Shell.carried(asking.shell, asking.ledger)
  shelled(c, i, try Shell.arrive(held, i, c.history, c.nodes[i], asking.who, asking.ask))
end

## One step of node `i`, and every rule that the step must keep. `client` is the caller of the command that is the
## input.
def drive(c: Cluster, i: Int, input: Core.Input, client: Optional[Calls.Who] = none) -> Result[Cluster]
  before = c.nodes[i]
  stepped = Core.step(before, input)
  try must(stepped.node.term >= before.term, "#{c.names[i]} went from term #{before.term} to #{stepped.node.term}")
  try Invariants.stranger(c.history, before, stepped, input)
  try Invariants.signed(uid(c, i), stepped)
  try Invariants.campaigning(uid(c, i), listed_at_start?(c, i), stepped)
  heard = try Invariants.counting(Invariants.hearing(c.history, stepped, input), before, stepped, input)
  heard = try Invariants.leave(heard, i, before, stepped, input)
  try Invariants.ballots(stepped)
  replayed = try replay(c.with(history: heard), i, stepped)
  sent = try flights(c, i, stepped)
  disks = c.saved.set(i, replayed.saved)
  nodes = c.nodes.set(i, stepped.node)
  history = try Invariants.commits(accepted(heard, input, stepped), c.names, i, before, stepped, disks)
  history = try Invariants.applying(history, c.names, i, stepped, c.versions[i])
  try keeping(history, c.names[i], replayed, before, stepped.node, c.reports[i])
  blind = blinded(history, c, i, before, stepped)
  matched = case stepped.node.commit_index == before.commit_index and stepped.node.removed == before.removed
    true -> false
    _ -> try strict(history, c, i, stepped.node, blind)
  end

  history = try Invariants.reading(history, c.names, i, before, input, stepped)
  try Invariants.append_only(before, stepped.node)
  # `changing` reads what `commits` has just recorded, so it goes after it.
  try Invariants.changing(history, before, stepped.node)
  if keeps_records?(before, stepped.node, input)
    try Invariants.recorded(history, stepped.node)
  end

  reports = case replayed.given.empty?
    true -> c.reports
    _ -> c.reports.set(i, remembered(c.reports[i], replayed.given))
  end

  forgot = forgetting(c, i, matched, blind)

  moved = c.with(
    nodes: nodes,
    saved: disks,
    writes: c.writes.set(i, replayed.writes),
    reports: reports,
    forgot: forgot,
    enqueued: c.enqueued.set(i, c.enqueued[i] + replayed.writes.size - c.writes[i].size),
    wire: c.wire + sent,
    history: history,
    installs: c.installs + restores(stepped.effects),
  )

  if stepped.node.log != before.log
    try Invariants.log_matching(nodes, i)
    # Only an entry that a leader appends makes a voter.
    try Invariants.promoted(history, c.names, before, stepped.node, disks)
  end

  if stepped.node.term != before.term or stepped.node.voted_for != before.voted_for
    moved = try note_vote(moved, i)
  end

  if before.role == Core.Role.Leader
    if before.progress.size > stepped.node.progress.size
      try Invariants.farewell(history, c.names, before, stepped.node, disks)
    end
  elsif stepped.node.role == Core.Role.Leader
    moved = moved.with(history: try Invariants.leading(moved.history, c.names, stepped.node))
  end

  shelled_up = try shelled(
    moved,
    i,
    try Shell.stepped(held_by(moved, i), i, moved.history, stepped.node, stepped.effects, client),
  )

  snapshotted(shelled_up, i, stepped.effects)
end

# What `forgot` is for node `i` after a step: a snapshot that it restored makes it not know when the entries that it
# skipped hold something that its list does not (an Add and a Remove of its data inside it), and a step that it was
# right in makes it know again.
def forgetting(c: Cluster, i: Int, matched: Bool, blind: Bool) -> List[Bool]
  if blind
    c.forgot.set(i, true)
  elsif matched and c.forgot[i]
    c.forgot.set(i, false)
  else
    c.forgot
  end
end

# Whether the step restored a snapshot after which the lists that the node saw (those up to its old commit index, and
# the one of the snapshot) say something else than every committed entry does.
def blinded(h: Invariants.History, c: Cluster, i: Int, before: Core.Node, stepped: Core.Stepped) -> Bool
  return false if restores(stepped.effects) == 0

  at = stepped.node.commit_index
  snapshot_holds = Invariants.members_after(h.committed, at, initial_names(c)).any?(->(m) { own_record?(c, i, m) })
  seen = lists_with(h, c, i, before.commit_index) + [snapshot_holds]
  left?(seen) != left?(lists_with(h, c, i, at))
end

# Whether a record of a list is the data that node `i` has now, which the run knows by the disk that it gave it (a
# wipe makes another uid): a record with its uid, or one with none for a member of the options. It does not read the
# rules of the core, so a name that another disk held before is not the node.
def own_record?(c: Cluster, i: Int, member: Types.Member) -> Bool
  member.name == c.names[i] and (member.uid == uid(c, i) or (member.uid.empty? and listed_at_start?(c, i)))
end

# The node is a member of the options with the disk that it started with: a wiped one is no longer the record that the
# options made.
def listed_at_start?(c: Cluster, i: Int) -> Bool = i < c.initial and c.history.wipes[i] == 0

# Whether each committed list up to `commit` holds node `i`, in order, the options first for a member of them.
def lists_with(h: Invariants.History, c: Cluster, i: Int, commit: Int) -> List[Bool]
  entries = h.committed.take(commit).select(->(entry) { entry.kind == Types.EntryKind.Config })
  states = entries.map(
    ->(entry) {
      Invariants.members_after(h.committed, entry.index, initial_names(c)).any?(->(m) { own_record?(c, i, m) })
    },
  )

  case listed_at_start?(c, i)
    true -> [true] + states
    _ -> states
  end
end

# The node was in a list and the last one up to `commit` does not have it.
def left?(held: List[Bool]) -> Bool = held.any?(->(listed) { listed }) and not held.last

# The flag is what the committed lists say: the node was in one and the last does not have it. A restart that took an
# older pair of the file, or a snapshot of the leader that skipped an Add and a Remove of its data (`blinded`), may not
# know it yet, until it does: then it is held to it again. Says whether it was right. It is called when the commit
# index or the flag moved, as the committed lists cannot say more than that.
def strict(h: Invariants.History, c: Cluster, i: Int, node: Core.Node, blind: Bool) -> Result[Bool]
  held = lists_with(h, c, i, node.commit_index)
  expected = left?(held)
  try must(
    not node.removed or expected,
    "#{c.names[i]} is flagged removed at commit #{node.commit_index}, but the committed lists say #{held}",
  )

  try must(
    node.removed or not expected or c.forgot[i] or blind,
    "#{c.names[i]} is not flagged removed at commit #{node.commit_index}, but the committed lists say #{held}",
  )

  ok(node.removed == expected)
end

# What the node asks its storage to keep, against what the run committed and what its disk holds: pairs that never go
# back from the last one it gave (`past` are the ones since it started), and one whenever what is durable of its commit
# index went past the last one that the run saw it give or the base that its disk had then (what is durable of the
# commit index may dip while a snapshot replaces the log), or the flag changed, and only then. It runs at each step, so
# a step with no pair and no change looks at two numbers.
def keeping(
  h: Invariants.History,
  name: String,
  replayed: Replayed,
  before: Core.Node,
  node: Core.Node,
  past: List[Core.Saved],
) -> Result[Void]
  seen = given_up_to(past)
  due = durable(node) > seen or node.removed != before.removed
  if replayed.given.empty?
    return ok() if node.commit_index == before.commit_index and node.persisted == before.persisted
    return ok() if not due

    return error(
      "#{name} gave no commit index to keep at commit #{node.commit_index}, durable up to #{node.persisted}",
    )
  end

  try must(due, "#{name} gave a commit index to keep at #{node.commit_index}, which it had given up to #{seen}")
  last = past_commit(past)
  for pair in replayed.given
    try Invariants.keeping(h, name, replayed.saved, pair.commit, pair.removed)
    return error("#{name} keeps the commit index #{pair.commit} after #{last}") if pair.commit < last

    last = pair.commit
  end

  ok()
end

# The commit index that a node starts with, or that it has given: the larger of the last pair and its snapshot base.
def given_up_to(past: List[Core.Saved]) -> Int
  case past.empty?
    true -> 0
    _ -> [past.last.commit, past.last.snapshot.map(->(snapshot) { snapshot.index }).unwrap_or(0)].max.unwrap!
  end
end

def past_commit(past: List[Core.Saved]) -> Int
  case past.empty?
    true -> 0
    _ -> past.last.commit
  end
end

def durable(node: Core.Node) -> Int
  if node.commit_index < node.persisted
    node.commit_index
  else
    node.persisted
  end
end

# The leader makes the record of a member that left when it takes a change or comes to lead, and the steps with the
# progress of a leader are the ones that cost the property tests of the core their budget.
def keeps_records?(before: Core.Node, after: Core.Node, input: Core.Input) -> Bool
  case input
    Core.Input.Change(_) -> after.role == Core.Role.Leader
    _ -> before.role != Core.Role.Leader and after.role == Core.Role.Leader
  end
end

private

struct Replayed
  saved: Core.Saved
  writes: List[Core.Effect]
  given: List[Core.Saved]
end

struct Taken
  cluster: Cluster
  flight: Optional[Flight]
end

def come_back(c: Cluster, i: Int, kept: Bool) -> Result[Cluster]
  before = c.nodes[i]
  entropy = c.seed + 7919 * (c.starts + 1)
  version = upgraded(c.versions[i], c.newest)
  late = lagged(c.saved[i], c.reports[i], entropy, kept)
  node = try Core.recover(
    config(
      initial_names(c),
      c.names[i],
      entropy,
      c.batch,
      c.every,
      c.bytes,
      version,
      not listed_at_start?(c, i),
      uid(c, i),
    ),
    before.now,
    late,
  )

  try must(
    not kept or node.term >= before.term,
    "#{c.names[i]} came back in term #{node.term} from term #{before.term}",
  )

  older = (kept and c.forgot[i]) or late.commit != c.saved[i].commit or late.removed != c.saved[i].removed

  # `Raft.start` refuses by this flag, so it must say what the lists say, unless the pair was older, or the node does
  # not know what a snapshot that it restored skipped, such as an Add and a Remove of its data (`forgot`).
  left = left?(lists_with(c.history, c, i, node.commit_index))
  try must(
    older or c.forgot[i] or Core.removed?(node) == left,
    "#{c.names[i]} came back at commit #{node.commit_index} with the flag #{Core.removed?(node)}, against the lists",
  )

  nodes = c.nodes.set(i, node)
  try Invariants.log_matching(nodes, i)
  back = c.with(
    saved: c.saved.set(i, late),
    reports: c.reports.set(i, [late]),
    forgot: c.forgot.set(i, older),
    nodes: nodes,
    versions: c.versions.set(i, version),
    writes: c.writes.set(i, []),
    starts: c.starts + 1,
    history: Invariants.restarted(c.history, i, c.saved[i]),
  )

  closed = try Shell.closing(held_by(back, i), i, back.history, back.starts, Log.base_index(node.log))
  note_vote(try shelled(back, i, closed), i)
end

# The last few pairs are enough for a restart to pick from, and keep a step from growing with the run.
def remembered(past: List[Core.Saved], found: List[Core.Saved]) -> List[Core.Saved]
  case found.empty?
    true -> past
    _ -> (past + found).drop([past.size + found.size - 6, 0].max.unwrap!)
  end
end

# Any value that was reported, or the nothing of a file that was never written, as the file of a restart.
def lagged(saved: Core.Saved, past: List[Core.Saved], entropy: Int, kept: Bool) -> Core.Saved
  if not kept or past.empty?
    saved
  else
    pick = entropy.bit_and(1023) % (past.size + 1)
    if pick == past.size
      saved.with(commit: 0, removed: false)
    else
      saved.with(commit: past[pick].commit, removed: past[pick].removed)
    end
  end
end

# The state machine of the node gives its state at the index that the core asked for: the entries that it was handed,
# which must be what the run committed up to there.
def snapshotted(c: Cluster, i: Int, effects: List[Core.Effect]) -> Result[Cluster]
  current = c
  for effect in effects
    case effect
      Core.Effect.Snapshot(index, term) ->
        entries = current.history.applied[i]
        try must(
          entries.size == index,
          "#{current.names[i]} was asked for a snapshot at #{index} after #{entries.size}",
        )

        try must(
          entries == current.history.committed.take(index),
          "#{current.names[i]} would snapshot what the run did not commit",
        )

        members = Core.members_at(current.nodes[i], index)
        try must(
          members == Invariants.members_after(current.history.committed, index, initial_names(current)),
          "#{current.names[i]} would snapshot at #{index} with the members #{members}",
        )

        snapshot = Invariants.snapshot_of(entries, term, members)
        current = try drive(current, i, Core.Input.Snapshotted(snapshot))

      _ -> next
    end
  end

  ok(current)
end

def restores(effects: List[Core.Effect]) -> Int
  effects.select(
    ->(effect) {
      case effect
        Core.Effect.Restore(_) -> true
        _ -> false
      end
    },
  ).size
end

def version_of(versions: List[Int], i: Int) -> Int
  if i < versions.size
    versions[i]
  else
    0
  end
end

def upgraded(version: Int, newest: Int) -> Int
  if version < newest
    version + 1
  else
    version
  end
end

def held_by(c: Cluster, i: Int) -> Shell.Carried = Shell.carried(c.shells[i], c.ledger)

# What the shell of node `i` did: its state and the ledger, the messages that it sent, and then the inputs that
# the core
# of the node takes, each with its own checks.
def shelled(c: Cluster, i: Int, done: Shell.Carried) -> Result[Cluster]
  sent = done.sent.map(
    ->(message) { Flight(to: c.names.index(message.to).unwrap!, from: i, message: message.message) },
  )

  current = c.with(shells: c.shells.set(i, done.shell), ledger: done.ledger, wire: c.wire + sent)
  for next in done.inputs
    current = try drive(current, i, next.input, next.client)
  end

  ok(current)
end

def silenced(c: Cluster, live: Optional[List[Int]]) -> Cluster
  case live
    some(up) -> c.with(wire: c.wire.select(->(f) { up.include?(f.to) and up.include?(f.from) }))
    none -> c
  end
end

def taken(c: Cluster, k: Int) -> Taken
  return Taken(cluster: c, flight: none) if c.wire.empty?

  at = k % c.wire.size
  Taken(cluster: c.with(wire: c.wire.take(at) + c.wire.drop(at + 1)), flight: some(c.wire[at]))
end

def duplicated(c: Cluster, k: Int) -> Cluster
  if c.wire.empty?
    c
  else
    c.with(wire: c.wire.push(c.wire[k % c.wire.size]))
  end
end

def accepted(h: Invariants.History, input: Core.Input, stepped: Core.Stepped) -> Invariants.History
  case input
    Core.Input.Propose(data) -> Invariants.accepting(h, data, stepped)
    Core.Input.Change(members) -> Invariants.accepting_change(h, members, stepped)
    _ -> h
  end
end

def note_vote(c: Cluster, i: Int) -> Result[Cluster]
  ok(c.with(history: try Invariants.voting(c.history, i, c.nodes[i])))
end

# The shell writes a `SaveVote` before the effects after it: when a message leaves, the term and vote of the node, as
# they are after the step, must be what was written. A `Persist` waits for the disk, and a reply that vouches for
# entries never leaves before they are on it.
def replay(c: Cluster, i: Int, stepped: Core.Stepped) -> Result[Replayed]
  now = c.saved[i]
  writes = c.writes[i]
  given: List[Core.Saved] = []
  deposed = false
  for effect in stepped.effects
    case effect
      Core.Effect.SaveVote(term, voted_for) -> now = now.with(term: term, voted_for: voted_for)
      Core.Effect.SaveCommit(index, removed) ->
        now = now.with(commit: index, removed: removed)
        given = given.push(now)

      Core.Effect.Persist(_, _) -> writes = writes.push(effect)
      Core.Effect.SaveSnapshot(_, _) -> writes = writes.push(effect)
      Core.Effect.Deposed -> deposed = true
      Core.Effect.Send(to, message) ->
        try must(
          now.term == stepped.node.term and now.voted_for == stepped.node.voted_for,
          "a message left before the term and the vote were saved",
        )

        kept = Invariants.message(c.history, now, stepped.node, to, message, c.batch)
        if not kept.ok?
          led = try retiring(c.nodes[i], stepped.node, deposed, kept)
          try Invariants.message(c.history, now, led, to, message, c.batch)
        end

      _ -> next
    end
  end

  ok(Replayed(saved: now, writes: writes, given: given))
end

# A message that goes out before the `Deposed` of a step that retires a leader is the leader's: it led when it sent it
# (a leader may raise the version, send the entry and be taken out of the voters by a commit in one step). The node as
# it led then, or the rule that the message broke when the step is no such step.
def retiring(before: Core.Node, after: Core.Node, deposed: Bool, broken: Result[Void]) -> Result[Core.Node]
  retires = before.role == Core.Role.Leader and after.role != before.role and after.term == before.term
  if retires and not deposed
    ok(after.with(role: Core.Role.Leader))
  else
    error(broken.message)
  end
end

def flights(c: Cluster, i: Int, stepped: Core.Stepped) -> Result[List[Flight]]
  sent: List[Flight] = []
  for effect in stepped.effects
    case effect
      Core.Effect.Send(to, message) ->
        target = try c.names.index(to).to_result("unknown member #{to}")
        sent = sent.push(Flight(to: target, from: i, message: message))
      _ -> next
    end
  end

  ok(sent)
end
