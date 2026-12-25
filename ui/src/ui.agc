## A small UI kit: a tree of widgets and an Elm loop, on any screen that can show the tree.
##
## An app is a model, an `update` that changes it on a message, and a `view` that shows it as a tree of widgets.
## `view` gives the whole tree each time. A component of your own is a function that gives a `Node`. A part in a
## variable needs its type: `title: Node[Msg] = Ui.text("Hello")`.
##
## A press is for the tree that the user saw, also when a new one comes before it. It says nothing when no button is in
## that place, or past 64 new trees in that time.
##
## A widget with a value shows the one of the model, once the app has answered all that the user did with it. So what is
## typed fast is never lost, and an app may refuse a value: the widget goes back to the one of the model.

import Loop from "pkg/elm-loop/loop"
import Tree from "node"
import Wire from "wire"

export Loop.Cmd
export Loop.Step
export Tree.Align
export Tree.Look
export Tree.Node
export Tree.Shape
export Tree.Tone
export Tree.WebEvent
export Tree.button
export Tree.canvas
export Tree.checkbox
export Tree.choice
export Tree.field
export Tree.icon_button
export Tree.image
export Tree.progress
export Tree.slider
export Tree.text
export Tree.toggle
export Tree.web

## What `run` runs: the first model, how a message changes it and what it shows. `cmds` are the commands to run at the
## start, and `back` is the message of the back button, which ends an app that has none. `subscriptions` gives what
## the app listens to while it has that model. `paint` gives the shapes of the canvas with that key, and with none of it a
## canvas stays empty. `P` is the type of the platform's own events.
struct App[M, Msg, P]
  model: M
  update: Fn[M, Msg, Loop.Step[M, Msg]]
  view: Fn[M, Tree.Node[Msg]]
  cmds: List[Loop.Cmd[Msg]] = []
  back: Optional[Msg] = none
  subscriptions: Optional[Fn[M, List[Sub[Msg, P]]]] = none
  paint: Optional[Fn[M, String, List[Tree.Shape]]] = none
end

## What `run` listens to while `subscriptions` gives it.
enum Sub[Msg, P]
  ## The message every so many milliseconds (10 or more). Each one makes a new tree: with a short period a long press
  ## says nothing, as it is past 64 trees.
  Tick(Int, Msg)
  ## Each event of the platform's own (`Event.Own`) as a message. Each one makes a new tree.
  Events(Fn[P, Msg])
  ## For a picture that moves: every so many milliseconds (10 or more) the function runs in a task of its own and gives
  ## a message, after which only the canvases are painted and `view` is not called. So `update` changes for it only what
  ## `paint` shows, such as the height of bars: a new title waits for the next message of another kind, which shows all.
  ## To show something else at once, `update` gives a `Cmd.Run` with a message for it: that one makes a tree.
  ## While the function still runs, the next times are left out, also those of another `Frames`.
  Frames(Int, Fn[Msg])
end

## What a screen says.
enum Event[P]
  ## The version of the tree that was on the screen, the number of the widget in it, the number of the value it sends
  ## (0 for a press), the value and the text.
  Widget(Int, Int, Int, Int, String)
  ## The back button.
  Back
  ## An event of the platform's own.
  Own(P)
end

## What `run` needs of a platform.
struct Screen[P]
  ## Shows the lines and gives the version of the tree, a new one each time. Gets whether they are equal to the last
  ## ones, and the number of the last value of a widget that the app has answered.
  draw: Fn[List[Wire.Line], Bool, Int, Result[Int]]
  ## Waits up to so many milliseconds for an event: none when none came, an error once the screen is gone. It must give
  ## back at least every 50 ms or so.
  next_event: Fn[Int, Result[Optional[Event[P]]]]
  ## Shows the pictures of the canvases that are new or changed. A new one comes before the `draw` of its first tree. A
  ## platform with none gets a text with the label in the place of each canvas.
  paint: Optional[Fn[List[Wire.Picture], Result[Void]]] = none
end

## Runs `app` on `screen` until a command is `Cmd.Quit`, and gives the last model, or an error when one of its
## functions stops with a runtime error or the screen fails.
def run[M, Msg, P](screen: Screen[P], app: App[M, Msg, P]) -> Result[M]
  # A cell of one value that only the loop's task uses: `draw` puts there the trees it sent, for `update`.
  trees: Channel[List[Sent[Msg]]] = Channel.new(1)
  _ = trees.send([], 0)
  inner: Loop.App[Kit[M], Signal[Msg, P], Kit[M], Event[P]] = Loop.App(
    model: Kit(model: app.model),
    update: ->(kit: Kit[M], signal: Signal[Msg, P]) { update(app, trees, kit, signal) },
    # `draw` calls the view of the app, and only when there is a new tree to show.
    view: ->(kit: Kit[M]) { kit },
    subscriptions: ->(kit: Kit[M]) { subscriptions(app, kit.model) },
    cmds: app.cmds.map { |cmd| lifted(cmd) },
  )

  backend: Loop.Backend[Kit[M], Event[P], Seen] = Loop.Backend(
    draw: ->(kit: Kit[M], before: Optional[Seen]) { draw(screen, app, trees, kit, before) },
    next_event: screen.next_event,
  )

  case Loop.program(backend, inner)
    ok(kit) -> ok(kit.model)
    error(e) -> error(e.message)
  end
end

private

# The trees a press may belong to: it is for the one that was on the screen when it was made.
MAX_SENT = 64

# `count` goes up with each thing to answer, and `heard` is the number of the last value that a widget sent. `frames`
# goes up with each message of `Sub.Frames`, and `framing` says that its function runs.
struct Kit[M]
  model: M
  count: Int = 0
  heard: Int = 0
  frames: Int = 0
  framing: Bool = false
end

enum Signal[Msg, P]
  Screen(Event[P])
  App(Msg)
  # It is time for the next frame, and what its function gave.
  Due(Fn[Msg])
  Frame(Msg)
  Nothing
end

# The last tree that the screen got, and what each of its canvases shows.
struct Seen
  count: Int
  frames: Int
  lines: List[Wire.Line]
  painted: Map[String, List[Tree.Shape]]
end

struct Sent[Msg]
  version: Int
  nodes: List[Tree.Node[Msg]]
end

def lifted[Msg, P](cmd: Loop.Cmd[Msg]) -> Loop.Cmd[Signal[Msg, P]]
  case cmd
    Loop.Cmd.Run(work) -> Loop.Cmd.Run(-> { Signal.App(work.call()) })
    Loop.Cmd.Suspend(work) -> Loop.Cmd.Suspend(-> { Signal.App(work.call()) })
    Loop.Cmd.Quit -> Loop.Cmd.Quit
  end
end

def subscriptions[M, Msg, P](app: App[M, Msg, P], model: M) -> List[Loop.Sub[Signal[Msg, P], Event[P]]]
  events: List[Loop.Sub[Signal[Msg, P], Event[P]]] = [Loop.Sub.Events(->(event: Event[P]) { Signal.Screen(event) })]
  case app.subscriptions
    some(wanted) -> events + wanted.call(model).map { |sub| listened(sub) }
    none -> events
  end
end

def listened[Msg, P](sub: Sub[Msg, P]) -> Loop.Sub[Signal[Msg, P], Event[P]]
  case sub
    Sub.Tick(ms, msg) -> Loop.Sub.Tick(ms, Signal.App(msg))
    Sub.Frames(ms, work) -> Loop.Sub.Tick(ms, Signal.Due(work))
    Sub.Events(to_msg) -> Loop.Sub.Events(->(event: Event[P]) { own(event, to_msg) })
  end
end

def own[Msg, P](event: Event[P], to_msg: Fn[P, Msg]) -> Signal[Msg, P]
  case event
    Event.Own(given) -> Signal.App(to_msg.call(given))
    Event.Widget(_, _, _, _, _), Event.Back -> Signal.Nothing
  end
end

def update[M, Msg, P](
  app: App[M, Msg, P],
  trees: Channel[List[Sent[Msg]]],
  kit: Kit[M],
  signal: Signal[Msg, P],
) -> Loop.Step[Kit[M], Signal[Msg, P]]
  said: Optional[Msg] = none
  case signal
    Signal.App(msg) -> said = some(msg)
    Signal.Due(_) if kit.framing -> nil
    Signal.Due(work) ->
      cmds: List[Loop.Cmd[Signal[Msg, P]]] = [Loop.Cmd.Run(-> { Signal.Frame(work.call()) })]
      return Loop.Step(model: kit.with(framing: true), cmds: cmds)
    Signal.Frame(msg) ->
      after = app.update.call(kit.model, msg)
      return Loop.Step(
        model: kit.with(model: after.model, frames: kit.frames + 1, framing: false),
        cmds: after.cmds.map { |cmd| lifted(cmd) },
      )
    Signal.Screen(Event.Widget(version, number, serial, value, text)) ->
      said = message(trees, version, number, value, text)
      if serial > 0
        kit = kit.with(count: kit.count + 1, heard: serial)
      end

    Signal.Screen(Event.Back) ->
      return Loop.Step(model: kit, cmds: [Loop.Cmd.Quit]) if app.back.none?

      said = app.back
    Signal.Screen(_), Signal.Nothing -> nil
  end

  case said
    some(msg) ->
      after = app.update.call(kit.model, msg)
      Loop.Step(model: kit.with(model: after.model, count: kit.count + 1), cmds: after.cmds.map { |cmd| lifted(cmd) })
    none -> Loop.Step(model: kit)
  end
end

# What the widget says in the tree that the user saw; nothing when that tree is too old. The tree goes first, so one in
# use stays: a finger on a slider makes a new tree with each move.
def message[Msg](trees: Channel[List[Sent[Msg]]], version: Int, number: Int, value: Int, text: String) -> Optional[Msg]
  all = trees.recv(0).unwrap!
  seen = all.filter { |sent| sent.version == version }
  _ = trees.send(seen + all.filter { |sent| sent.version != version }, 0)
  for sent in seen
    return Wire.message(sent.nodes[number], value, text) if number < sent.nodes.size
  end

  none
end

# With no message since the last tree there is nothing to show, and after a frame only the canvases.
def draw[M, Msg, P](
  screen: Screen[P],
  app: App[M, Msg, P],
  trees: Channel[List[Sent[Msg]]],
  kit: Kit[M],
  before: Optional[Seen],
) -> Result[Seen]
  same = false
  painted: Map[String, List[Tree.Shape]] = {}
  case before
    some(seen) if seen.count == kit.count ->
      return ok(seen) if seen.frames == kit.frames

      return ok(
        seen.with(frames: kit.frames, painted: try paint(screen, app, kit.model, seen.painted.keys, seen.painted)),
      )
    some(seen) -> painted = seen.painted
    none -> nil
  end

  flat = Wire.flat(app.view.call(kit.model), Wire.Flat())
  lines = flat.lines
  canvases = Wire.canvases(lines)
  if screen.paint.none? and not canvases.empty?
    lines = Wire.labelled(lines)
    canvases = []
  end

  case before
    some(seen) -> same = seen.lines == lines
    none -> nil
  end

  painted = try paint(screen, app, kit.model, canvases, painted)
  version = try screen.draw.call(lines, same, kit.heard)
  others = trees.recv(0).unwrap!
  _ = trees.send(([Sent(version: version, nodes: flat.nodes)] + others).take(MAX_SENT), 0)
  ok(Seen(count: kit.count, frames: kit.frames, lines: lines, painted: painted))
end

# Sends the pictures that are not as in `before`, and gives the shapes of all `canvases`.
def paint[M, Msg, P](
  screen: Screen[P],
  app: App[M, Msg, P],
  model: M,
  canvases: List[String],
  before: Map[String, List[Tree.Shape]],
) -> Result[Map[String, List[Tree.Shape]]]
  painted: Map[String, List[Tree.Shape]] = {}
  changed: List[Wire.Picture] = []
  for key in canvases
    picture = Wire.picture(key, app.paint.map { |shapes| shapes.call(model, key) }.unwrap_or([]))
    painted = painted.put(key, picture.shapes)
    if before.get(key) != some(picture.shapes)
      changed = changed.push(picture)
    end
  end

  case screen.paint
    some(show) if not changed.empty? -> try show.call(changed)
    _ -> nil
  end

  ok(painted)
end
