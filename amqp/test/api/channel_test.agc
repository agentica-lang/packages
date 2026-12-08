import Amqp from "../../src/amqp"
import Broker from "../support/broker"
import Content from "../../src/protocol/content"
import Hex from "../support/hex"
import Frames from "../../src/protocol/frames"

struct Violation
  name: String
  step: Broker.Step
  code: Int
end

# The calls on channels against the broker of the tests (broker.agc). The rules of the channels are proven in
# channels_test.agc and the bytes of the methods in methods_test.agc; these tests prove the session: what is written,
# who is answered, and that no task is left whatever ends first (a call, a channel, the connection, the owner).
private

CLOSE_ANSWER_MS = 2_000
QUICK_MS = 1_500
ANSWERED_MS = 250

struct Timed
  outcome: String
  ms: Int
  ended_at: Int
end

struct Staggered
  chan: Amqp.Chan
  delay_ms: Int
end

def connect(setup: Broker.Setup, options: Amqp.Options = Amqp.Options()) -> Result[Amqp.Connection]
  Amqp.connect(setup.url, options)
end

def outcome[T](result: Result[T]) -> String
  case result
    ok(_) -> "ok"
    error(e) -> "#{e.kind} #{e.code}"
  end
end

# The cause of an error, as its kind and code.
def cause_of[T](result: Result[T]) -> String
  case result
    ok(_) -> "ok"
    error(e) -> e.cause.map { |cause| "#{cause.kind} #{cause.code}" }.unwrap_or("none")
  end
end

def broker_close(code: Int) -> Frames.Method
  Frames.Method.ChannelClose(Frames.Close(code: code, text: "NOT_FOUND - no queue 'q'", class_id: 50, method_id: 10))
end

# The methods after the opening, up to the close of the connection.
def after_opening(played: Broker.Played) -> List[Frames.Method] = Broker.methods(played).drop(3)

def declared() -> Frames.QueueSpec
  Frames.QueueSpec(queue: "q", passive: false, durable: true, exclusive: false, auto_delete: false, arguments: {})
end

def test_every_call_sends_its_method_and_gives_the_answer_of_the_broker() -> Result[Void]
  setup = Broker.begin(Broker.opening() + [Broker.Step.Answer(10), Broker.Step.AnswerClose(CLOSE_ANSWER_MS)])
  connection = try connect(setup)
  chan = try Amqp.open(connection)
  try Amqp.declare_exchange(
    chan,
    "ex",
    "topic",
    durable: true,
    arguments: {"alternate-exchange": Frames.Value.Text("ae")},
  )

  named = try Amqp.declare_queue(chan, "", exclusive: true, auto_delete: true)
  try Test.eq(named, Frames.QueueState(name: "amq.gen-test", messages: 5, consumers: 1))
  checked = try Amqp.declare_queue(chan, "q", passive: true)
  try Test.eq(checked.name, "q")
  try Test.eq(try Amqp.purge(chan, "q"), 3)
  try Amqp.bind(chan, "q", "ex", "key", arguments: {"x-match": Frames.Value.Text("all")})
  try Amqp.unbind(chan, "q", "ex", "key")
  try Test.eq(try Amqp.delete_queue(chan, "q", if_unused: true), 2)
  try Amqp.delete_exchange(chan, "ex", if_unused: true)
  try Amqp.close_channel(chan)
  try Amqp.close(connection)
  played = try Broker.finish(setup)
  methods = after_opening(played)
  try Test.eq(methods[0], Frames.Method.ChannelOpen)
  try Test.eq(
    methods[1],
    Frames.Method.ExchangeDeclare(
      Frames.ExchangeSpec(
        exchange: "ex",
        kind: "topic",
        passive: false,
        durable: true,
        auto_delete: false,
        internal: false,
        arguments: {"alternate-exchange": Frames.Value.Text("ae")},
      ),
    ),
  )

  try Test.eq(
    methods[2],
    Frames.Method.QueueDeclare(
      Frames.QueueSpec(queue: "", passive: false, durable: false, exclusive: true, auto_delete: true, arguments: {}),
    ),
  )

  try Test.eq(methods[3], Frames.Method.QueueDeclare(declared().with(passive: true, durable: false)))
  try Test.eq(methods[4], Frames.Method.QueuePurge("q"))
  binding = Frames.Binding(queue: "q", exchange: "ex", routing_key: "key", arguments: {})
  try Test.eq(methods[5], Frames.Method.QueueBind(binding.with(arguments: {"x-match": Frames.Value.Text("all")})))
  try Test.eq(methods[6], Frames.Method.QueueUnbind(binding))
  try Test.eq(methods[7], Frames.Method.QueueDelete(Frames.QueueRemoval(queue: "q", if_unused: true, if_empty: false)))
  try Test.eq(methods[8], Frames.Method.ExchangeDelete(Frames.ExchangeRemoval(exchange: "ex", if_unused: true)))
  Test.eq(methods[9], Frames.Method.ChannelClose(Frames.Close(code: 200, text: "Goodbye", class_id: 0, method_id: 0)))
end

def test_a_request_that_cannot_be_written_fails_before_anything_is_sent() -> Result[Void]
  setup = Broker.begin(Broker.opening() + [Broker.Step.Answer(1), Broker.Step.AnswerClose(CLOSE_ANSWER_MS)])
  connection = try connect(setup, Amqp.Options(frame_max: Frames.MIN_FRAME_MAX))
  chan = try Amqp.open(connection)
  try Test.eq(outcome(Amqp.declare_queue(chan, "x" * 256)), "amqp.argument none")
  try Test.eq(outcome(Amqp.declare_queue(chan, "", passive: true)), "amqp.argument none")
  big = {"x": Frames.Value.Text("y" * 5_000)}
  try Test.eq(outcome(Amqp.declare_queue(chan, "q", arguments: big)), "amqp.too_large none")
  try Amqp.close(connection)
  played = try Broker.finish(setup)
  Test.eq(
    Broker.sent(played),
    ["0 ConnectionStartOk", "0 ConnectionTuneOk", "0 ConnectionOpen", "1 ChannelOpen", "0 ConnectionClose"],
  )
end

# 404 on a channel closes that channel only: its calls fail with the code of the broker, then with
# `amqp.closed.channel` and the error as the cause; the other channel and the connection go on, and the id is free
# again.
def test_a_channel_error_of_the_broker_closes_only_that_channel() -> Result[Void]
  steps = (
    Broker.opening() +
    [
      Broker.Step.Answer(2),
      Broker.Step.Read(CLOSE_ANSWER_MS),
      Broker.Step.SendMethodOn(1, broker_close(404)),
      Broker.Step.Read(CLOSE_ANSWER_MS),
      Broker.Step.Answer(2),
      Broker.Step.AnswerClose(CLOSE_ANSWER_MS),
    ]
  )

  setup = Broker.begin(steps)
  connection = try connect(setup)
  first = try Amqp.open(connection)
  second = try Amqp.open(connection)
  missing = Amqp.declare_queue(first, "q", passive: true)
  try Test.eq(outcome(missing), "amqp.closed.not_found some(404)")
  try Test.eq(outcome(Amqp.purge(first, "q")), "amqp.closed.channel some(404)")
  try Test.eq(cause_of(Amqp.purge(first, "q")), "amqp.closed.not_found some(404)")
  try Test.assert(missing.message.include?("NOT_FOUND"), "the error does not say what the broker said")
  try Test.eq(outcome(Amqp.declare_queue(second, "other")), "ok")
  # A channel that the broker closed has nothing to close, and the connection is alive.
  try Amqp.close_channel(first)
  try Test.assert(connection.notices.empty?, "the connection ended")
  _ = try Amqp.open(connection)
  # The id is another channel's now, and the old handle does not reach it: it only says that its channel is closed.
  try Test.eq(outcome(Amqp.purge(first, "q")), "amqp.closed.channel none")
  try Amqp.close(connection)
  played = try Broker.finish(setup)
  try Test.eq(
    Broker.sent(played).drop(3),
    [
      "1 ChannelOpen",
      "2 ChannelOpen",
      "1 QueueDeclare",
      "1 ChannelCloseOk",
      "2 QueueDeclare",
      "1 ChannelOpen",
      "0 ConnectionClose",
    ],
  )

  ok()
end

# `channel_max` bounds the ids; an id is free once the broker has answered the close, and the handle of the old
# channel does not reach the new one.
def test_no_free_channel_id_is_a_limit_and_a_closed_id_is_used_again() -> Result[Void]
  steps = Broker.opening() + [Broker.Step.Answer(5), Broker.Step.AnswerClose(CLOSE_ANSWER_MS)]
  setup = Broker.begin(steps)
  connection = try connect(setup, Amqp.Options(channel_max: 2))
  first = try Amqp.open(connection)
  _ = try Amqp.open(connection)
  try Test.eq(outcome(Amqp.open(connection)), "amqp.limit none")
  try Amqp.close_channel(first)
  again = try Amqp.open(connection)
  try Test.eq(outcome(Amqp.purge(first, "q")), "amqp.closed.channel none")
  try Test.eq(outcome(Amqp.purge(again, "q")), "ok")
  try Amqp.close(connection)
  played = try Broker.finish(setup)
  Test.eq(
    Broker.sent(played).drop(3),
    ["1 ChannelOpen", "2 ChannelOpen", "1 ChannelClose", "1 ChannelOpen", "1 QueuePurge", "0 ConnectionClose"],
  )
end

# Many tasks, one channel each, at once: the ids are all different and each channel is answered in its own order.
def test_many_tasks_work_on_many_channels_at_once() -> Result[Void]
  count = 150
  frames = count * 4
  setup = Broker.begin(Broker.opening() + [Broker.Step.Answer(frames), Broker.Step.AnswerClose(CLOSE_ANSWER_MS)])
  connection = try connect(setup)
  names = (1..count).map { |n| "queue-#{n}" }
  results = Task.map(names, count, 20_000, ->(name: String) { use_channel(connection, name) })
  try Test.eq(results.count { |result| result.ok? }, count)
  try Amqp.close(connection)
  played = try Broker.finish(setup)
  opened = Broker.sent(played).select { |text| text.end_with?("ChannelOpen") }
  try Test.eq(opened.size, count)
  Test.eq(opened.uniq.size, count)
end

# The broker reads nothing for a while, so the frames of the calls wait for the writer: 300 frames of 100 KB are more
# than the socket takes, and more than the 64 frames that the outbox held before the channels (the test fails with an
# outbox of 64). They wait, and the connection does not end.
def test_calls_that_wait_for_a_slow_writer_do_not_end_the_connection() -> Result[Void]
  count = 300
  steps = (
    Broker.opening() +
    [
      Broker.Step.Answer(count),
      Broker.Step.Sleep(1_500),
      Broker.Step.Answer(count),
      Broker.Step.AnswerClose(CLOSE_ANSWER_MS),
    ]
  )

  setup = Broker.begin(steps)
  connection = try connect(setup)
  channels = (1..count).map { |_| Amqp.open(connection).unwrap! }
  results = Task.map(channels, count, 20_000, &declare_big)

  try Test.eq(results.count { |result| result.ok? }, count)
  try Test.assert(connection.notices.empty?, "the connection ended")
  try Amqp.close(connection)
  _ = try Broker.finish(setup)
  ok()
end

def declare_big(chan: Amqp.Chan) -> Result[Void]
  _ = try Amqp.declare_queue(chan, "q", arguments: {"x": Frames.Value.Text("y" * 100_000)})
  ok()
end

def use_channel(connection: Amqp.Connection, name: String) -> Result[Void]
  chan = try Amqp.open(connection)
  state = try Amqp.declare_queue(chan, name)
  try Test.eq(state.name, name)
  _ = try Amqp.purge(chan, name)
  Amqp.close_channel(chan)
end

# A call that the broker never answers, started in a task of its own, with the time it took.
def wait_on(chan: Amqp.Chan) -> Task[Timed]
  Task.spawn do
    began = Time.monotonic_ms()
    result = Amqp.declare_queue(chan, "q")
    Timed(outcome: outcome(result), ms: Time.monotonic_ms() - began, ended_at: Time.monotonic_ms())
  end
end

def settled(task: Task[Timed], most_ms: Int) -> Result[Timed]
  case Task.await(task, most_ms)
    Await.Done(timed) -> ok(timed)
    Await.TimedOut -> error("the call did not end in #{most_ms} ms")
  end
end

def test_a_close_of_the_connection_ends_the_calls_that_wait_at_once() -> Result[Void]
  steps = Broker.opening() + [Broker.Step.Answer(1), Broker.Step.AnswerClose(CLOSE_ANSWER_MS), Broker.Step.Eof(1_000)]
  setup = Broker.begin(steps)
  connection = try connect(setup)
  chan = try Amqp.open(connection)
  call = wait_on(chan)
  # Early in the first 200 ms of the call, so that a watch by the caller would come about 180 ms after the close.
  Task.sleep(20)
  try Amqp.close(connection)
  closed_at = Time.monotonic_ms()
  timed = try settled(call, QUICK_MS)
  try Test.eq(timed.outcome, "amqp.closed.connection none")
  # The session answers it when the close begins, not a watch of the caller after the end.
  try Test.assert(
    timed.ended_at - closed_at < ANSWERED_MS,
    "the call ended #{timed.ended_at - closed_at} ms after the close",
  )

  # Later calls fail at once too, and a close of the channel has nothing to do.
  try Test.eq(outcome(Amqp.purge(chan, "q")), "amqp.closed.connection none")
  try Test.eq(outcome(Amqp.open(connection)), "amqp.closed.connection none")
  try Amqp.close_channel(chan)
  _ = try Broker.finish(setup)
  ok()
end

def test_a_close_of_the_connection_by_the_broker_ends_the_calls_with_its_reply_code() -> Result[Void]
  forced = Frames.Close(code: 320, text: "CONNECTION_FORCED - shutdown", class_id: 0, method_id: 0)
  steps = (
    Broker.opening() +
    [
      Broker.Step.Answer(1),
      Broker.Step.Read(CLOSE_ANSWER_MS),
      Broker.Step.SendMethod(Frames.Method.ConnectionClose(forced)),
      Broker.Step.Read(CLOSE_ANSWER_MS),
      Broker.Step.Eof(1_000),
    ]
  )

  setup = Broker.begin(steps)
  connection = try connect(setup)
  chan = try Amqp.open(connection)
  timed = try settled(wait_on(chan), QUICK_MS)
  try Test.eq(timed.outcome, "amqp.closed.connection some(320)")
  # The session answers it: a caller that looks for the end by itself does it every 200 ms.
  try Test.assert(timed.ms < ANSWERED_MS, "the call waited #{timed.ms} ms: the session did not answer it")
  case try connection.notices.recv(QUICK_MS)
    Amqp.Notice.Closed(e) -> try Test.eq(e.code, some(320))
    _ -> return error("the first notice is not Closed")
  end

  try Test.eq(outcome(Amqp.declare_exchange(chan, "ex", "fanout")), "amqp.closed.connection some(320)")
  _ = try Broker.finish(setup)
  ok()
end

# The session is a child of the task that connected: when that task ends, a call that waits is answered by the end, not
# by its own timeout of 30 seconds.
def test_the_end_of_the_owner_ends_the_calls_that_wait() -> Result[Void]
  setup = Broker.begin(
    Broker.opening() + [Broker.Step.Answer(1), Broker.Step.Read(CLOSE_ANSWER_MS), Broker.Step.Eof(3_000)],
  )

  handles: Channel[Amqp.Chan] = Channel.new(1)
  owner = Task.spawn do
    connection = Amqp.connect(setup.url).unwrap!
    _ = handles.send(Amqp.open(connection).unwrap!, 1_000)
    Task.sleep(60_000)
  end

  chan = try handles.recv(QUICK_MS)
  call = wait_on(chan)
  Task.sleep(150)
  Task.cancel(owner)
  timed = try settled(call, QUICK_MS)
  try Test.eq(timed.outcome, "amqp.closed.connection none")
  try Test.assert(timed.ms < QUICK_MS, "the call waited #{timed.ms} ms for an owner that ended")
  try Test.eq(outcome(Amqp.purge(chan, "q")), "amqp.closed.connection none")
  played = try Broker.finish(setup)
  Test.eq(played.eof, true)
end

# A call that times out stays in flight: the late answer is taken, and a call that was waiting behind it goes then.
def test_a_call_that_times_out_leaves_the_channel_able_to_take_its_late_answer() -> Result[Void]
  steps = (
    Broker.opening() +
    [
      Broker.Step.Answer(1),
      Broker.Step.Read(CLOSE_ANSWER_MS),
      Broker.Step.Sleep(600),
      Broker.Step.SendMethodOn(
        1,
        Frames.Method.QueueDeclareOk(Frames.QueueState(name: "late", messages: 0, consumers: 0)),
      ),
      Broker.Step.Answer(1),
      Broker.Step.AnswerClose(CLOSE_ANSWER_MS),
    ]
  )

  setup = Broker.begin(steps)
  connection = try connect(setup, Amqp.Options(rpc_timeout_ms: 400))
  chan = try Amqp.open(connection)
  try Test.eq(outcome(Amqp.declare_queue(chan, "slow")), "amqp.timeout none")
  # It goes behind the call that the broker has not answered, and it is written when the late answer is in.
  try Test.eq(outcome(Amqp.declare_queue(chan, "next")), "ok")
  try Test.assert(connection.notices.empty?, "the late answer ended the connection")
  try Amqp.close(connection)
  played = try Broker.finish(setup)
  Test.eq(Broker.sent(played).drop(4), ["1 QueueDeclare", "1 QueueDeclare", "0 ConnectionClose"])
end

# A caller that gave up on `open` does not leave the channel open at the broker, and its id is not lost.
def test_a_channel_that_opens_after_its_caller_gave_up_is_closed() -> Result[Void]
  steps = (
    Broker.opening() +
    [
      Broker.Step.Read(CLOSE_ANSWER_MS),
      Broker.Step.Sleep(600),
      Broker.Step.SendMethodOn(1, Frames.Method.ChannelOpenOk),
      Broker.Step.Answer(3),
      Broker.Step.AnswerClose(CLOSE_ANSWER_MS),
    ]
  )

  setup = Broker.begin(steps)
  connection = try connect(setup, Amqp.Options(rpc_timeout_ms: 300))
  try Test.eq(outcome(Amqp.open(connection)), "amqp.timeout none")
  Task.sleep(800)
  chan = try Amqp.open(connection)
  try Amqp.close_channel(chan)
  try Amqp.close(connection)
  played = try Broker.finish(setup)
  Test.eq(
    Broker.sent(played).drop(3),
    ["1 ChannelOpen", "1 ChannelClose", "1 ChannelOpen", "1 ChannelClose", "0 ConnectionClose"],
  )
end

# A caller that is cancelled while it waits takes nothing with it: the answer that comes is dropped and the next call
# on the channel goes.
def test_a_cancelled_caller_leaves_the_channel_and_the_connection_working() -> Result[Void]
  steps = (
    Broker.opening() +
    [
      Broker.Step.Answer(1),
      Broker.Step.Read(CLOSE_ANSWER_MS),
      Broker.Step.Sleep(400),
      Broker.Step.SendMethodOn(
        1,
        Frames.Method.QueueDeclareOk(Frames.QueueState(name: "q", messages: 0, consumers: 0)),
      ),
      Broker.Step.Answer(1),
      Broker.Step.AnswerClose(CLOSE_ANSWER_MS),
    ]
  )

  setup = Broker.begin(steps)
  connection = try connect(setup)
  chan = try Amqp.open(connection)
  call = wait_on(chan)
  Task.sleep(150)
  Task.cancel(call)
  try Test.eq(outcome(Amqp.declare_queue(chan, "next")), "ok")
  try Amqp.close(connection)
  played = try Broker.finish(setup)
  Test.eq(Broker.sent(played).drop(4), ["1 QueueDeclare", "1 QueueDeclare", "0 ConnectionClose"])
end

# The calls that wait on a channel that we close fail with `amqp.closed.channel`, and `channel.flow` is answered.
def test_closing_a_channel_fails_its_waiting_calls_and_a_close_of_the_broker_may_cross_it() -> Result[Void]
  steps = (
    Broker.opening() +
    [
      Broker.Step.Answer(1),
      Broker.Step.SendMethodOn(1, Frames.Method.ChannelFlow(false)),
      Broker.Step.Read(CLOSE_ANSWER_MS),
      Broker.Step.Read(CLOSE_ANSWER_MS),
      Broker.Step.Read(CLOSE_ANSWER_MS),
      Broker.Step.SendMethodOn(1, broker_close(404)),
      Broker.Step.Read(CLOSE_ANSWER_MS),
      Broker.Step.AnswerClose(CLOSE_ANSWER_MS),
    ]
  )

  setup = Broker.begin(steps)
  connection = try connect(setup)
  chan = try Amqp.open(connection)
  # The answer to the flow is written before the first call.
  Task.sleep(150)
  call = wait_on(chan)
  behind = wait_on(chan)
  Task.sleep(250)
  try Amqp.close_channel(chan)
  try Test.eq((try settled(call, QUICK_MS)).outcome, "amqp.closed.channel none")
  try Test.eq((try settled(behind, QUICK_MS)).outcome, "amqp.closed.channel none")
  try Test.eq(outcome(Amqp.purge(chan, "q")), "amqp.closed.channel none")
  try Amqp.close(connection)
  played = try Broker.finish(setup)
  try Test.eq(
    Broker.sent(played).drop(3),
    ["1 ChannelOpen", "1 ChannelFlowOk", "1 QueueDeclare", "1 ChannelClose", "1 ChannelCloseOk", "0 ConnectionClose"],
  )

  try Test.eq(Broker.methods(played)[4], Frames.Method.ChannelFlowOk(false))
  ok()
end

# What breaks the protocol on a channel ends the connection: the broker is told with the reply code, the call that
# waits is answered, and the owner gets the notice.
def test_what_the_broker_breaks_on_a_channel_is_told_to_it_and_ends_the_connection() -> Result[Void]
  cases = [
    Violation(
      name: "method on a channel never opened",
      step: Broker.Step.SendMethodOn(5, Frames.Method.QueueBindOk),
      code: 504,
    ),
    Violation(
      name: "answer to a call that was not made",
      step: Broker.Step.SendMethodOn(1, Frames.Method.QueueBindOk),
      code: 503,
    ),
    Violation(
      name: "a basic.ack that no call asked for",
      step: Broker.Step.SendMethodOn(1, Frames.Method.BasicAck(Frames.Ack(tag: 1, multiple: false))),
      code: 503,
    ),
    Violation(
      name: "a basic.return with its message that no call asked for",
      step: Broker.command(
        1,
        Frames.Method.BasicReturn(Frames.Return(code: 312, text: "NO_ROUTE", exchange: "", routing_key: "q")),
        Content.Content(body: "x".bytes, properties: Content.Properties()),
      ),
      code: 503,
    ),
    Violation(
      name: "a basic.deliver with its message for a consumer that nobody started",
      step: Broker.command(
        1,
        Frames.Method.BasicDeliver(
          Frames.Deliver(consumer_tag: "c", tag: 1, redelivered: false, exchange: "", routing_key: "q"),
        ),
        Content.Content(body: "x".bytes, properties: Content.Properties()),
      ),
      code: 503,
    ),
    Violation(
      name: "a basic.publish from the broker",
      step: Broker.Step.SendMethodOn(
        1,
        Frames.Method.BasicPublish(Frames.Publication(exchange: "", routing_key: "q", mandatory: false)),
      ),
      code: 503,
    ),
    Violation(
      name: "a get-ok with its message when no get was made",
      step: Broker.command(
        1,
        Frames.Method.BasicGetOk(
          Frames.GetOk(tag: 1, redelivered: false, exchange: "", routing_key: "q", messages: 0),
        ),
        Content.Content(body: "x".bytes, properties: Content.Properties()),
      ),
      code: 503,
    ),
    Violation(
      name: "header on a channel that is open",
      step: Broker.Step.Send(Hex.bytes_of("02 0001 00000000 ce")),
      code: 505,
    ),
    Violation(
      name: "header on a channel that is not open",
      step: Broker.Step.Send(Hex.bytes_of("02 0005 00000000 ce")),
      code: 504,
    ),
    Violation(
      name: "method that is cut",
      step: Broker.Step.Send(Hex.bytes_of("01 0001 00000004 0032000b ce")),
      code: 502,
    ),
  ]

  for item in cases
    steps = (
      Broker.opening() +
      [
        Broker.Step.Answer(1),
        Broker.Step.Read(CLOSE_ANSWER_MS),
        item.step,
        Broker.Step.Read(CLOSE_ANSWER_MS),
        Broker.Step.Eof(1_000),
      ]
    )

    setup = Broker.begin(steps)
    connection = try connect(setup)
    chan = try Amqp.open(connection)
    timed = try settled(wait_on(chan), QUICK_MS)
    try Test.eq("#{item.name}: #{timed.outcome}", "#{item.name}: amqp.closed.connection none")
    case try connection.notices.recv(QUICK_MS)
      Amqp.Notice.Closed(e) ->
        try Test.eq("#{item.name}: #{e.kind} #{e.code}", "#{item.name}: amqp.protocol some(#{item.code})")
      _ -> return error("#{item.name}: the first notice is not Closed")
    end

    played = try Broker.finish(setup)
    case Broker.methods(played).last
      Frames.Method.ConnectionClose(close) -> try Test.eq(close.code, item.code)
      _ -> return error("#{item.name}: the broker was not told with connection.close")
    end
  end

  ok()
end

# The time of a close is looked at whatever the load. A broker does not answer `connection.close`, and 20 tasks open
# channels again and again (all refused, with no I/O), so the inbox of the session is never empty; the close still ends
# the connection when its time is up, while the load goes on. It is the deadline of the actor (the heartbeat has the
# same one, but a flood that lasts its half second spends more steps than a test has): the close has 30 ms, since the
# steps of a flood are the budget of the whole file.
def test_a_flood_of_calls_does_not_hide_the_time_of_a_close() -> Result[Void]
  steps = Broker.opening() + [Broker.Step.Answer(1), Broker.Step.Read(CLOSE_ANSWER_MS), Broker.Step.Eof(2_000)]
  setup = Broker.begin(steps)
  connection = try connect(setup, Amqp.Options(channel_max: 1))
  _ = try Amqp.open(connection)
  stop: Channel[Bool] = Channel.new(1)
  timer = Task.spawn do
    Task.sleep(800)
    stop.close
  end

  flood = (1..20).map { |_| Task.spawn do keep_opening(connection, stop) end }
  closer = Task.spawn do Amqp.close(connection, 30) end
  for task in flood
    _ = Task.await(task, 4_000)
  end

  # The load stops by itself, when the connection ends: it did not last until the timer.
  try Test.assert(not stop.closed?, "the session did not end the close that nobody answered")
  Task.cancel(timer)
  _ = Task.await(closer, 4_000)
  played = try Broker.finish(setup)
  Test.eq(played.eof, true)
end

def keep_opening(connection: Amqp.Connection, stop: Channel[Bool]) -> Void
  while not stop.closed? and not connection.notices.closed?
    _ = Amqp.open(connection)
  end
end

# The time of a call is up (`rpc_timeout_ms` and `close` are bound by 1 to 3600000): the check comes before any socket.
def test_the_time_of_a_call_is_checked_before_the_socket_is_opened() -> Result[Void]
  for ms in [0, -1, 3_600_001]
    try Test.eq(outcome(Amqp.connect("amqp://127.0.0.1:1", Amqp.Options(rpc_timeout_ms: ms))), "amqp.argument none")
  end

  ok()
end

# A channel that opens for a caller that is cancelled meanwhile: nobody takes it, and it is closed, so the id is free.
def test_a_channel_that_opens_for_a_cancelled_caller_is_closed_and_its_id_is_free() -> Result[Void]
  steps = (
    Broker.opening() +
    [
      Broker.Step.Read(CLOSE_ANSWER_MS),
      Broker.Step.Sleep(400),
      Broker.Step.SendMethodOn(1, Frames.Method.ChannelOpenOk),
      Broker.Step.Answer(2),
      Broker.Step.AnswerClose(CLOSE_ANSWER_MS),
    ]
  )

  setup = Broker.begin(steps)
  connection = try connect(setup)
  opener = Task.spawn do Amqp.open(connection) end
  Task.sleep(100)
  Task.cancel(opener)
  Task.sleep(500)
  _ = try Amqp.open(connection)
  try Amqp.close(connection)
  played = try Broker.finish(setup)
  Test.eq(Broker.sent(played).drop(3), ["1 ChannelOpen", "1 ChannelClose", "1 ChannelOpen", "0 ConnectionClose"])
end

# A connection that is closing refuses the calls at once, with the error of the end: they do not wait for the close-ok.
def test_a_call_while_the_connection_closes_is_refused_at_once() -> Result[Void]
  steps = (
    Broker.opening() +
    [
      Broker.Step.Answer(1),
      Broker.Step.Read(CLOSE_ANSWER_MS),
      Broker.Step.Sleep(700),
      Broker.Step.SendMethod(Frames.Method.ConnectionCloseOk),
      Broker.Step.Eof(1_000),
    ]
  )

  setup = Broker.begin(steps)
  connection = try connect(setup)
  chan = try Amqp.open(connection)
  closer = Task.spawn do Amqp.close(connection, 3_000) end
  Task.sleep(100)
  began = Time.monotonic_ms()
  try Test.eq(outcome(Amqp.purge(chan, "q")), "amqp.closed.connection none")
  try Test.eq(outcome(Amqp.open(connection)), "amqp.closed.connection none")
  try Test.assert(Time.monotonic_ms() - began < ANSWERED_MS, "the calls waited for the close")
  try settled_ok(closer)
  _ = try Broker.finish(setup)
  ok()
end

def settled_ok(task: Task[Result[Void]]) -> Result[Void]
  case Task.await(task, QUICK_MS * 3)
    Await.Done(result) -> result
    Await.TimedOut -> error("the close did not end")
  end
end

# `close_channel` that the broker does not answer is `amqp.timeout`, not `ok`.
def test_a_close_of_a_channel_that_the_broker_does_not_answer_is_a_timeout() -> Result[Void]
  steps = (
    Broker.opening() +
    [Broker.Step.Answer(1), Broker.Step.Read(CLOSE_ANSWER_MS), Broker.Step.AnswerClose(CLOSE_ANSWER_MS)]
  )

  setup = Broker.begin(steps)
  connection = try connect(setup, Amqp.Options(rpc_timeout_ms: 300))
  chan = try Amqp.open(connection)
  try Test.eq(outcome(Amqp.close_channel(chan)), "amqp.timeout none")
  try Amqp.close(connection)
  _ = try Broker.finish(setup)
  ok()
end

# A close of the broker that meets calls on a channel is the error of every one of them, before it, as it comes and
# after it (the calls begin every 3 ms around the close): a write that fails because the socket is gone is not the end
# that the caller is told, the close of the broker that the link reads next is. (How a write that fails meets a call
# that waits is a race of microseconds that no script holds still, so this test runs the calls through it.)
def test_a_close_of_the_broker_that_meets_calls_is_the_error_of_each_of_them() -> Result[Void]
  refused = Frames.Close(code: 320, text: "CONNECTION_FORCED - shutdown", class_id: 0, method_id: 0)
  steps = (
    Broker.opening() +
    [
      Broker.Step.Answer(1),
      Broker.Step.Sleep(40),
      Broker.Step.SendMethod(Frames.Method.ConnectionClose(refused)),
      Broker.Step.Close,
    ]
  )

  setup = Broker.begin(steps)
  connection = try connect(setup)
  chan = try Amqp.open(connection)
  callers = (0...30).map { |index| Task.spawn(&purge_after, Staggered(chan: chan, delay_ms: index * 3)) }
  for task in callers
    timed = try settled(task, QUICK_MS * 3)
    try Test.eq(timed.outcome, "amqp.closed.connection some(320)")
  end

  _ = try Broker.finish(setup)
  ok()
end

def purge_after(call: Staggered) -> Timed
  Task.sleep(call.delay_ms)
  began = Time.monotonic_ms()
  result = Amqp.purge(call.chan, "q")
  Timed(outcome: outcome(result), ms: Time.monotonic_ms() - began, ended_at: Time.monotonic_ms())
end

# A connection that drains (the broker closed it, and the writer is stuck behind frames that the broker does not read)
# refuses the calls at once with the error of its end, and does not make them wait for the end of the drain.
def test_a_call_while_the_connection_drains_is_refused_at_once() -> Result[Void]
  count = 300
  refused = Frames.Close(code: 320, text: "CONNECTION_FORCED - shutdown", class_id: 0, method_id: 0)
  steps = (
    Broker.opening() +
    [
      Broker.Step.Answer(count),
      Broker.Step.Sleep(800),
      Broker.Step.SendMethod(Frames.Method.ConnectionClose(refused)),
      Broker.Step.Sleep(3_000),
    ]
  )

  setup = Broker.begin(steps)
  connection = try connect(setup)
  channels = (1..count).map { |_| Amqp.open(connection).unwrap! }
  jam = Task.spawn do Task.map(channels, count, 20_000, &declare_big) end
  case try connection.notices.recv(5_000)
    Amqp.Notice.Closed(e) -> try Test.eq(e.code, some(320))
    _ -> return error("the first notice is not Closed")
  end

  began = Time.monotonic_ms()
  try Test.eq(outcome(Amqp.purge(channels[0], "q")), "amqp.closed.connection some(320)")
  try Test.eq(outcome(Amqp.open(connection)), "amqp.closed.connection some(320)")
  try Test.assert(Time.monotonic_ms() - began < ANSWERED_MS, "the calls waited for the end of the drain")
  _ = Task.await(jam, 20_000)
  _ = try Broker.finish(setup)
  ok()
end
