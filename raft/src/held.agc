## What a member holds: the record that the actor threads through its steps, and the calls that wait for an answer.

import Actor from "std/actor"
import Core from "core"
import Ports from "ports"
import Ticks from "ticks"

# A forwarded call, or a read that waits for the state to reach its index, is given up after this many election
# timeouts (in ticks) without an answer.
FORWARD_TICKS = 5
BUSY_TEXT = "raft: too many calls wait for an answer"
LOST = "lost"

# `waiting` are the callers of the commands that the leader took, by the index of the entry, and `reads` those of its
# reads, by the id that the core was given. `parked` are the reads that wait for `applied` to reach their index, and
# `outbound` the calls that this follower handed to the leader, by the id that the leader answers with.
struct Held[S]
  machine: Ports.Machine[S]
  transport: Ports.Transport
  storage: Ports.Storage
  ticks: Ticks.Ticks
  group: String
  node: Core.Node
  state: S
  applied: Int
  next_id: Int
  max_pending: Int
  waiting: Map[Int, Caller[Bytes]]
  reads: Map[Int, Asked[S]]
  parked: List[Parked[S]]
  outbound: Map[Int, Outbound[S]]
  lost: ATS[String, Int]
end

# Who waits for an answer: a caller of this member, or a member that forwarded the call of its own caller, by its id.
enum Caller[T]
  Local(Actor.Reply[Result[T]])
  Remote(String, Int)
end

# A read that the core holds, whose caller is given up on at tick `until`.
struct Asked[S]
  caller: Caller[S]
  until: Int
end

struct Parked[S]
  index: Int
  reply: Actor.Reply[Result[S]]
  until: Int
end

enum Call[S]
  Command(Actor.Reply[Result[Bytes]])
  Query(Actor.Reply[Result[S]])
end

# A call that this follower forwarded to the leader `to` in term `term`, which it gives up on at tick `until`.
struct Outbound[S]
  to: String
  term: Int
  until: Int
  call: Call[S]
end
