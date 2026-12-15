## A replicated state machine on Raft: the same `Machine` runs on every member of a group, and a command that `command`
## acknowledges is not lost while a majority of the members is alive. One group, one member of it in this program:
## `start` takes the machine, the way to the other members (`Memnet` in one program), a disk (`Memstore` or `Disk`) and
## the ticks that make the clock (`manual` for a test, `Raft.Ticks.Every(ms)` for real time).
##
## Errors have a kind, a constant of `Raft` (`Raft.NOT_LEADER`, `Raft.TIMEOUT`, ...): tests assert the kind, never
## the text. The page of the package has the table.
##
## The log survives the program on a `Disk` storage (`pkg/raft/disk`); `Memstore` keeps it in memory.

import Clock from "adapters/ticks"
import Ports from "ports"
import Shell from "shell/member"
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
export Types.Snapshot
export Types.Tail
export Types.EntryKind
export Types.Role
export Types.Status
export Types.Blocked
export Types.Member
export Types.Membership
export Types.Blocker
export Types.ALREADY_MEMBER
export Types.ARGUMENT
export Types.BUSY
export Types.CHANGE_NOT_PERMITTED
export Types.CLOSED
export Types.CORRUPT
export Types.NOT_LEADER
export Types.TIMEOUT
export Types.TOO_LARGE
export Types.UNKNOWN
export Types.REMOVED
export Types.IDENTITY
export Types.UNSUPPORTED_VERSION
export Shell.Ref
export Shell.add_member
export Shell.command
export Shell.leader
export Shell.local_query
export Shell.query
export Shell.remove_member
export Shell.status
export Shell.stop
export Shell.uid

## Starts this member of the group, as a follower, with what its storage holds. The members of the group are
## `config.members` and this one is the address of the transport (a member that is to join, `config.join`, need not be
## in them). A start is `raft.identity` when the lists in its own storage hold its name with other data than its uid. Start the members from the task that will stop
## them (the actor is its child). The storage is yours until this returns ok: on an error nothing was started and you
## close it; after an ok the member closes it when it is gone.
def start[S](
  config: Ports.Config,
  machine: Ports.Machine[S],
  transport: Ports.Transport,
  storage: Ports.Storage,
  ticks: Clock.Ticks,
) -> Result[Shell.Ref[S]]
  Shell.start(config, machine, transport, storage, Clock.clock(ticks))
end
