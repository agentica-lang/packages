## The error of a `connection.close` or `channel.close` from the broker, by reply code. The kinds are the ones of the
## package: a caller tests `e.is_a?("amqp.closed")` (every kind of a close, the code-specific ones too) and reads
## `e.code`, never the message. The reply text is the broker's and may hold any character, so the message shows it as
## printable ASCII, cut short.

import Errors from "../errors"
import Frames from "frames"

## The reply codes of `amqp0-9-1.xml`, with 312 of RabbitMQ (a message that cannot be routed): the only home of the
## numbers. The ones that this client tells the broker are those of a breach (`Errors.breach`): 501 and 502 for a frame
## and a payload that do not parse, 503 and 504 for a method or a message with no place, 505 for a frame out of turn, 406
## for a confirm of a tag that was never published, and 540 for a class or a method that it does not know.
REPLY_SUCCESS = 200
CONTENT_TOO_LARGE = 311
NO_ROUTE = 312
NO_CONSUMERS = 313
CONNECTION_FORCED = 320
INVALID_PATH = 402
ACCESS_REFUSED = 403
NOT_FOUND = 404
RESOURCE_LOCKED = 405
PRECONDITION_FAILED = 406
FRAME_ERROR = 501
SYNTAX_ERROR = 502
COMMAND_INVALID = 503
CHANNEL_ERROR = 504
UNEXPECTED_FRAME = 505
RESOURCE_ERROR = 506
NOT_ALLOWED = 530
NOT_IMPLEMENTED = 540
INTERNAL_ERROR = 541

# The channel errors that have a kind of their own: the kind of each.
CHANNEL_KINDS = {
  ACCESS_REFUSED: Errors.CLOSED_ACCESS_REFUSED,
  NOT_FOUND: Errors.CLOSED_NOT_FOUND,
  RESOURCE_LOCKED: Errors.CLOSED_RESOURCE_LOCKED,
  PRECONDITION_FAILED: Errors.CLOSED_PRECONDITION_FAILED,
}
# The names of the codes.
NAMES = {
  REPLY_SUCCESS: "REPLY_SUCCESS",
  CONTENT_TOO_LARGE: "CONTENT_TOO_LARGE",
  NO_ROUTE: "NO_ROUTE",
  NO_CONSUMERS: "NO_CONSUMERS",
  CONNECTION_FORCED: "CONNECTION_FORCED",
  INVALID_PATH: "INVALID_PATH",
  ACCESS_REFUSED: "ACCESS_REFUSED",
  NOT_FOUND: "NOT_FOUND",
  RESOURCE_LOCKED: "RESOURCE_LOCKED",
  PRECONDITION_FAILED: "PRECONDITION_FAILED",
  FRAME_ERROR: "FRAME_ERROR",
  SYNTAX_ERROR: "SYNTAX_ERROR",
  COMMAND_INVALID: "COMMAND_INVALID",
  CHANNEL_ERROR: "CHANNEL_ERROR",
  UNEXPECTED_FRAME: "UNEXPECTED_FRAME",
  RESOURCE_ERROR: "RESOURCE_ERROR",
  NOT_ALLOWED: "NOT_ALLOWED",
  NOT_IMPLEMENTED: "NOT_IMPLEMENTED",
  INTERNAL_ERROR: "INTERNAL_ERROR",
}

## What was closed: the connection while it opens (a refused login is `amqp.auth`), the open connection, or a channel.
enum Scope
  Handshake
  Connection
  Channel
end

## The error for a close from the broker, with the reply code as its `code`.
def of_close[T](close: Frames.Close, scope: Scope) -> Result[T]
  name = NAMES.get(close.code, "UNKNOWN")
  error(
    "amqp: the broker closed the #{what(scope)}: #{close.code} #{name} (#{printable(close.text)})",
    kind: kind_of(close.code, scope),
    code: close.code,
  )
end

## A byte for a message, in one form (`0xCE`): bytes from a peer never go into a message as they are.
def hex(octet: Int) -> String = "0x" + OpenSSL.Digest.hexencode(Bytes.from_list([octet]).unwrap!).upcase

## A text from a peer as it may go into a message: printable ASCII only, anything else shown as `?`, cut at
## `max_bytes` (100 by default) with `...` after it.
def printable(text: String, max_bytes: Int = MAX_SHOWN) -> String
  octets = text.bytes.to_a
  shown = String.from_bytes(Bytes.from_list(octets.take(max_bytes).map { |octet| visible(octet) }).unwrap!).unwrap!
  return shown + "..." if octets.size > max_bytes

  shown
end

## The text of a `connection.close` that this client sends for an error of its own: the message without the `amqp: `
## prefix, as printable ASCII, and at most 255 bytes with the `...` that a cut adds (a reply text is a short string, and
## a longer one would make the frame fail to encode).
def reply_text(message: String) -> String
  text = message
  if message.start_with?(MESSAGE_PREFIX)
    text = message.slice(MESSAGE_PREFIX.length, message.length - MESSAGE_PREFIX.length)
  end

  printable(text, MAX_REPLY_BYTES - ELLIPSIS_BYTES)
end

## The error of `result` with the reply code to tell the broker: an `amqp.protocol` error that has none gets `code`, and
## any other result is as it was.
def coded[T](result: Result[T], code: Int) -> Result[T]
  case result
    ok(value) -> ok(value)
    error(e) if e.is_a?(Errors.PROTOCOL) -> error(e.message, kind: e.kind, code: e.code.unwrap_or(code))
    error(e) -> error(e)
  end
end

private

MAX_SHOWN = 100
MAX_REPLY_BYTES = 255
ELLIPSIS_BYTES = 3
MESSAGE_PREFIX = "amqp: "
QUESTION_MARK = 63

# The kind of the error for a reply code in a scope. A code in the channel scope with no kind of its own, and every
# code of the connection scopes, is a closed channel or a closed connection.
def kind_of(code: Int, scope: Scope) -> String
  case scope
    Scope.Handshake ->
      return Errors.AUTH if code == ACCESS_REFUSED

      Errors.CLOSED_CONNECTION
    Scope.Connection -> Errors.CLOSED_CONNECTION
    Scope.Channel -> CHANNEL_KINDS.get(code, Errors.CLOSED_CHANNEL)
  end
end

def what(scope: Scope) -> String
  case scope
    Scope.Handshake -> "connection while it opened"
    Scope.Connection -> "connection"
    Scope.Channel -> "channel"
  end
end

def visible(octet: Int) -> Int
  return octet if octet >= 32 and octet < 127

  QUESTION_MARK
end
