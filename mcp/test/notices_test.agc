import Handling from "../src/context"
import Notices from "../src/notices"
import {Message} from "../src/jsonrpc"

def test_what_a_handler_tells_comes_back_as_notices_of_its_request() -> Result[Void]
  params = Notices.with_token(JSON.object({"name": JSON.from("work")}), 7)
  token = JSON.get(try JSON.get(params, "_meta"), "progressToken")
  try Test.eq([JSON.get(params, "name"), token], [ok(JSON.from("work")), ok(JSON.from(7))])

  sent: Channel[Message] = Channel.new(8)
  context = Handling.context(some(token.unwrap!), "debug", "k", ATS.new(), ->(m: Message) { kept(sent, m) })
  Handling.progress(context, 1.0, 2.0, "half way")
  Handling.progress(context, 3.0)
  Handling.log(context, "info", JSON.from("working"), "peer")
  heard = [read(sent, 7), read(sent, 7), read(sent, 7)]
  try Test.eq(
    heard,
    [
      some(Notices.Notice.Progressed(Notices.Progress(progress: 1.0, total: some(2.0), message: "half way"))),
      some(Notices.Notice.Progressed(Notices.Progress(progress: 3.0))),
      some(Notices.Notice.Logged(Notices.LogEntry(level: "info", logger: "peer", data: JSON.from("working")))),
    ],
  )

  Handling.progress(context, 1.0)
  Test.eq(read(sent, 8), none)
end

private

def kept(sent: Channel[Message], message: Message) -> Void
  _ = sent.send(message, 0)
end

def read(sent: Channel[Message], token: Int) -> Optional[Notices.Notice]
  case sent.recv(1000)
    ok(Message.Notification(note)) -> Notices.notice(note, token)
    _ -> none
  end
end
