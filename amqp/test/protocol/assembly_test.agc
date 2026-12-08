import Assembly from "../../src/protocol/assembly"
import Content from "../../src/protocol/content"
import Frames from "../../src/protocol/frames"
import Methods from "../../src/protocol/methods"
import Wire from "../../src/protocol/wire"

# The frames of the broker put together, through `Assembly.feed` only: what each kind of frame comes to, the order
# of a message, the frames that break the protocol with the reply code to tell, and the memory that the messages that
# wait may hold in all.
private

FRAME_MAX = 4_096
CHANNELS = 3
MAX_BODY = 1_000

def decoded(bytes: Bytes) -> Frames.Frame = Wire.decode(bytes, FRAME_MAX).unwrap!

def method_frame(channel: Int, method: Frames.Method) -> Frames.Frame
  decoded(Methods.frame(channel, method, FRAME_MAX).unwrap!)
end

def deliver(tag: Int) -> Frames.Method
  Frames.Method.BasicDeliver(
    Frames.Deliver(consumer_tag: "c", tag: tag, redelivered: false, exchange: "x", routing_key: "k"),
  )
end

def header_frame(channel: Int, size: Int) -> Frames.Frame
  decoded(Content.header_frame(channel, size, Content.Properties(), FRAME_MAX).unwrap!)
end

def body_frame(channel: Int, size: Int) -> Frames.Frame
  Frames.Frame(kind: Frames.FrameKind.Body, channel: channel, payload: filler(size))
end

def filler(size: Int) -> Bytes = ("a" * (size + 1)).bytes.slice(0, size)

def beat() -> Frames.Frame = Frames.Frame(kind: Frames.FrameKind.Heartbeat, channel: 0, payload: "".bytes)

def shown(heard: Assembly.Heard) -> String
  case heard.piece
    some(Assembly.Piece.Command(method)) -> "command #{method.name}"
    some(Assembly.Piece.ChannelMethod(id, method)) -> "method #{id} #{method.name}"
    some(Assembly.Piece.ChannelCommand(id, command)) ->
      "message #{id} #{command.method.name} #{command.content.body.size}"
    some(Assembly.Piece.Other(frame)) -> "other #{frame.kind.name} #{frame.channel}"
    none -> "nothing"
  end
end

# The pieces of the frames in order, with the state going from one to the next; an error is its kind and code.
def run(frames: List[Frames.Frame]) -> List[String]
  state = Assembly.new(MAX_BODY, CHANNELS)
  seen: List[String] = []
  for frame in frames
    case Assembly.feed(state, frame)
      ok(heard) ->
        seen = seen.push(shown(heard))
        state = heard.state
      error(e) ->
        seen = seen.push("#{e.kind} #{e.code}")
        break
    end
  end

  seen
end

def test_a_method_of_the_connection_or_of_a_channel_that_carries_no_message_is_told_at_once() -> Result[Void]
  frames = [
    method_frame(0, Frames.Method.ConnectionUnblocked),
    method_frame(2, Frames.Method.ChannelFlow(true)),
    beat(),
  ]

  Test.eq(run(frames), ["command ConnectionUnblocked", "method 2 ChannelFlow", "nothing"])
end

def test_a_message_is_told_once_whole_and_a_heartbeat_between_its_frames_is_nothing() -> Result[Void]
  frames = [
    method_frame(2, deliver(1)),
    header_frame(2, 150),
    beat(),
    body_frame(2, 100),
    beat(),
    body_frame(2, 50),
    method_frame(2, deliver(2)),
    header_frame(2, 0),
  ]

  Test.eq(
    run(frames),
    [
      "nothing", "nothing", "nothing", "nothing", "nothing", "message 2 BasicDeliver 150", "nothing",
      "message 2 BasicDeliver 0",
    ],
  )
end

def test_the_messages_of_two_channels_are_put_together_apart() -> Result[Void]
  frames = [
    method_frame(1, deliver(1)),
    method_frame(3, deliver(2)),
    header_frame(1, 10),
    header_frame(3, 20),
    body_frame(3, 20),
    body_frame(1, 10),
  ]

  Test.eq(run(frames).drop(4), ["message 3 BasicDeliver 20", "message 1 BasicDeliver 10"])
end

def test_a_header_or_a_body_with_no_method_before_it_is_for_the_session_to_judge() -> Result[Void]
  Test.eq(run([header_frame(2, 5), body_frame(0, 5)]), ["other Header 2", "other Body 0"])
end

def test_a_frame_that_breaks_the_protocol_is_the_error_with_the_code_to_tell() -> Result[Void]
  publish = Frames.Method.BasicPublish(Frames.Publication(exchange: "x", routing_key: "k", mandatory: false))
  garbled = Frames.Frame(kind: Frames.FrameKind.Method, channel: 0, payload: "abc".bytes)
  try Test.eq(run([method_frame(2, publish)]), ["amqp.protocol some(503)"])
  try Test.eq(run([method_frame(4, deliver(1))]), ["amqp.protocol some(504)"])
  try Test.eq(run([garbled]), ["amqp.protocol some(502)"])
  try Test.eq(run([method_frame(2, deliver(1)), method_frame(2, deliver(2))]).drop(1), ["amqp.protocol some(505)"])
  try Test.eq(
    run([method_frame(2, deliver(1)), header_frame(2, 5), header_frame(2, 5)]).drop(2),
    ["amqp.protocol some(505)"],
  )

  Test.eq(run([method_frame(2, deliver(1)), header_frame(2, MAX_BODY + 1)]).drop(1), ["amqp.protocol some(502)"])
end

# The memory of all the messages that wait is bounded by `max_body` together, not for each; the frame that completes a
# message costs its payload only, and a message that is whole leaves what it held.
def test_the_messages_that_wait_hold_at_most_max_body_in_all() -> Result[Void]
  two = [
    method_frame(1, deliver(1)),
    method_frame(3, deliver(2)),
    header_frame(1, 800),
    header_frame(3, 800),
    body_frame(1, 600),
    body_frame(3, 600),
  ]

  try Test.eq(run(two).last, "amqp.protocol some(502)")
  try Test.eq(run(two.take(5)).last, "nothing")

  # Each message is whole before the next: the same sizes are within the bound.
  apart = [
    method_frame(1, deliver(1)),
    header_frame(1, 800),
    body_frame(1, 800),
    method_frame(3, deliver(2)),
    header_frame(3, 800),
    body_frame(3, 800),
  ]

  Test.eq(run(apart).drop(2), ["message 1 BasicDeliver 800", "nothing", "nothing", "message 3 BasicDeliver 800"])
end

# What a message holds is replaced by what it holds now, not added to again at each frame.
def test_a_message_in_many_frames_within_max_body_is_whole() -> Result[Void]
  frames = [method_frame(1, deliver(1)), header_frame(1, 600)] + (1..5).map { |_| body_frame(1, 120) }
  Test.eq(run(frames).last, "message 1 BasicDeliver 600")
end

# A body frame costs at least `Content.PART_COST` whatever its size, so a peer cannot hold the memory with tiny frames.
def test_tiny_body_frames_count_by_their_cost() -> Result[Void]
  tiny = [method_frame(1, deliver(1)), header_frame(1, 100)] + (1..20).map { |_| body_frame(1, 1) }
  Test.eq(run(tiny).last, "amqp.protocol some(502)")
end
