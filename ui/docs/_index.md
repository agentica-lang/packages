---
title: ui
description: "A small UI kit: a tree of widgets and an Elm loop, on any screen that a platform gives as a few functions."
category: User interface
keywords: [ui, widgets, elm, button, field, view]
---

`ui` runs an app written as a model, an `update` that changes it on a message and a `view` that shows it as a tree of [widgets](widgets.md). It draws nothing itself: a platform gives a [screen](screen.md), a record of functions: one shows the tree, one waits for an event, and an optional one paints the canvases. It is pure Agentica on [elm-loop](https://www.agentica-lang.com/packages/elm-loop/).

- `view` gives the whole tree each time, and nothing is shown again until a message comes.
- A press is for the tree that the user saw, also when a new one comes before it. It says nothing past 64 newer trees.
- A widget with a value shows the one of the model, once the app has answered all that the user did with it. So what is typed fast is not lost, and an app may refuse a value: the widget goes back to the one of the model.

## Install

Needs Agentica 0.49.0 or later. Add it in a project with an `agentica.toml`, with its prefixed tag and its folder as `--subdir`:

```sh
agentica add ui agentica-lang/packages --tag ui-0.3.0 --subdir ui
```

That writes this line of `agentica.toml`, and the entry of `agentica.lock`:

```toml
[dependencies]
ui = { git = "https://github.com/agentica-lang/packages", tag = "ui-0.3.0", subdir = "ui" }
```

It brings `elm-loop-0.1.0`. A project that also names `elm-loop` needs the same tag: two sources of one package are a `PKG-SOURCE-CONFLICT`.

The releases and their notes are in the [changelog](https://github.com/agentica-lang/packages/blob/main/ui/CHANGELOG.md).

## Example

A counter on a screen that prints the texts of each tree. The user presses the button of the first tree, and goes back once the second one shows.

```agentica
import Ui from "pkg/ui/ui"
import {Node} from "pkg/ui/ui"
import Wire from "pkg/ui/wire"

enum Msg
  Add
end

def update(taps: Int, _msg: Msg) -> Ui.Step[Int, Msg] = Ui.Step(model: taps + 1)

def view(taps: Int) -> Node[Msg]
  Node.Box(Node.Col([Ui.text("#{taps} taps", Ui.Look.Title), Ui.button("Add one", Msg.Add)]))
end

# The user acts on what they see: the version of a tree is how many were shown.
def draw(versions: Channel[Int], events: Channel[Ui.Event[Int]], lines: List[Wire.Line]) -> Result[Int]
  version = try versions.recv(0)
  try versions.send(version + 1, 0)
  puts("tree #{version}: #{lines.flat_map { |line| line.texts }}")
  # The box is 0, the column 1, the text 2 and the button 3.
  event: Ui.Event[Int] = Ui.Event.Widget(version, 3, 0, 0, "")
  if version == 2
    event = Ui.Event.Back
  end

  try events.send(event, 0)
  ok(version)
end

def next_event(events: Channel[Ui.Event[Int]], ms: Int) -> Result[Optional[Ui.Event[Int]]]
  got = events.recv(ms)
  return ok(some(got.unwrap!)) if got.ok?

  ok(none)
end

def main() -> Void
  versions: Channel[Int] = Channel.new(1)
  _ = versions.send(1, 0)
  events: Channel[Ui.Event[Int]] = Channel.new(8)
  screen: Ui.Screen[Int] = Ui.Screen(
    draw: ->(lines: List[Wire.Line], _same: Bool, _heard: Int) { draw(versions, events, lines) },
    next_event: ->(ms: Int) { next_event(events, ms) },
  )

  app: Ui.App[Int, Msg, Int] = Ui.App(model: 0, update: &update, view: &view)
  puts(Ui.run(screen, app))
end
```

```output
tree 1: ["0 taps", "Add one"]
tree 2: ["1 taps", "Add one"]
ok(1)
```

## API

The names are in `pkg/ui/ui`; the widgets have [their page](widgets.md), and `Screen` and `Event` are in [Screens](screen.md).

### `Ui.run(screen: Screen[P], app: App[M, Msg, P]) -> Result[M]`

Runs `app` on `screen` until a command is `Cmd.Quit`, or until the user goes back in an app with no `back`, and gives the last model, as in the example above. It is an error when a function of the app stops with a runtime error or the screen fails.

### `Ui.App`

- `model`: the first model, any type.
- `update(model, msg)`: gives a `Ui.Step`.
- `view(model)`: gives the tree, a `Ui.Node[Msg]`.
- `cmds`: the commands to run at the start (none when left out).
- `back`: the message of the back button; an app that has none ends.
- `paint(model, key)`: `some(&paint)` gives the shapes of the [canvas](widgets.md) with that key. With no `paint` a canvas stays empty.
- `subscriptions`: `some(->(model: M) { ... })` gives the list of what the app listens to while it has that model.

An app with no `subscriptions` does not say the type of the platform's events, so give its variable one: `app: Ui.App[Int, Msg, Int] = Ui.App(...)`, where the last type is the `P` of the screen.

### `Ui.Sub`

- `Sub.Tick(ms, msg)`: `msg` every `ms` milliseconds (10 or more).
- `Sub.Events(message)`: each event of the platform's own, as `message(event)`. Its type is the `P` of the screen.
- `Sub.Frames(ms, work)`: for a picture that moves, the message that `work()` gives every `ms` milliseconds (10 or more).

Each message makes a new tree, so with a short period a long press says nothing: it is past 64 trees. Only the ones of `Frames` make none.

**After a message of `Frames` only the canvases are painted, and `view` is not called.** So `update` changes for it only what `paint` shows: the height of the bars, and not a title, which would wait for the next message of another kind. That one shows everything again, canvases too. To show something else at once, such as the title of the next track, give a `Cmd.Run` with a message for it: that message makes a tree. This is what makes a frame cost the same beside a list of 10,000 rows.

- `work` runs in a task of its own, as the one of a `Cmd.Run`, and a crash in it ends the app with an error.
- While `work` runs the next times are left out, also those of another `Frames`: an app needs only one.
- When the subscription goes while `work` runs, its message still comes. Take the subscription away when the picture is at rest, and it costs nothing.
- The messages come with no canvas in the tree too, and show nothing.

### `Ui.Step`

What `update` gives: `model`, the next model, and `cmds`, the commands to run (none when left out). It is the type of [elm-loop](https://www.agentica-lang.com/packages/elm-loop/).

### `Ui.Cmd`

`Cmd.Run(work)`, `Cmd.Suspend(work)` or `Cmd.Quit`, the type of [elm-loop](https://www.agentica-lang.com/packages/elm-loop/), which has the rules of each one. A `Screen` gives nothing away, so `Suspend` just waits for `work`.
