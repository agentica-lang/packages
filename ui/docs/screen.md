---
title: Screens
weight: 2
description: "How a platform shows the trees of ui: the Screen record, its events, and the lines of a tree with their numbers."
---

A platform runs the kit with a `Ui.Screen[P]`, where `P` is the type of its own events (a sensor, say). The [first page](_index.md) has a whole one.

## `Ui.Screen`

- `draw(lines, same, heard)`: shows a tree and gives its version, a new one each time. `same` is true when the lines are equal to the last ones: the widgets stay as they are, but the tree still needs a new version, as they may say something else. `heard` is the number of the last value that the app has answered, of any widget: a widget takes the value of a tree when `heard` is at or past the last number that this widget sent, and keeps what the user did until then.
- `next_event(ms)`: waits up to `ms` milliseconds for an event. It gives none when none came, and an error once the screen is gone. It runs in a task of its own, and must give back at least every 50 ms or so.

- `paint(pictures)`: optional. Shows the `Wire.Picture` of each canvas that is new or changed: keep the shapes by `key` and draw them where the tree has a canvas (16) with it, until the next picture of that key. A new one comes just before the `draw` of its first tree, so a `draw` forgets the keys that its tree does not have. With no `paint` a text with the label (5, a note that fills) comes in the place of each canvas.

A platform takes `paint` as it takes `draw`: `Ui.Screen(draw: ..., next_event: ..., paint: some(->(pictures: List[Wire.Picture]) { show(pictures) }))`. Drawing a picture again must not draw the tree again.

## `Ui.Event`

- `Event.Widget(version, number, serial, value, text)`: the use of a widget. `version` is the one of the tree that the user saw, and `number` the place of its line, from 0. `serial` is 0 for a press and for the news of a web page; each value that the user changes has the next number of one sequence for all the widgets of the screen, from 1, which comes back as `heard`. A button, icon button, toggle, checkbox, choice, slider or field without the flag 1 must send no event: the kit does not check it.
- `Event.Back`: the back button.
- `Event.Own(event)`: an event of the platform's own, for `Sub.Events`. With no such subscription it is dropped.

## The lines of a tree

The names are in `pkg/ui/wire`; none of its functions fails.

### `Wire.Line`

A widget, which comes before its children: `kind`, `flags`, `fills` (asks for the room that is left), `value`, `children` (how many) and `texts`. The numbers are a protocol, and they do not change:

| Kind | Widget | `value` | `texts` | `value` of its event |
|---|---|---|---|---|
| 0 | row | | | |
| 1 | column | | | |
| 2 | box | | | |
| 3 | spacer | | | |
| 4 | scroll | | key | |
| 5 | text | 0 body, 1 title, 2 note | text | |
| 6 | button | | label | |
| 7 | toggle | 0 or 1 | label | 0 or 1 |
| 8 | checkbox | 0 or 1 | label | 0 or 1 |
| 9 | choice | index, or -1 | options | index |
| 10 | slider | 0 to 1,000 | | 0 to 1,000 |
| 11 | progress | 0 to 1,000 | | |
| 12 | field | | key, text, hint | (its text is the event's) |
| 13 | web | | key, url | 0 loaded (url), 1 failed (url, a newline, reason), 2 message, 3 title |
| 14 | image | | file, label (may be empty) | |
| 15 | icon button | | file, label | |
| 16 | canvas | | key, label (may be empty) | |

A new widget gets a new number, so a screen older than `ui` may get one that it does not know. The screen decides what comes then: give an error from `draw` that says the number, which ends the app, or show a line of text in its place, after reading the `children` lines too.

The flags add up: 1 enabled (6 to 10, 12 and 15 only), 2 a strong button (6 and 15), 4 text in the middle, 8 text at the end, 16 fills, 32 password, 64 JavaScript.

Some kinds fill with no flag, so a platform adds the rule: in a row a slider, a progress bar, a field and a web page (10 to 13) take the room that is left, and in a column a web page (13) does. An image (14) does not; [widgets](widgets.md) has its sizes.

### `Wire.flags(line: Line) -> Int`

The flags of a line to send, with the 16 of a line that fills, which `line.flags` does not have.

```agentica
import Wire from "pkg/ui/wire"

def main() -> Void
  puts(Wire.flags(Wire.Line(kind: 5, flags: 4, fills: true)))
end
```

```output
20
```

### `Wire.Flat[Msg]`

A tree as two lists: `lines`, and `nodes`, the node of each line. The number of a widget is its place in both. `Wire.Flat()` is empty.

### `Wire.flat(node: Node[Msg], before: Flat[Msg]) -> Flat[Msg]`

The tree after what `before` has. `run` calls it; a test of a view can too.

```agentica
import Ui from "pkg/ui/ui"
import {Node} from "pkg/ui/ui"
import Wire from "pkg/ui/wire"

def main() -> Void
  tree: Node[Int] = Node.Row([Node.Fill(Ui.text("Ready?")), Ui.button("Go", 1)])
  for line in Wire.flat(tree, Wire.Flat()).lines
    puts("#{line.kind} #{Wire.flags(line)} #{line.texts}")
  end
end
```

```output
0 0 []
5 16 ["Ready?"]
6 3 ["Go"]
```

### `Wire.Picture`

What the canvases with one key show: `key`, and `shapes`, a list of [`Ui.Shape`](widgets.md) from the back to the front. `x` and `y` go from 0.0 to 1.0 over the place of the canvas, and what is outside is cut. A radius and the width of a line are shares of the shorter side. A screen reader gets the label of the canvas, with an empty one nothing, and never the shapes.

`run` makes it with `Wire.picture(key, shapes)`, which leaves out what no screen can draw, so a screen does not look for it: a number that is not from -1,000 to 1,000 or is NaN, a negative size, and a polygon with fewer than 3 points or an `x` without its `y`. The color is an Int that may have more than its 32 bits: take the low ones.

### `Wire.message(node: Node[Msg], value: Int, text: String) -> Optional[Msg]`

What a node says for the value and the text of an event; none for a value that it cannot have, or a node that says nothing.

```agentica
import Ui from "pkg/ui/ui"
import Wire from "pkg/ui/wire"

def main() -> Void
  stars = Ui.choice(["1", "2", "3"], 0, ->(index: Int) { index + 1 })
  puts(Wire.message(stars, 2, ""))
  puts(Wire.message(stars, 9, ""))
end
```

```output
some(3)
none
```
