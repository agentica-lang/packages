# stream

A bounded concurrent map over a list, like Elixir's `Task.async_stream`: `Stream.async_map` runs a function on each item in its own task, at most `max_concurrency` at a time, and gives the results as a lazy stream. Written in Agentica on `Task` and `Channel`, with no dependencies.

The released version (0.1.0) needs Agentica 0.41.0 or later, and the next release needs Agentica 0.42.0-beta.2 or later. Add it in a project with an `agentica.toml` (the tag is the one of the release):

```sh
agentica add stream https://github.com/agentica-lang/packages --tag stream-X.Y.Z --subdir stream
```

The docs, with the example and the API: <https://www.agentica-lang.com/packages/stream/>.
