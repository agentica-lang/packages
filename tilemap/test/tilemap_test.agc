# Tests of `pkg/tilemap/tilemap`: the rows of its domain from the
# committed gamekit test of agentica-micro (`fixtures/android/gamekit_test.agc`),
# adapted to this package. Every check passes silently and fails with
# `FAIL <name>`.

import TileMap from "../src/tilemap"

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

def placed_tiles(map: TileMap.TileMap) -> List[Int]
  seen: Channel[Int] = Channel.new(1024)
  TileMap.each(map, 10.0, 20.0, ->(placed) { _ = seen.send(placed.tile, 0) })
  tiles: List[Int] = []
  for _ in 0...(map.width * map.height)
    tiles = tiles.push(seen.recv(0).unwrap_or(-99))
  end

  tiles.select { |tile| tile != -99 }
end

def placed_sum(map: TileMap.TileMap, visited: Int) -> Float
  seen: Channel[Float] = Channel.new(1024)
  TileMap.each(map, 10.0, 20.0, ->(placed) { _ = seen.send(placed.x + placed.y, 0) })
  total = 0.0
  for _ in 0...visited
    total = total + seen.recv(0).unwrap_or(-99.0)
  end

  total
end

def test_tilemap() -> Result[Void]
  # ---- tilemap: grid, atlas rects, drawing through a callback
  blank = TileMap.new_map(3, 2, 16.0, 8.0, 5)
  try must("tilemap fill and reads", TileMap.tile_at(blank, 2, 1) == 5 and TileMap.tile_at(blank, 0, 0) == 5)
  try must(
    "tilemap reads outside are empty",
    TileMap.tile_at(blank, -1, 0) == -1 and
    TileMap.tile_at(blank, 3, 0) == -1 and
    TileMap.tile_at(blank, 0, 2) == -1 and
    TileMap.tile_at(blank, 0, -1) == -1,
  )

  one = TileMap.with_tile(blank, 1, 0, 9)
  try must("tilemap set keeps the old map", TileMap.tile_at(one, 1, 0) == 9 and TileMap.tile_at(blank, 1, 0) == 5)
  try must(
    "tilemap set outside changes nothing",
    TileMap.tile_at(TileMap.with_tile(blank, 3, 0, 9), 2, 0) == 5 and
    TileMap.with_tile(blank, -1, 0, 9).tiles == blank.tiles,
  )

  from = TileMap.from_tiles(3, 2, 16.0, 8.0, [1, 2])
  padded = TileMap.from_tiles(2, 1, 16.0, 8.0, [7, 8, 9])
  try must(
    "tilemap from_tiles pads and cuts",
    TileMap.tile_at(from, 0, 0) == 1 and
    TileMap.tile_at(from, 2, 1) == -1 and
    from.tiles.size == 6 and
    padded.tiles.size == 2 and
    TileMap.tile_at(padded, 1, 0) == 8,
  )

  rect = TileMap.atlas_rect(5, 4, 16, 16)
  try must(
    "tilemap atlas rect reads across then down",
    rect.x == 16 and
    rect.y == 16 and
    rect.w == 16 and
    rect.h == 16 and
    TileMap.atlas_rect(0, 4, 16, 16).x == 0 and
    TileMap.atlas_rect(3, 4, 16, 16).x == 48,
  )

  try must(
    "tilemap atlas rect of no tile is empty",
    TileMap.atlas_rect(-1, 4, 16, 16).w == 0 and TileMap.atlas_rect(5, 0, 16, 16).y == 80,
  )

  drawn = TileMap.from_tiles(3, 2, 16.0, 8.0, [1, -1, 3, 4, 5, -1])
  try must("tilemap each visits filled cells in row order", placed_tiles(drawn) == [1, 3, 4, 5])
  try must("tilemap each places by cell from the origin", approx(placed_sum(drawn, 4), 184.0))
  try must(
    "tilemap degenerate sizes stay empty",
    TileMap.new_map(0, 0, 16.0, 16.0).tiles.size == 0 and
    TileMap.tile_at(TileMap.new_map(-2, 3, 16.0, 16.0, 7), 0, 0) == -1 and
    placed_tiles(TileMap.new_map(2, 2, 16.0, 16.0)).size == 0,
  )

  ok()
end
