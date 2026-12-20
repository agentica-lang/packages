# Tests of `pkg/particles-2d/particles`: the rows of its domain from the
# committed gamekit test of agentica-micro (`fixtures/android/gamekit_test.agc`),
# adapted to this package. Every check passes silently and fails with
# `FAIL <name>`.

import Particles from "../src/particles"

private

def must(name: String, good: Bool) -> Result[Void]
  return ok() if good

  error("FAIL #{name}")
end

def approx(a: Float, b: Float) -> Bool
  d = a - b
  if d < 0.0
    d = 0.0 - d
  end

  d < 0.001
end

def sum_sizes(pool: Particles.Pool) -> Float
  sizes: Channel[Float] = Channel.new(1024)
  Particles.each(pool, ->(part) { _ = sizes.send(part.size, 0) })
  total = 0.0
  for _ in 0...Particles.alive_count(pool)
    total = total + sizes.recv(0).unwrap!
  end

  total
end

def speeds_in(pool: Particles.Pool, low: Float, high: Float) -> Bool
  for part in Particles.alive(pool)
    speed2 = part.vx * part.vx + part.vy * part.vy
    return false if speed2 < low or speed2 > high
  end

  true
end

def test_particles() -> Result[Void]
  # ---- particles: pool, owed, cap, reuse, drag, seeds
  try must(
    "pool zero stays zero",
    Particles.burst(Particles.new_pool(0), 0.0, 0.0, 5, Particles.embers(0.0, 0.0), 1).parts.size == 0,
  )

  steady = Particles.Emitter(
    x: 0.0,
    y: 0.0,
    rate: 10.0,
    life: 5.0,
    life_spread: 0.0,
    speed: 10.0,
    speed_spread: 0.0,
    spread: 0.0,
  )

  made = Particles.emit(Particles.new_pool(50), steady, 0.25, 7)
  try must("emit spawns whole sparks", Particles.alive_count(made.pool) == 2 and approx(made.emitter.owed, 0.5))
  made = Particles.emit(made.pool, made.emitter, 0.25, 8)
  try must("emit spends the owed", Particles.alive_count(made.pool) == 5 and approx(made.emitter.owed, 0.0))
  undone = Particles.emit(Particles.new_pool(10), steady, -1.0, 12)
  try must("emit negative dt spawns nothing", Particles.alive_count(undone.pool) == 0 and undone.emitter.owed == 0.0)

  backwards = Particles.emit(Particles.new_pool(10), steady.with(rate: -5.0), 1.0, 13)
  try must(
    "emit negative rate spawns nothing",
    Particles.alive_count(backwards.pool) == 0 and backwards.emitter.owed == 0.0,
  )

  capped_pool = Particles.emit(Particles.new_pool(2), steady.with(rate: 1000.0), 1.0, 9)
  try must(
    "emit caps at free slots and owed at capacity",
    Particles.alive_count(capped_pool.pool) == 2 and approx(capped_pool.emitter.owed, 2.0),
  )

  crowded = Particles.burst(Particles.new_pool(2), 0.0, 0.0, 2, Particles.sparks(0.0, 0.0, 111), 3)
  crowded = Particles.burst(crowded, 0.0, 0.0, 3, Particles.sparks(0.0, 0.0, 222), 4)
  all_second = true
  for part in Particles.alive(crowded)
    if part.color != 222
      all_second = false
    end
  end

  try must(
    "burst rotation replaces both slots",
    crowded.parts.size == 2 and Particles.alive_count(crowded) == 2 and all_second,
  )

  short = Particles.Emitter(x: 0.0, y: 0.0, life: 0.3, life_spread: 0.0, speed: 10.0, speed_spread: 0.0, spread: 0.0)
  fading = Particles.burst(Particles.new_pool(10), 0.0, 0.0, 3, short, 5)
  fading = Particles.update(Particles.update(fading, 0.2), 0.2)
  try must("pool drains past life", Particles.alive_count(fading) == 0)
  try must("pool negative step resurrects none", Particles.alive_count(Particles.update(fading, -10.0)) == 0)
  straight = Particles.Emitter(
    x: 0.0,
    y: 0.0,
    angle: 0.0,
    spread: 0.0,
    speed: 100.0,
    speed_spread: 0.0,
    life: 100.0,
    life_spread: 0.0,
  )

  burst_one = Particles.burst(Particles.new_pool(5), 0.0, 0.0, 1, straight, 11)
  dragged = Particles.update(burst_one, 1.0, 0.0, 0.25)
  try must("drag keeps a quarter per second", approx(Particles.alive(dragged)[0].vx, 25.0))
  zero_step = Particles.update(burst_one, 0.0, 0.0, 0.0)
  try must(
    "zero step with no drag keeps velocity",
    approx(Particles.alive(zero_step)[0].vx, 100.0) and approx(Particles.alive(zero_step)[0].vy, 0.0),
  )

  try must(
    "zero step leaves position",
    approx(Particles.alive(zero_step)[0].x, 0.0) and approx(Particles.alive(zero_step)[0].y, 0.0),
  )

  neg_step = Particles.update(burst_one, -1.0, 0.0, 0.0)
  try must(
    "negative step with no drag is a no-op",
    approx(Particles.alive(neg_step)[0].vx, 100.0) and approx(Particles.alive(neg_step)[0].x, 0.0),
  )

  burst_pull = Particles.burst(Particles.new_pool(5), 0.0, 0.0, 1, straight, 14)
  pulled = Particles.update(burst_pull, 1.0, 30.0, 1.0)
  try must("gravity grows vy", approx(Particles.alive(pulled)[0].vy, 30.0))
  sized = Particles.Emitter(
    x: 0.0,
    y: 0.0,
    life: 5.0,
    life_spread: 0.0,
    speed: 10.0,
    speed_spread: 0.0,
    spread: 0.0,
    size: 10.0,
    size_spread: 0.0,
  )

  visited = Particles.burst(Particles.new_pool(10), 0.0, 0.0, 4, sized, 15)
  try must("each visits every live spark", Particles.alive_count(visited) == 4 and approx(sum_sizes(visited), 40.0))

  aimed = Particles.Emitter(
    x: 0.0,
    y: 0.0,
    speed: 100.0,
    speed_spread: 10.0,
    spread: 3.1416,
    life: 5.0,
    life_spread: 0.0,
  )

  seeded = Particles.burst(Particles.new_pool(50), 0.0, 0.0, 12, aimed, -99999)
  try must("negative seed stays in range", Particles.alive_count(seeded) == 12 and speeds_in(seeded, 8100.0, 12100.0))

  ok()
end
