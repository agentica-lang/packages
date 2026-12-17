## The caller side of a connection: `open` starts the session (the actor of `session.agc`) and returns a handle, and
## each function sends the session a request with `Request.ask` and waits for the answer until its time. A caller that
## gives up never stops the session or the other callers, and a connection that ends answers every caller that waits.
## The frames of a command are made here, so a request that cannot be written is an error with nothing sent.

import Actor from "std/actor"
import Channels from "../channels/channels"
import Confirms from "../channels/confirms"
import Connect from "../connect"
import Content from "../protocol/content"
import Errors from "../errors"
import Frames from "../protocol/frames"
import Messages from "../message"
import Methods from "../protocol/methods"
import Request from "request"
import Session from "session"
import Shutdown from "shutdown"
import Watch from "watch"

export Session.Start

## The time that a wait for a confirm takes when the caller gives none: a confirm is not an RPC of the connection, so
## it has a time of its own and not the `rpc_timeout_ms`.
CONFIRM_WAIT_MS = 30_000

## An open connection. `notices` is the channel of its notices (`Connect.Notice`), which holds the newest 16: a reader
## that is slow loses the oldest, never the end. Use it from any task; keep the task that opened it alive, since its
## end ends the connection.
struct Connection
  notices: Channel[Connect.Notice]

  private

  callee: Request.Callee[Session.Msg]
  task: Task[Result[Void]]
  frame_max: Int
  rpc_timeout_ms: Int
end

## A channel of a connection. It is a handle: the state of the channel is the session's, so a channel that the broker
## closed, or that was closed here, answers every call with `amqp.closed.channel`, and the id that it had may belong to
## another channel by then without this handle reaching it.
struct Chan
  private

  connection: Connection
  id: Int
  serial: Int
end

## A consumer of a channel: the tag that names it (the one the caller gave, or one made for it), and its events, which
## the caller reads with `consumer.events.recv(ms)`: the messages, and then its end, once (`Messages.Event`). The
## session makes the events when the broker answers `consume-ok`, for the prefetch that it applies to the consumer (the
## answered `qos` of the channel, or 100) and 2 more, so a consumer that acks what it reads never fills them. A reader
## that fills them (it reads too slowly, or has `no_ack`) is cancelled: what was in the events goes back to its queue
## with `basic.reject` and `requeue` (a `no_ack` consumer loses it), and the events close with `amqp.limit`, which is
## all the reader gets. A reader that is done must `cancel` the consumer and not close its events: the messages that
## were in stay unacked until the channel closes, and the consumer timeout of RabbitMQ then closes the channel.
struct Consumer
  tag: String
  events: Channel[Messages.Event]
end

## Opens a connection: starts the session, which starts the link, and waits until the connection is open. A failure is
## the error of the opening: the session is stopped before it returns. The caller checks the times and `max_body` of
## `start` (`Connect.validate`, on the options with the URL); a room under 1 is `amqp.argument` here.
def open(start: Session.Start) -> Result[Connection]
  try check_room("room_bytes", start.room_bytes)
  try check_room("room_items", start.room_items)
  ready: Channel[Result[Frames.Tune]] = Channel.new(1)
  notices: Channel[Connect.Notice] = Channel.new(NOTICES)
  ended: ATS[String, Error] = ATS.new()
  behaviour = Session.behaviour(start, ready, notices, ended)
  session = Actor.start(behaviour)
  Task.monitor(session.task, ready) do |_down|
    error("amqp: the connection stopped while it opened", kind: Errors.CLOSED_CONNECTION)
  end

  opened = ready.recv(start.connect_timeout_ms + OPEN_GRACE_MS)
  case opened
    ok(ok(tune)) ->
      ok(
        Connection(
          notices: notices,
          callee: Request.Callee(address: session.address, watch: notices, ended: ended),
          task: session.task,
          frame_max: tune.frame_max,
          rpc_timeout_ms: start.rpc_timeout_ms,
        ),
      )
    ok(error(e)) ->
      Task.cancel(session.task)
      Shutdown.await_ended(session.task, start.write_timeout_ms)
      error(e)
    error(_) ->
      Task.cancel(session.task)
      Shutdown.await_ended(session.task, start.write_timeout_ms)
      Errors.timeout("the connection did not open in time")
  end
end

## Closes a connection: sends `connection.close` and waits at most `timeout_ms` for the broker's `close-ok`. A
## connection that is already closed, also one that ends while the call waits, is `ok`. A connection whose socket is
## gone when `close` is called, so that the broker cannot be told, is `amqp.closed.connection`. A broker that does not
## answer in time is `amqp.timeout` for this caller; the session goes on until the most patient caller has had its
## time, and then closes the connection all the same. A session that does not take the message in `timeout_ms` (its
## inbox is full) is `amqp.timeout` too, and nothing was closed.
def close(connection: Connection, timeout_ms: Int) -> Result[Void]
  try Connect.check_timeout("timeout_ms", timeout_ms)
  deadline = Time.monotonic_ms() + timeout_ms
  case Request.ask(
    connection.callee,
    deadline,
    ->(reply: Actor.Reply[Result[Void]]) { Session.Msg.Close(reply, deadline) },
  )
    ok(answer) ->
      await_session(connection, deadline)
      answer
    error(e) if e.is_a?(Errors.TIMEOUT) -> error(e)
    error(_) ->
      await_session(connection, deadline)
      ok()
  end
end

## Opens a channel: the lowest free id of the connection. `amqp.limit` when there is none, `amqp.timeout` when the
## broker does not answer in the `rpc_timeout_ms` of the connection, and the error of the end of the connection when it
## ends. A channel that opens as the time is up is returned, not lost.
def open_channel(connection: Connection) -> Result[Chan]
  deadline = Time.monotonic_ms() + connection.rpc_timeout_ms
  case try await(connection, deadline, ->(reply: Session.Who) { Session.Msg.OpenChannel(reply) })
    Channels.Reply.Opened(id, serial) -> ok(Chan(connection: connection, id: id, serial: serial))
    Channels.Reply.Answered(method) -> Errors.protocol("#{method.name} answers a channel.open")
    Channels.Reply.Got(_, _, command) -> Errors.protocol("#{command.method.name} answers a channel.open")
    Channels.Reply.Settled(_) -> Errors.protocol("a confirm answers a channel.open")
    Channels.Reply.SettledAll(_, _) -> Errors.protocol("the confirms answer a channel.open")
    Channels.Reply.Started(_, _, _) -> Errors.protocol("a consumer starts for a channel.open")
  end
end

## One call on a channel: the request is sent when the channel has none in flight (else after the calls before it) and
## the answer of the broker is returned. The frame is made here, so a request that cannot be written is `amqp.argument`
## or `amqp.too_large` with nothing sent. A channel that is closed, or that closes before the answer, fails the call
## with `amqp.closed.channel` (or the kind of the reply code of the broker), a connection that ends with the error of
## its end, and a broker that does not answer in the `rpc_timeout_ms` with `amqp.timeout`: the call then stays in
## flight, so the calls behind it wait for its late answer.
## The caller waits until the `deadline` of the call (one value for both), so a call that the caller left is the one
## that the channel drops when it still waits behind another.
def call(chan: Chan, request: Frames.Method) -> Result[Frames.Method]
  case try call_reply(chan, request)
    Channels.Reply.Answered(method) -> ok(method)
    Channels.Reply.Opened(_, _) -> Errors.protocol("a channel.open-ok answers #{request.name}")
    Channels.Reply.Got(_, _, command) -> Errors.protocol("#{command.method.name} answers #{request.name}")
    Channels.Reply.Settled(_) -> Errors.protocol("a confirm answers #{request.name}")
    Channels.Reply.SettledAll(_, _) -> Errors.protocol("the confirms answer #{request.name}")
    Channels.Reply.Started(_, _, _) -> Errors.protocol("a consumer starts for #{request.name}")
  end
end

## Puts the channel in confirm mode (`confirm.select`): from then on each publish has a number, and the broker confirms
## it. A channel stays in it until it closes, and a second call changes nothing.
def confirm_select(chan: Chan) -> Result[Void]
  _ = try call(chan, Frames.Method.ConfirmSelect)
  ok()
end

## Publishes a message: `basic.publish`, the content header and the body frames go out as one block, so the frames of
## another command of the connection never come between them, and the call returns when they are queued for the
## writer (the broker has not answered anything: its confirm is `await_confirm`). It returns the number of the
## publish when the channel is in confirm mode, and none when it is not. The frames are made here, so a message that
## cannot be written (a header over `frame_max`) is `amqp.too_large` or `amqp.argument` with nothing sent. A channel
## that is closed is `amqp.closed.channel`; a `mandatory` message on a channel that is not in confirm mode is
## `amqp.argument` (a return could not be told from the publish that it is for); 10 000 publishes of a channel that
## wait for the broker (the confirm limit) are `amqp.limit`. The writer holds at most `room_bytes` of commands that
## it has not written and `room_items` of them (a command of any size goes when nothing waits): a call that finds no
## room waits for it, asking again after 5, 10, 20, 40 and then every 50 ms, and so does one on a channel whose
## `confirm.select` has no answer yet. It is `amqp.timeout` when the `timeout_ms` of the call (the `rpc_timeout_ms`
## of the connection when none) runs out, and that means that nothing was queued and no number was used: the session
## writes a message only for a caller that still waits for its answer, so the call can be made again. Once the call
## has its number the number is registered: a write that fails then ends the connection, and the confirm of the
## number is the error of its end (`amqp.closed.connection`). A writer that has ended is seen before the number is
## given, and the call is the error of the end.
def publish(
  chan: Chan,
  publication: Frames.Publication,
  content: Content.Content,
  timeout_ms: Optional[Int] = none,
) -> Result[Optional[Int]]
  method = Frames.Method.BasicPublish(publication)
  frames = try Content.command_frames(chan.id, method, content, chan.connection.frame_max)
  deadline = Time.monotonic_ms() + timeout_ms.unwrap_or(chan.connection.rpc_timeout_ms)
  size = frames.map { |frame| frame.size }.sum
  job = Session.Job(
    id: chan.id,
    serial: chan.serial,
    frames: frames,
    publication: publication,
    content: content,
    bytes: size,
    deadline: deadline,
  )

  pause = ROOM_WAIT_MS
  while true
    case try queued(chan, job)
      Session.Sent.Queued(number) -> return ok(number)
      Session.Sent.Later -> nil
    end

    return Errors.timeout("the connection did not write the message in time") if Time.monotonic_ms() >= deadline

    Task.sleep([pause, deadline - Time.monotonic_ms()].min.unwrap!)
    pause = [pause * 2, ROOM_WAIT_MAX_MS].min.unwrap!
  end

  ok(none)
end

## The outcomes of every publish of the channel that has one to wait for or to read, by number (lowest first), waiting
## at most `timeout_ms` for all of them together (30 s when none). It is all or nothing, and decided by the session in
## one step: the call waits until every one of those numbers is settled, without reading any, and then reads them all
## at once. A timeout or a close of the call reads nothing, so a later call gets them all, and so does a caller that
## gave up just as it was answered (the session gives the outcomes back); a caller task that is cancelled from outside
## is still told, and can lose what it was about to read. A number that another task reads before the last one settles
## is left out of the map, and is no error. A channel that is not in confirm mode is `amqp.argument`, and one with
## nothing to wait for gives an empty map. Outcomes that were dropped unread (more publishes than the confirm limit
## came after them) are a loss that the map would not show: the call is `amqp.limit` and reads nothing, once, and the
## next call gives the kept ones.
def await_confirms(chan: Chan, timeout_ms: Int = CONFIRM_WAIT_MS) -> Result[Map[Int, Confirms.Outcome]]
  try Connect.check_timeout("timeout_ms", timeout_ms)
  deadline = Time.monotonic_ms() + timeout_ms
  make = ->(reply: Session.Who) { Session.Msg.ConfirmAll(chan.id, chan.serial, reply, deadline) }
  case try await(chan.connection, deadline, make)
    Channels.Reply.SettledAll(_, found) -> ok(found)
    Channels.Reply.Settled(_) -> Errors.protocol("a confirm answers a wait for all the confirms")
    Channels.Reply.Started(_, _, _) -> Errors.protocol("a consumer starts for a wait for all the confirms")
    Channels.Reply.Answered(method) -> Errors.protocol("#{method.name} answers a wait for all the confirms")
    Channels.Reply.Got(_, _, command) -> Errors.protocol("#{command.method.name} answers a wait for all the confirms")
    Channels.Reply.Opened(_, _) -> Errors.protocol("a channel.open-ok answers a wait for all the confirms")
  end
end

## The outcome of the publish with `number`: acked, nacked, or returned (`mandatory`, with what the broker said). It
## waits for the broker at most `timeout_ms` (30 s when none; a confirm is not an RPC, so it is not the
## `rpc_timeout_ms`), and `amqp.timeout` leaves the number as it was: the confirm that comes later is kept for another
## wait. A channel that closes, or a connection that ends, fails the wait with the error of its end, once. A channel
## that is not in confirm mode, a number that was never published and one whose outcome was read just now are
## `amqp.argument`; a number that was published and whose outcome is gone (it was read, or dropped because 10 000 more
## publishes came after it, the confirm limit) is `amqp.limit`: read the outcomes as you go. A number that still waits
## can be awaited however old it is.
def await_confirm(chan: Chan, number: Int, timeout_ms: Int = CONFIRM_WAIT_MS) -> Result[Confirms.Outcome]
  try Connect.check_timeout("timeout_ms", timeout_ms)
  deadline = Time.monotonic_ms() + timeout_ms
  make = ->(reply: Session.Who) { Session.Msg.Confirm(chan.id, chan.serial, number, reply, deadline) }
  case try await(chan.connection, deadline, make)
    Channels.Reply.Settled(outcome) -> ok(outcome)
    Channels.Reply.Answered(method) -> Errors.protocol("#{method.name} answers a wait for a confirm")
    Channels.Reply.Got(_, _, command) -> Errors.protocol("#{command.method.name} answers a wait for a confirm")
    Channels.Reply.Opened(_, _) -> Errors.protocol("a channel.open-ok answers a wait for a confirm")
    Channels.Reply.SettledAll(_, _) -> Errors.protocol("the confirms answer a wait for a confirm")
    Channels.Reply.Started(_, _, _) -> Errors.protocol("a consumer starts for a wait for a confirm")
  end
end

## One message of a queue, or none when it is empty (`basic.get`), as a `Delivery` with an empty consumer tag. The
## properties come without the header that `Confirms.publish` puts in a message. Without `no_ack` (the default) the
## message waits for `ack`, `nack` or `reject`, on this channel of this connection, and the broker puts it back in its
## queue when the channel closes; with `no_ack` the broker takes it as delivered and there is nothing to settle. The
## call is a call of the channel, so it waits behind the one in flight and has the `rpc_timeout_ms`; a message that
## comes after the caller gave up goes back to its queue (`basic.reject` with `requeue`), or is lost with `no_ack`,
## since the broker took it as delivered.
def get(chan: Chan, queue: String, no_ack: Bool = false) -> Result[Optional[Messages.Delivery]]
  case try call_reply(chan, Frames.Method.BasicGet(Frames.Get(queue: queue, no_ack: no_ack)))
    Channels.Reply.Got(id, serial, command) -> got(chan, id, serial, command)
    Channels.Reply.Answered(Frames.Method.BasicGetEmpty) -> ok(none)
    Channels.Reply.Answered(method) -> Errors.protocol("#{method.name} answers a basic.get")
    Channels.Reply.Opened(_, _) -> Errors.protocol("a channel.open-ok answers a basic.get")
    Channels.Reply.Settled(_) -> Errors.protocol("a confirm answers a basic.get")
    Channels.Reply.SettledAll(_, _) -> Errors.protocol("the confirms answer a basic.get")
    Channels.Reply.Started(_, _, _) -> Errors.protocol("a consumer starts for a basic.get")
  end
end

## Sets the prefetch of the consumers that start on the channel from now on (`basic.qos`): at most `prefetch_count`
## messages that are not acked for each of them. Only a `qos` that is not `global` (the limit of the whole channel,
## which RabbitMQ deprecates) sets it, and it counts once the broker has answered: wait for `qos` before `consume`. A
## channel with no such answer gets 100 at its first `consume`. 0 is no limit, and then the events of a consumer hold
## 1000 messages. A count over 65535 is `amqp.argument`.
def qos(chan: Chan, prefetch_count: Int, global: Bool = false) -> Result[Void]
  if prefetch_count < 0 or prefetch_count > MAX_PREFETCH
    return Errors.argument("the prefetch #{prefetch_count} is not from 0 to #{MAX_PREFETCH}")
  end

  _ = try call(
    chan,
    Frames.Method.BasicQos(Frames.Qos(prefetch_size: 0, prefetch_count: prefetch_count, global: global)),
  )

  ok()
end

## Starts a consumer on a queue (`basic.consume`). `tag` names it (empty: one is made, `agentica.N`, which no other
## consumer of the channel has; a tag in use on the channel is `amqp.argument`). With `no_ack` the broker takes each
## message as delivered, and nothing can be acked or put back; without it (the default) each message waits for `ack`,
## `nack` or `reject`. A channel with no answered `qos` gets the default prefetch of 100 first. The call is a call of
## the channel and has its `rpc_timeout_ms`: a consumer that starts after the caller left is cancelled and never
## delivers. When the session ends with no word (a crash, or a cancel of the task that opened the connection) the events
## get `Ended` (`amqp.closed.connection`) after the messages that were in, which stay readable; `Ended` is final and the
## events may stay open, so stop reading at it. Acking those messages fails, and the broker puts back what was not acked
## when a connection is lost. A reader that closes its events does not cancel the consumer, but the session cancels it at
## its next delivery (use `cancel`). `on_end` is `Link` to cancel the task that called `consume` too when the session
## ends with no word (a crash, or a cancel of the task that opened the connection): an await or a monitor of it sees a
## cancel, not a crash, and what was buffered is not delivered to it. The events still get `Ended`, for another task that
## reads them. A close of the connection and a lost socket tell their error and do not cancel the reader. The `Link` of
## `main` is `amqp.argument`, since `main` cannot be cancelled.
def consume(
  chan: Chan,
  queue: String,
  tag: String = "",
  exclusive: Bool = false,
  no_ack: Bool = false,
  on_end: Messages.OnEnd = Messages.OnEnd.Close,
  arguments: Map[String, Frames.Value] = {},
) -> Result[Consumer]
  if on_end == Messages.OnEnd.Link and Task.current().id == MAIN_TASK_ID
    return Errors.argument("the task `main` cannot be cancelled, so on_end Link is for another task")
  end

  deadline = Time.monotonic_ms() + chan.connection.rpc_timeout_ms
  request = Frames.Consume(
    queue: queue,
    consumer_tag: tag,
    no_local: false,
    no_ack: no_ack,
    exclusive: exclusive,
    nowait: false,
    arguments: arguments,
  )

  handoff: Channel[Channel[Messages.Event]] = Channel.new(1)
  signal: Optional[Channel[Watch.Signal]] = none
  if on_end == Messages.OnEnd.Link
    signal = some(Channel.new(NOTICES))
  end

  make = ->(reply: Session.Who) {
    Session.Msg.Consume(chan.id, chan.serial, reply, request, handoff, signal, deadline)
  }

  reply = try await(chan.connection, deadline, make)
  case reply
    Channels.Reply.Started(_, _, started) ->
      consumer = try taken(handoff, started)
      case signal
        some(watcher) -> Watch.start(watcher)
        none -> nil
      end

      ok(consumer)
    _ -> mismatch(reply, "a basic.consume")
  end
end

## Cancels a consumer (`basic.cancel`): the call ends at `cancel-ok`. What the broker had sent before it is in the
## events and can be acked; nothing comes after, and the events close. A consumer that is not one of the channel (the
## broker cancelled it, or it is being cancelled) is `amqp.argument`; one that the session cancelled for a reader that
## did not read is `ok` while its cancel is on its way.
def cancel(chan: Chan, consumer: Consumer) -> Result[Void]
  deadline = Time.monotonic_ms() + chan.connection.rpc_timeout_ms
  make = ->(reply: Session.Who) { Session.Msg.Cancel(chan.id, chan.serial, reply, consumer.tag, deadline) }
  reply = try await(chan.connection, deadline, make)
  case reply
    Channels.Reply.Answered(Frames.Method.BasicCancelOk(_)) -> ok()
    _ -> mismatch(reply, "a basic.cancel")
  end
end

## Acks a delivery of the channel (`basic.ack`), or all the deliveries up to it with `multiple`. A tag that does not
## wait for an ack on the channel (it was settled, its consumer has `no_ack`, or it never was delivered) is
## `amqp.argument` and nothing is written, since the broker would close the channel for it; so is a delivery of another
## channel or connection, or of a channel that was closed and opened again. A delivery that was read before the events closed with
## `amqp.limit` (or ended) still has to be settled: its tag waits until the channel closes. A writer that holds as many
## items as the room of the connection allows (the broker is not reading: a blocked connection) makes the call
## `amqp.limit` with nothing written and the tag still waiting, so it can be asked again. A caller that gave up has
## nothing written either.
def ack(chan: Chan, delivery: Messages.Delivery, multiple: Bool = false) -> Result[Void]
  settle(chan, delivery, Frames.Method.BasicAck(Frames.Ack(tag: delivery.delivery_tag, multiple: multiple)))
end

## Refuses a delivery (`basic.nack`), or all the deliveries up to it with `multiple`, and puts it back in its queue
## unless `requeue` is false (then it is dead-lettered or dropped). The same rule for the tag as `ack`. `basic.nack` is
## a RabbitMQ extension of AMQP 0-9-1: a broker that did not say in its capabilities that it has it makes the call
## `amqp.argument` with nothing written and the tag still waiting; `reject` (one message) works on any broker.
def nack(chan: Chan, delivery: Messages.Delivery, multiple: Bool = false, requeue: Bool = true) -> Result[Void]
  settle(
    chan,
    delivery,
    Frames.Method.BasicNack(Frames.Nack(tag: delivery.delivery_tag, multiple: multiple, requeue: requeue)),
  )
end

## Refuses one delivery (`basic.reject`). The same rule for the tag as `ack`.
def reject(chan: Chan, delivery: Messages.Delivery, requeue: Bool = true) -> Result[Void]
  settle(chan, delivery, Frames.Method.BasicReject(Frames.Reject(tag: delivery.delivery_tag, requeue: requeue)))
end

## Closes a channel: `channel.close` goes out and the call ends at `close-ok`, when the id is free again. A channel
## that is closed or closing, and a connection that is closed, have nothing to close: `ok`. The calls that wait on the
## channel fail with `amqp.closed.channel`.
def close_channel(chan: Chan) -> Result[Void]
  deadline = Time.monotonic_ms() + chan.connection.rpc_timeout_ms
  case await(
    chan.connection,
    deadline,
    ->(reply: Session.Who) { Session.Msg.CloseChannel(chan.id, chan.serial, reply) },
  )
    ok(_) -> ok()
    error(e) if e.is_a?(Errors.TIMEOUT) -> error(e)
    error(_) -> ok()
  end
end

private

# The most that `basic.qos` takes (an unsigned 16 bit number).
MAX_PREFETCH = 65_535

# The notices that wait for a reader.
NOTICES = 16
# The id of the task `main`, which cannot be cancelled. It relies on the order of the ids of the VM: `main` is
# the first
# task, 1.
MAIN_TASK_ID = 1
# The time between two looks for room in the writer: it doubles from the first to the last.
ROOM_WAIT_MS = 5
ROOM_WAIT_MAX_MS = 50
OPEN_GRACE_MS = 2_000

# The delivery of the message that a `basic.get` answered, for the channel that it came from.
def got(chan: Chan, id: Int, serial: Int, command: Content.Command) -> Result[Optional[Messages.Delivery]]
  case command.method
    Frames.Method.BasicGetOk(found) ->
      ok(some(Messages.get_delivery_of(found, command.content, chan.connection.task.id, id, serial)))
    _ -> Errors.protocol("#{command.method.name} answers a basic.get")
  end
end

def check_room(name: String, value: Int) -> Result[Void]
  return ok() if value >= 1

  Errors.argument("#{name} #{value} is not 1 or more")
end

# The session task ends after its answer to `close`, and with it its link and keeper: `close` is over when they are.
def await_session(connection: Connection, deadline: Int) -> Void
  _ = Task.await(connection.task, [deadline - Time.monotonic_ms(), 1].max.unwrap!)
end

def call_message(chan: Chan, reply: Session.Who, request: Frames.Method, frame: Bytes, deadline: Int) -> Session.Msg
  Session.Msg.Call(chan.id, chan.serial, reply, request, frame, deadline)
end

# The answer of a call on the session, flattened: the error of the call, or the error of the wait.
def await(connection: Connection, deadline: Int, make: Fn[Session.Who, Session.Msg]) -> Result[Channels.Reply]
  outcome = try Request.ask(connection.callee, deadline, make)
  outcome
end

# The call of a channel and what answered it.
def call_reply(chan: Chan, request: Frames.Method) -> Result[Channels.Reply]
  frame = try Methods.frame(chan.id, request, chan.connection.frame_max)
  deadline = Time.monotonic_ms() + chan.connection.rpc_timeout_ms
  make = ->(reply: Session.Who) { call_message(chan, reply, request, frame, deadline) }
  await(chan.connection, deadline, make)
end

# Whether the session queued the message (it may have no room yet).
def queued(chan: Chan, job: Session.Job) -> Result[Session.Sent]
  make = ->(reply: Actor.Reply[Result[Session.Sent]]) { Session.Msg.Publish(job, reply) }
  outcome = try Request.ask(chan.connection.callee, job.deadline, make)
  outcome
end

# The events that the session made for the consumer when it took the consume.
def taken(handoff: Channel[Channel[Messages.Event]], tag: String) -> Result[Consumer]
  case handoff.recv(0)
    ok(events) -> ok(Consumer(tag: tag, events: events))
    error(_) -> Errors.protocol("a consumer started with no events")
  end
end

def settle(chan: Chan, delivery: Messages.Delivery, method: Frames.Method) -> Result[Void]
  if not Messages.from?(delivery, chan.connection.task.id, chan.id, chan.serial)
    return Errors.argument("the delivery is from another channel or connection")
  end

  deadline = Time.monotonic_ms() + chan.connection.rpc_timeout_ms
  make = ->(reply: Session.Who) { Session.Msg.Settle(chan.id, chan.serial, reply, method) }
  reply = try await(chan.connection, deadline, make)
  case reply
    Channels.Reply.Answered(_) -> ok()
    _ -> mismatch(reply, method.name)
  end
end

# A reply that is not the one that the call can have.
def mismatch[T](reply: Channels.Reply, what: String) -> Result[T]
  case reply
    Channels.Reply.Answered(method) -> Errors.protocol("#{method.name} answers #{what}")
    Channels.Reply.Opened(_, _) -> Errors.protocol("a channel.open-ok answers #{what}")
    Channels.Reply.Got(_, _, command) -> Errors.protocol("#{command.method.name} answers #{what}")
    Channels.Reply.Started(_, _, _) -> Errors.protocol("a consumer starts for #{what}")
    Channels.Reply.Settled(_) -> Errors.protocol("a confirm answers #{what}")
    Channels.Reply.SettledAll(_, _) -> Errors.protocol("the confirms answer #{what}")
  end
end
