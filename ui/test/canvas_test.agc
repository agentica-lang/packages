import Ui from "../src/ui"
import {Node, Shape} from "../src/ui"
import Wire from "../src/wire"

WAIT_MS = 5000
# The levels of a frame that gives a command: one for a new title, and one to quit.
LOUD = 0.9
LAST = 0.0
RING = Shape.Circle(0.5, 0.5, 0.2, 0xFF5CFF7C)

enum Did
  Painted(List[Wire.Picture])
  Drawn(List[String], Bool)
end

# The test gives the level of each frame, whose function says in `runs` that it began.
struct Fake
  events: Channel[Ui.Event[Page]]
  did: Channel[Did]
  levels: Channel[Float]
  runs: Channel[Bool]
  tasks: Int
end

struct Page
  title: String = "start"
  canvases: Int = 1
  rings: Bool = false
  level: Float = 0.1
  frames_ms: Int = 10
  ticks: Bool = false
end

enum Msg
  Level(Float)
  Turn(Page)
  Tick
end

def main() -> Void
  Test.run([
    Test.test("a canvas is painted before its first tree, and a frame paints it alone, when it changed") do
      fake = new_fake()
      runner = started(fake, app(fake))
      try Test.eq(try next_did(fake), painted(0.1))
      try Test.eq(try next_did(fake), Did.Drawn(["start", "bars", "Sound"], false))
      try framed(fake, 0.5)
      try Test.eq(try next_did(fake), painted(0.5))
      # The second one is equal and shows nothing.
      try framed(fake, 0.5)
      try framed(fake, 0.7)
      try Test.eq(try next_did(fake), painted(0.7))
      # The frames changed the title too, which only a tree shows.
      try fake.events.send(Ui.Event.Own(Page(title: "", level: 0.7)), WAIT_MS)
      try Test.eq(try next_did(fake), Did.Drawn(["level 0.7", "bars", "Sound"], false))
      ended(fake, runner)
    end,
    Test.test("canvases with one key are painted once, one that comes back again, and one with no paint is empty") do
      fake = new_fake()
      runner = started(fake, app(fake))
      _ = try next_did(fake)
      _ = try next_did(fake)
      try turned(fake, Page(title: "none", canvases: 0))
      try Test.eq(try next_did(fake), Did.Drawn(["none"], false))
      try turned(fake, Page(title: "two", canvases: 2))
      try Test.eq(try next_did(fake), painted(0.1))
      try Test.eq(try next_did(fake), Did.Drawn(["two", "bars", "Sound", "bars", "Sound"], false))
      try ended(fake, runner)
      other = new_fake()
      runner = started(other, app(other).with(paint: none))
      try Test.eq(try next_did(other), Did.Painted([Wire.Picture(key: "bars")]))
      try Test.eq(try next_did(other), Did.Drawn(["start", "bars", "Sound"], false))
      ended(other, runner)
    end,
    Test.test("of two canvases only the one that changed is painted") do
      fake = new_fake()
      runner = started(fake, app(fake).with(model: Page(rings: true)))
      rings = Wire.Picture(key: "rings", shapes: [RING])
      try Test.eq(try next_did(fake), Did.Painted([Wire.Picture(key: "bars", shapes: [bar(0.1)]), rings]))
      _ = try next_did(fake)
      try framed(fake, 0.5)
      try Test.eq(try next_did(fake), painted(0.5))
      ended(fake, runner)
    end,
    Test.test("a command of a frame gives a message that shows a tree, or quits with the last model") do
      fake = new_fake()
      runner = started(fake, app(fake))
      _ = try next_did(fake)
      _ = try next_did(fake)
      try framed(fake, LOUD)
      try Test.eq(try next_did(fake), painted(LOUD))
      try Test.eq(try next_did(fake), Did.Drawn(["loud", "bars", "Sound"], false))
      try framed(fake, LAST)
      try Test.eq((try Task.await(runner)).level, LAST)
      gone(fake)
    end,
    Test.test("the app goes on and ends while the function of a frame runs, which never runs twice at once") do
      fake = new_fake()
      runner = started(fake, app(fake).with(model: Page(ticks: true)))
      _ = try next_did(fake)
      for _ in 1..5
        _ = try next_did(fake)
      end

      try ended(fake, runner)
      try Test.assert(fake.runs.recv(0).ok?, "it runs")
      Test.assert(not fake.runs.recv(0).ok?, "it runs once")
    end,
    Test.test("a frame that runs when its subscription goes still comes, and the frames start again with it") do
      fake = new_fake()
      runner = started(fake, app(fake))
      _ = try next_did(fake)
      _ = try next_did(fake)
      _ = try fake.runs.recv(WAIT_MS)
      try turned(fake, Page(frames_ms: 0))
      try Test.eq(try next_did(fake), Did.Drawn(["start", "bars", "Sound"], true))
      try fake.levels.send(0.5, WAIT_MS)
      try Test.eq(try next_did(fake), painted(0.5))
      try Test.assert(not fake.runs.recv(50).ok?, "no frame without the subscription")
      try turned(fake, Page(frames_ms: 20))
      try Test.eq(try next_did(fake), painted(0.1))
      _ = try next_did(fake)
      try framed(fake, 0.6)
      try Test.eq(try next_did(fake), painted(0.6))
      ended(fake, runner)
    end,
    Test.test("a crash in the function of a frame ends the app with an error") do
      fake = new_fake()
      Test.assert(not Ui.run(screen(fake), app(fake).with(subscriptions: some(&crashing))).ok?, "an error")
    end,
    Test.test("an error of the screen in paint ends the app with it") do
      fake = new_fake()
      failing = screen(fake).with(paint: some(->(_pictures: List[Wire.Picture]) { error("no window") }))
      Test.eq(Ui.run(failing, app(fake)).message, "no window")
    end,
    Test.test("a screen that paints nothing gets the label as a text, and the frames still reach update") do
      fake = new_fake()
      runner = started_on(screen(fake).with(paint: none), app(fake))
      try Test.eq(try next_did(fake), Did.Drawn(["start", "Sound"], false))
      try framed(fake, 0.5)
      # The next one starts once `update` had the one before.
      _ = try fake.runs.recv(WAIT_MS)
      try fake.events.send(Ui.Event.Own(Page(title: "", level: 0.5)), WAIT_MS)
      try Test.eq(try next_did(fake), Did.Drawn(["level 0.5", "Sound"], false))
      try fake.events.send(Ui.Event.Back, WAIT_MS)
      try Test.eq((try Task.await(runner)).level, 0.5)
      gone(fake)
    end,
  ])
end

# A page with no title keeps the one that the frames gave.
def update(page: Page, msg: Msg) -> Ui.Step[Page, Msg]
  case msg
    Msg.Level(level) if level == LOUD ->
      Ui.Step(
        model: page.with(level: level),
        cmds: [Ui.Cmd.Run(-> { Msg.Turn(page.with(level: level, title: "loud")) })],
      )
    Msg.Level(level) if level == LAST -> Ui.Step(model: page.with(level: level), cmds: [Ui.Cmd.Quit])
    Msg.Level(level) -> Ui.Step(model: page.with(level: level, title: "level #{level}"))
    Msg.Turn(next_page) if next_page.title == "" -> Ui.Step(model: next_page.with(title: page.title))
    Msg.Turn(next_page) -> Ui.Step(model: next_page)
    Msg.Tick -> Ui.Step(model: page)
  end
end

def view(page: Page) -> Node[Msg]
  canvases: List[Node[Msg]] = List.repeat(Ui.canvas("bars", "Sound"), page.canvases)
  if page.rings
    canvases = canvases.push(Ui.canvas("rings", "Rings"))
  end

  Node.Col([Ui.text(page.title), Node.Col(canvases)])
end

def paint(page: Page, key: String) -> List[Shape]
  return [RING] if key == "rings"

  [bar(page.level)]
end

def bar(level: Float) -> Shape = Shape.Rect(0.0, 1.0 - level, 1.0, level, 0.0, 0xFF7C5CFF)

def subscriptions(fake: Fake, page: Page) -> List[Ui.Sub[Msg, Page]]
  subs: List[Ui.Sub[Msg, Page]] = [Ui.Sub.Events(->(given: Page) { Msg.Turn(given) })]
  if page.frames_ms > 0
    subs = subs.push(Ui.Sub.Frames(page.frames_ms, -> { level(fake) }))
  end

  if page.ticks
    subs = subs.push(Ui.Sub.Tick(10, Msg.Tick))
  end

  subs
end

def crashing(_page: Page) -> List[Ui.Sub[Msg, Page]] = [Ui.Sub.Frames(10, -> { Msg.Level("x".to_f!) })]

def level(fake: Fake) -> Msg
  _ = fake.runs.send(true, WAIT_MS)
  Msg.Level(fake.levels.recv(WAIT_MS).unwrap_or(0.0))
end

def app(fake: Fake) -> Ui.App[Page, Msg, Page]
  Ui.App(
    model: Page(),
    update: &update,
    view: &view,
    subscriptions: some(->(page: Page) { subscriptions(fake, page) }),
    paint: some(&paint),
  )
end

def new_fake() -> Fake
  Fake(
    events: Channel.new(64),
    did: Channel.new(1024),
    levels: Channel.new(1),
    runs: Channel.new(64),
    tasks: Task.pending_count(),
  )
end

def screen(fake: Fake) -> Ui.Screen[Page]
  Ui.Screen(
    draw: ->(lines: List[Wire.Line], same: Bool, _heard: Int) { drawn(fake, lines, same) },
    next_event: ->(ms: Int) { given(fake, ms) },
    paint: some(->(pictures: List[Wire.Picture]) { fake.did.send(Did.Painted(pictures), WAIT_MS) }),
  )
end

def drawn(fake: Fake, lines: List[Wire.Line], same: Bool) -> Result[Int]
  try fake.did.send(Did.Drawn(lines.flat_map { |line| line.texts }, same), WAIT_MS)
  ok(1)
end

def given(fake: Fake, ms: Int) -> Result[Optional[Ui.Event[Page]]]
  got = fake.events.recv(ms)
  return ok(some(got.unwrap!)) if got.ok?

  ok(none)
end

def started(fake: Fake, app: Ui.App[Page, Msg, Page]) -> Task[Result[Page]] = started_on(screen(fake), app)

def started_on(screen: Ui.Screen[Page], app: Ui.App[Page, Msg, Page]) -> Task[Result[Page]]
  Task.spawn do Ui.run(screen, app) end
end

def ended(fake: Fake, runner: Task[Result[Page]]) -> Result[Void]
  try fake.events.send(Ui.Event.Back, WAIT_MS)
  _ = try Task.await(runner)
  gone(fake)
end

# The app does not wait for the function of a frame that still runs, and a test does.
def gone(fake: Fake) -> Result[Void]
  fake.levels.close
  last = Time.monotonic_ms() + WAIT_MS
  while Task.pending_count() > fake.tasks and Time.monotonic_ms() < last
    Task.sleep(1)
  end

  ok()
end

def next_did(fake: Fake) -> Result[Did] = fake.did.recv(WAIT_MS)

def painted(level: Float) -> Did = Did.Painted([Wire.Picture(key: "bars", shapes: [bar(level)])])

def turned(fake: Fake, page: Page) -> Result[Void] = fake.events.send(Ui.Event.Own(page), WAIT_MS)

def framed(fake: Fake, level: Float) -> Result[Void]
  _ = try fake.runs.recv(WAIT_MS)
  fake.levels.send(level, WAIT_MS)
end
