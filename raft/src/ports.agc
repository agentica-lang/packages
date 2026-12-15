## What the member needs from outside: the state machine of the user, the way to other members, the disk and the
## options of the group. A port is a record of functions that an adapter fills (`Memnet`, `Memstore`, `Disk` and `Net`)
## and a test replaces.

import Log from "core/log"
import Types from "types"

## What a node keeps across a crash: the term and the vote that `SaveVote` wrote, the log that `Persist` wrote (what
## the shell has made durable, not what it was asked to write), and the snapshot that it starts after, if any: then the
## log is based at the snapshot (`Log.based`), so it holds the entries after `snapshot.index`. `commit` is the last
## index that `save_commit` was given, or less (0 when it was never given), and `removed` its last flag: the member
## starts with the entries up to `commit` applied, and a storage that keeps neither says 0 and false. `uid` names the
## data of this storage, made when the storage is first opened on an empty place and the same for ever after: a member
## puts it in what it says to the others, and a member that is added to a group is told apart by it from one that had
## its name before. It is up to 64 bytes of letters, digits, `-`, `_` and `.` (`Raft.start` gives `raft.argument` for
## another). A storage that keeps none, or one that was filled by raft 0.2.0, says "" and its member is as it was: it
## is held by its name. A copy of the files of a member is the same data: do not run two members on it.
struct Saved
  term: Int
  voted_for: Optional[String]
  log: Log.Log
  snapshot: Optional[Types.Snapshot] = none
  commit: Int = 0
  removed: Bool = false
  uid: String = ""
end

## What `apply` gives: the next state and the reply of the command, the bytes that its caller gets.
struct Applied[S]
  state: S
  reply: Bytes
end

## The state machine of the user, the same on every member. `apply` must be deterministic (no clock, no random, no
## order of a map that the platform does not fix) and must not crash: members that disagree on a command diverge,
## and one that crashes stops (see `Member`). Commands and replies are bytes, as the log and the wire hold them, so
## the user chooses the codec (`Term.encode` for a type of the user, for instance).
##
## `version` is the newest version of the machine that this program supports (0 or more); it supports every version
## from 0 up to it. The group applies its commands under one version: a leader writes it in the log once every member
## supports it, it never goes down, and `apply` gets the one that the group has at the entry that it applies, so the
## entries before a change follow the old rules and those after it the new ones, on every member, and a rolling upgrade
## does not make them disagree. A member whose `version` is below the version of its snapshot or of the entry that it
## applies ends with `raft.unsupported_version`, as it cannot read what it would apply: start a member again on a
## program no older than the one that it ran.
##
## `snapshot(state, version)` gives the bytes of a state, in the layout of `version`, the one that the group has at the
## entry that the snapshot ends with (the layout of a newer program is not read by a member that is still on the old
## one), and `restore(bytes, machine_version)` the state of those bytes, with that same version, so the log can be cut: `restore`
## of `snapshot` of a state is a state that `apply` takes as it takes that one, on every member, whatever the order of a
## map or the version of the program that wrote it (a member of a newer version restores the snapshot of an older
## one). `snapshot` is called after `apply` of an entry, with the state at that entry, every `Config.snapshot_every`
## commands; `restore` when a leader sends a snapshot to a member that is behind, and at the start of a member whose
## storage has one. A `restore` that gives an error ends the member, as a crash of `apply` does.
##
## A command that a caller retries after `raft.timeout` or `raft.unknown` may be applied twice: the group has no
## client sessions, so a command that must not repeat carries an id of its own, and `apply` keeps the ids that it
## saw.
struct Machine[S]
  init: Fn[S]
  apply: Fn[S, Bytes, Int, Applied[S]]
  snapshot: Fn[S, Int, Bytes]
  restore: Fn[Bytes, Int, Result[S]]
  version: Int
end

## The way to the other members, as the address `me` of this one. `send` gives one message to a member, at most
## once: an error is a message that did not go, which Raft repeats by itself. An address that nobody listens at is
## `raft.closed` on `Memnet`; on `Net` a name that is not a peer gets a writer, and the message is lost and counted if
## nobody is there, so only a transport that is stopped is `raft.closed`. A frame over `max_bytes` is `raft.too_large`.
## `listen` registers the function that gets the messages that come to `me`, and errors when the address is taken; the
## function gives an error for a message that it dropped. `watch` gives the function that the
## transport calls with the name of a member each time the way to it comes up (a new link, on a network), so that a
## leader does not wait for its next heartbeat to reach a member that was away; a transport whose ways never go down
## has nothing to call. `close` stops the messages and frees what `listen` and `watch` took; it is called once the
## member is gone, and may be called again.
struct Transport
  me: String
  max_bytes: Int
  send: Fn[String, Bytes, Result[Void]]
  listen: Fn[Fn[Bytes, Result[Void]], Result[Void]]
  watch: Fn[Fn[String, Void], Void]
  close: Fn[Void]
end

## The disk of a member. `load` is what it holds after a crash. `save_vote` is durable when it returns, and the
## member carries out nothing that follows before. `write` cuts the log after an index when there is one and then
## appends the entries, as one atomic write, and calls `done` when it is durable: from `write` itself when the disk
## is fast (the memory store does), or from another task later. The entries must carry the indexes after the cut (or
## after the last entry when there is none), and a cut can be at most at the last entry, else `write` is
## `raft.argument` and nothing is done. A write with no entries and no cut is whole too: its `done` is called, once
## and in its turn. The writes are reported in the order they were made (`done` of an earlier write first), and a write
## that fails is an error of `write` and no `done`. A `done` that cannot reach the member because its inbox stayed full
## ends the member, which a stalled follower would otherwise wait on for ever. `failed` says that the disk broke after
## `write` had returned (a write or an fsync that gave an error): the reports that were not made never will be, and the
## member, which asks on each message, ends at once instead of waiting for them. `close` frees what the disk holds (a
## file, say) once the writes that it accepted are durable and reported; it may be called again, and a `write` or
## `save_vote` after it is `raft.closed`. The caller owns the storage until `start` returns ok: when `start` is an
## error the member never ran and the caller closes the storage itself; after an ok the member calls `close` once,
## when it is gone, however it ended, and a `done` that comes after is ignored. `Conformance` runs the cases that a
## storage must pass.
##
## `save_snapshot` makes a snapshot durable and then drops the entries up to its index, as one more write in the order
## of the writes: the `done` of a write made before it is called first, and a `write` after it carries the indexes
## that follow. Its `tail` says what to keep of the entries after the snapshot (`Tail.Keep`: the log has the entry at
## `snapshot.index`, so those after it stay; `Tail.Drop`: the snapshot replaces the log, whatever it held). A `Keep` of a
## log that ends below `snapshot.index` is `raft.argument` and nothing is done; the term of the entry is not checked (the
## caller has, and the log is based at the term of the snapshot). After a snapshot the log starts at its index
## plus one, and `load` gives the snapshot, with the entries after it in a log based at it. The storage may keep the
## entries below the snapshot a while, but never after it is durable and `done` was called, and no `load` gives them.
##
## `save_commit(index, removed)` gives the last index that the member knows to be committed, always at or below the
## last entry whose `done` was called (or the snapshot), and whether a committed change removed the member from the
## group (it was listed and no longer is: the fact is kept apart from the log, which a snapshot cuts). It has no `done`
## and no fsync of its own: the storage keeps the last pair that it was given, whatever it holds (the core never gives
## an index below an earlier one), may write it when it is cheap to (a disk does it at most
## once a second while it changes, and at `close`), and a `load` after a `close` gives the last pair it was given. A
## value that is behind is harmless (the member applies the entries again, and a member that was removed may not know it
## yet); one that is ahead of the log means that durable entries are gone, so `Raft.start` is `raft.corrupt` for it. A
## storage that keeps none gives `commit: 0` and `removed: false` and the member starts as one of raft 0.2.0 did, but it
## does not pass `Conformance`. A storage that keeps the pair before the entries it counts are durable cannot start
## after a crash that loses them (`raft.corrupt`). A call after `close` does nothing.
struct Storage
  load: Fn[Result[Saved]]
  save_vote: Fn[Int, Optional[String], Result[Void]]
  write: Fn[Optional[Int], List[Types.Entry], Fn[Void], Result[Void]]
  save_snapshot: Fn[Types.Snapshot, Types.Tail, Fn[Void], Result[Void]]
  save_commit: Fn[Int, Bool, Void]
  failed: Fn[Bool]
  close: Fn[Void]
end

## The clock of a member, which `Ticks` fills. `every_ms` is the period of a timer that gives the member its ticks,
## or none when a source gives them: then `join` gives the tick function of the member `name` to the source, `leave`
## takes it back and forgets what was on its way to the member, and `began` and `ended` count a message that is on its
## way to the member (see `Mailbox.counted?`), so that the source knows when the group is quiet. A clock of a timer
## counts nothing.
struct Clock
  every_ms: Optional[Int]
  join: Fn[String, Fn[Result[Void]], Void]
  leave: Fn[String, Void]
  began: Fn[String, Void]
  ended: Fn[String, Void]
end

## The members of a group and its times, which are in ticks: a follower that hears nothing for `election_min` to
## `election_max` ticks (drawn again each time) starts an election, and a leader sends a heartbeat every `heartbeat`
## ticks, which must be under `election_min`. When a member has applied `snapshot_every` commands since its last
## snapshot, it asks the machine for one and the storage drops the entries that it replaces, so the log stays near that
## size; a smaller number is more snapshots, and a member that is behind by more gets a snapshot instead of entries
## (see `Machine`). `members` has every member of the group, this one included. The group
## names the messages and bounds their size; it does not separate members on one network, which are known by their
## names, so members of two groups on one `Memnet` need different names. `seed` is for tests: with none the member
## draws fresh entropy on each start, as the contract of the core asks, and with a number its election timeouts
## repeat. A member holds at most `max_pending` commands and as many reads that wait for an answer (those of its
## callers, and those that followers forward to it); one more is refused with `raft.busy` and nothing is done.
##
## `join` is for a member that is added to a group later (`Raft.add_member`), never for one of the first members: its `members` are the
## ones to be reached, and it need not be in them. It starts with no members of its own, so it never campaigns and never
## makes a group, whatever `members` says (`Status.joined` is false), until a list of its log or snapshot has it by its
## uid. Keep `join` in the options of that member on every start, also after it is listed: without it the member is a
## voter of `members` while it waits (it leads a group of one only if `members` is just itself), and after it was added
## `members` must have it. With `join` on all the first members of a group, the group never forms (the start logs a
## warning). It needs a storage that
## keeps a uid (`raft.argument` for one that does not). With no `join` a member is one of the first members of its
## group, so `members` hold it.
struct Config
  members: List[String]
  group: String = "raft"
  election_min: Int = 10
  election_max: Int = 20
  heartbeat: Int = 2
  seed: Optional[Int] = none
  max_pending: Int = 1_024
  snapshot_every: Int = 4_096
  join: Bool = false
end
