import Frames from "protocol/frames"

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
