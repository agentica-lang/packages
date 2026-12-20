---
title: particles-2d
description: A particle pool and emitters in pure Agentica, over plain data with
drag and gravity and a caller-given reproducible seed.
category: Games
keywords: [games, particles]
---

`particles-2d` is a particle pool and emitters over
plain data, in pure Agentica.

Each spark holds a position, a velocity, an age, a size
and a color. It also holds a `kind` the glue reads as it
likes: a shape, a sprite, or a frame.

Sparks are born, rise or burst, fade, and are reused.
They are never allocated again. The pool stays the size
it was made with.

Randomness is a caller-given `seed`, advanced per spawn
(`noise`), so a run is reproducible. The module needs no
clock or entropy of its own. Drawing stays in the glue,
through `each`.

## Install

Add it in a project with an `agentica.toml`, with its prefixed tag and its
folder as `--subdir`:

```sh
agentica add particles-2d https://github.com/agentica-lang/packages --tag particles-2d-0.1.0 --subdir particles-2d
```

That writes this line of `agentica.toml`, and the entry of `agentica.lock`:

```toml
[dependencies]
particles-2d = { git = "https://github.com/agentica-lang/packages", tag = "particles-2d-0.1.0", subdir = "particles-2d" }
```

## An example

Embers rise from a point for half a second. The pool
updates, the sparks have moved up, and the glue counts
what `each` calls on it:

```agentica
import Particles from "pkg/particles-2d/particles"

def main() -> Void
  pool = Particles.new_pool(50)
  made = Particles.emit(pool, Particles.embers(0.0, 0.0), 0.5, 7)
  pool = Particles.update(made.pool, 0.1, 0.0, 1.0)
  puts(Particles.alive_count(pool))
  live = Particles.alive(pool)
  puts(live[0].y < 0.0)
  seen: Channel[Int] = Channel.new(16)
  Particles.each(pool, ->(_) { _ = seen.send(1, 0) })
  total = 0
  for _ in 0...13
    total = total + seen.recv(0).unwrap_or(0)
  end

  puts(total)
end
```

```output
13
true
13
```

## API

### `Particle`

One spark in the pool: position, velocity, age, size, color, and a `kind` the
glue reads as it likes (a shape, a sprite, a frame). `life` is its whole span in
seconds, `age` how much of it has passed; a particle with `age >= life` is free
to reuse.

### `Pool`

A fixed-size pool: `parts` never grows past the capacity it was made with.
Spawning takes the first free slot; into a full pool it replaces slots in
rotation from `cursor`, so a burst spreads over the pool instead of re-picking
one slot.

### `Emitter`

Where sparks come from: a point, an aim direction, a rate, and the spreads of
angle, speed and life around them. `angle` is radians, 0 along +x; -1.5708 aims
up. `owed` holds the sparks waiting between frames, so a rate reads the same at
any fps.

### `Emitted`

What `emit` gives back: the pool with the new sparks and the emitter with its
leftover sparks still owed.

### `Particles.new_pool(capacity: Int) -> Pool`

A pool of `capacity` free slots. A capacity of 0 or less stays empty: nothing
spawns into it and nothing is alive.

```agentica
import Particles from "pkg/particles-2d/particles"

def main() -> Void
  puts(Particles.new_pool(3).parts.size)
end
```

```output
3
```

### `Particles.alive(pool: Pool) -> List[Particle]`

The sparks up now, in pool order: what the glue draws.

```agentica
import Particles from "pkg/particles-2d/particles"

def main() -> Void
  pool = Particles.burst(Particles.new_pool(10), 0.0, 0.0, 4, Particles.embers(0.0, 0.0), 15)
  puts(Particles.alive(pool).size)
  puts(Particles.alive(pool)[0].age < Particles.alive(pool)[0].life)
end
```

```output
4
true
```

### `Particles.alive_count(pool: Pool) -> Int`

How many sparks are up now: the size of `alive`.

```agentica
import Particles from "pkg/particles-2d/particles"

def main() -> Void
  puts(Particles.alive_count(Particles.new_pool(3)))
  pool = Particles.burst(Particles.new_pool(10), 0.0, 0.0, 4, Particles.embers(0.0, 0.0), 15)
  puts(Particles.alive_count(pool))
end
```

```output
0
4
```

### `Particles.each(pool: Pool, draw: Fn[Particle, Void]) -> Void`

Call `draw` on every live spark. The glue maps `kind`, `size` and `color` to its
shapes or sprites; this module paints nothing.

```agentica
import Particles from "pkg/particles-2d/particles"

def main() -> Void
  pool = Particles.burst(Particles.new_pool(10), 0.0, 0.0, 4, Particles.embers(0.0, 0.0), 15)
  seen: Channel[Int] = Channel.new(16)
  Particles.each(pool, ->(_) { _ = seen.send(1, 0) })
  total = 0
  for _ in 0...4
    total = total + seen.recv(0).unwrap_or(0)
  end

  puts(total)
end
```

```output
4
```

### `Particles.update(pool: Pool, dt: Float, gravity_y: Float = 0.0, drag: Float = 1.0) -> Pool`

Advance every spark: age, move, and slow or pull it by `gravity`. `drag` is the
share of speed kept per second (1.0 keeps all of it), clamped to 0.0 to 1.0, so
a drag of 0 stops every spark dead and a drag past 1 keeps all of it. A negative
`dt` counts as 0, and a zero step stands still whatever the drag, velocities
included. Dead sparks do not move.

```agentica
import Particles from "pkg/particles-2d/particles"

def main() -> Void
  straight = Particles.Emitter(x: 0.0, y: 0.0, angle: 0.0, spread: 0.0, speed: 100.0, speed_spread: 0.0, life: 100.0, life_spread: 0.0)
  pool = Particles.burst(Particles.new_pool(5), 0.0, 0.0, 1, straight, 14)
  puts(Particles.alive(Particles.update(pool, 1.0, 30.0, 1.0))[0].vy)
end
```

```output
30.0
```

### `Particles.emit(pool: Pool, emitter: Emitter, dt: Float, seed: Int) -> Emitted`

Spawn from an emitter for `dt` seconds, at `rate` a second, and give the emitter
back with its leftover sparks owed. The count is capped at the pool's free
slots, and the leftover owed is capped at the pool's capacity: past that the
excess is discarded, so a stall cannot turn the emitter into a permanent filler
that ignores the rate. A negative `dt` or `rate` counts as 0. Deterministic in
`seed`; the caller advances it however it likes between calls.

```agentica
import Particles from "pkg/particles-2d/particles"

def main() -> Void
  emitter = Particles.Emitter(rate: 10.0, life: 5.0, life_spread: 0.0, speed: 10.0, speed_spread: 0.0, spread: 0.0)
  made = Particles.emit(Particles.new_pool(50), emitter, 0.25, 7)
  puts(Particles.alive_count(made.pool))
end
```

```output
2
```

### `Particles.burst(pool: Pool, x: Float, y: Float, count: Int, emitter: Emitter, seed: Int) -> Pool`

Born at once: `count` sparks from `x`, `y` at `emitter`'s spreads, aimed from
`emitter`'s direction. A hit burst is this with count > 0 and a wide spread;
ambient embers are a rate through `emit`. The caller sizes `count` (0 or more,
around the pool's capacity): past a full pool the later sparks replace earlier
ones in rotation. Speeds are never negative, a life under 0.05 seconds counts as
0.05, and a size under 0.5 counts as 0.5.

```agentica
import Particles from "pkg/particles-2d/particles"

def main() -> Void
  pool = Particles.burst(Particles.new_pool(10), 5.0, 5.0, 3, Particles.sparks(5.0, 5.0), 15)
  puts(Particles.alive_count(pool))
  puts(Particles.alive(pool)[0].x)
end
```

```output
3
5.0
```

### `Particles.embers(x: Float, y: Float, color: Int = 0xFFFDD34D) -> Emitter`

An emitter of embers rising from `x`, `y`: the arcade flame's sparks, upward and
widening only by drag in the glue that draws them.

```agentica
import Particles from "pkg/particles-2d/particles"

def main() -> Void
  puts(Particles.embers(0.0, 0.0).speed)
end
```

```output
36.0
```

### `Particles.sparks(x: Float, y: Float, color: Int = 0xFFFFFFFF) -> Emitter`

An emitter of hit sparks thrown every way (a full turn of spread).

```agentica
import Particles from "pkg/particles-2d/particles"

def main() -> Void
  puts(Particles.sparks(0.0, 0.0).speed)
end
```

```output
110.0
```
