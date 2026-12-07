import Failure from "../src/failure"
import Types from "../src/types"

# The reply codes and their kinds are the constants of amqp0-9-1.xml (and 312 of RabbitMQ); the kinds are the table of
# errors of the package.
struct Reply
  code: Int
  handshake: String
  connection: String
  channel: String
end

private

def test_a_reply_code_has_the_kind_of_its_scope() -> Result[Void]
  closed = ["amqp.closed.connection", "amqp.closed.channel"]
  replies = [
    Reply(code: 403, handshake: "amqp.auth", connection: closed[0], channel: "amqp.access_refused"),
    Reply(code: 404, handshake: closed[0], connection: closed[0], channel: "amqp.not_found"),
    Reply(code: 405, handshake: closed[0], connection: closed[0], channel: "amqp.resource_locked"),
    Reply(code: 406, handshake: closed[0], connection: closed[0], channel: "amqp.precondition_failed"),
    Reply(code: 311, handshake: closed[0], connection: closed[0], channel: closed[1]),
    Reply(code: 320, handshake: closed[0], connection: closed[0], channel: closed[1]),
    Reply(code: 530, handshake: closed[0], connection: closed[0], channel: closed[1]),
    Reply(code: 9999, handshake: closed[0], connection: closed[0], channel: closed[1]),
  ]

  for reply in replies
    try Test.eq(Failure.kind_of(reply.code, Failure.Scope.Handshake), reply.handshake)
    try Test.eq(Failure.kind_of(reply.code, Failure.Scope.Connection), reply.connection)
    try Test.eq(Failure.kind_of(reply.code, Failure.Scope.Channel), reply.channel)
  end

  ok()
end

# The reply text is the broker's: a control character, an escape sequence or a long text is never in the message as it
# came.
def test_the_message_of_a_close_holds_no_byte_of_the_broker_as_it_came() -> Result[Void]
  escape = String.from_code(27)
  text = "bad#{escape}[31m\né" + "x" * 200
  close = Types.Close(code: 403, text: text, class_id: 0, method_id: 0)
  failed: Result[Void] = Failure.of_close(close, Failure.Scope.Channel)
  case failed
    error(e) ->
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
