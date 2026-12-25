import Ui from "../src/ui"
import {Node} from "../src/ui"
import Wire from "../src/wire"

WAIT_MS = 5000
# The trees that a press may belong to.
KEPT = 64
# The numbers of the widgets of `view`.
ADD = 2
NAME = 3

# A tree that the screen got.
struct Shown
  lines: List[Wire.Line]
  same: Bool
  heard: Int
end

# A screen with no platform: the test sends the events and takes the trees. Its own events are an Int.
struct Fake
  events: Channel[Ui.Event[Int]]
  shown: Channel[Shown]
  version: Channel[Int]
end

struct Form
  count: Int = 0
  name: String = ""
end

enum Msg
  Count(Int)
  Name(String)
  Shake(Int)
  Leave
end

def main() -> Void
  Test.run([
    Test.test("a press on a button and an event of the platform reach update, and each one shows a tree") do
      fake = new_fake()
      runner = Task.spawn do Ui.run(screen(fake), app()) end
      try Test.eq(texts(try next_shown(fake)), ["0", "Add", "name", "", "Your name"])
      try sent(fake, press(1, ADD))
      try Test.eq(count(try next_shown(fake)), "1")
      try sent(fake, Ui.Event.Own(10))
      try Test.eq(count(try next_shown(fake)), "11")
      try sent(fake, Ui.Event.Back)
      Test.eq((try Task.await(runner)).count, 11)
    end,
    Test.test("what is typed in a field comes back in the tree that answers it") do
      fake = new_fake()
      runner = Task.spawn do Ui.run(screen(fake), app()) end
      try Test.eq((try next_shown(fake)).heard, 0)
      try sent(fake, Ui.Event.Widget(1, NAME, 1, 0, "Ada"))
      typed = try next_shown(fake)
      try Test.eq(name(typed), "Ada")
      try Test.eq(typed.heard, 1)
      try sent(fake, Ui.Event.Back)
      Test.eq((try Task.await(runner)).name, "Ada")
    end,
    Test.test("a press on an old tree says what that tree showed, and nothing once 64 newer ones came") do
      fake = new_fake()
      runner = Task.spawn do Ui.run(screen(fake), app()) end
      _ = try next_shown(fake)
      try sent(fake, Ui.Event.Own(10))
      _ = try next_shown(fake)
      # In the first tree "Add" is for a count of 1.
      try sent(fake, press(1, ADD))
      try Test.eq(count(try next_shown(fake)), "1")
      # The press made the first tree the last to go: these push out the second one.
      for _ in 1..(KEPT - 2)
        try sent(fake, Ui.Event.Own(1))
        _ = try next_shown(fake)
      end

      try sent(fake, press(2, ADD))
      try sent(fake, press(3, ADD))
      # Only the second press shows a tree: "Add" of the third tree is for a count of 2.
      try Test.eq(count(try next_shown(fake)), "2")
      try sent(fake, Ui.Event.Back)
      try Test.eq((try Task.await(runner)).count, 2)
      Test.assert(not fake.shown.recv(0).ok?, "nothing more is shown")
    end,
    Test.test("a value that the app refuses is answered with the tree it had") do
      fake = new_fake()
      runner = Task.spawn do Ui.run(screen(fake), app()) end
      _ = try next_shown(fake)
      try sent(fake, Ui.Event.Widget(1, NAME, 7, 0, "Ada4"))
      refused = try next_shown(fake)
      try Test.eq(name(refused), "")
      try Test.eq(refused.heard, 7)
      try Test.assert(refused.same, "the lines are the last ones")
      try sent(fake, Ui.Event.Back)
      Test.eq((try Task.await(runner)).name, "")
    end,
    Test.test("a command at the start and a tick give their messages, and the tick stops with its subscription") do
      fake = new_fake()
      ticking = ->(form: Form) { ticks(form) }
      started = app().with(cmds: [Ui.Cmd.Run(-> { Msg.Count(5) })], subscriptions: some(ticking))
      runner = Task.spawn do Ui.run(screen(fake), started) end
      try Test.eq(count(try next_shown(fake)), "0")
      try Test.eq(count(try next_shown(fake)), "5")
      try Test.eq(count(try next_shown(fake)), "6")
      try sent(fake, Ui.Event.Back)
      Test.eq((try Task.await(runner)).count, 6)
    end,
    Test.test("back is a message in an app that has one, and ends an app that has none") do
      fake = new_fake()
      try sent(fake, Ui.Event.Back)
      try Test.eq((try Ui.run(screen(fake), app())).count, 0)
      try sent(fake, Ui.Event.Back)
      Test.eq((try Ui.run(screen(fake), app().with(back: some(Msg.Leave)))).count, -1)
    end,
  ])
end

def update(form: Form, msg: Msg) -> Ui.Step[Form, Msg]
  case msg
    Msg.Count(n) -> Ui.Step(model: form.with(count: n))
    Msg.Name(text) if text.include?("4") -> Ui.Step(model: form)
    Msg.Name(text) -> Ui.Step(model: form.with(name: text))
    Msg.Shake(n) -> Ui.Step(model: form.with(count: form.count + n))
    Msg.Leave -> Ui.Step(model: form.with(count: -1), cmds: [Ui.Cmd.Quit])
  end
end

def view(form: Form) -> Node[Msg]
  Node.Col([
    Ui.text("#{form.count}"),
    Ui.button("Add", Msg.Count(form.count + 1)),
    Ui.field("name", form.name, ->(text: String) { Msg.Name(text) }, hint: "Your name"),
  ])
end

def app() -> Ui.App[Form, Msg, Int]
  Ui.App(
    model: Form(),
    update: &update,
    view: &view,
    subscriptions: some(->(_form: Form) { [Ui.Sub.Events(->(n: Int) { Msg.Shake(n) })] }),
  )
end

# Ticks only while the count is 5.
def ticks(form: Form) -> List[Ui.Sub[Msg, Int]]
  return [Ui.Sub.Tick(10, Msg.Shake(1))] if form.count == 5

  []
end

def new_fake() -> Fake
  fake = Fake(events: Channel.new(64), shown: Channel.new(256), version: Channel.new(1))
  _ = fake.version.send(0, 0)
  fake
end

def screen(fake: Fake) -> Ui.Screen[Int]
  Ui.Screen(
    draw: ->(lines: List[Wire.Line], same: Bool, heard: Int) { drawn(fake, lines, same, heard) },
    next_event: ->(ms: Int) { given(fake, ms) },
  )
end

def drawn(fake: Fake, lines: List[Wire.Line], same: Bool, heard: Int) -> Result[Int]
  version = fake.version.recv(0).unwrap! + 1
  _ = fake.version.send(version, 0)
  try fake.shown.send(Shown(lines: lines, same: same, heard: heard), WAIT_MS)
  ok(version)
end

def given(fake: Fake, ms: Int) -> Result[Optional[Ui.Event[Int]]]
  got = fake.events.recv(ms)
  return ok(some(got.unwrap!)) if got.ok?

  ok(none)
end

def press(version: Int, number: Int) -> Ui.Event[Int] = Ui.Event.Widget(version, number, 0, 0, "")

def sent(fake: Fake, event: Ui.Event[Int]) -> Result[Void] = fake.events.send(event, WAIT_MS)

def next_shown(fake: Fake) -> Result[Shown] = fake.shown.recv(WAIT_MS)

def texts(shown: Shown) -> List[String] = shown.lines.flat_map { |line| line.texts }

def count(shown: Shown) -> String = texts(shown)[0]

def name(shown: Shown) -> String = texts(shown)[3]
