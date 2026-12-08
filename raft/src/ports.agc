## What the member needs from outside: the state machine of the user, the way to other members, the disk and the
## options of the group. A port is a record of functions that an adapter fills (`Memnet`, `Memstore`, and later the
## cluster and the disk) and a test replaces.

import Core from "core"
import Types from "types"

## What `apply` gives: the next state and the reply of the command, the bytes that its caller gets.
struct Applied[S]
  state: S
  reply: Bytes
end

## The state machine of the user, the same on every member. `apply` must be deterministic (no clock, no random, no
## order of a map that the platform does not fix) and must not crash: members that disagree on a command diverge, and
## one that crashes stops (see `Member`). Commands, replies and snapshots are bytes, as the log and the wire hold them,
## so the user chooses the codec (`Term.encode` for a type of the user, for instance).
##
## `encode` and `decode` turn the state into the bytes of a snapshot and back. Nothing calls them yet: they are here for
## the snapshots of a later phase, so that a machine does not change then.
struct Machine[S]
  init: Fn[S]
  apply: Fn[S, Bytes, Applied[S]]
  encode: Fn[S, Result[Bytes]]
  decode: Fn[Bytes, Result[S]]
end

## The way to the other members, as the address `me` of this one. `send` gives one message to a member, at most once:
## an error is a message that did not go (no such member, a full inbox, a frame over `max_bytes`), which Raft repeats
## by itself. `listen` registers the function that gets the messages that come to `me`, and errors when the address is
## taken; the function gives an error for a message that it dropped. `close` stops the messages.
struct Transport
  me: String
  max_bytes: Int
  send: Fn[String, Bytes, Result[Void]]
  listen: Fn[Fn[Bytes, Result[Void]], Result[Void]]
  close: Fn[Void]
end

## The disk of a member. `load` is what it holds after a crash. `save_vote` is durable when it returns, and the member
## carries out nothing that follows before. `write` cuts the log after an index when there is one and then appends the
## entries, as one atomic write, and calls `done` when it is durable: from `write` itself when the disk is fast, or from
## another task later. The writes are reported in the order they were made (`done` of an earlier write first), and a
## write that fails is an error of `write` and no `done`.
struct Storage
  load: Fn[Result[Core.Saved]]
  save_vote: Fn[Int, Optional[String], Result[Void]]
  write: Fn[Optional[Int], List[Types.Entry], Fn[Void], Result[Void]]
end

## The members of a group and its times, which are in ticks: a follower that hears nothing for `election_min` to
## `election_max` ticks (drawn again each time) starts an election, and a leader sends a heartbeat every `heartbeat`
## ticks, which must be under `election_min`. `members` has every member of the group, this one included, and the
## group names the messages, so that members of other groups on one network do not mix. `Ticks` says how long a tick is.
struct Config
  members: List[String]
  group: String = "raft"
  election_min: Int = 10
  election_max: Int = 20
  heartbeat: Int = 2
end
