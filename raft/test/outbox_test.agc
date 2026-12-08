import Outbox from "../src/outbox"
import Prop from "pkg/prop/prop"

# The outbox of a peer against a list that follows the same rules: it holds at most `capacity` messages, keeps their
# order, and when a message comes to a full one the oldest goes and is counted.
private

struct Model
  held: List[Int]
  dropped: Int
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
  outbox = Outbox.new(capacity)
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
  outbox = Outbox.new(2)
  try Outbox.push(outbox, message(1))
  Outbox.close(outbox)
  try Test.eq(Outbox.push(outbox, message(2)).ok?, false)
  try Test.eq(Outbox.done?(outbox), false)
  try Test.eq(drain(outbox), [1])
  Test.eq(Outbox.done?(outbox), true)
end
