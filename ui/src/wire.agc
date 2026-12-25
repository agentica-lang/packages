## A tree as the lines that a screen reads, each part before its children.

import {Align, Look, Node, Shape, Tone, WebEvent} from "node"

## A line says all that shows: two equal lists are the same screen.
struct Line
  kind: Int
  flags: Int = 0
  fills: Bool = false
  value: Int = 0
  children: Int = 0
  texts: List[String] = []
end

## What the canvases with that key show.
struct Picture
  key: String
  shapes: List[Shape] = []
end

## The number of a widget is its place in both lists.
struct Flat[Msg]
  lines: List[Line] = []
  nodes: List[Node[Msg]] = []
end

def flat[Msg](node: Node[Msg], before: Flat[Msg]) -> Flat[Msg]
  part = inside(node)
  after = Flat(lines: before.lines.push(line_of(node)), nodes: before.nodes.push(part))
  for child in children_of(part)
    after = flat(child, after)
  end

  after
end

## The flags of a line, with the one of a part that fills.
def flags(line: Line) -> Int = line.flags + flag(line.fills, FILL)

## What `node` says when it is used: the value is 0 or 1, the index of an option or the steps of a slider.
def message[Msg](node: Node[Msg], value: Int, text: String) -> Optional[Msg]
  case node
    Node.Button(_, msg, _, _) -> some(msg)
    Node.IconButton(_, _, msg, _, _) -> some(msg)
    Node.Toggle(_, _, change, _) -> some(change.call(value != 0))
    Node.Checkbox(_, _, change, _) -> some(change.call(value != 0))
    Node.Choice(options, _, change, _) ->
      return none if index_in(options, value) < 0

      some(change.call(value))
    Node.Slider(_, low, high, change, _) ->
      return none if not (high > low)

      some(change.call(low + ((high - low) * value.to_f) / STEPS))
    Node.Field(_, _, _, change, _, _) -> some(change.call(text))
    Node.Web(_, _, change, _) -> web_event(change, value, text)
    _ -> none
  end
end

## The keys of the canvases, each one once.
def canvases(lines: List[Line]) -> List[String]
  lines.select { |line| line.kind == CANVAS }.map { |line| line.texts[0] }.uniq
end

## The lines for a screen that draws no canvas: a text with the label in the place of each one.
def labelled(lines: List[Line]) -> List[Line] = lines.map { |line| label_of(line) }

## The picture without the shapes that no screen can draw, so that each one does not have to look: a number that is not
## from -1,000 to 1,000 (nor is NaN), a negative size, or points that are no polygon.
def picture(key: String, shapes: List[Shape]) -> Picture
  Picture(key: key, shapes: shapes.select { |shape| drawable?(shape) })
end

private

# A protocol with the screens that read the lines: a number never changes its meaning.
ROW = 0
COL = 1
BOX = 2
SPACER = 3
SCROLL = 4
TEXT = 5
BUTTON = 6
TOGGLE = 7
CHECKBOX = 8
CHOICE = 9
SLIDER = 10
PROGRESS = 11
FIELD = 12
# Web: no children; texts are [key, url] and its identity is the key, as with
# Field. Its news comes as an Event.Widget like every widget's, with
# serial 0 (it is news, not a value to echo): value 0 is Loaded (text: the
# url), 1 Failed (text: the url, a newline, and the error), 2 Message (text:
# what the page posted), 3 Title (text: the title it had on loading). Any
# other value says nothing.
WEB = 13
IMAGE = 14
ICON_BUTTON = 15
CANVAS = 16

# Flags.
ENABLED = 1
STRONG = 2
MIDDLE = 4
END = 8
FILL = 16
PASSWORD = 32
SCRIPT = 64

# From the low end of a slider to its high one.
STEPS = 1000.0

# How far from its place a shape may go, in sizes of the place: a screen may keep its numbers in 32 bits.
REACH = 1000.0

# A `Fill` is a flag of its child and no widget.
def inside[Msg](node: Node[Msg]) -> Node[Msg]
  case node
    Node.Fill(child) -> inside(child)
    _ -> node
  end
end

def children_of[Msg](node: Node[Msg]) -> List[Node[Msg]]
  case node
    Node.Row(children) -> children
    Node.Col(children) -> children
    Node.Box(child) -> [child]
    Node.Scroll(_, child) -> [child]
    _ -> []
  end
end

def line_of[Msg](node: Node[Msg]) -> Line
  case node
    Node.Row(children) -> Line(kind: ROW, children: children.size)
    Node.Col(children) -> Line(kind: COL, children: children.size)
    Node.Box(_) -> Line(kind: BOX, children: 1)
    Node.Fill(child) -> line_of(child).with(fills: true)
    Node.Spacer -> Line(kind: SPACER, fills: true)
    Node.Scroll(key, _) -> Line(kind: SCROLL, fills: true, children: 1, texts: [key])
    Node.Text(text, look, align) -> Line(kind: TEXT, flags: gravity(align), value: number_of(look), texts: [text])
    Node.Button(label, _, tone, enabled) -> Line(kind: BUTTON, flags: button_flags(tone, enabled), texts: [label])
    Node.Toggle(label, on, _, enabled) -> control(TOGGLE, enabled, flag(on, 1), [label])
    Node.Checkbox(label, on, _, enabled) -> control(CHECKBOX, enabled, flag(on, 1), [label])
    Node.Choice(options, selected, _, enabled) -> control(CHOICE, enabled, index_in(options, selected), options)
    Node.Slider(value, low, high, _, enabled) ->
      control(SLIDER, enabled and high > low, share(value - low, high - low), [])
    Node.Progress(done) -> Line(kind: PROGRESS, value: share(done, 1.0))
    Node.Field(key, text, hint, _, password, enabled) ->
      Line(kind: FIELD, flags: flag(enabled, ENABLED) + flag(password, PASSWORD), texts: [key, text, hint])
    Node.Web(key, url, _, javascript) -> Line(kind: WEB, flags: flag(javascript, SCRIPT), texts: [key, url])
    Node.Image(file, label) -> Line(kind: IMAGE, texts: [file, label])
    Node.IconButton(file, label, _, tone, enabled) ->
      Line(kind: ICON_BUTTON, flags: button_flags(tone, enabled), texts: [file, label])
    Node.Canvas(key, label) -> Line(kind: CANVAS, fills: true, texts: [key, label])
  end
end

def label_of(line: Line) -> Line
  return line if line.kind != CANVAS

  Line(kind: TEXT, fills: true, value: number_of(Look.Note), texts: [line.texts[1]])
end

def drawable?(shape: Shape) -> Bool
  case shape
    Shape.Rect(x, y, width, height, radius, _) -> near?([x, y]) and sizes?([width, height, radius])
    Shape.Circle(x, y, radius, _) -> near?([x, y]) and sizes?([radius])
    Shape.Line(x1, y1, x2, y2, width, _) -> near?([x1, y1, x2, y2]) and sizes?([width])
    Shape.Polygon(points, _) -> points.size >= 6 and points.size % 2 == 0 and near?(points)
  end
end

def near?(numbers: List[Float]) -> Bool = numbers.all? { |number| number >= -REACH and number <= REACH }

def sizes?(numbers: List[Float]) -> Bool = numbers.all? { |number| number >= 0.0 and number <= REACH }

# The news of a Web widget, by the code in the event's value (see WEB above).
def web_event[Msg](change: Fn[WebEvent, Msg], code: Int, text: String) -> Optional[Msg]
  case code
    0 -> some(change.call(WebEvent.Loaded(text)))
    1 ->
      parts = text.split("\n")
      return none if parts.empty?

      some(change.call(WebEvent.Failed(parts[0], parts.drop(1).join("\n"))))
    2 -> some(change.call(WebEvent.Message(text)))
    3 -> some(change.call(WebEvent.Title(text)))
    _ -> none
  end
end

def button_flags(tone: Tone, enabled: Bool) -> Int = flag(enabled, ENABLED) + flag(tone == Tone.Strong, STRONG)

def control(kind: Int, enabled: Bool, value: Int, texts: List[String]) -> Line
  Line(kind: kind, flags: flag(enabled, ENABLED), value: value, texts: texts)
end

# -1 for an index outside the options.
def index_in(options: List[String], index: Int) -> Int
  return index if index >= 0 and index < options.size

  -1
end

# In steps; nothing is done in an empty range, or in one that is too wide for a Float.
def share(part: Float, whole: Float) -> Int
  return 0 if not (whole > 0.0 and part > 0.0)

  done = part / whole
  return 0 if not (done >= 0.0)

  (done.clamp(0.0, 1.0) * STEPS + 0.5).to_i!
end

def flag(on: Bool, bit: Int) -> Int
  return bit if on

  0
end

def gravity(align: Align) -> Int
  case align
    Align.Start -> 0
    Align.Middle -> MIDDLE
    Align.End -> END
  end
end

def number_of(look: Look) -> Int
  case look
    Look.Body -> 0
    Look.Title -> 1
    Look.Note -> 2
  end
end
