## The error of a `connection.close` or `channel.close` from the broker, by reply code. The kinds are the ones of the
## package: a caller tests `e.is_a?("amqp.closed")` (every kind of a close, the code-specific ones too) and reads
## `e.code`, never the message. The reply text is the broker's and may hold any character, so the message shows it as
## printable ASCII, cut short.

import Errors from "../errors"
import Frames from "../protocol/frames"

ACCESS_REFUSED = 403
# The channel errors that have a kind of their own: the reply codes of the specification and the kind of each.
CHANNEL_KINDS = {
  403: Errors.CLOSED_ACCESS_REFUSED,
  404: Errors.CLOSED_NOT_FOUND,
  405: Errors.CLOSED_RESOURCE_LOCKED,
  406: Errors.CLOSED_PRECONDITION_FAILED,
}
# The names of the constants of amqp0-9-1.xml, with 312 of RabbitMQ (a message that cannot be routed).
NAMES = {
  200: "REPLY_SUCCESS",
  311: "CONTENT_TOO_LARGE",
  312: "NO_ROUTE",
  313: "NO_CONSUMERS",
  320: "CONNECTION_FORCED",
  402: "INVALID_PATH",
  403: "ACCESS_REFUSED",
  404: "NOT_FOUND",
  405: "RESOURCE_LOCKED",
  406: "PRECONDITION_FAILED",
  501: "FRAME_ERROR",
  502: "SYNTAX_ERROR",
  503: "COMMAND_INVALID",
  504: "CHANNEL_ERROR",
  505: "UNEXPECTED_FRAME",
  506: "RESOURCE_ERROR",
  530: "NOT_ALLOWED",
  540: "NOT_IMPLEMENTED",
  541: "INTERNAL_ERROR",
}

## What was closed: the connection while it opens (a refused login is `amqp.auth`), the open connection, or a channel.
enum Scope
  Handshake
  Connection
  Channel
end

## The kind of the error for a reply code in a scope. A code in the channel scope with no kind of its own, and every
## code of the connection scopes, is a closed channel or a closed connection.
def kind_of(code: Int, scope: Scope) -> String
  case scope
    Scope.Handshake ->
      return Errors.AUTH if code == ACCESS_REFUSED

      Errors.CLOSED_CONNECTION
    Scope.Connection -> Errors.CLOSED_CONNECTION
    Scope.Channel -> CHANNEL_KINDS.get(code, Errors.CLOSED_CHANNEL)
  end
end

## The error for a close from the broker, with the reply code as its `code`.
def of_close[T](close: Frames.Close, scope: Scope) -> Result[T]
  name = NAMES.get(close.code, "UNKNOWN")
  error(
    "amqp: the broker closed the #{what(scope)}: #{close.code} #{name} (#{Errors.printable(close.text)})",
    kind: kind_of(close.code, scope),
    code: close.code,
  )
end

private

def what(scope: Scope) -> String
  case scope
    Scope.Handshake -> "connection while it opened"
    Scope.Connection -> "connection"
    Scope.Channel -> "channel"
  end
end
