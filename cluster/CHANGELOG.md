# Changelog

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/).

## [0.6.0] - 2026-12-09

- A `send` or `group_send` whose task is cancelled in the middle of a frame leaves no half frame on the link: the runtime finishes the write. A test checks it now, and `protocol.md` says so.
- Add `Cluster.frame_overhead(mailbox)`: the most bytes that a mail frame adds to a body against `max_frame_bytes` (25 for `raft`), so a caller can size its messages.
- Two nodes tell each other their `max_frame_bytes` in the handshake (a new `max_frame_bytes` field of `hello` and `welcome`, which an older node skips), and each writes no frame over the smaller one: `send` and `group_send` fail with `cluster.too_large` for that peer and the link stays, and a `groups` or `members` frame over it is not written (counted in `dropped`). Before, the receiver closed the whole link, and the reconnects did it again. A node before 0.6.0 says no limit and is written up to the node's own, as before. `send` now looks up the peer before it checks the size, so a body over the limit for a peer that is not connected is `cluster.not_connected`, not `cluster.too_large`.
- **Breaking:** needs Agentica 0.42.0. No behaviour change.
- **Breaking:** `Cluster.watch` gives the id of the watch (`Result[Int]`, was `Result[Void]`), and a new watch first hears a `NodeUp` for each connected peer, in order of name, so it misses no peer whenever it starts. A watcher that started after its peers linked now hears a `NodeUp` for each of them.
- Add `Cluster.unwatch(node, id)`: the watch ends, and its address hears no more events, so a stopped watcher is no longer counted in `dropped` and a second start does not double the events.
- Add `Cluster.unregister(node, name)`: the mailbox goes, and out of each group that it is in (the peers are told); a message for it is then dropped and counted, as for a name that was never registered.

## [0.5.0] - 2026-12-08

- **Breaking:** needs Agentica 0.42.0-beta.2, where an actor message carries an `Actor.Reply[R]` and not a `Channel[R]`.

## [0.4.0] - 2026-12-02

- Fix: a `groups` frame that the reader of a replaced link still held could be taken for the new link, so a node that restarted with the same name kept the memberships of its last run until it changed its groups often enough. Only the kept link of a peer speaks for its groups and its address now.
- A node that joined through `Cluster.join` dials the seed and the members it linked to again when their links end, with the same waits as the peers of its list, until they leave, another node answers there, or 20 dials in a row fail; so two nodes that met through a join link again after a network cut.
- The groups of a peer are known at its `node_up`: right after the handshake each node writes its groups (or a `pong` when it is in none) and a `ping`, and a node keeps a link only after the first frame of the peer, so a `group_send` right after `node_up` reaches the new peer. No new frame kind; a node of 0.3.0 is kept at its first frame, at the latest its answer to that `ping`.
- Add `Cluster.new` and `Cluster.listen`: `new` makes a node that takes its port but accepts and dials nothing until `listen`, so a program can `watch` and `register` before any peer links (`start` is `new` and then `listen`).
- Add `examples/kv/kv.agc`, a distributed key-value store: commands on stdin and an HTTP API, writes sent to the group of the stores, the keys handed to a node that joins or comes back, and the last writer wins. It uses `Cluster.new` and `listen`, `group_send`, and the redial of joined members: a node tries its join until the seed answers, and then joins no more.

## [0.3.0] - 2026-11-30

- **Breaking:** needs Agentica 0.40.0. `cluster.agc` moved to `src/`, because Agentica 0.40 resolves `pkg/cluster/cluster` only inside `src/` of a package that has one; the import does not change.

## [0.2.0] - 2026-11-30

- `examples/node.agc` can join through a member (`JOIN`, `ADVERTISE`) and leave when its time is up (`LEAVE=1`).
- Add `Cluster.join(node, seed)` and `Options.advertise`: a node joins through one member, which hands it the members and the address that each advertises, and dials them. Three new frame kinds (`address`, `ask_members`, `members`, 65 to 67) that a node of 0.1.0 skips; a join through such a seed fails with `cluster.closed`. `timeout_ms` bounds the ask and the dials.
- **Breaking:** add `Cluster.leave` and `Event.NodeLeft`: a node that leaves tells its peers, which drop it as left (not down) and do not dial it for `Options.left_ms` (60 s). Code that matches every `Event` needs a case for `NodeLeft`, so this ships as 0.2.0.
- Add `Cluster.group_send`: a message to each member of a group, with the number of members whose message was written to the link (not a proof that the mailbox took it).
- Add process groups: `Cluster.group_join`, `group_leave` and `group_members` (a member is a node and a mailbox). The nodes tell each other their memberships with a new frame kind (`groups`, 64), which a node of 0.1.0 skips; the memberships of a peer end with its link.
- A node that finds its own address by discovery leaves it alone for 10 lookups, and `Cluster.refused` no longer counts a node that dials itself.
- Add `examples/docker-compose.discover.yml`: replicas that find each other by the name of their service.
- Add discovery by DNS: `Options.discover` is a `host:port` whose host is a name with the addresses of the nodes, looked up at start and every `discover_ms` (10 s by default), and each address that the node is not linked with is dialed.

## [0.1.0] - 2026-11-27

Needs Agentica 0.39.1.

- Add the wire format of a connection: the preamble `AGCN` and the version, and frames of a length, a kind and a Term CBOR body (ping, pong, bye and mail for a mailbox), read and written as pure functions on `Bytes` that check the length before the body and never halt on bad bytes. The errors are `cluster.protocol` and `cluster.too_large`.
- Add the handshake with the cookie as pure functions: `hello`, `challenge`, `proof` and `welcome` frames, proofs that are the HMAC-SHA256 of a transcript with both names and both nonces and a label for each role (so a proof is never sent back, and an earlier connection proves nothing), a constant-time check, and the rules for a node name and a cookie (16 bytes at least, a floor and not a measure of strength). The errors `cluster.refused` and `cluster.argument` are public.
- Add the nodes: `Cluster.start` listens (on this machine only, unless `insecure_plaintext`) and dials a list of peers, `Cluster.connect`, `Cluster.nodes`, `Cluster.port`, `Cluster.refused` and `Cluster.stop`. A connection runs the handshake with the cookie: frames in order, 256 bytes at most before the welcome, a deadline, and a silent close for a node that fails it. A peer may be written `name@host:port` to check the name that answers. Two nodes that connect at the same moment keep the link that the smaller name dialed, and a node that dials an address twice at once makes one connection. At most `max_pending` connections are in their handshake at once. New errors `cluster.unreachable` and `cluster.closed`.
- Add mailboxes: `Cluster.register` names a mailbox that takes `Cluster.Delivery` messages (the peer and the bytes of a `Term.encode`), `Cluster.send` writes bytes to a mailbox of a connected peer, and `Cluster.dropped` counts the messages for a mailbox that does not exist or cannot take them. Delivery is at most once. New error `cluster.not_connected`. `max_frame_bytes` is now 1,048,572 at most (and by default), so that a frame goes out in one write. The capacity of the channel of a mailbox is its bound.
- Add heartbeats and events: a quiet link gets a ping every `heartbeat_ms` (1000 by default) and a link that is silent for 3 heartbeats is closed, and `Cluster.watch` tells an address `Event.NodeUp(name)` when a peer is connected and `Event.NodeDown(name)` when its link ends (bye, closed socket or silence).
- Add reconnect: a peer of the list that cannot be reached, or whose link ends, is dialed again after `reconnect_ms` (500 by default), then after twice that and so on up to `reconnect_max_ms` (30 s); the wait starts over when a link is kept, and a peer of the list whose link came in is dialed again too.
- Add reconnect: a peer of the list that cannot be reached, or whose link ends, is dialed again after `reconnect_ms` (500 by default), then after twice that and so on up to `reconnect_max_ms` (30 s); the wait starts over when a link is kept.
- Add `examples/node.agc`, a node that prints `node_up`, `node_down` and the greetings of its peers, and a `docker-compose.yml` with three nodes and a `stranger` with another cookie.
