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
# There is no free channel id: all of `channel_max` (or of the most that the client keeps) are in use.
LIMIT = "amqp.limit"
# The broker closed the connection or a channel: every kind below is under `amqp.closed`, and the error has the reply
# code as its `code`.
CLOSED_CONNECTION = "amqp.closed.connection"
CLOSED_CHANNEL = "amqp.closed.channel"
CLOSED_ACCESS_REFUSED = "amqp.closed.access_refused"
CLOSED_NOT_FOUND = "amqp.closed.not_found"
CLOSED_RESOURCE_LOCKED = "amqp.closed.resource_locked"
CLOSED_PRECONDITION_FAILED = "amqp.closed.precondition_failed"

def protocol[T](message: String) -> Result[T] = error("amqp: #{message}", kind: PROTOCOL)

## The broker broke the protocol in a way that is told to it with a reply code.
def breach[T](message: String, code: Int) -> Result[T] = error("amqp: #{message}", kind: PROTOCOL, code: code)

def limit[T](message: String) -> Result[T] = error("amqp: #{message}", kind: LIMIT)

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

## A call on a channel that is closed, or that closes: the error that closed it, when there is one, is the `cause`, and
## its reply code is the `code`.
def closed_channel[T](message: String, cause: Optional[Error]) -> Result[T]
  case cause
    some(why) -> closed_channel_by(message, why)
    none -> error("amqp: #{message}", kind: CLOSED_CHANNEL)
  end
end

## The connection ended: `e` itself when it is a close of the connection (it has the reply code), else a close of the
## connection with `e` as the cause.
def ended[T](e: Error) -> Result[T]
  return error(e) if e.is_a?(CLOSED_CONNECTION)

  closed_by("the connection ended", e)
end

private

def closed_channel_by[T](message: String, cause: Error) -> Result[T]
  case cause.code
    some(code) -> error("amqp: #{message}", kind: CLOSED_CHANNEL, code: code, cause: cause)
    none -> error("amqp: #{message}", kind: CLOSED_CHANNEL, cause: cause)
  end
end
