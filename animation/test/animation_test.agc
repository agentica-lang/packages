# Tests of `pkg/animation/animation`: the rows of its domain from the
# committed gamekit test of agentica-micro (`fixtures/android/gamekit_test.agc`),
# adapted to this package. Every check passes silently and fails with
# `FAIL <name>`.

import Animation from "../src/animation"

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

def test_animation() -> Result[Void]
  # ---- animation: clips in the three modes
  loop_player = Animation.advance(
    Animation.new_player(Animation.Clip(frames: 4, fps: 10.0, play: Animation.Play.Loop)),
    0.05,
  )

  try must("loop clip stays", loop_player.frame == 0 and not loop_player.entered)
  loop_player = Animation.advance(loop_player, 0.06)
  try must("loop clip enters frame 1", loop_player.frame == 1 and loop_player.entered)
  cycle = Animation.advance(Animation.new_player(Animation.Clip(frames: 4, fps: 10.0, play: Animation.Play.Loop)), 0.4)
  try must("loop clip exact cycle enters", cycle.frame == 0 and cycle.entered)
  once = Animation.advance(Animation.new_player(Animation.Clip(frames: 4, fps: 10.0, play: Animation.Play.Once)), 0.35)
  try must("once clip not done yet", once.frame == 3 and not once.done)
  once = Animation.advance(once, 0.1)
  try must("once clip rests done", once.frame == 3 and once.done and once.entered)
  once = Animation.advance(once, 0.1)
  try must("once clip stays entered only once", once.frame == 3 and once.done and not once.entered)
  single = Animation.advance(
    Animation.new_player(Animation.Clip(frames: 1, fps: 10.0, play: Animation.Play.Once)),
    0.1,
  )

  try must("once single frame done", single.frame == 0 and single.done)
  loop_single = Animation.advance(
    Animation.new_player(Animation.Clip(frames: 1, fps: 10.0, play: Animation.Play.Loop)),
    0.5,
  )

  ping_single = Animation.advance(
    Animation.new_player(Animation.Clip(frames: 1, fps: 10.0, play: Animation.Play.PingPong)),
    0.5,
  )

  try must(
    "single frame loop and pingpong never done",
    loop_single.frame == 0 and not loop_single.done and ping_single.frame == 0 and not ping_single.done,
  )

  stalled = Animation.advance(
    Animation.new_player(Animation.Clip(frames: 4, fps: 0.0, play: Animation.Play.Once)),
    1.0,
  )

  try must(
    "once at zero fps never advances or finishes",
    stalled.frame == 0 and not stalled.done and stalled.time == 0.0,
  )

  played_once = Animation.new_player(Animation.Clip(frames: 4, fps: 10.0, play: Animation.Play.Once))
  restored = Animation.restart(Animation.advance(played_once, 0.5))

  try must(
    "restart returns to the first frame",
    restored.frame == 0 and restored.time == 0.0 and not restored.entered and not restored.done,
  )

  ping = Animation.new_player(Animation.Clip(frames: 3, fps: 10.0, play: Animation.Play.PingPong))
  ping = Animation.advance(ping, 0.15)
  at1 = ping.frame == 1
  ping = Animation.advance(ping, 0.1)
  at2 = ping.frame == 2
  ping = Animation.advance(ping, 0.1)
  back1 = ping.frame == 1
  ping = Animation.advance(ping, 0.1)
  back0 = ping.frame == 0 and not ping.done
  try must("pingpong walks and returns", at1 and at2 and back1 and back0)
  span_cycle = Animation.advance(
    Animation.new_player(Animation.Clip(frames: 3, fps: 10.0, play: Animation.Play.PingPong)),
    0.4,
  )

  try must("pingpong exact span enters", span_cycle.frame == 0 and span_cycle.entered)

  # ---- animation: atlas source slicing
  cell = Animation.source(5, 2, 10.0, 20.0)
  try must(
    "source slices the atlas",
    approx(cell.x, 10.0) and approx(cell.y, 40.0) and approx(cell.w, 10.0) and approx(cell.h, 20.0),
  )

  origin = Animation.source(-3, 2, 10.0, 20.0)
  try must("source clamps a negative index", approx(origin.x, 0.0) and approx(origin.y, 0.0))

  # ---- animation: easing and tweens
  try must(
    "ease endpoints smooth",
    approx(Animation.ease(Animation.Ease.Smooth, 0.0), 0.0) and
    approx(Animation.ease(Animation.Ease.Smooth, 1.0), 1.0),
  )

  try must(
    "ease endpoints outcubic",
    approx(Animation.ease(Animation.Ease.OutCubic, 0.0), 0.0) and
    approx(Animation.ease(Animation.Ease.OutCubic, 1.0), 1.0),
  )

  try must(
    "ease endpoints inout",
    approx(Animation.ease(Animation.Ease.InOut, 0.0), 0.0) and approx(Animation.ease(Animation.Ease.InOut, 1.0), 1.0),
  )

  try must(
    "ease midpoints",
    approx(Animation.ease(Animation.Ease.Smooth, 0.5), 0.5) and
    approx(Animation.ease(Animation.Ease.OutCubic, 0.5), 0.875) and
    approx(Animation.ease(Animation.Ease.InOut, 0.5), 0.5) and
    approx(Animation.ease(Animation.Ease.InOut, 0.25), 0.0625),
  )

  instant = Animation.new_tween(2.0, 9.0, 0.0)
  try must("tween of no duration is at its end", approx(Animation.value(instant), 9.0) and Animation.done?(instant))

  tween = Animation.new_tween(2.0, 10.0, 2.0, Animation.Ease.Linear)
  try must("tween at start", approx(Animation.value(tween), 2.0))
  tween = Animation.advance_tween(tween, 1.0)
  try must("tween halfway", approx(Animation.value(tween), 6.0) and not Animation.done?(tween))
  tween = Animation.advance_tween(tween, 1.0)
  try must("tween at end", approx(Animation.value(tween), 10.0) and Animation.done?(tween))
  tween = Animation.advance_tween(tween, 5.0)
  try must("tween past end stays", approx(Animation.value(tween), 10.0))
  ended = Animation.advance_tween(Animation.new_tween(0.0, 1.0, 1.0), 1.0)
  rewound = Animation.advance_tween(ended, -5.0)
  try must("tween negative step stands still", Animation.done?(rewound))
  still = Animation.advance(
    Animation.new_player(Animation.Clip(frames: 4, fps: 10.0, play: Animation.Play.Loop)),
    -1.0,
  )

  try must("clip negative step stands still", still.frame == 0 and still.time == 0.0)

  ok()
end
