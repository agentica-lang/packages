import Amqp from "../../src/amqp"
import Broker from "../support/broker"
import Frames from "../../src/protocol/frames"

# `bind`, `unbind`, `delete_queue` and `delete_exchange` against the broker of the tests (broker.agc). The machinery of
# a call (the channel in flight, the time, the end of the connection) is proven in channel_test.agc with the calls of
# 5c; these tests prove that the four new calls meet what every call meets, and what is their own: what is written, a
# refusal of the broker, a name at its limit and a table of arguments.
private

CLOSE_ANSWER_MS = 2_000
QUICK_MS = 1_500

# One of the four calls, with what the broker answers it: `run` gives the outcome as `kind code`.
struct Case
  label: String
  run: Fn[Amqp.Chan, String]
  answer: Frames.Method
  class_id: Int
  method_id: Int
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

def broker_close(code: Int, item: Case) -> Frames.Method
  Frames.Method.ChannelClose(
    Frames.Close(code: code, text: "refused", class_id: item.class_id, method_id: item.method_id),
  )
end

def cases() -> List[Case]
  [
    Case(
      label: "bind",
      run: ->(chan: Amqp.Chan) { outcome(Amqp.bind(chan, "q", "ex", "key")) },
      answer: Frames.Method.QueueBindOk,
      class_id: 50,
      method_id: 20,
    ),
    Case(
      label: "unbind",
      run: ->(chan: Amqp.Chan) { outcome(Amqp.unbind(chan, "q", "ex", "key")) },
      answer: Frames.Method.QueueUnbindOk,
      class_id: 50,
      method_id: 50,
    ),
    Case(
      label: "delete_queue",
      run: ->(chan: Amqp.Chan) { outcome(Amqp.delete_queue(chan, "q")) },
      answer: Frames.Method.QueueDeleteOk(0),
      class_id: 50,
      method_id: 40,
    ),
    Case(
      label: "delete_exchange",
      run: ->(chan: Amqp.Chan) { outcome(Amqp.delete_exchange(chan, "ex")) },
      answer: Frames.Method.ExchangeDeleteOk,
      class_id: 40,
      method_id: 20,
    ),
  ]
end

# A refusal of the broker is the error of its code and closes the channel: the next call says so, with the refusal as
# the cause, and the connection and the other channel go on.
def test_a_delete_that_the_broker_refuses_closes_the_channel_with_its_code() -> Result[Void]
  delete_queue = cases()[2]
  steps = (
    Broker.opening() +
    [
      Broker.Step.Answer(2),
      Broker.Step.Read(CLOSE_ANSWER_MS),
      Broker.Step.SendMethodOn(1, broker_close(406, delete_queue)),
      Broker.Step.Read(CLOSE_ANSWER_MS),
      Broker.Step.Answer(1),
      Broker.Step.AnswerClose(CLOSE_ANSWER_MS),
    ]
  )

  setup = Broker.begin(steps)
  connection = try connect(setup)
  first = try Amqp.open(connection)
  second = try Amqp.open(connection)
  try Test.eq(outcome(Amqp.delete_queue(first, "q", if_empty: true)), "amqp.closed.precondition_failed some(406)")
  try Test.eq(outcome(Amqp.delete_exchange(first, "ex")), "amqp.closed.channel some(406)")
  try Test.eq(outcome(Amqp.delete_exchange(second, "ex", if_unused: true)), "ok")
  try Test.assert(connection.notices.empty?, "the connection ended")
  try Amqp.close(connection)
  played = try Broker.finish(setup)
  Test.eq(
    Broker.sent(played).drop(3),
    ["1 ChannelOpen", "2 ChannelOpen", "1 QueueDelete", "1 ChannelCloseOk", "2 ExchangeDelete", "0 ConnectionClose"],
  )
end

# A name of 255 bytes is written and read back as it is, in every place that has one; one of 256 is `amqp.argument` and
# nothing is sent. The arguments of a binding come out of the broker's reading as they went in, with every kind
# of value.
def test_names_at_their_limit_and_arguments_that_round_trip() -> Result[Void]
  setup = Broker.begin(Broker.opening() + [Broker.Step.Answer(5), Broker.Step.AnswerClose(CLOSE_ANSWER_MS)])
  connection = try connect(setup)
  chan = try Amqp.open(connection)
  longest = "k" * 255
  too_long = "k" * 256
  arguments = {
    "x-match": Frames.Value.Text("any"),
    "count": Frames.Value.Int32(7),
    "big": Frames.Value.Int64(9_000_000_000),
    "flag": Frames.Value.Flag(true),
    "nested": Frames.Value.Table({"inner": Frames.Value.List([Frames.Value.Text("a"), Frames.Value.Void])}),
  }

  try Amqp.bind(chan, longest, longest, longest, arguments: arguments)
  try Amqp.unbind(chan, longest, longest, longest, arguments: arguments)
  try Test.eq(try Amqp.delete_queue(chan, longest), 2)
  try Amqp.delete_exchange(chan, longest)
  try Test.eq(outcome(Amqp.bind(chan, too_long, "ex", "key")), "amqp.argument none")
  try Test.eq(outcome(Amqp.bind(chan, "q", too_long, "key")), "amqp.argument none")
  try Test.eq(outcome(Amqp.unbind(chan, "q", "ex", too_long)), "amqp.argument none")
  try Test.eq(outcome(Amqp.delete_queue(chan, too_long)), "amqp.argument none")
  try Test.eq(outcome(Amqp.delete_exchange(chan, too_long)), "amqp.argument none")
  try Amqp.close(connection)
  played = try Broker.finish(setup)
  binding = Frames.Binding(queue: longest, exchange: longest, routing_key: longest, arguments: arguments)
  try Test.eq(
    Broker.methods(played).drop(4).take(4),
    [
      Frames.Method.QueueBind(binding),
      Frames.Method.QueueUnbind(binding),
      Frames.Method.QueueDelete(Frames.QueueRemoval(queue: longest, if_unused: false, if_empty: false)),
      Frames.Method.ExchangeDelete(Frames.ExchangeRemoval(exchange: longest, if_unused: false)),
    ],
  )

  try Test.eq(Broker.sent(played).size, 9)
  ok()
end

# The broker closes the channel while the call waits: the call is the error of the code, and the channel is closed.
def test_a_channel_closed_by_the_broker_in_the_middle_of_a_call_fails_each_call() -> Result[Void]
  for item in cases()
    steps = (
      Broker.opening() +
      [
        Broker.Step.Answer(1),
        Broker.Step.Read(CLOSE_ANSWER_MS),
        Broker.Step.SendMethodOn(1, broker_close(404, item)),
        Broker.Step.Read(CLOSE_ANSWER_MS),
        Broker.Step.AnswerClose(CLOSE_ANSWER_MS),
      ]
    )

    setup = Broker.begin(steps)
    connection = try connect(setup)
    chan = try Amqp.open(connection)
    try Test.eq("#{item.label}: #{item.run.call(chan)}", "#{item.label}: amqp.closed.not_found some(404)")
    try Test.eq("#{item.label}: #{item.run.call(chan)}", "#{item.label}: amqp.closed.channel some(404)")
    try Amqp.close(connection)
    _ = try Broker.finish(setup)
  end

  ok()
end

# A call that the broker answers late: its caller timed out, or was cancelled, and the answer is taken all the same, so
# the next call goes and the connection lives.
def test_a_call_that_times_out_or_is_cancelled_leaves_the_channel_working() -> Result[Void]
  for item in cases()
    for cancel in [false, true]
      steps = (
        Broker.opening() +
        [
          Broker.Step.Answer(1),
          Broker.Step.Read(CLOSE_ANSWER_MS),
          Broker.Step.Sleep(300),
          Broker.Step.SendMethodOn(1, item.answer),
          Broker.Step.Answer(1),
          Broker.Step.AnswerClose(CLOSE_ANSWER_MS),
        ]
      )

      setup = Broker.begin(steps)
      rpc_ms = 200
      if cancel
        rpc_ms = 2_000
      end

      connection = try connect(setup, Amqp.Options(rpc_timeout_ms: rpc_ms))
      chan = try Amqp.open(connection)
      label = "#{item.label} #{cancel}"
      if cancel
        call = Task.spawn do item.run.call(chan) end
        Task.sleep(100)
        Task.cancel(call)
      else
        try Test.eq("#{label}: #{item.run.call(chan)}", "#{label}: amqp.timeout none")
      end

      try Test.eq("#{label}: #{item.run.call(chan)}", "#{label}: ok")
      try Test.assert(connection.notices.empty?, "#{label}: the late answer ended the connection")
      try Amqp.close(connection)
      played = try Broker.finish(setup)
      try Test.eq(Broker.sent(played).drop(4).size, 3)
    end
  end

  ok()
end

# There is no recovery in this version: a channel of a connection that ended is refused on it, also when the app has
# connected again, and the new connection and its channels work.
def test_a_channel_of_an_ended_connection_stays_refused_after_a_reconnect() -> Result[Void]
  refused = Frames.Close(code: 320, text: "CONNECTION_FORCED - shutdown", class_id: 0, method_id: 0)
  lost = Broker.begin(
    Broker.opening() +
    [
      Broker.Step.Answer(1),
      Broker.Step.SendMethod(Frames.Method.ConnectionClose(refused)),
      Broker.Step.Read(CLOSE_ANSWER_MS),
      Broker.Step.Eof(CLOSE_ANSWER_MS),
    ],
  )

  first = try connect(lost)
  old = try Amqp.open(first)
  case try first.notices.recv(QUICK_MS)
    Amqp.Notice.Closed(e) -> try Test.eq(e.code, some(320))
    _ -> return error("the first notice is not Closed")
  end

  _ = try Broker.finish(lost)
  fresh = Broker.begin(Broker.opening() + [Broker.Step.Answer(2), Broker.Step.AnswerClose(CLOSE_ANSWER_MS)])
  second = try connect(fresh)
  try Test.eq(outcome(Amqp.bind(old, "q", "ex", "key")), "amqp.closed.connection some(320)")
  try Test.eq(outcome(Amqp.delete_queue(old, "q")), "amqp.closed.connection some(320)")
  chan = try Amqp.open(second)
  try Amqp.bind(chan, "q", "ex", "key")
  try Test.eq(outcome(Amqp.bind(old, "q", "ex", "key")), "amqp.closed.connection some(320)")
  try Amqp.close(second)
  _ = try Broker.finish(fresh)
  ok()
end
