# Tests of `pkg/pathfinding-2d/pathfinding`: adapted from the A* tests of
# openmu-server (`test/pathfinding_test.agc`), with synthetic `walkable`
# closures instead of a terrain: a straight line, a detour around a
# wall, an unreachable enclosed goal, the per-call node budget,
# start == goal, blocked endpoints, and determinism (same inputs, same
# path). The monster safezone search of the original is expressed by
# the caller's `walkable`, so it has no row here.

import Pathfinding from "../src/pathfinding"

private

def must(name: String, good: Bool) -> Result[Void]
  return ok() if good

  error("FAIL #{name}")
end

def has_point(points: List[Pathfinding.Point], x: Int, y: Int) -> Bool
  for point in points
    return true if point.x == x and point.y == y
  end

  false
end

def open_grid() -> Fn[Int, Int, Bool] = ->(_x, _y) { true }

def blocked_grid(blocked: List[Pathfinding.Point]) -> Fn[Int, Int, Bool] = ->(x, y) { not has_point(blocked, x, y) }

def point(x: Int, y: Int) -> Pathfinding.Point = Pathfinding.Point(x: x, y: y)

def test_a_straight_line_walks_point_by_point() -> Result[Void]
  path = Pathfinding.find_path(5, 5, open_grid(), point(0, 2), point(4, 2), 100)
  try must("straight line", path == some([point(1, 2), point(2, 2), point(3, 2), point(4, 2)]))

  ok()
end

def test_a_wall_forces_a_detour_through_the_gap() -> Result[Void]
  blocked = [point(2, 0), point(2, 1), point(2, 2), point(2, 3)]
  walkable = blocked_grid(blocked)
  start = point(0, 2)
  goal = point(4, 2)
  found = Pathfinding.find_path(5, 5, walkable, start, goal, 1000)
  try must("detour around the wall is found", found != none)

  path = found.unwrap_or([])
  previous = start
  through_gap = false
  steps_ok = true
  for step in path
    if has_point(blocked, step.x, step.y)
      steps_ok = false
    end

    if (step.x - previous.x).abs > 1 or (step.y - previous.y).abs > 1
      steps_ok = false
    end

    if step == point(2, 4)
      through_gap = true
    end

    previous = step
  end

  try must("detour steps are walkable neighbours", steps_ok)
  try must("detour passes the wall gap at (2,4)", through_gap)
  try must("detour ends at the goal", path.at(path.size - 1) == goal)

  # Determinism: the same search answers the same path again.
  try must("detour is deterministic", Pathfinding.find_path(5, 5, walkable, start, goal, 1000) == found)

  ok()
end

def test_an_enclosed_goal_is_unreachable() -> Result[Void]
  blocked = [point(1, 1), point(2, 1), point(3, 1), point(1, 2), point(3, 2), point(1, 3), point(2, 3), point(3, 3)]

  try must(
    "enclosed goal unreachable",
    Pathfinding.find_path(5, 5, blocked_grid(blocked), point(0, 0), point(2, 2), 1000) == none,
  )

  ok()
end

def test_the_node_budget_bounds_the_search() -> Result[Void]
  try must("budget of 1 fails", Pathfinding.find_path(16, 16, open_grid(), point(0, 8), point(15, 8), 1) == none)
  try must(
    "sufficient budget finds the path",
    Pathfinding.find_path(16, 16, open_grid(), point(0, 8), point(15, 8), 1000) != none,
  )

  ok()
end

def test_degenerate_cases() -> Result[Void]
  try must(
    "start equals goal is the empty path",
    Pathfinding.find_path(5, 5, open_grid(), point(2, 2), point(2, 2), 10) == some([]),
  )

  blocked = blocked_grid([point(4, 2)])
  try must("blocked goal answers none", Pathfinding.find_path(5, 5, blocked, point(0, 2), point(4, 2), 100) == none)
  try must("blocked start answers none", Pathfinding.find_path(5, 5, blocked, point(4, 2), point(0, 2), 100) == none)
  try must(
    "blocked start equals goal answers none",
    Pathfinding.find_path(5, 5, blocked_grid([point(2, 2)]), point(2, 2), point(2, 2), 100) == none,
  )

  try must(
    "endpoint outside the grid answers none",
    Pathfinding.find_path(5, 5, open_grid(), point(0, 2), point(9, 2), 100) == none,
  )

  ok()
end
