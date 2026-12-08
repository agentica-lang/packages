## A `Reply` for the tests of the data that holds one. `Actor.reply` is not under test here, and a `Reply` cannot be made
## by hand: `Actor.send` makes it, into the message of a channel that no actor serves.

import Actor from "std/actor"
import Jobs from "../src/jobs"

enum Probe
  Fetched(Actor.Reply[Result[List[Jobs.Lease]]])
end

def fetch_reply() -> Actor.Reply[Result[List[Jobs.Lease]]]
  inbox: Channel[Probe] = Channel.new(1)
  _ = Actor.send(inbox.address) do |reply| Probe.Fetched(reply) end
  case inbox.recv(0).unwrap!
    Probe.Fetched(reply) -> reply
  end
end
