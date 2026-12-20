---
title: game-loop
description: A fixed-timestep game loop in pure Agentica, with fixed simulation steps, interpolation with alpha, bounded steps per frame and a measured frame rate.
category: Games
keywords: [games, fixed-timestep]
---

`game-loop` is a fixed-timestep game loop in pure Agentica. The simulation advances in steps of `fixed` seconds however irregular the frames are, rendering interpolates between the last two simulation states with `alpha` (`between`), and a frame grants at most `max_steps` steps, so time past the cap is dropped and a stall never spirals. The type is `Loop`; `advance(loop, now_ns)` is the pure core with the clock injected and `advance_now(loop)` reads `Time.monotonic_ns()`. The loop never waits and never draws, so the same module runs over any screen and the host glue owns both.

Add it in a project with an `agentica.toml`, with its prefixed tag and its folder as `--subdir`:

```sh
agentica add game-loop https://github.com/agentica-lang/packages --tag game-loop-0.1.0 --subdir game-loop
```

That writes this line of `agentica.toml`, and the entry of `agentica.lock`:

```toml
[dependencies]
game-loop = { git = "https://github.com/agentica-lang/packages", tag = "game-loop-0.1.0", subdir = "game-loop" }
```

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

## API

Types: Loop.

- `def new_loop(fixed: Float = 0.016, max_steps: Int = 5, max_frame: Float = 0.25) -> Loop`
- `def advance(loop: Loop, now_ns: Int) -> Loop`
- `def advance_now(loop: Loop) -> Loop = advance(loop, Time.monotonic_ns())`
- `def steps_ready(loop: Loop) -> Int`
- `def stepped(loop: Loop) -> Loop`
- `def pause(loop: Loop) -> Loop = loop.with(paused: true, acc: 0.0, alpha: 0.0)`
- `def resume_at(loop: Loop, now_ns: Int) -> Loop = loop.with(paused: false, last_ns: now_ns)`
- `def resume(loop: Loop) -> Loop = resume_at(loop, Time.monotonic_ns())`
- `def between(prev: Float, now: Float, alpha: Float) -> Float`
- `def fraction(acc: Float, fixed: Float) -> Float`
