# dock

A TCP server for Agentica: an accept loop, one task per client that runs your handler, and the clean-up when a client
ends or its handler crashes. The socket is closed once, whichever way the handler ends, and a client never makes the
server wait.

Needs Agentica 0.40.0 or later. Add it in a project with an `agentica.toml`:

```sh
agentica add dock https://github.com/agentica-lang/packages --tag dock-0.5.0 --subdir dock
```

The docs, with examples and the design: <https://www.agentica-lang.com/packages/dock/>.
