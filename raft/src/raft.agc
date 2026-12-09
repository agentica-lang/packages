## A replicated state machine on Raft: the same `Machine` runs on every member of a group, and a command that
## `command` acknowledges is not lost while a majority of the members is alive. One group, one member of it in this
## program:
## `start` takes the machine, the way to the other members (`Memnet` in one program), a disk (`Memstore`) and the
## ticks that make the clock (`manual` for a test, `Raft.Ticks.Every(ms)` for real time).
##
## Errors have a kind, a constant of `Raft` (`Raft.NOT_LEADER`, `Raft.TIMEOUT`, ...): tests assert the kind, never
## the text. The page of the package has the table.
##
## Not yet: the cluster network, and a disk that survives the program.

import Clock from "adapters/ticks"
import Ports from "ports"
import Member from "shell/member"
import Types from "types"

export Ports.Applied
export Ports.Config
export Ports.Machine
export Ports.Storage
export Ports.Transport
export Clock.Manual
export Clock.Ticks
export Clock.manual
export Types.Entry
export Types.Role
export Types.Status
export Types.ARGUMENT
export Types.BUSY
export Types.CLOSED
export Types.CORRUPT
export Types.NOT_LEADER
export Types.TIMEOUT
export Types.TOO_LARGE
export Types.UNKNOWN
export Member.Ref

## Starts this member of the group, as a follower, with what its storage holds. The members of the group are
## `config.members` and this one is the address of the transport. Start the members from the task that will stop
## them (the actor is its child).
def start[S](
  config: Ports.Config,
  machine: Ports.Machine[S],
  transport: Ports.Transport,
  storage: Ports.Storage,
  ticks: Clock.Ticks,
) -> Result[Member.Ref[S]]
  Member.start(config, machine, transport, storage, ticks)
end

## Gives a command, bytes that `apply` reads, to the group and waits until it is applied; the answer is what `apply`
## replied. On a follower that knows the leader the command goes to the leader (one hop) and the answer comes back;
## with no leader known it is `raft.not_leader`. A command that timed out may still be applied later, and one that
## the caller repeats may be applied twice.
def command[S](member: Member.Ref[S], bytes: Bytes, timeout_ms: Int = 5_000) -> Result[Bytes]
  Member.command(member, bytes, timeout_ms)
end

## A linearizable read: `read` applied to a state that has every command that was answered before the call. The
## leader confirms with a round of heartbeats that it still leads, and a follower asks the leader for the point to wait
## for in its own state. `raft.not_leader` when there is no leader or it changed on the way: ask again, a read has no
## effect.
def query[S, T](member: Member.Ref[S], read: Fn[S, T], timeout_ms: Int = 5_000) -> Result[T]
  Member.query(member, read, timeout_ms)
end

## Reads the state of this member with `read`, whatever the member is: the state may be behind the group.
def local_query[S, T](member: Member.Ref[S], read: Fn[S, T], timeout_ms: Int = 5_000) -> Result[T]
  Member.local_query(member, read, timeout_ms)
end

## The leader that this member knows, itself included, or none while there is no one.
def leader[S](member: Member.Ref[S], timeout_ms: Int = 5_000) -> Result[Optional[String]]
  Member.leader(member, timeout_ms)
end

## The role, term, leader, commit index and applied index of this member now, whatever the member is.
def status[S](member: Member.Ref[S], timeout_ms: Int = 5_000) -> Result[Types.Status]
  Member.status(member, timeout_ms)
end

## Stops the member and frees its address, its ticks and its callers: they get `raft.closed`.
def stop[S](member: Member.Ref[S], timeout_ms: Int = 5_000) -> Result[Void] = Member.stop(member, timeout_ms)
