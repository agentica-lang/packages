---
title: elm-loop
description: "The Elm loop for any UI: a model, messages, commands and subscriptions as values, generic over the view and the event."
category: User interface
keywords: [ui, elm, loop, model, update, view, event]
---

`elm-loop` runs a program written as a model, an `update` that changes it on a message and a `view` that shows it. `update` and `view` are pure; the loop alone draws, waits for events, keeps time and runs the commands. It is generic over your view type `V` and event type `E`, in pure Agentica with no dependencies, so the same loop runs on a terminal, a phone or a test.

What draws and gives the events is a `Loop.Backend`, a record of functions. [agentica-tui](https://github.com/agentica-lang/agentica-tui) has the terminal one.

## Install

Needs Agentica 0.40.0 or later. Add it in a project with an `agentica.toml`, with its prefixed tag and its folder as `--subdir`:

```sh
agentica add elm-loop agentica-lang/packages --tag elm-loop-0.1.0 --subdir elm-loop
```

That writes this line of `agentica.toml`, and the entry of `agentica.lock`:

```toml
[dependencies]
elm-loop = { git = "https://github.com/agentica-lang/packages", tag = "elm-loop-0.1.0", subdir = "elm-loop" }
```

The releases and their notes are in the [changelog](https://github.com/agentica-lang/packages/blob/main/elm-loop/CHANGELOG.md).

## Example

A counter whose view is a `String` and whose events are touches (a `Float`) that wait in a channel. The third touch ends it.

```agentica
import Loop from "pkg/elm-loop/loop"

enum Msg
  Touch(Float)
end

def update(taps: Int, _msg: Msg) -> Loop.Step[Int, Msg]
  return Loop.Step(model: taps + 1, cmds: [Loop.Cmd.Quit]) if taps == 2

  Loop.Step(model: taps + 1)
end

def view(taps: Int) -> String = "#{taps} taps"

def subscriptions(_taps: Int) -> List[Loop.Sub[Msg, Float]] = [Loop.Sub.Events(->(x) { Msg.Touch(x) })]

def draw(text: String, last: Optional[String]) -> Result[String]
  if last.none?
    puts("first frame: #{text}")
  end

  ok(text)
end

def next_touch(touches: Channel[Float], ms: Int) -> Result[Optional[Float]]
  got = touches.recv(ms)
  return ok(some(got.unwrap!)) if got.ok?

  ok(none)
end

def main() -> Void
  touches: Channel[Float] = Channel.new(8)
  for x in [1.0, 2.0, 3.0]
    _ = touches.send(x, 0)
  end

  backend = Loop.Backend(draw: &draw, next_event: ->(ms) { next_touch(touches, ms) })
  app = Loop.App(model: 0, update: &update, view: &view, subscriptions: &subscriptions)
  puts(Loop.program(backend, app))
end
```

```output
first frame: 0 taps
ok(3)
```

## API

The names are in `pkg/elm-loop/loop`.

### `Loop.program(backend: Backend[V, E, S], app: App[M, Msg, V, E]) -> Result[M]`

Runs `app` on `backend` until a command is `Cmd.Quit`, and gives the last model. The loop takes every message that is waiting, gives each to `update`, then draws `view(model)` once. The messages after a quit never reach `update`, and an event that comes after it may be lost.

It is an error when the backend fails, or when `update`, `view`, `subscriptions` or the function of a command stops with a runtime error.

### `Loop.App`

- `model`: the first model, any type.
- `update(model, msg)`: gives a `Loop.Step`.
- `view(model)`: gives your `V`.
- `subscriptions(model)`: what the loop listens to while the model is this one.
- `cmds`: the commands to run at the start (none when left out).

### `Loop.Step`

What `update` gives: `model`, the next model, and `cmds`, the commands to run (none when left out).

### `Loop.Cmd`

- `Cmd.Run(work)`: calls `work` in a task of its own; the message it returns goes to `update`.
- `Cmd.Suspend(work)`: gives the screen of the backend away while `work` runs, takes it again and gives the message to `update`. The loop updates and draws nothing meanwhile. With no `suspend` in the backend it just waits for `work`.
- `Cmd.Quit`: ends the loop, and the other commands of its step never start, nor do those of the messages taken together with it: `[Cmd.Run(save), Cmd.Quit]` does not call `save`. To save and then quit, give `Cmd.Run(save)` alone and give `Cmd.Quit` on the message that `save` returns.

A command that loads its first text in a task of its own:

```agentica
import Loop from "pkg/elm-loop/loop"

def update(_text: String, loaded: String) -> Loop.Step[String, String]
  Loop.Step(model: loaded, cmds: [Loop.Cmd.Quit])
end

def subscriptions(_text: String) -> List[Loop.Sub[String, Int]] = []

def no_event(ms: Int) -> Result[Optional[Int]]
  Task.sleep(ms)
  ok(none)
end

def drawn(text: String, _last: Optional[Int]) -> Result[Int]
  puts("[#{text}]")
  ok(0)
end

def main() -> Void
  app = Loop.App(
    model: "loading",
    update: &update,
    view: ->(text: String) { text },
    subscriptions: &subscriptions,
    cmds: [Loop.Cmd.Run(-> { "loaded" })],
  )

  puts(Loop.program(Loop.Backend(draw: &drawn, next_event: &no_event), app))
end
```

```output
[loading]
ok("loaded")
```

### `Loop.Sub`

- `Sub.Events(message)`: each event of the backend as `message(event)`.
- `Sub.Tick(ms, msg)`: `msg` every `ms` milliseconds (10 or more; less counts as 10). The period starts when the subscription first appears and stops when `subscriptions` no longer gives it. A tick that falls due while messages come goes with them.

### `Loop.Backend`

What the loop needs of a UI. `S` is what `draw` keeps between frames; a UI with nothing to keep can use any type.

- `draw(view, last)`: shows a view and gives what to keep for the next frame. `last` is what it gave before, or none for the first frame and after one that has to start from nothing.
- `next_event(ms)`: waits up to `ms` milliseconds for an event. It gives none when none came, and an error once the UI is gone. It runs in a task of its own, called again and again, and the loop only stops it between two calls: keep a call to about 50 ms or less.
- `invalidates` (optional): true for an event that makes the last frame wrong, such as a resize; the next `draw` gets none.
- `suspend` (optional): for `Cmd.Suspend`; gives the screen away, and gives the function that takes it again with the events that follow. It must give no event while its screen is away.

While a `Cmd.Suspend` runs, `next_event` is still called: the events that wait when its function ends (the first 1,024) reach `update` before its message, and the rest after it.
