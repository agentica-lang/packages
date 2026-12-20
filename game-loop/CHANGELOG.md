# Changelog

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/).

## [0.1.0] - 2026-12-20

- Add `game_loop`: a fixed-timestep game loop. The simulation advances in fixed steps however irregular the frames are, rendering interpolates with `alpha`, and a frame grants at most a bounded number of steps so a stall never spirals. Ported unchanged from `boards/games/game_loop.agc` of agentica-micro at 652d930. Needs Agentica 0.46.0.
