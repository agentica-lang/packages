# Changelog

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/).

## [0.1.0] - 2026-12-23

Needs Agentica 0.48.0.

### Added

- Counters, gauges and histograms with fixed limits, alone (`Metrics.counter`, `gauge`, `histogram`) or with labels (`counters`, `gauges`, `histograms`, and `series` for the handle of one set of values). Names, labels and limits are checked when the metric is made.
- Writes that never fail or wait for a reader: `count`, `count_to`, `set`, `add`, `observe`, and `count_float`, `set_float`, `observe_float` for a Float. Numbers are kept as integers, in parts of the unit (`per_unit`), so the sums of many tasks are exact.
- `Metrics.text`: the page in the Prometheus text format 0.0.4, with functions that run first to set what is only read for the page, and `Metrics.CONTENT_TYPE`.
- A limit on the series of each metric (`max_series`, 1,000): past it the values share the series `other`. `metrics_problems_total` counts those, and the writes that were refused.
- `Metrics.process`: the start of the process, its heap, its collections and its tasks.
