---
title: collision-2d
description: 2D collision tests in pure Agentica, for boxes and circles, with
closest points, segments, ray casting and a plain grid filter for pairs.
category: Games
keywords: [games, collision]
---

`collision-2d` holds overlap tests for boxes and circles
in pure Agentica.

It also holds closest-point and segment helpers, a ray
cast against a box, and a plain linear grid filter. The
filter finds the pairs worth testing. It is fine for
small scenes.

Use the tests per frame: does the player box touch the
enemy circle? Does the shot segment reach it? File the
moving shapes in the grid, ask for the neighbours, then
confirm each candidate with the exact tests.

Touching counts as overlap everywhere. Coordinates are
whatever space the game keeps: boxes by their top left
corner, circles by their center. Pure `Float` data in,
`Bool` out.

## Install

Add it in a project with an `agentica.toml`, with its prefixed tag and its
folder as `--subdir`:

```sh
agentica add collision-2d https://github.com/agentica-lang/packages --tag collision-2d-0.1.0 --subdir collision-2d
```

That writes this line of `agentica.toml`, and the entry of `agentica.lock`:

```toml
[dependencies]
collision-2d = { git = "https://github.com/agentica-lang/packages", tag = "collision-2d-0.1.0", subdir = "collision-2d" }
```

## An example

The player is a box, the enemy a circle. Test the touch,
file both in a grid, ask for the neighbours of a query
box, and cast a shot ray at a wall:

```agentica
import Collision from "pkg/collision-2d/collision"

def main() -> Void
  player = Collision.box_at(0.0, 0.0, 10.0, 10.0)
  enemy = Collision.circle_at(8.0, 0.0, 4.0)
  far = Collision.circle_at(20.0, 0.0, 4.0)
  puts(Collision.circle_box?(enemy, player))
  puts(Collision.circle_box?(far, player))
  grid = Collision.new_grid(32.0)
  grid = Collision.insert_box(grid, 1, player)
  grid = Collision.insert_circle(grid, 2, enemy)
  puts(Collision.near_box(grid, Collision.box_at(0.0, 0.0, 20.0, 20.0)).size)
  wall = Collision.Box(x: 20.0, y: -5.0, w: 10.0, h: 10.0)
  puts(Collision.ray_box(0.0, 0.0, 1.0, 0.0, wall).unwrap_or(-1.0))
end
```

```output
true
false
2
20.0
```

## API

Touching counts as overlap everywhere below, and a negative box side or circle
radius reads as 0 (the `width`/`height`/`radius` clamps), so no helper inverts
its edges. Boxes are by their top left corner, circles by their center.

### `Box`

A box by its top left corner `x`, `y` and its size `w` by `h`. Build one with
`box_at` to center it on a point. A negative side reads as 0 in every helper.

### `Circle`

A circle by its center `x`, `y` and radius `r`. Build one with `circle_at`. A
negative radius reads as 0 in every helper.

### `Entry`

One id filed under one cell of a `Grid`: the `id`, and its cell coordinates
`cx`, `cy`. An id may appear in several entries.

### `Grid`

A grid of `cell` world units (`cell` must be above 0; `new_grid` enforces it).
Entries are filed by the cells a shape covers; a query is one linear scan over
the entries, and dedup scans the ids found so far for each match (entries × ids
in the worst case): an honest candidate filter for small scenes, not an index.

### `Collision.box_at(x: Float, y: Float, w: Float, h: Float) -> Box`

The box of this size centered on `x`, `y`. A negative side counts as 0, as in
every helper in this package.

```agentica
import Collision from "pkg/collision-2d/collision"

def main() -> Void
  puts(Collision.box_at(0.0, 0.0, 10.0, 10.0).x)
end
```

```output
-5.0
```

### `Collision.circle_at(x: Float, y: Float, r: Float) -> Circle`

The circle of radius `r` centered on `x`, `y`, built as it stands; a negative
radius reads as 0 in the helpers.

```agentica
import Collision from "pkg/collision-2d/collision"

def main() -> Void
  circle = Collision.circle_at(1.0, 2.0, 3.0)
  puts(circle.x)
  puts(circle.r)
end
```

```output
1.0
3.0
```

### `Collision.center_x(box: Box) -> Float`

The box's center along x: `x` plus half its (clamped) width.

### `Collision.center_y(box: Box) -> Float`

The box's center along y: `y` plus half its (clamped) height.

```agentica
import Collision from "pkg/collision-2d/collision"

def main() -> Void
  box = Collision.Box(x: 10.0, y: 10.0, w: 20.0, h: 20.0)
  puts(Collision.center_x(box))
end
```

```output
20.0
```

```agentica
import Collision from "pkg/collision-2d/collision"

def main() -> Void
  box = Collision.Box(x: 10.0, y: 10.0, w: 20.0, h: 20.0)
  puts(Collision.center_y(box))
end
```

```output
20.0
```

### `Collision.point_in_box?(x: Float, y: Float, box: Box) -> Bool`

Whether the point is in the box, edges included.

```agentica
import Collision from "pkg/collision-2d/collision"

def main() -> Void
  box = Collision.Box(x: 10.0, y: 10.0, w: 20.0, h: 20.0)
  puts(Collision.point_in_box?(15.0, 15.0, box))
  puts(Collision.point_in_box?(5.0, 15.0, box))
end
```

```output
true
false
```

### `Collision.point_in_circle?(x: Float, y: Float, circle: Circle) -> Bool`

Whether the point is in the circle, the rim included, by squared distance so no
root is taken.

```agentica
import Collision from "pkg/collision-2d/collision"

def main() -> Void
  puts(Collision.point_in_circle?(3.0, 4.0, Collision.circle_at(0.0, 0.0, 5.0)))
end
```

```output
true
```

### `Collision.boxes?(a: Box, b: Box) -> Bool`

Whether the boxes overlap or touch: the ranges overlap on both axes. A box of
negative size reads as a point at its corner.

```agentica
import Collision from "pkg/collision-2d/collision"

def main() -> Void
  a = Collision.Box(x: 10.0, y: 10.0, w: 20.0, h: 20.0)
  puts(Collision.boxes?(a, Collision.Box(x: 30.0, y: 10.0, w: 5.0, h: 5.0)))
end
```

```output
true
```

### `Collision.circles?(a: Circle, b: Circle) -> Bool`

Whether the circles overlap or touch: the centers are no farther than the sum of
the (clamped) radii.

```agentica
import Collision from "pkg/collision-2d/collision"

def main() -> Void
  puts(Collision.circles?(Collision.circle_at(0.0, 0.0, 5.0), Collision.circle_at(10.0, 0.0, 5.0)))
end
```

```output
true
```

### `Collision.closest_in_box(x: Float, y: Float, box: Box) -> List[Float]`

The nearest point of `box` to `x`, `y`, as `[x, y]` (the point itself when
inside, by clamping each side).

```agentica
import Collision from "pkg/collision-2d/collision"

def main() -> Void
  box = Collision.Box(x: 10.0, y: 10.0, w: 20.0, h: 20.0)
  puts(Collision.closest_in_box(0.0, 0.0, box)[0])
end
```

```output
10.0
```

### `Collision.circle_box?(circle: Circle, box: Box) -> Bool`

Whether the circle touches the box: the nearest point of the box to the center
is within the (clamped) radius.

```agentica
import Collision from "pkg/collision-2d/collision"

def main() -> Void
  puts(Collision.circle_box?(Collision.circle_at(0.0, 0.0, 5.0), Collision.box_at(6.0, 0.0, 4.0, 4.0)))
end
```

```output
true
```

### `Collision.box_circle?(box: Box, circle: Circle) -> Bool`

`circle_box?` with the arguments swapped; the same test.

```agentica
import Collision from "pkg/collision-2d/collision"

def main() -> Void
  puts(Collision.box_circle?(Collision.box_at(6.0, 0.0, 4.0, 4.0), Collision.circle_at(0.0, 0.0, 5.0)))
end
```

```output
true
```

### `Collision.dist2(x1: Float, y1: Float, x2: Float, y2: Float) -> Float`

Squared distance between the points, for tests that never need the root.

```agentica
import Collision from "pkg/collision-2d/collision"

def main() -> Void
  puts(Collision.dist2(0.0, 0.0, 3.0, 4.0))
end
```

```output
25.0
```

### `Collision.dist(x1: Float, y1: Float, x2: Float, y2: Float) -> Float`

Euclidean distance between the points: the root of `dist2`.

```agentica
import Collision from "pkg/collision-2d/collision"

def main() -> Void
  puts(Collision.dist(0.0, 0.0, 3.0, 4.0))
end
```

```output
5.0
```

### `Collision.closest_on_segment(x1: Float, y1: Float, x2: Float, y2: Float, x: Float, y: Float) -> List[Float]`

The nearest point on the segment to `x`, `y`, as `[x, y]`: the projection
clamped to the ends, and the first end when the segment has no length.

```agentica
import Collision from "pkg/collision-2d/collision"

def main() -> Void
  near = Collision.closest_on_segment(0.0, 0.0, 10.0, 0.0, 3.0, 4.0)
  puts(near[0])
  puts(near[1])
  past = Collision.closest_on_segment(0.0, 0.0, 10.0, 0.0, 20.0, 4.0)
  puts(past[0])
end
```

```output
3.0
0.0
10.0
```

### `Collision.segment_circle?(x1: Float, y1: Float, x2: Float, y2: Float, circle: Circle) -> Bool`

Does the segment touch the circle? The small raycast: a shot, a swipe. The
nearest point of the segment to the center decides.

```agentica
import Collision from "pkg/collision-2d/collision"

def main() -> Void
  puts(Collision.segment_circle?(-10.0, 0.0, 10.0, 0.0, Collision.circle_at(0.0, 3.0, 4.0)))
end
```

```output
true
```

### `Collision.ray_box(x: Float, y: Float, dx: Float, dy: Float, box: Box) -> Optional[Float]`

Where a ray from `x`, `y` along the direction `dx`, `dy` first enters the box,
as the parameter along that direction (with a unit direction, the Euclidean
distance); `none` when it misses or starts inside (on the border counts as
inside). A zero direction never hits on its axis.

```agentica
import Collision from "pkg/collision-2d/collision"

def main() -> Void
  box = Collision.Box(x: 10.0, y: 10.0, w: 20.0, h: 20.0)
  puts(Collision.ray_box(0.0, 20.0, 1.0, 0.0, box).unwrap_or(-1.0))
end
```

```output
10.0
```

### `Collision.new_grid(cell: Float = 64.0) -> Grid`

A grid of `cell` units; a non-positive cell counts as the default 64.0.

```agentica
import Collision from "pkg/collision-2d/collision"

def main() -> Void
  puts(Collision.new_grid(0.0).cell)
  puts(Collision.new_grid(32.0).cell)
end
```

```output
64.0
32.0
```

### `Collision.cell_of(grid: Grid, value: Float) -> Int`

The cell index of one coordinate: floored, so negative values file in the cell
below (a value exactly on a boundary files in that boundary's cell).

```agentica
import Collision from "pkg/collision-2d/collision"

def main() -> Void
  grid = Collision.new_grid(32.0)
  puts(Collision.cell_of(grid, 33.0))
  puts(Collision.cell_of(grid, -1.0))
end
```

```output
1
-1
```

### `Collision.insert_box(grid: Grid, id: Int, box: Box) -> Grid`

File `id` under every cell the box covers, so a query over any of those cells
finds it.

```agentica
import Collision from "pkg/collision-2d/collision"

def main() -> Void
  grid = Collision.new_grid(32.0)
  grid = Collision.insert_box(grid, 7, Collision.box_at(0.0, 0.0, 10.0, 10.0))
  puts(Collision.near_box(grid, Collision.box_at(0.0, 0.0, 10.0, 10.0))[0])
  puts(Collision.near_box(grid, Collision.box_at(0.0, 0.0, 10.0, 10.0)).size)
end
```

```output
7
1
```

```agentica
import Collision from "pkg/collision-2d/collision"

def main() -> Void
  grid = Collision.insert(Collision.new_grid(32.0), 3, 5.0, 5.0)
  puts(Collision.near_box(grid, Collision.box_at(5.0, 5.0, 2.0, 2.0))[0])
end
```

```output
3
```

### `Collision.insert_circle(grid: Grid, id: Int, circle: Circle) -> Grid`

File `id` under every cell the circle covers, as `insert_box` does for its box.
A circle filed only by its center (with `insert`) is missed by a query whose
cells do not include that center cell.

```agentica
import Collision from "pkg/collision-2d/collision"

def main() -> Void
  grid = Collision.new_grid(32.0)
  grid = Collision.insert_circle(grid, 9, Collision.circle_at(0.0, 0.0, 10.0))
  puts(Collision.near_box(grid, Collision.box_at(0.0, 0.0, 4.0, 4.0))[0])
end
```

```output
9
```

### `Collision.insert(grid: Grid, id: Int, x: Float, y: Float) -> Grid`

File `id` under the one cell of a point. Points only: a shape with extent files
through `insert_box` or `insert_circle`.

### `Collision.clear_grid(grid: Grid) -> Grid`

Drop every entry; keep the cell size.

```agentica
import Collision from "pkg/collision-2d/collision"

def main() -> Void
  grid = Collision.new_grid(32.0)
  grid = Collision.insert_box(grid, 7, Collision.box_at(0.0, 0.0, 10.0, 10.0))
  cleared = Collision.clear_grid(grid)
  puts(cleared.entries.size)
  puts(cleared.cell)
end
```

```output
0
32.0
```

### `Collision.near_circle(grid: Grid, circle: Circle) -> List[Int]`

Ids filed in the cells the circle covers, each once, in file order. A candidate
is not a hit: confirm with the overlap tests above.

```agentica
import Collision from "pkg/collision-2d/collision"

def main() -> Void
  grid = Collision.insert_box(Collision.new_grid(32.0), 7, Collision.box_at(0.0, 0.0, 10.0, 10.0))
  puts(Collision.near_circle(grid, Collision.circle_at(0.0, 0.0, 4.0))[0])
end
```

```output
7
```

### `Collision.near_box(grid: Grid, box: Box) -> List[Int]`

Ids filed in the cells the box covers, each once, in file order. A candidate is
not a hit: confirm with the overlap tests above.

```agentica
import Collision from "pkg/collision-2d/collision"

def main() -> Void
  grid = Collision.new_grid(32.0)
  grid = Collision.insert_box(grid, 7, Collision.box_at(0.0, 0.0, 10.0, 10.0))
  grid = Collision.insert_circle(grid, 8, Collision.circle_at(40.0, 0.0, 5.0))
  near = Collision.near_box(grid, Collision.box_at(0.0, 0.0, 10.0, 10.0))
  puts(near.size)
  puts(near[0])
end
```

```output
1
7
```
