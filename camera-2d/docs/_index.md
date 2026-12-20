---
title: camera-2d
description: A 2D camera in pure Agentica, with pan and zoom between world and screen units, follow and clamp helpers, and visibility tests for boxes and circles.
category: Games
keywords: [games, camera]
---

`camera-2d` is a 2D camera in pure Agentica.

It sits on the world point it shows in the middle of a view of `view_w` by `view_h` screen units. So `to_screen` and `to_world` are exact inverses.

Pan with `pan_to` and `pan_by`. Zoom with `zoomed` and `zoom_by`, around the point in the middle of the view.

Follow a moving point with `follow`, and keep the view inside a rectangle with `clamp_to`. `visible` gives the rectangle of world a view shows. `visible_box?` and `visible_circle?` test single shapes against it.

It is pure data in and out. The glue draws whatever the camera frames.

## Install

Add it in a project with an `agentica.toml`, with its prefixed tag and its folder as `--subdir`:

```sh
agentica add camera-2d https://github.com/agentica-lang/packages --tag camera-2d-0.1.0 --subdir camera-2d
```

That writes this line of `agentica.toml`, and the entry of `agentica.lock`:

```toml
[dependencies]
camera-2d = { git = "https://github.com/agentica-lang/packages", tag = "camera-2d-0.1.0", subdir = "camera-2d" }
```

## An example

Pan to the player, zoom in, and clamp the view to the level. Then ask where the player lands on screen, and whether two boxes are worth drawing:

```agentica
import Camera2D from "pkg/camera-2d/camera2d"

def main() -> Void
  cam = Camera2D.new_camera(800.0, 600.0)
  cam = Camera2D.pan_to(cam, 100.0, 50.0)
  cam = Camera2D.zoomed(cam, 2.0)
  cam = Camera2D.clamp_to(cam, 0.0, 0.0, 1000.0, 1000.0)
  puts(Camera2D.to_screen(cam, 100.0, 50.0).x)
  puts(Camera2D.to_screen(cam, 100.0, 50.0).y)
  puts(Camera2D.visible_box?(cam, 90.0, 40.0, 20.0, 20.0))
  puts(Camera2D.visible_box?(cam, 500.0, 40.0, 20.0, 20.0))
end
```

```output
200.0
100.0
true
false
```

## API

### `Point`

A point in either space, as the caller reads it: `x` and `y` of a screen point from `to_screen`, or of a world point from `to_world`.

### `Rect`

The rectangle of world a view shows, as `visible` gives it: corner `x`, `y` and size `w` by `h`, in world units.

### `Camera2D`

A camera centered on the world point `x`, `y`, at `zoom` screen units per world unit, showing a view of `view_w` by `view_h` screen units. `min_zoom` must be positive and no more than `max_zoom`, and view sizes are clamped to 0 or more by `new_camera` and `resized`. The transforms divide by the zoom, so it must stay above 0. Build one with `new_camera`, or by hand with named fields.

### `Camera2D.new_camera(view_w: Float, view_h: Float) -> Camera2D`

A camera centered on the origin, showing a view of the given size, at zoom 1. A negative side counts as 0.

```agentica
import Camera2D from "pkg/camera-2d/camera2d"

def main() -> Void
  cam = Camera2D.new_camera(800.0, 600.0)
  puts(cam.x)
  puts(cam.zoom)
  puts(cam.view_h)
end
```

```output
0.0
1.0
600.0
```

### `Camera2D.resized(cam: Camera2D, view_w: Float, view_h: Float) -> Camera2D`

The view changed size (a rotation, a keyboard): keep the center, take the new size, with a negative side counting as 0 as in `new_camera`. Read the screen again, then call this.

```agentica
import Camera2D from "pkg/camera-2d/camera2d"

def main() -> Void
  cam = Camera2D.resized(Camera2D.new_camera(400.0, 800.0), -400.0, 600.0)
  puts(cam.view_w)
end
```

```output
0.0
```

### `Camera2D.pan_to(cam: Camera2D, x: Float, y: Float) -> Camera2D`

Pan so the world point `x`, `y` is in the middle of the view.

```agentica
import Camera2D from "pkg/camera-2d/camera2d"

def main() -> Void
  cam = Camera2D.pan_to(Camera2D.new_camera(400.0, 800.0), 10.0, 20.0)
  puts(cam.x)
  puts(cam.y)
end
```

```output
10.0
20.0
```

### `Camera2D.pan_by(cam: Camera2D, dx: Float, dy: Float) -> Camera2D`

Pan by a world delta from the current center.

```agentica
import Camera2D from "pkg/camera-2d/camera2d"

def main() -> Void
  puts(Camera2D.pan_by(Camera2D.new_camera(400.0, 800.0), 5.0, -3.0).x)
end
```

```output
5.0
```

### `Camera2D.zoomed(cam: Camera2D, zoom: Float) -> Camera2D`

Set the zoom, clamped to the camera's range. 1.0 is one to one. An inverted range is read swapped, a range that starts at or below 0 (`lo <= 0 < hi`) clamps from its top, and a range with no positive end at all falls back to the default 0.1 to 8.0, so the clamp never sees min above max or a non-positive zoom.

```agentica
import Camera2D from "pkg/camera-2d/camera2d"

def main() -> Void
  cam = Camera2D.new_camera(400.0, 800.0)
  puts(Camera2D.zoomed(cam, 100.0).zoom)
end
```

```output
8.0
```

### `Camera2D.zoom_by(cam: Camera2D, factor: Float) -> Camera2D`

Zoom by a factor (2.0 doubles what is on screen), through `zoomed`, so the result clamps as there.

```agentica
import Camera2D from "pkg/camera-2d/camera2d"

def main() -> Void
  cam = Camera2D.new_camera(400.0, 800.0)
  puts(Camera2D.zoom_by(cam, 2.0).zoom)
  puts(Camera2D.zoom_by(cam, 100.0).zoom)
end
```

```output
2.0
8.0
```

### `Camera2D.follow(cam: Camera2D, x: Float, y: Float, rate: Float, dt: Float) -> Camera2D`

Drift the center toward a target: the gap closes exponentially at `rate` per second, `1 - exp(-rate*dt)` of it per step, so one step of `dt` lands where two of `dt/2` do, at any frame rate. The part closed clamps to 0.0 to 1.0, so a negative rate or step stands still and a huge one arrives.

```agentica
import Camera2D from "pkg/camera-2d/camera2d"

def main() -> Void
  cam = Camera2D.new_camera(400.0, 800.0)
  puts(Camera2D.follow(cam, 100.0, 0.0, 1000.0, 1.0).x)
  puts(Camera2D.follow(cam, 100.0, 0.0, -1.0, 1.0).x)
end
```

```output
100.0
0.0
```

### `Camera2D.clamp_to(cam: Camera2D, left: Float, top: Float, width: Float, height: Float) -> Camera2D`

Keep the view inside a world rectangle: the center stops so no edge of the world shows, unless the world is smaller than the view, where it stays centered on the world.

```agentica
import Camera2D from "pkg/camera-2d/camera2d"

def main() -> Void
  cam = Camera2D.clamp_to(Camera2D.new_camera(400.0, 800.0), 0.0, 0.0, 1000.0, 1000.0)
  puts(cam.x)
end
```

```output
200.0
```

### `Camera2D.to_screen(cam: Camera2D, x: Float, y: Float) -> Point`

The screen point of the world point `x`, `y`. It divides by the zoom through nothing - it multiplies, so any zoom reads; the inverse is `to_world`, and the two are exact inverses.

```agentica
import Camera2D from "pkg/camera-2d/camera2d"

def main() -> Void
  cam = Camera2D.zoomed(Camera2D.new_camera(400.0, 800.0), 2.0)
  puts(Camera2D.to_screen(cam, 10.0, 20.0).x)
  puts(Camera2D.to_screen(cam, 10.0, 20.0).y)
end
```

```output
220.0
440.0
```

### `Camera2D.to_world(cam: Camera2D, x: Float, y: Float) -> Point`

The world point of the screen point `x`, `y`. It divides by the zoom, so the zoom must stay above 0 (see `Camera2D`).

```agentica
import Camera2D from "pkg/camera-2d/camera2d"

def main() -> Void
  cam = Camera2D.pan_to(Camera2D.new_camera(400.0, 800.0), 10.0, 20.0)
  puts(Camera2D.to_world(cam, 200.0, 400.0).y)
end
```

```output
20.0
```

### `Camera2D.size(cam: Camera2D, world: Float) -> Float`

A world length as it measures on screen: `world` times the zoom.

```agentica
import Camera2D from "pkg/camera-2d/camera2d"

def main() -> Void
  cam = Camera2D.zoomed(Camera2D.new_camera(400.0, 800.0), 2.0)
  puts(Camera2D.size(cam, 10.0))
end
```

```output
20.0
```

### `Camera2D.visible(cam: Camera2D) -> Rect`

The world rectangle the view shows: the view size divided by the zoom, centered on the camera center.

```agentica
import Camera2D from "pkg/camera-2d/camera2d"

def main() -> Void
  cam = Camera2D.zoomed(Camera2D.pan_to(Camera2D.new_camera(400.0, 800.0), 10.0, 20.0), 2.0)
  puts(Camera2D.visible(cam).x)
end
```

```output
-90.0
```

### `Camera2D.visible_box?(cam: Camera2D, x: Float, y: Float, w: Float, h: Float) -> Bool`

Does a world box (corner `x`, `y`, size `w` by `h`) touch the view, so it is worth drawing? Cheap culling for whatever the glue paints. A box that only reaches the view at a corner point still counts, and one past the corner does not: the ranges must overlap on both axes.

```agentica
import Camera2D from "pkg/camera-2d/camera2d"

def main() -> Void
  cam = Camera2D.new_camera(100.0, 100.0)
  puts(Camera2D.visible_box?(cam, 40.0, 40.0, 10.0, 10.0))
  puts(Camera2D.visible_box?(cam, 60.0, 60.0, 10.0, 10.0))
end
```

```output
true
false
```

### `Camera2D.visible_circle?(cam: Camera2D, x: Float, y: Float, r: Float) -> Bool`

Does a world circle (center `x`, `y`, radius `r`) touch the view? The nearest point of the view to the center decides, so a circle past a corner counts only when it truly reaches the corner. A negative radius counts as 0, a point.

```agentica
import Camera2D from "pkg/camera-2d/camera2d"

def main() -> Void
  cam = Camera2D.new_camera(100.0, 100.0)
  puts(Camera2D.visible_circle?(cam, 70.0, 70.0, 25.0))
  puts(Camera2D.visible_circle?(cam, 70.0, 70.0, 30.0))
end
```

```output
false
true
```
