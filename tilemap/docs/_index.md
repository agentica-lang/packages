---
title: tilemap
description: A tilemap in pure Agentica, a grid of tiles over an atlas with atlas rects and the placement of each filled cell for the glue to draw.
category: Games
keywords: [games, tiles, atlas]
---

`tilemap` is a grid of tiles over an atlas in pure Agentica: which tile sits in each cell, and where each cell draws. Pure data in and out; the glue owns the atlas image and paints through `each`, with the rect `atlas_rect` cuts for the tile. A cell with tile -1 is empty and draws nothing, and reading outside the grid is empty too.

Add it in a project with an `agentica.toml`, with its prefixed tag and its folder as `--subdir`:

```sh
agentica add tilemap https://github.com/agentica-lang/packages --tag tilemap-0.1.0 --subdir tilemap
```

That writes this line of `agentica.toml`, and the entry of `agentica.lock`:

```toml
[dependencies]
tilemap = { git = "https://github.com/agentica-lang/packages", tag = "tilemap-0.1.0", subdir = "tilemap" }
```

```agentica
import TileMap from "pkg/tilemap/tilemap"

def main() -> Void
  map = TileMap.new_map(3, 2, 16.0, 8.0, 5)
  puts(TileMap.tile_at(map, 2, 1))
end
```

```output
5
```

## API

Types: TileMap, Placed, AtlasRect.

- `def new_map(width: Int, height: Int, cell_w: Float, cell_h: Float, fill: Int = -1) -> TileMap`
- `def from_tiles(width: Int, height: Int, cell_w: Float, cell_h: Float, tiles: List[Int]) -> TileMap`
- `def tile_at(map: TileMap, x: Int, y: Int) -> Int`
- `def with_tile(map: TileMap, x: Int, y: Int, tile: Int) -> TileMap`
- `def atlas_rect(tile: Int, columns: Int, cell_w: Int, cell_h: Int) -> AtlasRect`
- `def each(map: TileMap, origin_x: Float, origin_y: Float, draw: Fn[Placed, Void]) -> Void`
