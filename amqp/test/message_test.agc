import Content from "../src/protocol/content"
import Frames from "../src/protocol/frames"
import Hex from "support/hex"
import Messages from "../src/message"

# What `publish` gives is what the broker reads, and what is read comes back as the message: a `Message` goes through
# its properties and the codec of the content header and returns equal, for a message with every field, one with none,
# a persistent one and one with an empty table of headers (which is not sent, so it is the same as none).
def test_a_message_goes_through_its_properties_and_the_codec_and_back() -> Result[Void]
  full = Messages.Message(
    body: "b".bytes,
    content_type: some("text/plain"),
    persistent: true,
    headers: {"n": Frames.Value.Int64(7), "s": Frames.Value.Text("t")},
    correlation_id: some("c"),
    reply_to: some("r"),
    message_id: some("m"),
    expiration_ms: some(60_000),
  )

  messages = [full, Messages.Message(body: "".bytes), Messages.Message(body: "x".bytes, persistent: true)]
  for message in messages
    content = Messages.of_message(message).unwrap!
    header = Content.Header(body_size: content.body.size, properties: content.properties)
    again = Messages.message_of(
      Content.Content(
        body: content.body,
        properties: (try Content.decode_header(try Content.encode_header(header))).properties,
      ),
    )

    try Test.eq(again, message)
  end

  try Test.eq(Messages.of_message(full).unwrap!.properties.delivery_mode, some(2))
  try Test.eq(Messages.of_message(Messages.Message(body: "".bytes)).unwrap!.properties, Content.Properties())
  try Test.eq(Messages.of_message(Messages.Message(body: "".bytes, persistent: true)).unwrap!.properties.headers, none)
  try Test.eq(Messages.of_message(full).unwrap!.properties.expiration, some("60000"))
  # A delivery mode that is not 2 is not persistent, and the properties that a message has not are dropped.
  odd = Content.Properties(delivery_mode: some(1), priority: some(5), app_id: some("a"))
  Test.eq(Messages.message_of(Content.Content(body: "".bytes, properties: odd)), Messages.Message(body: "".bytes))
end

# The time to live of a message is `expiration_ms`, sent as digits: 0 and 315360000000 (ten years, the most that
# RabbitMQ 4.2.9 takes) are allowed, and a negative one or a larger one is refused at the edge. What a delivery has
# under `expiration` is milliseconds only when it is digits that fit (another client may send any text, which is none
# and not an error).
def test_the_expiration_of_a_message_is_milliseconds_as_digits() -> Result[Void]
  zero = Messages.Message(body: "".bytes, expiration_ms: some(0))
  try Test.eq(Messages.of_message(zero).unwrap!.properties.expiration, some("0"))
  try Test.eq(
    Hex.outcome(Messages.of_message(Messages.Message(body: "".bytes, expiration_ms: some(-1)))),
    "amqp.argument",
  )

  most = Messages.Message(body: "".bytes, expiration_ms: some(Messages.MAX_EXPIRATION_MS))
  try Test.eq(Messages.of_message(most).unwrap!.properties.expiration, some("315360000000"))
  over = Messages.Message(body: "".bytes, expiration_ms: some(Messages.MAX_EXPIRATION_MS + 1))
  try Test.eq(Hex.outcome(Messages.of_message(over)), "amqp.argument")
  for text in ["60000", "007"]
    properties = Content.Properties(expiration: some(text))
    expected = text.to_i.unwrap!
    try Test.eq(
      Messages.message_of(Content.Content(body: "".bytes, properties: properties)).expiration_ms,
      some(expected),
    )
  end

  for odd in ["", "-5", "1.5", " 5", "5 ", "abc", "99999999999999999999"]
    properties = Content.Properties(expiration: some(odd))
    try Test.eq(Messages.message_of(Content.Content(body: "".bytes, properties: properties)).expiration_ms, none)
  end

  ok()
end

# A delivery has what the broker said of it, and the message as `message_of` gives it (the properties that a `Message`
# has, and not the others).
def test_a_delivery_has_the_words_of_the_broker_and_the_message_of_its_content() -> Result[Void]
  deliver = Frames.Deliver(consumer_tag: "c", tag: 12, redelivered: true, exchange: "x", routing_key: "k")
  properties = Content.Properties(message_id: some("m1"), delivery_mode: some(2), expiration: some("5000"))
  content = Content.Content(body: "hi".bytes, properties: properties)
  delivery = Messages.delivery_of(deliver, content, 5, 3, 8)
  try Test.eq([delivery.consumer_tag, delivery.exchange, delivery.routing_key], ["c", "x", "k"])

  try Test.eq(delivery.delivery_tag, 12)
  try Test.eq(delivery.redelivered, true)
  try Test.eq(
    delivery.message,
    Messages.Message(body: "hi".bytes, persistent: true, message_id: some("m1"), expiration_ms: some(5000)),
  )

  # The channel that it came from: the connection, the id and the serial, all three.
  try Test.eq(Messages.from?(delivery, 5, 3, 8), true)
  try Test.eq(Messages.from?(delivery, 5, 3, 9), false)
  try Test.eq(Messages.from?(delivery, 5, 4, 8), false)
  Test.eq(Messages.from?(delivery, 6, 3, 8), false)
end
