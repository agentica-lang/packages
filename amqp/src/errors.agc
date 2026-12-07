## The kinds of the errors of the package. A caller branches on the kind, never on the message.

# The peer broke the protocol: a bad frame, a bad length, an unknown tag.
PROTOCOL = "amqp.protocol"
# A frame or a table over the limit, found before it is sent.
TOO_LARGE = "amqp.too_large"
# The caller gave a value that cannot be written.
ARGUMENT = "amqp.argument"
# The broker refused the login while the connection opened (reply code 403).
AUTH = "amqp.auth"
# The socket could not be opened.
CONNECT = "amqp.connect"
# The connection did not open, or a close was not answered, in the time given.
TIMEOUT = "amqp.timeout"
# The broker closed the connection or a channel: every kind below is under `amqp.closed`, and the error has the reply
# code as its `code`.
CLOSED_CONNECTION = "amqp.closed.connection"
CLOSED_CHANNEL = "amqp.closed.channel"
CLOSED_ACCESS_REFUSED = "amqp.closed.access_refused"
CLOSED_NOT_FOUND = "amqp.closed.not_found"
CLOSED_RESOURCE_LOCKED = "amqp.closed.resource_locked"
CLOSED_PRECONDITION_FAILED = "amqp.closed.precondition_failed"

## A byte for a message, in one form (`0xCE`): bytes from a peer never go into a message as they are.
def hex(octet: Int) -> String = "0x" + OpenSSL.Digest.hexencode(Bytes.from_list([octet]).unwrap!).upcase

def protocol[T](message: String) -> Result[T] = error("amqp: #{message}", kind: PROTOCOL)

def too_large[T](what: String, size: Int, max_bytes: Int) -> Result[T]
  error("amqp: #{what} of #{size} bytes is over the limit of #{max_bytes}", kind: TOO_LARGE)
end

def argument[T](message: String) -> Result[T] = error("amqp: #{message}", kind: ARGUMENT)

def timeout[T](message: String) -> Result[T] = error("amqp: #{message}", kind: TIMEOUT)

def connect_failed[T](message: String, cause: Error) -> Result[T]
  error("amqp: #{message}", kind: CONNECT, cause: cause)
end

## The connection is closed with no word from the broker: the socket ended, or the peer went silent.
def closed[T](message: String) -> Result[T] = error("amqp: #{message}", kind: CLOSED_CONNECTION)

def closed_by[T](message: String, cause: Error) -> Result[T]
  error("amqp: #{message}", kind: CLOSED_CONNECTION, cause: cause)
end

## A text from a peer as it may go into a message: printable ASCII only, anything else shown as `?`, cut at
## `max_bytes` (100 by default) with `...` after it.
def printable(text: String, max_bytes: Int = MAX_SHOWN) -> String
  octets = text.bytes.to_a
  shown = String.from_bytes(Bytes.from_list(octets.take(max_bytes).map { |octet| visible(octet) }).unwrap!).unwrap!
  return shown + "..." if octets.size > max_bytes

  shown
end

private

MAX_SHOWN = 100
QUESTION_MARK = 63

def visible(octet: Int) -> Int
  return octet if octet >= 32 and octet < 127

  QUESTION_MARK
end
