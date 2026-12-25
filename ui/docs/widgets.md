---
title: Widgets
weight: 1
description: "The widgets of ui: rows, columns and boxes, texts, buttons, switches, choices, sliders, fields, pictures, canvases and web pages."
---

A `Ui.Node[Msg]` is a part of a screen, and `Msg` is what `update` gets. The parts that hold others are written as variants, `Node.Col([...])`, and the rest with functions. A part in a variable needs its type, and a component of your own is a function that gives a `Node`.

```agentica
import Ui from "pkg/ui/ui"
import {Node} from "pkg/ui/ui"

enum Msg
  Name(String)
  News(Bool)
  Size(Int)
  Volume(Float)
  Send
end

struct Form
  name: String = ""
  news: Bool = false
  size: Int = 0
  volume: Float = 0.5
end

def view(form: Form) -> Node[Msg]
  Node.Scroll("form", Node.Col([
    Ui.text("Your order", Ui.Look.Title),
    Ui.field("name", form.name, ->(text: String) { Msg.Name(text) }, hint: "Name"),
    Ui.toggle("Send me news", form.news, ->(on: Bool) { Msg.News(on) }),
    Ui.choice(["Small", "Large"], form.size, ->(index: Int) { Msg.Size(index) }),
    Node.Row([Ui.text("Volume"), Ui.slider(form.volume, 0.0, 1.0, ->(to: Float) { Msg.Volume(to) })]),
    Ui.button("Send", Msg.Send, enabled: form.name != ""),
  ]))
end
```

Rules for all of them:

- No function here fails. A widget with `enabled: false` shows, and says nothing.
- `change` gives the message for the new value. The widget shows the value of the model, so `update` has to keep it.
- A widget keeps what the platform holds of it, such as the focus or how far a list is scrolled, while it is of the same kind and in the same place of the tree. Some have a `key`: another key is another widget.
- A slider, a progress bar, a field, a web page, a canvas, a `Scroll` and a `Spacer` fill the room that the others of a row leave; in a column a web page, a canvas, a `Scroll` and a `Spacer` do.

The examples below use a widget with no screen: `Wire.message` gives what it says for a value ([Screens](screen.md) has the values).

## `Ui.Node[Msg]`

A part of a screen. These variants hold others, and the rest are made with the functions below.

- `Node.Row(children)`: side by side, each as wide as it needs. Where they do not fit the last ones get less, or nothing: put a `Fill` around the one that gives way.
- `Node.Col(children)`: one under another, each with the whole width.
- `Node.Box(child)`: a child on a panel.
- `Node.Fill(child)`: a child of a row or a column that takes the room the others leave. Several of them share it.
- `Node.Spacer`: free room that fills.
- `Node.Scroll(key, child)`: a child that may be higher than its room. In a column it fills too. With another key it starts at its top.

## Functions

### `Ui.text(text: String, look: Look = Look.Body, align: Align = Align.Start) -> Node[Msg]`

One line of text, cut with "…" where it does not fit. It says nothing.

```agentica
import Ui from "pkg/ui/ui"
import {Node} from "pkg/ui/ui"
import Wire from "pkg/ui/wire"

def main() -> Void
  tree: Node[Int] = Ui.text("Hello", Ui.Look.Title)
  for line in Wire.flat(tree, Wire.Flat()).lines
    puts("#{line.kind} #{Wire.flags(line)} #{line.value} #{line.texts}")
  end
end
```

```output
5 0 1 ["Hello"]
```

### `Ui.button(label: String, msg: Msg, tone: Tone = Tone.Strong, enabled: Bool = true) -> Node[Msg]`

Gives `msg` when it is pressed.

```agentica
import Ui from "pkg/ui/ui"
import Wire from "pkg/ui/wire"

def main() -> Void
  puts(Wire.message(Ui.button("Send", "send it"), 0, ""))
end
```

```output
some("send it")
```

### `Ui.icon_button(file: String, label: String, msg: Msg, tone: Tone = Tone.Strong, enabled: Bool = true) -> Node[Msg]`

A button that shows an icon and gives `msg` when it is pressed. `file` is an SVG file of one colour, a path like the one of an image, and it is drawn in the colour of the button's text, so that one file works on light and dark. `label` is its name: a platform says it where it has tooltips or a screen reader, and shows it when the file cannot be read. It has a size of its own, which the platform chooses, and stands in the row or at the start of the column.

```agentica
import Ui from "pkg/ui/ui"
import Wire from "pkg/ui/wire"

def main() -> Void
  play = Ui.icon_button("icons/play.svg", "Play", "play!")
  puts(Wire.message(play, 0, ""))
end
```

```output
some("play!")
```

### `Ui.toggle(label: String, on: Bool, change: Fn[Bool, Msg], enabled: Bool = true) -> Node[Msg]`

A switch; `change` gets the new value.

```agentica
import Ui from "pkg/ui/ui"
import Wire from "pkg/ui/wire"

def main() -> Void
  news = Ui.toggle("News", false, ->(on: Bool) { "news: #{on}" })
  puts(Wire.message(news, 1, ""))
end
```

```output
some("news: true")
```

### `Ui.checkbox(label: String, on: Bool, change: Fn[Bool, Msg], enabled: Bool = true) -> Node[Msg]`

As `toggle`, with a box to check.

```agentica
import Ui from "pkg/ui/ui"
import Wire from "pkg/ui/wire"

def main() -> Void
  agree = Ui.checkbox("I agree", true, ->(on: Bool) { "agree: #{on}" })
  puts(Wire.message(agree, 0, ""))
end
```

```output
some("agree: false")
```

### `Ui.choice(options: List[String], selected: Int, change: Fn[Int, Msg], enabled: Bool = true) -> Node[Msg]`

One of some options; `change` gets the index of the one picked. A `selected` outside them marks none.

```agentica
import Ui from "pkg/ui/ui"
import Wire from "pkg/ui/wire"

def main() -> Void
  size = Ui.choice(["Small", "Large"], 0, ->(index: Int) { "size #{index}" })
  puts(Wire.message(size, 1, ""))
  puts(Wire.message(size, 2, ""))
end
```

```output
some("size 1")
none
```

### `Ui.slider(value: Float, low: Float, high: Float, change: Fn[Float, Msg], enabled: Bool = true) -> Node[Msg]`

A number from `low` to `high` in 1,000 steps; `change` gets each new one while it moves. With `high` not above `low` it does not move and says nothing.

```agentica
import Ui from "pkg/ui/ui"
import Wire from "pkg/ui/wire"

def main() -> Void
  volume = Ui.slider(0.0, 0.0, 10.0, ->(to: Float) { "volume #{to}" })
  puts(Wire.message(volume, 500, ""))
end
```

```output
some("volume 5.0")
```

### `Ui.progress(done: Float) -> Node[Msg]`

How much is done, from 0.0 to 1.0; a number outside shows as the nearest one. It says nothing.

```agentica
import Ui from "pkg/ui/ui"
import {Node} from "pkg/ui/ui"
import Wire from "pkg/ui/wire"

def main() -> Void
  tree: Node[Int] = Ui.progress(0.5)
  for line in Wire.flat(tree, Wire.Flat()).lines
    puts("#{line.kind} #{Wire.flags(line)} #{line.value} #{line.texts}")
  end
end
```

```output
11 0 500 []
```

### `Ui.field(key: String, text: String, change: Fn[String, Msg], hint: String = "", password: Bool = false, enabled: Bool = true) -> Node[Msg]`

One line to type in; `change` gets the whole text after each change. Two fields have two keys. A text above it that comes and goes, such as an error, is there also when it is empty, so that the field keeps its place and its focus.

```agentica
import Ui from "pkg/ui/ui"
import Wire from "pkg/ui/wire"

def main() -> Void
  name = Ui.field("name", "", ->(text: String) { "name: #{text}" }, hint: "Your name")
  puts(Wire.message(name, 0, "Ada"))
end
```

```output
some("name: Ada")
```

### `Ui.image(file: String, label: String = "") -> Node[Msg]`

The picture of `file`, a path of the machine that shows it; a relative one is from the folder of the program that runs. It moves when the file is an animation, and says nothing. The platform decides which formats it reads. `label` is its name, for a screen that cannot draw it or that reads aloud. When the file cannot be shown the label is in its place, or with no label a line that says so, and the app goes on.

It keeps its proportions and never grows over its own size, one pixel of the file for one of the screen's units:

- In a column it is as wide as the column, up to its own width, and in the middle of it.
- In a row it is as wide as itself, and less where it does not fit.
- With a `Fill` around it in a column it has the height that is left too, and is whole in the middle of that room. In a row a `Fill` gives it the width that is left.

```agentica
import Ui from "pkg/ui/ui"
import {Node} from "pkg/ui/ui"
import Wire from "pkg/ui/wire"

def main() -> Void
  tree: Node[Int] = Node.Fill(Ui.image("art/cover.png", "The cover"))
  for line in Wire.flat(tree, Wire.Flat()).lines
    puts("#{line.kind} #{Wire.flags(line)} #{line.texts}")
  end
end
```

```output
14 16 ["art/cover.png", "The cover"]
```

### `Ui.canvas(key: String, label: String = "") -> Node[Msg]`

A place for a picture that the app draws with [shapes](#uishape): `App.paint` gives them for the `key`, from the model. It says nothing. `label` is its name, for a screen that cannot draw it or that reads aloud. Two canvases with one key show the same picture. It has no height of its own: when a `Node.Box` or a `Node.Row` in a column holds it, put a `Node.Fill` around that one, and do not put it in a `Scroll`.

A picture that moves gets its numbers with [`Sub.Frames`](_index.md#uisub), after which only the canvases are painted. Bars that jump up with the sound and fall slowly:

```agentica
import Ui from "pkg/ui/ui"
import {Node, Shape} from "pkg/ui/ui"

BARS = 24

enum Msg
  Toggle
  Heard(List[Float])
end

struct Player
  levels: List[Float]
  playing: Bool = false
end

def view(player: Player) -> Node[Msg]
  Node.Col([
    Ui.canvas("bars", "The sound that plays"),
    Ui.toggle("Play", player.playing, ->(_on: Bool) { Msg.Toggle }),
  ])
end

def paint(player: Player, _key: String) -> List[Shape]
  step = 1.0 / BARS.to_f
  bars: List[Shape] = []
  for level in player.levels
    bars = bars.push(Shape.Rect(bars.size.to_f * step, 1.0 - level, step * 0.8, level, 0.01, 0xFF7C5CFF))
  end

  bars
end

def update(player: Player, msg: Msg) -> Ui.Step[Player, Msg]
  case msg
    Msg.Toggle -> Ui.Step(model: player.with(playing: not player.playing))
    # A frame: only `paint` shows what changes here.
    Msg.Heard(bands) -> Ui.Step(model: player.with(levels: fallen(player.levels, bands)))
  end
end

def fallen(before: List[Float], now: List[Float]) -> List[Float]
  (0...BARS).to_a.map { |bar| [now[bar], before[bar] - 0.04].max.unwrap! }
end

# At rest there are no frames.
def subscriptions(player: Player) -> List[Ui.Sub[Msg, Int]]
  return [] if not player.playing and player.levels.all? { |level| level <= 0.0 }

  [Ui.Sub.Frames(33, -> { Msg.Heard(bands(player.playing)) })]
end

# In place of the sound of a real player.
def bands(playing: Bool) -> List[Float]
  return List.repeat(0.0, BARS) if not playing

  (0...BARS).to_a.map { |_| Random.float() }
end

def app() -> Ui.App[Player, Msg, Int]
  Ui.App(
    model: Player(levels: List.repeat(0.0, BARS)),
    update: &update,
    view: &view,
    paint: some(&paint),
    subscriptions: some(&subscriptions),
  )
end
```

### `Ui.web(key: String, url: String, on_event: Fn[WebEvent, Msg], javascript: Bool = false) -> Node[Msg]`

One web page; `on_event` gets each `WebEvent`. The same key with another url loads that url, and the same key and url never reload. An empty url loads nothing. JavaScript is off unless `javascript` is true; a page with it may post any text, so take a `Message` as input from the web, like typed text.

```agentica
import Ui from "pkg/ui/ui"
import Wire from "pkg/ui/wire"

def main() -> Void
  page = Ui.web("help", "https://example.com/", ->(event: Ui.WebEvent) { "#{event}" })
  puts(Wire.message(page, 3, "Example"))
end
```

```output
some("WebEvent.Title(\"Example\")")
```

## Types

### `Ui.Look`

How a text looks: `Body`, `Title` or `Note`.

### `Ui.Align`

Where a text is in its width: `Start`, `Middle` or `End`.

### `Ui.Tone`

How much a button stands out: `Strong` or `Quiet`.

### `Ui.Shape`

A part of the picture of a canvas; a later one is over the ones before.

- `Rect(x, y, width, height, radius, color)`: filled, with round corners of that radius.
- `Circle(x, y, radius, color)`: filled, around `x, y`.
- `Line(x1, y1, x2, y2, width, color)`: with round ends.
- `Polygon(points, color)`: filled, through the points `[x1, y1, x2, y2, ...]`, with no sides that cross.

`x` and `y` go from 0.0 to 1.0 over the place of the canvas, from its top left corner, so a picture fills any place and follows it when it is resized. What is outside is cut. A radius and the width of a line are shares of the shorter side, so a circle is round in any place. A color is `0xAARRGGBB`: `0xFF7C5CFF` is violet, and with no `FF` in front it is clear.

A shape that cannot be drawn is left out, and the rest shows: one with a number that is not from -1,000 to 1,000 or is NaN, a negative size, fewer than 3 points, or an `x` without its `y`. There is no limit of shapes, but each frame sends all the shapes of a canvas that changed: some hundreds are cheap, and many thousands are not.

### `Ui.WebEvent`

- `Loaded(url)`: the page loaded, also with an error status.
- `Failed(url, reason)`: the page itself could not load, or stopped.
- `Message(text)`: its script posted a text.
- `Title(text)`: the title it had when it loaded; a page with none sends none.
