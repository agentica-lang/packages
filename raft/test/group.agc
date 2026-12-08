## A group of members on one memory network with a manual clock, for the tests of the member: the state machine is a
## list of the numbers that it was given (so that a test sees what every member applied, and in what order), a command
## is a number in `Term`, and its reply is the sum so far.

import Memnet from "../src/memnet"
import Memstore from "../src/memstore"
import Raft from "../src/raft"
import Rpc from "../src/rpc"
import Slow from "slow"

## The members that run (by name), and the storage of each one, which outlives it. The disk of a member can be paused, to
## hold its writes until `flush`. Every message that a member sends is checked against its storage (see `audit`), and the
## breaks of the rules go to the count of `breaks`.
struct Group
  net: Memnet.Net
  names: List[String]
  stores: Map[String, Memstore.Store]
  slow: Map[String, Slow.Slow]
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

# A state as a snapshot holds it.
struct Seen
  numbers: List[Int]
end

def seen(bytes: Bytes) -> Result[List[Int]] = ok((try Term.decode(bytes, Seen)).numbers)

def machine() -> Raft.Machine[List[Int]]
  Raft.Machine(
    init: -> { [] },
    apply: ->(state: List[Int], command: Bytes) { applied(state, command) },
    encode: ->(state: List[Int]) { Term.encode(Seen(numbers: state)) },
    decode: ->(bytes: Bytes) { seen(bytes) },
  )
end

def applied(state: List[Int], command: Bytes) -> Raft.Applied[List[Int]]
  next = state.push(Term.decode(command, Add).unwrap_or(Add(number: 0)).number)
  Raft.Applied(state: next, reply: Term.encode(Total(sum: next.sum)).unwrap!)
end

def command(number: Int) -> Bytes = Term.encode(Add(number: number)).unwrap!

def sum_of(reply: Bytes) -> Int = Term.decode(reply, Total).unwrap!.sum

## A group of `size` members (n0, n1, ...), all running, that does not have a leader yet.
def start(size: Int, max_bytes: Int = Memnet.FRAME_BYTES) -> Result[Group]
  names = (0...size).map(->(i) { "n#{i}" })
  stores: Map[String, Memstore.Store] = {}
  disks: Map[String, Slow.Slow] = {}
  for name in names
    stores = stores.put(name, Memstore.new())
    disks = disks.put(name, Slow.new(stores[name]))
  end

  empty: Map[String, Raft.Ref[List[Int]]] = {}
  group = Group(
    net: Memnet.new(max_bytes),
    names: names,
    stores: stores,
    slow: disks,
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
  member = try Raft.start(
    Raft.Config(members: group.names),
    machine(),
    audited(group, name),
    storage_of(group, name),
    group.clock.ticks,
  )

  ok(group.with(members: group.members.put(name, member)))
end

def storage_of(group: Group, name: String) -> Raft.Storage = Slow.storage(group.slow[name])

## The disk of `name` holds its writes from now on.
def pause(group: Group, name: String) -> Void
  Slow.pause(group.slow[name])
end

## The transport of `name`, which checks what the member sends against what its storage holds: a message that depends on
## a term or a vote goes after them (a request for votes, a vote that is granted, a reply to an append), and a reply
## that vouches for entries goes after the disk has them.
def audited(group: Group, name: String) -> Raft.Transport
  transport = Memnet.transport(group.net, name)
  transport.with(
    send: ->(to: String, bytes: Bytes) {
      audit(group, name, to, bytes)
      transport.send.call(to, bytes)
    },
  )
end

def audit(group: Group, name: String, to: String, bytes: Bytes) -> Void
  held = Memstore.saved(group.stores[name])
  case Rpc.decode(bytes).unwrap!.message
    Rpc.Message.Request(request) -> broke(group, request.term > held.term or held.voted_for != some(name))
    Rpc.Message.Voted(reply) -> broke(group, reply.term > held.term or (reply.granted and held.voted_for != some(to)))

    Rpc.Message.Appended(reply) ->
      broke(group, reply.term > held.term or (reply.success and reply.match_index > held.log.entries.size))

    Rpc.Message.Append(append) -> broke(group, append.term > held.term)
  end
end

def broke(group: Group, broken: Bool) -> Void
  if broken
    _ = group.breaks.add("breaks", 1)
  end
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

## Gives `number` to the member and gives the sum that the group answers.
def add(group: Group, name: String, number: Int) -> Result[Int]
  ok(sum_of(try Raft.command(group.members[name], command(number))))
end

def numbers(group: Group, name: String) -> Result[List[Int]]
  Raft.local_query(group.members[name], ->(s: List[Int]) { s })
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
