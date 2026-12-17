---
title: amqp
description: An AMQP 0-9-1 client for RabbitMQ that connects, opens channels, declares exchanges and queues, publishes with confirms and consumes with acks.
category: Infrastructure
keywords: [amqp, rabbitmq, queue]
---

`amqp` is a client for [AMQP 0-9-1](https://www.rabbitmq.com/resources/specs/amqp0-9-1.xml), the protocol of RabbitMQ, written in Agentica. It is built in phases (packages#253); this is the first release, `amqp-0.1.0`, and the API may still change. **This release has no TLS**: an `amqps://` URL is refused by `connect` with `amqp.argument` before any socket is opened (the URL itself parses), so every connection is plain TCP; use it on a network you trust or behind a proxy that terminates TLS. TLS and client certificates are planned for a later release (packages#253). It connects to a broker, opens the connection (login, limits and heartbeat), tells the owner what the broker says about the connection, and closes it. It opens channels, declares, binds and deletes exchanges and queues on them, and publishes messages, with the confirms of the broker (`confirm_select`, `publish`, `await_confirm`, `await_confirms`); and takes messages: `consume` with the events of each consumer, `get`, `ack`, `nack`, `reject`, `cancel` and `qos`. It also has the parser of `amqp://` URLs. The codec of the wire (frames, field tables and the methods), the rules of the opening and of the heartbeat are internal: they are pure and return a `Result`, so bytes from the network that break the format give an error and never stop the program.

## Install

This version needs Agentica 0.42.0 or later. Add it in a project with an `agentica.toml`, with its prefixed tag and its folder as `--subdir`:

```sh
agentica add amqp https://github.com/agentica-lang/packages --tag amqp-0.1.0 --subdir amqp
```

That writes this line of `agentica.toml`, and the entry of `agentica.lock`:

```toml
[dependencies]
amqp = { git = "https://github.com/agentica-lang/packages", tag = "amqp-0.1.0", subdir = "amqp" }
```

## Errors

A failed call has one of these kinds. Test it with `e.is_a?("amqp.protocol")`, never by the message.

- `amqp.protocol`: the bytes of the broker break the format. A frame that is cut, over the `frame_max`, with an unknown type octet or a last octet that is not `0xCE`; a table with a length that points past the data, an unknown type letter, a key that is not UTF-8 or too many levels. `connect` returns it when this happens while the connection opens; for a connection that was open it is the error of its `Notice.Closed`, and the `cause` of the `amqp.closed.connection` that its calls get.
- `amqp.too_large`: a method, a content header or a table over the `frame_max` of the connection (the `arguments` of a declare, the headers of a message), found before anything is written.
- `amqp.argument`: a value that cannot be written or used: a key of a table (`arguments`, `headers`) over 255 bytes, a `Decimal` that does not fit, a table nested past 32 levels, a field of `Options` or of the URL outside its range (a `frame_max` outside 4096 to 4294967295 and not 0, a `channel_max` over 65535), and a URL that `parse_url` cannot read.
- `amqp.connect`: the socket could not be opened (the `cause` has the error of the system).
- `amqp.timeout`: the connection did not open in `connect_timeout_ms`, the broker did not answer `connection.close` in the time that `close` was given, it did not answer a call on a channel in `rpc_timeout_ms`, or a publish found no room in the connection in that time (nothing was queued) or its confirm did not come in the `timeout_ms` of `await_confirm`.
- `amqp.limit`: `open` found no free channel id: all of `channel_max` (at most 4096) are open; a channel has 10 000 publishes that wait for the broker; `await_confirm` is for a number whose outcome is gone; or `await_confirms` finds that outcomes were dropped unread.
- `amqp.auth`: the broker refused the login, which is reply code 403 while the connection opens. The same code 403 on a channel is `amqp.closed.access_refused`. It has the `code` too. The opening also gives it when the broker offers no PLAIN login or asks a challenge that PLAIN does not have, and when the broker closes the socket cleanly, between two frames, right after the login (RabbitMQ does it without `authentication_failure_close`).
- `amqp.closed`: the broker closed the connection or a channel (`connection.close` or `channel.close`). Test `e.is_a?("amqp.closed")` to catch all of them; the `code` of the error is the reply code. A connection that is lost with no word from the broker (the socket ends, a write fails, the broker is silent for two heartbeat intervals) is `amqp.closed.connection` with no `code`. The kind says more: `amqp.closed.connection` and `amqp.closed.channel` for any code (such as 320 or 530), and for a channel close `amqp.closed.access_refused` (403), `amqp.closed.not_found` (404), `amqp.closed.resource_locked` (405) and `amqp.closed.precondition_failed` (406). A call on a channel that is closed or closing, or whose connection ended, is `amqp.closed.channel` or `amqp.closed.connection`, and the error that closed it is the `cause` (for a connection that ended, its reply code is the `code` too).

A message never holds the bytes of a peer as they came: an unknown octet is shown as hex (`0xCF`), and a text of the broker (a reply text) as printable ASCII cut at 100 bytes, so the text is safe to log.

## Connecting

```agentica {mode="check"}
import Amqp from "pkg/amqp/amqp"

def main() -> Void
  options = Amqp.Options(heartbeat_s: 30, connection_name: some("worker"))
  connection = Amqp.connect("amqp://app:secret@localhost/", options).unwrap!
  case connection.notices.recv(60_000)
    ok(Amqp.Notice.Blocked(reason)) -> puts("blocked: #{reason}")
    ok(Amqp.Notice.Unblocked) -> puts("unblocked")
    ok(Amqp.Notice.Closed(e)) -> puts("lost: #{e.kind}")
    error(_) -> nil
  end

  _ = Amqp.close(connection)
end
```

### `connect(url, options = Options()) -> Result[Connection]`

Connects to the broker of an `amqp://` URL (`parse_url` says how it is read) and opens the connection: the PLAIN login, the vhost, and the limits and heartbeat agreed with the broker. The session sends the heartbeat (a frame when nothing was written for half of the agreed interval) and watches for the broker's: a broker that sends nothing for two intervals ends the connection, and the owner gets `Notice.Closed` with `amqp.closed.connection`. Only when both sides say 0 is the heartbeat off; a `heartbeat_s` of 0 takes the broker's number. A `heartbeat`, `channel_max`, `frame_max` or `connection_timeout` in the query of the URL replaces the same field of `Options`. Everything that can be found wrong before the socket is opened is `amqp.argument`: a URL for `amqps://` (TLS is phase 8: `connect` will choose it from the URL and open the socket with it, and until then the link only opens plain sockets), a NUL in the user or the password, a user and password over 2048 bytes together, a connection name over 255 bytes (the opening must fit the 4096 bytes that RabbitMQ reads before the tune), a vhost over 127 bytes, a limit or a timeout out of range (`connect_timeout_ms` and `write_timeout_ms` are 1 to 3600000). Then `amqp.connect` (the socket), `amqp.timeout` (the socket and the opening share `connect_timeout_ms`), `amqp.auth` (the login was refused: a `connection.close` with 403, or the socket closed cleanly, between two frames, right after the login, as a broker that does not tell why does; a reset or a cut frame is `amqp.closed.connection`) and `amqp.protocol` (the broker answers the protocol header with its own, sends HTTP text, or breaks the framing).

The connection belongs to the task that calls `connect`: its session is a child of that task, so when that task ends the connection ends, and everything it started with it. Call `connect` in `main` or in a task that lives as long as the connection.

A call that cannot be sent fails before any socket is opened, so this runs with no broker (a `connect` that reaches one, and a `close`, need a RabbitMQ, so their example above is only checked):

```agentica
import Amqp from "pkg/amqp/amqp"

def main() -> Void
  case Amqp.connect("amqps://mq.example.com/")
    ok(_) -> puts("connected")
    error(e) -> puts("#{e.kind}: #{e.message}")
  end
end
```

```output
amqp.argument: amqp: amqps:// needs TLS, which this version does not have
```

### `Options`

`heartbeat_s` (60), `frame_max` (131072), `channel_max` (2047), `connect_timeout_ms` (10000), `write_timeout_ms` (10000), `rpc_timeout_ms` (30000: the time that a call on a channel waits for the broker), `max_body` (536870912: the most bytes of message content that the client holds from the broker at any moment, in all its channels together; a content header that says more, or messages that together hold more, end the connection with the reply code 502, and a value outside 1 to 536870912 is `amqp.argument`) and `connection_name` (none: the name that the management page of RabbitMQ shows). For `channel_max` and `frame_max`, 0 means "no limit" and the broker's number is taken (and 16 MiB for `frame_max` when it offers 0 too: no frame is read over 16 MiB, so a hostile size does not make the client read gigabytes); a `frame_max` outside 4096 to 4294967295 is `amqp.argument`; for `heartbeat_s`, 0 takes the broker's value (off when it offers 0 too). A write that does not finish in `write_timeout_ms` ends the connection, so a broker that stops reading does not hold it for ever.

### `Connection`

`connection.notices` is a `Channel[Notice]`; read it with `connection.notices.recv(ms)` from any task. It holds the 16 newest notices that nobody read, so a reader that does not read never stops the connection, and the end is never lost. After the last notice the channel closes, also when the connection ends because the task that opened it ended.

### `Notice`

- `Blocked(reason)` and `Unblocked`: the broker blocked the connection (a memory or disk alarm) and lifted the block. The reason is the text of the broker as printable ASCII (anything else shown as `?`), cut at 100 bytes, so it is safe to log. While it is blocked the broker stops reading the publishes of the connection.
- `Closed(error)`: the connection ended without a call to `close`. The `error` is the reply code of a `connection.close` of the broker (`amqp.closed.connection` with its `code`, and the broker is answered with `close-ok`), `amqp.protocol` (the broker broke the protocol: the broker is told with a `connection.close` of the code, 501 for a bad frame, 502 for a method that cannot be read, 540 for a class or a method that is not known, 503 a method out of turn, 504 a frame of a channel that is not open, 505 a frame that is not expected), or `amqp.closed.connection` with no code (the socket ended, a write failed, or the broker was silent for two heartbeat intervals).

### `close(connection, timeout_ms = 5000) -> Result[Void]`

Sends `connection.close` and waits at most `timeout_ms` for the broker's `close-ok`; the session, the link and the writer are stopped after the answer, and `close` returns when they have ended, within `timeout_ms` (a task that has not ended by then is left to end by itself), so a program or a test that closes a connection has no task of it left running. A close of the caller that crosses a close of the broker is `ok`. A connection that is already closed (also one that ended by itself, or that ends while the call waits) is `ok`, so `close` is safe to call twice. A connection whose socket is gone at the moment of the call, so that the broker cannot be told, is `amqp.closed.connection`. When the broker does not answer in time the error is `amqp.timeout` for that call and the connection is closed all the same. Several tasks may call `close` at once: each waits for its own `timeout_ms` and gets its own answer, a short one never stops the connection for the others, and the connection waits for the longest of them. No `Closed` notice follows a `close`: the channel of the notices closes. A `timeout_ms` outside 1 to 3600000 is `amqp.argument`.

### The tasks of a connection

- The **session** is an actor that holds the state and decides what each event means. It does no I/O: it puts frames in the channel of the writer and answers its callers. It never waits for the broker. The channel of the writer holds two frames for each channel that can be open (a call and its close, at most 4096 channels) and 64 for the session itself (a heartbeat, a close, an answer to `channel.flow`), so the calls of many tasks wait for the writer without taking the room of the session; a frame of the session that does not fit means the writer is stuck, and a stuck writer ends the connection by the time of its write.
- The **link** task opens the socket, opens the connection with the pure rules above, then reads frames, decodes them and tells the session. A read has no time limit once the connection is open, because a read that times out closes the socket; the session watches the time with the heartbeat instead (with the heartbeat off nothing watches, and a broker that goes silent is not noticed). Every chunk that arrives is stamped, and the session reads the stamp, so a big frame that comes slowly is not silence. This is by design: any chunk is a sign of life, as any frame is, so a peer that sends one byte in each interval keeps the connection alive. Judging a peer that slow is for the caller, who can close the connection. What breaks the protocol (a frame-end that is not `0xCE`, a size over the `frame_max`, an unknown type octet, a method that cannot be decoded) ends the link with the reply code to tell the broker, 501, 502 or 540. The frames of the opening are read with a limit of 128 KiB, since the broker has not told its `frame_max` yet; the ones the client writes have 4096 bytes at most. A frame is read whole into memory, so the reader holds at most one frame, and none is over 16 MiB. A peer that sends one byte at a time makes a read for each byte; the reads of a frame are joined every 1024, so the list stays small (a 16 MiB frame in single bytes took about 1.6 GB of list items before this, 100 bytes for each byte). After the tune, a heartbeat before `open-ok` is skipped.
- The **writer** task is the only one that writes after the opening: it takes finished frames from its channel and writes them in order, in pieces of at most 1 MiB, so the frames of two commands never mix, each piece with `write_timeout_ms`: that is the time of each send of at most 1 MiB, not of a whole frame. The runtime closes the socket when a send times out, so what the broker sent that was not read yet is lost then. A write that fails for another reason only closes the channel of the writer: the socket stays open until the link has read to its end, so a `connection.close` that the broker sent just before it closed is not lost.
- The heartbeat is the deadline of the session: it runs when it is due, also while messages wait. Any frame that the session writes counts as a write, not only a heartbeat, so the heartbeat is half of the interval after the last frame of any kind. A heartbeat that does not fit in the channel of the writer is a writer that is stuck, and ends the connection; one that cannot be queued because the channel is closed is a writer that ended, and the link tells the end, so what the broker said just before it closed is not lost. A connection that is closing writes no heartbeat. A heartbeat goes after half of the negotiated interval with nothing written; the broker is dead after two intervals with nothing read. Any frame counts, not only a heartbeat frame.
- The link tells the end once (`Ended`, with the error, and a failed write is its cause when the end is a lost socket). The writer goes on after that until its channel is closed, so a last frame queued in answer still goes out; a writer that is not done a `write_timeout_ms` after the end is stopped, and its channel is closed when the link ends, also when it is cancelled.
- When the broker or the protocol ends the connection, the last frame (`close-ok`, or the `connection.close` that tells the broker what it broke) is sent before the socket closes.

## Channels, exchanges and queues

A channel is where the calls of a connection are made. Open one channel for each task that works with the broker at the same time: the broker answers the calls of a channel in order, so a second call on one channel waits behind the first (a call that waits is written when the one before it is answered). A task that uses a channel needs no lock, and tasks that use different channels never wait for each other.

```agentica {mode="check"}
import Amqp from "pkg/amqp/amqp"

def main() -> Void
  connection = Amqp.connect("amqp://app:secret@localhost/").unwrap!
  chan = Amqp.open(connection).unwrap!
  Amqp.declare_exchange(chan, "jobs", "direct", durable: true).unwrap!
  arguments = {"x-message-ttl": Amqp.Value.Int32(60_000), "x-queue-type": Amqp.Value.Text("quorum")}
  queue = Amqp.declare_queue(chan, "emails", durable: true, arguments: arguments).unwrap!
  puts("#{queue.messages} messages, #{queue.consumers} consumers")
  Amqp.bind(chan, "emails", "jobs", "email").unwrap!
  Amqp.unbind(chan, "emails", "jobs", "email").unwrap!
  puts("#{Amqp.delete_queue(chan, "emails", if_unused: true).unwrap!} messages deleted")
  _ = Amqp.close_channel(chan)
  _ = Amqp.close(connection)
end
```

### `open(connection) -> Result[Chan]`

Opens a channel with the lowest free id. When all of them are open (`channel_max`, or 4096 when that is more) it is `amqp.limit`. The id is free again when the channel is closed and the broker has answered, and a `Chan` that was closed never reaches the channel that gets its id: its calls are `amqp.closed.channel`. An `open` that is `amqp.timeout` because the broker never sent `open-ok` keeps its id until the connection ends (an `open-ok` that comes late closes the channel at once), so repeated timed-out opens against a broker that does not answer end in `amqp.limit`.

### `close_channel(chan) -> Result[Void]`

Sends `channel.close` and waits for `close-ok`. The calls that wait on the channel fail with `amqp.closed.channel`. A channel that is closed already (also by the broker) and a connection that is closed are `ok`.

### What a call can say

A call that the broker refuses is an error of the kind of its reply code: `amqp.closed.not_found` (404: a passive declare of something that does not exist), `amqp.closed.precondition_failed` (406: the same queue declared again with other arguments), `amqp.closed.resource_locked` (405: an exclusive queue of another connection) and `amqp.closed.access_refused` (403: the default exchange in `bind`, `unbind` and `delete_exchange`, a system exchange such as `amq.direct` in `delete_exchange`, and a name that starts with `amq.` in a declare). The broker closes the channel with it, and only that channel: its other calls fail with `amqp.closed.channel` (the error that closed it is the `cause`), and the connection and the other channels go on. A call that is not answered in `rpc_timeout_ms` is `amqp.timeout`; it stays in flight, so a call behind it waits for its late answer. A request that cannot be written (a name over 255 bytes, a frame over the `frame_max`) is `amqp.argument` or `amqp.too_large` and nothing is sent. A call that is waiting when the connection ends gets the error of its end: at once when the session holds it, and within half a second when it is still in the inbox of the session (a caller looks at the connection between slices of 500 ms).

The session takes its requests from an inbox of 1024 messages, which the link also writes to. A task that calls has one request in it and the session takes them in microseconds, so it fills only when more than a thousand tasks call at the same moment and the session does not drain it; a caller that cannot send in its time gets `amqp.timeout`, and a session that takes nothing from the link for 5 seconds ends the connection (`amqp.closed.connection`, "the session does not take frames").

### `declare_exchange(chan, name, kind, durable = false, auto_delete = false, arguments = {}, passive = false) -> Result[Void]`

Declares an exchange of the type `kind` (`direct`, `fanout`, `topic`, `headers`). Declaring it again with the same arguments is `ok`. With `passive` it only checks that it exists.

### `declare_queue(chan, name, durable = false, exclusive = false, auto_delete = false, arguments = {}, passive = false) -> Result[QueueState]`

Declares a queue and returns what the broker says of it: `QueueState(name, messages, consumers)`, the messages ready in it (not the ones that wait for an ack) and its consumers. With an empty `name` the broker names the queue and `name` of the result is the name (such a queue is usually `exclusive` and `auto_delete`). `arguments` holds the options of RabbitMQ: `x-message-ttl`, `x-dead-letter-exchange`, `x-dead-letter-routing-key`, `x-queue-type`. A `passive` declare, which needs a name, fails when the queue does not exist, and is how to read the counts of one that does.

### `purge(chan, queue) -> Result[Int]`

Removes the messages ready in a queue and returns how many (0 for an empty one).

### `bind(chan, queue, exchange, routing_key, arguments = {}) -> Result[Void]`

Binds a queue to an exchange: the messages that the exchange routes with the routing key go to the queue. For a `headers` exchange the `arguments` are what the headers are matched with. Binding again is `ok`. A queue or an exchange that does not exist is `amqp.closed.not_found` (404) and closes the channel. The default exchange (`""`) is refused: `amqp.closed.access_refused` (403), which closes the channel. A name or a routing key is at most 255 bytes (`amqp.argument` past that, with nothing sent).

### `unbind(chan, queue, exchange, routing_key, arguments = {}) -> Result[Void]`

Removes the binding made with the same queue, exchange, routing key and `arguments`. RabbitMQ 4.2.9 answers `ok` when there is no such binding, also when the queue or the exchange does not exist, and refuses the default exchange with 403.

### `delete_queue(chan, name, if_unused = false, if_empty = false) -> Result[Int]`

Deletes a queue and returns how many messages it had. With `if_unused` (the queue has no consumers) or `if_empty` (it has no messages) the broker refuses the delete when that is not so: `amqp.closed.precondition_failed` (406), which closes the channel. RabbitMQ 4.2.9 answers `ok` with 0 for a queue that is not there, with `if_empty` alone, with `if_unused` alone and with neither. An empty `name` is the last queue declared on the channel on RabbitMQ 4.2.9, and the delete removes that one; when none was declared on the channel it is `amqp.closed.not_found` (404).

### `delete_exchange(chan, name, if_unused = false) -> Result[Void]`

Deletes an exchange and the bindings that it has. With `if_unused` the broker refuses the delete while the exchange has bindings: `amqp.closed.precondition_failed` (406), which closes the channel. RabbitMQ 4.2.9 answers `ok` for an exchange that is not there (also with `if_unused`), and refuses the default exchange and a system exchange such as `amq.direct` with 403, which closes the channel.

### `Chan` and `QueueState`

`Chan` is a handle that can be shared by tasks: the state of the channel is the connection's. `QueueState(name: String, messages: Int, consumers: Int)`.

## Publishing

A message is published to an exchange with a routing key (the default exchange is the empty name, and its routing key is the name of a queue). A publish has no answer from the broker, so `publish` returns when the message is queued for the connection. To know that the broker has the message, put the channel in confirm mode: the broker then confirms each publish, and `publish` gives the number of the one that it just made.

```agentica {mode="check"}
import Amqp from "pkg/amqp/amqp"

def main() -> Void
  connection = Amqp.connect("amqp://app:secret@localhost/").unwrap!
  chan = Amqp.open(connection).unwrap!
  Amqp.confirm_select(chan).unwrap!
  message = Amqp.Message(body: "hello".bytes, content_type: some("text/plain"), persistent: true)
  number = Amqp.publish(chan, "jobs", "email", message, mandatory: true).unwrap!.unwrap!
  case Amqp.await_confirm(chan, number, 5_000)
    ok(Amqp.Outcome.Acked) -> puts("the broker has it")
    ok(Amqp.Outcome.Nacked) -> puts("the broker could not keep it")
    ok(Amqp.Outcome.Returned(returned)) -> puts("no queue took it: #{returned.code} #{returned.text}")
    error(e) -> puts("no confirm: #{e.kind}")
  end

  _ = Amqp.close(connection)
end
```

### `confirm_select(chan) -> Result[Void]`

Puts the channel in confirm mode (`confirm.select`), until it closes. A second call changes nothing. A `publish` that is made while the call waits for its answer waits for it too, so the numbers stay right.

### `publish(chan, exchange, routing_key, message, mandatory = false) -> Result[Optional[Int]]`

Publishes `message`. In confirm mode the result is `some(number)` (1, 2, 3, ... for the channel), and outside it `none`. `mandatory: true` asks the broker to return a message that no queue takes, instead of dropping it silently; it needs confirm mode (`amqp.argument` otherwise, with nothing sent), and the return is the `Returned` outcome of the number. A `mandatory` message carries its number in the header `x-amqp-publish-number`: consumers see it, and it counts toward `frame_max`. A message that its exchange cannot route but its alternate exchange can is routed there and is not returned. A publish to an exchange that is not there closes the channel with 404 (`amqp.closed.channel`), and the confirm of that number fails with it. The message goes out as one block, so the frames of another publish never come between its frames, also when many tasks publish.

A publish waits for room when the connection has 8 MiB or 256 messages that it has not written, asking again after 5, 10, 20, 40 and then every 50 ms. It is `amqp.timeout` after the `rpc_timeout_ms` of `Options` and that means that nothing was queued and no number was used, so it can be made again. A channel has at most 10 000 publishes that wait for the broker: the next is `amqp.limit` until the broker confirms some. These numbers are fixed: they are not in `Options`. A name over 255 bytes or a message that cannot be written (a header table bigger than a frame) is `amqp.argument` or `amqp.too_large` with nothing sent, a channel that is closed is `amqp.closed.channel`, and a connection that ended is `amqp.closed.connection`.

### `Message`

`Message(body: Bytes, content_type = none, persistent = false, headers = {}, correlation_id = none, reply_to = none, message_id = none, expiration_ms = none)`. `expiration_ms` is the time to live of the message in milliseconds (the property `expiration`, which the client sends as digits): a negative one, or one over 315360000000 (ten years of 365 days, the most that RabbitMQ 4.2.9 takes; an older RabbitMQ stopped at 4294967295), is `amqp.argument` and nothing is sent, since RabbitMQ closes the channel for an `expiration` that is not a number or is over its limit, which fails every confirm that waits on it. `persistent: true` is `delivery_mode` 2 (the broker writes it to disk when the queue is durable); `headers` is a table of `Value`s that is not sent when it has no entries. The other properties of the specification are not here yet. The client checks the 512 MiB cap of a body; a broker has its own limit on the size of a message and closes the channel for one over it, which is the error of that close.

### `await_confirm(chan, number, timeout_ms = 30000) -> Result[Outcome]`

What the broker said of the publish with `number`, waiting for it at most `timeout_ms` (30 seconds by default, since a confirm is not an RPC of the connection and does not take its `rpc_timeout_ms`; 1 to 3600000, else `amqp.argument`): `Acked` (the broker took it), `Nacked` (it could not) or `Returned(Return)` (`mandatory`, and no queue took it: `Return` has the `code` and the `text` that the broker gave, and the `exchange` and `routing_key` it was published with; the message is not kept, you have it). An outcome is read once.

`amqp.timeout` means that the confirm did not come yet: the number stays, and a wait that comes after the confirm gets it. If the channel closes, or the connection ends, every wait fails once with `amqp.closed.channel` or `amqp.closed.connection` (with the error that closed it as the `cause`), and a wait after that fails the same way: a confirm that was settled and not read is lost when the channel closes, so read them before closing it. A channel that is not in confirm mode, a number that was never published and one that was read already are `amqp.argument`.

Read as you go. The client keeps the outcome of the last 10 000 publishes of a channel: when 10 000 more have been made, the outcome of a number that nobody read is dropped, and waiting for it is `amqp.limit`. A publisher that never reads its confirms does not stall, but one that publishes more than 10 000 messages and then reads the first must read in between. A number that still waits for the broker can be waited for however old it is.

### `await_confirms(chan, timeout_ms = 30000) -> Result[Map[Int, Outcome]]`

The outcomes of every publish of the channel that has one to wait for or to read, as a map from the number to the outcome, lowest number first, waiting at most `timeout_ms` in all (30 seconds by default; 1 to 3600000, else `amqp.argument`). It is how a batch is flushed: publish a batch, then call it once, as long as the batch is under 10 000 publishes (the client keeps the outcomes of the last 10 000, see above). It is all or nothing: the call waits until every one of those numbers has its outcome, without reading any, and then reads them all in one step. `amqp.timeout` (the broker did not confirm them all in time) and a channel that closes or a connection that ends read nothing, so a later call gets them all (after a close, none: the outcomes are lost with the channel). Only a timeout or a close of the call reads nothing: a task that is cancelled from outside while it waits can lose the outcomes it was about to read. A number that another task reads, with `await_confirm`, before the last one settles is left out of the map and is no error; so two tasks that call `await_confirms` on one channel at once share the outcomes between them, and the one that is answered second may get fewer. A channel that is not in confirm mode is `amqp.argument`, and one with nothing to wait for gives an empty map.

If outcomes were dropped unread (more than 10 000 publishes came after them, the cap of the window), the map would lack them without a sign, so the call is `amqp.limit` instead, with the number of the dropped outcomes in its message, and reads nothing. The count is cleared when it is told, so the loss is told once and the next call gives the map of the outcomes that are kept; read the outcomes as you go to lose none. A wait for one number that was dropped is `amqp.limit` for that number, as above.

### `Outcome` and `Return`

`Outcome` is `Acked`, `Nacked` or `Returned(Return)`, and `Return(code, text, exchange, routing_key)` is what a `basic.return` said. Both are plain values to match on, and this runs with no broker:

```agentica
import Amqp from "pkg/amqp/amqp"

def describe(outcome: Amqp.Outcome) -> String
  case outcome
    Amqp.Outcome.Acked -> "acked"
    Amqp.Outcome.Nacked -> "nacked"
    Amqp.Outcome.Returned(returned) -> "returned #{returned.code} #{returned.text} from #{returned.routing_key}"
  end
end

def main() -> Void
  gone = Amqp.Return(code: 312, text: "NO_ROUTE", exchange: "jobs", routing_key: "email")
  for outcome in [Amqp.Outcome.Acked, Amqp.Outcome.Nacked, Amqp.Outcome.Returned(gone)]
    puts(describe(outcome))
  end

  message = Amqp.Message(body: "hi".bytes, persistent: true)
  puts("#{message.body.size} bytes, persistent #{message.persistent}")
end
```

```output
acked
nacked
returned 312 NO_ROUTE from email
2 bytes, persistent true
```

## Consuming

A consumer is a stream of messages from a queue. `consume` starts one and gives its `events`, a channel that the session fills and the caller reads with `recv(timeout_ms)`; each message waits for `ack`, `nack` or `reject` unless the consumer has `no_ack`.

```agentica
import Amqp from "pkg/amqp/amqp"

def handle(chan: Amqp.Chan, consumer: Amqp.Consumer) -> Result[Void]
  while true
    case try consumer.events.recv(30_000)
      Amqp.Event.Delivered(delivery) -> try Amqp.ack(chan, delivery)
      Amqp.Event.Cancelled(_) -> return ok()
      Amqp.Event.Ended(e) -> return error(e.message)
    end
  end

  ok()
end
```

### `consume(chan, queue, tag = "", exclusive = false, no_ack = false, on_end = OnEnd.Close, arguments = {}) -> Result[Consumer]`

Starts a consumer (`basic.consume`). `tag` names it (empty: the package makes `agentica.N`, which no other consumer of the channel has; a tag in use on the channel is `amqp.argument`). With `no_ack` the broker takes each message as delivered, and nothing can be acked or put back; without it (the default) each message waits for `ack`, `nack` or `reject`. The call is a call of the channel and has the `rpc_timeout_ms`: a consumer that starts after the caller left is cancelled and never delivers. `arguments` holds the `x-` arguments of RabbitMQ, a [field table](#field-tables): `x-priority`, or the `x-stream-offset` of a [stream](#streams). Arguments that cannot be written are `amqp.argument`, or `amqp.too_large` over the `frame_max`, and nothing is sent.

### `OnEnd`

`on_end` says what happens to the reader, the task that called `consume`, when the session ends with no word: a crash of the session, or a cancel of the task that opened the connection (which stops the session with no code of its own to run). `OnEnd.Close`, the default: the events get `Ended` after the messages that were in, which stay readable (see `Event`). `OnEnd.Link`: the events get `Ended` as with `Close` (for another task that reads them), and the reader is cancelled too (an await or a monitor of it sees a cancel, not a crash), so what was buffered is not delivered to it; a reader that must not outlive its connection uses it. The reader is cancelled in those two cases only: a `close` of the connection, a lost socket and a close of the channel are told to the events with their error (`Ended`) and cancel nobody, so a `Link` reader still has to read its events. The watching starts when `consume` returns, so a `consume` that fails (on a connection that is dead, for example) returns its error and cancels nobody; it ends with the reader, with the `cancel` of the consumer and with the end of the connection. `OnEnd.Link` is `amqp.argument` in `main`, which cannot be cancelled.

### `Consumer`, `Delivery` and `Event`

A `Consumer` has the `tag` and the `events`: `Delivered(Delivery)` for each message and then, once, its end: `Cancelled(tag)` when the broker cancelled the consumer (its queue was deleted, a node was lost; the package answers `cancel-ok`), or `Ended(error)` when its channel or its connection ended. A consumer that the caller cancelled just ends: its events close, with no end event. A `Delivery` has the `consumer_tag`, the `delivery_tag`, `redelivered`, the `exchange` and `routing_key` that the message came through, and the `message` (a `Message`, with the headers of the message and without the one that `publish` adds). `Ended` after a crash, or after a cancel of the task that opened the connection (with `OnEnd.Close`), is final and the events may stay open: stop reading at it.

The session never waits for a reader. The events hold the prefetch of the consumer and 2 more (see `qos`), so a reader that acks what it reads never fills them. A reader that does (it reads too slowly, or has `no_ack`, which the prefetch does not bound) is cancelled: what was in its events and the message that did not fit go back to their queue with `basic.reject` and `requeue` (a `no_ack` consumer loses them, since the broker took them as delivered), nothing stays unacked, and the events close with `amqp.limit`, which is all the reader gets. A reader that is done calls `cancel`: closing its events does not stop the consumer at once, the session cancels it at the next delivery that finds them closed and puts that message back (the same rule as for full events). A delivery that was read before the events closed with `amqp.limit` still has to be settled.

The rate of consuming falls as the channels grow: in the measurement of `it/bench_consume.agc` (9000 messages of 10 bytes, a consumer and a task on each channel) 1 channel reads about 12 700 messages per second and 100 channels about 4 200 (packages#462 tracks the cause).

### `qos(chan, prefetch_count, global = false) -> Result[Void]`

Sets the prefetch of the consumers that start on the channel from now on (`basic.qos`): at most `prefetch_count` messages that are not acked for each of them. Only a `qos` that is not `global` (the limit of the whole channel, which RabbitMQ deprecates) sets it, and it counts once the broker has answered: wait for `qos` before `consume`. A channel with no such answer gets 100 at its first `consume`. 0 is no limit, and then the events of a consumer hold 1000 messages. A count over 65535 is `amqp.argument`.

### `cancel(chan, consumer) -> Result[Void]`

Cancels a consumer (`basic.cancel`): the call ends at `cancel-ok`. What the broker had sent before it is in the events and can be acked; nothing comes after, and the events close. A consumer that is not one of the channel (the broker cancelled it, or it is being cancelled) is `amqp.argument`; one that the session cancelled for a reader that did not read is `ok` while its cancel is on its way.

### `ack(chan, delivery, multiple = false)`, `nack(chan, delivery, multiple = false, requeue = true)` and `reject(chan, delivery, requeue = true)`

`ack` confirms a delivery (`basic.ack`), or all those of the channel up to it with `multiple`. `reject` refuses one (`basic.reject`) and `nack` refuses one or, with `multiple`, all up to it (`basic.nack`); the message goes back to its queue unless `requeue` is false (then it is dead-lettered or dropped). A delivery is settled once, on its own channel of its own connection: a tag that does not wait for an ack (it was settled, its consumer has `no_ack`, or it never was delivered), a delivery of another channel, of a channel that was closed and opened again, or of another connection, is `amqp.argument` with nothing written, since the broker would close the channel with 406 for it, and the channel and its other consumers stay open. `nack` is a RabbitMQ extension: when the broker did not say in the capabilities of its `connection.start` that it has `basic.nack`, it is `amqp.argument` with nothing written and the tag still waiting (use `reject`). The calls ask for room like a publish: when the writer holds the items or bytes of the room (the broker is not reading, as in a blocked connection) the call is `amqp.limit` with nothing written and the tag still waiting, so it is asked again later.

### `get(chan, queue, no_ack = false) -> Result[Optional[Delivery]]`

One message of a queue (`basic.get`) as a `Delivery` with an empty consumer tag, or none when the queue is empty. Without `no_ack` (the default) it waits for `ack`, `nack` or `reject` on this channel, and the broker puts it back when the channel closes; with `no_ack` the broker takes it as delivered. The count of messages left that the `get-ok` carries is not returned. For a stream of messages, use `consume`. A `get` whose caller gave up (`amqp.timeout`) stays in flight, and the message that comes after is put back in its queue (`basic.reject` with `requeue`), or lost with `no_ack`, since the broker took it as delivered.

## Streams

A [stream](https://www.rabbitmq.com/docs/streams) is a durable queue declared with `x-queue-type: stream`. It keeps its messages after they are read, until its retention drops them, so a program can read it again. The argument `x-stream-offset` of `consume` says where to start: `Int64(n)` for the message with the offset `n`, `Text("first")`, `Text("last")` (the last chunk that the broker stored), `Text("next")`, or `Timestamp(seconds)`. Without it a consumer starts at `next`: it gets only the messages that come after it. Each delivery has its offset in the header `x-stream-offset`, as `Int64`.

This reads a stream from an offset:

```agentica {mode="check"}
import Amqp from "pkg/amqp/amqp"

def offset_of(delivery: Amqp.Delivery) -> Result[Int]
  case delivery.message.headers.get("x-stream-offset")
    some(Amqp.Value.Int64(offset)) -> ok(offset)
    _ -> error("the message has no offset")
  end
end

def read(chan: Amqp.Chan, from: Int) -> Result[Void]
  stream = {"x-queue-type": Amqp.Value.Text("stream")}
  _ = try Amqp.declare_queue(chan, "orders", durable: true, arguments: stream)
  try Amqp.qos(chan, 200)
  consumer = try Amqp.consume(chan, "orders", arguments: {"x-stream-offset": Amqp.Value.Int64(from)})
  while true
    case try consumer.events.recv(30_000)
      Amqp.Event.Delivered(delivery) ->
        puts("#{try offset_of(delivery)}: #{delivery.message.body.size} bytes")
        try Amqp.ack(chan, delivery)
      Amqp.Event.Cancelled(_) -> return ok()
      Amqp.Event.Ended(e) -> return error(e.message)
    end
  end

  ok()
end

def main() -> Void
  connection = Amqp.connect("amqp://app:secret@localhost/").unwrap!
  chan = Amqp.open(connection).unwrap!
  read(chan, 0).unwrap!
end
```

What RabbitMQ 4.2.9 does with a stream:

- An `ack` removes nothing: it only lets the broker send more, up to the prefetch. The broker keeps no place for the consumer, so keep the offset yourself: the one of the last message that you handled, plus 1.
- A stream needs a prefetch and acks by hand. The default prefetch of 100 is enough; a `qos` of 0 makes `consume` fail with `amqp.closed.precondition_failed` (406), which closes the channel. `no_ack`, and `get`, fail with the code 540 (`NOT_IMPLEMENTED`), which closes the **connection**: `amqp.closed.connection`.
- An offset that the retention has dropped is no error: the consumer starts at the first message that is left. Compare the offset of the first delivery with the one that you asked for to see it.
- An offset past the end is no error either: the consumer gets nothing until the stream reaches it.

## Field tables

A field table holds the arguments of a method and the headers of a message: names with values. The headers of a `Message` and the `arguments` of a declare or a bind are such tables, and `Value` is the type of their values.

### `Value`

One variant for each type letter of RabbitMQ, which are not all the letters of the specification (`s` is a signed 16-bit integer and `l` a signed 64-bit one; see the [errata](https://www.rabbitmq.com/amqp-0-9-1-errata)).

| Variant | Letter | Wire type |
|---|---|---|
| `Flag(Bool)` | `t` | boolean |
| `Int8(Int8)`, `UInt8(UInt8)` | `b`, `B` | 8-bit integer |
| `Int16(Int16)`, `UInt16(UInt16)` | `s`, `u` | 16-bit integer |
| `Int32(Int32)`, `UInt32(UInt32)` | `I`, `i` | 32-bit integer |
| `Int64(Int)` | `l` | signed 64-bit integer |
| `Float32(Float32)`, `Float64(Float)` | `f`, `d` | float |
| `Decimal(scale, value)` | `D` | `value` with `scale` places (0 to 255) and a 32-bit signed value: `Decimal(2, 1234)` is 12.34 |
| `Text(String)` | `S` | long string that is valid UTF-8 |
| `RawText(Bytes)` | `S` | long string that is not valid UTF-8 |
| `Binary(Bytes)` | `x` | byte array |
| `Timestamp(Int)` | `T` | seconds since the epoch, not negative |
| `List(List[Value])` | `A` | array |
| `Table(Map[String, Value])` | `F` | nested table |
| `Void` | `V` | no value |

A table keeps the order of its keys. A key is a short string of at most 255 bytes and must be valid UTF-8: a table with another key is an `amqp.protocol` error. A key that is repeated keeps its first place and its first value; a later part checks that against a real broker.

RabbitMQ keeps an `S` value as bytes, and other clients send bytes as `S`. So a value that is not valid UTF-8 is not an error: it reads as `RawText`, and both `Text` and `RawText` are written as `S`, so a table that is read and written again has the same bytes. A `Text` read from bytes that you wrote as `RawText` is the same bytes. A flag is true for any octet but 0, as RabbitMQ reads it. A NaN is written as the canonical NaN, not with the bits it had. Tables and arrays may nest to 32 levels, the first table being level 1.

## Methods and replies of the broker

The methods of the `connection` class (`start` to `close-ok`, and the RabbitMQ extensions `blocked` and `unblocked`) and of the `channel` class (`open`, `flow` and `close`), the `exchange` class (`declare` and `delete`), the `queue` class (`declare`, `bind`, `unbind`, `purge` and `delete`), the `basic` class (`qos`, `consume`, `cancel` in both directions, `deliver`, `publish`, `return`, `get`, `get-ok`, `get-empty`, `ack`, `reject` and `nack`) and the RabbitMQ `confirm` class (`select` and `select-ok`), each with its reply, are encoded and decoded in `src/protocol/methods.agc`, in the layout of [`amqp0-9-1.xml`](https://www.rabbitmq.com/resources/specs/amqp0-9-1.xml) and the [RabbitMQ codegen JSON](https://github.com/rabbitmq/rabbitmq-codegen). Consecutive `bit` fields share an octet, and the reserved fields are written empty and dropped when read. These functions are internal: the connection uses them, so they are not in `Amqp`. `Methods` and `Failure` can be imported but are not a stable API before 0.1.0. A payload that is cut, has bytes after the last argument, holds a string that is not UTF-8 (except the reply text of a close, see below) or has a length that points past the data is `amqp.protocol`; a value that does not fit its field is `amqp.argument`.

A delivery tag is 64 bits unsigned on the wire and an `Int` here: one over 2^63 - 1 is `amqp.protocol`. The `immediate` bit of `publish` and the no-wait bit of `confirm.select` are not kept (RabbitMQ does not support the first, and the client never sets the second).

`src/protocol/failure.agc` turns a `connection.close` or `channel.close` of the broker into an error: the kind is in the list above, the `code` is the reply code, and the message names the code and shows the reply text as printable ASCII. The reply text of a close that is not UTF-8 is read with replacement characters, so the close keeps its code and kind.

## The content of a message

`src/protocol/content.agc` is what follows `basic.publish`, `basic.return` and `basic.get-ok`: a content header frame (the class 60, a weight of 0, the size of the body and the properties) and the body frames. It is internal (`publish`, `get` and the consumers use it), and has no I/O. It writes the header with the fourteen properties of the `basic` class in the order of the specification, each one optional (a table of `headers` that is empty is not the same as none, so what is read is written back as it came), and cuts a body into frames of at most `frame_max - 8` bytes (a body of 0 bytes has none). It assembles a method, a header and the bodies into one command a frame at a time, so a header that says a body of 512 MiB costs nothing until the bytes come. A header that says more than 512 MiB, a header that is cut, one with the continuation bit of the flags or a flag that no property has, and a body size that is not an `Int` are `amqp.protocol`. A text property that is not UTF-8 reads with replacement characters (RabbitMQ does not check it, so a message from another publisher is still delivered), while writing one is strict; a header or a body out of turn, and a body that goes past the size the header said, are `amqp.protocol` with the reply code 505, which the connection tells the broker.

## The publisher confirms

`src/channels/confirms.agc` is the state of the confirms of one channel, as pure rules (its calls are in `Amqp`; the module is internal). After `confirm.select` each publish has the number after the last one, from 1. The broker answers a number with `basic.ack` or `basic.nack`, one number or all that are outstanding up to it (`multiple`: one that covers nothing is not an error). A message that `mandatory` could not route comes back in a `basic.return` before its ack, and the number settles as `Returned` when it is acked (a nack stays a nack). A return says where the message was published, not which number it has, and the same exchange and key can be routed one way for one number and another way for the next (a binding removed between them, a headers exchange), so the key cannot tell them apart. Instead every `mandatory` publish carries its number in the header `x-amqp-publish-number` (an `Int64` that `publish` adds to the properties it gives back, next to the headers of the caller, which stay; a publish that is not `mandatory` is not stamped), and the tracker joins a return to exactly the publish that its header names. The name belongs to this package: a value that the caller has under it (a message published again from a delivery, or one that came through a Shovel, a Federation or a dead-letter exchange) is replaced by the new number. Consumers of the message see that header too. The tracker needs the properties that follow `basic.return` (the content header), and takes the number from them; the wire part of the client, which comes later, is where the broker is seen to return the header. At most `limit` publishes wait for the broker (`amqp.limit` past that), and an outcome is kept for the last `limit` numbers: one that nobody reads (a publisher that never waits for its confirms) is dropped when the number `limit` after it is published, so it never fills the tracker, and a number is read once. A wait on a number that was never published, or whose outcome was read just now, is `amqp.argument`, and on one whose outcome is gone (it was published more than `limit` publishes ago and was read or dropped) is `amqp.limit`: a publisher that pipelines more than `limit` publishes must read its outcomes as it goes, since the last `limit` are kept. The tracker also counts the outcomes that it drops unread: a wait for all of them (`await_all`) is `amqp.limit` with that count, reads nothing, and clears the count, so the loss is told once. A number that still waits for the broker can be awaited however old it is. A caller that waits has a time: when it runs out the caller is told `amqp.timeout`, and the number stays, so the ack that comes late is taken and another wait reads it. When the channel ends every caller that waits is told with the error that ended it, once, and an outstanding number fails at its next wait.

A confirm for a number that is not outstanding (never published, or settled), an ack of the number 0, a tag past the last publish and a nack after an ack are `amqp.protocol` with the reply code 406, and a return that no unreturned `mandatory` publish waits for, with this exchange and key, whose header is missing, is not an `Int64` or names another number, is `amqp.protocol` with 503 and changes nothing. A `limit` under 1 or a first number under 1 is `amqp.argument`. The numbers go up to 2^63 - 1, and the channel that has used the last one is `amqp.limit`.

### The confirms in the session

`Client.confirm_select(chan)` is `confirm.select` as a call of the channel, and from its answer the channel has a tracker. `Client.publish` returns the number of the publish in confirm mode and none outside it; a `mandatory` publish outside confirm mode is `amqp.argument` with nothing sent, and 10 000 publishes of a channel that wait for the broker (the confirm limit) are `amqp.limit`. The number is given and the block queued in one step of the session, so two tasks that publish on one channel are numbered in the order the broker reads them. A publish that times out, whose caller gave up, or whose header no longer fits `frame_max` with its number in it (`amqp.too_large`) has used no number: the new state is kept only when the caller has been told, so the next publish has that number and the ack of the broker for it is for that message. A publish that is made while a `confirm.select` has no answer waits for it, as it waits for room, since the broker numbers what it reads after that call. Once the caller has been told its number the number is registered: a write that fails after that ends the connection and keeps the number, so the confirm is the error of the end (`amqp.closed.connection`), and a writer that has ended is seen before the number is given, with the same error.

`Client.await_confirm(chan, number, timeout_ms)` is the outcome of a number (`Acked`, `Nacked` or `Returned` with what the broker said; a number whose outcome is gone, read or dropped after 10 000 more publishes, is `amqp.limit`, so read as you go), for at most `timeout_ms` (the `rpc_timeout_ms` of the connection when none). The caller whose time is over gets `amqp.timeout` and the number stays: the ack that comes later is kept for the next wait, also when it arrives before the session looks for the callers whose time is over, since it looks first. That look is also made by a timer of the session, which frees the callers that nobody answers any more when no ack comes; it is not observable through behaviour (the caller has left, and an ack looks first anyway), only in memory, so it has no test.

### The confirms on a channel

`src/channels/channels.agc` gives each channel a tracker from the answer of its `confirm.select` (a second one changes nothing) until the channel closes. `Channels.publish` gives a publish its number, and the properties to publish with (the number in the header of a `mandatory` message); it is for the caller that writes the message in the same step, which drops the state when anything after it fails: a channel with no tracker gives no number and refuses a `mandatory` publish with `amqp.argument`, since a return could not be joined to it. While a `confirm.select` is in flight it gives nothing yet: the broker numbers what it reads after that call, so a message written then needs its number; the caller asks again. `Channels.await` is a caller that waits for a number until a time, and `Channels.expire` answers the ones whose time is over with `amqp.timeout`; an ack that comes after that time is kept for the next wait, because the channel looks for the callers whose time is over before it takes an ack. The `ack`, `nack` and `basic.return` of the broker are routed to the tracker of their channel; on a channel with no tracker they are `amqp.protocol` with 503, and on a channel that we are closing they are dropped, like any method of it. A `basic.return` keeps the reason (`Returned` has the code, text, exchange and routing key) and not the message: the caller has it.

A channel that closes (by us or by the broker) tells the callers that wait with `amqp.closed.channel` (the reply code of the broker as its cause), and a connection that ends tells them with the error of its end, once; a wait that comes after fails the same way, and the outcomes that were settled and not read are lost with the channel, so read them before closing.

The answer to a request is the one that its row of the table in `src/channels/channels.agc` names (`get-ok` and `get-empty` for a `basic.get`, `confirm.select-ok` for a `confirm.select`), not a name made from the request's. A `get-ok` or a `return` on a channel that we are closing is dropped with the connection open, so a broker can stream messages at a closing channel: the memory stays bounded only while the session takes what the link reads as fast as the link reads it (one message at a time, none kept), which it does until `deliver` has consumers.

## How a publish is written

`publish` of the session takes a `Publication` (exchange, routing key, `mandatory`) and a message (its properties and its body). The frames of the command (`basic.publish`, the content header and the body frames, each with at most `frame_max - 8` bytes of the body) are made in the task of the caller (the header again in the session for a `mandatory` message, which has its number in it) and go to the writer as one block, so the frames of another command never come between them, also when many tasks publish on many channels. A message that cannot be written (a header over `frame_max`, a name over 255 bytes) is `amqp.too_large` or `amqp.argument` and nothing is sent; a channel that is closed is `amqp.closed.channel`. A publish has no answer, so it does not wait behind a call that is in flight on the channel, and it returns when the block is queued for the writer, not when the broker has read it.

The writer holds at most 8 MiB of commands that it has not written, and at most 256 of them (a command bigger than the room goes alone, when nothing waits). The session keeps its own places in the queue of the writer (for a heartbeat, a close, an answer to `channel.flow` and the calls of the channels), so a producer of small messages cannot fill them: a publish that finds no room waits for it, asking again after 5, 10, 20, 40 and then every 50 ms, and is `amqp.timeout` when `rpc_timeout_ms` runs out. `amqp.timeout` from a publish means that nothing was queued: the session writes a message only for a caller that still waits for its answer, so the call can be made again without sending the message twice. The waiters are not served in order, so a very large message can time out under a steady load of small publishers: it goes only when nothing waits. The room counts what is queued for the writer, not the blocks that wait in the callers, and a publish holds about two copies of the body while it builds its block (the frames, and the block that joins them), so the memory of the client is bounded for the writer and not for the tasks that publish.

## Getting a message

`get` of the session (`Amqp.get`) is `basic.get` on a queue: a `Delivery` (as a consumer's, with an empty consumer tag) with what the broker says of the message (its `get-ok`: delivery tag, redelivered, exchange, routing key) and its properties and body, or none when the queue is empty (`get-empty`). The count of messages left that the `get-ok` carries is not returned. It is a call of the channel, so it waits behind the call in flight and has the `rpc_timeout_ms` of the connection. The properties come without the header `x-amqp-publish-number` that `publish` puts in a `mandatory` message when the confirms are on: the name belongs to the package, so it is taken out whoever set it (a message that came through a Shovel or a dead-letter exchange with one included), and a table that has nothing else left is none. `no_ack` is false by default: the message waits for `ack`, `nack` or `reject` of its delivery, on this channel of this connection (the same rule as a consumer's), and the broker puts it back in its queue when the channel closes; with `no_ack` true the broker takes it as delivered.

The link puts the message together (the pure rules are `src/protocol/assembly.agc`): `get-ok` (also `return` and `publish`, the methods that a message follows) waits for its content header and its bodies, one frame at a time, for each channel. A heartbeat on channel 0 may come anywhere in between and is not part of it. A header or a body with no method before it, a method or a second header in the middle, a body past the size that the header said, and more than 16 bodies with no bytes after one header (a peer could send them for ever) end the connection with the reply code 505; a header over `max_body` is 502. The size that a header says costs nothing until the bytes come, and `max_body` bounds the content that the link holds for the broker while it puts messages together, per connection: the memory of the partial messages of all channels together never passes it (past it the connection ends with 502, as for a header over it), and a message that is whole gives its memory back. A body frame that waits counts as its payload or 64 bytes, whichever is more, since a frame that waits holds a list item besides its bytes: so frames of one byte cannot hold more than the limit, and the number of frames is bounded too (the message is still whole at the size its header said). The frame that completes a message counts its payload only, because the parts are joined at once and given back: a message within `max_body` is never refused for the shape of its frames. It counts the messages that are being assembled, not the ones already given to the session, which ends the connection at the first one that no call asked for. While a message is made whole its body is in the parts and in the whole, so a message holds about twice its size for a moment. Two refusals come where a message begins, before any byte of it is held: a `basic.publish` from the broker (only a client sends one) is 503, and a message on a channel above the limit of the connection (it cannot be open) is 504. A `get-ok` or a `return` on a channel that is not open, or that no call asked for, is held (within `max_body`) until it is whole, and is then `amqp.protocol` with 503 or 504, as the other methods that have no place.

A `get` whose caller gave up (`amqp.timeout`) stays in flight, as every call, so the `get-ok` that comes late is the answer to it and goes to nobody: the next `get` waits behind it and gets its own message. The late message is not kept for the next `get` and not given to another caller: it is put back in its queue (`basic.reject` with `requeue`, written before the next `get`), so a time for `get` that is too short loses nothing, except with `no_ack` true, where the broker took it as delivered and it is lost. The test against RabbitMQ (`it/consume_test.agc`) shows it: a `get` with a `rpc_timeout_ms` of 1 times out, and a passive declare shows `messages: 1`.

## The opening of a connection

`src/connection/handshake.agc` is the client side of `connection.start` to `open-ok` as a state machine with no I/O: `step(state, method)` gives the next state and the methods to send. The login is PLAIN (`\0user\0password`). The `start-ok` carries the product, the version, the platform, the optional `connection_name` and the capabilities `publisher_confirms`, `consumer_cancel_notify`, `connection.blocked`, `authentication_failure_close` and `basic.nack`. The limits are negotiated as the specification and RabbitMQ say:

- `channel_max` and `frame_max`: 0 means "no limit", so a number beats 0 and the smaller number wins. If both sides say 0 the limit is 65535 channels and `MAX_AGREED_FRAME_MAX` (16 MiB). That is also the most that a `frame_max` can be, whatever the broker offers or the config asks, because every frame is read into memory whole and a broker must not be able to make the client read gigabytes. A `frame_max` under 4096 from the broker is `amqp.protocol`.
- the heartbeat: if either side gives 0, the greater value wins, else the smaller one. Both 0 is off, so a `heartbeat_s` of 0 in the config takes the broker's value.

A `connection.close` at any step is the error of its reply code, and a method out of turn is `amqp.protocol`.

## The heartbeat

`src/connection/heartbeat.agc` says what to do at a time: `step(state, now_ms)` is `Send` (nothing was written for half of the negotiated timeout), `Dead` (nothing at all was read for two timeouts), `Wait(ms)` or `Off` (a heartbeat of 0). Any frame counts, not only a heartbeat frame: the caller tells the state with `sent` and `received`. The clock is an argument, so no function here reads the time or sleeps; pass `now_ms` from a monotonic clock, not the wall clock, which can be set back.

`src/connection/lifecycle.agc` holds the phases of a connection as pure rules: opening, open, closing (a `connection.close` of ours is sent) and draining (the last frame is queued and the socket closes after it). The session gives it what the link said (`react` answers with a move: stay, start, hand the frame to the session, lose the connection, tell the broker of a protocol error, finish a close, answer a close of the broker that crosses ours), a call to `close` (`close`: begin, join the one in flight with the latest deadline, or answer at once), the clock (`overdue`, `deadline_ms`) and the end (`conclude`: who is told, the call to `connect`, the owner, or the callers of `close`), and does what comes back: the frames are written, the callers answered and the tasks stopped. It is generic in what the session keeps while open and in how it answers a caller of `close`, so it knows no actor and no channel.

## The channels

`src/channels/channels.agc` is the rules of the channels with no I/O and no clock: `open`, `call`, `close`, `on_method` and `fail_all` take the state and the time and give the next state, the frames to write and the answers to give. The connection (the next part) does the writing and the answering. These functions are internal.

`src/channels/consumers.agc` keeps the consumers of a channel and the delivery tags that wait for an ack. `consume` and `cancel` are calls of the channel (`qos` too: its answer is `qos-ok`); a `basic.deliver` for a started consumer comes out of the channel with its message, and one for a tag that is not a consumer is `amqp.protocol` with 503. A cancel of the broker ends the consumer and is answered with `cancel-ok` unless it says `nowait`. After our `basic.cancel` is written, what the broker had already sent for the consumer is still delivered, and can be acked, until `cancel-ok`; nothing comes after it. A `consume-ok` that comes after the wait of its `consume` is over tells the caller `amqp.timeout`, and one that the caller did not take (it is gone) leaves nobody to tell; in both the consumer is cancelled, and what the broker sends for it until `cancel-ok` is held and put back in its queue (`basic.reject` with `requeue`) when `cancel-ok` comes, or lost when the consumer has `no_ack`, since the broker took it as delivered. Held tags count against the prefetch until `cancel-ok`, and an `ack` or `nack` of all up to a tag is written as one per tag that waits when it would cover a held tag. A consumer ends with a reason: we cancelled it, the broker did, or its channel or connection ended with an error. A `get-ok` that comes after the wait of its `get` is over tells the caller `amqp.timeout`, and one that the caller did not take is not told to anybody; in both the message is put back with `basic.reject` and `requeue`, or lost when the get has `no_ack`. A tag is settled once: `acknowledge` writes the `ack`, `nack` or `reject` of a tag that waits, and any other is `amqp.argument`. These functions are internal until `consume` is exported.

The session gives a consumer its messages through `src/session/sinks.agc`: The session makes the events of a consumer when the broker answers `consume-ok` (a channel that holds the prefetch that the broker applies to it by then, the answered `qos` of its channel or 100, and 2 more) and gives them to `Client.consume`; it writes to them with no wait, so a reader never holds the session. A reader that is done calls `cancel`: closing its events does not stop the consumer at once, the session cancels it at the next delivery that finds them closed and puts that message back (the same rule as for full events). A delivery that was read before the events closed with `amqp.limit` still has to be settled. A consumer reads `Delivered` events, and then its end, once: `Cancelled` when the broker cancelled it, `Ended` with the error when its channel or its connection ended, and nothing when the caller cancelled it; the events close after the end. The prefetch of a consumer is the one that the broker answered for the `qos` of its channel (not `global`, which limits the whole channel and sets nothing for a consumer); a channel with no such answer gets `basic.qos` with a prefetch of 100 before its first consumer (once, not again for a consume that is tried again), and a `qos` that is not answered counts for nothing, so wait for it before `consume`. A `qos` with `global` that was answered raises that size, since RabbitMQ 4.3 and later apply a global count to each consumer. A reader that leaves the events full (a consumer with `no_ack`, which the prefetch does not bound, or one that does not read) is cancelled: what was in its events and the message that did not fit go back to their queue with `basic.reject` and `requeue` (a `no_ack` consumer loses them), nothing stays unacked, and the events close with `amqp.limit`, which is all the reader gets; its `cancel` is then `ok` while the cancel of the session is on its way. A consumer whose caller left before `consume-ok` is cancelled and nothing is delivered to it.

When the session ends with no word (a crash, or a cancel of the task that opened the connection) the events of a consumer with `OnEnd.Close` get an `Ended` event with `amqp.closed.connection` after the messages that were in, which stay readable. The session asks the runtime for it with a monitor of its own task, removed when the consumer is over, so no task is kept for it. `Ended` is final and the events may stay open, so a reader stops at it; acking those messages fails, and the broker puts back what was not acked when a connection is lost (a `no_ack` message is not lost, since it was readable).

With `OnEnd.Link` a second monitor of the session task (a `TaskRef`: a crash of the session is not counted as observed by it, so the run still reports it) tells a watcher task as well as the events. `src/session/watch.agc` starts the watcher in `Client.consume` after the `consume-ok` reached the caller; it monitors the reader and waits for a signal: `SessionEnded` cancels the reader, and `ReaderEnded`, or the signal closing (the session closes it when the consumer is over: a `cancel`, a close of the channel, the end of the connection), ends the watcher. A consumer that ends at once closes the signal before the watcher starts, which then ends at its first read. No task is left after the consumer, the reader or the connection is over (the tests count them).

`Client.ack`, `nack` and `reject` write the frame, and a tag that does not wait for an ack is `amqp.argument` with nothing written; so is a delivery that is not from this channel of this connection: another channel, a channel that was closed and opened again with the same id, or a channel of another connection (a `Delivery` knows the connection, the id and the serial of its channel). `nack` is a RabbitMQ extension: when the broker did not say in the capabilities of its `connection.start` that it has `basic.nack`, it is `amqp.argument` with nothing written and the tag still waiting (use `reject`). They ask for room like a publish: when the writer holds the items or bytes of the room (the broker is not reading, as in a blocked connection) the call is `amqp.limit` with nothing written and the tag still waiting, so it is asked again later. The frames that one step of the session writes (a cancel with the rejects that put messages back, the default `qos`) go as one item of the writer.

- The ids: the lowest free id, up to the limit. An id is free again when its channel is closed (after `close-ok`, or after the close of the broker is answered). A channel has a serial that is never used again, so a handle that is kept after a close cannot reach the channel that gets the same id.
- The calls: a channel has one call in flight, since the broker answers the calls of a channel in order, and the others wait behind it. A call that nobody waits for any more stays in flight, so its late answer is taken, and the waiting calls that nobody waits for are dropped. A call has a `deadline`: the caller stops waiting then, and a call that still waits behind another one at that time is dropped; the session derives the caller's wait limit and the `deadline` from one value, so they never differ.
- A `channel.close` of the broker fails the call in flight with the error of its reply code and the ones behind it with `amqp.closed.channel`, with that error as the `cause`; it is answered with `close-ok`. A close of ours drops what the broker answers until `close-ok`, or until its own close, which crosses ours and is answered. A second close on a channel that is closing is answered at once with `close-ok`, though the id is not free until the first one is done. `channel.flow` is answered with `flow-ok`.
- A method that has no place (an answer to nothing, the wrong answer, a method on a channel that is not open) is `amqp.protocol` with the reply code to tell the broker, 503 or 504. No free id is `amqp.limit`.
- The end of the connection answers every caller that waits with the error of the end.

## URLs

### `parse_url(text) -> Result[Url]`

The parts of an `amqp://` or `amqps://` URL, as the [RabbitMQ URI specification](https://www.rabbitmq.com/docs/uri-spec) says: `amqp://user:password@host:port/vhost?heartbeat=30`. `amqps` is TLS and has the default port 5671; `amqp` has 5672. `parse_url` reads an `amqps://` URL, but this release has no TLS, so `connect` refuses it (`amqp.argument`). A part that is left out has its default: host `localhost`, user and password `guest`, vhost `/`. A user with no password has an empty password. An empty path (`host/`) is the vhost `/` too: the specification gives it the empty vhost, but a connection cannot open that, so `parse_url` keeps the result usable. The vhost is one segment, so `/` is written `%2F`. The user, password, host and vhost are percent-decoded and must be UTF-8. An IPv6 host is written in brackets and kept without them; it is checked only for its characters (hexadecimal digits, `:` and `.`), not as an address. A password may hold a bare `@` before the host.

The query may have `heartbeat` (seconds), `channel_max`, `frame_max` and `connection_timeout` (milliseconds), each at most once and a number. Their range is checked when the connection opens.

A text with no `amqp://` or `amqps://`, a fragment, a port outside 1 to 65535, a bad `%`, an unknown option and a URL over 2048 bytes are `amqp.argument`. The message names the part that is wrong and never shows the text, because the URL has a password.

```agentica
import Amqp from "pkg/amqp/amqp"

def main() -> Void
  url = Amqp.parse_url("amqps://app:p%40ss@mq.example.com/%2Fprod?heartbeat=30").unwrap!
  puts("#{url.user} #{url.host} #{url.port} #{url.vhost} #{url.tls} #{url.heartbeat_s}")
end
```

```output
app mq.example.com 5671 /prod true some(30)
```

```agentica
import Amqp from "pkg/amqp/amqp"

def main() -> Void
  case Amqp.parse_url("amqp://app:secret@mq.example.com:70000")
    ok(url) -> puts(url.port)
    error(e) -> puts("#{e.kind}: #{e.message}")
  end
end
```

```output
amqp.argument: amqp: the port 70000 is not in 1 to 65535
```

### `Url`

The fields are `tls`, `host`, `port`, `user`, `password`, `vhost` and the options `heartbeat_s`, `channel_max`, `frame_max` and `connect_timeout_ms`, which are `Optional[Int]`. A `Url` holds the password: do not print it.
