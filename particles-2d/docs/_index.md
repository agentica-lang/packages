---
title: particles-2d
description: A particle pool and emitters in pure Agentica, over plain data with drag and gravity and a caller-given reproducible seed.
category: Games
keywords: [games, particles]
---

`particles-2d` is a particle pool and emitters over plain data in pure Agentica: position, velocity, age, size, color, and a `kind` the glue reads as it likes (a shape, a sprite, a frame). Sparks are born, rise or burst, fade, and are reused, never allocated again. Randomness is a caller-given `seed` advanced per spawn (`noise`), so a run is reproducible and the module needs no clock or entropy of its own. Drawing stays in the glue through `each`.

Add it in a project with an `agentica.toml`, with its prefixed tag and its folder as `--subdir`:

```sh
agentica add particles-2d https://github.com/agentica-lang/packages --tag particles-2d-0.1.0 --subdir particles-2d
```

That writes this line of `agentica.toml`, and the entry of `agentica.lock`:

```toml
[dependencies]
particles-2d = { git = "https://github.com/agentica-lang/packages", tag = "particles-2d-0.1.0", subdir = "particles-2d" }
```

```agentica
import Particles from "pkg/particles-2d/particles"

def main() -> Void
  pool = Particles.burst(Particles.new_pool(10), 0.0, 0.0, 4, Particles.embers(0.0, 0.0), 15)
  puts(Particles.alive_count(pool))
end
```

```output
4
```

## API

Types: Particle, Pool, Emitter, Emitted.

- `def new_pool(capacity: Int) -> Pool`
- `def alive(pool: Pool) -> List[Particle] = pool.parts.select { |part| part.age < part.life }`
- `def alive_count(pool: Pool) -> Int = alive(pool).size`
- `def each(pool: Pool, draw: Fn[Particle, Void]) -> Void`
- `def update(pool: Pool, dt: Float, gravity_y: Float = 0.0, drag: Float = 1.0) -> Pool`
- `def emit(pool: Pool, emitter: Emitter, dt: Float, seed: Int) -> Emitted`
- `def burst(pool: Pool, x: Float, y: Float, count: Int, emitter: Emitter, seed: Int) -> Pool`
- `def embers(x: Float, y: Float, color: Int = 0xFFFDD34D) -> Emitter`
- `def sparks(x: Float, y: Float, color: Int = 0xFFFFFFFF) -> Emitter`
- `def spawn(pool: Pool, spark: Particle) -> Pool`
- `def noise(seed: Int) -> Int`
- `def chance(seed: Int) -> Float = (noise(seed) % 100000).to_f / 100000.0`
