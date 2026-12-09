import Content from "protocol/content"
import Errors from "errors"
import Frames from "protocol/frames"

## The most milliseconds of an `expiration` that RabbitMQ 4.2.9 takes: 315360000000, ten years of 365 days (found with
## the broker in it/publish_test.agc). Above it the broker closes the channel with 406. An older RabbitMQ stopped at
## 2^32 - 1.
MAX_EXPIRATION_MS = 315_360_000_000

## A message to publish. `persistent` asks the broker to keep it on disk when the queue is durable (the property
## `delivery_mode` 2), and a `headers` table with no entries is not sent. `expiration_ms` is the time to live of the
## message in milliseconds (the property `expiration`, sent as digits): a negative one, or one over 315360000000 (ten
## years, the most that RabbitMQ 4.2.9 takes), is `amqp.argument` at `publish`, since RabbitMQ closes the channel for
## such a value and fails every confirm that waits on it. The other
## properties of the specification are not here yet.
struct Message
  body: Bytes
  content_type: Optional[String] = none
  persistent: Bool = false
  headers: Map[String, Frames.Value] = {}
  correlation_id: Optional[String] = none
  reply_to: Optional[String] = none
  message_id: Optional[String] = none
  expiration_ms: Optional[Int] = none
end

## A message that the broker delivered to a consumer: what the broker says of it (the consumer, the tag to ack, whether
## it was delivered before, where it came from) and the message. `delivery_tag` is for the channel that the consumer
## runs on, and is settled once (`ack`, `nack` or `reject`), on that channel: the delivery knows its channel and its
## connection, and a channel of another connection, another channel, or one that was closed and opened again with the
## same id, is `amqp.argument` with nothing written.
struct Delivery
  consumer_tag: String
  delivery_tag: Int
  redelivered: Bool
  exchange: String
  routing_key: String
  message: Message

  private

  connection: Int
  id: Int
  serial: Int
end

## What a consumer reads, in order: the messages, and then its end, once. `Cancelled` is the broker cancelling the
## consumer (its queue was deleted, a node was lost); `Ended` is its channel or its connection ending, with the error
## of the end. A consumer that the caller cancelled just ends (its events close with no end). `Cancelled` and `Ended` are
## final: the events are closed after them, except when the session itself ended with no word (a crash, or a cancel of
## the task that opened the connection), where `Ended` is told by the runtime and the events may stay open: stop reading
## at it. A reader that is too slow to be heard gets the error in place of the event: the events
## close with it, after the messages that were in.
enum Event
  Delivered(Delivery)
  Cancelled(String)
  Ended(Error)
end

## What happens to the reader of a consumer when its session ends with no word (a crash, or a cancel of the task that
## opened the connection, which the session cannot report itself). `Close`: its events get `Ended` after the messages
## that were in, which stay to read. `Link`: the task that called `consume` is cancelled too (it sees a cancel, not a
## crash), and what was buffered is not delivered to it; the events still get `Ended`, for another task that reads them.
enum OnEnd
  Close
  Link
end

## The content of a message to publish: `persistent` is `delivery_mode` 2 (a message that is not persistent has none,
## as the broker takes it as transient), a `headers` table with no entries is none, and `expiration_ms` is the property
## `expiration` as digits. A negative `expiration_ms`, and one over `MAX_EXPIRATION_MS`, is `amqp.argument`.
def of_message(message: Message) -> Result[Content.Content]
  expiration: Optional[String] = none
  case message.expiration_ms
    some(ms) ->
      return Errors.argument("the expiration of a message is #{ms} ms, and it must not be negative") if ms < 0

      if ms > MAX_EXPIRATION_MS
        return Errors.argument("the expiration of a message is #{ms} ms, and it is at most #{MAX_EXPIRATION_MS}")
      end

      expiration = some("#{ms}")
    none -> nil
  end

  headers: Optional[Map[String, Frames.Value]] = none
  if message.headers.size > 0
    headers = some(message.headers)
  end

  delivery_mode: Optional[Int] = none
  if message.persistent
    delivery_mode = some(2)
  end

  properties = Content.Properties(
    content_type: message.content_type,
    headers: headers,
    delivery_mode: delivery_mode,
    correlation_id: message.correlation_id,
    reply_to: message.reply_to,
    expiration: expiration,
    message_id: message.message_id,
  )

  ok(Content.Content(body: message.body, properties: properties))
end

## The message of a content: the inverse of `of_message` for what a `Message` has. A `delivery_mode` of 2 is persistent
## and anything else is not; the properties that a `Message` does not have are dropped. An `expiration` that is not
## digits that fit an `Int` (another client may send any text) is none.
def message_of(content: Content.Content) -> Message
  properties = content.properties
  Message(
    body: content.body,
    content_type: properties.content_type,
    persistent: properties.delivery_mode == some(2),
    headers: properties.headers.unwrap_or({}),
    correlation_id: properties.correlation_id,
    reply_to: properties.reply_to,
    message_id: properties.message_id,
    expiration_ms: milliseconds(properties.expiration),
  )
end

## Whether the delivery came from the channel with this id and serial of the connection (the id of its session task).
def from?(delivery: Delivery, connection: Int, id: Int, serial: Int) -> Bool
  delivery.connection == connection and delivery.id == id and delivery.serial == serial
end

## The delivery of a `basic.get-ok` and its content: as a consumer's, with an empty consumer tag.
def get_delivery_of(found: Frames.GetOk, content: Content.Content, connection: Int, id: Int, serial: Int) -> Delivery
  Delivery(
    consumer_tag: "",
    delivery_tag: found.tag,
    redelivered: found.redelivered,
    exchange: found.exchange,
    routing_key: found.routing_key,
    message: message_of(content),
    connection: connection,
    id: id,
    serial: serial,
  )
end

## The delivery of a `basic.deliver` and its content, with the message as `message_of` gives it, for the channel `id`
## with its `serial` of the `connection` (the id of its session task, which no other connection of the run has).
def delivery_of(deliver: Frames.Deliver, content: Content.Content, connection: Int, id: Int, serial: Int) -> Delivery
  Delivery(
    consumer_tag: deliver.consumer_tag,
    delivery_tag: deliver.tag,
    redelivered: deliver.redelivered,
    exchange: deliver.exchange,
    routing_key: deliver.routing_key,
    message: message_of(content),
    connection: connection,
    id: id,
    serial: serial,
  )
end

private

DIGITS = "0123456789"

# The milliseconds of an `expiration`: digits only (no sign, no space), and a number that fits an `Int`.
def milliseconds(expiration: Optional[String]) -> Optional[Int]
  case expiration
    some(text) if not text.empty? and text.chars.all? { |letter| DIGITS.include?(letter) } ->
      case text.to_i
        ok(ms) -> some(ms)
        error(_) -> none
      end

    _ -> none
  end
end
