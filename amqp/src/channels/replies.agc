## What the rules of the channels tell a caller, shared by the channels and the tracker of their confirms, so a tracker
## gives its answers as the channel gives them.

import Content from "../protocol/content"
import Frames from "../protocol/frames"

## What the broker said of a publish: it took the message, it refused it, or it could not route it (`mandatory`).
enum Outcome
  Acked
  Nacked
  Returned(Frames.Return)
end

## What a caller gets back: the channel it opened (its id and its serial), the method that answered, or the method that
## answered with its message (`get-ok`, with the id and the serial of its channel), or the consumer that started (the
## channel and the tag), or what the broker said of a publish, or of every publish of the channel `id`
## (`SettledAll(id, outcomes)`).
enum Reply
  Opened(Int, Int)
  Answered(Frames.Method)
  Got(Int, Int, Content.Command)
  Started(Int, Int, String)
  Settled(Outcome)
  SettledAll(Int, Map[Int, Outcome])
end

## An outcome for a caller.
struct Answer[W]
  to: W
  outcome: Result[Reply]
end

## A message for the consumer of the channel `id`: its `basic.deliver` and its content.
struct Delivered
  id: Int
  serial: Int
  deliver: Frames.Deliver
  content: Content.Content
end

## Why a consumer is over: we cancelled it and the broker answered, the broker cancelled it (its queue was deleted), or
## the channel or the connection ended with an error.
enum Reason
  Cancelled
  CancelledByBroker
  Failed(Error)
end

## A consumer of the channel `id` that is over.
struct Ended
  id: Int
  tag: String
  reason: Reason
end
