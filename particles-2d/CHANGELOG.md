# Changelog

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/).

## [0.1.0] - 2026-12-20

- Add `particles`: a fixed-size particle pool and emitters over plain data (position, velocity, age, size, color), with drag, gravity and a caller-given reproducible seed, so a run needs no clock or entropy. Ported unchanged from `boards/games/particles.agc` of agentica-micro at 652d930. Needs Agentica 0.46.0.
