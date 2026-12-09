## The network of members in one program, for tests, examples and the first users of a group: each member has an
## address, and a message is handed to the member that listens at it, in the task that sends it. A message to an
## address that nobody listens at, or to a member whose inbox is full, is lost, as on a real network (Raft repeats
## what it needs). The network does not lose or delay messages by itself: the faults are the job of the simulator.

import Ports from "../ports"
import Types from "../types"
import Registry from "registry"

## The most that a frame of cluster can hold.
FRAME_BYTES = 1_048_572

## The members of the network, by address, and the most bytes of a message.
struct Net
  inboxes: Registry.Registry[Fn[Bytes, Result[Void]]]
  max_bytes: Int
end

def new(max_bytes: Int = FRAME_BYTES) -> Net = Net(inboxes: Registry.new(), max_bytes: max_bytes)

## The transport of the member at `me`: it takes the address when the member starts and leaves it when it stops.
def transport(net: Net, me: String) -> Ports.Transport
  Ports.Transport(
    me: me,
    max_bytes: net.max_bytes,
    send: ->(to: String, bytes: Bytes) { deliver(net, to, bytes) },
    listen: ->(inbox: Fn[Bytes, Result[Void]]) { claim(net, me, inbox) },
    watch: ->(_up: Fn[String, Void]) { nil },
    close: -> { Registry.delete(net.inboxes, me) },
  )
end

private

def claim(net: Net, me: String, inbox: Fn[Bytes, Result[Void]]) -> Result[Void]
  if Registry.put_new(net.inboxes, me, inbox)
    ok()
  else
    error("raft: the address #{me} is taken", kind: Types.ARGUMENT)
  end
end

def deliver(net: Net, to: String, bytes: Bytes) -> Result[Void]
  if bytes.size > net.max_bytes
    return error("raft: #{bytes.size} bytes are over the limit of #{net.max_bytes}", kind: Types.TOO_LARGE)
  end

  case Registry.get(net.inboxes, to)
    some(inbox) -> inbox.call(bytes)
    none -> error("raft: nobody listens at #{to}", kind: Types.CLOSED)
  end
end
