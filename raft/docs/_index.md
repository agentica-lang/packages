---
title: raft
description: Replicated state machines with the Raft consensus algorithm, in the spirit of ra. In progress; no release yet.
category: Infrastructure
keywords: [raft, consensus, replication, state machine]
---

`raft` runs a state machine that you write on three to five members, so that a command it acknowledges is not lost while a majority of the members is alive. It is built in phases (packages#362) and has no release yet: nothing in it is a stable API, and the members of a group can only be in one program (a memory network) and keep their log in memory.

## A group in one program

A group is a `Machine`, and for each member a `Transport` (how it reaches the others), a `Storage` (its disk) and the ticks (its clock). `Raft.start` gives a member; start the members from the task that stops them, as a member is an actor that is a child of the task that starts it.

```agentica
import Memnet from "pkg/raft/memnet"
import Memstore from "pkg/raft/memstore"
import Raft from "pkg/raft/raft"

struct Add
  amount: Int
end

struct Total
  value: Int
end

# The state is a number. A command and a reply are bytes, so that the user decides how: `Term` here.
def apply(total: Int, command: Bytes) -> Raft.Applied[Int]
  next = total + Term.decode(command, Add).unwrap!.amount
  Raft.Applied(state: next, reply: Term.encode(Total(value: next)).unwrap!)
end

def counter() -> Raft.Machine[Int] = Raft.Machine(init: -> { 0 }, apply: &apply)

def add(member: Raft.Ref[Int], amount: Int) -> Result[Int]
  reply = try Raft.command(member, Term.encode(Add(amount: amount)).unwrap!)
  ok((try Term.decode(reply, Total)).value)
end

def start(names: List[String], net: Memnet.Net, clock: Raft.Manual) -> List[Raft.Ref[Int]]
  names.map(->(name: String) {
    Raft.start(
      Raft.Config(members: names),
      counter(),
      Memnet.transport(net, name),
      Memstore.storage(Memstore.new()),
      clock.ticks,
    ).unwrap!
  })
end

# The clock moves by hand: each tick returns when the members have handled it and what it caused. The leader is the
# member that all the others name, once there is one.
def elect(names: List[String], members: List[Raft.Ref[Int]], clock: Raft.Manual) -> Raft.Ref[Int]
  for _ in 1..100
    known = members.map(->(member: Raft.Ref[Int]) { Raft.leader(member).unwrap! })
    if known[0].some? and known.all?(->(name: Optional[String]) { name == known[0] })
      return members[names.find_index(->(name: String) { name == known[0].unwrap! }).unwrap!]
    end

    clock.advance.call(1).unwrap!
  end

  members[0]
end

def main() -> Void
  net = Memnet.new()
  clock = Raft.manual()
  names = ["a", "b", "c"]
  members = start(names, net, clock)
  leader = elect(names, members, clock)
  puts(add(leader, 5))
  puts(add(leader, 7))
  # The followers learn that the entries are committed with the next heartbeat.
  clock.advance.call(2).unwrap!
  for member in members
    puts(Raft.local_query(member, ->(total: Int) { total }))
  end

  for member in members
    _ = Raft.stop(member)
  end
end
```

```output
ok(5)
ok(12)
ok(12)
ok(12)
ok(12)
```

## How it works

A member is an actor. It owns a node of the core (`Core.step`: an input in, the next node and the effects out) and carries the effects out in order: a vote is on disk before anything that follows; entries go to the storage, which reports each write when it is durable (the reports come in the order of the writes); messages go through the transport; and committed entries are applied to your machine, in order, answering the caller whose command each one was. The member never waits for a disk or a peer.

- `Raft.command(member, bytes, timeout_ms)` gives a command to the leader and waits until the group has committed it and your `apply` has run on the leader; the answer is the reply of `apply`. On another member it fails with `raft.not_leader`, and `Raft.leader(member)` says who to ask. A command whose caller gave up is still applied.
- `Raft.local_query(member, read)` reads the state of that member, which may be behind the group.
- `Raft.stop(member)` ends it and returns when its address and its ticks are free: the callers that wait get `raft.closed`, and a member can start again on the same address and storage at once. Stopping a member leaves no task behind. A task that watches each member frees them even when the member did not stop, as when `apply` crashes.
- A command that a caller retries after `raft.timeout` or `raft.unknown` may be applied twice: the group has no client sessions. A command that must not repeat carries an id, and `apply` keeps the ids that it has seen.
- A member that starts again on the same storage keeps its term, its vote and its log, and applies the log from the first entry as it learns that it is committed, so `apply` sees every command again. It must give the same answers: no clock, no random numbers, nothing of the machine it runs on.

## The ports

A port is a record of functions, so that a test or another adapter takes its place.

- `Machine`: `init` and `apply(state, command) -> Applied(state, reply)`. The package cannot encode a type of yours, so commands and replies are bytes and you choose the codec; the codec of the state comes with the snapshots of a later phase.
- `Transport` (`Memnet.transport(net, address)` for members in one program): `send(to, bytes)` at most once, `listen(function)`, `close()` and the largest message, `max_bytes`. A message that is lost, as when an inbox is full, is sent again by Raft itself. Members are known by their address, so two groups on one `Memnet` need different member names. `max_bytes` must hold a frame of the group (its name and the names of the members count), else `Raft.start` is `raft.argument`; a command that no frame could carry is `raft.too_large`.
- `Storage` (`Memstore.storage(store)`: in memory, and what a restart in the same program finds): `load()`, `save_vote(term, vote)` that is durable when it returns, and `write(after, entries, done)` that cuts the log after an index when there is one, appends, and calls `done` when it is durable, from `write` itself or from another task. A `done` that cannot reach the member because its inbox stayed full ends the member, as a follower would otherwise wait for it for ever.
- Ticks: `Raft.Ticks.Every(ms)` is one tick each `ms` of real time. `Raft.manual()` gives a source that a test moves: `advance(n)` gives `n` ticks to every member, and returns when no message is left on its way, so a test never sleeps; `settle()` only waits for that. A write that a slow disk still holds is not a message: `advance` does not wait for it, and the group cannot go on until the disk reports. `seed` of `Raft.Config`, for tests, makes the election timeouts repeat; without it each start draws fresh entropy. Every time of the group is in ticks: a follower that hears nothing for `election_min` to `election_max` ticks starts an election and a leader sends a heartbeat every `heartbeat` ticks (`Raft.Config`).

## Errors

The kind of an error is a constant of `Raft`; branch on it, never on the text.

| Kind | When |
|---|---|
| `raft.not_leader` | a command to a member that does not lead |
| `raft.too_large` | the command does not fit a message of the transport |
| `raft.timeout` | no answer in `timeout_ms`; the command may still be applied |
| `raft.unknown` | the leader was deposed before the command was applied: it may or may not take effect |
| `raft.closed` | the member ended |
| `raft.argument` | the members, the times or the address are wrong |
| `raft.corrupt` | what the storage holds cannot be (a vote for a stranger, a term below the log) |

An `apply` that crashes ends its member: a member cannot skip an entry that the others applied, and a machine that crashes does so on every member. Its callers get `raft.timeout`, later calls `raft.closed`, and `Raft.stop` gives the crash (kind `task.crashed`) once it has freed the address and the ticks. A member that ends by itself (its storage failed) loses the commands in its inbox in the same way.

## The core

The log and the messages follow the [Raft paper](https://raft.github.io/raft.pdf): the rules of section 5.3, the messages of its Figure 2 with their bytes, the elections (sections 5.2 and 5.4.1) and the replication of a leader that appends an entry of its term when it is elected, sends each follower what it lacks and commits an entry of its term once a majority has it on disk (section 5.4.2). A follower answers an AppendEntries only when what it vouches for is on its disk, and a leader writes to its own disk while it sends. A leader that finds a follower whose log differs goes back one entry for each reply; sending the term of the conflict, as etcd does, would skip a whole term at once, and waits for a user with long divergent logs. The core is tested with a simulator that loses, repeats, delays and cuts messages and crashes nodes, and that checks the safety rules of the paper after every step.

## Not yet

A linearizable read and a command that a follower forwards to the leader (P1.6), the network of the `cluster` package (P1.7), a disk that survives the program, snapshots, changes of the members and many groups on a node. Without a disk, a group does not survive its program, and on a real network use only a trusted one.
