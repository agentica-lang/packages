---
title: camera-2d
description: A 2D camera in pure Agentica, with pan and zoom between world and screen units, follow and clamp helpers, and visibility tests for boxes and circles.
category: Games
keywords: [games, camera]
---

`camera-2d` is a 2D camera in pure Agentica. The camera sits on the world point it shows in the middle of a view of `view_w` by `view_h` screen units, so `to_screen` and `to_world` are exact inverses. Pan with `pan_to` and `pan_by`, zoom with `zoomed` and `zoom_by` (around the point in the middle of the view), follow a moving point with `follow`, and keep the view inside a rectangle with `clamp_to`. `visible` gives the rectangle of world a view shows, and `visible_box?` and `visible_circle?` test single shapes against it. Pure data in and out; the glue draws whatever the camera frames.

Add it in a project with an `agentica.toml`, with its prefixed tag and its folder as `--subdir`:

```sh
agentica add camera-2d https://github.com/agentica-lang/packages --tag camera-2d-0.1.0 --subdir camera-2d
```

That writes this line of `agentica.toml`, and the entry of `agentica.lock`:

```toml
[dependencies]
camera-2d = { git = "https://github.com/agentica-lang/packages", tag = "camera-2d-0.1.0", subdir = "camera-2d" }
```

```agentica
import Camera2D from "pkg/camera-2d/camera2d"

def main() -> Void
  cam = Camera2D.new_camera(800.0, 600.0)
  puts(Camera2D.to_screen(cam, 0.0, 0.0).x)
end
```

```output
400.0
```

## API

Types: Point, Rect, Camera2D.

- `def new_camera(view_w: Float, view_h: Float) -> Camera2D = Camera2D(view_w: side(view_w), view_h: side(view_h))`
- `def resized(cam: Camera2D, view_w: Float, view_h: Float) -> Camera2D`
- `def pan_to(cam: Camera2D, x: Float, y: Float) -> Camera2D = cam.with(x: x, y: y)`
- `def pan_by(cam: Camera2D, dx: Float, dy: Float) -> Camera2D = cam.with(x: cam.x + dx, y: cam.y + dy)`
- `def zoomed(cam: Camera2D, zoom: Float) -> Camera2D`
- `def zoom_by(cam: Camera2D, factor: Float) -> Camera2D = zoomed(cam, cam.zoom * factor)`
- `def follow(cam: Camera2D, x: Float, y: Float, rate: Float, dt: Float) -> Camera2D`
- `def clamp_to(cam: Camera2D, left: Float, top: Float, width: Float, height: Float) -> Camera2D`
- `def to_screen(cam: Camera2D, x: Float, y: Float) -> Point`
- `def to_world(cam: Camera2D, x: Float, y: Float) -> Point`
- `def size(cam: Camera2D, world: Float) -> Float = world * cam.zoom`
- `def visible(cam: Camera2D) -> Rect`
- `def visible_box?(cam: Camera2D, x: Float, y: Float, w: Float, h: Float) -> Bool`
- `def visible_circle?(cam: Camera2D, x: Float, y: Float, r: Float) -> Bool`
- `def side(value: Float) -> Float`
