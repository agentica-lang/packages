import Errors from "../../src/errors"
import Failure from "../../src/protocol/failure"
import Frames from "../../src/protocol/frames"

# The reply codes and their kinds are the constants of amqp0-9-1.xml (and 312 of RabbitMQ); the kinds are the table of
# errors of the package.
struct Reply
  code: Int
  handshake: String
  connection: String
  channel: String
end

private

# The kind of the error that a close of the broker gives in a scope.
def kind_of(close: Frames.Close, scope: Failure.Scope) -> String
  failed: Result[Void] = Failure.of_close(close, scope)
  case failed
    error(e) -> e.kind
    ok(_) -> "ok"
  end
end

def test_a_reply_code_has_the_kind_of_its_scope() -> Result[Void]
  closed = ["amqp.closed.connection", "amqp.closed.channel"]
  replies = [
    Reply(code: 403, handshake: "amqp.auth", connection: closed[0], channel: "amqp.closed.access_refused"),
    Reply(code: 404, handshake: closed[0], connection: closed[0], channel: "amqp.closed.not_found"),
    Reply(code: 405, handshake: closed[0], connection: closed[0], channel: "amqp.closed.resource_locked"),
    Reply(code: 406, handshake: closed[0], connection: closed[0], channel: "amqp.closed.precondition_failed"),
    Reply(code: 311, handshake: closed[0], connection: closed[0], channel: closed[1]),
    Reply(code: 320, handshake: closed[0], connection: closed[0], channel: closed[1]),
    Reply(code: 530, handshake: closed[0], connection: closed[0], channel: closed[1]),
    Reply(code: 9999, handshake: closed[0], connection: closed[0], channel: closed[1]),
  ]

  for reply in replies
    close = Frames.Close(code: reply.code, text: "t", class_id: 0, method_id: 0)
    try Test.eq(kind_of(close, Failure.Scope.Handshake), reply.handshake)
    try Test.eq(kind_of(close, Failure.Scope.Connection), reply.connection)
    try Test.eq(kind_of(close, Failure.Scope.Channel), reply.channel)
  end

  ok()
end

# The reply text is the broker's: a control character, an escape sequence or a long text is never in the message as it
# came.
def test_the_message_of_a_close_holds_no_byte_of_the_broker_as_it_came() -> Result[Void]
  escape = String.from_code(27)
  text = "bad#{escape}[31m\né" + "x" * 200
  close = Frames.Close(code: 403, text: text, class_id: 0, method_id: 0)
  failed: Result[Void] = Failure.of_close(close, Failure.Scope.Channel)
  case failed
    error(e) ->
      try Test.eq(e.code, some(403))
      try Test.eq(e.kind, "amqp.closed.access_refused")
      try Test.eq(e.message.include?(escape), false)
      try Test.eq(e.message.include?("\n"), false)
      try Test.eq(e.message.include?("é"), false)
      try Test.assert(e.message.bytesize < 200, "the message is cut short")
      Test.assert(
        e.message.include?("403 ACCESS_REFUSED (bad?[31m??"),
        "the message names the code and shows the text",
      )
    ok(_) -> error("a close is not an error")
  end
end

# The text of a `connection.close` that the client sends fits a short string, ellipsis included, and has one form.
def test_the_reply_text_of_a_close_fits_255_bytes_with_its_ellipsis() -> Result[Void]
  try Test.eq(Failure.reply_text("amqp: a frame ends with 0xCF"), "a frame ends with 0xCF")
  try Test.eq(Failure.reply_text("no prefix"), "no prefix")
  for size in [252, 253, 254, 255, 256, 300, 1_000]
    shown = Failure.reply_text("amqp: " + "y" * size)
    try Test.assert(shown.bytesize <= 255, "a text of #{size} bytes gave #{shown.bytesize}")
  end

  long = Failure.reply_text("amqp: " + "y" * 300)
  try Test.eq(long.bytesize, 255)
  try Test.assert(long.end_with?("..."), "a cut text has no ellipsis")
  Test.eq(Failure.reply_text("amqp: " + "y" * 255).bytesize, 255)
end

# One test of `amqp.closed` finds every kind of a broker close, the ones of a code too.
def test_every_kind_of_a_close_is_under_amqp_closed() -> Result[Void]
  for code in [311, 320, 403, 404, 405, 406, 530, 9999]
    for scope in [Failure.Scope.Connection, Failure.Scope.Channel]
      failed: Result[Void] = Failure.of_close(Frames.Close(code: code, text: "", class_id: 0, method_id: 0), scope)
      case failed
        error(e) -> try Test.assert(e.is_a?("amqp.closed"), "#{e.kind} is not under amqp.closed")
        ok(_) -> return error("a close is not an error")
      end
    end
  end

  ok()
end

def shown(result: Result[Void]) -> String
  case result
    error(e) -> "#{e.kind} #{e.code} cause #{e.cause.map { |cause| "#{cause.kind} #{cause.code}" }}"
    ok(_) -> "ok"
  end
end

# The end of the connection with an error that is not a close of it (a timeout) is `amqp.closed.connection` with that
# error as the cause; a close keeps its kind and code. A closed channel takes the code of its cause when it has one.
def test_the_end_of_a_connection_and_a_closed_channel_name_their_cause() -> Result[Void]
  silent: Result[Void] = error("silent", kind: "amqp.timeout")
  forced: Result[Void] = error("forced", kind: "amqp.closed.connection", code: 320)
  coded: Result[Void] = error("not found", kind: "amqp.closed.not_found", code: 404)
  case silent
    error(timeout) ->
      try Test.eq(shown(Errors.ended(timeout)), "amqp.closed.connection none cause some(\"amqp.timeout none\")")
    ok(_) -> return error("a failure was expected")
  end

  case forced
    error(close) -> try Test.eq(shown(Errors.ended(close)), "amqp.closed.connection some(320) cause none")
    ok(_) -> return error("a failure was expected")
  end

  case coded
    error(close) ->
      try Test.eq(
        shown(Errors.closed_channel("the channel is closed", some(close))),
        "amqp.closed.channel some(404) cause some(\"amqp.closed.not_found some(404)\")",
      )
    ok(_) -> return error("a failure was expected")
  end

  case silent
    error(timeout) ->
      Test.eq(
        shown(Errors.closed_channel("the channel is closed", some(timeout))),
        "amqp.closed.channel none cause some(\"amqp.timeout none\")",
      )
    ok(_) -> error("a failure was expected")
  end
end

# A frame that breaks the protocol gets the reply code to tell the broker when it has none; one that has a code
# keeps it,
# and an error that is not a breach is as it was.
def test_coded_gives_a_code_only_to_a_protocol_error_that_has_none() -> Result[Void]
  bare: Result[Void] = Errors.protocol("a frame")
  own: Result[Void] = Errors.breach("a method", Failure.COMMAND_INVALID)
  other: Result[Void] = Errors.argument("a value")
  try Test.eq(shown(Failure.coded(bare, Failure.SYNTAX_ERROR)), "amqp.protocol some(502) cause none")
  try Test.eq(shown(Failure.coded(own, Failure.SYNTAX_ERROR)), "amqp.protocol some(503) cause none")
  try Test.eq(shown(Failure.coded(other, Failure.SYNTAX_ERROR)), "amqp.argument none cause none")
  Test.eq(shown(Failure.coded(ok(), Failure.SYNTAX_ERROR)), "ok")
end
