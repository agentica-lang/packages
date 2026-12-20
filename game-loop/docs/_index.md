---
title: game-loop
description: A fixed-timestep game loop in pure Agentica, with fixed simulation steps, interpolation with alpha, bounded steps per frame and a measured frame rate.
category: Games
keywords: [games, fixed-timestep]
---

`game-loop` is a fixed-timestep game loop in pure Agentica.

The simulation advances in steps of `fixed` seconds, however
irregular the frames are. Rendering then interpolates between
the last two simulation states with `alpha` (see `between`).

One frame grants at most `max_steps` steps, so time past the
cap is dropped and a stall never spirals into catch-up work.

The loop never waits and never draws. The host glue owns both,
so the same module runs over any screen.

## Install

Add it in a project with an `agentica.toml`, with its prefixed
tag and its folder as `--subdir`:

```sh
agentica add game-loop https://github.com/agentica-lang/packages --tag game-loop-0.1.0 --subdir game-loop
```

That writes this line of `agentica.toml`, and the entry of
`agentica.lock`:

```toml
[dependencies]
game-loop = { git = "https://github.com/agentica-lang/packages", tag = "game-loop-0.1.0", subdir = "game-loop" }
```

## An example

A clock reads 50 ms. Three fixed steps are owed. The player
moves in each step, and the drawn position interpolates with
the leftover `alpha`:

```agentica
import GameLoop from "pkg/game-loop/game_loop"

def main() -> Void
  loop = GameLoop.advance(GameLoop.Loop(last_ns: 0, since_ns: 0), 50000000)
  x = 0.0
  while GameLoop.steps_ready(loop) > 0
    x = x + 10.0 * loop.fixed
    loop = GameLoop.stepped(loop)
  end

  puts(x)
  puts(GameLoop.between(x, x + 10.0 * loop.fixed, loop.alpha))
end
```

```output
0.48
0.5
```

The type is `Loop`. `advance(loop, now_ns)` is the pure core,
with the clock injected. `advance_now(loop)` reads
`Time.monotonic_ns()` instead, for the host glue.

## API

### `Loop`

The pace of a program: the fixed step (`fixed`), what is owed
of it (`acc`, `alpha`), the cap on steps a frame grants
(`max_steps`, `max_frame`), the pause flag, and the frame rate
measured over half-second windows (`frames`, `since_ns`,
`fps`). Build one with `new_loop`, or by hand with named
fields as the examples do. `alpha` reads between the last two
simulation states once the owed steps are drained.

### `GameLoop.new_loop(fixed: Float = 0.016, max_steps: Int = 5, max_frame: Float = 0.25) -> Loop`

A loop at 60 steps a second, started now. Out-of-range
settings are clamped here instead of failing later: a
non-positive `fixed` takes the default step, `max_steps`
under 1 takes 1, and a negative `max_frame` takes 0.

```agentica
import GameLoop from "pkg/game-loop/game_loop"

def main() -> Void
  loop = GameLoop.new_loop(fixed: 0.0, max_steps: 0, max_frame: -1.0)
  puts(loop.fixed)
  puts(loop.max_steps)
end
```

```output
0.016
1
```

### `GameLoop.advance(loop: Loop, now_ns: Int) -> Loop`

The loop for a clock that reads `now_ns`: the elapsed time,
clamped to `max_frame` and capped at `max_steps` steps, joins
what is owed. While paused the clock still moves, so resuming
grants no catch-up burst. A backwards clock counts as no time
passing.

```agentica
import GameLoop from "pkg/game-loop/game_loop"

def main() -> Void
  loop = GameLoop.advance(GameLoop.Loop(last_ns: 0, since_ns: 0), 10000000000)
  puts(GameLoop.steps_ready(loop))
end
```

```output
5
```

### `GameLoop.advance_now(loop: Loop) -> Loop`

`advance` with the monotonic clock read here. This one
reads the clock, so a test that needs the same run twice
uses `advance` with `now_ns` given.

```agentica
import GameLoop from "pkg/game-loop/game_loop"

def main() -> Void
  loop = GameLoop.advance_now(GameLoop.new_loop())
  puts(GameLoop.steps_ready(loop) >= 0)
end
```

```output
true
```

### `GameLoop.steps_ready(loop: Loop) -> Int`

Fixed steps the accumulator holds now. A paused loop, or one
whose `fixed` is not positive, holds none. A hand-built
negative accumulator holds none either (never a negative
count), and `advance` clamps its `alpha` to 0.0. Take them
with `stepped` until this reads 0.

```agentica
import GameLoop from "pkg/game-loop/game_loop"

def main() -> Void
  loop = GameLoop.advance(GameLoop.Loop(last_ns: 0, since_ns: 0), 50000000)
  puts(GameLoop.steps_ready(loop))
end
```

```output
3
```

### `GameLoop.stepped(loop: Loop) -> Loop`

One fixed step spent: the accumulator drops by `fixed` and
`alpha` follows what is left. Spending with none owed
changes nothing.

```agentica
import GameLoop from "pkg/game-loop/game_loop"

def main() -> Void
  loop = GameLoop.advance(GameLoop.Loop(last_ns: 0, since_ns: 0), 50000000)
  loop = GameLoop.stepped(GameLoop.stepped(GameLoop.stepped(loop)))
  puts(GameLoop.steps_ready(loop))
end
```

```output
0
```

### `GameLoop.pause(loop: Loop) -> Loop`

Pause the loop and drop what is owed, so a paused loop holds
no steps and `advance` keeps only the clock moving.

```agentica
import GameLoop from "pkg/game-loop/game_loop"

def main() -> Void
  loop = GameLoop.advance(GameLoop.Loop(last_ns: 0, since_ns: 0), 50000000)
  paused = GameLoop.pause(loop)
  puts(GameLoop.steps_ready(GameLoop.advance(paused, 900000000)))
end
```

```output
0
```

### `GameLoop.resume_at(loop: Loop, now_ns: Int) -> Loop`

Resuming at `now_ns`: the paused time stands still for the
loop, so the next `advance` grants no catch-up burst. The
pure mirror of `resume`, with the clock injected.

```agentica
import GameLoop from "pkg/game-loop/game_loop"

def main() -> Void
  loop = GameLoop.advance(GameLoop.Loop(last_ns: 0, since_ns: 0), 50000000)
  resumed = GameLoop.resume_at(GameLoop.pause(loop), 1000000000)
  puts(GameLoop.steps_ready(GameLoop.advance(resumed, 1016000000)))
end
```

```output
1
```

### `GameLoop.resume(loop: Loop) -> Loop`

Resuming re-reads the clock on the next `advance`, so the
paused time is never simulated. This one reads the clock;
`resume_at` is its pure mirror.

```agentica
import GameLoop from "pkg/game-loop/game_loop"

def main() -> Void
  loop = GameLoop.Loop(last_ns: 0, since_ns: 0, paused: true)
  puts(GameLoop.resume(loop).paused)
end
```

```output
false
```

### `GameLoop.between(prev: Float, now: Float, alpha: Float) -> Float`

Between two states of a value: `alpha` 0.0 is `prev`, 1.0 is
`now`, and anything outside clamps to the ends. Read `alpha`
after draining the owed steps (`steps_ready` is 0), as the
example above does: then it sits between the last two
states.

```agentica
import GameLoop from "pkg/game-loop/game_loop"

def main() -> Void
  puts(GameLoop.between(0.0, 10.0, 0.125))
end
```

```output
1.25
```
