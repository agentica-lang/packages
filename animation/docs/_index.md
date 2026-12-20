---
title: animation
description: Sprite animation in pure Agentica, with clips in loop, once and ping-pong modes, tweens with easing and atlas source slicing.
category: Games
keywords: [games, animation, tweens]
---

`animation` is sprite animation over plain frame data, and small tweens between two values, in pure Agentica. A `Clip` is a count of frames at a rate; `advance` moves a `Player` through it in one of the `Play` modes (`Loop`, `Once` or `PingPong`) and the glue picks `player.frame` each draw. `source` slices an atlas by arithmetic, so pixels live in the glue. `Ease` gives the easing of a `Tween` between two values (`Linear`, `Smooth`, `OutCubic`, `InOut`), read with `value`.

Add it in a project with an `agentica.toml`, with its prefixed tag and its folder as `--subdir`:

```sh
agentica add animation https://github.com/agentica-lang/packages --tag animation-0.1.0 --subdir animation
```

That writes this line of `agentica.toml`, and the entry of `agentica.lock`:

```toml
[dependencies]
animation = { git = "https://github.com/agentica-lang/packages", tag = "animation-0.1.0", subdir = "animation" }
```

```agentica
import Animation from "pkg/animation/animation"

def main() -> Void
  player = Animation.new_player(Animation.Clip(frames: 4, fps: 8.0))
  puts(Animation.advance(player, 0.125).frame)
end
```

```output
1
```

## API

Types: Play, Ease, Clip, Player, Source, Tween.

- `def new_player(clip: Clip) -> Player = Player(clip: clip, frame: 0)`
- `def advance(player: Player, dt: Float) -> Player`
- `def restart(player: Player) -> Player = player.with(time: 0.0, frame: 0, entered: false, done: false)`
- `def source(index: Int, columns: Int, cell_w: Float, cell_h: Float) -> Source`
- `def ease(kind: Ease, part: Float) -> Float`
- `def new_tween(from: Float, to: Float, duration: Float, kind: Ease = Ease.Linear) -> Tween`
- `def advance_tween(tween: Tween, dt: Float) -> Tween`
- `def done?(tween: Tween) -> Bool = tween.duration <= 0.0 or tween.elapsed >= tween.duration`
- `def value(tween: Tween) -> Float`
