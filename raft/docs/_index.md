---
title: raft
description: Replicated state machines with the Raft consensus algorithm, in the spirit of ra. In progress; no release yet.
category: Infrastructure
keywords: [raft, consensus, replication, state machine]
---

`raft` runs a state machine that you write on three to five members, so that a command it acknowledges is not lost while a majority of the members is alive. It is built in phases (packages#362); this is the second release, `raft-0.2.0`, and the API may still change. The members of a group can be in one program (a memory network) or on the nodes of a `cluster`, and a member keeps its log in memory (`Memstore`: **not durable**, a member that stops loses its log) or in a directory of files (`Disk`, see Disk storage), which a restart of the program finds again.


This version needs Agentica 0.42.2 or later. Add it in a project with an `agentica.toml`:

```sh
agentica add raft https://github.com/agentica-lang/packages --tag raft-0.2.0 --subdir raft
```

That writes this line of `agentica.toml`, and the entry of `agentica.lock`:

```toml
[dependencies]
raft = { git = "https://github.com/agentica-lang/packages", tag = "raft-0.2.0", subdir = "raft" }
```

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
# `apply` also gets the version of the group (see Machine versions), which this machine does not need.
def apply(total: Int, command: Bytes, _version: Int) -> Raft.Applied[Int]
  next = total + Term.decode(command, Add).unwrap!.amount
  Raft.Applied(state: next, reply: Term.encode(Total(value: next)).unwrap!)
end

# The snapshot of the state is its own bytes, and `restore` reads them back: the log is cut after a snapshot, so a
# member that is behind, or that starts again, gets the state from it.
def snapshot(total: Int, _version: Int) -> Bytes = Term.encode(Total(value: total)).unwrap!

def restore(bytes: Bytes, _version: Int) -> Result[Int]
  held = try Term.decode(bytes, Total)
  ok(held.value)
end

def counter() -> Raft.Machine[Int]
  Raft.Machine(init: -> { 0 }, apply: &apply, snapshot: &snapshot, restore: &restore, version: 1)
end

def add(member: Raft.Ref[Int], amount: Int) -> Result[Int]
  reply = try Raft.command(member, Term.encode(Add(amount: amount)).unwrap!)
  ok((try Term.decode(reply, Total)).value)
end

# A read of the state of the group, which shows every command that was answered before it: `query` takes a function
# that is run on the state.
def total(member: Raft.Ref[Int]) -> Result[Int] = Raft.query(member, ->(state: Int) { state })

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
  # A follower that is asked for a read asks the leader, which confirms that it still leads, and waits for its own state.
  for member in members
    puts(total(member))
  end

  # `local_query` is the state that the member has now, which may be behind the group.
  for member in members
    puts(Raft.local_query(member, ->(state: Int) { state }))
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
ok(12)
ok(12)
ok(12)
```

## How it works

A member is an actor. It owns a node of the core (`Core.step`: an input in, the next node and the effects out) and carries the effects out in order: a vote is on disk before anything that follows; entries go to the storage, which reports each write when it is durable (the reports come in the order of the writes); messages go through the transport; and committed entries are applied to your machine, in order, answering the caller whose command each one was. The member never waits for a disk or a peer.

- `Raft.command(member, bytes, timeout_ms)` gives a command to the leader and waits until the group has committed it and your `apply` has run on the leader; the answer is the reply of `apply`. A follower that knows the leader forwards it (see Reads). A command whose caller gave up is still applied.
- `Raft.query(member, read)` is a linearizable read, and `Raft.local_query(member, read)` reads the state of that member, which may be behind the group (see Reads).
- `Raft.add_member` and `Raft.remove_member` change the members of the group (see Members), and `Status.members` lists them: the name, `Membership` and uid of each, as this member has them in force.
- `Raft.uid(member)` is the uid of its storage (see Identity). `Raft.status(member)` is a look at a member: its role, term, the leader it knows, the commit and applied indexes (the same, but for a member that started on a commit index that its storage kept: it applies those entries with its first message or tick, so `commit` is above `applied` until then) and `version`, the version of the group at the applied index, so an operator sees that a rolling upgrade is done when every member says the new one. It is for an operator or a health check, not a read of the state.
- `Raft.stop(member)` ends it and returns when its address, its ticks and its storage are free: the callers that wait get `raft.closed`, and a member can start again on the same address and storage at once. Stopping a member leaves no task behind. A task that watches each member frees them (and closes the storage) even when the member did not stop, as when `apply` crashes.
- A command that a caller retries after `raft.timeout` or `raft.unknown` may be applied twice: the group has no client sessions. A command that must not repeat carries an id, and `apply` keeps the ids that it has seen.
- A member that starts again on the same storage keeps its term, its vote, its snapshot, the log after it and the commit index that the storage kept (see Disk storage: it may be a second behind). It restores the snapshot with `restore`, if there is one, and its first message or tick applies the entries after it up to that commit index, with no leader to tell it, and then it applies the others as it learns that they are committed, so `apply` sees every command that the snapshot does not cover again. The replay comes after the sends of that step (a vote or a reply never waits for it) and is one `Apply`, so a long log keeps the member from answering until the machine has applied it; a snapshot from the leader in that step replaces it. `Raft.start` does not wait for that: until the first step, `local_query` shows the state of the snapshot, and `Status.commit` is above `applied`. It must give the same answers: no clock, no random numbers, nothing of the machine it runs on.
- A member that the group removed (a committed change took it out of the members) and that knew it when it stopped does not start again on its storage: `Raft.start` is `raft.removed`, writes nothing of its own (the storage makes its folder and its lock when it opens, and cleans its `.tmp` files) and leaves the log and the other files as they are. It comes back only with an empty directory, also when the group lists its name again: the new member is another one, and a storage of the old one holds a log that the group no longer counts. The storage keeps that fact apart from the log, as a snapshot cuts the entry that says it. A member that was never listed (one that is still joining) is not removed, and one that a later committed change lists again starts. A snapshot newer than the commit file says it too: it clears the flag when it lists the member, and removes a member that is not `joining` when it lacks it (the entry that said it was cut before the pair reached the disk); a joiner that is started without `joining` can be taken for removed that way. A name that the group reuses is not that member: what lists a node is its own data (the record has its `uid`; a first member has none), so a new node under the name of a removed one is not flagged by the lists of the old one, and the old one is not brought back by the list that has the new one. A member that was removed and does not know it (a kill in the last second before the commit reached the disk, a storage that keeps no commit index) starts, and campaigns as a member that an uncommitted change removed does, until a leader tells it the commit: the group does not hear it unless its log is ahead, and the pre-vote of a later phase will close that gap.
- **A lost disk.** A member that starts on an empty storage while the group still lists it is, to the others, the member that it was: it has forgotten its vote and its log, so it may vote twice in a term before a list reaches it, and two leaders are possible. Never start it empty under its name while the group lists it; the group has to drop it first (`Raft.remove_member`), and then it joins again as a new member (`Raft.add_member`).
- `Status.blocked` lists the members that have the log up to their target and are not made voters (their machine is older than the group's, or the change does not fit a frame), and `Status.joined` says whether the last committed list that the member knows holds it: false for one that started with `join` and is not added yet, which waits and never campaigns, and for one that the group removed (see Identity). `Status.refused` counts the messages that were dropped because their `uid` is not the one that the record of their sender holds, which the log shows for the first one and then once in a thousand: a number that keeps growing says that a node talks as a member that it is not.

## Identity

A storage keeps a uid, the name of its data: `Disk.storage` makes it when it first opens an empty directory (a file, fsynced with its directory before the storage is given, so it is the same after any crash), and `Memstore.new()` makes one. `Raft.uid(member)` gives it, and a member puts it in the votes and the replies that it sends, so that a group can tell a member from a new node under its name. A directory of raft 0.2.0 (it holds a `vote`, a `commit`, a `snapshot`, a segment or the `.sync` mark, and no `uid` file) has no uid, keeps none, and logs a warning when it is opened; its member starts as it did: the members of the options have records with no uid, which are held by their name. Other files in the directory (`lost+found` of a new volume, a lock, a `uid.tmp` that a crash left) are not data, so such a directory is empty for this and gets a uid. The uid of a storage that you write is up to 64 bytes of letters, digits, `-`, `_` and `.` (`raft.argument` otherwise), or "" for one that keeps none. Copy the directory of a member to another machine and the copy has the same uid: run one member on it, never two.

`Config.join` starts a member that is not one of the first members of its group. It starts with no members of its own, so it never campaigns and never makes a group of its own, whatever its `members` say, until the lists of its log or snapshot have a record with its name and its uid; it needs a storage that keeps a uid. `join` is for members that are added later, never for the first members of a group: with it on all of them the group never forms, and the start of one of them logs a warning (a first member starts without `join`; a new one, or a replacement under an old name, only waits). A first member with `join` never campaigns; it votes while no list in its log or snapshot holds its name, and grants no vote once one holds it without its uid. Keep `join` in its options on every start, for good: the lists that it replays before its own entry hold the data that had its name, and a cut of its log can take its entry out again. Turn it off while the member waits and it becomes a voter of the members in its options (it leads a group of one only if `members` is just itself); turn it off after it was added and `members` must have it. `Status.joined` is whether the last list that the member knows to be committed holds it: false while it waits, and for a member that the group removed. A member that joined long ago and whose storage lost the fact that it was removed, under a snapshot that is newer, looks like one that was never added: it waits and joined is false (it may log the warning at its start). A joiner whose lists hold its name with other data than its uid waits for ever, and logs one warning when it starts.

`raft.identity` is a check of what this member has on its own disk: when it is not a joiner, `Raft.start` refuses a storage whose lists hold its name with another uid. It does not ask the group.

## Snapshots

A log that only grows fills the disk and takes ever longer to read and to send to a member that is behind. A member that has applied `snapshot_every` commands since its last snapshot (`Raft.Config`, 4096 by default) asks your `Machine` for one: `snapshot(state, version)` gives the bytes of the state, in the layout of `version`, the one that the group has at the entry that the snapshot ends with (a program of version 2 that writes a new layout while the group is still on 1 writes the old one, which a member of version 1 can read), which the storage keeps (`save_snapshot`) and then drops the entries up to it, so the log holds about `snapshot_every` entries plus what is not yet committed. A member keeps the last `snapshot_every` entries before its snapshot in memory, so a follower that is a little behind (a slow link, a restart) gets entries from a leader and not the whole state. Take a number that is small enough for the disk and large enough that the state is not written all the time: a snapshot is the whole state, so its cost is the size of the state for each `snapshot_every` commands.

- **The contract of the machine.** `snapshot` and `restore` are the codec of your state, as `apply` is the one of your commands: `Term.encode` and `Term.decode` of a struct that holds it do (a list or a map is not a type that `Term` takes at the top, so wrap it). `restore(snapshot(state))` must be a state that `apply` takes as it takes `state`, on every member and in every version of your program that can be in the group at once. `snapshot` is called after `apply` of the entry that it ends with; `restore` can give an error, which ends the member as a crash of `apply` does. `restore` also gets the `machine_version` of the snapshot, which is kept with it on the disk and sent with it to a follower; it is the version that the group had at the entry that the snapshot ends with (see Machine versions), so a machine reads it to tell an old layout of its bytes from a new one. The bytes are kept in memory by the leader (the latest snapshot) as long as the member runs, and read whole at the start: **a state that is larger than the memory of a member is not supported**; the streamed and incremental snapshots of the thesis are for a user who has that need.
- **A member that is behind.** A leader does not have the entries that a snapshot replaced, so a follower whose next entry is one of them gets the snapshot instead (`InstallSnapshot`, section 7 and Figure 13 of the paper), in chunks of at most what a frame of the transport holds after the rest of the message, whose list of members grows with the group, one after the other: each reply says how many bytes the follower holds, the leader sends the next chunk from there, and a heartbeat repeats the chunk when a message was lost. A chunk that comes twice or out of order changes nothing, and a new snapshot starts again. When the last chunk is in, the follower makes the snapshot durable, drops the entries that it covers (and keeps the ones after it when its log has the entry that the snapshot ends with, else its whole log goes), restores its state machine from it, and only then tells the leader.
- **On the disk.** See Disk storage. The memory store keeps the latest snapshot and the log after it, so a restart in the same program finds them.
- **What to watch.** `Raft.status` gives the `applied` index of a member, which jumps to the index of the snapshot when a follower installs one. A follower that installs a snapshot again and again cannot keep up with `snapshot_every`: the leader replaces the entries before the follower reads them, so raise it. A storage that fails to save a snapshot ends the member, as any failed write does. A chunk of a snapshot is sent again with every heartbeat while it is unanswered, so a round trip longer than the heartbeat costs bandwidth: size `heartbeat` (or `max_bytes`) for the link. The latest snapshot is kept in memory as bytes by the leader and by the followers, besides the state of the machine, so a member holds about twice the size of the state. A `restore` that fails ends the member, and it does so again at every later start that finds that snapshot: fix the machine or remove the storage.

## Members

`Raft.add_member(member, name, uid, timeout_ms)` adds a member to the group and `Raft.remove_member(member, name, timeout_ms)` removes one. Ask any member: a follower that knows the leader forwards the call, one hop, and the leader makes the list of the change from its own at that moment, never from the caller's. The call is answered when the change is committed and applied by the member that was asked, so `Status.members` of that member shows it. A new member starts on a storage of its own with `join: true` and the members that it can reach (see Identity), and the call gives its name and the uid of its storage (`Raft.uid`). The leader adds it as a `Promotable`, which gets the log and does not count in quorums, and makes it a voter when it has the log up to the entry that added it and its machine supports the version of the group (that is a second change, so `Status.members` shows `Promotable` for a while). The names of the members are the addresses of their transports.

```agentica
import Memnet from "pkg/raft/memnet"
import Memstore from "pkg/raft/memstore"
import Raft from "pkg/raft/raft"

struct Total
  value: Int
end

def apply(total: Int, _command: Bytes, _version: Int) -> Raft.Applied[Int]
  Raft.Applied(state: total + 1, reply: "".bytes)
end

def snapshot(total: Int, _version: Int) -> Bytes = Term.encode(Total(value: total)).unwrap!

def restore(bytes: Bytes, _version: Int) -> Result[Int]
  held = try Term.decode(bytes, Total)
  ok(held.value)
end

def counter() -> Raft.Machine[Int]
  Raft.Machine(init: -> { 0 }, apply: &apply, snapshot: &snapshot, restore: &restore, version: 1)
end

def start(config: Raft.Config, name: String, net: Memnet.Net, clock: Raft.Manual) -> Raft.Ref[Int]
  storage = Memstore.storage(Memstore.new())
  Raft.start(config, counter(), Memnet.transport(net, name), storage, clock.ticks).unwrap!
end

# The members that the member knows of, each with its membership.
def listed(member: Raft.Ref[Int]) -> List[String]
  Raft.status(member).unwrap!.members.map(->(held: Raft.Member) { "#{held.name} #{held.membership}" })
end

def main() -> Void
  net = Memnet.new()
  clock = Raft.manual()
  names = ["a", "b", "c"]
  members = names.map(->(name: String) { start(Raft.Config(members: names), name, net, clock) })
  for _ in 1..40
    clock.advance.call(1).unwrap!
  end

  leader = members.find(->(member: Raft.Ref[Int]) { Raft.status(member).unwrap!.role == Raft.Role.Leader }).unwrap!
  # The new member waits to be added: it never makes a group of its own.
  fresh = start(Raft.Config(members: names, join: true), "d", net, clock)
  puts(Raft.add_member(leader, "d", Raft.uid(fresh)).ok?)
  # It gets the log, and is made a voter with the next heartbeats.
  for _ in 1..20
    clock.advance.call(1).unwrap!
  end

  puts(listed(leader))
  # The same call again, as a caller does after a timeout, is ok; with the uid of another storage it is not.
  puts(Raft.add_member(leader, "d", Raft.uid(fresh)).ok?)
  puts(Raft.add_member(leader, "d", "another").ok?)
  puts(Raft.remove_member(leader, "d").ok?)
  puts(Raft.remove_member(leader, "d").ok?)
  puts(listed(leader))
  _ = Raft.stop(fresh)
  for member in members
    _ = Raft.stop(member)
  end
end
```

```output
true
["a Membership.Voter", "b Membership.Voter", "c Membership.Voter", "d Membership.Voter"]
true
false
true
true
["a Membership.Voter", "b Membership.Voter", "c Membership.Voter"]
```

What each call answers:

| Call | Answer |
|---|---|
| a change that commits | ok, once the entry is committed and the asked member has applied it |
| `add_member` of a name with the same uid as the record | ok, answered as a read is: a majority confirms that the leader still leads, and the entry that has the record is committed and applied (so a call that comes while that entry is not committed waits for it). A leader that cannot confirm, as one that was cut off and replaced, does not answer ok: `raft.timeout` or `raft.not_leader` |
| `add_member` of a name that the group has with another uid (or none: a member of the options) | `raft.already_member`: remove the member first, then add it again |
| `add_member` with no uid, one over 64 bytes or with other characters than letters, digits, `-`, `_` and `.`, or a name that is empty, over 255 bytes or has a control character or a space | `raft.argument`, checked by the member that is asked and again by the leader |
| `remove_member` of a name that the group does not have | ok, in the same way as the line above, so that the call again after a timeout does not look like a failure |
| `remove_member` of the last voter | `raft.argument`: a group needs a voter |
| another change is not committed yet, or the leader has no entry of its term committed (just elected) | `raft.change_not_permitted` at once, and nothing was done: ask again after a heartbeat or two. The leader makes a voter of each new member with a change of its own, so a call right after an addition may get it |
| no leader known | `raft.not_leader` |
| `max_pending` calls wait already | `raft.busy` |
| the leader was deposed, or replaced while the call was forwarded, before the commit | `raft.unknown`: the change may have been done, so ask again (the same call is ok if it was) or read `Status.members` |
| no answer in time | `raft.timeout`, with the same doubt |
| the change does not fit (the entry is over `max_bytes`, or a snapshot with the new list would leave no room in a frame) | `raft.too_large`, and nothing was done |
| the member ended | `raft.closed`, or `raft.unsupported_version` when it ended for that: the change may have been done before |

Some cases. The leader can be removed, by itself or by another member: it leads until the change is committed and steps down then, so the group elects another leader, and the call is answered by the member that was asked once that member has applied the entry, which for a follower waits for the new leader. A member that removes itself is answered when it applies the entry that removes it, which the leader sends it with the commit; if that does not come in time the call is `raft.timeout` though the change is done, so ask another member. The first member of a group of one is the last voter, and a second member is added to it as any other. A removal while another member is down can leave a group without a majority of the members that stay (three members, one down, remove one of the others): the change cannot commit, and the call times out until the member comes back. A member that is removed learns it from the entry when it can, and then never starts again on its storage (`raft.removed`); a member that is down when it is removed learns it with the first entries that it gets. A member that is added with a uid that is not the one of its storage is not held by what it sends, and waits for ever. A caller that gives up still holds its place in the `max_pending` of a leader that cannot commit, as for a command, until the leader is deposed or the entry commits.

A group of members of this version only: a member of a version that has no changes by call does not understand a forwarded change and drops the message, so the follower that forwarded it gets `raft.timeout`.

## Reads

`Raft.query(member, read, timeout_ms)` runs `read` on a state that has every command that was answered before the call. It is the read-index read of section 6.4 of the thesis of Ongaro: the leader notes its commit index, confirms that it still leads with one round of heartbeats that it sends after the read came (a majority has to answer a message of that round, or a later one), and answers once its state machine has applied up to the noted index. It writes nothing to the disk, and the reads that come while a round is out share the next one. A new leader does not take the index of a read before an entry of its own term is committed, the no-op that it appends when it is elected, as its commit index may be behind what the leader before it committed; a read that comes in that time waits for it. The function is run in the task of the caller, on the state that the member hands over, and the state is a value, so a function that is slow does not hold the group.

`Raft.local_query(member, read, timeout_ms)` is the state of the member as it is, with no message sent: it is quick, it works on any member, and it may be behind the group (a follower learns that an entry is committed with the next heartbeat), or, on a leader that was deposed without knowing it, older than a command that was answered. Use it when a stale answer will do.

A **follower that knows the leader forwards** a `command` or a `query` to it, over the transport, and waits. A command is taken by the leader as its own and the follower relays what the leader answers: the reply of `apply`, or the error. For a `query` the leader gives the read index and the follower answers from its own state once it has applied up to it, so the state never crosses the network, and a follower can wait for up to a heartbeat to learn that the entries are committed. A call goes one hop: a member that gets a forwarded call and does not lead answers `raft.not_leader` and never passes it on.

- With no leader known (an election is on, or the member has just started) a call is `raft.not_leader`, and `Raft.leader(member)` says who to ask once there is one.
- A leader that is cut off from a majority never confirms a read, so the call waits and times out (`raft.timeout`); when it hears of the later term it steps down and fails the reads it holds with `raft.not_leader`. A stale leader never answers a read.
- When the leader changes while a forwarded call waits (the term of the follower moved on), a command fails with `raft.unknown`, as for a leader that is deposed (it may or may not take effect), and a read with `raft.not_leader`: it has no effect, so asking again is safe.
- A forwarded call that the leader does not answer in five election timeouts, counted in ticks, is `raft.timeout`; the call may still have been done.
- A reply of `apply` that does not fit a message of the transport cannot go back to the follower: the command was applied and the caller of the follower gets `raft.unknown`. A command that does not fit the message that forwards it is `raft.too_large` and was not taken.
- A member holds at most `max_pending` (`Raft.Config`, 1024) commands and as many reads that wait for an answer (until it is given, also while the state catches up to the read index), counting those that followers forward. On a follower the reads that wait for the state count against the calls that it forwards, so it forwards no new call while `max_pending` are in either state; one more is refused at once with `raft.busy` and nothing is done. The leader keeps the callers of its commands until they are applied or it steps down. It drops a read that was not confirmed in five election timeouts (in ticks) with `raft.timeout`, whether or not its caller still waits, so a leader that is cut off does not collect the reads of callers that gave up.
- A read is confirmed by the replies of a majority, and a follower replies once the entries that it has just been sent are on its disk: while a follower's disk is slow and entries are pending, a read can wait for it. This costs time and never correctness.
- The group has no client sessions, so a call that is repeated can be done twice: a command that a caller sends again after `raft.timeout` or `raft.unknown` may be applied twice, forwarded or not, and a transport must give a message at most once, as a duplicate of a forwarded command would apply it twice. Reads can be repeated freely.

## Machine versions

A program changes: a new release of your machine may treat a command in another way. In a group that runs a rolling upgrade, members of the two releases live together for a while, and each must do the same with each entry, or they diverge. `Machine.version` is the newest version that your program supports (0 or more, and it supports every version below it), and the group applies its commands under one version, as in ra:

- **The version is in the log.** Every reply of a follower (to an AppendEntries or to a chunk of a snapshot) says the newest version it supports. A leader that has heard from every member in its term, not from a majority of them, writes a `Version` entry with the lowest of those versions (its own included), if that is higher than the version in its log. The entry is like any other: it is replicated, committed, snapshotted and, before it is committed, can be cut by a new leader. A group of one writes it at once, and a machine of version 0 never writes one.
- **`apply` gets the version of the entry.** The entries before a `Version` entry are applied under the version before it, and the ones after it under the new one, on every member, a member that starts again or catches up included: so `apply` keeps the old rules for the lower versions for as long as old entries can be replayed (until a snapshot has replaced them, and for a member that restores one, `restore` gets the version of the snapshot).
- **The version never goes down.** A group raises the version once every member supports it: while a member is on an older program, or is down and has not told the leader, the group stays where it is, and its new rules wait. A member that is down for good, or that is never upgraded, blocks the raise until it is removed from the group (`Raft.remove_member`). A rolling upgrade is then to start the members one by one on the new program, which can be done while commands go on, with the old rules until the last one is on it.
- **A program that is too old stops.** A member whose `version` is lower than the version of its snapshot, or of a `Version` entry that it applies, ends with `raft.unsupported_version`: its callers that wait get that kind, `Raft.start` gives it for a snapshot that it cannot read, and `Raft.stop` returns it. It never applies an entry that it cannot read, so it never diverges. Until it applies the `Version` entry it is a member like any other, and it may lead for a short time (its reply to the leader said that it supports the version that it does not yet have to apply); it ends when it gets to the entry or to a snapshot of the group.
- **Rolling back.** Do not start a member again on a program older than the one it ran, and roll back only before the last member has been upgraded. The leader writes the version on what each member said in its term, so a member that is downgraded after its last reply, and before the entry is committed, gets the entry that it cannot apply and ends: a rollback is a stop of that member, never a different state.
- **The version before this one.** Its replies have no `version` and do not decode, so they are dropped: a group of members of both does not run. Machine versions begin with this version, so the first upgrade is a restart of the whole group.

A group of three that is upgraded from version 1 to 2, where a command adds twice its amount from version 2 on:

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

# What the same command does depends on the version of the group, which is the same on every member.
def weight(version: Int) -> Int
  if version >= 2
    2
  else
    1
  end
end

def apply(total: Int, command: Bytes, version: Int) -> Raft.Applied[Int]
  next = total + Term.decode(command, Add).unwrap!.amount * weight(version)
  Raft.Applied(state: next, reply: Term.encode(Total(value: next)).unwrap!)
end

def snapshot(total: Int, _version: Int) -> Bytes = Term.encode(Total(value: total)).unwrap!

def restore(bytes: Bytes, _version: Int) -> Result[Int]
  held = try Term.decode(bytes, Total)
  ok(held.value)
end

def start(
  name: String,
  names: List[String],
  net: Memnet.Net,
  store: Memstore.Store,
  clock: Raft.Manual,
  version: Int,
) -> Raft.Ref[Int]
  Raft.start(
    Raft.Config(members: names),
    Raft.Machine(init: -> { 0 }, apply: &apply, snapshot: &snapshot, restore: &restore, version: version),
    Memnet.transport(net, name),
    Memstore.storage(store),
    clock.ticks,
  ).unwrap!
end

def ticks_until_led(member: Raft.Ref[Int], clock: Raft.Manual) -> Void
  for _ in 1..200
    break if Raft.leader(member).unwrap!.some?

    clock.advance.call(1).unwrap!
  end
end

def add(member: Raft.Ref[Int], amount: Int) -> Result[Int]
  reply = try Raft.command(member, Term.encode(Add(amount: amount)).unwrap!)
  ok((try Term.decode(reply, Total)).value)
end

def main() -> Void
  net = Memnet.new()
  clock = Raft.manual()
  names = ["a", "b", "c"]
  stores = names.map(->(_name: String) { Memstore.new() })
  members = (0...3).map(->(k: Int) { start(names[k], names, net, stores[k], clock, 1) })
  ticks_until_led(members[0], clock)
  puts(add(members[0], 5))
  # Each member stops and starts again on its storage, with the program of version 2. The group stays on version 1.
  for k in 0...3
    Raft.stop(members[k]).unwrap!
    members = members.set(k, start(names[k], names, net, stores[k], clock, 2))
    ticks_until_led(members[k], clock)
    if k < 2
      puts(add(members[k], 5))
    end
  end

  # The leader has heard of all three members on version 2 after a few heartbeats, and writes the version.
  clock.advance.call(10).unwrap!
  puts(add(members[0], 5))
  for member in members
    _ = Raft.stop(member)
  end
end
```

```output
ok(5)
ok(10)
ok(15)
ok(25)
```

## The ports

A port is a record of functions, so that a test or another adapter takes its place.

- `Machine`: `init`, `apply(state, command, version) -> Applied(state, reply)` (`version` is the one of the group at that entry, see Machine versions), `snapshot(state, version) -> Bytes`, `restore(bytes, machine_version) -> Result[state]` and `version`, the newest version that this program supports. The package cannot encode a type of yours, so commands, replies and snapshots are bytes and you choose the codec (see Snapshots).
- `Transport` (`Memnet.transport(net, address)` for members in one program, `Net.transport(net, group)` on a `cluster`): `send(to, bytes)` at most once, `listen(function)`, `watch(function)` (the function is called with the name of a member when the way to it comes up, so that a leader heartbeats at once), `close()` (it may be called again) and the largest message, `max_bytes`. A message that is lost, as when an inbox is full, is sent again by Raft itself. Members are known by their address, so two groups on one `Memnet` need different member names. `max_bytes` must hold a frame of the group (its name and the names of the members count), else `Raft.start` is `raft.argument`; a command that no frame could carry is `raft.too_large`.
- `Storage` (`Memstore.storage(store)`: in memory, and what a restart in the same program finds; `Disk.storage(dir)`: on files, see Disk storage): `load()`, `save_vote(term, vote)` that is durable when it returns, and `write(after, entries, done)` that cuts the log after an index when there is one, appends, and calls `done` when it is durable, from `write` itself or from another task (a write with no entries calls it too, in its turn; entries that do not follow the log, or a cut past its end or below the snapshot, are `raft.argument`), and `save_commit(index, removed)`, a hint without a `done`: the last index that the member knows to be committed (never past an entry whose `done` was called) and whether a committed change removed the member; the storage keeps the latest pair, may write it later and in batches, and `load()` gives it as `Saved.commit` and `Saved.removed` (0 and false when it never was given) after a `close` and a new storage, never past the log; a value that is behind only makes the member apply more entries, and one that is past the log is `raft.corrupt` at `Raft.start`. A storage that keeps none gives 0 and false and the member starts as one of raft 0.2.0 did, but it fails the conformance case. And `save_snapshot(snapshot, tail, done)`, one more write in the same order: it makes the snapshot (`index`, `term`, `members` (a `Member` each: `name`, `membership`, `target` and `uid`; none in a snapshot that raft 0.2.0 wrote, and then the members of the options hold), `bytes`, `machine_version`) durable, drops the entries up to its index and calls `done`. `tail` is `Tail.Keep` (the log has the entry at `snapshot.index`, so the entries after it stay) or `Tail.Drop` (the snapshot replaces the log, which may be shorter than it): a `Keep` of a log that ends below its index is `raft.argument`. The storage looks at the index only: the member has checked the term of that entry, and the log after a `Keep` is based at the term of the snapshot. After it, `load()` gives the snapshot and a log that starts after it. A `done` that cannot reach the member because its inbox stayed full ends the member, as a follower would otherwise wait for it for ever. `failed()` is true once the disk broke after a `write` had returned: a member ends when it is. `close()` frees what the disk holds: the storage is yours until `Raft.start` returns ok (on an error you close it), and after that the member calls `close` once, when it is gone, and a `done` that comes after is ignored. `close` waits for the writes that the storage accepted, and calls their `done`, so they are durable when it returns; it may be called again, and a `write`, `save_vote` or `save_snapshot` after it is `raft.closed`. `load` also gives the `uid` of the storage (see Identity; "" for one that keeps none). A storage of your own passes `Conformance.run_all` (`pkg/raft/conformance`), the cases that the memory store and the disk store pass: give it a function that makes a fresh `Place` (a function that opens a storage over it, as a restart does, and one that removes it), and fail the test with `Conformance.failures(outcomes)`.
- Ticks: `Raft.Ticks.Every(ms)` is one tick each `ms` of real time. `Raft.manual()` gives a source that a test moves: `advance(n)` gives `n` ticks to every member, and returns when no message is left on its way, so a test never sleeps; `settle()` only waits for that. A write that a slow disk still holds is not a message: `advance` does not wait for it, and the group cannot go on until the disk reports. `seed` of `Raft.Config`, for tests, makes the election timeouts repeat; without it each start draws fresh entropy. Every time of the group is in ticks: a follower that hears nothing for `election_min` to `election_max` ticks starts an election and a leader sends a heartbeat every `heartbeat` ticks (`Raft.Config`).

## Disk storage

`Disk.storage(dir, options)` is the `Storage` of a member on a directory of files, which the next start of the program finds as it was left. It makes the directory if it is not there, and a directory belongs to one storage at a time (a second one is `raft.argument` until the first is closed). Give each member its own directory.

```agentica
import Disk from "pkg/raft/disk"
import Raft from "pkg/raft/raft"

def entry(index: Int) -> Raft.Entry
  Raft.Entry(index: index, term: 1, kind: Raft.EntryKind.Command, data: "command #{index}".bytes)
end

def main() -> Void
  dir = "/tmp/raft-doc-#{OpenSSL.Random.uuid()}"
  disk = Disk.storage(dir).unwrap!
  disk.save_vote.call(3, some("b")).unwrap!
  disk.write.call(none, [entry(1), entry(2), entry(3)], -> { puts("durable") }).unwrap!
  # A write that cuts the log after index 2 and appends: the third entry is gone for good.
  disk.write.call(some(2), [entry(3)], -> { puts("durable") }).unwrap!
  # `close` waits for the writes, so both are reported before it returns.
  disk.close.call()

  # A new storage on the same directory, as after a restart of the program.
  again = Disk.storage(dir).unwrap!
  saved = again.load.call().unwrap!
  puts("term #{saved.term}, vote #{saved.voted_for}")
  again.close.call()
  _ = Path.remove(dir)
end
```

```output
durable
durable
term 3, vote some("b")
```

**The files.** In the directory: `vote` (the term and the vote, with a crc32), `commit` (the commit index and the removed flag, with a crc32; none in a directory of raft 0.2.0), `uid` (the uid of the member: 32 hex digits with a crc32, made when the storage first opens an empty directory and fsynced, with the directory, before it is given; none in a directory of raft 0.2.0, which has none and keeps none), `snapshot` (the latest snapshot, with a crc32 of its bytes, written beside the old one and renamed over it as the vote is), `NNNNNNNNNNNNNNNNNNNN.log` (the segments of the log, each named by the index of its first entry in 20 digits, so that the order of the names is the order of the log), `lock` (held while a storage is open) and, now and then, `.sync` (a mark that makes the directory durable) and files that end in `.tmp`, which are the leftovers of an interrupted rewrite (`load` removes the ones of the log and `snapshot.tmp`; `vote.tmp` and `commit.tmp` are written over by the next one). A segment is a run of records (`length`, `crc32`, then the `Term` bytes of an entry). The active segment, the last one, takes the appends; when it reaches `segment_bytes` (16 MiB, an option) the next entry starts a new segment, so a segment may be over the size by a batch. Do not edit these files.

**What is fsynced, and when.**

- `save_vote` returns when the vote is durable: the new file is fsynced, renamed over the old one and the directory fsynced (`Path.replace`), so a power loss leaves the old vote or the new one, never none.
- A `write` hands its entries to one writer task, which takes everything that is queued, writes it (at most 1 MiB for each call of `File.write_bytes`), fsyncs the active segment **once** and then calls the `done` of each write in the order of the writes. So a burst of writes costs one fsync, and a write is never reported before it is on the disk.
- When a segment is sealed (the next one starts) it is fsynced first, and the new file is made durable in its directory before a byte goes to it. A sealed segment is therefore whole on the disk, and the only file that a power loss can tear is the active one.
- A write that cuts the log (`after` below the last index) makes the cut durable before it appends: the segments after it are deleted, the segment that holds the cut is rewritten and renamed over (fsynced, and the directory with it) and the directory is fsynced once more. Stale records that came back after a power loss would be a log that never was.
- `save_snapshot` is one more job of the writer, in the order of the writes: the writes before it are fsynced and reported first, then the snapshot is written to `snapshot.tmp`, fsynced and renamed over `snapshot` with the fsync of the directory (`Path.replace`), and **only then** the segments that hold nothing but entries up to its index are deleted (oldest first; with `Tail.Drop` all of them, newest first, and the log starts again after the snapshot), the directory is fsynced once more and the `done` is called. The `snapshot` file holds the tail too. A power loss before the rename leaves the old snapshot and the whole log (and a `snapshot.tmp`, which `load` deletes); after it, the new snapshot and maybe some segments that it replaced, which `load` skips and the next snapshot deletes. The first segment of a log may start above 1 (at or below the index after the snapshot).
- `save_commit` is queued behind the writes and is not durable when it returns: the storage keeps the last pair it was given (`Memstore` the same, at once) and the writer writes the file `commit` (as the vote: a new file, renamed over the old one, with the directory) at most once in `commit_ms` while it changes (a second by default, an option), when no job has come in that time, before a `load` and at `close`. It is never in the fsync of the entries and is written after them, so it is never past the log on the disk, and a hundred changes cost a few files, not a hundred. **A kill loses at most the last second of it:** a member that was removed in that second does not know it when it starts again (see the page on `Raft.start`). A write of the file that fails is a warning and is tried again: it never fails the store. A `commit` file that is missing, short or damaged is no commit (0 and false) with a warning, never an error, as a member that knows less applies more entries; a commit past the log is `raft.corrupt`, as `Raft.start` finds it after `load` has cut a torn tail and removed the leftover `.tmp` files, so a commit that counted an entry of a torn tail is corrupt too. A commit file that cannot be written (the disk is full, a bad directory) never ends the member: the writer logs one warning when it starts to fail and one when it works again, tries every `commit_ms`, and the commit that is on the disk stays old, so a restart applies more entries.
- `close` waits for the writes it accepted, then ends the writer and frees the files and the lock.

**After a power loss.** The log is as the last fsync left it, plus maybe some later bytes of the active segment (a file system may keep later blocks of a batch that was not fsynced and lose earlier ones). Nothing of that tail was ever reported (unless the damage is in the last acknowledged record, see below), so `load` cuts the active segment at the end of its last whole record, fsyncs the cut and logs a warning (`raft: the disk store cut the bad end of its last segment`, with the fields `segment`, `dropped_bytes` and `hole`, which says that a whole record was found after the bad bytes). The member then goes on from what it had acknowledged. A bit that flips in the last record of the active segment, one that was acknowledged, is not told from a torn tail: its crc fails and the record is cut with what follows, as in etcd. The group does not lose it as long as a majority holds it, and the member gets it again from the leader; a flip anywhere before the last record of a segment, or in a sealed segment, is `raft.corrupt`.

**A `uid` file that is damaged** (it cannot be read, or does not hold a uid) is `raft.corrupt` when `Disk.storage` opens the directory, and no new uid takes its place: a member that took one would be another member under the same name.

**When `load` gives `raft.corrupt`.** A sealed segment that is not whole, a segment that does not start where the one before ended (a file was deleted or came back), a segment that is not what its name says, an empty segment that is not the last one, a term that falls, a record that is a whole record and not an entry, a `vote` file that is not one, a `snapshot` file whose crc fails or that is not a snapshot, or a first segment that starts after the entry that follows the snapshot (the entries between are lost). A log that ends below the snapshot, or that starts at or below it when the snapshot was saved with `Tail.Drop`, is what a `Tail.Drop` that was cut short leaves: `load` deletes it with a warning (`raft: the disk store deleted the log that its snapshot replaced`). On a file system that keeps its promise to fsync (a journaling one: ext4, xfs, APFS), these do not come from a power loss, as everything that is sealed was fsynced and so was each directory change: they are a damaged disk, a file that somebody changed, or a bug. The member does not start and nothing repairs the files. Keep the directory for inspection and bring the member back from the others: stop it, move the directory away and start it on an empty one, which is a new member that catches up from the leader.

**Warning: a member that starts on an empty directory has no memory. It may vote again in a term in which it already voted, and it may have been part of a majority that acknowledged entries it no longer has, so the group can lose a commit or elect two leaders in one term.** Do this for one member at a time while a majority of the others is alive and has not lost its own disk, and never for two members of a group of three at once. If the damage is a vote file, the term and the vote are lost the same way.

**What std cannot do.** There is no `fsync` of a directory in std. The store gets it from `Path.replace`, which fsyncs the directory of its target after the rename on POSIX (Linux and macOS), and uses it for the vote and after it creates or deletes a segment. Two limits remain: std ignores a failure of that directory fsync, and Windows has none. And the directory of the store itself is made by `Dir.mkdir`, whose entry in its parent is not fsynced: create the directory in your deployment before you rely on the store. **The order of the fsyncs is tested** (`test/fsync_test.agc`): a program that runs the store is run with an `LD_PRELOAD` shim that logs every fsync of a file or a directory next to the marks of what the storage claims, and the test checks five orders (the vote, a reported write, a roll, a cut, a snapshot: durable with its directory before the segments below it are deleted, and reported after the directory is fsynced again) against the log, where the shim logs the deletes too; it needs `cc` and Linux, and a mutant that reports before the fsync, or leaves out a directory fsync, fails it. What is not tested is that the kernel and the disk keep their promise. A write or an fsync that fails ends the store (it is logged with `std/logger`, `raft.closed` from then on, and the writes not yet reported are never reported; `Storage.failed` says so, and a member asks it on every message and ends at once, so its waiting callers get `raft.closed` and an idle leader does not go on heartbeating a log it cannot write): a failed fsync leaves the data in an unknown state, so it is not retried. `load` reads the whole log into memory.

## A group on cluster

The members of a group can be on different nodes of a `cluster`, which carries the messages over TCP. `Net.start(node, peers)` makes the transport of a node: it registers the mailbox `raft` in the node, and starts two tasks that the `Net` owns: the pump, which gives each delivery to the member of its group, and the keeper, which makes the writer task of each peer and holds its queue. A member only tells one of them (a `send` is one message to the keeper, which never makes it wait; a `listen`, `watch` or `close` is one to the pump), so a member that is cancelled in the middle of any of them leaves nothing taken and the others go on. `Net.transport(net, group)` is the `Transport` of the member of that group on the node. The names of the members of the group are the names of the nodes, and `peers` are the names of the others, whose writers start at once. A writer for any other name starts with the first message that goes to it (the keeper makes it, so it does not end with the task of the member that sent that message), so a member that a change adds is reached with no restart, and a member must answer a name that its own configuration does not list yet (a joiner answers its leader). A writer ends by itself when its peer had nothing for `idle_ms` (30 seconds by default), after it wrote what was queued, so the farewell to a member that left goes out first and a name that no group sends to any more leaves no task; a name that is sent to while it is down keeps its writer, and the name that comes back gets a new one. A message for a name whose writer is ending waits for it and goes to the next one, so the order of the messages of a name holds. Groups on one node share the writer of a name. `Net.writers(net)` lists the names that have a writer now (it is made a moment after the message, as the keeper makes it). The pump and the keeper are children of the task that calls `Net.start`: they end when that task is cancelled or crashes (they go on when it returns), and from then on every send and every `listen` is `raft.closed` (the mailbox stays in the node until `Net.stop`): start the transport from the task that stops it, and stop it with `Net.stop(net)` once the members are stopped (the node is yours to stop). When `Net.stop` returns no writer runs and none starts again, and every message that a send took was written, refused by `cluster` or counted in `Net.stats(net).dropped` (but for the one that a writer held when it was cancelled, which may be counted and written, or neither); a send after it is `raft.closed`. What the queues of a keeper that died by itself held is not counted (it is logged).

The `Net` may start at any time: the watch of `cluster` tells a `NodeUp` for each peer that is linked already, so a leader reaches a peer that linked first with an immediate heartbeat too.

```agentica
import Cluster from "pkg/cluster/cluster"
import Memstore from "pkg/raft/memstore"
import Net from "pkg/raft/net"
import Raft from "pkg/raft/raft"

COOKIE = "a-random-secret-of-16-bytes-or-more"

struct Site
  node: Cluster.Node
  net: Net.Net
  member: Raft.Ref[Int]
end

# The state is a number and a command is one byte to add to it.
def apply(total: Int, command: Bytes, _version: Int) -> Raft.Applied[Int]
  next = total + command[0]
  Raft.Applied(state: next, reply: Bytes.from_list([next]).unwrap!)
end

# A snapshot is the number in two bytes.
def snapshot(total: Int, _version: Int) -> Bytes = Bytes.from_list([total / 256, total % 256]).unwrap!

def restore(bytes: Bytes, _version: Int) -> Result[Int] = ok(bytes[0] * 256 + bytes[1])

def start(name: String, names: List[String]) -> Site
  node = Cluster.start(Cluster.Options(name: name, cookie: COOKIE)).unwrap!
  net = Net.start(node, names).unwrap!
  member = Raft.start(
    Raft.Config(members: names),
    Raft.Machine(init: -> { 0 }, apply: &apply, snapshot: &snapshot, restore: &restore, version: 1),
    Net.transport(net, "raft"),
    Memstore.storage(Memstore.new()),
    Raft.Ticks.Every(20),
  ).unwrap!

  Site(node: node, net: net, member: member)
end

# A command waits for the election: until there is a leader it is `raft.not_leader`, and it is asked again.
def add(site: Site, amount: Int) -> Int
  deadline = Time.monotonic_ms() + 20_000
  while Time.monotonic_ms() < deadline
    case Raft.command(site.member, Bytes.from_list([amount]).unwrap!)
      ok(reply) -> return reply[0]
      error(_) -> Task.sleep(50)
    end
  end

  -1
end

def main() -> Void
  names = ["n0", "n1", "n2"]
  sites = names.map(->(name: String) { start(name, names) })
  Cluster.connect(sites[1].node, "127.0.0.1:#{Cluster.port(sites[0].node)}").unwrap!
  Cluster.connect(sites[2].node, "127.0.0.1:#{Cluster.port(sites[0].node)}").unwrap!
  Cluster.connect(sites[2].node, "127.0.0.1:#{Cluster.port(sites[1].node)}").unwrap!

  puts(add(sites[0], 5))
  # A follower forwards the command to the leader.
  puts(add(sites[1], 7))
  puts(Raft.query(sites[2].member, ->(total: Int) { total }))

  for site in sites
    _ = Raft.stop(site.member)
    Net.stop(site.net)
    _ = Cluster.stop(site.node, 5_000)
  end
end
```

```output
5
12
ok(12)
```

- A node that registers the transport of a group registers one mailbox for all its groups. A delivery that names a group with no member on the node, that does not decode, or that says it is from another node than the one that sent it is dropped and counted (`Net.stats(net).lost`).
- A member never waits for a peer. Its messages go into a queue of each peer (32 messages, `Net.start(node, peers, capacity)`) that a task writes to the link. When a peer is slow or its link is down and the queue is full, the oldest message is dropped, which Raft sends again, and counted: `Net.stats(net).dropped` counts what the queues dropped (and what `stop` found in them) and `failed` what `cluster` refused (no link, a link that broke, nobody there). The memory is bounded by a count of messages, each up to the largest message: 1024 deliveries wait for the pump, 1024 sends wait for the keeper, for the whole node (all its groups and names share them: when they are all waiting the newest send is dropped and counted, whichever group sent it, so a flood of one group can drop the heartbeats of another, and a send never waits), and for each name that has a writer 32 messages wait in its queue and as many while that writer ends, so the bound grows with the names that are sent to, each message up to about a megabyte by default (lower `capacity` or `max_frame_bytes` on a node with little memory). Delivery is at most once, as in `cluster`.
- When a link to a peer comes up (`Cluster.watch` tells a `NodeUp`) a leader sends its heartbeat at once, so a node that returns catches up without waiting for the next one.
- The largest message is the frame of the node (`max_frame_bytes`) less `Cluster.frame_overhead("raft")`, so a message of exactly `max_bytes` fits. **Every node must use the same `max_frame_bytes`**: `cluster` writes no frame over the smaller limit of the two nodes of a link, so with a smaller peer a message over its limit fails with `cluster.too_large` (counted in `Net.stats(net).failed`), the link stays, and the leader sends that entry again for ever: the entries over the limit of that peer never reach it, and it stays behind. Keep the cookie secret and the network trusted: `cluster` has no TLS yet, so use it on one machine or a network that you trust.
- The tasks of a `Net` are not supervised. The pump or the keeper that ends while the `Net` is not being stopped is logged by the other one (`raft: a task of the transport ended`, with the node and the task), and `Net.alive?(net)` says whether both run; after that every `send` and `listen` is `raft.closed`, so no member starts on it, and `Net.writers(net)` is empty once the keeper has ended. A writer that ends on its own is logged with its peer and the name gets another with its next message.
- `Net.stop` unwatches and unregisters the `raft` mailbox; the node is yours to stop. A node has one live `Net` at a time, since the mailbox is unregistered by name.

## Example: a replicated KV

**A demo only:** there is no TLS between the nodes and the HTTP API has no authentication, so run it on a network that you trust.

`examples/kv/kv.agc` is a key-value store on a group over `cluster`, with a small HTTP API, and `examples/kv/docker-compose.yml` runs three nodes of it. The state is a `Map[String, String]` (its snapshot is a struct that holds it, in `Term`), a command is a `Put` or a `Delete` in `Term`, the machine is of version 1 (a release that changes what a command does raises `VERSION` in `kv.agc` and keeps the old rules in `apply` for the lower versions, see Machine versions), the log is on disk (`Disk.storage` on `DATA_DIR/NODE_NAME`, `SNAPSHOT_EVERY` commands between snapshots, 1000 by default), and every node answers every call: a follower forwards a write or a read to the leader. From the folder of the package:

```sh
docker compose -f examples/kv/docker-compose.yml up --build
```

The nodes publish no port (three replicas cannot share one), so call one by its address on the compose network, or from inside a container:

```sh
IP=$(docker inspect -f '{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}' raft-kv-kv-1)
curl http://$IP:8080/status
curl -X PUT --data-binary 'hello' http://$IP:8080/kv/greeting     # 204 once the group has committed it
curl http://$IP:8080/kv/greeting                                    # 200 hello, a linearizable read
curl -X DELETE http://$IP:8080/kv/greeting                          # 204, also when the key was not there
curl http://$IP:8080/kv/greeting                                    # 404
```

`GET /status` is JSON: `{"node":"node-c6c944b67f31","role":"leader","term":1,"leader":"node-c6c944b67f31","commit":2,"applied":2}`. The HTTP code of a failure follows the kind of the error of Raft, and the body says which:

| What | HTTP |
|---|---|
| `raft.busy` (the member holds `max_pending` calls) | 429 |
| `raft.too_large` (the value does not fit a message of the group) | 413 |
| `raft.timeout` (the command may still be applied) | 504 |
| `raft.unknown` (the leader changed: the command may or may not have taken effect) | 503 |
| `raft.not_leader` (no leader yet, or the forward failed) and `raft.closed` | 503 |
| an empty key or one over 256 bytes, a value that is not UTF-8 | 400 |
| a method that the path does not take | 405 |
| a key that is not there, or a path that does not exist | 404 |
| `raft.argument` and `raft.corrupt` (a bug of the example) | 500 |

A client that gets 503 or 504 on a PUT or a DELETE asks again: repeating one does no harm to the key, but writes are last-writer-wins, so a retry that comes late can overwrite a newer write of another client. The group has no client sessions, so a command that must not repeat needs an id of its own (see above).

The members of a group are fixed in this version, and the replicas of a service have names that nobody knows before they run, so the nodes find them: each one starts `cluster` with `DISCOVER=kv:7000` (Docker's DNS answers the service name with the address of each container), waits until it has linked with the other `MEMBERS - 1` nodes, and starts the group with the sorted names of all of them. Every node gets the same list, with no list in the configuration. A node that finds more nodes than `MEMBERS`, or whose peers change during one `DISCOVER_MS` after it has found them, does not start. **Start exactly `MEMBERS` nodes: an extra node can break the others** (a node that is already running with a group of its own never learns of it), and a node that waits too long says what it sees (its name, the peers and the handshakes that were refused, as when two nodes have the same name).

`examples/kv/smoke.sh` (`make -C raft smoke`; needs Docker, curl and jq) runs that stack and checks it from the host, each wait with a deadline: one leader; writes through each node and every key read from every node; the leader paused (`docker pause`), a new leader among the other two, the old keys and a new write; the old leader unpaused, a follower that catches up with the same applied index; a follower cut off with `docker network disconnect`, writes on the majority and the follower caught up after it is connected again; a delete that is a 404 on every node; the 400, 405 and 413 answers. The workflow `raft-smoke.yml` runs it on the pull requests that change `raft/` (the image takes `cluster` from the tag of `agentica.lock`), and `make test PACKAGES=raft` never needs Docker. Then, with `SNAPSHOT_EVERY` at 10, it kills a follower (`docker kill`), writes 60 keys and deletes one while it is down, starts it and checks that it installed a snapshot from the leader (the node logs `restored a snapshot`) and has every key; kills the leader while a background writer goes on through the other two, starts it again and checks that every write that was answered 204 is there; and kills all three nodes and starts them again, with every acknowledged key read through every node, each read linearizable. The compose file gives the replicas one volume, `kv-data`, and each node keeps its folder in it under its name, which is the id of its container: a restart brings the node back with its vote and its log, but a container that is recreated has a new name and so is a member that nobody knows: a plain `down` and `up` starts an empty group under new names and leaves the old folders unused, and `down -v` clears them. Scaling the service up or down waits for the membership changes of another phase; `MEMBERS` is fixed until then.

## Errors

The kind of an error is a constant of `Raft`; branch on it, never on the text.

| Kind | When |
|---|---|
| `raft.not_leader` | no leader is known, or the one that was asked does not lead; a read that was held by a leader that stepped down or whose leader changed (ask again) |
| `raft.too_large` | the command does not fit a message of the transport; it was not taken |
| `raft.busy` | the member holds `max_pending` calls already; nothing was done, ask again later |
| `raft.timeout` | no answer in `timeout_ms`, or none from the leader of a forwarded call in time; the command, or the change of the members, may still be done |
| `raft.unknown` | the leader was deposed, or replaced while the command was forwarded, before it was applied: it may or may not take effect (a change of the members too) |
| `raft.change_not_permitted` | a change of the members while another is not committed, or before the leader has committed an entry of its term; nothing was done, ask again (see Members) |
| `raft.already_member` | `add_member` of a name that the group has with another uid (see Members) |
| `raft.closed` | the member ended |
| `raft.argument` | the members, the times or the address are wrong |
| `raft.unsupported_version` | the machine of this member supports a version lower than the one of the group, so the member ended instead of applying what it cannot read (see Machine versions) |
| `raft.corrupt` | what the storage holds cannot be (a uid file that is damaged, when the storage is opened, a vote for a stranger, a term below the log, a snapshot that is not the base of the log, a commit index past the log) |
| `raft.identity` | the lists in the storage of this member hold its name with other data than its uid (the record has another uid): this is not that member, so `Raft.start` did not start it |
| `raft.removed` | the storage says that the group removed this member: `Raft.start` did not start it and wrote nothing of its own |

An `apply` that crashes ends its member: a member cannot skip an entry that the others applied, and a machine that crashes does so on every member. Its callers get `raft.timeout`, later calls `raft.closed`, and `Raft.stop` gives the crash (kind `task.crashed`) once it has freed the address and the ticks. A member that ends by itself (its storage failed) loses the commands in its inbox in the same way.

## The core

The log and the messages follow the [Raft paper](https://raft.github.io/raft.pdf): the rules of section 5.3, the messages of its Figure 2 with their bytes, the elections (sections 5.2 and 5.4.1) and the replication of a leader that appends an entry of its term when it is elected, sends each follower what it lacks and commits an entry of its term once a majority has it on disk (section 5.4.2). A follower answers an AppendEntries only when what it vouches for is on its disk, and a leader writes to its own disk while it sends. A leader confirms its reads with a round of heartbeats: every AppendEntries carries the number of the round and the reply echoes it, so that a reply to a message sent before a read came never confirms it. A leader that finds a follower whose log differs goes back one entry for each reply; sending the term of the conflict, as etcd does, would skip a whole term at once, and waits for a user with long divergent logs. The core is tested with a simulator that loses, repeats, delays and cuts messages and crashes nodes, and that checks the safety rules of the paper after every step.

## Layout

`src/core/` is the pure part (the log, the messages, the chunks of a snapshot and `Core.step`: values in, values out, no task and no I/O), `src/shell/` is the member, the actor that carries out the effects of the core, and `src/adapters/` fills the ports (`Memnet`, `Memstore`, `Disk`, `Net`, the ticks). `src/conformance.agc` is the suite that every storage passes. `src/types.agc` and `src/ports.agc` are shared and `src/raft.agc` is the API. The shell and the adapters import the core and the ports, never each other, and `test/layout_test.agc` checks the direction of the imports.

## Not yet

The `join` call that waits to be a member, the leave of a member by itself, and many groups on a node; snapshots of a state larger than memory (they are read and sent whole). A member that starts again on an empty log is a new member that has lost what it promised, so restart one only on the storage it had. `cluster` has no TLS yet, so use a network that you trust.
