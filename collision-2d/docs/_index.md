---
title: collision-2d
description: 2D collision tests in pure Agentica, for boxes and circles, with closest points, segments, ray casting and a plain grid filter for pairs.
category: Games
keywords: [games, collision]
---

`collision-2d` holds overlap tests for boxes and circles in pure Agentica, plus closest-point and segment helpers, a ray cast against a box, and a plain linear grid filter to find the pairs worth testing (fine for small scenes). Touching counts as overlap everywhere. Coordinates are whatever space the game keeps: boxes by their top left corner, circles by their center. Pure `Float` data in, `Bool` out.

Add it in a project with an `agentica.toml`, with its prefixed tag and its folder as `--subdir`:

```sh
agentica add collision-2d https://github.com/agentica-lang/packages --tag collision-2d-0.1.0 --subdir collision-2d
```

That writes this line of `agentica.toml`, and the entry of `agentica.lock`:

```toml
[dependencies]
collision-2d = { git = "https://github.com/agentica-lang/packages", tag = "collision-2d-0.1.0", subdir = "collision-2d" }
```

```agentica
import Collision from "pkg/collision-2d/collision"

def main() -> Void
  puts(Collision.boxes?(Collision.box_at(0.0, 0.0, 10.0, 10.0), Collision.box_at(5.0, 5.0, 10.0, 10.0)))
end
```

```output
true
```

## API

Types: Box, Circle, Entry, Grid.

- `def box_at(x: Float, y: Float, w: Float, h: Float) -> Box`
- `def circle_at(x: Float, y: Float, r: Float) -> Circle = Circle(x: x, y: y, r: r)`
- `def center_x(box: Box) -> Float = box.x + width(box) / 2.0`
- `def center_y(box: Box) -> Float = box.y + height(box) / 2.0`
- `def point_in_box?(x: Float, y: Float, box: Box) -> Bool`
- `def point_in_circle?(x: Float, y: Float, circle: Circle) -> Bool`
- `def boxes?(a: Box, b: Box) -> Bool`
- `def circles?(a: Circle, b: Circle) -> Bool`
- `def closest_in_box(x: Float, y: Float, box: Box) -> List[Float]`
- `def circle_box?(circle: Circle, box: Box) -> Bool`
- `def box_circle?(box: Box, circle: Circle) -> Bool = circle_box?(circle, box)`
- `def dist2(x1: Float, y1: Float, x2: Float, y2: Float) -> Float`
- `def dist(x1: Float, y1: Float, x2: Float, y2: Float) -> Float = Math.sqrt(dist2(x1, y1, x2, y2))`
- `def closest_on_segment(x1: Float, y1: Float, x2: Float, y2: Float, x: Float, y: Float) -> List[Float]`
- `def segment_circle?(x1: Float, y1: Float, x2: Float, y2: Float, circle: Circle) -> Bool`
- `def ray_box(x: Float, y: Float, dx: Float, dy: Float, box: Box) -> Optional[Float]`
- `def new_grid(cell: Float = 64.0) -> Grid`
- `def cell_of(grid: Grid, value: Float) -> Int`
- `def insert_box(grid: Grid, id: Int, box: Box) -> Grid`
- `def insert_circle(grid: Grid, id: Int, circle: Circle) -> Grid`
- `def insert(grid: Grid, id: Int, x: Float, y: Float) -> Grid`
- `def clear_grid(grid: Grid) -> Grid = grid.with(entries: [])`
- `def near_circle(grid: Grid, circle: Circle) -> List[Int]`
- `def near_box(grid: Grid, box: Box) -> List[Int]`
- `def radius(circle: Circle) -> Float`
- `def width(box: Box) -> Float`
- `def height(box: Box) -> Float`
- `def has(ids: List[Int], id: Int) -> Bool`
