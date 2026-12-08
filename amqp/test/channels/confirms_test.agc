import Confirms from "../../src/channels/confirms"
import Content from "../../src/protocol/content"
import Methods from "../../src/protocol/methods"
import Frames from "../../src/protocol/frames"

# The tracker with a number as the name of a caller. A broker method goes through the codec first (written by
# `Methods.encode`, read by `Methods.decode`), as it reaches the tracker.
private

LIMIT = 100
PEER_MS = 20_000
FIXTURES = "test/support/fixtures"
MAX_NUMBER = 9_223_372_036_854_775_807
KEEP = 6

struct Ran
  state: Confirms.State[Int]
  line: String
end

def begun(limit: Int, first: Int = 1) -> Confirms.State[Int]
  state: Result[Confirms.State[Int]] = Confirms.begin(limit, first)
  state.unwrap!
end

def fresh() -> Confirms.State[Int] = begun(LIMIT)

def published(state: Confirms.State[Int], mandatory: Bool = false, key: String = "k1") -> Confirms.State[Int]
  Confirms.publish(state, "x", key, mandatory).unwrap!.state
end

def publishes(count: Int, mandatory: Bool = false) -> Confirms.State[Int]
  state = fresh()
  for _ in 1..count
    state = published(state, mandatory)
  end

  state
end

def text(outcome: Result[Confirms.Outcome]) -> String
  case outcome
    ok(Confirms.Outcome.Acked) -> "A"
    ok(Confirms.Outcome.Nacked) -> "N"
    ok(Confirms.Outcome.Returned(_)) -> "R"
    error(e) -> "#{e.kind} #{e.code}"
  end
end

def told(step: Confirms.Step[Int]) -> List[String]
  step.answers.map { |answer| "#{answer.to}: #{text(answer.outcome)}" }
end

# What the broker sends, through the codec.
def wire(method: Frames.Method) -> Frames.Method = Methods.decode(Methods.encode(method).unwrap!).unwrap!

def ack(state: Confirms.State[Int], tag: Int, multiple: Bool = false) -> Result[Confirms.Step[Int]]
  Confirms.on_method(state, wire(Frames.Method.BasicAck(Frames.Ack(tag: tag, multiple: multiple))))
end

def nack(state: Confirms.State[Int], tag: Int, multiple: Bool = false) -> Result[Confirms.Step[Int]]
  Confirms.on_method(state, wire(Frames.Method.BasicNack(Frames.Nack(tag: tag, multiple: multiple, requeue: false))))
end

# A return of the message of a publish: the method and the properties that came with it, both through the codec.
def returned_with(
  state: Confirms.State[Int],
  properties: Content.Properties,
  key: String = "k1",
  exchange: String = "x",
) -> Result[Confirms.Step[Int]]
  unroutable = Frames.Return(code: 312, text: "NO_ROUTE", exchange: exchange, routing_key: key)
  header = Content.encode_header(Content.Header(body_size: 0, properties: properties)).unwrap!
  Confirms.on_return(state, through_the_codec(unroutable), Content.decode_header(header).unwrap!.properties)
end

def through_the_codec(unroutable: Frames.Return) -> Frames.Return
  case wire(Frames.Method.BasicReturn(unroutable))
    Frames.Method.BasicReturn(found) -> found
    _ -> unroutable
  end
end

def returned(
  state: Confirms.State[Int],
  number: Int,
  key: String = "k1",
  exchange: String = "x",
) -> Result[Confirms.Step[Int]]
  numbered = Content.Properties(headers: some({Confirms.PUBLISH_NUMBER_HEADER: Frames.Value.Int64(number)}))
  returned_with(state, numbered, key, exchange)
end

def kind_of[T](result: Result[T]) -> String
  case result
    ok(_) -> "ok"
    error(e) -> "#{e.kind} #{e.code}"
  end
end

# The outcome of a number, read at once, and the state without it.
def read(state: Confirms.State[Int], number: Int) -> Result[Confirms.Step[Int]] = Confirms.await(state, number, 0, 0)

# What the numbers say, read one after the other: `1:A 2:N`.
def outcomes(state: Confirms.State[Int], numbers: List[Int]) -> Result[String]
  found: List[String] = []
  current = state
  for number in numbers
    step = try read(current, number)
    found = found.push("#{number}:#{text(step.answers[0].outcome)}")
    current = step.state
  end

  ok(found.join(" "))
end

def test_an_ack_or_a_nack_settles_one_number_and_the_others_wait() -> Result[Void]
  state = publishes(3)
  settled = (try ack(state, 2)).state
  try Test.eq(Confirms.outstanding(settled), [1, 3])
  try Test.eq(try outcomes(settled, [2]), "2:A")

  refused = (try nack(settled, 3)).state
  try Test.eq(try outcomes(refused, [3]), "3:N")
  Test.eq(Confirms.numbers(refused), [1, 2, 3])
end

# `multiple` is every number up to the tag that is still outstanding: the ones settled before are not told again.
def test_a_multiple_ack_settles_every_outstanding_number_up_to_its_tag() -> Result[Void]
  state = publishes(5)
  state = (try ack(state, 2)).state
  state = (try ack(state, 4, true)).state
  try Test.eq(Confirms.outstanding(state), [5])
  try Test.eq(Confirms.numbers(state), [1, 2, 3, 4, 5])

  # It covers nothing here, and that is not an error: the tag 0, and a tag whose numbers are all settled.
  try Test.eq((try ack(state, 0, true)).state, state)
  try Test.eq((try ack(state, 3, true)).state, state)
  try Test.eq((try nack(state, 1, true)).state, state)

  nacked = (try nack(state, 5, true)).state
  try Test.eq(Confirms.outstanding(nacked), [])
  Test.eq(try outcomes(nacked, [1, 2, 3, 4, 5]), "1:A 2:A 3:A 4:A 5:N")
end

# The callers that wait are answered by the ack that settles their number, and the others are not told.
def test_a_caller_that_waits_is_answered_when_its_number_is_settled() -> Result[Void]
  state = publishes(3)
  state = (try Confirms.await(state, 2, 20, 1_000)).state
  state = (try Confirms.await(state, 3, 30, 1_000)).state
  state = (try Confirms.await(state, 3, 31, 1_000)).state
  step = try ack(state, 2, true)
  try Test.eq(told(step), ["20: A"])
  try Test.eq(told(try nack(step.state, 3)), ["30: N", "31: N"])
  # What was told is not kept: the number is read, so it is not there to read again.
  Test.eq(kind_of(read(step.state, 2)), "amqp.argument none")
end

def test_an_outcome_that_came_before_the_wait_is_read_once() -> Result[Void]
  state = (try ack(publishes(2), 1)).state
  step = try read(state, 1)
  try Test.eq(told(step), ["0: A"])
  try Test.eq(Confirms.numbers(step.state), [2])
  # A number that was read, one that was never published and the number 0 are not there.
  for number in [1, 3, 0, -1]
    try Test.eq("#{number}: #{kind_of(read(step.state, number))}", "#{number}: amqp.argument none")
  end

  ok()
end

# An ack that no publish asked for is the broker's breach: the reply code 406, and nothing changes.
def test_a_confirm_for_a_number_that_cannot_be_confirmed_is_a_precondition_failure() -> Result[Void]
  state = (try ack(publishes(3), 2)).state
  state = (try nack(state, 3)).state
  bad = [
    ack(state, 4),
    ack(state, 0),
    ack(state, 2),
    nack(state, 2),
    nack(state, 3),
    ack(state, 9, true),
    nack(state, 4, true),
    ack(state, MAX_NUMBER),
    ack(state, MAX_NUMBER, true),
  ]

  try Test.eq(bad.map { |result| kind_of(result) }, (1..9).map { |_| "amqp.protocol some(406)" })
  try Test.eq(Confirms.outstanding(state), [1])
  Test.eq(Confirms.numbers(state), [1, 2, 3])
end

def test_a_return_is_joined_to_the_publish_that_its_header_names() -> Result[Void]
  state = published(published(published(fresh()), true, "k2"), true, "k1")
  state = (try returned(state, 3)).state
  try Test.eq(Confirms.outstanding(state), [1, 2, 3])
  state = (try ack(state, 3, true)).state
  try Test.eq(try outcomes(state, [1, 2, 3]), "1:A 2:A 3:R")

  # A message that was returned and then nacked is a nack.
  both = (try returned(published(fresh(), true), 1)).state
  Test.eq(try outcomes((try nack(both, 1)).state, [1]), "1:N")
end

# Two publishes with one exchange and one key, one routed and one not: the key does not tell which was returned, the
# number does, whatever the order.
def test_a_return_joins_the_publish_that_was_returned_when_two_have_the_same_key() -> Result[Void]
  both = published(published(fresh(), true), true)
  second = (try ack((try returned(both, 2)).state, 2, true)).state
  try Test.eq(try outcomes(second, [1, 2]), "1:A 2:R")
  first = (try ack((try returned(both, 1)).state, 2, true)).state
  Test.eq(try outcomes(first, [1, 2]), "1:R 2:A")
end

def test_a_return_that_no_publish_waits_for_is_a_breach() -> Result[Void]
  state = published(published(fresh()), true, "k1")
  once = (try returned(state, 2)).state
  headers = Content.Properties(headers: some({Confirms.PUBLISH_NUMBER_HEADER: Frames.Value.Int32(2)}))
  bad = [
    returned(fresh(), 1),
    returned(state, 1),
    returned(state, 3),
    returned(state, 0),
    returned(state, -1),
    returned(state, 2, "k2"),
    returned(state, 2, "k1", "other"),
    returned(once, 2),
    returned((try ack(once, 2)).state, 2),
    returned_with(state, Content.Properties()),
    returned_with(state, Content.Properties(headers: some({}))),
    returned_with(state, Content.Properties(headers: some({"x-other": Frames.Value.Int64(2)}))),
    returned_with(state, headers),
    returned_with(state, Content.Properties(headers: some({Confirms.PUBLISH_NUMBER_HEADER: Frames.Value.Text("2")}))),
  ]

  try Test.eq(bad.map { |result| kind_of(result) }, (1..14).map { |_| "amqp.protocol some(503)" })
  # A breach gives no state, so the one that the return was made with is what is left: it takes the right return.
  try Test.eq(Confirms.outstanding(state), [1, 2])
  try Test.eq(Confirms.numbers(state), [1, 2])
  after = (try ack((try returned(state, 2)).state, 2, true)).state
  Test.eq(try outcomes(after, [1, 2]), "1:A 2:R")
end

def stamped(
  state: Confirms.State[Int],
  properties: Content.Properties,
  mandatory: Bool = true,
) -> Confirms.Published[Int]
  Confirms.publish(state, "x", "k1", mandatory, properties).unwrap!
end

# What publish gives back is what goes on the wire, and the return of that message is joined to its number.
def test_a_mandatory_publish_gives_back_its_properties_with_its_number_and_the_headers_of_the_caller() -> Result[Void]
  caller = Content.Properties(content_type: some("a/b"), headers: some({"k": Frames.Value.Text("v")}))
  first = stamped(fresh(), caller)
  second = stamped(first.state, caller)
  number = Frames.Value.Int64(second.number)
  try Test.eq(second.number, 2)
  try Test.eq(second.properties.content_type, some("a/b"))
  try Test.eq(second.properties.headers, some({"k": Frames.Value.Text("v"), Confirms.PUBLISH_NUMBER_HEADER: number}))
  # With no headers there is only the number.
  bare = stamped(second.state, Content.Properties())
  try Test.eq(bare.properties.headers, some({Confirms.PUBLISH_NUMBER_HEADER: Frames.Value.Int64(3)}))

  returns = try returned_with(bare.state, second.properties)
  try Test.eq(Confirms.outstanding(returns.state), [1, 2, 3])
  same = try ack(returns.state, 3, true)
  Test.eq(try outcomes(same.state, [1, 2, 3]), "1:A 2:R 3:A")
end

def test_a_publish_that_is_not_mandatory_is_not_stamped() -> Result[Void]
  caller = Content.Properties(headers: some({"k": Frames.Value.Text("v")}))
  published = stamped(fresh(), caller, false)
  try Test.eq(published.properties, caller)
  try Test.eq(stamped(published.state, Content.Properties(), false).properties.headers, none)
  # A return of a number that was not mandatory is refused.
  Test.eq(
    kind_of(
      returned_with(
        published.state,
        Content.Properties(headers: some({Confirms.PUBLISH_NUMBER_HEADER: Frames.Value.Int64(1)})),
      ),
    ),
    "amqp.protocol some(503)",
  )
end

# A message that is published again from a delivery has the number of its first publish, and so does one that went
# through a Shovel or a dead-letter exchange: the new number replaces it, and the other headers stay.
def test_the_header_of_a_relayed_message_is_replaced_and_the_other_headers_stay() -> Result[Void]
  old = [Frames.Value.Int64(99), Frames.Value.Int32(5), Frames.Value.Text("x"), Frames.Value.Flag(true)]
  for value in old
    relayed = Content.Properties(
      content_type: some("a/b"),
      headers: some({"k": Frames.Value.Text("v"), "n": Frames.Value.Int64(1), Confirms.PUBLISH_NUMBER_HEADER: value}),
    )

    published = stamped(publishes(4, true), relayed)
    try Test.eq(published.number, 5)
    try Test.eq(published.properties.content_type, some("a/b"))
    expected = {
      "k": Frames.Value.Text("v"),
      "n": Frames.Value.Int64(1),
      Confirms.PUBLISH_NUMBER_HEADER: Frames.Value.Int64(5),
    }

    try Test.eq(published.properties.headers, some(expected))
  end

  ok()
end

def test_a_limit_under_1_and_a_first_number_under_1_are_arguments() -> Result[Void]
  bad: List[Result[Confirms.State[Int]]] = [
    Confirms.begin(0),
    Confirms.begin(-1),
    Confirms.begin(10, 0),
    Confirms.begin(10, -5),
  ]

  try Test.eq(bad.map { |result| kind_of(result) }, (1..4).map { |_| "amqp.argument none" })
  fine: Result[Confirms.State[Int]] = Confirms.begin(1, 1)
  Test.eq(kind_of(fine), "ok")
end

# A return that no ack follows leaves the number outstanding, and the end of the channel fails it.
def test_a_return_with_no_ack_after_it_is_outstanding_until_the_channel_closes() -> Result[Void]
  state = (try returned(published(fresh(), true), 1)).state
  state = (try Confirms.await(state, 1, 7, 1_000)).state
  try Test.eq(Confirms.outstanding(state), [1])
  step = closing(state, "the channel was closed")
  Test.eq(told(step), ["7: amqp.closed.channel some(320)"])
end

# The end of the channel with the reply code 320, as the broker sends it.
def closing(state: Confirms.State[Int], message: String) -> Confirms.Step[Int]
  lost: Result[Void] = error(message, kind: "amqp.closed.channel", code: 320)
  case lost
    error(e) -> Confirms.close(state, e)
    ok(_) -> Confirms.Step(state: state, answers: [])
  end
end

def test_a_wait_that_runs_out_of_time_leaves_the_number_to_the_late_ack() -> Result[Void]
  state = (try Confirms.await(publishes(2), 1, 5, 100)).state
  state = (try Confirms.await(state, 2, 6, 300)).state
  try Test.eq(told(Confirms.expire(state, 99)), [])
  step = Confirms.expire(state, 100)
  try Test.eq(told(step), ["5: amqp.timeout none"])
  try Test.eq(Confirms.outstanding(step.state), [1, 2])

  # The ack comes late: only the caller that still waits is told, and the number can be read again.
  late = try ack(step.state, 2, true)
  try Test.eq(told(late), ["6: A"])
  Test.eq(try outcomes(late.state, [1]), "1:A")
end

# After the end every caller that waits is told once, the numbers that nobody waited for fail at their next wait, and
# what the broker had settled can still be read.
def test_the_end_of_the_channel_fails_every_pending_number_once() -> Result[Void]
  state = (try ack(publishes(4), 1)).state
  state = (try Confirms.await(state, 2, 20, 1_000)).state
  state = (try Confirms.await(state, 3, 30, 1_000)).state
  step = closing(state, "gone")
  try Test.eq(told(step), ["20: amqp.closed.channel some(320)", "30: amqp.closed.channel some(320)"])
  try Test.eq(told(closing(step.state, "again")), [])
  try Test.eq(Confirms.expire(step.state, 5_000).answers.size, 0)

  failed = try read(step.state, 4)
  try Test.eq(told(failed), ["0: amqp.closed.channel some(320)"])
  try Test.eq(try outcomes(step.state, [1]), "1:A")
  try Test.eq(kind_of(read(failed.state, 4)), "amqp.argument none")
  try Test.eq(kind_of(Confirms.publish(step.state, "x", "k1", false)), "amqp.closed.channel some(320)")
  # Nothing waits for 2 and 3 any more.
  Test.eq(Confirms.outstanding(step.state), [4])
end

def test_a_channel_holds_as_many_confirms_as_its_limit_and_the_broker_frees_one() -> Result[Void]
  state = begun(2)
  state = published(published(state))
  try Test.eq(kind_of(Confirms.publish(state, "x", "k1", false)), "amqp.limit none")
  settled = (try ack(state, 1)).state
  Test.eq(kind_of(Confirms.publish(settled, "x", "k1", false)), "ok")
end

# A publisher that never waits for its confirms does not fill the tracker: an outcome is kept for the last `limit`
# numbers (3 here), read or not. The number 2 is gone when the number 5 is published, and the late ack of the number 1,
# which was published before them all, is taken and kept for nobody.
def test_an_outcome_that_nobody_reads_is_dropped_after_limit_more_publishes() -> Result[Void]
  state = published(begun(3))
  for number in 2..5
    state = (try ack(published(state), number)).state
  end

  try Test.eq(Confirms.numbers(state), [1, 3, 4, 5])
  try Test.eq(kind_of(read(state, 2)), "amqp.limit none")
  try Test.eq(kind_of(read(state, 99)), "amqp.argument none")
  late = (try ack(state, 1)).state
  try Test.eq(Confirms.numbers(late), [3, 4, 5])
  Test.eq(try outcomes(late, [3, 4, 5]), "3:A 4:A 5:A")
end

# The tag is a 64-bit field, and the largest number that an Int holds is the last one a channel can give.
def test_the_numbers_near_the_largest_int_are_numbers_and_the_one_after_is_the_limit() -> Result[Void]
  state = begun(LIMIT, MAX_NUMBER - 1)
  first = try Confirms.publish(state, "x", "k1", false)
  second = try Confirms.publish(first.state, "x", "k1", false)
  try Test.eq([first.number, second.number], [MAX_NUMBER - 1, MAX_NUMBER])
  try Test.eq(kind_of(Confirms.publish(second.state, "x", "k1", false)), "amqp.limit none")

  settled = try ack(second.state, MAX_NUMBER, true)
  try Test.eq(try outcomes(settled.state, [MAX_NUMBER - 1, MAX_NUMBER]), "#{MAX_NUMBER - 1}:A #{MAX_NUMBER}:A")
  # A tag that is not a published number is still the breach, at the edge too.
  Test.eq(kind_of(ack(second.state, MAX_NUMBER - 2)), "amqp.protocol some(406)")
end

# A method that is not an ack or a nack is not the tracker's, and a return comes with its message.
def test_a_method_that_is_not_an_ack_or_a_nack_is_a_breach() -> Result[Void]
  unroutable = Frames.Return(code: 312, text: "NO_ROUTE", exchange: "x", routing_key: "k1")
  try Test.eq(kind_of(Confirms.on_method(fresh(), Frames.Method.ConfirmSelectOk)), "amqp.protocol some(503)")
  Test.eq(kind_of(Confirms.on_method(fresh(), Frames.Method.BasicReturn(unroutable))), "amqp.protocol some(503)")
end

# The events of a sequence, as the peer reads them (test/support/fixtures/confirms_peer.py). The numbers of an ack
# are those
# around the last publish, so most are real and some are not published yet or are settled already.
def events(seed: Int, length: Int) -> List[String]
  found: List[String] = []
  count = 0
  for _ in 0...length
    seed = (seed * 1_103_515_245 + 12_345) % 2_147_483_648
    pick = (seed / 65_536) % 100
    number = [count - 5 + (seed / 256) % 8, 0].max.unwrap!
    found = found.push(event_of(pick, number))
    if pick < 45
      count += 1
    end
  end

  found
end

# The events of a sequence for a limit: the generator follows which numbers wait, so most acks name one that does and
# the outcomes pile up for the window to cut. A publish while `limit` numbers wait is still sent (the tracker refuses
# it, as the model does), and a return is sent for any number.
def limited_events(seed: Int, length: Int, limit: Int) -> List[String]
  found: List[String] = []
  waiting: List[Int] = []
  last = 0
  for _ in 0...length
    seed = (seed * 1_103_515_245 + 12_345) % 2_147_483_648
    pick = (seed / 65_536) % 100
    target = [waiting.size, 1].max.unwrap!
    named = last
    if waiting.size > 0
      named = waiting[(seed / 256) % target]
    end

    if pick < 45
      found = found.push(["P", "M1", "M2"][pick % 3])
      if waiting.size < limit
        last += 1
        waiting = waiting.push(last)
      end
    elsif pick < 85
      multiple = pick % 4 == 0
      letter = ["A", "N"][pick % 2]
      found = found.push("#{letter}#{choose_text(multiple, "M", "")}#{named}")
      waiting = waiting.select { |number| number != named and not (multiple and number < named) }
    else
      found = found.push("R#{named}")
    end
  end

  found
end

def choose_text(usual: Bool, first: String, second: String) -> String
  return first if usual

  second
end

def event_of(pick: Int, number: Int) -> String
  case pick
    _ if pick < 25 -> "P"
    _ if pick < 35 -> "M1"
    _ if pick < 45 -> "M2"
    _ if pick < 58 -> "A#{number}"
    _ if pick < 66 -> "AM#{number}"
    _ if pick < 71 -> "N#{number}"
    _ if pick < 76 -> "NM#{number}"
    _ if pick < 88 -> "R#{number}"
    _ -> "S#{number}"
  end
end

def settled_text(state: Confirms.State[Int]) -> Result[Ran]
  unread = Confirms.numbers(state).select { |number| not Confirms.outstanding(state).include?(number) }
  found: List[String] = []
  current = state
  for number in unread
    step = try read(current, number)
    found = found.push("#{number}:#{text(step.answers[0].outcome)}")
    current = step.state
  end

  ok(Ran(state: current, line: found.join(" ")))
end

def publish_event(state: Confirms.State[Int], mandatory: Bool, key: String) -> Result[Confirms.Step[Int]]
  made = try Confirms.publish(state, "x", key, mandatory)
  ok(Confirms.Step(state: made.state, answers: []))
end

# The effect of an event, as the line that the peer prints for it: `ok` or `err`, and what it settled (nothing is read
# while a sequence runs with a limit, so the outcomes are what the window kept).
def run_event(state: Confirms.State[Int], event: String, read: Bool = true) -> Result[Ran]
  stepped: Result[Confirms.Step[Int]] = ok(Confirms.Step(state: state, answers: []))
  case event
    "P" -> stepped = publish_event(state, false, "k1")
    "M1" -> stepped = publish_event(state, true, "k1")
    "M2" -> stepped = publish_event(state, true, "k2")
    _ if event.start_with?("R") -> stepped = returned(state, event.replace("R", "").to_i.unwrap!, "k1")
    _ if event.start_with?("S") -> stepped = returned(state, event.replace("S", "").to_i.unwrap!, "k2")
    _ -> stepped = settle_event(state, event)
  end

  case stepped
    ok(step) ->
      return ok(Ran(state: step.state, line: "ok")) if not read

      ran = try settled_text(step.state)
      ok(Ran(state: ran.state, line: "ok #{ran.line}".strip()))
    error(_) -> ok(Ran(state: state, line: "err"))
  end
end

def settle_event(state: Confirms.State[Int], event: String) -> Result[Confirms.Step[Int]]
  multiple = event.start_with?("AM") or event.start_with?("NM")
  number = event.replace("M", "").replace("A", "").replace("N", "").to_i.unwrap!
  return ack(state, number, multiple) if event.start_with?("A")

  nack(state, number, multiple)
end

def run_sequence(events: List[String], limit: Int = 0) -> Result[List[String]]
  state = fresh()
  if limit > 0
    state = begun(limit)
  end

  lines: List[String] = []
  for event in events
    ran = try run_event(state, event, limit == 0)
    state = ran.state
    lines = lines.push(ran.line)
  end

  lines = lines.push("end #{Confirms.outstanding(state).map { |number| "#{number}" }.join(",")}".strip())
  if limit > 0
    lines = lines.push("kept #{(try settled_text(state)).line}".strip())
    lines = lines.push("dropped #{Confirms.dropped(state)}")
  end

  ok(lines)
end

def peer_lines(sequences: List[List[String]], limit: Int = 0) -> Result[List[List[String]]]
  options = Process.Options(timeout_ms: PEER_MS)
  prefix = ""
  if limit > 0
    prefix = "L#{limit}:"
  end

  arguments = sequences.map { |events| prefix + events.join(",") }
  process = try Process.spawn_captured("python3", ["-I", "#{FIXTURES}/confirms_peer.py"] + arguments, options)
  output = try Process.output(process, PEER_MS)
  _ = Process.wait(process, PEER_MS)
  blocks: List[List[String]] = []
  block: List[String] = []
  for line in output.stdout.split("\n")
    if line == "--"
      blocks = blocks.push(block)
      block = []
    elsif line != ""
      block = block.push(line)
    end
  end

  ok(blocks)
end

# A model with a dict (Python: test/support/fixtures/confirms_peer.py) plays the same sequences of publishes, returns,
# acks and
# nacks, `multiple` or not, with numbers that are not published, settled already or zero: each event settles the same
# numbers with the same outcomes, or is refused by both, and the same numbers are left at the end. The tracker gets
# each method from the codec.
def test_the_tracker_and_an_independent_model_agree_on_generated_sequences() -> Result[Void]
  sequences = [events(1, 90), events(7, 90), events(42, 90), events(2_024, 90), events(99_991, 90)]
  expected = try peer_lines(sequences)
  try Test.eq(expected.size, sequences.size)
  for index in 0...sequences.size
    try Test.eq(try run_sequence(sequences[index]), expected[index])
  end

  ok()
end

# The same with a limit of 6 (`KEEP`): nothing is read while the sequence runs, a publish while 6 numbers wait is
# refused, and an outcome is kept for the last 6 numbers only, so the model, which keeps them all and cuts at
# the end by the rule of the docs, has the same ones left (and the same refusals) as the tracker that drops
# them as it goes.
def test_the_tracker_and_the_model_agree_on_the_outcomes_that_a_limit_keeps() -> Result[Void]
  sequences = [limited_events(3, 300, KEEP), limited_events(11, 300, KEEP), limited_events(5_150, 300, KEEP)]
  expected = try peer_lines(sequences, KEEP)
  try Test.eq(expected.size, sequences.size)
  kept = 0
  refused = 0
  for index in 0...sequences.size
    got = try run_sequence(sequences[index], KEEP)
    try Test.eq(got, expected[index])
    kept += got.select { |line| line.start_with?("kept") }[0].split(" ").size - 1
    refused += got.select { |line| line == "err" }.size
  end

  dropped = expected.select { |lines| lines.last != "dropped 0" }.size
  try Test.assert(dropped > 0, "the sequences dropped no outcome")
  try Test.assert(kept > 4, "the sequences kept #{kept} outcomes")
  try Test.assert(refused > 4, "the sequences refused almost nothing")
  ok()
end

# What a consumer gets is what the publisher gave: the number that `publish` put in the headers is taken out again, and
# with it nothing else.
def test_a_delivery_gets_the_properties_without_the_header_of_publish() -> Result[Void]
  with_headers = Content.Properties(content_type: some("a/b"), headers: some({"k": Frames.Value.Text("v")}))
  for original in [with_headers, Content.Properties(), Content.Properties(headers: some({}))]
    sent = stamped(fresh(), original).properties
    try Test.assert(sent != original, "the publish did not stamp")
    back = Confirms.without_number(sent)
    # A table that had no entry but the number was none before it, so a table of no entries is none after.
    expected = Content.Properties(content_type: original.content_type, headers: original.headers)
    if original.headers == some({})
      expected = original.with(headers: none)
    end

    try Test.eq(back, expected)
  end

  # A message that has no such header, or no headers, is not touched.
  try Test.eq(Confirms.without_number(with_headers), with_headers)
  Test.eq(Confirms.without_number(Content.Properties()), Content.Properties())
end

def gathered_text(step: Confirms.Step[Int]) -> List[String]
  step.gathered.map do |told|
    case told.outcomes
      ok(found) ->
        "#{told.to}: #{found.keys.map { |number| "#{number}:#{text(ok(found.get(number).unwrap!))}" }.join(" ")}"
      error(e) -> "#{told.to}: #{e.kind} #{e.code}"
    end
  end
end

# A caller that waits for all the confirms is told when none waits for the broker any more, with every outcome read in
# that one step (an ack and a nack, and a return that was acked); a timeout or the close of the channel read
# nothing, so every outcome is still there; and a number that another caller read meanwhile is left out of the map.
def test_a_wait_for_all_the_confirms_reads_them_in_one_step_or_not_at_all() -> Result[Void]
  state = publishes(4)
  waits = Confirms.await_all(state, 9, 500)
  try Test.eq(gathered_text(waits), [])
  try Test.eq(Confirms.next_deadline(waits.state), some(500))
  first = try ack(waits.state, 2, true)
  try Test.eq(gathered_text(first), [])
  second = try nack(first.state, 3)
  try Test.eq(gathered_text(second), [])
  try Test.eq(Confirms.numbers(second.state), [1, 2, 3, 4])

  # The time is over before the last: nothing was read.
  late = Confirms.expire(second.state, 500)
  try Test.eq(gathered_text(late), ["9: amqp.timeout none"])
  try Test.eq(Confirms.numbers(late.state), [1, 2, 3, 4])
  try Test.eq(Confirms.next_deadline(late.state), none)

  # The channel closes before the last: the caller is told, and nothing was read either.
  failing = Confirms.await_all(second.state, 8, 5_000)
  lost: Result[Void] = error("lost", kind: "amqp.closed.connection")
  case lost
    error(e) ->
      ended = Confirms.close(failing.state, e)
      try Test.eq(gathered_text(ended), ["9: amqp.closed.connection none", "8: amqp.closed.connection none"])
      try Test.eq(Confirms.numbers(ended.state), [1, 2, 3, 4])
    ok(_) -> return error("not an error")
  end

  # Somebody reads the number 1 while the caller waits, and the last settles: the caller gets the others.
  read_by_another = (try read(late.state, 1)).state
  waiting = Confirms.await_all(read_by_another, 7, 5_000)
  try Test.eq(Confirms.numbers(waiting.state), [2, 3, 4])
  whole = try ack(waiting.state, 4)
  try Test.eq(gathered_text(whole), ["7: 2:A 3:N 4:A"])
  try Test.eq(Confirms.numbers(whole.state), [])
  # With nothing to wait for, the caller gets an empty map at once.
  try Test.eq(gathered_text(Confirms.await_all(whole.state, 6, 5_000)), ["6: "])
  # Everything is settled already: all at once, and all read.
  settled = (try ack(publishes(2), 2, true)).state
  all = Confirms.await_all(settled, 5, 5_000)
  try Test.eq(gathered_text(all), ["5: 1:A 2:A"])
  Test.eq(Confirms.numbers(all.state), [])
end

# An outcome that was dropped unread is a loss that a map of the kept ones would hide, so the wait for all of them
# tells it once (`amqp.limit`, nothing read) and the next one gets the map; a number that was waited for or read is no
# loss; a loss while the caller waits is told when it is answered. A wait for one number tells its own `amqp.limit` as
# before.
def test_a_wait_for_all_the_confirms_tells_the_outcomes_that_were_dropped_unread() -> Result[Void]
  state = begun(4)
  for _ in 1..4
    state = published(state)
  end

  # The broker nacks 1 and 2 and acks the rest; nobody reads, and four more publishes drop 1 to 4.
  state = (try nack(state, 2, true)).state
  state = (try ack(state, 4, true)).state
  try Test.eq(Confirms.dropped(state), 0)
  for _ in 1..2
    state = published(state)
  end

  try Test.eq(Confirms.dropped(state), 2)
  try Test.eq(text((try read(state, 3)).answers[0].outcome), "A")
  try Test.eq(kind_of(Confirms.await(state, 1, 0, 5_000)), "amqp.limit none")

  first = Confirms.await_all(state, 1, 5_000)
  try Test.eq(gathered_text(first), ["1: amqp.limit none"])
  try Test.eq(Confirms.dropped(first.state), 0)
  try Test.eq(Confirms.numbers(first.state), [3, 4, 5, 6])

  # Nothing was read, and the loss is told once: the next call waits for the rest and gets them.
  second = Confirms.await_all(first.state, 2, 5_000)
  try Test.eq(gathered_text(second), [])
  done = try ack(second.state, 6, true)
  try Test.eq(gathered_text(done), ["2: 3:A 4:A 5:A 6:A"])

  # A loss while the caller waits: 7 is acked and unread, the caller waits for 8, and the publish 11 drops 7. The wait
  # ends with the loss when 8 settles, reads nothing, and the next wait gets what is kept.
  state = published(published(done.state))
  state = (try ack(state, 7)).state
  waiting = Confirms.await_all(state, 3, 5_000)
  try Test.eq(gathered_text(waiting), [])
  moved = published(published(published(waiting.state)))
  try Test.eq(Confirms.dropped(moved), 1)
  ended = try ack(moved, 11, true)
  try Test.eq(gathered_text(ended), ["3: amqp.limit none"])
  try Test.eq(Confirms.dropped(ended.state), 0)
  Test.eq(gathered_text(Confirms.await_all(ended.state, 4, 5_000)), ["4: 8:A 9:A 10:A 11:A"])
end
