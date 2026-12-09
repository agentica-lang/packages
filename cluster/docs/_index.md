---
title: cluster
description: Connect Agentica nodes on one host or on several, with a shared cookie, and send messages to named mailboxes.
category: Networking
keywords: [cluster, node, distributed, cookie, cbor]
---

`cluster` connects Agentica nodes: programs on one machine or on several, each with a name, that send messages to each other and learn when a node goes away. It is a package, with no change in the VM: it runs on `TCP` (and `TLS` later) and on `Term` (CBOR).

The design is decided in [agentica#1834](https://github.com/agentica-lang/agentica/issues/1834) and the plan in [packages#264](https://github.com/agentica-lang/packages/issues/264):

- **Trust:** a shared cookie, for internal networks. The cookie is never sent: each side proves that it knows it with an HMAC of a random value of the other side. Make it a random secret, such as `openssl rand -hex 32`: the least size is 16 bytes, a floor and not a measure of strength. After the handshake the frames are not encrypted (TLS comes later), so keep the nodes on a trusted network. [What the cookie does not give](protocol.md#what-the-cookie-does-not-give).
- **Membership:** a static list of nodes, discovery by DNS, or a [join](#clusterjoin) through one member. A node keeps one connection to each peer. A peer of the list that cannot be reached, or whose link ends (also a link that the peer opened), is dialed again after `reconnect_ms`, and after twice that, and so on up to `reconnect_max_ms`, with up to a fifth more so that peers that failed together do not come back together. The wait starts over when a link of that peer is kept, so a peer that shakes hands and drops at once is dialed every `reconnect_ms`. A failed handshake (another cookie, or a name that is not the one written `name@host:port`) is tried again for ever, and `Cluster.refused` grows with each try. A node that [joined](#clusterjoin) dials the seed and the members it linked to again in the same way, until they leave, another node answers at the address, or 20 dials in a row fail (about 8 minutes with the defaults, longer when the dials time out). A peer connected with `Cluster.connect` is not dialed again unless its address is in the list.
- **Messages:** a value goes to a named mailbox of another node, as the bytes of `Term.encode`. The receiver decodes them into its own type with `Term.decode`, so the type is checked where the message arrives and a bad message is an error for that message.
- **Failure:** heartbeats on each connection. Every heartbeat, a link that has been quiet for half of one gets a ping, and one that is silent for 3 heartbeats is closed. A closed link is `node_down`, unless the peer said that it leaves (`Cluster.leave`), and then it is `node_left`; a link that is up is `node_up`. A [watcher](#clusterwatch) hears them.
- **Delivery:** at most once. The package never retries.

## Install

This version needs Agentica 0.42.0 or later; `cluster-0.4.0` is the last tag for Agentica 0.40 and 0.41. Add it in a project with an `agentica.toml`:

```sh
agentica add cluster https://github.com/agentica-lang/packages --tag cluster-0.6.0 --subdir cluster
```

That writes this line of `agentica.toml`, and the entry of `agentica.lock`:

```toml
[dependencies]
cluster = { git = "https://github.com/agentica-lang/packages", tag = "cluster-0.6.0", subdir = "cluster" }
```

This release has a static list of nodes, with no TLS yet: keep the nodes on a network that you trust.

## Example

Two nodes, `alpha` and `beta`, with the same cookie. `alpha` registers a mailbox, `beta` connects to it and sends a message there:

```agentica
import Cluster from "pkg/cluster/cluster"

def main() -> Void
  cookie = "a-random-secret-of-16-bytes-or-more"
  alpha = Cluster.start(Cluster.Options(name: "alpha", cookie: cookie)).unwrap!
  beta = Cluster.start(Cluster.Options(name: "beta", cookie: cookie)).unwrap!

  inbox: Channel[Cluster.Delivery] = Channel.new(64)
  Cluster.register(alpha, "greetings", inbox.address, ->(delivery) { delivery }).unwrap!
  _ = Cluster.connect(beta, "127.0.0.1:#{Cluster.port(alpha)}").unwrap!
  Cluster.send(beta, "alpha", "greetings", "hello".bytes).unwrap!

  delivery = inbox.recv(2000).unwrap!
  puts("#{delivery.from} said #{String.from_bytes(delivery.body).unwrap!}")
  _ = Cluster.stop(beta, 1000)
  _ = Cluster.stop(alpha, 1000)
end
```

```output
beta said hello
```

The two nodes run in one program here so that the example runs as it is; nodes of different programs, on one host or on several, work the same: [try it by hand](#try-it-by-hand) with three terminals. A node is started from `main` or from a supervisor, since its actor and its tasks end with the task that started it.

## Messages

A node registers a mailbox by name, and a peer sends bytes to that name. The bytes are what `Term.encode` wrote for a value, and the receiver turns them into its own type with `Term.decode`, so the type is checked where the message arrives: bytes that do not fit are an error for that message, and the link and the node go on.

```agentica
import Cluster from "pkg/cluster/cluster"

struct Job
  id: Int
  name: String
end

def main() -> Void
  cookie = "a-random-secret-of-16-bytes-or-more"
  alpha = Cluster.start(Cluster.Options(name: "alpha", cookie: cookie)).unwrap!
  beta = Cluster.start(Cluster.Options(name: "beta", cookie: cookie)).unwrap!
  inbox: Channel[Cluster.Delivery] = Channel.new(64)
  Cluster.register(beta, "jobs", inbox.address, ->(delivery) { delivery }).unwrap!
  _ = Cluster.connect(alpha, "127.0.0.1:#{Cluster.port(beta)}").unwrap!

  body = Term.encode(Job(id: 7, name: "compile")).unwrap!
  Cluster.send(alpha, "beta", "jobs", body).unwrap!

  delivery = inbox.recv(2000).unwrap!
  job = Term.decode(delivery.body, Job).unwrap!
  puts("#{delivery.from} sent job #{job.id} #{job.name}")
  _ = Cluster.stop(alpha, 1000)
  _ = Cluster.stop(beta, 1000)
end
```

```output
alpha sent job 7 compile
```

`send` takes `Bytes` and not a value of any type because `Term.encode` and `Term.decode` need the concrete type at the call (a generic function cannot pass its `T` to them: `CHECK-NOT-ENCODABLE`). So the sender calls `Term.encode` on its value, and the receiver calls `Term.decode` with its type. Put a `version` field in a message that will change, as the page of `Term` says: adding a field breaks old data.

Delivery is at most once: `send` returns once the bytes are in the socket, with no reply and no retry, and a message for a mailbox that does not exist, or that cannot take it at once, is dropped and counted (`dropped`). The capacity of the channel (64 above) is the bound of the mailbox: when it is full the node drops, so a slow reader loses messages and does not slow the link. An unbounded channel (`Channel.new()`) never drops and can fill the memory. The messages that one task sends to one peer arrive in the order they were sent, while the link stays up.

## Groups

A mailbox of a node can join a group, a name for the mailboxes that do one kind of work. Each node sees the members of a group: its own and the ones of the peers that are connected. A member is a node and a mailbox, and `group_send` sends a message to all of them.

```agentica
import Cluster from "pkg/cluster/cluster"

def main() -> Void
  cookie = "a-random-secret-of-16-bytes-or-more"
  alpha = Cluster.start(Cluster.Options(name: "alpha", cookie: cookie)).unwrap!
  beta = Cluster.start(Cluster.Options(name: "beta", cookie: cookie)).unwrap!
  inbox: Channel[Cluster.Delivery] = Channel.new(64)
  Cluster.register(alpha, "jobs", inbox.address, ->(delivery) { delivery }).unwrap!
  Cluster.group_join(alpha, "workers", "jobs").unwrap!
  _ = Cluster.connect(beta, "127.0.0.1:#{Cluster.port(alpha)}").unwrap!

  deadline = Time.monotonic_ms() + 2000
  while Cluster.group_members(beta, "workers").unwrap!.empty? and Time.monotonic_ms() < deadline
    Task.sleep(10)
  end

  for member in Cluster.group_members(beta, "workers").unwrap!
    puts("#{member.node} #{member.mailbox}")
  end

  reached = Cluster.group_send(beta, "workers", "hello".bytes).unwrap!
  delivery = inbox.recv(2000).unwrap!
  puts("reached #{reached}, #{delivery.from} said #{String.from_bytes(delivery.body).unwrap!}")

  _ = Cluster.stop(beta, 1000)
  _ = Cluster.stop(alpha, 1000)
end
```

```output
alpha jobs
reached 1, beta said hello
```

A node tells its peers all its memberships when a link is kept and after each change, with a number that grows, so what is lost or comes twice does no harm. The memberships of a peer end with its link (`node_down`) and come back when it connects again and says them. The groups that a peer is in when its link opens are known at its `node_up`, so a `group_send` right after `node_up` reaches that peer. The peers learn of a later change a moment after the call returns: a read right after a join on another node may not have it yet. A peer of version 0.3.0 does not say its groups first, so its `node_up` comes at its first frame (its address, its groups, or the answer to a ping that the node writes at once), a round trip later than before, and its groups may come a moment after `node_up`. A membership stays until `group_leave`, `unregister` or until the node stops, even if the mailbox is registered again. All the memberships of a node go in one frame: a peer whose `max_frame_bytes` is smaller than that frame is not told them (each try is counted in `dropped`), and its link stays.

## Try it by hand

`examples/node.agc` is one node of a small cluster, set by environment variables (`NODE_NAME`, `NODE_PORT`, `PEERS`, `CLUSTER_COOKIE`, `INSECURE`; the header of the file lists them). It prints `node_up` and `node_down` as its peers come and go, and greets each peer every 2 seconds. Three terminals, from the folder of the package:

```sh
NODE_NAME=node1 NODE_PORT=7101 PEERS=node2@127.0.0.1:7102,node3@127.0.0.1:7103 agentica examples/node.agc
NODE_NAME=node2 NODE_PORT=7102 PEERS=node1@127.0.0.1:7101,node3@127.0.0.1:7103 agentica examples/node.agc
NODE_NAME=node3 NODE_PORT=7103 PEERS=node1@127.0.0.1:7101,node2@127.0.0.1:7102 agentica examples/node.agc
```

Stop `node2` with Ctrl-C: the other two print `node_down node2`. Start it again with the same line: they print `node_up node2`, because each node dials the peers of its list again until they answer. A fourth node with another `CLUSTER_COOKIE` is refused by the nodes that it dials, and prints how many handshakes were refused.

A node can also join with no list, through any member, and leave on purpose (`JOIN`, `ADVERTISE`, `RUN_SECONDS` and `LEAVE` set it):

```sh
NODE_NAME=node4 JOIN=127.0.0.1:7101 RUN_SECONDS=10 LEAVE=1 agentica examples/node.agc
```

`node4` prints `joined, linked to node1, node2, node3`, and the others print `node_up node4`. After 10 seconds it leaves: the others print `node_left node4`, not `node_down`, and `node4` prints `left the cluster`.

`examples/docker-compose.yml` starts the same three nodes on one network, and a `stranger` with another cookie (`docker compose -f examples/docker-compose.yml up --build`; then `stop node2` and `start node2` to see the events). The compose file and its `examples/Dockerfile` are for people trying the package; the tests do not use them, and they were run with docker compose. The cookie in the compose file (`CLUSTER_COOKIE`, with a default) is an example in plain text: set your own, a random secret such as `openssl rand -hex 32`, before you use it for anything else. The image runs as a user that is not root, and checks the archive of Agentica against its sha256.

To see discovery with no list of peers, two nodes that find each other by `localhost`, which has two addresses (the second one is the IPv6 loopback):

```sh
NODE_NAME=node1 NODE_HOST=127.0.0.1 NODE_PORT=7000 DISCOVER=localhost:7000 DISCOVER_MS=500 agentica examples/node.agc
NODE_NAME=node2 NODE_HOST=::1 NODE_PORT=7000 DISCOVER=localhost:7000 DISCOVER_MS=500 agentica examples/node.agc
```

Each one finds the other, and its own address too, which it leaves alone. `examples/docker-compose.discover.yml` is the same with a service of three replicas that look up the service name (`DISCOVER=node:7000`, and `NAME_FROM_HOSTNAME=1` so that each replica has a name); `up --scale node=5` adds two that the others find within `DISCOVER_MS`. Compose resolves the service name to each replica, so the name answers with every address; on Swarm, the service needs `endpoint_mode: dnsrr`, because its default is one shared virtual IP.

### A distributed key-value store

`examples/kv/kv.agc` is a small key-value store on the cluster. Each node keeps the whole map: a write is applied on the node and sent to the group of the stores (`group_send`, which reaches a peer as soon as its `node_up` is told), and a node and each peer that comes up swap all their keys (in messages of about 512 KiB), so a node that joins, or comes back after it was down, gets the keys written before. A node with `JOIN` tries the join until the seed answers (waits from 0.5 s up to 30 s), and then joins no more: it dials the members again when a link drops, so its links come back after a pause or a network cut, within the 20 dials of a [join](#clusterjoin) (about 8 minutes). A member that the join could not reach (it was cut off at that moment) is not dialed: restart the node to join again. A node with no `JOIN` (the first one) dials nobody; if it crashes and comes back within those dials, the nodes that joined through it dial it again and hand it the keys. A first node that left (Ctrl-D) or was down longer is not dialed again: restart the others to join it. The node makes itself live (`Cluster.new`, then `watch`, `register` and `group_join`, then `listen`) only once its store is ready, so it misses no peer. A write that a peer misses (a full mailbox, say) is repaired only when the two link again. Two writes of one key end the same on every node: the one with the larger stamp wins, and on equal stamps the larger node name. The stamp is the wall clock in milliseconds, raised above every stamp that the node has seen, so a node's own later write always wins over what it saw (with clocks that differ, the faster clock wins: fine for an example, not for data you care about). A deletion is kept as a mark, so that an older value does not come back. Three terminals, from the folder of the package:

```sh
NODE_NAME=node1 NODE_PORT=7201 HTTP_PORT=8201 agentica examples/kv/kv.agc
NODE_NAME=node2 JOIN=127.0.0.1:7201 agentica examples/kv/kv.agc
NODE_NAME=node3 JOIN=127.0.0.1:7201 HTTP_PORT=8203 agentica examples/kv/kv.agc
```

Type `set color blue` in one of them and `get color` in another; `del KEY`, `keys` and `members` work too, and the end of the input (Ctrl-D) leaves the cluster. The nodes print `* node2 joined`, `* node2 left` and `* node2 is down`. Stop `node2` with Ctrl-C, write a key on `node1`, and start `node2` again with the same line: it has the new key. `HTTP_PORT` turns on an HTTP API on `HTTP_HOST` (`127.0.0.1`) with the same store: `GET /kv/KEY` (404 when it is missing), `PUT /kv/KEY` with the value as UTF-8 text in the body (64 KiB at most, for the commands too), `DELETE /kv/KEY`, and `GET /kv` and `GET /members` as JSON lists. `KEY` is percent-decoded, so `/kv/caf%C3%A9` is the key `café`; a key is 1024 bytes at most, with no spaces, control characters or `/`, for the commands too, and a value is one line of text. `ok` and 204 say that the write is applied here and written to the link of each peer in the group; a peer that misses it gets it when the two link again.

```sh
curl -X PUT --data 'hello' http://127.0.0.1:8201/kv/greeting
curl http://127.0.0.1:8203/kv/greeting
```

## API

### Cluster.start(options: Cluster.Options) -> Result[Cluster.Node]

Starts a node: it listens on `host` and `port` and dials each of `peers` in the background. `Options` has `name` (a lowercase letter, then up to 62 lowercase letters, digits, `_` or `-`), `cookie` (16 bytes or more), `host` (`127.0.0.1`), `port` (0: the system picks one), `peers` (a list of `host:port` or `name@host:port`), `connect_ms` (5000, at most 600000: the time that a dial has to connect and shake hands, and that a connection that comes in has for its handshake, the first frames after it included, which carry the groups of each side), `reconnect_ms` (500) and `reconnect_max_ms` (30000, at most 600000): the wait before a peer of the list is dialed again, and the most that it grows to; a peer that is linked by then is not dialed, `heartbeat_ms` (1000, 10 to 600000: a quiet link gets a ping every heartbeat, and one that is silent for 3 heartbeats is closed; any chunk of a frame that arrives counts as a sign of life, but a ping that cannot be written in 3 heartbeats, because a big send holds the socket or the peer does not read, ends the link too), `left_ms` (60000, 1 to 600000: how long a peer that left with `leave` is let alone; after that the peers of the list are dialed again and discovery may dial its address), `max_pending` (128: how many connections may be in their handshake at once; a new one over that is closed at once), `max_frame_bytes` (1,048,572 bytes, which is also the most: a frame and its length go out in one write of 1 MiB; at least 256. Two nodes tell each other theirs in the handshake, and each writes no frame over the smaller one, so nodes with different limits keep their links), `advertise` (empty: the `host:port` where the peers dial this node, which a seed hands to a node that [joins](#clusterjoin); empty means `host` and the port that the node listens on, and nothing when `host` is `0.0.0.0` or `::`, so a node that listens on every address sets it; it has no name, it is not `0.0.0.0` or `::`, and plain TCP has to be allowed to reach it) and `insecure_plaintext` (false) and the two options of discovery. Plain TCP is only for this machine: a `host` or a peer that is not on it is `cluster.argument` unless `insecure_plaintext` is true, and then the network must be one that you trust (the frames have no encryption). A peer written `name@host:port` must answer under that name. A peer listed twice is dialed once. `start` is `new` and then `listen`, so a peer may link before the program calls `register`, and a message for it is then dropped: use those two when that matters.

Discovery: `discover` (empty) is a `host:port` whose host is a name that has the addresses of the nodes (A and AAAA records), and `discover_ms` (10000, 50 to 600000) is how often the node looks it up: at start and every `discover_ms`, it dials each address of the answer that it is not linked with, as the answer gives it (an IPv4 or an IPv6 one), so a service name (a DNS name of a service, a headless service) is enough for the nodes to find each other, with no list. A name that is not this machine needs `insecure_plaintext`, as a peer does. A lookup that takes longer than `connect_ms` is given up and tried again at the next period, and a node that stops does not wait for it. A peer that leaves the answer is not dropped: its link ends as it would. A peer of the list is also dialed by discovery when the answer has its address and it is not linked, so it can be dialed more often than `reconnect_ms` says, but at most once per `discover_ms` by discovery. A node that finds its own address in the answer (a service name has the address of every node, its own too) dials it, hears its own hello (a dial puts its nonce in a table of the node, and a hello of this node's name with that nonce is its own dial), and leaves that address alone for 10 lookups (`10 * discover_ms`); after that it dials it again, and an address that is not in an answer any more is forgotten at once. `Cluster.refused` does not count these. Another node that has the name of this one is still refused and counted. The name must answer with the address of each node, not with one address that is shared (a virtual IP, a balancer, a published port): there a dial may reach the node itself at one lookup and another node at the next, which is why the wait ends. The nonce of a hello travels in clear, so a peer that sees it while the dial runs can make the node leave that address alone, at most for that wait. `localhost` is loopback because the hosts file of the machine says so: a name that the hosts file changes is as trusted as the file.

### Cluster.new(options: Cluster.Options) -> Result[Cluster.Node]

Makes a node that is not live yet: it takes its port (so `Cluster.port` knows it), but it accepts no connection, dials none of its `peers` and looks up nothing until `listen` (`connect` and `join` still work). In between, the program calls `register` (and `watch`), so it loses no message to a mailbox that is not registered yet. A peer that connects in between waits until `listen`, or until its handshake time (`connect_ms`) ends, so call `listen` soon. It takes the options of `start` and fails as `start` does.

```agentica
import Cluster from "pkg/cluster/cluster"

def main() -> Void
  node = Cluster.new(Cluster.Options(name: "alpha", cookie: "the-cookie-of-the-cluster")).unwrap!
  events: Channel[Cluster.Event] = Channel.new(64)
  Cluster.watch(node, events.address, ->(event) { event }).unwrap!
  Cluster.listen(node).unwrap!
  puts(Cluster.nodes(node))
  _ = Cluster.stop(node, 1000)
end
```

```output
[]
```

### Cluster.listen(node: Cluster.Node) -> Result[Void]

Makes a node of `new` live: it accepts connections, dials the peers of its list and looks up `discover`. Once a call succeeded, another one does nothing, even after `stop`. It fails with `cluster.closed` when the node is stopped or too busy to take it, and then a later call tries again.

### Cluster.connect(node: Cluster.Node, address: String) -> Result[String]

Connects to `host:port` or `name@host:port` and waits for the handshake. It gives the name of the peer, or an error: `cluster.unreachable`, `cluster.refused`, `cluster.closed`, `cluster.protocol` or `cluster.too_large` (the first frame of the peer is over `max_frame_bytes`). A node that is already connected to that address, or is dialing it, answers with the name of the peer and makes no second connection.

### Cluster.join(node: Cluster.Node, seed: String, timeout_ms: Int = 5000) -> Result[List[String]]

Joins a running cluster through one member, the seed (`host:port` or `name@host:port`), with no list of the others. It connects to the seed, asks it for the members that it is linked with, and dials each one at the address that the member advertises, as `name@host:port`, so the name must answer. It gives the names of the peers that it linked to, the seed among them, in order. `timeout_ms` is for the ask and the dials together: the members are dialed 32 at a time, and one that cannot be reached in `connect_ms` or before the time is up is left out (its link may still come up a moment later), and so is one whose address plain TCP may not reach (without `insecure_plaintext`). The members that join gets are the ones the seed is linked with at that moment and that told it their address (a node on `0.0.0.0` or `::` with no `advertise` tells none), at most 1024; the seed (only at the address that it advertises, as the members are, or the one given to `join` when it advertises none, since that one may be a service in front of several nodes; behind a port mapping, set `advertise` to the address that the others reach) and the members that the node linked to are dialed again when their links end, with the waits of the peers of the list, until they leave (`Event.NodeLeft`; one that leaves during the join is not kept if the join ends within `left_ms`), one dial is refused (another node or another cookie at the address), or 20 dials in a row fail, so the address of a node that died for good is not dialed for ever; a member that could not be reached during the join is not dialed again. A cut longer than those 20 dials needs a new join. It fails as `connect` does for the seed, with `cluster.argument` (`timeout_ms` is less than 1) or with `cluster.closed` (the seed did not hand its members within `timeout_ms`, as a seed of an older version does, its link ended first, or the node is stopped).

```agentica
import Cluster from "pkg/cluster/cluster"

def main() -> Void
  options = Cluster.Options(name: "gamma", cookie: "the-cookie-of-the-cluster")
  gamma = Cluster.start(options).unwrap!
  case Cluster.join(gamma, "127.0.0.1:1")
    ok(peers) -> puts("linked #{peers}")
    error(e) -> puts(e.kind)
  end

  _ = Cluster.stop(gamma, 1000)
end
```

```output
cluster.unreachable
```

### Cluster.nodes(node: Cluster.Node) -> List[String]

The names of the peers that are connected, in order.

### Cluster.port(node: Cluster.Node) -> Int

The port that the node listens on.

### Cluster.refused(node: Cluster.Node) -> Int

How many handshakes the node refused: a peer that did not know the cookie, or that used the name of this node. A stranger that did not speak the protocol is disconnected and not counted.

### Cluster.register(node: Cluster.Node, name: String, address: Address[M], wrap: Fn[Cluster.Delivery, M]) -> Result[Void]

Registers the mailbox `name` (1 to 255 bytes). What a peer sends to it comes to `address` as the `M` that `wrap` makes of a `Delivery` (`from`, `mailbox` and `body`): `->(delivery) { delivery }` for a channel of deliveries, or a variant of the message type of an actor. The node never waits for the address: a message that it cannot put in at once is dropped, so the capacity of the channel is the bound of the mailbox (an unbounded channel never drops and can fill the memory). `wrap` runs in the actor of the node, so it must be pure and cheap. Registering a name again replaces the mailbox, and `unregister` takes it away. A node that is stopped gives `cluster.closed`.

### Cluster.unregister(node: Cluster.Node, name: String) -> Result[Void]

Takes the mailbox `name` of this node away, and out of each group that it is in (the peers are told): a message for it from then on is dropped and counted in `dropped`, as for a name that was never registered. Call it when what reads the mailbox stops. A name that is not registered is not an error. It fails with `cluster.argument` (a name that is not valid) or `cluster.closed` (the node is stopped).

### Cluster.send(node: Cluster.Node, peer: String, mailbox: String, body: Bytes, timeout_ms: Int = 5000) -> Result[Void]

Sends `body`, the `Term.encode` of a value, to a mailbox of a connected peer. It fails with `cluster.argument` (`timeout_ms` is less than 1), `cluster.not_connected`, `cluster.too_large` (the frame is over the `max_frame_bytes` of this node or of the peer, which the peer said in the handshake; the link stays) or `cluster.closed` (the node is stopped, the link broke, or the write took more than `timeout_ms`). A write that times out closes the link, and the peer is down until it is connected again. A body of at most `max_frame_bytes - frame_overhead(mailbox)` bytes, with the smaller limit of the two nodes, is never too large. A peer before 0.6.0 does not say its limit, so the node writes up to its own, and a frame over the peer's ends the whole link there: keep `max_frame_bytes` the same on such nodes. Ok says that the bytes are in the socket, not that the mailbox took them.

### Cluster.frame_overhead(mailbox: String) -> Int

The most bytes that a mail frame for `mailbox` adds to a body, against `max_frame_bytes` (the 4 bytes of the length in front of a frame are not counted there): a body of at most `max_frame_bytes - frame_overhead(mailbox)` bytes fits. It is exact for a body of 65,536 bytes or more; a smaller body needs up to 4 bytes less.

```agentica
import Cluster from "pkg/cluster/cluster"

def main() -> Void
  puts(Cluster.frame_overhead("raft"))
  puts(Cluster.MAX_FRAME_BYTES - Cluster.frame_overhead("raft"))
end
```

```output
25
1048547
```

### Cluster.group_join(node: Cluster.Node, group: String, mailbox: String) -> Result[Void]

Puts the registered mailbox `mailbox` of this node in the group `group` (1 to 255 bytes, like a mailbox name), and tells the connected peers. Joining twice is one membership. It fails with `cluster.argument` (a name that is not valid, or a mailbox that is not registered on this node), `cluster.too_large` (the memberships of the node do not fit in a frame) or `cluster.closed` (the node is stopped).

### Cluster.group_leave(node: Cluster.Node, group: String, mailbox: String) -> Result[Void]

Takes the mailbox out of the group and tells the peers. A mailbox that is not in the group is not an error.

### Cluster.group_members(node: Cluster.Node, group: String) -> Result[List[Cluster.Member]]

The members of the group, this node's and the connected peers', ordered by node and mailbox. A `Member` has `node` and `mailbox`. A group that nobody joined gives an empty list.

### Cluster.group_send(node: Cluster.Node, group: String, body: Bytes, timeout_ms: Int = 5000) -> Result[Int]

Sends `body` (the bytes of `Term.encode`, as for `send`) to the mailbox of each member of the group, and gives how many it reached. A member counts when its message is written to the link of its peer (or taken by the queue of this node): that does not say that the mailbox took it, since the mailbox may be full or not registered there, or the peer may die after the write. The members of this node go through the queue of the node, and are not counted if it is full. The members of a peer are written to its link one after the other, in the order of `group_members`, and the peers at the same time (at most 64). `timeout_ms` is for all the frames of one peer: a write that fails or times out closes the link, and the members not yet written are not counted, while the other peers are not held (when the time passes between two frames, the link stays open and the rest are not counted). With more than 64 peers the call can take `ceil(peers / 64)` times `timeout_ms`. A peer that is not connected is not counted, and a group with no members gives `0`. It uses the memberships that this node has now: those of a peer from when its link opened are known at its `node_up`, but a peer that joined a group a moment ago may not get it. Delivery is at most once, as for `send`. It fails with `cluster.argument` (a name that is not valid, or `timeout_ms` is less than 1), `cluster.too_large` (a frame is over `max_frame_bytes`: nothing is sent) or `cluster.closed` (the node is stopped).

### Cluster.watch(node: Cluster.Node, address: Address[M], wrap: Fn[Cluster.Event, M]) -> Result[Int]

Tells `address` when a peer comes or goes, as the `M` that `wrap` makes of an `Event`: `Event.NodeUp(name)` when the first link to a peer is kept, once the peer's first frame told its groups (a peer of 0.3.0 says them later, and its `NodeUp` comes at its first frame, a round trip after the handshake), `Event.NodeDown(name)` when that link ends (the socket closed, or it was silent for 3 heartbeats), and `Event.NodeLeft(name)` when the peer said that it leaves with `leave`: that peer is not dialed for `left_ms`, even if it is of the list. Each peer that is connected when the watch starts is told first, as a `NodeUp`, in order of name, and nothing comes between, so a watch misses no peer whenever it starts. A link that replaces another link of the same peer is not an event. A peer that comes back after `NodeDown` is a new `NodeUp`. It gives the id of the watch, for `unwatch`; watching twice gives every event twice. As for a mailbox, `wrap` must be pure and cheap, and an event that the address cannot take at once is missed and counted in `Cluster.dropped`: the capacity of the channel is the bound, so give it room. Two nodes that connect to each other at the same moment may each see `NodeDown` and then `NodeUp` of the other for the link that lost: the last event is the state. A node that is stopped gives `cluster.closed`.

```agentica
import Cluster from "pkg/cluster/cluster"

def main() -> Void
  cookie = "the-cookie-of-the-cluster"
  alpha = Cluster.start(Cluster.Options(name: "alpha", cookie: cookie)).unwrap!
  beta = Cluster.start(Cluster.Options(name: "beta", cookie: cookie)).unwrap!
  _ = Cluster.connect(beta, "127.0.0.1:#{Cluster.port(alpha)}").unwrap!
  events: Channel[Cluster.Event] = Channel.new(64)
  id = Cluster.watch(beta, events.address, ->(event) { event }).unwrap!
  case events.recv(1000)
    ok(Cluster.Event.NodeUp(name)) -> puts("up: #{name}")
    _ -> puts("no event")
  end

  Cluster.unwatch(beta, id).unwrap!
  _ = Cluster.stop(beta, 1000)
  _ = Cluster.stop(alpha, 1000)
end
```

```output
up: alpha
```

### Cluster.unwatch(node: Cluster.Node, id: Int) -> Result[Void]

Ends the watch `id` that `watch` gave: its address hears no more events, and nothing more is counted as dropped for it. Call it when what reads the events stops. An id that does not watch (its watch ended already) is not an error. It fails with `cluster.closed` when the node is stopped.

### Cluster.dropped(node: Cluster.Node) -> Int

How many messages the node dropped: for a mailbox that does not exist, one that was full, or because the node was too busy to look at them, and the events that a watcher had no room for.

### Cluster.leave(node: Cluster.Node, timeout_ms: Int = 5000) -> Result[Void]

Leaves the cluster on purpose and stops the node. It tells each peer (a `bye` with the reason `leave`), and the peers drop it with `Event.NodeLeft`, not `NodeDown`, and leave it alone for their `left_ms`: they do not dial it even if it is in their list, and discovery skips its address until then. A node that left comes back sooner by dialing a peer (or with `connect`). While it leaves, the node dials nobody, refuses the links that come in, and its own watchers hear nothing. It waits at most `timeout_ms` to tell the peers and for the links to end, and then stops as `stop` does, with at least 100 ms for that (so the call can take `timeout_ms` and 100 ms); a peer that could not be told sees the link end as a `stop` would, a `node_down`. It fails with `cluster.argument` (`timeout_ms` is less than 1) or `cluster.closed` (the node is stopped, also by an earlier `leave`).

### Cluster.stop(node: Cluster.Node, timeout_ms: Int) -> Result[Void]

Stops the listener, the links, the connections that are being dialed and the actor of the node. It waits at most `timeout_ms` for the actor to end, and gives the error of `std/actor` if it does not.

## Two nodes that connect at the same moment

If two nodes connect to each other at the same moment, both keep the link that the node with the smaller name dialed, and drop the other, with no talk between them.

## Errors

An error has a kind that a program tests, never the text.

| Kind | When |
|---|---|
| `cluster.protocol` | the bytes break the wire format: a bad preamble, a frame with no kind, an unknown kind, a body that does not fit its kind, an empty or long mailbox name |
| `cluster.refused` | a node did not prove the cookie, has the name of this node, or answered under another name than the one dialed |
| `cluster.argument` | a bad option, such as a cookie of less than 16 bytes |
| `cluster.not_connected` | `send` to a peer that is not connected now |
| `cluster.unreachable` | nothing answers at the address, or not in time |
| `cluster.closed` | the other side closed the connection or went quiet during the handshake, as a node does to one that fails it |
| `cluster.too_large` | a frame is longer than the limit of the connection (1,048,572 bytes by default, 256 bytes before the handshake ends) |

```agentica
import Cluster from "pkg/cluster/cluster"

def stranger() -> Result[Void] = error("a stranger", kind: Cluster.REFUSED)

def main() -> Void
  case stranger()
    ok(_) -> puts("welcome")
    error(e) -> puts("#{e.is_a?(Cluster.REFUSED)} #{e.is_a?(Cluster.PROTOCOL)} #{e.is_a?(Cluster.ARGUMENT)}")
  end
end
```

```output
true false false
```
