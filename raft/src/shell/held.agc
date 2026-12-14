## What a member holds: the record that the actor threads through its steps. The calls that wait for an answer are in
## `calls`, which knows nothing of the reply handles of the actor: those are here, by the token that `calls` gives.

import Actor from "std/actor"
import Calls from "../core/calls"
import Core from "../core/core"
import Ports from "../ports"

LOST = "lost"
# The key of the table `Held.ended`, which holds the text of the error `raft.unsupported_version` that ended
# the member.
ENDED = "ended"

struct Held[S]
  machine: Ports.Machine[S]
  transport: Ports.Transport
  storage: Ports.Storage
  clock: Ports.Clock
  group: String
  node: Core.Node
  state: S
  applied: Int
  version: Int
  calls: Calls.Calls
  commands: Map[Int, Actor.Reply[Result[Bytes]]]
  queries: Map[Int, Actor.Reply[Result[S]]]
  lost: ATS[String, Int]
  ended: ATS[String, String]
end
