## The simulator: the nodes and the disks of `cluster.agc`, under a clock that moves by hand and a network that loses,
## repeats, delays and cuts, with nodes that crash and come back. Every random choice comes from one seed, so a run is
## replayed by its plan, and the rules of `invariants.agc` are checked after every step of every node.
##
## The clock counts the ticks of the core. It jumps to the next thing that happens: a message arriving, a disk
## finishing a write, a node coming back, an act of the script, or a node whose time is due (the election timeout of a
## follower or the heartbeat of a leader). A node is always told the time before anything else, so this is the same as
## a shell that ticks every node at every tick, with the ticks that change nothing left out.
##
## A restart keeps what the disk has, which is the terms and votes that `SaveVote` wrote and the entries that a flush
## finished (a write that has not finished is lost), and gives the node new entropy, as the contract of `recover` says.
##
## A plan has a time of faults, then the faults stop: the network is whole and fair, the nodes that were down come
## back, and `play` proves that the group recovers within a bounded time (see `ELECT_ROUNDS`).
##
## What it does not test, and the shell of P2 must keep: a `SaveVote` is durable before any effect that follows it (the
## simulator writes it at once, and only checks that no message leaves before it); a `Persist` that cuts the log and
## appends is one atomic write (a flush here is whole, so there are no torn writes); and a disk never loses what it
## flushed.

import Calls from "../src/core/calls"
import Cluster from "cluster"
import Core from "../src/core/core"
import Invariants from "invariants"
import Log from "../src/core/log"
import Types from "../src/types"
import Rng from "../src/core/rng"
import Rpc from "../src/core/rpc"
import Shell from "shell"
import Versions from "../src/core/versions"

## The rounds of elections that the group is given after the faults stop, each as long as the longest election
## timeout. A round elects a leader unless two nodes time out within a round trip of each other, and a node that ran
## ahead in the term while it was cut off costs a round or two before a node with the log that wins can be elected.
## Over 1500 runs of heavy faults the wait was never above 8 rounds, and a round that fails is a draw of timeouts that
## is not likely to repeat, so 30 is a margin that a failure of `play` is not a matter of luck. A group that nodes left
## for good may need every node that is left to vote for one candidate (4 of 4, with the two that stayed and a log ahead
## of the other two), which took 31 rounds once in 9000 runs, so the margin is 60.
ELECT_ROUNDS = 60

## The most bytes of a message, which cuts a snapshot of some entries into chunks and a long log into messages.
CHUNK = 128

## The same for a plan with spare nodes, so that a message holds a `Config` entry: one of the 7 nodes that a plan has
## at most, one of them a member that is to catch up (with its target), is 350 bytes.
CHUNK_GROWN = 352

## The ticks that the opening of a plan that grows has, for a leader and for its first change to commit with no faults.
OPENING_TICKS = 2_000

## The fresh commands that the leader is given when the group is stable.
FRESH = 2

## The faults of the network and the disks, while they last. `drop` and `duplicate` are percentages of the messages.
## A message takes 1 to `1 + jitter` ticks, and a write 1 to `1 + disk`: a message sent later can arrive earlier, which
## is reordering.
struct Rates
  drop: Int
  duplicate: Int
  jitter: Int
  disk: Int
end

## What a plan does at a time: give a command to the leader (the one of the number modulo the leaders, or the node of
## that number when there is none), ask every leader for a read (or the node of the number when there is none), crash
## a node or the leader for some ticks, cut a set of nodes (the bits of a number) off from the rest for some ticks, or
## cut the leader alone. A `Call` is a client that asks the node of that number (any node, a follower too) for a read
## or a command, by the parity of the second number: the shell of the node forwards it to the leader that it knows. The
## client waits for the node to lead or to know a leader (a call before that is refused at once, and says little), for
## as many tries, 6 ticks apart, as the second number halved, modulo 8, says. When the bits 4 and 5 of the second
## number are set the call is an edit of the members, to add or to remove a node (the parity says), whose answer the ledger
## checks.
## A `Change(n)` asks the leader (or the node of that number when none leads) to add the node `n` of the group (modulo
## its size) if it is not a member, or to remove it if it is: a single-server change of the members.
## A node that is added goes in as a `Promotable` that the leader makes a voter once it has caught up, and the leader
## may be the node that is removed. `Gone(n)` is the node `n` (modulo the group) that goes down for good, which is done
## only to a node that the group does not need: not a member that is catching up, and not one without which the voters
## of the members that the leader holds, or of the ones that were committed, would be under a majority.
## `Mute` loses what the nodes of the first set send to the nodes of the second (a node that
## hears and cannot answer), and `Deafen` what the leader would hear, so that it still sends.
## `Wipe(n, ticks)` takes the node `n` (modulo the group) down and brings it back after the ticks on an empty disk and
## with another uid: it has lost its votes and its entries. A wipe loses data, which no rule of Raft survives for more
## than a minority of the voters, so it is done only to a node that the group does not list now (a member of the options
## has a record with no uid, which is not checked, so while it is listed a wiped disk would be taken for it), that
## runs, and whose disk the group does not need: the other members of the quorum of each committed entry hold it by
## themselves, and more than half of the voters of every list that the run may go back to are neither gone nor wiped
## (as for `Gone`). A node that was wiped comes back into the group by a removal and an addition, two changes; until
## then it is no member that the rules wait for. It comes back as a node that is joining, with the lists of the group
## that name the old data before its own record: it must not campaign by them (`Invariants.campaigning`).
enum Act
  Propose(Int)
  Read(Int)
  Call(Int, Int)
  Crash(Int, Int)
  CrashLeader(Int, Int)
  Cut(Int, Int)
  Isolate(Int, Int)
  Mute(Int, Int, Int)
  Deafen(Int, Int)
  Change(Int)
  Gone(Int)
  Wipe(Int, Int)
end

## An act, `gap` ticks after the one before it, and one more: two acts of a plan are never at the same tick.
struct Move
  gap: Int
  act: Act
end

## A run: `size` nodes that send at most `batch` entries in a message and ask for a snapshot every `snapshot_every`
## entries (and send at most `CHUNK` bytes of one in a message, `CHUNK_GROWN` with spare nodes), the faults, the
## script, and `tail` ticks of faults after the last act. Its `sim_seed` makes every random choice of the run (not the seed of `prop`, which makes
## the plan). `versions` are the newest versions of the machine that the nodes support at the start (0 for a node that
## has none in the list), and a node that restarts goes up by one, to `newest` at most: a rolling upgrade. The last
## `spare` nodes are not members at the start: they know the group, and are in it only after a `Change` adds them. A
## plan that `grow`s opens with no faults until the leader has added the first spare node and the change is committed.
struct Plan
  size: Int
  sim_seed: Int
  batch: Int
  snapshot_every: Int
  rates: Rates
  moves: List[Move]
  tail: Int
  versions: List[Int] = []
  newest: Int = 0
  spare: Int = 0
  grow: Bool = false
end

## Something that happens at a time. `Write` is a disk that finishes its first write and `Revive` a node that comes
## back, each for the incarnation of the node (its number of crashes) that scheduled it, so that one that was
## scheduled before a crash does nothing. `Heal` is the end of the cut that has the number, `Calm` the end of the
## faults.
enum Event
  Arrive(Cluster.Flight)
  Write(Int, Int)
  Revive(Int, Int)
  Heal(Int)
  Do(Act)
  Calm
end

## `up` says which nodes run, `gone` which never will again, and `crashes` counts the crashes of each. `forgot` says
## which nodes came back when the run had committed their removal, or on a wiped disk: such a node may know no commit
## (its disk keeps the commit index lazily, and a wiped one has none) and may ask for votes again. `wiping` says which nodes come back
## wiped, and `wiped` which have been or will be: the group does not count on them. `blocked` says,
## for the node of each row, which nodes it cannot send to (empty: nothing is lost). `cuts` counts the cuts, `queue`
## has the events of each time in the order they were made, and `events` counts what happened. `calm` is true when the
## faults have stopped, and `since` is, for each node, the clock of the last time that its term changed or that the
## faults stopped.
struct Sim
  cluster: Cluster.Cluster
  clock: Int
  rng: Int
  rates: Rates
  calm: Bool
  up: List[Bool]
  gone: List[Bool]
  forgot: List[Bool]
  wiping: List[Bool]
  wiped: List[Bool]
  crashes: List[Int]
  blocked: List[List[Bool]]
  cuts: Int
  since: List[Int]
  queue: Map[Int, List[Event]]
  events: Int
end

## How the run went after the faults stopped, in ticks: until a leader had every node in its term, and until the
## commands that it was then given were on every node; and how many changes of the members the run committed.
struct Outcome
  sim: Sim
  elected: Int
  settled: Int
  changes: Int
end

def start(plan: Plan) -> Sim = scripted(unscripted(plan), plan, 0)

# The nodes with no script: the script of a plan starts when this has run to the clock that `scripted` is given.
def unscripted(plan: Plan) -> Sim
  cluster = Cluster.shaped(
    plan.sim_seed,
    plan.batch,
    List.repeat(Cluster.fresh(), plan.size),
    plan.snapshot_every,
    chunk_of(plan),
    plan.versions,
    plan.newest,
    plan.spare,
  )

  Sim(
    cluster: cluster,
    clock: 0,
    rng: Rng.seed(plan.sim_seed, "sim"),
    rates: plan.rates,
    calm: false,
    up: List.repeat(true, plan.size),
    gone: List.repeat(false, plan.size),
    forgot: List.repeat(false, plan.size),
    wiping: List.repeat(false, plan.size),
    wiped: List.repeat(false, plan.size),
    crashes: List.repeat(0, plan.size),
    blocked: [],
    cuts: 0,
    since: List.repeat(0, plan.size),
    queue: {},
    events: 0,
  )
end

# The acts of the plan, each its `gap` after the one before, the first after `from`, and the end of the faults.
def scripted(base: Sim, plan: Plan, from: Int) -> Sim
  at = from
  current = base
  for move in plan.moves
    at = at + move.gap + 1
    current = schedule(current, at, Event.Do(move.act))
  end

  schedule(current, at + plan.tail + 1, Event.Calm)
end

def chunk_of(plan: Plan) -> Int
  if plan.spare > 0
    CHUNK_GROWN
  else
    CHUNK
  end
end

# A leader that has committed an entry of its own term, which is what a change waits for.
def committed_own?(s: Sim) -> Bool
  leaders(s).any?(
    ->(i) {
      node = s.cluster.nodes[i]
      Log.term_at(node.log, node.commit_index) == some(node.term)
    },
  )
end

## The run of a plan, as `start` has it, or, for a plan that `grow`s, after its opening: with no faults, the leader adds
## the first spare node and the change commits, and the script starts then, so that every such plan has a change
## committed whatever its faults do after.
def begin(plan: Plan) -> Result[Sim]
  return ok(start(plan)) if not plan.grow

  return error("a plan that grows needs a spare node") if plan.spare < 1

  quiet = unscripted(plan).with(rates: Rates(drop: 0, duplicate: 0, jitter: 0, disk: 0))
  led = try until(quiet, OPENING_TICKS, ->(s) { committed_own?(s) }, "no leader with an entry of its term committed")
  added = try act(led, Act.Change(plan.size - plan.spare))
  done = try until(
    added,
    added.clock + OPENING_TICKS,
    ->(s) { s.cluster.history.committed.any?(->(entry) { entry.kind == Types.EntryKind.Config }) },
    "the first change did not commit",
  )

  ok(scripted(done.with(rates: plan.rates), plan, done.clock))
end

## The plan as the `Sim.Plan(...)` that a test can hold, for the message of a failed property.
def show(plan: Plan) -> String
  rates = plan.rates
  faults = (
    "Sim.Rates(drop: #{rates.drop}, duplicate: #{rates.duplicate}, jitter: #{rates.jitter}, disk: #{rates.disk})"
  )

  moves = plan.moves.map(->(m) { "Sim.Move(gap: #{m.gap}, act: #{show_act(m.act)})" }).join(", ")
  (
    "Sim.Plan(size: #{plan.size}, sim_seed: #{plan.sim_seed}, batch: #{plan.batch}, " +
    "snapshot_every: #{plan.snapshot_every}, rates: #{faults}, moves: [#{moves}], tail: #{plan.tail}, " +
    "versions: #{plan.versions}, newest: #{plan.newest}, spare: #{plan.spare}, grow: #{plan.grow})"
  )
end

## The whole run: the faults, then the proof of recovery. An error is a rule that broke, or a group that did not
## recover in time.
def play(plan: Plan) -> Result[Outcome]
  faulty = try until(try begin(plan), 1_000_000, ->(s) { s.calm }, "the faults never stopped")
  calm_at = faulty.clock
  elected = try until(
    faulty,
    calm_at + election_bound(faulty),
    ->(s) { stable?(s) },
    "no leader that all the nodes follow, #{election_bound(faulty)} ticks after the faults stopped",
  )

  # `stable?` holds, so there is a leader.
  term = leader_of(elected).unwrap!.term
  given = try fresh(elected, FRESH)
  settled = try until(
    given,
    given.clock + settle_bound(given),
    ->(s) { converged?(s, term) },
    "the nodes did not all commit the same log, #{settle_bound(given)} ticks after the leader got #{FRESH} commands",
  )

  # Every read that was asked has been answered or failed, and one more is answered at once.
  asked = try read(settled, 0)
  answered = try until(
    asked,
    asked.clock + read_bound(asked),
    ->(s) { s.cluster.history.reads.empty? },
    "the reads of the leader were not answered, #{read_bound(asked)} ticks after the group settled",
  )

  # Every call that a client made has been answered, or failed because time ran out or the node ended.
  quiet = try until(
    answered,
    answered.clock + call_bound(answered),
    ->(s) { Shell.pending(s.cluster.ledger).empty? },
    "calls were not answered or given up, #{call_bound(answered)} ticks after the group settled: " +
    "#{Shell.pending(answered.cluster.ledger)}",
  )

  # A node that the leader in office removed is told: it holds the entry, and asks for no more votes.
  parted = try until(
    quiet,
    quiet.clock + part_bound(quiet),
    ->(s) { parted?(s) },
    "a node that the leader removed lacks its removal or asks for votes, #{part_bound(quiet)} ticks after the group settled",
  )

  changes = parted.cluster.history.committed.select(->(entry) { entry.kind == Types.EntryKind.Config }).size
  ok(Outcome(sim: parted, elected: elected.clock - calm_at, settled: settled.clock - elected.clock, changes: changes))
end

## Moves the clock to the next thing that happens and does it. An error is a rule that it broke.
def advance(s: Sim) -> Result[Sim]
  wake = next_wake(s)
  at = next_event(s)
  # The unwraps below are of what was just checked to be there.
  if wake.none? and at.none?
    error("nothing is left to happen")
  elsif wake.some? and (at.none? or wake.unwrap!.at <= at.unwrap!)
    watched(s, ticking(s.with(clock: wake.unwrap!.at, events: s.events + 1), wake.unwrap!.node))
  else
    event = s.queue[at.unwrap!][0]
    queue = after_first(s.queue, at.unwrap!)
    watched(s, fire(s.with(clock: at.unwrap!, queue: queue, events: s.events + 1), event))
  end
end

## Runs until `done` or until the clock is past `limit`, which is an error that says `text`.
def until(s: Sim, limit: Int, done: Fn[Sim, Bool], text: String) -> Result[Sim]
  current = s
  while not done.call(current)
    return error("#{text} (clock #{current.clock})") if current.clock > limit

    current = try advance(current)
  end

  ok(current)
end

## Does an act now, as the script does at its time.
def act(s: Sim, what: Act) -> Result[Sim]
  case what
    Act.Propose(which) -> propose(s, which)
    Act.Read(which) -> read(s, which)
    Act.Call(which, kind) -> call(s, which, kind)
    Act.Crash(node, ticks) -> ok(crash(s, node % s.cluster.names.size, ticks))
    Act.CrashLeader(which, ticks) -> ok(crash_leader(s, which, ticks))
    Act.Cut(mask, ticks) -> ok(cut(s, mask, ticks))
    Act.Isolate(which, ticks) -> ok(isolate(s, which, ticks))
    Act.Mute(from, to, ticks) -> ok(mute(s, from, to, ticks))
    Act.Deafen(which, ticks) -> ok(deafen(s, which, ticks))
    Act.Change(which) -> change(s, which)
    Act.Gone(which) -> gone(s, which % s.cluster.names.size)
    Act.Wipe(which, ticks) -> ok(wipe(s, which % s.cluster.names.size, ticks))
  end
end

## The nodes that run and think that they lead.
def leaders(s: Sim) -> List[Int]
  (0...s.cluster.nodes.size).select(->(i) { s.up[i] and s.cluster.nodes[i].role == Core.Role.Leader })
end

## A leader that every node of its group follows and that nothing can take the term from (so not one that its own
## removal took out of the voters, which steps down when the change commits): all the nodes run and the
## members are in its term, and no term of them has changed for as long as the longest election timeout and a heartbeat
## with its delivery (which is 3 ticks, under the shortest timeout). Every follower is then known to have heard the
## leader inside that time, or its timer would have run out and changed a term, and the heartbeats that follow come
## before the timer can run out again. A node that is not a member (one that holds a change that the group never took,
## or that was removed and never heard of it) asks for votes that nobody counts and its term moves for ever, so it is
## left out of this and of `converged?`; `Invariants.commits` still checks every step of it, so that it holds only what
## the run committed.
def stable?(s: Sim) -> Bool
  case leader_of(s)
    none -> false
    some(leader) ->
      (
        Invariants.voter_named?(leader.members, leader.config.me) and
        present(s, leader).all?(->(i) { s.clock - s.since[i] >= quiet_time(s) }) and
        (0...s.up.size).all?(->(i) { s.up[i] or s.gone[i] }) and
        present(s, leader).all?(->(i) { s.cluster.nodes[i].term == leader.term })
      )
  end
end

## The log of every member is the leader's of that term (what a snapshot did not replace of it), all of it committed and
## handed to the state machine.
def converged?(s: Sim, term: Int) -> Bool
  case leader_of(s)
    none -> false
    some(leader) ->
      leader.term == term and present(s, leader).all?(->(i) { caught_up?(s, leader, i) }) and not joining?(s, leader)
  end
end

## Whether every node that the leader in office removed holds the entry that removed it and has stopped asking for
## votes (thesis 4.2.2: the leader sends it the log up to that entry, and the heartbeat until it has answered the
## commit). The leader in office is the one that made the change: the entry is of its term, and it has no snapshot of
## a later state, as a node that needs one gets none. A node that came back since (`forgot`), or one that a leader
## before this one removed, may ask for ever until the pre-vote of P3.3, and is not looked at; with no leader nothing
## is.
def parted?(s: Sim) -> Bool
  case leader_of(s)
    none -> true
    some(leader) -> (0...s.up.size).all?(->(i) { told?(s, leader, i) })
  end
end

## The longest for a node that left to be told and to be seen quiet: the log up to its removal, as for any node that
## is behind, and the quiet time.
def part_bound(s: Sim) -> Int
  case leader_of(s)
    none -> 0
    some(_) -> settle_bound(s) + 2 * quiet_time(s)
  end
end

## The longest that a group needs to be stable after the faults stop: whole rounds of timeouts, the last messages and
## writes of the time of faults, which are still on their way, and the quiet time.
def election_bound(s: Sim) -> Int
  ELECT_ROUNDS * s.cluster.nodes[0].config.election_max + 2 + s.rates.jitter + s.rates.disk + quiet_time(s)
end

## The longest to bring every node to the log of the leader. A node that is behind has its next index moved back by one
## entry for each reply, and then gets the entries in batches of at least one, which take a round trip of 2 ticks and a
## write of 1 to confirm: an entry costs at most that and a heartbeat, which repeats a message that is lost, the 30 is
## for the timer of a node that was behind, and the rest is the last messages and writes of the time of faults.
def settle_bound(s: Sim) -> Int
  # Only asked of a group that has a leader.
  leader = leader_of(s).unwrap!
  (Log.last_index(leader.log) + 2) * (leader.config.heartbeat + 3) + 30 + s.rates.jitter + s.rates.disk
end

## The longest for a leader of a group that is whole to answer a read: a round of heartbeats, which a heartbeat that
## is due and its delivery bound, twice for a read that waits for the round before it.
def read_bound(s: Sim) -> Int = 2 * (leader_of(s).unwrap!.config.heartbeat + 3) + 10

## The longest for a call to be answered or given up in a group that is whole: the time that a call waits for the
## leader or for the state (`Calls.FORWARD_TICKS` election timeouts), and a node that is due to look at the time.
def call_bound(s: Sim) -> Int
  (Calls.FORWARD_TICKS + 2) * s.cluster.nodes[0].config.election_max + s.rates.jitter + 10
end

private

struct Wake
  at: Int
  node: Int
end

struct Chance
  sim: Sim
  value: Bool
end

def quiet_time(s: Sim) -> Int = s.cluster.nodes[0].config.election_max + 3

# The node that leads, if the run has one: the one with the highest term among those that run and lead.
def leader_of(s: Sim) -> Optional[Core.Node]
  at = leaders(s)
  if at.empty?
    none
  else
    some(s.cluster.nodes[at.max_by(->(i) { s.cluster.nodes[i].term }).unwrap!])
  end
end

# A node that runs and that an entry of the leader's term took out of what the run committed has that entry on its
# disk and its term has stopped moving. Any other node is nothing to wait for.
def told?(s: Sim, leader: Core.Node, i: Int) -> Bool
  history = s.cluster.history
  case Invariants.removal(Types.voters(history.initial), history.committed, s.cluster.names[i])
    some(entry) if dismissed?(s, leader, i, entry) ->
      Invariants.holds?(s.cluster.saved[i], entry) and s.clock - s.since[i] >= quiet_time(s)

    _ -> true
  end
end

# The leader made the change and can tell the node: it runs, has not come back since, and the leader has no snapshot
# of a later state, which is all that it could send a node that lacks an entry that the snapshot replaced.
def dismissed?(s: Sim, leader: Core.Node, i: Int, entry: Types.Entry) -> Bool
  early = leader.snapshot.map(->(snapshot) { snapshot.index <= entry.index }).unwrap_or(true)
  s.up[i] and not s.forgot[i] and entry.term == leader.term and early
end

# The members of the leader that are not gone for good, and whose data is the one that its record of them names: a node
# on a wiped disk is no member of the leader's group until a removal and an addition give it a record of its own.
def present(s: Sim, leader: Core.Node) -> List[Int]
  Invariants.members_of(s.cluster.names, leader).select(->(i) { not s.gone[i] and named_data?(s, leader, i) })
end

def lost_in_committed?(s: Sim, i: Int) -> Bool
  history = s.cluster.history
  committed = Invariants.members_after(history.committed, history.committed.size, Cluster.initial_names(s.cluster))
  held = committed.select(->(member) { member.name == s.cluster.names[i] })
  held.any?(->(member) { Invariants.lost?(history, i, member) })
end

def named_data?(s: Sim, leader: Core.Node, i: Int) -> Bool
  held = leader.members.select(->(member) { member.name == s.cluster.names[i] })
  held.all?(->(member) { not Invariants.lost?(s.cluster.history, i, member) })
end

# A member that is still to be made a voter, and that can be.
def joining?(s: Sim, leader: Core.Node) -> Bool
  present(s, leader).any?(
    ->(i) {
      leader.members.any?(
        ->(member) { member.name == s.cluster.names[i] and member.membership == Types.Membership.Promotable },
      )
    },
  )
end

def caught_up?(s: Sim, leader: Core.Node, i: Int) -> Bool
  node = s.cluster.nodes[i]
  (
    Log.last_index(node.log) == Log.last_index(leader.log) and
    Invariants.same_entries(node.log, leader.log, Log.last_index(leader.log)) and
    node.commit_index == Log.last_index(leader.log) and
    s.cluster.history.applied[i].size == node.commit_index
  )
end

def show_act(act: Act) -> String
  case act
    Act.Propose(which) -> "Sim.Act.Propose(#{which})"
    Act.Read(which) -> "Sim.Act.Read(#{which})"
    Act.Call(which, kind) -> "Sim.Act.Call(#{which}, #{kind})"
    Act.Crash(node, ticks) -> "Sim.Act.Crash(#{node}, #{ticks})"
    Act.CrashLeader(which, ticks) -> "Sim.Act.CrashLeader(#{which}, #{ticks})"
    Act.Cut(mask, ticks) -> "Sim.Act.Cut(#{mask}, #{ticks})"
    Act.Isolate(which, ticks) -> "Sim.Act.Isolate(#{which}, #{ticks})"
    Act.Mute(from, to, ticks) -> "Sim.Act.Mute(#{from}, #{to}, #{ticks})"
    Act.Deafen(which, ticks) -> "Sim.Act.Deafen(#{which}, #{ticks})"
    Act.Change(which) -> "Sim.Act.Change(#{which})"
    Act.Gone(which) -> "Sim.Act.Gone(#{which})"
    Act.Wipe(which, ticks) -> "Sim.Act.Wipe(#{which}, #{ticks})"
  end
end

def schedule(s: Sim, at: Int, event: Event) -> Sim = s.with(queue: s.queue.put(at, s.queue.get(at, []).push(event)))

# The events of a time without the first.
def after_first(queue: Map[Int, List[Event]], at: Int) -> Map[Int, List[Event]]
  rest = queue[at].drop(1)
  if rest.empty?
    queue.delete(at)
  else
    queue.put(at, rest)
  end
end

def next_event(s: Sim) -> Optional[Int] = s.queue.keys.min

def due(node: Core.Node) -> Int
  case node.role
    Core.Role.Leader -> node.heartbeat_at
    _ -> node.deadline
  end
end

# The node that is due first among those that run, not before now.
def next_wake(s: Sim) -> Optional[Wake]
  best: Optional[Wake] = none
  for i in 0...s.cluster.nodes.size
    at = max(due(s.cluster.nodes[i]), s.clock)
    if s.up[i] and (best.none? or at < best.unwrap!.at)
      best = some(Wake(at: at, node: i))
    end
  end

  best
end

def max(a: Int, b: Int) -> Int
  if a > b
    a
  else
    b
  end
end

# An error says when it happened.
def watched(before: Sim, stepped: Result[Sim]) -> Result[Sim]
  if stepped.ok?
    stepped
  else
    error("at tick #{before.clock}: #{stepped.message}")
  end
end

# The node is told the time before anything else. A node that is not due only moves its clock, as a tick that changes
# nothing would.
def synced(s: Sim, i: Int) -> Sim
  node = s.cluster.nodes[i]
  if node.now < s.clock
    s.with(cluster: s.cluster.with(nodes: s.cluster.nodes.set(i, node.with(now: s.clock))))
  else
    s
  end
end

def ticking(s: Sim, i: Int) -> Result[Sim]
  moved = try Cluster.drive(s.cluster, i, Core.Input.Tick(s.clock))
  ok(after(s, i, moved))
end

def fire(s: Sim, event: Event) -> Result[Sim]
  case event
    Event.Arrive(flight) -> arrive(s, flight)
    Event.Write(i, incarnation) -> write(s, i, incarnation)
    Event.Revive(i, incarnation) -> revive_after_crash(s, i, incarnation)
    Event.Heal(cut) -> ok(heal(s, cut))
    Event.Do(what) -> act(s, what)
    Event.Calm -> calm(s)
  end
end

# What the cluster did: the messages that it sent are launched, and each write that it has to do gets a time.
def after(s: Sim, i: Int, moved: Cluster.Cluster) -> Sim
  waiting = moved.enqueued[i] - s.cluster.enqueued[i]
  current = s.with(cluster: moved.with(wire: []))
  if moved.nodes[i].term != s.cluster.nodes[i].term
    current = current.with(since: s.since.set(i, s.clock))
  end

  for flight in moved.wire
    current = launch(current, flight)
  end

  for _ in 0...max(waiting, 0)
    current = later(current, Event.Write(i, current.crashes[i]), rates_now(current).disk)
  end

  current
end

def rates_now(s: Sim) -> Rates
  if s.calm
    Rates(drop: 0, duplicate: 0, jitter: 0, disk: 0)
  else
    s.rates
  end
end

# A forwarded call is never repeated: the leader keeps no id of the calls it took, so a command that came twice
# would be
# done twice. A transport that repeats messages (memnet and net do not) would need the leader to answer a call once.
def forward?(message: Rpc.Message) -> Bool
  case message
    Rpc.Message.Forward(_) -> true
    Rpc.Message.Request(_) -> false
    Rpc.Message.Voted(_) -> false
    Rpc.Message.Append(_) -> false
    Rpc.Message.Appended(_) -> false
    Rpc.Message.Install(_) -> false
    Rpc.Message.Installed(_) -> false
    Rpc.Message.Forwarded(_) -> false
  end
end

# The message is lost, or arrives once or twice, each time after its own delay. A fault that is off draws nothing.
def launch(s: Sim, flight: Cluster.Flight) -> Sim
  rates = rates_now(s)
  lost = chance(s, rates.drop)
  return lost.sim if lost.value

  repeated = chance(lost.sim, rates.duplicate)
  current = later(repeated.sim, Event.Arrive(flight), rates.jitter)
  if repeated.value and not forward?(flight.message)
    current = later(current, Event.Arrive(flight), rates.jitter)
  end

  current
end

# Whether an event of `percent` in a hundred happens.
def chance(s: Sim, percent: Int) -> Chance
  if percent == 0
    Chance(sim: s, value: false)
  else
    draw = Rng.between(s.rng, 1, 100)
    Chance(sim: s.with(rng: draw.state), value: draw.value <= percent)
  end
end

# The event comes 1 to 1 + `spread` ticks from now.
def later(s: Sim, event: Event, spread: Int) -> Sim
  if spread == 0
    schedule(s, s.clock + 1, event)
  else
    delay = Rng.between(s.rng, 0, spread)
    schedule(s.with(rng: delay.state), s.clock + 1 + delay.value, event)
  end
end

def lost?(s: Sim, from: Int, to: Int) -> Bool = not s.blocked.empty? and s.blocked[from][to]

def arrive(s: Sim, flight: Cluster.Flight) -> Result[Sim]
  if s.up[flight.to] and not lost?(s, flight.from, flight.to)
    synced_to = synced(s, flight.to)
    ok(after(synced_to, flight.to, try Cluster.hear(synced_to.cluster, flight.to, flight.from, flight.message)))
  else
    ok(s)
  end
end

def write(s: Sim, i: Int, incarnation: Int) -> Result[Sim]
  if not s.up[i] or s.crashes[i] != incarnation or s.cluster.writes[i].empty?
    ok(s)
  else
    synced_to = synced(s, i)
    ok(after(synced_to, i, try Cluster.flush(synced_to.cluster, i)))
  end
end

def propose(s: Sim, which: Int) -> Result[Sim]
  target = target_of(s, which)
  return ok(s) if not s.up[target]

  synced_to = synced(s, target)
  command = Cluster.command(synced_to.cluster.proposals)
  counted = synced_to.cluster.with(proposals: synced_to.cluster.proposals + 1)
  ok(after(synced_to, target, try Cluster.drive(counted, target, Core.Input.Propose(command))))
end

def readers(s: Sim, which: Int) -> List[Int]
  if leaders(s).empty?
    [which % s.cluster.names.size]
  else
    leaders(s)
  end
end

# Every node that leads is asked, so that a leader that does not know it was deposed is asked as well, or the node of
# that number when none leads.
def read(s: Sim, which: Int) -> Result[Sim]
  current = s
  targets = readers(s, which)

  for target in targets
    if current.up[target]
      synced_to = synced(current, target)
      counted = synced_to.cluster.with(reads: synced_to.cluster.reads + 1)
      current = after(synced_to, target, try Cluster.drive(counted, target, Core.Input.Read(synced_to.cluster.reads)))
    end
  end

  ok(current)
end

# A client asks a node that runs, which may follow another, for a command or a read. It tries again later while the
# node has no leader to lead or to forward to, as many times as its patience says.
def call(s: Sim, which: Int, kind: Int) -> Result[Sim]
  target = which % s.cluster.names.size
  return ok(s) if not s.up[target]

  patience = (kind / 2) % 8
  return ok(schedule(s, s.clock + 6, Event.Do(Act.Call(which, kind - 2)))) if patience > 0 and not served?(s, target)

  synced_to = synced(s, target)
  edit = edit_of(s, which, kind)
  ok(after(synced_to, target, try Cluster.call(synced_to.cluster, target, kind % 2 == 1 and edit.none?, edit)))
end

# A call of the bits `kind / 16 % 4 == 3` is an edit of the members: by the parity of `kind`, to add the node that the
# numbers name with the uid of its data, or to remove it.
def edit_of(s: Sim, which: Int, kind: Int) -> Optional[Types.Edit]
  if (kind / 16) % 4 != 3
    none
  else
    at = (which + kind / 64) % s.cluster.names.size
    if kind % 2 == 1
      some(Types.Edit.Add(s.cluster.names[at], Cluster.uid(s.cluster, at)))
    else
      some(Types.Edit.Remove(s.cluster.names[at]))
    end
  end
end

# The node leads, or follows a leader that it can hand a call to.
def served?(s: Sim, i: Int) -> Bool
  node = s.cluster.nodes[i]
  node.role == Core.Role.Leader or Core.forward_to(node).some?
end

# The leader, or the node of that number when none leads, is asked to add or to remove a node.
def change(s: Sim, which: Int) -> Result[Sim]
  target = target_of(s, which)
  return ok(s) if not s.up[target]

  synced_to = synced(s, target)
  node = synced_to.cluster.nodes[target]
  at = which % s.cluster.names.size
  members = if_member(node.members, s.cluster.names[at], Log.last_index(node.log) + 1, Cluster.uid(s.cluster, at))
  # A node that is gone is not added, and a group that the change leaves with no majority that is alive is not made.
  return ok(s) if s.gone[at] and members.size > node.members.size
  return ok(s) if not majority_left?(s, members, "")
  # A program that supports less than the version of the group cannot apply its entries: it must not be added. The core
  # learns the version of a new member from its first reply, so a member that checks it is for the catch-up of P3.2.
  if members.size > node.members.size and s.cluster.versions[at] < Versions.logged(node.log, node.snapshot)
    return ok(s)
  end

  ok(after(synced_to, target, try Cluster.drive(synced_to.cluster, target, Core.Input.Change(members))))
end

# The member of that name removed from the members when it is one, else added as one that is to catch up to `target`,
# with the uid of its data.
def if_member(members: List[Types.Member], name: String, target: Int, uid: String) -> List[Types.Member]
  if Types.names(members).include?(name)
    members.select(->(other) { other.name != name })
  else
    added = Types.Member(name: name, membership: Types.Membership.Promotable, target: some(target), uid: uid)
    members.push(added)
  end
end

# More than half of the voters of `members` are not gone for good, nor the node `except`.
def majority_left?(s: Sim, members: List[Types.Member], except: String) -> Bool
  voters = members.select(&Types.voter?)
  voters.select(->(member) { member.name != except and not gone_named?(s, member.name) }).size * 2 > voters.size
end

def gone_named?(s: Sim, name: String) -> Bool
  at = s.cluster.names.index(name).unwrap!
  s.gone[at] or s.wiped[at]
end

# The node goes down for good when no group that the run may go back to needs it: not as a member that catches up, with
# a majority of the voters of the members of every node left (a change that is not committed may be held by one node
# only) and of the committed voters.
def gone(s: Sim, i: Int) -> Result[Sim]
  history = s.cluster.history
  committed = Invariants.members_after(history.committed, history.committed.size, Cluster.initial_names(s.cluster))
  lists = s.cluster.nodes.map(->(node) { node.members }).select(->(members) { not members.empty? })
  if s.gone[i] or not lists.all?(->(members) { spared?(s, committed, members, i) })
    ok(s)
  else
    down = crash(s, i, 0).with(gone: s.gone.set(i, true))
    # Its callers are not told anything more: they get what a node that ends gives them.
    ok(down.with(cluster: try Cluster.retire(down.cluster, i)))
  end
end

def spared?(s: Sim, old: List[Types.Member], current: List[Types.Member], i: Int) -> Bool
  name = s.cluster.names[i]
  catching = (old + current).any?(->(m) { m.name == name and m.membership == Types.Membership.Promotable })
  not catching and kept?(s, old, current, name)
end

def kept?(s: Sim, old: List[Types.Member], current: List[Types.Member], name: String) -> Bool
  majority_left?(s, current, name) and majority_left?(s, old, name)
end

# The node goes down and comes back wiped when the rules that a wipe leaves hold (`Act.Wipe`): what the committed
# entries need of its disk is held by the others, and a majority of the voters of every list is left without it.
def wipe(s: Sim, i: Int, ticks: Int) -> Sim
  if wipeable?(s, i)
    crash(s, i, ticks).with(wiping: s.wiping.set(i, true), wiped: s.wiped.set(i, true))
  else
    s
  end
end

def wipeable?(s: Sim, i: Int) -> Bool
  return false if not s.up[i] or s.gone[i]

  history = s.cluster.history
  committed = Invariants.members_after(history.committed, history.committed.size, Cluster.initial_names(s.cluster))
  return false if i < s.cluster.initial and Types.names(committed).include?(s.cluster.names[i])

  lists = s.cluster.nodes.map(->(node) { node.members }).select(->(members) { not members.empty? })
  emptied = s.cluster.saved.set(i, Cluster.fresh())
  name = s.cluster.names[i]
  (
    Invariants.durable(history.with(lost: List.repeat([], s.cluster.names.size)), emptied).ok? and
    lists.all?(->(members) { kept?(s, as_voter(committed, name), as_voter(members, name), name) })
  )
end

# A member that is catching up counts as a voter: its old data may get it made one, and the group cannot count it then.
def as_voter(members: List[Types.Member], name: String) -> List[Types.Member]
  members.map(->(member) { voter_if(member, name) })
end

def voter_if(member: Types.Member, name: String) -> Types.Member
  if member.name == name
    member.with(membership: Types.Membership.Voter)
  else
    member
  end
end

# A command goes to the leader that the number picks, or to the node of that number when no node leads.
def target_of(s: Sim, which: Int) -> Int
  running = leaders(s)
  if running.empty?
    which % s.cluster.names.size
  else
    running[which % running.size]
  end
end

# A node that crashes loses the writes that its disk had not finished, and is told nothing until it comes back.
def crash(s: Sim, i: Int, ticks: Int) -> Sim
  if s.up[i]
    down = s.with(
      up: s.up.set(i, false),
      crashes: s.crashes.set(i, s.crashes[i] + 1),
      cluster: s.cluster.with(writes: s.cluster.writes.set(i, [])),
    )

    schedule(down, s.clock + ticks + 1, Event.Revive(i, down.crashes[i]))
  else
    s
  end
end

def crash_leader(s: Sim, which: Int, ticks: Int) -> Sim
  running = leaders(s)
  if running.empty?
    s
  else
    crash(s, running[which % running.size], ticks)
  end
end

# A node comes back at the time that its crash set, unless it has come back and crashed again since.
def revive_after_crash(s: Sim, i: Int, incarnation: Int) -> Result[Sim]
  if s.crashes[i] == incarnation
    revive(s, i)
  else
    ok(s)
  end
end

def revive(s: Sim, i: Int) -> Result[Sim]
  if s.up[i] or s.gone[i]
    ok(s)
  else
    waking = s.cluster.with(nodes: s.cluster.nodes.set(i, s.cluster.nodes[i].with(now: s.clock)))
    history = s.cluster.history
    removed = Invariants.removal(Types.voters(history.initial), history.committed, s.cluster.names[i])
    if s.wiping[i]
      back = try Cluster.wipe(waking, i)
      ok(s.with(up: s.up.set(i, true), forgot: s.forgot.set(i, true), wiping: s.wiping.set(i, false), cluster: back))
    else
      ok(
        s.with(
          up: s.up.set(i, true),
          forgot: s.forgot.set(i, removed.some? or (s.wiped[i] and lost_in_committed?(s, i))),
          cluster: try Cluster.restart(waking, i),
        ),
      )
    end
  end
end

def bit?(mask: Int, k: Int) -> Bool = mask.shift_right(k).bit_and(1) == 1

# Messages from `a` to `b` are lost where `lost` says so, until the cut heals: nothing is cut when it says never.
def block(s: Sim, lost: Fn[Int, Int, Bool], ticks: Int) -> Sim
  size = s.cluster.names.size
  blocked = (0...size).map(->(a) { (0...size).map(->(b) { a != b and lost.call(a, b) }) })
  if blocked.any?(->(row) { row.any?(->(on) { on }) })
    schedule(s.with(blocked: blocked, cuts: s.cuts + 1), s.clock + ticks + 1, Event.Heal(s.cuts + 1))
  else
    s
  end
end

def cut(s: Sim, mask: Int, ticks: Int) -> Sim = block(s, ->(a, b) { bit?(mask, a) != bit?(mask, b) }, ticks)

def mute(s: Sim, from: Int, to: Int, ticks: Int) -> Sim = block(s, ->(a, b) { bit?(from, a) and bit?(to, b) }, ticks)

def isolate(s: Sim, which: Int, ticks: Int) -> Sim
  running = leaders(s)
  if running.empty?
    s
  else
    cut(s, 1.shift_left(running[which % running.size]), ticks)
  end
end

def deafen(s: Sim, which: Int, ticks: Int) -> Sim
  running = leaders(s)
  if running.empty?
    s
  else
    leader = running[which % running.size]
    block(s, ->(_, b) { b == leader }, ticks)
  end
end

# The end of a cut, unless a later cut has taken its place.
def heal(s: Sim, cut: Int) -> Sim
  if cut == s.cuts
    s.with(blocked: [])
  else
    s
  end
end

# The faults stop: the network is whole and fair, and the nodes that were down come back.
def calm(s: Sim) -> Result[Sim]
  current = s.with(calm: true, blocked: [], since: List.repeat(s.clock, s.since.size))
  for i in 0...s.cluster.nodes.size
    current = try revive(current, i)
  end

  ok(current)
end

# The leader is given the fresh commands of the proof of recovery.
def fresh(s: Sim, count: Int) -> Result[Sim]
  current = s
  for _ in 0...count
    current = try propose(current, 0)
  end

  ok(current)
end
