import Prop from "pkg/prop/prop"
import Log from "../src/core/log"
import Rpc from "../src/core/rpc"
import Types from "../src/types"

private

struct Cut
  append: Rpc.AppendEntries
  max_bytes: Int
end

# What a member of the version before this one (0.2.0) sends: an AppendReply with no `uid`.
struct OldReply
  term: Int
  success: Bool
  match_index: Int
  round: Int
  version: Int
end

enum OldMessage
  Appended(OldReply)
end

struct NewReply
  term: Int
  success: Bool
  match_index: Int
  round: Int
  version: Int
  uid: String
end

enum NewMessage
  Appended(NewReply)
end

struct NewEnvelope
  group: String
  from: String
  message: NewMessage
end

struct OldEnvelope
  group: String
  from: String
  message: OldMessage
end

def must(condition: Bool, text: String) -> Result[Void]
  return ok() if condition

  error(text)
end

def kinds() -> Prop.Gen[Types.EntryKind]
  Prop.one_of([Types.EntryKind.Command, Types.EntryKind.Noop, Types.EntryKind.Config, Types.EntryKind.Version])
end

# Entries with consecutive indexes from `first`, and data of up to 40 bytes.
def entries(first: Int) -> Prop.Gen[List[Types.Entry]]
  one = Prop.pair(Prop.int(1, 5), Prop.pair(kinds(), Prop.bytes(0, 30)))
  Prop.map_shown(Prop.list(one, 8), ->(list) { JSON.encode(list.map(->(e) { e.index })) }) do |items|
    (0...items.size).map(
      ->(k) {
        Types.Entry(index: first + k, term: items[k].first, kind: items[k].second.first, data: items[k].second.second)
      },
    )
  end
end

def numbers() -> Prop.Gen[Int] = Prop.int(0, 1_000_000_000_000)

def names() -> Prop.Gen[String] = Prop.one_of(["a", "node-2@host", "ñ", ""])

def shown(list: List[Types.Entry]) -> String
  list.map(->(e) { "#{e.index}:#{e.term}:#{e.kind}:#{e.data.to_a}" }).join(" ")
end

def show_append(a: Rpc.AppendEntries) -> String
  "term #{a.term} prev #{a.prev_index}/#{a.prev_term} [#{shown(a.entries)}]"
end

def show_envelope(e: Rpc.Envelope) -> String
  body = case e.message
    Rpc.Message.Append(a) -> show_append(a)
    _ -> "#{e.message}"
  end

  "#{e.group} from #{e.from}: #{body}"
end

def appends() -> Prop.Gen[Rpc.AppendEntries]
  head = Prop.pair(numbers(), Prop.pair(names(), Prop.pair(numbers(), numbers())))
  Prop.map_shown(Prop.pair(head, Prop.pair(entries(1), Prop.pair(numbers(), numbers()))), &show_append) do |p|
    Rpc.AppendEntries(
      term: p.first.first,
      leader: p.first.second.first,
      prev_index: p.first.second.second.first,
      prev_term: p.first.second.second.second,
      entries: p.second.first,
      leader_commit: p.second.second.first,
      round: p.second.second.second,
    )
  end
end

# A read, or by the size of the bytes a command, an addition or a removal.
def ask_of(read: Bool, bytes: Bytes) -> Rpc.Ask
  if read
    Rpc.Ask.Read
  elsif bytes.size % 3 == 1
    Rpc.Ask.Edit(Types.Edit.Add("n#{bytes.size}", "u#{bytes.size}"))
  elsif bytes.size % 3 == 2
    Rpc.Ask.Edit(Types.Edit.Remove("n#{bytes.size}"))
  else
    Rpc.Ask.Command(bytes)
  end
end

def answer_of(kind: Int, number: Int, bytes: Bytes) -> Rpc.Answer
  if kind == 0
    Rpc.Answer.Reply(bytes)
  elsif kind == 1
    Rpc.Answer.Index(number)
  else
    Rpc.Answer.Failed(Types.KINDS.to_a[number % Types.KINDS.size])
  end
end

# One generator for the messages: a number picks which, and the fields are drawn for all of them.
def messages() -> Prop.Gen[Rpc.Message]
  fields = Prop.pair(Prop.pair(numbers(), numbers()), Prop.pair(numbers(), Prop.pair(names(), Prop.bool())))
  rest = Prop.pair(appends(), Prop.pair(Prop.bytes(0, 30), Prop.int(0, 2)))
  Prop.map_shown(Prop.pair(Prop.int(0, 7), Prop.pair(fields, rest)), ->(m) { "#{m}" }) do |p|
    n = p.second.first
    term = n.first.first
    case p.first
      0 ->
        Rpc.Message.Request(
          Rpc.RequestVote(
            term: term,
            candidate: n.second.second.first,
            last_log_index: n.first.second,
            last_log_term: n.second.first,
            uid: n.second.second.first,
          ),
        )
      1 -> Rpc.Message.Voted(Rpc.VoteReply(term: term, granted: n.second.second.second, uid: n.second.second.first))
      2 ->
        Rpc.Message.Appended(
          Rpc.AppendReply(
            term: term,
            success: n.second.second.second,
            match_index: n.second.first,
            round: n.first.second,
            version: term,
            uid: n.second.second.first,
          ),
        )
      3 -> Rpc.Message.Append(p.second.second.first)
      4 ->
        Rpc.Message.Forward(Rpc.Forward(id: term, ask: ask_of(n.second.second.second, p.second.second.second.first)))
      5 ->
        Rpc.Message.Install(
          Rpc.InstallSnapshot(
            term: term,
            leader: n.second.second.first,
            last_index: n.first.second,
            last_term: n.second.first,
            members: Types.voters([n.second.second.first, "b"]),
            offset: n.first.second,
            data: p.second.second.second.first,
            done: n.second.second.second,
            round: n.second.first,
            machine_version: p.second.second.second.second,
          ),
        )
      6 ->
        Rpc.Message.Installed(
          Rpc.SnapshotReply(
            term: term,
            last_index: n.first.second,
            received: n.second.first,
            round: p.second.second.second.second,
            version: n.first.second,
            uid: n.second.second.first,
          ),
        )
      _ ->
        answer = answer_of(p.second.second.second.second, n.first.second, p.second.second.second.first)

        Rpc.Message.Forwarded(Rpc.Forwarded(id: term, answer: answer))
    end
  end
end

def envelopes() -> Prop.Gen[Rpc.Envelope]
  Prop.map_shown(Prop.pair(names(), Prop.pair(names(), messages())), &show_envelope) do |p|
    Rpc.Envelope(group: p.first, from: p.second.first, message: p.second.second)
  end
end

def test_every_message_is_read_back_as_it_was_written() -> Result[Void]
  Prop.roundtrip(envelopes(), ->(e) { Rpc.encode(e).unwrap! }, Prop.Config(runs: 100), ->(bytes) { Rpc.decode(bytes) })
end

def test_an_edit_that_a_follower_forwards_is_read_back_as_it_was_written() -> Result[Void]
  longest = Types.Edit.Add("x" * 255, "u" * 64)
  for edit in [
    Types.Edit.Add("n3", "9f3a"),
    Types.Edit.Remove("n3"),
    longest,
    Types.Edit.Add("ñandú", "u-_."),
    Types.Edit.Remove("é"),
  ]
    message = Rpc.Message.Forward(Rpc.Forward(id: 7, ask: Rpc.Ask.Edit(edit)))
    bytes = try Rpc.encode(Rpc.Envelope(group: "g", from: "n1", message: message))
    try Test.eq((try Rpc.decode(bytes)).message, message)
  end

  ok()
end

def failure_of(kind: String) -> Result[Rpc.Answer]
  answer = Rpc.Message.Forwarded(Rpc.Forwarded(id: 1, answer: Rpc.Answer.Failed(kind)))
  bytes = try Rpc.encode(Rpc.Envelope(group: "g", from: "a", message: answer))
  case (try Rpc.decode(bytes)).message
    Rpc.Message.Forwarded(forwarded) -> ok(forwarded.answer)
    _ -> error("not a forwarded answer")
  end
end

def test_a_failed_answer_keeps_the_kinds_of_the_package_and_any_other_kind_is_unknown() -> Result[Void]
  try Test.eq(try failure_of(Types.BUSY), Rpc.Answer.Failed(Types.BUSY))
  try Test.eq(try failure_of(Types.NOT_LEADER), Rpc.Answer.Failed(Types.NOT_LEADER))
  try Test.eq(try failure_of(Types.CHANGE_NOT_PERMITTED), Rpc.Answer.Failed(Types.CHANGE_NOT_PERMITTED))
  try Test.eq(try failure_of(Types.ALREADY_MEMBER), Rpc.Answer.Failed(Types.ALREADY_MEMBER))
  try Test.eq(try failure_of("raft.invented"), Rpc.Answer.Failed(Types.UNKNOWN))
  # A member that ends with it answers nothing: a peer that sends it is wrong.
  try Test.eq(try failure_of(Types.UNSUPPORTED_VERSION), Rpc.Answer.Failed(Types.UNKNOWN))
  try Test.eq(try failure_of("db.constraint"), Rpc.Answer.Failed(Types.UNKNOWN))
  Test.eq(try failure_of(""), Rpc.Answer.Failed(Types.UNKNOWN))
end

def test_bytes_that_are_not_a_message_are_a_corrupt_error() -> Result[Void]
  Prop.check(Prop.bytes(0, 30), Prop.Config(runs: 200)) do |bytes|
    case Rpc.decode(bytes)
      ok(_) -> ok()
      error(e) -> must(e.kind == Types.CORRUPT, "gave #{e.kind}")
    end
  end
end

def cuts() -> Prop.Gen[Cut]
  Prop.map_shown(
    Prop.pair(appends(), Prop.int(280, 520)),
    ->(c) { "max #{c.max_bytes} #{show_append(c.append)}" },
  ) do |p| Cut(append: p.first, max_bytes: p.second) end
end

def decoded(frames: List[Bytes]) -> Result[List[Rpc.AppendEntries]]
  result: List[Rpc.AppendEntries] = []
  for bytes in frames
    case (try Rpc.decode(bytes)).message
      Rpc.Message.Append(append) -> result = result.push(append)
      _ -> return error("not an append")
    end
  end

  ok(result)
end

def test_frames_are_under_max_bytes_and_hold_the_entries_in_order() -> Result[Void]
  Prop.check(cuts(), Prop.Config(runs: 100)) do |c|
    frames = try Rpc.append_frames("g", "a", c.append, c.max_bytes)
    try must(frames.all?(->(bytes) { bytes.size <= c.max_bytes }), "a frame is over #{c.max_bytes}")
    sent = try decoded(frames)
    all = sent.flat_map(->(a) { a.entries })
    try must(shown(all) == shown(c.append.entries), "the entries changed")
    try must(
      sent.all?(
        ->(a) {
          a.term == c.append.term and a.leader == c.append.leader and a.leader_commit == c.append.leader_commit
        },
      ),
      "a header changed",
    )

    try must(sent.size == 1 or sent.all?(->(a) { not a.entries.empty? }), "an empty frame among many")
    try Prop.eq(sent[0].prev_index, c.append.prev_index)
    chained = (1...sent.size).all?(
      ->(k) {
        sent[k].prev_index == sent[k - 1].entries.last.index and sent[k].prev_term == sent[k - 1].entries.last.term
      },
    )

    must(chained, "a frame does not start where the one before it ended")
  end
end

def anchored(append: Rpc.AppendEntries) -> Rpc.AppendEntries
  start = append.prev_index % 7
  term = if_zero(start, append.prev_term)
  Rpc.AppendEntries(
    term: append.term,
    leader: append.leader,
    prev_index: start,
    prev_term: term,
    entries: (0...append.entries.size).map(->(k) { renumbered(append.entries[k], start + k + 1) }),
    leader_commit: append.leader_commit,
  )
end

def renumbered(entry: Types.Entry, index: Int) -> Types.Entry
  Types.Entry(index: index, term: entry.term, kind: entry.kind, data: entry.data)
end

def if_zero(index: Int, term: Int) -> Int
  if index == 0
    0
  else
    term
  end
end

# The frames in order, each accepted by a follower that holds the leader's log up to the first prev_index: it ends with
# the whole batch, which is what the cut is for.
def test_a_follower_accepts_the_frames_one_after_another() -> Result[Void]
  Prop.check(cuts(), Prop.Config(runs: 100)) do |c|
    append = anchored(c.append)
    frames = try Rpc.append_frames("g", "a", append, c.max_bytes)
    held = (0...append.prev_index).map(
      ->(k) {
        Types.Entry(
          index: k + 1,
          term: append.prev_term,
          kind: Types.EntryKind.Noop,
          data: Bytes.from_list([]).unwrap!,
        )
      },
    )

    follower = Log.append(Log.empty(), held)
    for frame in try decoded(frames)
      step = Log.accept(follower, frame.prev_index, frame.prev_term, frame.entries)
      try must(step.some?, "a frame was refused")
      follower = step.unwrap!.log
    end

    Prop.eq(Log.last_index(follower), append.prev_index + append.entries.size)
  end
end

def test_a_heartbeat_is_one_frame_and_an_entry_that_cannot_fit_is_too_large() -> Result[Void]
  append = Rpc.AppendEntries(term: 3, leader: "a", prev_index: 4, prev_term: 2, entries: [], leader_commit: 4)
  frames = try Rpc.append_frames("g", "a", append, 200)
  try Prop.eq(frames.size, 1)
  big = Types.Entry(
    index: 5,
    term: 3,
    kind: Types.EntryKind.Command,
    data: Bytes.from_list((0...300).map(->(k) { k % 256 })).unwrap!,
  )

  case Rpc.append_frames(
    "g",
    "a",
    Rpc.AppendEntries(term: 3, leader: "a", prev_index: 4, prev_term: 2, entries: [big], leader_commit: 4),
    200,
  )
    ok(_) -> error("a frame over the limit was made")
    error(e) -> must(e.kind == Types.TOO_LARGE, "gave #{e.kind}")
  end
end

def long_append(count: Int) -> Rpc.AppendEntries
  entries = (0...count).map(
    ->(k) {
      Types.Entry(
        index: 4_000_000_000_001 + k,
        term: 4_000_000_000_000,
        kind: Types.EntryKind.Noop,
        data: Bytes.from_list([]).unwrap!,
      )
    },
  )

  Rpc.AppendEntries(
    term: 4_000_000_000_000,
    leader: "a",
    prev_index: 4_000_000_000_000,
    prev_term: 4_000_000_000_000,
    entries: entries,
    leader_commit: 0,
  )
end

# The bound at the sizes where the list header grows (more than 23 and more than 255 entries in a frame) and the
# numbers of the next frame are wide: a sweep of `max_bytes` around a whole batch in one frame and around half of it.
# A plain sweep and not a property, because 300 entries encoded for each of 50 sizes is what the step budget of a
# test allows.
def test_frames_hold_the_limit_where_the_header_grows_and_the_numbers_are_wide() -> Result[Void]
  for count in [30, 300]
    append = long_append(count)
    whole = (try Rpc.encode(Rpc.Envelope(group: "g", from: "a", message: Rpc.Message.Append(append)))).size
    for center in [whole, whole / 2]
      for max_bytes in (center - 12)...(center + 12)
        frames = try Rpc.append_frames("g", "a", append, max_bytes)
        try must(frames.all?(->(bytes) { bytes.size <= max_bytes }), "#{count} entries: a frame is over #{max_bytes}")
        sent = try decoded(frames)
        try must(
          shown(sent.flat_map(->(a) { a.entries })) == shown(append.entries),
          "#{count} entries: changed at #{max_bytes}",
        )
      end
    end
  end

  ok()
end

def test_a_limit_below_the_message_is_too_large_even_for_a_heartbeat() -> Result[Void]
  heartbeat = Rpc.AppendEntries(term: 1, leader: "a", prev_index: 0, prev_term: 0, entries: [], leader_commit: 0)
  for max_bytes in [0, 5, 60]
    case Rpc.append_frames("g", "a", heartbeat, max_bytes)
      ok(_) -> return error("a frame was made under #{max_bytes}")
      error(e) -> try must(e.kind == Types.TOO_LARGE, "gave #{e.kind}")
    end
  end

  ok()
end

# Bytes from a peer that is hostile, not only wrong: a list header that claims 2^64 elements, lists nested 100,000
# deep, and no bytes at all.
def test_hostile_bytes_are_corrupt_and_never_halt() -> Result[Void]
  claims = Bytes.from_list([0x9B, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF]).unwrap!
  nested = Bytes.from_list((0...100_000).map(->(_) { 0x81 })).unwrap!
  for bytes in [Bytes.from_list([]).unwrap!, claims, nested, Bytes.from_list([0x83, 0x01]).unwrap!]
    case Rpc.decode(bytes)
      ok(_) -> return error("hostile bytes were read as a message")
      error(e) -> try must(e.kind == Types.CORRUPT, "gave #{e.kind}")
    end
  end

  ok()
end

def test_a_reply_of_the_version_before_the_uid_does_not_decode() -> Result[Void]
  old = OldEnvelope(
    group: "raft",
    from: "b",
    message: OldMessage.Appended(OldReply(term: 1, success: true, match_index: 2, round: 0, version: 1)),
  )

  try Test.eq(Rpc.decode(Term.encode(old).unwrap!).ok?, false)
  # The same stand-in with the field decodes, so it is the missing field that fails.
  fresh = NewEnvelope(
    group: "raft",
    from: "b",
    message: NewMessage.Appended(NewReply(term: 1, success: true, match_index: 2, round: 0, version: 1, uid: "u")),
  )

  Test.eq(Rpc.decode(Term.encode(fresh).unwrap!).ok?, true)
end
