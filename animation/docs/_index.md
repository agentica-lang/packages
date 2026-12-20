---
title: animation
description: Sprite animation in pure Agentica, with clips in loop, once and
ping-pong modes, tweens with easing and atlas source slicing.
category: Games
keywords: [games, animation, tweens]
---

`animation` is sprite animation over plain frame data,
and small tweens between two values, in pure Agentica.

A `Clip` is a count of frames at a rate. `advance` moves
a `Player` through it in one of the `Play` modes: `Loop`,
`Once`, or `PingPong`. The glue picks `player.frame` at
each draw.

`source` slices an atlas by arithmetic, so the pixels
live in the glue. `Ease` gives the easing of a `Tween`
between two values, read with `value`.

## Install

Add it in a project with an `agentica.toml`, with its prefixed tag and its
folder as `--subdir`:

```sh
agentica add animation https://github.com/agentica-lang/packages --tag animation-0.1.0 --subdir animation
```

That writes this line of `agentica.toml`, and the entry of `agentica.lock`:

```toml
[dependencies]
animation = { git = "https://github.com/agentica-lang/packages", tag = "animation-0.1.0", subdir = "animation" }
```

## An example

A four-frame clip plays there and back. Each step of a
tenth of a second lands on the next frame. Then a frame
is cut from an atlas, and a tween runs half-way:

```agentica
import Animation from "pkg/animation/animation"

def main() -> Void
  clip = Animation.Clip(frames: 4, fps: 10.0, play: Animation.Play.PingPong)
  player = Animation.new_player(clip)
  for _ in 0...6
    player = Animation.advance(player, 0.1)
    puts(player.frame)
  end

  puts(Animation.source(5, 2, 10.0, 20.0).x)
  tween = Animation.new_tween(0.0, 100.0, 1.0, Animation.Ease.Smooth)
  puts(Animation.value(Animation.advance_tween(tween, 0.5)))
end
```

```output
1
2
3
2
1
0
10.0
50.0
```

## API

### `Play`

How a clip plays at its ends: `Loop` wraps to the first frame, `Once` stays on
the last frame, and `PingPong` goes up to the last frame and back down to the
first.

### `Ease`

How a tween eases: `Linear` at a steady rate, `Smooth` (smoothstep) slow at both
ends, `OutCubic` fast then settling, and `InOut` slow at both ends and fast in
the middle.

### `Clip`

A clip is a count of `frames` at `fps` frames per second, played by `play`
(`Play.Loop` by default). One frame, or no frames per second, never advances
(see `advance`).

### `Player`

The state of one clip playing: its `clip`, where in time it is (`time`), which
`frame` that is, and whether the last advance stepped into that frame
(`entered`), which is the frame event a game hooks sounds or shrinks to. `done`
belongs to `Once` alone (see `advance`).

### `Source`

One rectangle of an atlas cut in a row of `columns` cells of the given size, as
`source` cuts it: frame `index` reads across, then down. The glue draws the
image whole or its cuts, as its screen does.

### `Tween`

A value travelling from `from` to `to` over `duration` seconds, eased by `kind`,
with `elapsed` so far. Read it with `value` and `done?`.

### `Animation.new_player(clip: Clip) -> Player`

A player of `clip`, at the first frame, not entered and not done.

```agentica
import Animation from "pkg/animation/animation"

def main() -> Void
  player = Animation.new_player(Animation.Clip(frames: 4, fps: 8.0))
  puts(player.frame)
  puts(player.entered)
  puts(player.done)
end
```

```output
0
false
false
```

### `Animation.advance(player: Player, dt: Float) -> Player`

Advance by `dt` seconds. `entered` says the raw frame index moved on this step,
compared old against new: crossing a whole cycle and landing back on the same
frame still counts as entered. `done` belongs to `Once` alone, and holds once it
rests on its last frame. Degenerate clips never advance: at most one frame, or
no frames per second, stays at frame 0 — and only a one-frame `Once` counts as
done there, resting on its only frame, which is its last. A negative `dt` counts
as 0.

```agentica
import Animation from "pkg/animation/animation"

def main() -> Void
  player = Animation.new_player(Animation.Clip(frames: 4, fps: 10.0))
  puts(Animation.advance(player, 0.15).frame)
end
```

```output
1
```

### `Animation.restart(player: Player) -> Player`

Back to the first frame, and playing again: time, frame, `entered` and `done`
all reset, whatever the clip.

```agentica
import Animation from "pkg/animation/animation"

def main() -> Void
  player = Animation.new_player(Animation.Clip(frames: 4, fps: 10.0, play: Animation.Play.Once))
  puts(Animation.restart(Animation.advance(player, 0.5)).frame)
end
```

```output
0
```

### `Animation.source(index: Int, columns: Int, cell_w: Float, cell_h: Float) -> Source`

The rect of frame `index` in a row of `columns` cells of `cell_w` by `cell_h`:
across, then down. Fewer than 1 column counts as 1, and a negative index counts
as the first frame.

```agentica
import Animation from "pkg/animation/animation"

def main() -> Void
  puts(Animation.source(5, 2, 10.0, 20.0).y)
end
```

```output
40.0
```

### `Animation.ease(kind: Ease, part: Float) -> Float`

Easing of a part 0.0 to 1.0: out of range clamps to the ends, so every easing
reads 0.0 at 0.0 and 1.0 at 1.0. `value` eases with this.

```agentica
import Animation from "pkg/animation/animation"

def main() -> Void
  puts(Animation.ease(Animation.Ease.OutCubic, 0.5))
end
```

```output
0.875
```

### `Animation.new_tween(from: Float, to: Float, duration: Float, kind: Ease = Ease.Linear) -> Tween`

A tween from `from` to `to` over `duration` seconds, not yet advanced. A
duration of 0 or less is already at its end (see `value`).

```agentica
import Animation from "pkg/animation/animation"

def main() -> Void
  tween = Animation.new_tween(2.0, 10.0, 2.0)
  puts(Animation.value(tween))
  puts(Animation.done?(tween))
end
```

```output
2.0
false
```

### `Animation.advance_tween(tween: Tween, dt: Float) -> Tween`

Advance and keep the new tween; read it with `value` and `done?`. A negative
step stands still: a finished tween never unfinishes.

```agentica
import Animation from "pkg/animation/animation"

def main() -> Void
  tween = Animation.new_tween(2.0, 10.0, 2.0)
  puts(Animation.value(Animation.advance_tween(tween, -5.0)))
  puts(Animation.value(Animation.advance_tween(tween, 99.0)))
end
```

```output
2.0
10.0
```

### `Animation.done?(tween: Tween) -> Bool`

Whether the tween has arrived: its duration is 0 or less, or `elapsed` has
reached it.

```agentica
import Animation from "pkg/animation/animation"

def main() -> Void
  puts(Animation.done?(Animation.new_tween(2.0, 10.0, 0.0)))
  tween = Animation.advance_tween(Animation.new_tween(2.0, 10.0, 2.0), 2.0)
  puts(Animation.done?(tween))
end
```

```output
true
true
```

### `Animation.value(tween: Tween) -> Float`

The tween's value now: `from` eased toward `to` by the elapsed part, clamped to
the ends, so a tween past its end stays at `to`. A duration of 0 or less reads
straight as `to`.

```agentica
import Animation from "pkg/animation/animation"

def main() -> Void
  tween = Animation.new_tween(2.0, 10.0, 2.0)
  tween = Animation.advance_tween(tween, 1.0)
  puts(Animation.value(tween))
  puts(Animation.done?(tween))
end
```

```output
6.0
false
```
