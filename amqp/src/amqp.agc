## An AMQP 0-9-1 client for RabbitMQ, built in parts. This release connects (`connect`) and closes (`close`), with the
## heartbeat, and tells the owner what the broker says about the connection. It opens and closes channels (`open`,
## `close_channel`), declares, binds, unbinds and deletes exchanges and queues, purges a queue, and publishes messages
## with the confirms of the broker (`confirm_select`, `publish`, `await_confirm`, `await_confirms`); consuming comes
## next. It also has the codec of the wire: the frames, the field tables and the parser of `amqp://` URLs. Every call
## returns a `Result`, and bytes from the network that break the format give an `amqp.protocol` error, so they never
## halt a program.
##
## The errors have a kind, which a caller tests with `e.is_a?("amqp.closed")` and never by the message: `amqp.argument`
## for a value or a URL that cannot be used, `amqp.connect` (the socket could not be opened), `amqp.timeout` (the
## connection did not open, a close was not answered, or the broker did not answer a call on a channel in
## `rpc_timeout_ms`, or a publish found no room), `amqp.limit` (no free channel id, 10 000 publishes of a channel that
## wait for the broker, or the outcome of a publish that is gone), `amqp.auth` (the login was refused), `amqp.protocol`
## (the peer broke the format), `amqp.too_large` (a frame or a table over its limit, found before it is written) and,
## under `amqp.closed`, the end of a connection or a channel by the broker or by a lost socket.

import Confirms from "channels/confirms"
import Content from "protocol/content"
import Errors from "errors"
import Handshake from "connection/handshake"
import Session from "session/session"
import Table from "protocol/table"
import Frames from "protocol/frames"
import Messages from "message"
import Connect from "connect"
import Uri from "connection/uri"
import Wire from "protocol/wire"

export Frames.Value
export Frames.Frame
export Frames.FrameKind
export Frames.MIN_FRAME_MAX
export Frames.MAX_FRAME_MAX
export Frames.DEFAULT_FRAME_MAX
export Connect.Notice
export Messages.Message
export Connect.Options
export Frames.QueueState
export Frames.Return
export Confirms.Outcome
export Session.Chan
export Session.Connection
export Uri.Url

## The bytes of a frame. A payload over `frame_max - 8` is `amqp.too_large`.
def encode_frame(frame: Frames.Frame, frame_max: Int = Frames.DEFAULT_FRAME_MAX) -> Result[Bytes]
  Wire.encode(frame, frame_max)
end

## The frame that fills `buffer` exactly, and nothing else. A `frame_max` outside `MIN_FRAME_MAX` to `MAX_FRAME_MAX` is
## `amqp.argument`. A frame over `frame_max`, a short buffer, bytes after the frame, an unknown type octet and a last
## octet that is not 0xCE are `amqp.protocol`.
def decode_frame(buffer: Bytes, frame_max: Int = Frames.DEFAULT_FRAME_MAX) -> Result[Frames.Frame]
  Wire.decode(buffer, frame_max)
end

## The bytes of a field table: its size and its entries, in the order of the map. `max_bytes` limits the entries, not
## the 4 bytes of the size.
def encode_table(table: Map[String, Frames.Value], max_bytes: Int = Frames.DEFAULT_FRAME_MAX) -> Result[Bytes]
  Table.encode(table, max_bytes)
end

## The field table that fills `data`, in the order of the wire. `max_bytes` is the bound on the memory and the time of
## the read, so it is the `frame_max` of the connection and not a large number. A size over `max_bytes`, a key that
## is not UTF-8 and a length that does not fit the bytes are `amqp.protocol`; a repeated key keeps its first value.
def decode_table(data: Bytes, max_bytes: Int = Frames.DEFAULT_FRAME_MAX) -> Result[Map[String, Frames.Value]]
  Table.decode(data, max_bytes)
end

## The parts of an `amqp://` or `amqps://` URL (`Url`), so an app can check one early. A bad URL is `amqp.argument`,
## and its message never holds the password. An empty path (`amqp://host/`) is the vhost `/`.
def parse_url(text: String) -> Result[Uri.Url] = Uri.parse(text)

## Connects to the broker of an `amqp://` URL and opens the connection (the login, the limits and the heartbeat, which
## the session then keeps: it sends one when nothing was written for half of the interval and ends the connection when
## the broker is silent for two). The session that owns the connection is a child of the task that calls `connect`, so
## call it from `main` or from a task that lives as long as the connection: when that task ends, the connection ends.
## A URL for `amqps://` is `amqp.argument` until TLS (phase 8), which `connect` will choose from the URL. The login,
## the vhost and the options that cannot be sent are `amqp.argument` too, found before the socket is opened. A socket
## that cannot be opened is `amqp.connect`, a broker that does not answer in `connect_timeout_ms` is `amqp.timeout`,
## and a refused login is `amqp.auth`.
def connect(url: String, options: Connect.Options = Connect.Options()) -> Result[Session.Connection]
  parsed = try Uri.parse(url)
  return Errors.argument("amqps:// needs TLS, which this version does not have") if parsed.tls

  config = Handshake.Config(
    user: parsed.user,
    password: parsed.password,
    vhost: parsed.vhost,
    heartbeat_s: parsed.heartbeat_s.unwrap_or(options.heartbeat_s),
    frame_max: parsed.frame_max.unwrap_or(options.frame_max),
    channel_max: parsed.channel_max.unwrap_or(options.channel_max),
    connection_name: options.connection_name,
  )

  _ = try Handshake.begin(config)
  if options.max_body < 1 or options.max_body > Content.MAX_BODY
    return Errors.argument("max_body #{options.max_body} is not in 1 to #{Content.MAX_BODY}")
  end

  Session.open(
    Session.Start(
      host: parsed.host,
      port: parsed.port,
      config: config,
      connect_timeout_ms: parsed.connect_timeout_ms.unwrap_or(options.connect_timeout_ms),
      write_timeout_ms: options.write_timeout_ms,
      rpc_timeout_ms: options.rpc_timeout_ms,
      max_body: options.max_body,
    ),
  )
end

## Closes the connection: sends `connection.close` and waits at most `timeout_ms` for the broker to answer. A
## connection that is already closed, also one that ends while the call waits, is `ok`; one whose socket is gone when
## the call is made, so that the broker cannot be told, is `amqp.closed.connection`. A broker that does not answer in
## time is `amqp.timeout` for the call, and the connection is closed all the same: when several tasks call `close`,
## each waits for its own time, and the connection waits for the longest of them. A connection that does not take the
## call in `timeout_ms` (a full inbox) is `amqp.timeout` too, and then nothing was asked. The tasks of the connection
## are stopped after the answer and `close` returns when they have ended, within `timeout_ms`. A `timeout_ms` outside 1
## to 3600000 is `amqp.argument`.
def close(connection: Session.Connection, timeout_ms: Int = 5_000) -> Result[Void]
  Session.close(connection, timeout_ms)
end

## Opens a channel, the lowest free id of the connection. Open one channel for each task that works with a broker at
## the same time: the calls on one channel are answered in order, one at a time. No free id (all of `channel_max`, or
## 4096) is `amqp.limit`. A call waits for the broker at most the `rpc_timeout_ms` of `Options`, and then is
## `amqp.timeout`; an `open` that times out because the broker never sent `open-ok` keeps its id until the connection
## ends, so repeated ones end in `amqp.limit`.
def open(connection: Session.Connection) -> Result[Session.Chan] = Session.open_channel(connection)

## Closes a channel and frees its id when the broker answers. A channel that is closed already (also by the broker),
## and a connection that is closed, are `ok`; the calls that wait on the channel fail with `amqp.closed.channel`.
def close_channel(chan: Session.Chan) -> Result[Void] = Session.close_channel(chan)

## Declares an exchange of the type `kind` (`direct`, `fanout`, `topic`, `headers`). Declaring one again with the same
## arguments is `ok`; with other arguments the broker answers 406, which is `amqp.closed.precondition_failed` and
## closes the channel (the connection and the other channels go on). `passive` only checks that it exists, and a
## missing one is `amqp.closed.not_found` (404) and closes the channel. A call that fails with a code of the broker
## closes the channel, so the calls after it are `amqp.closed.channel` with that error as the `cause`.
def declare_exchange(
  chan: Session.Chan,
  name: String,
  kind: String,
  durable: Bool = false,
  auto_delete: Bool = false,
  arguments: Map[String, Frames.Value] = {},
  passive: Bool = false,
) -> Result[Void]
  spec = Frames.ExchangeSpec(
    exchange: name,
    kind: kind,
    passive: passive,
    durable: durable,
    auto_delete: auto_delete,
    internal: false,
    arguments: arguments,
  )

  answer = try Session.call(chan, Frames.Method.ExchangeDeclare(spec))
  case answer
    Frames.Method.ExchangeDeclareOk -> ok()
    _ -> unexpected(answer)
  end
end

## Declares a queue and says what the broker has of it: its name, the messages ready in it and its consumers. An empty
## `name` is a queue that the broker names (and `exclusive` and `auto_delete` are usual for it). `arguments` holds the
## options of RabbitMQ (`x-message-ttl`, `x-dead-letter-exchange`, `x-queue-type`). The rules of `declare_exchange` for
## a declare again and for a missing queue hold here too; a passive declare needs a name, and it is how to read the
## counts of a queue that exists. A queue that is exclusive to another connection is `amqp.closed.resource_locked`
## (405).
def declare_queue(
  chan: Session.Chan,
  name: String,
  durable: Bool = false,
  exclusive: Bool = false,
  auto_delete: Bool = false,
  arguments: Map[String, Frames.Value] = {},
  passive: Bool = false,
) -> Result[Frames.QueueState]
  return Errors.argument("a passive declare needs the name of the queue") if passive and name.empty?

  spec = Frames.QueueSpec(
    queue: name,
    passive: passive,
    durable: durable,
    exclusive: exclusive,
    auto_delete: auto_delete,
    arguments: arguments,
  )

  answer = try Session.call(chan, Frames.Method.QueueDeclare(spec))
  case answer
    Frames.Method.QueueDeclareOk(state) -> ok(state)
    _ -> unexpected(answer)
  end
end

## Removes the messages that are ready in a queue and says how many. Messages that wait for an ack stay.
def purge(chan: Session.Chan, queue: String) -> Result[Int]
  answer = try Session.call(chan, Frames.Method.QueuePurge(queue))
  case answer
    Frames.Method.QueuePurgeOk(messages) -> ok(messages)
    _ -> unexpected(answer)
  end
end

## Binds a queue to an exchange with a routing key: the messages that the exchange routes with that key (or, for a
## `headers` exchange, with those `arguments`) go to the queue. Binding again is `ok`. A queue or an exchange that does
## not exist is `amqp.closed.not_found` (404) and closes the channel. The default exchange is refused by RabbitMQ with
## `amqp.closed.access_refused` (403), which closes the channel too.
def bind(
  chan: Session.Chan,
  queue: String,
  exchange: String,
  routing_key: String,
  arguments: Map[String, Frames.Value] = {},
) -> Result[Void]
  binding = Frames.Binding(queue: queue, exchange: exchange, routing_key: routing_key, arguments: arguments)
  answer = try Session.call(chan, Frames.Method.QueueBind(binding))
  case answer
    Frames.Method.QueueBindOk -> ok()
    _ -> unexpected(answer)
  end
end

## Removes a binding made with the same queue, exchange, routing key and `arguments`. RabbitMQ 4.2.9 answers
## `ok` when there is no such binding, also when the queue or the exchange does not exist; the default exchange is
## `amqp.closed.access_refused` (403).
def unbind(
  chan: Session.Chan,
  queue: String,
  exchange: String,
  routing_key: String,
  arguments: Map[String, Frames.Value] = {},
) -> Result[Void]
  binding = Frames.Binding(queue: queue, exchange: exchange, routing_key: routing_key, arguments: arguments)
  answer = try Session.call(chan, Frames.Method.QueueUnbind(binding))
  case answer
    Frames.Method.QueueUnbindOk -> ok()
    _ -> unexpected(answer)
  end
end

## Deletes a queue and says how many messages it had (0 for a queue that is not there, on RabbitMQ 4.2.9). `if_unused`
## (it has no consumers) and `if_empty` (it has no messages) make the broker refuse the delete when that is not so:
## `amqp.closed.precondition_failed` (406), which closes the channel. An empty `name` is the last queue declared on the
## channel on RabbitMQ 4.2.9, and with none declared it is `amqp.closed.not_found` (404).
def delete_queue(chan: Session.Chan, name: String, if_unused: Bool = false, if_empty: Bool = false) -> Result[Int]
  removal = Frames.QueueRemoval(queue: name, if_unused: if_unused, if_empty: if_empty)
  answer = try Session.call(chan, Frames.Method.QueueDelete(removal))
  case answer
    Frames.Method.QueueDeleteOk(messages) -> ok(messages)
    _ -> unexpected(answer)
  end
end

## Deletes an exchange, and the bindings that it has. With `if_unused` the broker refuses the delete while the exchange
## has bindings: `amqp.closed.precondition_failed` (406), which closes the channel. An exchange that is not there is `ok`
## on RabbitMQ 4.2.9; the default exchange and a system exchange such as `amq.direct` are `amqp.closed.access_refused`
## (403).
def delete_exchange(chan: Session.Chan, name: String, if_unused: Bool = false) -> Result[Void]
  answer = try Session.call(
    chan,
    Frames.Method.ExchangeDelete(Frames.ExchangeRemoval(exchange: name, if_unused: if_unused)),
  )

  case answer
    Frames.Method.ExchangeDeleteOk -> ok()
    _ -> unexpected(answer)
  end
end

## Puts a channel in confirm mode (`confirm.select`): from then on `publish` gives each message a number, and the
## broker confirms it with an ack, a nack or, for a `mandatory` message that no queue took, a return before its ack.
## The mode stays until the channel closes, and a second call changes nothing. A publish made while the call waits
## for its answer waits too.
def confirm_select(chan: Session.Chan) -> Result[Void] = Session.confirm_select(chan)

## Publishes `message` to `exchange` with `routing_key` (the default exchange is `""`, and then the key is the name of
## a queue). It returns when the message is queued for the connection, not when the broker has it: in confirm mode the
## result is the number of the publish, to give to `await_confirm`, and outside it none. `mandatory` asks the broker to
## return a message that no queue takes instead of dropping it: it needs confirm mode (else `amqp.argument`), and the
## return is the `Returned` outcome of the number. A `mandatory` message carries its number in the header `x-amqp-
## publish-number`: consumers see it, and it counts toward `frame_max`. A message, name or table that cannot be written
## is `amqp.too_large` or `amqp.argument` with nothing sent; a channel that is closed is `amqp.closed.channel`; a
## connection that ended is `amqp.closed.connection`. A connection whose writer is full makes the call wait for room,
## and it is `amqp.timeout` after the `rpc_timeout_ms` of `Options`, which means that nothing was queued and the call
## can be made again. A channel has at most 10 000 publishes that wait for the broker: past that the call is
## `amqp.limit` until the broker confirms some.
def publish(
  chan: Session.Chan,
  exchange: String,
  routing_key: String,
  message: Messages.Message,
  mandatory: Bool = false,
) -> Result[Optional[Int]]
  publication = Frames.Publication(exchange: exchange, routing_key: routing_key, mandatory: mandatory)
  Session.publish(chan, publication, try Content.of_message(message))
end

## What the broker said of the publish with `number`: `Acked`, `Nacked` or `Returned` (with the code, text, exchange
## and routing key of the return), waiting for it at most `timeout_ms` (30 s by default: a confirm is not an RPC, so it
## does not take the `rpc_timeout_ms`). `amqp.timeout` leaves the number as it was: the confirm may come later, and a
## wait that comes then gets it. A channel that closes fails the wait with `amqp.closed.channel`, a connection that
## ends with `amqp.closed.connection`. A channel that is not in confirm mode, a number that was never published and one
## that was read already are `amqp.argument`; a number whose outcome is gone (the last 10 000 are kept) is
## `amqp.limit`: read the outcomes as you go. A `timeout_ms` outside 1 to 3600000 is `amqp.argument`.
def await_confirm(
  chan: Session.Chan,
  number: Int,
  timeout_ms: Int = Session.CONFIRM_WAIT_MS,
) -> Result[Confirms.Outcome]
  Session.await_confirm(chan, number, timeout_ms)
end

## The outcomes of every publish of the channel that has one to wait for or to read, as a map from the number to the
## outcome, lowest number first, waiting at most `timeout_ms` in all (30 s by default; 1 to 3600000, else
## `amqp.argument`). It is all or nothing: the call waits until every one of those numbers has its outcome, without
## reading any, and then reads them all at once. `amqp.timeout` (the broker did not confirm them all in time), a
## channel that closes and a connection that ends read nothing, so a later call gets them all. A task that is cancelled
## from outside while it waits can lose the outcomes it was about to read. A number that another task reads before the
## last one settles is left out of the map, and is no error. A channel that is not in confirm mode is `amqp.argument`,
## and one with nothing to wait for gives an empty map. The outcomes of the last 10 000 publishes are kept: if some
## were dropped unread the map would lack them without a sign, so the call is `amqp.limit` (the count is in the
## message) and reads nothing, once, and the next call gives the kept ones. Read the outcomes as you go, and flush
## batches under 10 000 publishes.
def await_confirms(chan: Session.Chan, timeout_ms: Int = Session.CONFIRM_WAIT_MS) -> Result[Map[Int, Confirms.Outcome]]
  Session.await_confirms(chan, timeout_ms)
end

private

# A reply that does not answer the request is not possible: the session only gives the answer that is named after it.
def unexpected[T](method: Frames.Method) -> Result[T] = Errors.protocol("#{method.name} is not the answer to the call")
