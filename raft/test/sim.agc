## The simulator: the nodes and the disks of `cluster.agc`, under a clock that moves by hand and a network that loses,
## repeats, delays and cuts, with nodes that crash and come back. Every random choice comes from one seed, so a run is
## replayed by its plan, and the rules of `invariants.agc` are checked after every step of every node.
##
## The clock counts the ticks of the core. It jumps to the next thing that happens: a message arriving, a disk finishing
## a write, a node coming back, an act of the script, or a node whose time is due (the election timeout of a follower or
## the heartbeat of a leader). A node is always told the time before anything else, so this is the same as a shell that
## ticks every node at every tick, with the ticks that change nothing left out.
##
## A restart keeps what the disk has, which is the terms and votes that `SaveVote` wrote and the entries that a flush
## finished (a write that has not finished is lost), and gives the node new entropy, as the contract of `recover` says.
##
## A plan has a time of faults, then the faults stop: the network is whole and fair, the nodes that were down come back,
## and `play` proves that the group recovers within a bounded time (see `ELECT_ROUNDS`).

import Cluster from "cluster"
import Core from "../src/core"
import Log from "../src/log"
import Rng from "../src/rng"

## The rounds of elections that the group is given after the faults stop, each as long as the longest election timeout.
## A round elects a leader unless two nodes time out within a round trip of each other, and a node that ran ahead in the
## term while it was cut off costs a round or two before a node with the log that wins can be elected. Over 1500 runs of
## heavy faults the wait was never above 8 rounds, and a round that fails is a draw of timeouts that is not likely to
## repeat, so 30 is a margin that a failure of `play` is not a matter of luck.
ELECT_ROUNDS = 30

## The fresh commands that the leader is given when the group is stable.
FRESH = 2

## The faults of the network and the disks, while they last. `drop` and `duplicate` are percentages of the messages. A
## message takes 1 to `1 + jitter` ticks, and a write 1 to `1 + disk`: a message sent later can arrive earlier, which is
## reordering.
struct Rates
  drop: Int
  duplicate: Int
  jitter: Int
  disk: Int
end

## What a plan does at a time: give a command to the leader (the one of the number modulo the leaders, or the node of
## that number when there is none), crash a node or the leader for some ticks, cut a set of nodes (the bits of a number)
## off from the rest for some ticks, or cut the leader alone.
enum Act
  Propose(Int)
  Crash(Int, Int)
  CrashLeader(Int, Int)
  Cut(Int, Int)
  Isolate(Int, Int)
end

## An act, `gap` ticks after the one before it (and one more).
struct Move
  gap: Int
  act: Act
end

## A run: `size` nodes that send at most `batch` entries in a message, the faults, the script, and `tail` ticks of faults
## after the last act. Its `seed` makes every random choice.
struct Plan
  size: Int
  seed: Int
  batch: Int
  rates: Rates
  moves: List[Move]
  tail: Int
end

## Something that happens at a time. `Write` is a disk that finishes its first write, `Heal` the end of the cut that has
## the number, `Calm` the end of the faults.
enum Event
  Arrive(Cluster.Flight)
  Write(Int)
  Revive(Int)
  Heal(Int)
  Do(Act)
  Calm
end

## `up` says which nodes run, and `side` which of them are on the cut-off side of the network (empty: no cut). `cuts`
## counts the cuts, `queue` has the events of each time in the order they were made, and `events` counts what happened.
## `calm` is true when the faults have stopped, and `since` is the clock of the last time that a term changed or that the
## faults stopped.
struct Sim
  cluster: Cluster.Cluster
  clock: Int
  rng: Int
  rates: Rates
  calm: Bool
  up: List[Bool]
  side: List[Bool]
  cuts: Int
  since: Int
  queue: Map[Int, List[Event]]
  events: Int
end

## How the run went after the faults stopped, in ticks: until a leader had every node in its term, and until the
## commands that it was then given were on every node.
struct Outcome
  sim: Sim
  elected: Int
  settled: Int
end

def start(plan: Plan) -> Sim
  cluster = Cluster.batched(plan.size, plan.seed, List.repeat([], plan.size), plan.batch)
  base = Sim(
    cluster: cluster,
    clock: 0,
    rng: Rng.seed(plan.seed, "sim"),
    rates: plan.rates,
    calm: false,
    up: List.repeat(true, plan.size),
    side: [],
    cuts: 0,
    since: 0,
    queue: {},
    events: 0,
  )

  at = 0
  scripted = base
  for move in plan.moves
    at = at + move.gap + 1
    scripted = schedule(scripted, at, Event.Do(move.act))
  end

  schedule(scripted, at + plan.tail + 1, Event.Calm)
end

## The plan, in words, for the message of a failed property.
def show(plan: Plan) -> String
  rates = plan.rates
  moves = plan.moves.map(->(m) { show_move(m) }).join(" ")
  faults = "drop #{rates.drop}%, duplicate #{rates.duplicate}%, jitter #{rates.jitter}, disk #{rates.disk}"
  "#{plan.size} nodes, batch #{plan.batch}, seed #{plan.seed}, #{faults}, tail #{plan.tail}: #{moves}"
end

## The whole run: the faults, then the proof of recovery. An error is a rule that broke, or a group that did not
## recover in time.
def play(plan: Plan) -> Result[Outcome]
  faulty = try until(start(plan), 1_000_000, ->(s) { s.calm }, "the faults never stopped")
  calm_at = faulty.clock
  elected = try until(
    faulty,
    calm_at + election_bound(faulty),
    ->(s) { stable?(s) },
    "no leader that all the nodes follow, #{election_bound(faulty)} ticks after the faults stopped",
  )

  term = leader_of(elected).unwrap!.term
  given = try fresh(elected, FRESH)
  settled = try until(
    given,
    given.clock + settle_bound(given),
    ->(s) { converged?(s, term) },
    "the nodes did not all commit the same log, #{settle_bound(given)} ticks after the leader got #{FRESH} commands",
  )

  ok(Outcome(sim: settled, elected: elected.clock - calm_at, settled: settled.clock - elected.clock))
end

## Moves the clock to the next thing that happens and does it. An error is a rule that it broke.
def advance(s: Sim) -> Result[Sim]
  wake = next_wake(s)
  at = next_event(s)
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
    Act.Crash(node, ticks) -> ok(crash(s, node % s.cluster.names.size, ticks))
    Act.CrashLeader(which, ticks) -> ok(crash_leader(s, which, ticks))
    Act.Cut(mask, ticks) -> ok(cut(s, side_of(mask, s.cluster.names.size), ticks))
    Act.Isolate(which, ticks) -> ok(isolate(s, which, ticks))
  end
end

## The nodes that run and think that they lead.
def leaders(s: Sim) -> List[Int]
  (0...s.cluster.nodes.size).select(->(i) { s.up[i] and s.cluster.nodes[i].role == Core.Role.Leader })
end

## A leader that every node follows and that nothing can take the term from: all the nodes run and are in its term, and
## no term has changed for as long as the longest election timeout and a heartbeat with its delivery (which is 3 ticks,
## under the shortest timeout). Every follower is then known to have heard the leader inside that time, or its timer
## would have run out and changed a term, and the heartbeats that follow come before the timer can run out again.
def stable?(s: Sim) -> Bool
  case leader_of(s)
    none -> false
    some(leader) ->
      (
        s.clock - s.since >= quiet_time(s) and
        s.up.all?(->(up) { up }) and
        s.cluster.nodes.all?(->(node) { node.term == leader.term })
      )
  end
end

## The log of every node is the leader's of that term, all of it committed and handed to the state machine.
def converged?(s: Sim, term: Int) -> Bool
  case leader_of(s)
    none -> false
    some(leader) -> leader.term == term and (0...s.cluster.nodes.size).all?(->(i) { caught_up?(s, leader, i) })
  end
end

## The longest that a group needs to be stable after the faults stop: whole rounds of timeouts, the last messages and
## writes of the time of faults, which are still on their way, and the quiet time.
def election_bound(s: Sim) -> Int
  ELECT_ROUNDS * s.cluster.nodes[0].config.election_max + 2 + s.rates.jitter + s.rates.disk + quiet_time(s)
end

## The longest to bring every node to the log of the leader. A node that is behind has its next index moved back by one
## entry for each reply, and then gets the entries in batches of at least one, which take a round trip of 2 ticks and a
## write of 1 to confirm: an entry costs at most that and a heartbeat, which repeats a message that is lost, and the 30
## is for the timer of a node that was behind.
def settle_bound(s: Sim) -> Int
  leader = leader_of(s).unwrap!
  (Log.last_index(leader.log) + 2) * (leader.config.heartbeat + 3) + 30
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

def caught_up?(s: Sim, leader: Core.Node, i: Int) -> Bool
  node = s.cluster.nodes[i]
  (
    node.log == leader.log and
    node.commit_index == Log.last_index(leader.log) and
    s.cluster.history.applied[i].size == node.commit_index
  )
end

def show_move(m: Move) -> String = "+#{m.gap + 1} #{m.act}"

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
    Event.Write(i) -> write(s, i)
    Event.Revive(i) -> revive(s, i)
    Event.Heal(cut) -> ok(heal(s, cut))
    Event.Do(what) -> act(s, what)
    Event.Calm -> calm(s)
  end
end

# What the cluster did: the messages that it sent are launched, and each write that it has to do gets a time.
def after(s: Sim, i: Int, moved: Cluster.Cluster) -> Sim
  waiting = moved.writes[i].size - s.cluster.writes[i].size
  current = s.with(cluster: moved.with(wire: []))
  if moved.nodes[i].term != s.cluster.nodes[i].term
    current = current.with(since: s.clock)
  end

  for flight in moved.wire
    current = launch(current, flight)
  end

  for _ in 0...max(waiting, 0)
    current = later(current, Event.Write(i), rates_now(current).disk)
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

# The message is lost, or arrives once or twice, each time after its own delay. A fault that is off draws nothing.
def launch(s: Sim, flight: Cluster.Flight) -> Sim
  rates = rates_now(s)
  lost = chance(s, rates.drop)
  return lost.sim if lost.value

  repeated = chance(lost.sim, rates.duplicate)
  current = later(repeated.sim, Event.Arrive(flight), rates.jitter)
  if repeated.value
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

def apart?(s: Sim, a: Int, b: Int) -> Bool = not s.side.empty? and s.side[a] != s.side[b]

def arrive(s: Sim, flight: Cluster.Flight) -> Result[Sim]
  if s.up[flight.to] and not apart?(s, flight.from, flight.to)
    synced_to = synced(s, flight.to)
    input = Core.Input.Received(s.cluster.names[flight.from], flight.message)
    ok(after(synced_to, flight.to, try Cluster.drive(synced_to.cluster, flight.to, input)))
  else
    ok(s)
  end
end

def write(s: Sim, i: Int) -> Result[Sim]
  if not s.up[i] or s.cluster.writes[i].empty?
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
    down = s.with(up: s.up.set(i, false), cluster: s.cluster.with(writes: s.cluster.writes.set(i, [])))
    schedule(down, s.clock + ticks + 1, Event.Revive(i))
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

def revive(s: Sim, i: Int) -> Result[Sim]
  if s.up[i]
    ok(s)
  else
    waking = s.cluster.with(nodes: s.cluster.nodes.set(i, s.cluster.nodes[i].with(now: s.clock)))
    ok(s.with(up: s.up.set(i, true), cluster: try Cluster.restart(waking, i)))
  end
end

def side_of(mask: Int, size: Int) -> List[Bool] = (0...size).map(->(k) { mask.shift_right(k).bit_and(1) == 1 })

# A cut that leaves all the nodes on one side cuts nothing.
def cut(s: Sim, side: List[Bool], ticks: Int) -> Sim
  if side.all?(->(on) { on }) or not side.any?(->(on) { on })
    s
  else
    schedule(s.with(side: side, cuts: s.cuts + 1), s.clock + ticks + 1, Event.Heal(s.cuts + 1))
  end
end

def isolate(s: Sim, which: Int, ticks: Int) -> Sim
  running = leaders(s)
  if running.empty?
    s
  else
    leader = running[which % running.size]
    cut(s, (0...s.cluster.names.size).map(->(k) { k == leader }), ticks)
  end
end

# The end of a cut, unless a later cut has taken its place.
def heal(s: Sim, cut: Int) -> Sim
  if cut == s.cuts
    s.with(side: [])
  else
    s
  end
end

# The faults stop: the network is whole and fair, and the nodes that were down come back.
def calm(s: Sim) -> Result[Sim]
  current = s.with(calm: true, side: [], since: s.clock)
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
