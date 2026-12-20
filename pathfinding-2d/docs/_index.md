---
title: pathfinding-2d
description: A* pathfinding over a grid in pure Agentica, 8-directional with costs 10 and 14, a bounded node budget, and deterministic tie-breaking.
category: Games
keywords: [games, pathfinding, a-star]
---

`pathfinding-2d` is A* pathfinding over a grid, in pure Agentica, pure and bounded.

Movement is 8-directional. A straight step costs 10 and a diagonal step costs 14, with an octile heuristic to match.

You give the grid size and a `walkable(x, y)` callback. A safe zone, a monster grid, or any other rule is yours to say in that callback. A tile is entered only when it is inside the grid and the callback accepts it. Endpoints included.

The search is deterministic. The open list always takes the node with the smallest `(f, h, insertion sequence)`. Neighbours come in direction order 0 to 7. An equal-cost relaxation never replaces an existing parent. So the same inputs always give the same path.

Each call expands at most `max_nodes` nodes. A budget that runs out before the goal fails as `none`, instead of scanning the whole grid.

That budget bounds expansions, not all the work. The open list is a plain list, scanned on extraction and copied on removal, so the worst work per call is O(budget × open size).

A diagonal step is allowed whenever its target tile is walkable, even if a straight neighbour is blocked. That is corner cutting, the OpenMU reference's semantics. This package is a port of OpenMU's `PathFinder` (`MUnique.OpenMU.Pathfinding`), by way of openmu-server.

## Install

Add it in a project with an `agentica.toml`, with its prefixed tag and its folder as `--subdir`:

```sh
agentica add pathfinding-2d https://github.com/agentica-lang/packages --tag pathfinding-2d-0.1.0 --subdir pathfinding-2d
```

That writes this line of `agentica.toml`, and the entry of `agentica.lock`:

```toml
[dependencies]
pathfinding-2d = { git = "https://github.com/agentica-lang/packages", tag = "pathfinding-2d-0.1.0", subdir = "pathfinding-2d" }
```

## An example

A wall stands at column 2, rows 0 to 3. The gap is at row 4. Find the way through it, and print each step:

```agentica
import Pathfinding from "pkg/pathfinding-2d/pathfinding"

def main() -> Void
  wall = ->(x, y) { not (x == 2 and y < 4) }
  found = Pathfinding.find_path(5, 5, wall, Pathfinding.Point(x: 0, y: 2), Pathfinding.Point(x: 4, y: 2), 1000)
  path = found.unwrap_or([])
  for step in path
    puts("#{step.x},#{step.y}")
  end

  puts(path.size)
end
```

```output
1,3
2,4
3,3
4,2
4
```

The path excludes the start and includes the goal. Walk the points in order, and your mover follows them.

## API

### `Point`

One grid coordinate: column `x`, row `y`. Points are the start, the goal and every step of a returned path.

```agentica
import Pathfinding from "pkg/pathfinding-2d/pathfinding"

def main() -> Void
  start = Pathfinding.Point(x: 0, y: 2)
  puts(start.x)
  puts(start.y)
end
```

```output
0
2
```

### `DEFAULT_MAX_NODES`, `STRAIGHT_COST`, `DIAGONAL_COST`

The constants of the search. `DEFAULT_MAX_NODES` (4096) is the default expansion budget a caller passes as `max_nodes`, so an unreachable goal on a full-size map fails fast instead of scanning every tile. `STRAIGHT_COST` (10) and `DIAGONAL_COST` (14) are the step costs the heuristic is measured in.

```agentica
import Pathfinding from "pkg/pathfinding-2d/pathfinding"

def main() -> Void
  puts(Pathfinding.DEFAULT_MAX_NODES)
  puts(Pathfinding.STRAIGHT_COST)
  puts(Pathfinding.DIAGONAL_COST)
end
```

```output
4096
10
14
```

### `Pathfinding.find_path(width: Int, height: Int, walkable: Fn[Int, Int, Bool], start: Point, goal: Point, max_nodes: Int) -> Optional[List[Point]]`

Finds a path from `start` to `goal` over a grid of `width` by `height` tiles, entering only tiles `walkable(x, y)` accepts, expanding at most `max_nodes` nodes. The result is the list of points to walk through, excluding the start and including the goal.

It is `none` when the start or the goal is outside the grid or not walkable, when no path exists, or when the budget runs out first. The endpoint checks come before the shortcut, so a blocked start equal to the goal is `none`, not `some([])`.

It is `some([])` when start == goal (walkable, in range). Every extraction counts against the budget, stale duplicates included, so a budget of 0 or less fails any search that is not already at the goal.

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

A blocked goal, a sealed-off goal, and a spent budget all read as `none`:

```agentica
import Pathfinding from "pkg/pathfinding-2d/pathfinding"

def main() -> Void
  sealed = ->(x: Int, _y: Int) { x != 2 }
  start = Pathfinding.Point(x: 0, y: 2)
  goal = Pathfinding.Point(x: 4, y: 2)
  puts(Pathfinding.find_path(5, 5, sealed, start, goal, 1000) == none)
  blocked_goal = Pathfinding.Point(x: 2, y: 2)
  puts(Pathfinding.find_path(5, 5, sealed, start, blocked_goal, 1000) == none)
  open = ->(_x: Int, _y: Int) { true }
  puts(Pathfinding.find_path(5, 5, open, start, goal, 0) == none)
  puts(Pathfinding.find_path(5, 5, open, start, start, 0) == some([]))
end
```

```output
true
true
true
true
```

The budget is a count of expansions, not of tiles visited. A goal a few steps away still needs a budget that reaches it:

```agentica
import Pathfinding from "pkg/pathfinding-2d/pathfinding"

def main() -> Void
  open = ->(_x: Int, _y: Int) { true }
  start = Pathfinding.Point(x: 0, y: 0)
  goal = Pathfinding.Point(x: 4, y: 4)
  found = Pathfinding.find_path(5, 5, open, start, goal, 1000)
  puts(found.unwrap_or([]).size)
  puts(Pathfinding.find_path(5, 5, open, start, goal, 1) == none)
end
```

```output
4
true
```
