import Outbox from "../src/adapters/outbox"
import Prop from "pkg/prop/prop"

# The outbox of a peer against a list that follows the same rules: it holds at most `capacity` messages, keeps their
# order, and when a message comes to a full one the oldest goes and is counted. With many pushers every push goes in
# (the newest message is never the one that is lost), and what stays of each is a run with no gap.
private

# A pusher sends its number and the number of each message in its order (`stamped`).
PUSHERS = 4
# Sized so that a test with a reader stays near half of its million steps.
EACH = 1_500
CAPACITY = 8
WAIT_MS = 5

struct Model
  held: List[Int]
  dropped: Int
end

struct Pusher
  outbox: Outbox.Outbox
  who: Int
end

struct Taker
  outbox: Outbox.Outbox
  pushing: ATS[String, Int]
end

def fresh(capacity: Int) -> Outbox.Outbox
  counts: ATS[String, Int] = ATS.new()
  Outbox.new(capacity, counts)
end

def message(number: Int) -> Bytes = Bytes.from_list([number]).unwrap!

def number_of(bytes: Bytes) -> Int = bytes[0]

def pushed(model: Model, capacity: Int, number: Int) -> Model
  if model.held.size < capacity
    model.with(held: model.held.push(number))
  else
    model.with(held: model.held.drop(1).push(number), dropped: model.dropped + 1)
  end
end

def drain(outbox: Outbox.Outbox) -> List[Int]
  numbers: List[Int] = []
  while true
    case Outbox.take(outbox, 0)
      ok(bytes) -> numbers = numbers.push(number_of(bytes))
      error(_) -> break
    end
  end

  numbers
end

# A move below 0 takes the oldest message, the others push their number.
def follows(capacity: Int, moves: List[Int]) -> Result[Void]
  outbox = fresh(capacity)
  model = Model(held: [], dropped: 0)
  for move in moves
    if move < 0
      taken = Outbox.take(outbox, 0)
      try Test.eq(taken.ok?, not model.held.empty?)
      if taken.ok?
        try Test.eq(number_of(taken.unwrap!), model.held[0])
        model = model.with(held: model.held.drop(1))
      end
    else
      try Outbox.push(outbox, message(move))
      model = pushed(model, capacity, move)
    end
  end

  try Test.eq(Outbox.dropped(outbox), model.dropped)
  Test.eq(drain(outbox), model.held)
end

def test_an_outbox_holds_the_newest_messages_in_order_and_counts_what_it_drops() -> Result[Void]
  moves = Prop.pair(Prop.int(1, 6), Prop.list(Prop.int(-1, 99), 60))
  Prop.check(moves, Prop.Config(runs: 200)) do |plan|
    try follows(plan.first, plan.second)
    ok()
  end
end

def test_a_closed_outbox_refuses_messages_and_gives_what_it_held() -> Result[Void]
  outbox = fresh(2)
  try Outbox.push(outbox, message(1))
  Outbox.close(outbox)
  try Test.eq(Outbox.push(outbox, message(2)).ok?, false)
  try Test.eq(Outbox.done?(outbox), false)
  try Test.eq(drain(outbox), [1])
  Test.eq(Outbox.done?(outbox), true)
end

def stamped(who: Int, seq: Int) -> Bytes = Bytes.from_list([who, seq / 256, seq % 256]).unwrap!

def seen(bytes: Bytes) -> Int = bytes[0] * 1_000_000 + bytes[1] * 256 + bytes[2]

def push_all(job: Pusher) -> Result[Void]
  for seq in 0...EACH
    try Outbox.push(job.outbox, stamped(job.who, seq))
  end

  ok()
end

# Takes what is there until the pushers are done and nothing is left. It waits for a message rather than polls, since
# a poll spends the steps of the test while the pushers run.
def take_all(job: Taker) -> List[Int]
  taken: List[Int] = []
  while true
    case Outbox.take(job.outbox, WAIT_MS)
      ok(bytes) -> taken = taken.push(seen(bytes))
      error(_) -> break if job.pushing.get("done").unwrap_or(0) == 1
    end
  end

  taken
end

def leave(outbox: Outbox.Outbox) -> List[Int]
  left: List[Int] = []
  while true
    case Outbox.take(outbox, 0)
      ok(bytes) -> left = left.push(seen(bytes))
      error(_) -> break
    end
  end

  left
end

def of_pusher(numbers: List[Int], who: Int) -> List[Int]
  numbers.select(->(n: Int) { n / 1_000_000 == who }).map(->(n: Int) { n % 1_000_000 })
end

def ascending?(numbers: List[Int]) -> Bool = (1...numbers.size).all?(->(i: Int) { numbers[i] > numbers[i - 1] })

def run_pushers(outbox: Outbox.Outbox) -> Result[Void]
  pushers = (0...PUSHERS).map(->(who: Int) { Task.spawn(&push_all, Pusher(outbox: outbox, who: who)) })
  for pusher in pushers
    try Task.await(pusher)
  end

  ok()
end

def test_many_pushers_leave_the_newest_messages_in_order_with_no_gap_and_the_drops_exact() -> Result[Void]
  outbox = fresh(CAPACITY)
  try run_pushers(outbox)
  left = leave(outbox)
  try Test.eq(left.size, CAPACITY)
  try Test.eq(Outbox.dropped(outbox), PUSHERS * EACH - CAPACITY)
  # Each pusher's messages are dropped from the oldest: what stays of one is a run with no gap.
  for who in 0...PUSHERS
    mine = of_pusher(left, who)
    try Test.assert(
      (1...mine.size).all?(->(i: Int) { mine[i] == mine[i - 1] + 1 }),
      "pusher #{who} kept #{mine}, which has a gap",
    )
  end

  ok()
end

def test_a_reader_and_many_pushers_lose_nothing_but_what_is_counted_and_keep_the_order() -> Result[Void]
  outbox = fresh(CAPACITY)
  pushing: ATS[String, Int] = ATS.new()
  taker = Task.spawn(&take_all, Taker(outbox: outbox, pushing: pushing))
  try run_pushers(outbox)
  pushing.put("done", 1)
  everything = Task.await(taker) + leave(outbox)
  try Test.eq(everything.size + Outbox.dropped(outbox), PUSHERS * EACH)
  try Test.eq(everything.uniq.size, everything.size)
  for who in 0...PUSHERS
    try Test.assert(ascending?(of_pusher(everything, who)), "pusher #{who} was taken out of order")
  end

  ok()
end
