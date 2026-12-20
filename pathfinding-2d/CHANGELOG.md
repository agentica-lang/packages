# Changelog

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/).

## [0.1.0] - 2026-12-20

- Add `pathfinding`: A* over a grid in pure Agentica, 8-directional with costs 10/14, an octile heuristic, deterministic `(f, h, sequence)` extraction with equal-cost parents never replaced, and a per-call node budget. The caller gives the grid size and a `walkable(x, y)` callback; the result excludes the start and includes the goal. Ported from `src/game/world/pathfinding.agc` of openmu-server, itself ported from OpenMU's `PathFinder` (`MUnique.OpenMU.Pathfinding`); the monster safezone mode is dropped, since the callback expresses it. Needs Agentica 0.46.0.
