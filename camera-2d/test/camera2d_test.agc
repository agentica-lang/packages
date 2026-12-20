# Tests of `pkg/camera-2d/camera2d`: the rows of its domain from the
# committed gamekit test of agentica-micro (`fixtures/android/gamekit_test.agc`),
# adapted to this package. Every check passes silently and fails with
# `FAIL <name>`.

import Camera2D from "../src/camera2d"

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

def test_camera2d() -> Result[Void]
  # ---- camera2d
  cam = Camera2D.pan_to(Camera2D.new_camera(400.0, 800.0), 10.0, 20.0)
  cam = Camera2D.zoomed(cam, 2.0)
  back = Camera2D.to_world(cam, 246.0, 346.0)
  try must("camera round trip", approx(back.x, 33.0) and approx(back.y, -7.0))
  try must("camera zoom clamps", approx(Camera2D.zoomed(cam, 100.0).zoom, 8.0))
  view = Camera2D.visible(cam)
  try must(
    "camera visible rect",
    approx(view.x, -90.0) and approx(view.y, -180.0) and approx(view.w, 200.0) and approx(view.h, 400.0),
  )

  followed = Camera2D.follow(Camera2D.new_camera(400.0, 800.0), 100.0, -50.0, 2.0, 0.25)
  try must("camera follow exponential", approx(followed.x, 39.347) and approx(followed.y, -19.673))
  whole = Camera2D.follow(Camera2D.new_camera(400.0, 800.0), 100.0, -50.0, 2.0, 0.5)
  halves = Camera2D.follow(Camera2D.new_camera(400.0, 800.0), 100.0, -50.0, 2.0, 0.25)
  halves = Camera2D.follow(halves, 100.0, -50.0, 2.0, 0.25)
  try must("camera follow step-size independent", approx(whole.x, halves.x) and approx(whole.y, halves.y))
  clamped = Camera2D.clamp_to(Camera2D.new_camera(400.0, 800.0), 0.0, 0.0, 1000.0, 1000.0)
  try must("camera clamp_to edges", approx(clamped.x, 200.0) and approx(clamped.y, 400.0))
  centered = Camera2D.clamp_to(Camera2D.new_camera(400.0, 800.0), 0.0, 0.0, 100.0, 100.0)
  try must("camera clamp_to small world", approx(centered.x, 50.0) and approx(centered.y, 50.0))
  small = Camera2D.new_camera(100.0, 100.0)
  try must("camera circle past corner misses", not Camera2D.visible_circle?(small, 70.0, 70.0, 25.0))
  try must("camera circle past corner reaches", Camera2D.visible_circle?(small, 70.0, 70.0, 30.0))
  shrunk = Camera2D.resized(cam, -400.0, 800.0)
  try must(
    "camera resized clamps a negative side",
    shrunk.view_w == 0.0 and shrunk.view_h == 800.0 and not Camera2D.visible_circle?(shrunk, 30.0, 20.0, 5.0),
  )

  inverted = Camera2D.Camera2D(min_zoom: 4.0, max_zoom: 2.0, view_w: 100.0, view_h: 100.0)
  try must(
    "camera zoomed reads an inverted range swapped",
    approx(Camera2D.zoomed(inverted, 3.0).zoom, 3.0) and approx(Camera2D.zoomed(inverted, 100.0).zoom, 4.0),
  )

  dead_range = Camera2D.Camera2D(min_zoom: -4.0, max_zoom: -2.0, view_w: 100.0, view_h: 100.0)
  try must(
    "camera zoomed falls back from a dead range",
    approx(Camera2D.zoomed(dead_range, 3.0).zoom, 3.0) and approx(Camera2D.zoomed(dead_range, 100.0).zoom, 8.0),
  )

  low_range = Camera2D.Camera2D(min_zoom: 0.0, max_zoom: 2.0, view_w: 100.0, view_h: 100.0)
  try must(
    "camera zoomed reads a range starting at 0 from its top",
    approx(Camera2D.zoomed(low_range, 0.5).zoom, 2.0) and approx(Camera2D.zoomed(low_range, 5.0).zoom, 2.0),
  )

  negative_low = Camera2D.Camera2D(min_zoom: -1.0, max_zoom: 3.0, view_w: 100.0, view_h: 100.0)
  try must("camera zoomed reads a negative low from its top", approx(Camera2D.zoomed(negative_low, 1.0).zoom, 3.0))

  small_view = Camera2D.new_camera(100.0, 100.0)
  try must("camera box reaching the corner is visible", Camera2D.visible_box?(small_view, 40.0, 40.0, 10.0, 10.0))
  try must(
    "camera box past the corner is not visible",
    not Camera2D.visible_box?(small_view, 60.0, 60.0, 10.0, 10.0) and
    not Camera2D.visible_box?(small_view, 0.0, 60.0, 10.0, 10.0),
  )

  panned = Camera2D.pan_by(Camera2D.new_camera(400.0, 800.0), 5.0, -3.0)
  try must("camera pan_by moves the center", approx(panned.x, 5.0) and approx(panned.y, -3.0))
  zoom_factor = Camera2D.zoom_by(cam, 2.0)
  try must("camera zoom_by multiplies", approx(zoom_factor.zoom, 4.0))

  ok()
end
