# metrics

Counters, gauges and histograms that a program keeps in memory, and their text for Prometheus. A write with a handle
is one step in a shared table (two for a histogram, a few for `count_to`), so many tasks can write thousands of times a second; a page is
read without stopping them. Label values from outside cannot fill the memory. There is no HTTP server inside: serve
the text with `std/http` or your own server.

It needs Agentica 0.48.0 or later. Add it in a project with an `agentica.toml`:

```sh
agentica add metrics https://github.com/agentica-lang/packages --tag metrics-0.1.0 --subdir metrics
```

`agentica bench/cost.agc` measures a write and a page.

The docs, with the examples and the API: <https://www.agentica-lang.com/packages/metrics/>.
