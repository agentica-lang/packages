---
title: tilemap
description: A tilemap in pure Agentica, a grid of tiles over an atlas with
atlas rects and the placement of each filled cell for the glue to draw.
category: Games
keywords: [games, tiles, atlas]
---

`tilemap` is a grid of tiles over an atlas, in pure
Agentica.

It holds which tile sits in each cell, and where each
cell draws. The glue owns the atlas image and paints
through `each`, with the rect `atlas_rect` cuts for the
tile.

A cell with tile -1 is empty and draws nothing. Reading
outside the grid is empty too.

Use it per level: fill or load the grid, set cells with
`with_tile`, then walk the filled cells with `each` and
draw each atlas slice in place.

## Install

Add it in a project with an `agentica.toml`, with its prefixed tag and its
folder as `--subdir`:

```sh
agentica add tilemap https://github.com/agentica-lang/packages --tag tilemap-0.1.0 --subdir tilemap
```

That writes this line of `agentica.toml`, and the entry of `agentica.lock`:

```toml
[dependencies]
tilemap = { git = "https://github.com/agentica-lang/packages", tag = "tilemap-0.1.0", subdir = "tilemap" }
```

## An example

A small map has holes at two cells. Fill one hole with
a new tile, cut that tile's rect from a four-column
atlas, and add up the tiles `each` visits:

```agentica
import TileMap from "pkg/tilemap/tilemap"

def main() -> Void
  map = TileMap.from_tiles(3, 2, 16.0, 8.0, [1, -1, 3, 4, 5, -1])
  puts(TileMap.tile_at(map, 2, 0))
  map = TileMap.with_tile(map, 1, 0, 7)
  puts(TileMap.tile_at(map, 1, 0))
  rect = TileMap.atlas_rect(7, 4, 16, 16)
  puts(rect.x)
  puts(rect.y)
  seen: Channel[Int] = Channel.new(16)
  TileMap.each(map, 0.0, 0.0, ->(placed) { _ = seen.send(placed.tile, 0) })
  total = 0
  for _ in 0...5
    total = total + seen.recv(0).unwrap_or(0)
  end

  puts(total)
end
```

```output
3
7
48
16
20
```

## API

### `TileMap`

The grid: `width` by `height` cells in row order, each drawn `cell_w` by
`cell_h` screen units. `tiles` holds one tile index per cell; a map made by
`new_map` or `from_tiles` has exactly `width * height` of them. A cell with tile
-1 is empty and draws nothing.

### `Placed`

One filled cell to draw, as `each` calls it: its tile, and the screen position
of its top left corner.

### `AtlasRect`

A rect of the atlas in pixels, as `atlas_rect` cuts it: its top left corner
(`x`, `y`) and its size (`w`, `h`). The empty rect of a negative tile is all
zeros.

### `TileMap.new_map(width: Int, height: Int, cell_w: Float, cell_h: Float, fill: Int = -1) -> TileMap`

A grid of `fill` in every cell (-1, empty, by default). A negative side is 0, so
the grid is empty.

```agentica
import TileMap from "pkg/tilemap/tilemap"

def main() -> Void
  map = TileMap.new_map(3, 2, 16.0, 8.0, 5)
  puts(map.tiles.size)
end
```

```output
6
```

### `TileMap.from_tiles(width: Int, height: Int, cell_w: Float, cell_h: Float, tiles: List[Int]) -> TileMap`

A grid from `tiles` in row order: short lists are padded with empty cells, long
ones cut to the grid.

```agentica
import TileMap from "pkg/tilemap/tilemap"

def main() -> Void
  map = TileMap.from_tiles(3, 2, 16.0, 8.0, [1, 2])
  puts(map.tiles.size)
end
```

```output
6
```

### `TileMap.tile_at(map: TileMap, x: Int, y: Int) -> Int`

The tile in the cell at column `x`, row `y`; -1 outside the grid, so reading
outside is empty too.

```agentica
import TileMap from "pkg/tilemap/tilemap"

def main() -> Void
  map = TileMap.from_tiles(3, 2, 16.0, 8.0, [1, 2, 3, 4, 5, 6])
  puts(TileMap.tile_at(map, 2, 1))
  puts(TileMap.tile_at(map, 9, 9))
end
```

```output
6
-1
```

### `TileMap.with_tile(map: TileMap, x: Int, y: Int, tile: Int) -> TileMap`

The map with the cell at column `x`, row `y` set to `tile`; the map it was
called on keeps its tile. A cell outside the grid leaves the map unchanged.

```agentica
import TileMap from "pkg/tilemap/tilemap"

def main() -> Void
  map = TileMap.new_map(3, 2, 16.0, 8.0, 5)
  puts(TileMap.tile_at(TileMap.with_tile(map, 1, 0, 9), 1, 0))
end
```

```output
9
```

### `TileMap.atlas_rect(tile: Int, columns: Int, cell_w: Int, cell_h: Int) -> AtlasRect`

The rect of tile `tile` in an atlas of `columns` cells of `cell_w` by `cell_h`
pixels: reads across, then down. Tile -1 (and any negative tile) has an empty
rect, which draws nothing; fewer than 1 column counts as 1.

```agentica
import TileMap from "pkg/tilemap/tilemap"

def main() -> Void
  puts(TileMap.atlas_rect(5, 4, 16, 16).x)
end
```

```output
16
```

```agentica
import TileMap from "pkg/tilemap/tilemap"

def main() -> Void
  empty = TileMap.atlas_rect(-1, 4, 16, 16)
  puts(empty.x)
  puts(empty.w)
end
```

```output
0
0
```

### `TileMap.each(map: TileMap, origin_x: Float, origin_y: Float, draw: Fn[Placed, Void]) -> Void`

Call `draw` on every filled cell in row order, at the origin plus the cell's
offset by `cell_w` and `cell_h`. The glue draws the atlas slice of `placed.tile`
there; this module paints nothing.

```agentica
import TileMap from "pkg/tilemap/tilemap"

def main() -> Void
  map = TileMap.from_tiles(3, 2, 16.0, 8.0, [1, -1, 3, 4, 5, -1])
  seen: Channel[Int] = Channel.new(16)
  TileMap.each(map, 0.0, 0.0, ->(placed) { _ = seen.send(placed.tile, 0) })
  puts(seen.recv(0).unwrap_or(-1))
end
```

```output
1
```

```agentica
import TileMap from "pkg/tilemap/tilemap"

def main() -> Void
  map = TileMap.from_tiles(3, 2, 16.0, 8.0, [1, -1, 3, 4, 5, -1])
  seen: Channel[Float] = Channel.new(16)
  TileMap.each(map, 10.0, 20.0, ->(placed) { _ = seen.send(placed.x, 0) })
  puts(seen.recv(0).unwrap_or(-1.0))
  puts(seen.recv(0).unwrap_or(-1.0))
end
```

```output
10.0
42.0
```
