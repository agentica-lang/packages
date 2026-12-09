## What a member holds: the record that the actor threads through its steps. The calls that wait for an answer are in
## `calls`, which knows nothing of the reply handles of the actor: those are here, by the token that `calls` gives.

import Actor from "std/actor"
import Ticks from "../adapters/ticks"
import Calls from "../core/calls"
import Core from "../core/core"
import Ports from "../ports"

LOST = "lost"

struct Held[S]
  machine: Ports.Machine[S]
  transport: Ports.Transport
  storage: Ports.Storage
  ticks: Ticks.Ticks
  group: String
  node: Core.Node
  state: S
  applied: Int
  calls: Calls.Calls
  commands: Map[Int, Actor.Reply[Result[Bytes]]]
  queries: Map[Int, Actor.Reply[Result[S]]]
  lost: ATS[String, Int]
end
