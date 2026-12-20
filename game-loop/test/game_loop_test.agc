# Tests of `pkg/game-loop/game_loop`: the rows of its domain from the
# committed gamekit test of agentica-micro (`fixtures/android/gamekit_test.agc`),
# adapted to this package. Every check passes silently and fails with
# `FAIL <name>`.

import GameLoop from "../src/game_loop"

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

def test_game_loop() -> Result[Void]
  # ---- game_loop, with the clock injected
  loop = GameLoop.advance(GameLoop.Loop(last_ns: 0, since_ns: 0), 50000000)
  try must("loop steps at 50ms", GameLoop.steps_ready(loop) == 3)
  try must("loop alpha fraction", approx(GameLoop.between(0.0, 10.0, loop.alpha), 1.25))
  drained = GameLoop.stepped(loop)
  drained = GameLoop.stepped(drained)
  drained = GameLoop.stepped(drained)
  try must("loop stepped drains", GameLoop.steps_ready(drained) == 0)
  try must("loop alpha after drain", approx(drained.alpha, 0.125))
  capped = GameLoop.advance(GameLoop.Loop(last_ns: 0, since_ns: 0), 10000000000)
  try must("loop caps steps", GameLoop.steps_ready(capped) == 5)
  windowed = GameLoop.advance(GameLoop.Loop(last_ns: 0, since_ns: 0), 500000000)
  try must("loop fps window", windowed.fps == 2)
  paused = GameLoop.pause(loop)
  try must("loop paused grants none", GameLoop.steps_ready(GameLoop.advance(paused, 900000000)) == 0)
  resumed = GameLoop.resume_at(paused, 1000000000)
  try must("loop resume_at one step", GameLoop.steps_ready(GameLoop.advance(resumed, 1016000000)) == 1)
  try must("between clamps", approx(GameLoop.between(2.0, 4.0, 2.0), 4.0))
  clamped_loop = GameLoop.new_loop(fixed: 0.0, max_steps: 0, max_frame: -1.0)
  try must(
    "new_loop clamps its settings",
    approx(clamped_loop.fixed, 0.016) and
    clamped_loop.max_steps == 1 and
    clamped_loop.max_frame == 0.0 and
    GameLoop.steps_ready(clamped_loop) >= 0,
  )

  neg_half = GameLoop.Loop(acc: -0.008, last_ns: 0, since_ns: 0)
  try must("loop negative acc grants no steps", GameLoop.steps_ready(neg_half) == 0)
  try must("loop negative acc alpha clamps", approx(GameLoop.advance(neg_half, 0).alpha, 0.0))

  neg_more = GameLoop.Loop(acc: -0.05, last_ns: 0, since_ns: 0)
  try must(
    "loop deeper negative acc grants no steps and clamps alpha",
    GameLoop.steps_ready(neg_more) == 0 and approx(GameLoop.advance(neg_more, 0).alpha, 0.0),
  )

  ok()
end
