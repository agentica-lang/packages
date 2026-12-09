## The steps of wire.feature (the ones of handshake.feature are in handshake_steps.agc): the frames are written and
## read by the codec of `src/wire.agc`. A message is spelled in words (`ping`, `bye done`, `mail jobs hello`) and what
## a step reads is kept as a JSON line of the context.

import BDD from "std/bdd"
import Binary from "std/binary"
import HandshakeSteps from "handshake_steps"
import NodesSteps from "nodes_steps"
import Types from "../src/types"
import Wire from "../src/wire"

def main() -> Void
  BDD.run(
    HandshakeSteps.steps() +
    NodesSteps.steps() +
    [
      BDD.step("a node writes the message {string}", &writes_message),
      BDD.step("another node reads {string}", &reads_message),
      BDD.step("a node reads the greeting {string}", &reads_greeting),
      BDD.step("a node reads the greeting that a node writes", &reads_own_greeting),
      BDD.step("a frame says it has {int} bytes and the limit is {int}", &frame_says),
      BDD.step("the reader returns the length {int}", &returns_length),
      BDD.step("a node writes a mail of {int} bytes for the mailbox {string} with a limit of {int}", &writes_big_mail),
      BDD.step("a node writes a mail for a mailbox of {int} bytes", &writes_mailbox),
      BDD.step("the frame loses its last {int} bytes", &loses_bytes),
      BDD.step("the frame gets {int} more bytes", &gets_bytes),
      BDD.step("the frame is cut to its first {int} bytes", &is_cut),
      BDD.step("a node decodes the payload {string}", &reads_kind),
      BDD.step("a node reads a frame with the payload {string}", &reads_framed_kind),
      BDD.step("another node refuses it as {string}", &frame_refused_as),
      BDD.step("it is refused as {string}", &refused_as),
      BDD.step("it is accepted", &accepted),
      BDD.step("it is ignored as {int}", &ignored),
    ],
  )
end

private

FRAME = "frame"
OUTCOME = "outcome"

# What a step read: whether it was accepted, the text of the message or the kind of the error.
struct Outcome
  accepted: Bool
  text: String
  kind: String
end

def message_of(spelled: String) -> Types.Message
  words = spelled.split(" ")
  case words[0]
    "ping" -> Types.Message.Ping
    "pong" -> Types.Message.Pong
    "welcome" -> Types.Message.Welcome(none)
    "bye" -> Types.Message.Bye(words.drop(1).join(" "))
    "mail-hex" -> Types.Message.Mail(words[1], OpenSSL.Digest.hexdecode(words[2]).unwrap!)
    _ -> Types.Message.Mail(words[1], words.drop(2).join(" ").bytes)
  end
end

def spelled(message: Types.Message) -> String
  case message
    Types.Message.Ping -> "ping"
    Types.Message.Pong -> "pong"
    Types.Message.Welcome(_) -> "welcome"
    Types.Message.Hello(node, _, _) -> "hello #{node}"
    Types.Message.Challenge(node, _, _) -> "challenge #{node}"
    Types.Message.Proof(_) -> "proof"
    Types.Message.Bye(reason) -> "bye #{reason}".strip
    Types.Message.Mail(mailbox, body) -> "mail-hex #{mailbox} #{OpenSSL.Digest.hexencode(body)}"
    Types.Message.Groups(version, memberships) -> "groups #{version} #{memberships.size}"
    Types.Message.Address(address) -> "address #{address}"
    Types.Message.AskMembers -> "ask members"
    Types.Message.Members(members) -> "members #{members.size}"
    Types.Message.Ignored(kind) -> "ignored #{kind}"
  end
end

def keep_frame(ctx: BDD.Context, frame: Bytes) -> BDD.Context
  BDD.set(ctx, FRAME, JSON.from(OpenSSL.Digest.hexencode(frame)))
end

def frame_of(ctx: BDD.Context) -> Bytes
  OpenSSL.Digest.hexdecode(JSON.string(BDD.get(ctx, FRAME).unwrap!).unwrap!).unwrap!
end

def keep_outcome(ctx: BDD.Context, outcome: Outcome) -> BDD.Context = BDD.set(ctx, OUTCOME, JSON.from(outcome))

def outcome_of(ctx: BDD.Context) -> Outcome = Outcome.codec.decode(BDD.get(ctx, OUTCOME).unwrap!).unwrap!

def read_outcome(result: Result[Types.Message]) -> Outcome
  case result
    ok(message) -> Outcome(accepted: true, text: spelled(message), kind: "")
    error(e) -> Outcome(accepted: false, text: "", kind: e.kind)
  end
end

def check_outcome[T](result: Result[T]) -> Outcome
  case result
    ok(_) -> Outcome(accepted: true, text: "", kind: "")
    error(e) -> Outcome(accepted: false, text: "", kind: e.kind)
  end
end

def writes_message(ctx: BDD.Context, args: List[String]) -> BDD.Context
  keep_frame(ctx, Wire.encode(message_of(args[0])).unwrap!)
end

def reads_message(ctx: BDD.Context, args: List[String]) -> BDD.Context
  actual = Wire.read(frame_of(ctx), Types.MAX_FRAME_BYTES)
  BDD.assert(ctx, actual == ok(message_of(args[0])), "read #{actual} and not #{args[0]}")
end

def reads_greeting(ctx: BDD.Context, args: List[String]) -> BDD.Context
  keep_outcome(ctx, check_outcome(Wire.check_preamble(args[0].bytes)))
end

def reads_own_greeting(ctx: BDD.Context, _args: List[String]) -> BDD.Context
  keep_outcome(ctx, check_outcome(Wire.check_preamble(Wire.preamble())))
end

def frame_says(ctx: BDD.Context, args: List[String]) -> BDD.Context
  header = Binary.write_u32_be(args[0].to_i!.to_uint32!)
  outcome = case Wire.frame_length(header, args[1].to_i!)
    ok(length) -> Outcome(accepted: true, text: length.to_s, kind: "")
    error(e) -> Outcome(accepted: false, text: "", kind: e.kind)
  end

  keep_outcome(ctx, outcome)
end

def returns_length(ctx: BDD.Context, args: List[String]) -> BDD.Context
  outcome = outcome_of(ctx)
  BDD.assert(ctx, outcome.accepted and outcome.text == args[0], "got length #{outcome.text} (#{outcome.kind})")
end

def writes_big_mail(ctx: BDD.Context, args: List[String]) -> BDD.Context
  body = Bytes.from_list((1..args[0].to_i!).map { |_| 7 }).unwrap!
  message = Types.Message.Mail(args[1], body)
  keep_outcome(ctx, check_outcome(Wire.encode(message, args[2].to_i!)))
end

def writes_mailbox(ctx: BDD.Context, args: List[String]) -> BDD.Context
  mailbox = (1..args[0].to_i!).map { |_| "a" }.join("")
  keep_outcome(ctx, check_outcome(Wire.encode(Types.Message.Mail(mailbox, "x".bytes))))
end

def loses_bytes(ctx: BDD.Context, args: List[String]) -> BDD.Context
  frame = frame_of(ctx)
  keep_frame(ctx, frame.take(frame.size - args[0].to_i!))
end

def gets_bytes(ctx: BDD.Context, args: List[String]) -> BDD.Context
  keep_frame(ctx, frame_of(ctx) + Bytes.from_list((1..args[0].to_i!).map { |_| 0 }).unwrap!)
end

def is_cut(ctx: BDD.Context, args: List[String]) -> BDD.Context = keep_frame(ctx, frame_of(ctx).take(args[0].to_i!))

def reads_kind(ctx: BDD.Context, args: List[String]) -> BDD.Context
  payload = OpenSSL.Digest.hexdecode(args[0]).unwrap!
  keep_outcome(ctx, read_outcome(Wire.decode(payload)))
end

def reads_framed_kind(ctx: BDD.Context, args: List[String]) -> BDD.Context
  payload = OpenSSL.Digest.hexdecode(args[0]).unwrap!
  frame = Binary.frame(payload).unwrap!
  keep_outcome(ctx, read_outcome(Wire.read(frame, Types.MAX_FRAME_BYTES)))
end

def refused_as(ctx: BDD.Context, args: List[String]) -> BDD.Context = refused(ctx, outcome_of(ctx), args[0])

def frame_refused_as(ctx: BDD.Context, args: List[String]) -> BDD.Context
  refused(ctx, read_outcome(Wire.read(frame_of(ctx), Types.MAX_FRAME_BYTES)), args[0])
end

def refused(ctx: BDD.Context, outcome: Outcome, kind: String) -> BDD.Context
  BDD.assert(ctx, not outcome.accepted and outcome.kind == kind, "got #{outcome.kind} and not #{kind}")
end

def accepted(ctx: BDD.Context, _args: List[String]) -> BDD.Context
  outcome = outcome_of(ctx)
  BDD.assert(ctx, outcome.accepted and not outcome.text.start_with?("ignored"), "refused as #{outcome.kind}")
end

def ignored(ctx: BDD.Context, args: List[String]) -> BDD.Context
  outcome = outcome_of(ctx)
  BDD.assert(ctx, outcome.accepted and outcome.text == "ignored #{args[0]}", "read #{outcome.text} (#{outcome.kind})")
end
