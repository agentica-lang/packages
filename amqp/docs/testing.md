---
title: Testing
description: How the amqp package is tested. It has no BDD specs; its tests are unit, integration and smoke tests written as agentica test files.
weight: 2
---

`amqp` is the one package that has no BDD: there is no `specs/` folder and no `.feature` file. The owner approved this exception for a protocol client, whose cases are bytes and timings that read better as unit tests than as scenarios. All its tests are `agentica test` files (`*_test.agc`) of three kinds.

- **Unit tests** of the pure code, in `test/`. They need no broker and no socket. They check each byte vector against the layout of the specification and its [errata](https://www.rabbitmq.com/amqp-0-9-1-errata), round trips, and every malformed input. This is the only tier of the codec release.
- **Integration tests** against a real RabbitMQ in Docker, in `it/`. The broker is a container on `127.0.0.1` with a random port, which the run starts and always removes, so it is hermetic as the other packages are. It runs in a workflow of its own, and `make test` never needs Docker.
- **A few smoke tests** against the same broker, in `it/smoke_test.agc`, which run first: connect and close, a heartbeat that holds an idle connection open, a wrong password, and a channel that declares a queue and deletes it.

Run the unit tests from the repository root with `make test PACKAGES=amqp`.

## On a real RabbitMQ

`make -C amqp it` runs the smoke tests and then the other files of `it/`; `make -C amqp smoke` runs the smoke tests alone, and `make -C amqp test` runs the tests of `test/` with the count check and no Docker. They need Docker (an unreachable daemon is exit 2, not a skip), and the Agentica version of `AGENTICA_VERSION` (`tools/agentica-for.sh` finds it, as the root Makefile does). `it/run.sh` does the work:

1. It starts `rabbitmq:4.2.9-alpine`, pinned by the digest of its multi-arch index (`sha256:260a1a45e055e8481ca5665bc4468e94b094200f6a58f11e3be0839adf702011`, read from Docker Hub on 2026-12-07), with `-p 127.0.0.1::5672`, so Docker picks a free port and two runs never meet, and a user and a password of its own that it makes for the run (the `guest` user is refused from outside the container). The first run pulls the image.
2. It waits, up to a deadline of 90 seconds, until the port of the host answers the protocol header with a `connection.start` (a check that uses no client of ours) and the broker says its ports are up. A container that stops while it waits fails the run at once.
3. It runs `agentica test` on the files, with `AMQP_TEST_URL` set, 60 seconds for a test and one deadline of 600 seconds for all the files of the run together (`AMQP_IT_TIMEOUT` changes it).
4. It checks the count of what ran: no test failed, was skipped or was not executed, no file failed to load, the number that ran is the number of `def test_` in the files (so a run with no tests fails), and it is at least `MIN_FAST`, `MIN_SMOKE` or `MIN_IT` of `amqp/Makefile`. A change that adds tests raises these numbers, so a deleted test is noticed.
5. It removes the container and its volume when it ends, whatever the way: a failed test, the limit of time, Ctrl-C (exit 130) or a `TERM` (exit 143). When a run fails it prints the last lines of the log of the broker first. `AMQP_IT_KEEP=1` keeps the container for debugging (the script says its name), and `make -C amqp it-clean` removes the containers of runs that were killed with `KILL`.

A test that finds no `AMQP_TEST_URL` fails and says how to run it. There is no skip, since a skipped test is a green run that tested nothing. The tests of `it/` use names with a random suffix (`Env.unique`), so they can share a broker.

The files of `it/`:

- `smoke_test.agc`: the four smoke tests. The heartbeat test uses an interval of 1 second and stays idle for 3.5 seconds. A client that sends nothing is cut by RabbitMQ after about 3 seconds, so the test fails if the client does not send its heartbeats.
- `connection_test.agc`: a vhost that does not exist is `amqp.closed.connection` with the code 530, and `amqps://` is still `amqp.argument`.
- `channels_test.agc`: the calls of the channels on the real broker, each test with names of its own: a queue declared again, a queue named by the broker and a passive declare; a missing queue closes only its channel; other arguments for the same queue; an exclusive queue of another connection; exchanges, queues and bindings made and removed; what the broker answers to an unbind or a delete of what is not there; `if_empty` and `if_unused` on a queue with a message, and `purge`; an empty queue name; the default exchange and the `amq.` names; the arguments that #254 needs; `channel_max`; ten tasks on ten channels. A message gets into a queue through `raw.agc`, which publishes on a plain socket with the codec and the opening of the package, because these tests were written before `publish` existed; it stays until the slow tier of publishing (phase 6f) replaces it.
- `publish_test.agc`: `publish` and its confirms on the real broker, through `Amqp`: a message is read back (with the internal `Session.get`) with its properties and without the header that numbers a `mandatory` publish; a `mandatory` message to an exchange with no queue is `Returned` with 312, `NO_ROUTE` and the exchange and key it was published with, which shows that RabbitMQ gives back the `x-amqp-publish-number` header that joins a return to its publish; and `await_confirms` over a mix of acked and returned gives the map. The routing that changes between publishes and the alternate exchange are for the slow tier of phase 6f.
- `wire_test.agc`: what the broker does before the tune, read with the codec on a plain socket, for what the fast tier assumes. The `connection.start` is the one of `test/recorded.agc`, except the name of the cluster and the order of the mechanisms, which changes from run to run; a broker that is not told `authentication_failure_close` closes the socket after a wrong login; and a `start-ok` of exactly 4096 bytes, the least that the specification makes a peer read before the tune, is read and answered.

The frames of the fast tier come from this broker: `test/recorded.agc` holds the `connection.start`, `connection.tune`, `connection.open-ok` and two `connection.close` that `rabbitmq:4.2.9-alpine` sent, and the scripted broker of `test/broker.agc` plays that `connection.start`. When the image changes (a new 4.x minor, by hand), record them again: the first test of `it/wire_test.agc` fails to say so.

## What the real broker showed

The first run of these tests against RabbitMQ 4.2.9 checked the assumptions of the first parts. The broker agreed with them, and with these differences, which changed no code:

- The mechanisms of `connection.start` are `AMQPLAIN ANONYMOUS PLAIN` in a different order from one run to the next, so the client picks PLAIN from the list and not from its position.
- A login that is wrong is `connection.close` with the code 403 when the client sends the capability `authentication_failure_close`, which the client always does, and a socket that ends right after the `start-ok` when it does not.
- A vhost that does not exist is `connection.close` with the code 530 (`NOT_ALLOWED`), after the `open`.
- The limit of what RabbitMQ reads before the tune is not 4096 bytes but a payload of 8192 (a larger frame ends the socket, with `frame_too_large` in the broker log). The client keeps to 4096, which is what the specification makes a peer read.
- A table with a repeated key is accepted by the broker, which keeps both entries in the order sent, as the codec keeps the first.
- With a heartbeat of 1 second, the broker sends one every half second and ends a connection that sent nothing after about 3 seconds.

The channel tests (`it/channels_test.agc`) agreed with the fast tier and told what the broker answers where the docs had said nothing:

- An unbind of a binding, a queue or an exchange that is not there is `ok`; a delete of a queue that is not there is `ok` with 0, and a delete of an exchange that is not there is `ok` (also with `if_empty` alone and with `if_unused` alone). The docs did not say so before, and now they do.
- `delete_queue` with an empty name removes the last queue declared on the channel (the first of two stays); with none declared it is `amqp.closed.not_found` (404). The empty name in `bind` and `unbind` is not tested: a bind to a missing queue is a 404, but an unbind of one is `ok`, so only a publish could tell, and that waits for phase 6.
- The default exchange in `bind`, `unbind` and `delete_exchange`, a system exchange (`amq.direct`) in `delete_exchange`, and an `amq.` name in a declare of an exchange or a queue are `amqp.closed.access_refused` (403).
- `if_empty` on a queue with a message is 406 and the queue keeps its message; `if_unused` alone deletes it and returns 1 (no consumers), which is also what shows that the two flags are two different bits.
- The count of messages that `queue.declare-ok` gives may take a moment to show a message that came from another connection, so a test polls for it.
- The tests leave their queues and exchanges on the broker (their names are random). That is fine for the throwaway container of `run.sh` and not for a long-lived broker given in `AMQP_TEST_URL`.

The tests of the socket (`test/link_test.agc`) run against `test/broker.agc`, a broker written in Agentica for them. It listens on `127.0.0.1` with a port that the system picks, accepts one connection and plays a script: send these bytes or this method, send it one byte at a time, read a frame, wait, expect the client to close, close. The frames it reads are recorded, so a test checks exactly what the client sent. Its `connection.start` is the one recorded from RabbitMQ 4.2.9 (`test/recorded.agc`). The `agentica test` harness fails a test that returns with a task still running, which is how these tests check that a close or a cancel leaves no task behind. Two things a broker on `127.0.0.1` cannot do are not tested at all: a write that times out during the opening (its frames have under 4096 bytes, which the kernel buffers whatever the broker does) and a connect that times out on a host that drops packets (the test of the connect time uses a time of 0).

`test/connection_test.agc` runs `connect` and `close` against the same broker: the opening and the close, a close of the broker, a close that crosses it, a broker that does not answer, each way that the opening fails, what breaks the protocol (the broker is told with the reply code), a socket that ends, a slow reader of the notices, and the end of the task that connected. Each test waits until no task is left, so a leak fails it.

`test/beat_test.agc` runs the heartbeat against the same broker with an interval of 1 second, the least there is: an idle connection writes a heartbeat every half interval, a silent broker is dead after two intervals, any frame keeps the connection alive, a peer that sends one byte in each half interval stays alive (by design), a connection that is closing writes no heartbeat, a close of the broker that meets a due heartbeat is the notice that the owner gets, and with the heartbeat off a silent broker stays connected. It is a file of its own so that `make test` runs it beside the others, since its tests wait for seconds.
