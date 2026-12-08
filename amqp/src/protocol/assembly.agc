## The frames of the broker, put together into what the connection is told. A frame of channel 0 is a method of the
## connection; on another channel a method that carries a message waits for its header and its bodies and is told once
## the message is whole, and any other method is told at once. A heartbeat is nothing, also in the middle of a message.
## A header or a body with no method before it is `Other`: the session decides what it means.
##
## What breaks the protocol is an error with the reply code to tell the broker. The memory of the messages that wait is
## bounded: all of them together hold at most `max_body` bytes (the cost of a body frame is at least
## `Content.PART_COST`, so tiny frames count too).

import Content from "content"
import Errors from "../errors"
import Failure from "failure"
import Frames from "frames"
import Methods from "methods"

## What a frame came to for the connection.
enum Piece
  Command(Frames.Method)
  ChannelMethod(Int, Frames.Method)
  ChannelCommand(Int, Content.Command)
  Other(Frames.Frame)
end

## The messages that are being put together: the methods that wait for their message by channel, and the memory that
## their body frames hold together. A message is bounded by `max_body`, and so are all of them at once; `channels` is
## the highest id of a channel that can be open.
struct State
  private

  max_body: Int
  channels: Int
  pending: Map[Int, Content.Pending]
  held: Int
end

## What a frame came to: the piece that it makes, if any, and the state after it.
struct Heard
  piece: Optional[Piece]
  state: State
end

## No message waits.
def new(max_body: Int, channels: Int) -> State = State(max_body: max_body, channels: channels, pending: {}, held: 0)

## The next frame of the broker. A message is accepted only where the session would take it, before any of its bytes are
## held: `basic.publish` is not for a client, and a channel above the limit cannot be open. A frame on a channel whose
## message waits is a part of it, and a method there is out of turn.
def feed(state: State, frame: Frames.Frame) -> Result[Heard]
  return ok(Heard(piece: none, state: state)) if frame.kind == Frames.FrameKind.Heartbeat

  if frame.channel != 0 and state.pending.has_key?(frame.channel)
    return continued(frame, state.pending.get(frame.channel).unwrap!, state)
  end

  case frame.kind
    Frames.FrameKind.Method if frame.channel == 0 ->
      method = try Failure.coded(Methods.decode(frame.payload), Failure.SYNTAX_ERROR)
      ok(Heard(piece: some(Piece.Command(method)), state: state))
    Frames.FrameKind.Method ->
      begun(frame, try Failure.coded(Methods.decode(frame.payload), Failure.SYNTAX_ERROR), state)
    _ -> ok(Heard(piece: some(Piece.Other(frame)), state: state))
  end
end

private

# A method on a channel: it waits for its message, or it is the piece.
def begun(frame: Frames.Frame, method: Frames.Method, state: State) -> Result[Heard]
  if not Content.carries?(method)
    return ok(Heard(piece: some(Piece.ChannelMethod(frame.channel, method)), state: state))
  end

  case method
    Frames.Method.BasicPublish(_) ->
      return Errors.breach("the broker sent a basic.publish, which only a client sends", Failure.COMMAND_INVALID)
    _ -> nil
  end

  if frame.channel > state.channels
    return Errors.breach("a message arrives on channel #{frame.channel}, which cannot be open", Failure.CHANNEL_ERROR)
  end

  waiting = state.pending.put(frame.channel, Content.begin(method))
  ok(Heard(piece: none, state: state.with(pending: waiting)))
end

# A frame of the message of its channel. The memory held in all channels never passes `max_body`: it is counted as the
# cost of the body frames that wait (`Content.part_cost`, at least `PART_COST` for each, so tiny frames count too).
# What this message holds is replaced by what it holds now, and a message that is whole leaves what is held. The frame
# that completes a message costs its payload only, since the parts are joined at once and given back: a message within
# `max_body` is not refused for the shape of its last frame.
def continued(frame: Frames.Frame, pending: Content.Pending, state: State) -> Result[Heard]
  case try Failure.coded(Content.feed(pending, frame, state.max_body), Failure.SYNTAX_ERROR)
    Content.Progress.Waiting(next) -> held(frame, next.cost, some(next), none, state)
    Content.Progress.Complete(command) ->
      piece = Piece.ChannelCommand(frame.channel, command)
      held(frame, pending.cost + last_cost(frame), none, some(piece), state)
  end
end

def last_cost(frame: Frames.Frame) -> Int
  return 0 if frame.kind != Frames.FrameKind.Body

  frame.payload.size
end

def held(
  frame: Frames.Frame,
  size: Int,
  next: Optional[Content.Pending],
  piece: Optional[Piece],
  state: State,
) -> Result[Heard]
  before = state.pending.get(frame.channel).map { |pending| pending.cost }.unwrap_or(0)
  total = state.held - before + size
  if total > state.max_body
    return Errors.breach(
      "the messages of the broker hold #{total} bytes, over the limit of #{state.max_body}",
      Failure.SYNTAX_ERROR,
    )
  end

  case next
    some(pending) ->
      ok(Heard(piece: none, state: state.with(pending: state.pending.put(frame.channel, pending), held: total)))
    none ->
      ok(
        Heard(
          piece: piece,
          state: state.with(pending: state.pending.delete(frame.channel), held: state.held - before),
        ),
      )
  end
end
