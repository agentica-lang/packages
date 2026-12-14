## A group of members on one memory network with a manual clock, for the tests of the member: the state machine is a
## list of the numbers that it was given (so that a test sees what every member applied, and in what order), a
## command is a number in `Term`, and its reply is the sum so far.

import Log from "../src/core/log"
import Memnet from "../src/adapters/memnet"
import Memstore from "../src/adapters/memstore"
import Raft from "../src/raft"
import Rpc from "../src/core/rpc"
import Slow from "slow"

# What a command adds to the numbers under the rules of version 2 and later: a program that is upgraded changes what a
# command does.
UPGRADED = 1_000

## The members that run (by name), and the storage of each one, which outlives it. The disk of a member can be
## paused, to hold its writes until `flush`. Every message that a member sends is checked against its storage (see
## `audit`), and the breaks of the rules go to the count of `breaks`. `faults` holds what a test did to the network:
## a member that is muted (what it sends is lost), one that is deaf (what is sent to it is lost), one whose address
## is kept when it stops, and the count of starts that moves the seed.
struct Group
  name: String
  seed: Optional[Int]
  pending: Int
  every: Int
  faults: ATS[String, Int]
  net: Memnet.Net
  names: List[String]
  stores: Map[String, Memstore.Store]
  slow: Map[String, Slow.Slow]
  versions: Map[String, Int]
  breaks: ATS[String, Int]
  clock: Raft.Manual
  members: Map[String, Raft.Ref[List[Int]]]
end

struct Add
  number: Int
end

struct Total
  sum: Int
end

# The snapshot of the state.
struct Numbers
  items: List[Int]
end

def machine(version: Int = 0) -> Raft.Machine[List[Int]]
  Raft.Machine(
    init: -> { [] },
    apply: ->(state: List[Int], command: Bytes, at: Int) { applied(state, command, at) },
    snapshot: ->(state: List[Int], _version: Int) { Term.encode(Numbers(items: state)).unwrap! },
    restore: &restore_numbers,
    version: version,
  )
end

## A machine whose state is a number, for the tests that care about the member and not the state: `apply` is theirs.
def numbered(apply: Fn[Int, Bytes, Raft.Applied[Int]]) -> Raft.Machine[Int]
  Raft.Machine(
    init: -> { 0 },
    apply: ->(state: Int, command: Bytes, _version: Int) { apply.call(state, command) },
    snapshot: ->(state: Int, _version: Int) { Term.encode(Total(sum: state)).unwrap! },
    restore: &restore_total,
    version: 0,
  )
end

def restore_numbers(bytes: Bytes, _version: Int) -> Result[List[Int]]
  held = try Term.decode(bytes, Numbers)
  ok(held.items)
end

def restore_total(bytes: Bytes, _version: Int) -> Result[Int]
  held = try Term.decode(bytes, Total)
  ok(held.sum)
end

def applied(state: List[Int], command: Bytes, version: Int) -> Raft.Applied[List[Int]]
  number = Term.decode(command, Add).unwrap_or(Add(number: 0)).number
  next = state.push(number + bonus(version))
  Raft.Applied(state: next, reply: Term.encode(Total(sum: next.sum)).unwrap!)
end

def bonus(version: Int) -> Int
  if version >= 2
    UPGRADED
  else
    0
  end
end

def command(number: Int) -> Bytes = Term.encode(Add(number: number)).unwrap!

def sum_of(reply: Bytes) -> Int = Term.decode(reply, Total).unwrap!.sum

## A group of `size` members (n0, n1, ...), all running, that does not have a leader yet.
def start(
  size: Int,
  max_bytes: Int = Memnet.FRAME_BYTES,
  group_name: String = "raft",
  seed: Optional[Int] = none,
  pending: Int = 1_024,
  every: Int = 4_096,
  version: Int = 0,
) -> Result[Group]
  names = (0...size).map(->(i) { "n#{i}" })
  stores: Map[String, Memstore.Store] = {}
  disks: Map[String, Slow.Slow] = {}
  for name in names
    stores = stores.put(name, Memstore.new())
    disks = disks.put(name, Slow.new(stores[name]))
  end

  empty: Map[String, Raft.Ref[List[Int]]] = {}
  group = Group(
    name: group_name,
    seed: seed,
    pending: pending,
    every: every,
    faults: ATS.new(),
    net: Memnet.new(max_bytes),
    names: names,
    stores: stores,
    slow: disks,
    versions: names.reduce({}, ->(held, name) { held.put(name, version) }),
    breaks: ATS.new(),
    clock: Raft.manual(),
    members: empty,
  )

  for name in names
    group = try boot(group, name)
  end

  ok(group)
end

## The same group in a new program: new members on the storage that the old ones had, none of them running.
def start_over(group: Group) -> Result[Group]
  fresh = group.with(net: Memnet.new(), clock: Raft.manual(), members: {})
  for name in group.names
    fresh = try boot(fresh, name)
  end

  ok(fresh)
end

## Starts the member `name`, for the first time or after `kill`, on the storage that it had.
def boot(group: Group, name: String) -> Result[Group]
  boots = group.faults.add("boots", 1)
  seed = case group.seed
    some(first) -> some(first + boots)
    none -> none
  end

  member = try Raft.start(
    Raft.Config(
      members: group.names,
      group: group.name,
      seed: seed,
      max_pending: group.pending,
      snapshot_every: group.every,
    ),
    machine(group.versions[name]),
    audited(group, name),
    storage_of(group, name),
    group.clock.ticks,
  )

  ok(group.with(members: group.members.put(name, member)))
end

## The member `name` stops and starts again on its storage, on a program that supports `version`.
def restart(group: Group, name: String, version: Int) -> Result[Group]
  stopped = try kill(group, name)
  boot(stopped.with(versions: stopped.versions.put(name, version)), name)
end

def storage_of(group: Group, name: String) -> Raft.Storage = Slow.storage(group.slow[name])

## The disk of `name` holds its writes from now on.
def pause(group: Group, name: String) -> Void
  Slow.pause(group.slow[name])
end

## The transport of `name`, which checks what the member sends against what its storage holds: a message that
## depends on a term or a vote goes after them (a request for votes, a vote that is granted, a reply to an append),
## and a reply that vouches for entries goes after the disk has them.
def audited(group: Group, name: String) -> Raft.Transport
  transport = Memnet.transport(group.net, name)
  transport.with(
    send: ->(to: String, bytes: Bytes) { sent(group, transport, name, to, bytes) },
    close: -> { closed(group, transport, name) },
  )
end

def sent(group: Group, transport: Raft.Transport, name: String, to: String, bytes: Bytes) -> Result[Void]
  audit(group, name, to, bytes)
  if group.faults.has_key?("mute:#{name}") or group.faults.has_key?("deaf:#{to}")
    ok()
  else
    transport.send.call(to, bytes)
  end
end

def closed(group: Group, transport: Raft.Transport, name: String) -> Void
  if not group.faults.has_key?("keep:#{name}")
    transport.close.call()
  end
end

## What `name` sends is lost from now on, or, with `deafen`, what is sent to it. `heal` ends both.
def mute(group: Group, name: String) -> Void
  group.faults.put("mute:#{name}", 1)
end

def deafen(group: Group, name: String) -> Void
  group.faults.put("deaf:#{name}", 1)
end

def heal(group: Group, name: String) -> Void
  group.faults.delete("mute:#{name}")
  group.faults.delete("deaf:#{name}")
end

## The address of `name` stays on the network when its member stops, as the address of a member that stopped while a
## message to it was on its way.
def keep_address(group: Group, name: String) -> Void
  group.faults.put("keep:#{name}", 1)
end

def audit(group: Group, name: String, to: String, bytes: Bytes) -> Void
  held = Memstore.saved(group.stores[name])
  case Rpc.decode(bytes).unwrap!.message
    Rpc.Message.Request(request) -> broke(group, request.term > held.term or held.voted_for != some(name))
    Rpc.Message.Voted(reply) -> broke(group, reply.term > held.term or (reply.granted and held.voted_for != some(to)))

    Rpc.Message.Appended(reply) ->
      broke(group, reply.term > held.term or (reply.success and reply.match_index > Log.last_index(held.log)))

    Rpc.Message.Install(install) ->
      broke(group, install.term > held.term or bytes.size > group.net.max_bytes)
      _ = group.faults.add("chunk:#{name}", 1)
      if install.offset > 0
        _ = group.faults.add("later_chunk:#{name}", 1)
      end

    Rpc.Message.Installed(reply) -> broke(group, reply.term > held.term)

    Rpc.Message.Append(append) ->
      broke(group, append.term > held.term)
      if append.round > 0
        _ = group.faults.add("round:#{name}", 1)
      end

    Rpc.Message.Forward(call) ->
      _ = group.faults.add("forward:#{name}", 1)
      group.faults.put("id:#{name}", call.id)
    Rpc.Message.Forwarded(reply) ->
      case reply.answer
        Rpc.Answer.Failed(kind) -> _ = group.faults.add("failed:#{name}:#{kind}", 1)
        _ -> nil
      end
  end
end

def broke(group: Group, broken: Bool) -> Void
  if broken
    _ = group.breaks.add("breaks", 1)
  end
end

## What a member has sent, by the key "WHAT:NAME": "forward" (a call handed to a leader), "round" (an AppendEntries
## of a round that confirms a read), "chunk" (a chunk of a snapshot) and "later_chunk" (one that is not the first), and
## "failed:NAME:KIND" (an answer to a forwarded call that failed).
def sent_count(group: Group, key: String) -> Int = group.faults.get(key).unwrap_or(0)

## Calls the member `name` until `want` messages of the kind `key` were sent (see `sent_count`): a call that another
## task gave is then on its way.
def wait_sent(group: Group, name: String, key: String, want: Int = 1) -> Result[Void]
  for _ in 1..20_000
    return ok() if sent_count(group, key) >= want

    try Raft.leader(group.members[name])
  end

  error("#{name} did not send #{want} of #{key}")
end

## The id of the last call that the member `name` forwarded.
def last_id(group: Group, name: String) -> Int = group.faults.get("id:#{name}").unwrap_or(0)

## A message from the member `from`, which need not run, to `to`, as if `from` sent it.
def inject(group: Group, from: String, to: String, message: Rpc.Message) -> Result[Void]
  bytes = try Rpc.encode(Rpc.Envelope(group: group.name, from: from, message: message))
  Memnet.transport(group.net, from).send.call(to, bytes)
end

## The rules that a member broke: messages sent before what they depend on was on its disk.
def breaks(group: Group) -> Int = group.breaks.get("breaks").unwrap_or(0)

def settle(group: Group) -> Result[Void] = group.clock.settle.call()

## Makes the writes that wait on the slow disks, and gives the ticks of none, until none waits.
def flush(group: Group) -> Result[Void]
  for _ in 1..20
    for name in group.slow.keys
      Slow.flush(group.slow[name])
    end

    try group.clock.settle.call()
    return ok() if group.slow.keys.all?(->(name) { Slow.held(group.slow[name]) == 0 })
  end

  error("the disks still hold writes")
end

def kill(group: Group, name: String) -> Result[Group]
  try Raft.stop(group.members[name])
  ok(group.with(members: group.members.delete(name)))
end

## Stops what runs, and fails if a member broke a rule on the way.
def finish(group: Group) -> Result[Void]
  for name in group.members.keys
    try Raft.stop(group.members[name])
  end

  Test.eq(breaks(group), 0)
end

def running(group: Group) -> List[String] = group.names.select(->(name) { group.members.has_key?(name) })

## The leader that every running member follows, once there is one.
def leader(group: Group) -> Result[Optional[String]]
  names = running(group)
  leaders: List[Optional[String]] = []
  for name in names
    leaders = leaders.push(try Raft.leader(group.members[name]))
  end

  first = leaders[0]
  if first.some? and group.members.has_key?(first.unwrap!) and leaders.all?(->(known) { known == first })
    ok(first)
  else
    ok(none)
  end
end

## Gives ticks until the running members have a leader, and gives its name.
def elect(group: Group, ticks: Int = 100) -> Result[String]
  for _ in 1..ticks
    case try leader(group)
      some(name) -> return ok(name)
      none -> nil
    end

    try group.clock.advance.call(1)
  end

  error("no leader after #{ticks} ticks")
end

## The leader that is not `old`, once every running member follows it.
def elect_other(group: Group, old: String, ticks: Int = 200) -> Result[String]
  for _ in 1..ticks
    case try leader(group)
      some(name) -> return ok(name) if name != old
      none -> nil
    end

    try group.clock.advance.call(1)
  end

  error("no leader but #{old} after #{ticks} ticks")
end

## Waits, by calling the member until the call that goes behind a message that is in flight, until the storage of
## `name` holds `size` entries: a command that another task gave is then in the log.
def wait_logged(group: Group, name: String, size: Int) -> Result[Void]
  for _ in 1..20_000
    return ok() if Log.last_index(Memstore.saved(group.stores[name]).log) >= size

    try Raft.leader(group.members[name])
  end

  error("#{name} did not log #{size} entries")
end

## The same for a disk that is paused: until it holds a write that it has not made.
def wait_held(group: Group, name: String) -> Result[Void]
  for _ in 1..20_000
    return ok() if Slow.held(group.slow[name]) > 0

    try Raft.leader(group.members[name])
  end

  error("the disk of #{name} holds no write")
end

## Gives `number` to the member and gives the sum that the group answers.
def add(group: Group, name: String, number: Int) -> Result[Int]
  ok(sum_of(try Raft.command(group.members[name], command(number))))
end

def numbers(group: Group, name: String) -> Result[List[Int]]
  Raft.local_query(group.members[name], ->(s: List[Int]) { s })
end

## The numbers of the state that a linearizable read of the member sees.
def read(group: Group, name: String, timeout_ms: Int = 5_000) -> Result[List[Int]]
  Raft.query(group.members[name], ->(s: List[Int]) { s }, timeout_ms)
end

## Gives heartbeats until every running member has applied the same numbers as the leader, which are `want` of them.
def converge(group: Group, want: Int) -> Result[Void]
  for _ in 1..50
    done = true
    for name in running(group)
      done = done and (try numbers(group, name)).size == want
    end

    return ok() if done

    try group.clock.advance.call(1)
  end

  error("the members did not apply #{want} commands")
end
