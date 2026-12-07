---
title: Testing
description: How the amqp package is tested. It has no BDD specs; its tests are unit, integration and smoke tests written as agentica test files.
weight: 2
---

`amqp` is the one package that has no BDD: there is no `specs/` folder and no `.feature` file. The owner approved this exception for a protocol client, whose cases are bytes and timings that read better as unit tests than as scenarios. All its tests are `agentica test` files (`*_test.agc`) of three kinds.

- **Unit tests** of the pure code, in `test/`. They need no broker and no socket. They check each byte vector against the layout of the specification and its [errata](https://www.rabbitmq.com/amqp-0-9-1-errata), round trips, and every malformed input. This is the only tier of the codec release.
- **Integration tests** against a real RabbitMQ in Docker, in `it/` (a later part). The broker is a container on `127.0.0.1` with a random port, which the run starts and always removes, so it is hermetic as the other packages are. It runs in a workflow of its own, and `make test` never needs Docker.
- **A few smoke tests** against the same broker, in `it/smoke_test.agc` (a later part), which run first.

Run the unit tests from the repository root with `make test PACKAGES=amqp`.

The tests of the socket (`test/link_test.agc`) run against `test/broker.agc`, a broker written in Agentica for them. It listens on `127.0.0.1` with a port that the system picks, accepts one connection and plays a script: send these bytes or this method, send it one byte at a time, read a frame, wait, expect the client to close, close. The frames it reads are recorded, so a test checks exactly what the client sent. Its `connection.start` has the properties of RabbitMQ 4.2 written by hand, and a frame recorded from a real broker comes with the Docker tests. The `agentica test` harness fails a test that returns with a task still running, which is how these tests check that a close or a cancel leaves no task behind. Two things a broker on `127.0.0.1` cannot do are left to the Docker tests: a write that times out during the opening (its frames have under 4096 bytes, which the kernel buffers whatever the broker does) and a connect that times out on a host that drops packets (the test of the connect time uses a time of 0).

`test/connection_test.agc` runs `connect` and `close` against the same broker: the opening and the close, a close of the broker, a close that crosses it, a broker that does not answer, each way that the opening fails, what breaks the protocol (the broker is told with the reply code), a socket that ends, a slow reader of the notices, and the end of the task that connected. Each test waits until no task is left, so a leak fails it.

`test/beat_test.agc` runs the heartbeat against the same broker with an interval of 1 second, the least there is: an idle connection writes a heartbeat every half interval, a silent broker is dead after two intervals, any frame keeps the connection alive, a peer that sends one byte in each half interval stays alive (by design), a connection that is closing writes no heartbeat, a close of the broker that meets a due heartbeat is the notice that the owner gets, and with the heartbeat off a silent broker stays connected. It is a file of its own so that `make test` runs it beside the others, since its tests wait for seconds.
