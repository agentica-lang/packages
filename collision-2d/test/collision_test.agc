# Tests of `pkg/collision-2d/collision`: the rows of its domain from the
# committed gamekit test of agentica-micro (`fixtures/android/gamekit_test.agc`),
# adapted to this package. Every check passes silently and fails with
# `FAIL <name>`.

import Collision from "../src/collision"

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

def hit_at(got: Optional[Float], want: Float) -> Bool
  case got
    some(t) -> approx(t, want)
    none -> false
  end
end

def missed(got: Optional[Float]) -> Bool
  case got
    some(_) -> false
    none -> true
  end
end

def test_collision() -> Result[Void]
  # ---- collision: overlaps, segment, raycast
  box = Collision.Box(x: 10.0, y: 10.0, w: 20.0, h: 20.0)
  try must("boxes touching", Collision.boxes?(box, Collision.Box(x: 30.0, y: 10.0, w: 5.0, h: 5.0)))
  try must("boxes apart", not Collision.boxes?(box, Collision.Box(x: 31.0, y: 10.0, w: 5.0, h: 5.0)))
  try must(
    "circles touching",
    Collision.circles?(Collision.circle_at(0.0, 0.0, 5.0), Collision.circle_at(10.0, 0.0, 5.0)),
  )

  try must(
    "circle box hit",
    Collision.circle_box?(Collision.circle_at(0.0, 0.0, 5.0), Collision.box_at(6.0, 0.0, 4.0, 4.0)),
  )

  try must(
    "circle box miss",
    not Collision.circle_box?(Collision.circle_at(0.0, 0.0, 5.0), Collision.box_at(30.0, 0.0, 4.0, 4.0)),
  )

  try must("point in box edge", Collision.point_in_box?(10.0, 20.0, box))
  try must("box center", approx(Collision.center_x(box), 20.0) and approx(Collision.center_y(box), 20.0))
  try must(
    "point in circle",
    Collision.point_in_circle?(3.0, 4.0, Collision.circle_at(0.0, 0.0, 5.0)) and
    not Collision.point_in_circle?(6.0, 0.0, Collision.circle_at(0.0, 0.0, 5.0)),
  )

  try must("box circle reversed", Collision.box_circle?(box, Collision.circle_at(35.0, 20.0, 6.0)))
  try must("distance 3-4-5", approx(Collision.dist(0.0, 0.0, 3.0, 4.0), 5.0))
  nearest = Collision.closest_on_segment(0.0, 0.0, 10.0, 0.0, 5.0, 5.0)
  past_end = Collision.closest_on_segment(0.0, 0.0, 10.0, 0.0, 20.0, 3.0)
  try must(
    "closest on segment",
    approx(nearest[0], 5.0) and approx(nearest[1], 0.0) and approx(past_end[0], 10.0) and approx(past_end[1], 0.0),
  )

  try must("segment hits circle", Collision.segment_circle?(-10.0, 0.0, 10.0, 0.0, Collision.circle_at(0.0, 3.0, 4.0)))

  try must(
    "segment misses circle",
    not Collision.segment_circle?(-10.0, 0.0, 10.0, 0.0, Collision.circle_at(0.0, 5.0, 4.0)),
  )

  try must("segment endpoint touch", Collision.segment_circle?(0.0, 0.0, 4.0, 0.0, Collision.circle_at(8.0, 0.0, 4.0)))

  try must("ray hits face", hit_at(Collision.ray_box(0.0, 20.0, 1.0, 0.0, box), 10.0))
  try must("ray misses", missed(Collision.ray_box(-10.0, 0.0, 1.0, 0.0, box)))
  try must("ray from inside is none", missed(Collision.ray_box(15.0, 15.0, 1.0, 0.0, box)))
  try must("ray from border is none", missed(Collision.ray_box(10.0, 20.0, 1.0, 0.0, box)))
  try must("ray hits corner parameter", hit_at(Collision.ray_box(0.0, 0.0, 1.0, 1.0, box), 10.0))
  try must("ray parallel misses", missed(Collision.ray_box(0.0, 5.0, 1.0, 0.0, box)))
  flat = Collision.Box(x: 10.0, y: 10.0, w: -20.0, h: -5.0)
  near_flat = Collision.closest_in_box(0.0, 0.0, flat)
  try must(
    "negative sides read as zero",
    approx(near_flat[0], 10.0) and
    approx(near_flat[1], 10.0) and
    hit_at(Collision.ray_box(0.0, 10.0, 1.0, 0.0, flat), 10.0),
  )

  # ---- collision: grid filter
  grid = Collision.insert_box(Collision.new_grid(32.0), 7, Collision.box_at(0.0, 0.0, 10.0, 10.0))
  near = Collision.near_circle(grid, Collision.circle_at(0.0, 0.0, 4.0))
  try must("grid dedups ids", near.size == 1 and near[0] == 7)
  try must("grid far is empty", Collision.near_circle(grid, Collision.circle_at(500.0, 500.0, 4.0)).size == 0)
  neg = Collision.insert(Collision.new_grid(32.0), 3, -40.0, -50.0)
  try must("grid negative coords", Collision.near_circle(neg, Collision.circle_at(-40.0, -50.0, 4.0)).size == 1)
  try must("grid clear", Collision.clear_grid(neg).entries.size == 0)
  circled = Collision.insert_circle(Collision.new_grid(64.0), 7, Collision.circle_at(70.0, 0.0, 30.0))
  found = Collision.near_circle(circled, Collision.circle_at(35.0, 0.0, 10.0))
  try must("grid circle found off-center", found.size == 1 and found[0] == 7)
  ghost = Collision.insert_circle(Collision.new_grid(16.0), 1, Collision.circle_at(0.0, 0.0, -30.0))
  far_miss = Collision.near_circle(ghost, Collision.circle_at(35.0, 0.0, 10.0))
  far_overlap = Collision.circles?(Collision.circle_at(35.0, 0.0, 10.0), Collision.circle_at(0.0, 0.0, -30.0))
  try must("negative radius: grid and overlap agree far", far_miss.size == 0 and not far_overlap)
  center_hit = Collision.near_circle(ghost, Collision.circle_at(0.0, 0.0, 5.0))
  try must(
    "negative radius: grid and overlap agree at center",
    center_hit.size == 1 and Collision.point_in_circle?(0.0, 0.0, Collision.circle_at(0.0, 0.0, -30.0)),
  )

  ok()
end
