---
title: pathfinding-2d
description: A* pathfinding over a grid in pure Agentica, 8-directional with costs 10 and 14, a bounded node budget, and deterministic tie-breaking.
category: Games
keywords: [games, pathfinding, a-star]
---

`pathfinding-2d` is A* over a grid in pure Agentica, pure and bounded. Movement is 8-directional with step costs 10 (straight) and 14 (diagonal) and an octile heuristic. The caller gives the grid size and a `walkable(x, y)` callback, so a safezone, a monster grid or any other rule is the caller's to express in that callback; a tile is entered only when it is inside the grid and the callback accepts it, endpoints included. Tie-breaking is deterministic - the open list always extracts the node with the smallest `(f, h, insertion sequence)`, neighbours are generated in direction order 0..7, and equal-cost relaxations never replace an existing parent - so the same inputs always yield the same path. Each call expands at most `max_nodes` nodes; a budget that runs out before the goal fails as `none` instead of scanning the whole grid. The open list is a plain list, scanned on extraction and copied on removal, so the budget bounds expansions while the worst work per call is O(budget × open size). A diagonal step is allowed whenever its target tile is walkable, even if an orthogonal neighbour is blocked (corner cutting, the OpenMU reference's semantics). Ported from `src/game/world/pathfinding.agc` of openmu-server, itself ported from OpenMU's `PathFinder` (`MUnique.OpenMU.Pathfinding`).

Add it in a project with an `agentica.toml`, with its prefixed tag and its folder as `--subdir`:

```sh
agentica add pathfinding-2d https://github.com/agentica-lang/packages --tag pathfinding-2d-0.1.0 --subdir pathfinding-2d
```

That writes this line of `agentica.toml`, and the entry of `agentica.lock`:

```toml
[dependencies]
pathfinding-2d = { git = "https://github.com/agentica-lang/packages", tag = "pathfinding-2d-0.1.0", subdir = "pathfinding-2d" }
```

```agentica
import Pathfinding from "pkg/pathfinding-2d/pathfinding"

def main() -> Void
  wall = ->(x, y) { not (x == 2 and y < 4) }
  path = Pathfinding.find_path(5, 5, wall, Pathfinding.Point(x: 0, y: 2), Pathfinding.Point(x: 4, y: 2), 1000)
  puts(path.unwrap_or([]).size)
end
```

```output
4
```

## API

### `Point`

One grid coordinate: column `x`, row `y`. Points are the start, the goal and every step of a returned path.

### `DEFAULT_MAX_NODES`, `STRAIGHT_COST`, `DIAGONAL_COST`

The constants of the search: `DEFAULT_MAX_NODES` (4096) is the default expansion budget a caller passes as `max_nodes` so an unreachable goal on a full-size map fails fast instead of scanning every tile, and `STRAIGHT_COST` (10) and `DIAGONAL_COST` (14) are the step costs the heuristic is measured in.

### `Pathfinding.find_path(width: Int, height: Int, walkable: Fn[Int, Int, Bool], start: Point, goal: Point, max_nodes: Int) -> Optional[List[Point]]`

Finds a path from `start` to `goal` over a grid of `width` by `height` tiles, entering only tiles `walkable(x, y)` accepts, expanding at most `max_nodes` nodes. The result is the list of points to walk through, excluding the start and including the goal. `none` when the start or the goal is outside the grid or not walkable, when no path exists, or when the budget runs out first; the endpoint checks come before the shortcut, so a blocked start equal to the goal is `none`, not `some([])`. `some([])` when start == goal (walkable, in range). Every extraction counts against the budget, stale duplicates included, so a budget of 0 or less fails any search that is not already at the goal.

```agentica
import Pathfinding from "pkg/pathfinding-2d/pathfinding"

def main() -> Void
  wall = ->(x, y) { not (x == 2 and y < 4) }
  path = Pathfinding.find_path(5, 5, wall, Pathfinding.Point(x: 0, y: 2), Pathfinding.Point(x: 4, y: 2), 1000)
  found = path.unwrap_or([])
  puts(found.at(found.size - 1).x)
  same = Pathfinding.find_path(5, 5, wall, Pathfinding.Point(x: 0, y: 2), Pathfinding.Point(x: 0, y: 2), 10)
  puts(same.unwrap_or([Pathfinding.Point(x: -1, y: -1)]).size)
end
```

```output
4
0
```
