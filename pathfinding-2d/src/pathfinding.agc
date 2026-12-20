## A* pathfinding over a grid, pure and bounded.
##
## Ported from `src/game/world/pathfinding.agc` of openmu-server, itself
## ported from OpenMU's `MUnique.OpenMU.Pathfinding` (`PathFinder` over a
## `FullGridNetwork` with 8 directions and a per-node cost grid). The
## terrain and its rules are gone: the caller gives the grid size and a
## `walkable(x, y)` callback, so a safezone, a monster grid or any other
## rule is the caller's to express in that callback.
##
## - 8-directional movement, neighbours generated in the packet
##   direction order 0..7 (north-west first, clockwise);
## - step costs 10 (straight) and 14 (diagonal), octile heuristic;
## - a tile is entered only when it is inside the grid and `walkable`
##   accepts it, endpoints included;
## - deterministic tie-breaking: the open list always extracts the node
##   with the smallest `(f, h, insertion sequence)`, and equal-cost
##   relaxations never replace an existing parent - the same inputs
##   always yield the same path;
## - a per-call expansion budget (`max_nodes`): once that many nodes
##   have been extracted without reaching the goal the search fails
##   (none) instead of running over the whole grid.
##
## The result is the list of points to walk through, excluding the
## start and including the goal; `some([])` when start == goal.

## The default expansion budget of one search, so an unreachable goal
## on a full-size map fails fast instead of scanning every tile.
DEFAULT_MAX_NODES = 4096

## The cost of a straight step.
STRAIGHT_COST = 10

## The cost of a diagonal step.
DIAGONAL_COST = 14

## One grid coordinate: column `x`, row `y`.
struct Point
  x: Int
  y: Int
end

## Finds a path from `start` to `goal` over a grid of `width` by
## `height` tiles, entering only tiles `walkable(x, y)` accepts,
## expanding at most `max_nodes` nodes. `none` when the start or the
## goal is outside the grid or not walkable (checked before the
## start == goal shortcut), when no path exists, or when the budget
## runs out first. The result excludes the start and includes the
## goal; `some([])` when start == goal.
def find_path(
  width: Int,
  height: Int,
  walkable: Fn[Int, Int, Bool],
  start: Point,
  goal: Point,
  max_nodes: Int,
) -> Optional[List[Point]]
  if (
    not enterable?(width, height, walkable, start.x, start.y) or
    not enterable?(width, height, walkable, goal.x, goal.y)
  )
    return none
  end

  return some([]) if start == goal

  goal_index = goal.y * width + goal.x
  g_score: Map[Int, Int] = {}
  came_from: Map[Int, Int] = {}
  closed: Map[Int, Bool] = {}
  open_list: List[OpenNode] = []
  start_index = start.y * width + start.x
  start_h = heuristic(start.x, start.y, goal.x, goal.y)
  g_score = g_score.put(start_index, 0)
  open_list = open_list.push(OpenNode(index: start_index, f: start_h, h: start_h, sequence: 0))
  sequence = 1
  expanded = 0

  while not open_list.empty?
    return none if expanded >= max_nodes

    # Every extraction counts against the budget, stale duplicates
    # included: the budget bounds the work of the call, not the number
    # of tiles settled.
    expanded = expanded + 1
    current = extract_best(open_list)
    open_list = take_without(open_list, current)
    if closed.get(current.index) != some(true)
      closed = closed.put(current.index, true)
      return some(reconstruct(came_from, width, goal_index)) if current.index == goal_index

      current_x = current.index % width
      current_y = current.index / width
      current_g = g_score.get(current.index).unwrap!
      for nibble in 0...8
        next_x = current_x + DIR_DELTA_X.at(nibble)
        next_y = current_y + DIR_DELTA_Y.at(nibble)
        if enterable?(width, height, walkable, next_x, next_y)
          next_index = next_y * width + next_x
          if closed.get(next_index) != some(true)
            step_cost = step_cost?(next_x - current_x, next_y - current_y)
            tentative = current_g + step_cost
            known = g_score.get(next_index)
            if known == none or known.unwrap! > tentative
              g_score = g_score.put(next_index, tentative)
              came_from = came_from.put(next_index, current.index)
              h = heuristic(next_x, next_y, goal.x, goal.y)
              open_list = open_list.push(OpenNode(index: next_index, f: tentative + h, h: h, sequence: sequence))
              sequence = sequence + 1
            end
          end
        end
      end
    end
  end

  none
end

private

# Neighbour generation order: north-west first, clockwise.
DIR_DELTA_X = [-1, 0, 1, 1, 1, 0, -1, -1]

DIR_DELTA_Y = [-1, -1, -1, 0, 1, 1, 1, 0]

## One open-list entry: the grid index, its f/h scores and the insertion
## sequence that makes extraction deterministic.
struct OpenNode
  index: Int
  f: Int
  h: Int
  sequence: Int
end

# Whether a tile may be entered by the search: inside the grid, and
# accepted by the caller's `walkable`.
def enterable?(width: Int, height: Int, walkable: Fn[Int, Int, Bool], x: Int, y: Int) -> Bool
  return false if x < 0 or y < 0 or x >= width or y >= height

  walkable.call(x, y)
end

# The cost of a step by its delta: diagonal when both axes move.
def step_cost?(dx: Int, dy: Int) -> Int
  return DIAGONAL_COST if dx != 0 and dy != 0

  STRAIGHT_COST
end

# The octile distance heuristic in the same cost units as the steps.
def heuristic(x: Int, y: Int, goal_x: Int, goal_y: Int) -> Int
  dx = (x - goal_x).abs
  dy = (y - goal_y).abs
  straight = dy
  diagonal = dx
  if dy > dx
    straight = dx
    diagonal = dy
  end

  (diagonal - straight) * STRAIGHT_COST + straight * DIAGONAL_COST
end

# The open-list winner: smallest f, then smallest h, then earliest inserted.
def extract_best(open_list: List[OpenNode]) -> OpenNode
  best = open_list.at(0)
  for candidate in open_list
    if better?(candidate, best)
      best = candidate
    end
  end

  best
end

# Whether `candidate` wins over `best` under the (f, h, sequence) order.
def better?(candidate: OpenNode, best: OpenNode) -> Bool
  return candidate.f < best.f if candidate.f != best.f

  return candidate.h < best.h if candidate.h != best.h

  candidate.sequence < best.sequence
end

# The open list without the winning entry (matched by index + sequence, so
# stale duplicates of one tile stay until they are extracted and skipped).
def take_without(open_list: List[OpenNode], winner: OpenNode) -> List[OpenNode]
  remaining: List[OpenNode] = []
  removed = false
  for candidate in open_list
    if candidate.index == winner.index and candidate.sequence == winner.sequence and not removed
      removed = true
    end

    if not removed or candidate.index != winner.index or candidate.sequence != winner.sequence
      remaining = remaining.push(candidate)
    end
  end

  remaining
end

# The path (excluding the start tile) from the came-from chain of the goal.
def reconstruct(came_from: Map[Int, Int], width: Int, goal_index: Int) -> List[Point]
  reversed: List[Point] = []
  index = goal_index
  while true
    reversed = reversed.push(Point(x: index % width, y: index / width))
    case came_from.get(index)
      none -> break
      some(previous) -> index = previous
    end
  end

  path: List[Point] = []
  position = reversed.size - 2
  while position >= 0
    path = path.push(reversed.at(position))
    position = position - 1
  end

  path
end
