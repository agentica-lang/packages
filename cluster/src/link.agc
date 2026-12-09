## One connection of a node, in the task that owns its socket: the handshake (as the side that dials or the side that
## accepts), then the reading of frames until the connection ends. The node hears of it through its address.
##
## The handshake follows docs/protocol.md: each frame must be the next one, a frame is at most 256 bytes until the
## welcome, the whole handshake has a deadline, and a node that fails it is disconnected with no frame said.

import Actor from "std/actor"
import Endpoint from "endpoint"
import Handshake from "handshake"
import Types from "types"
import Wire from "wire"

## What a task that dials needs: the configuration of the node and where to connect. The task tells the node what came
## of it, which answers the callers that wait.
struct Dial
  config: Types.Config
  endpoint: Types.Endpoint
end

## What a task that accepts gets: the socket (which it owns) and the configuration of the node.
struct Served
  config: Types.Config
  socket: TCP.Socket
end

## What the task that writes the groups of this node to a peer needs: its socket, the signal that there is a newer
## frame, and the slot that has it. A write that fails may have sent half a frame, so the link is closed, as
## `Cluster.send` does. A frame over `max_frame_bytes`, the limit of the link, is not written but counted in `counts`
## as dropped, since the peer would close the link for it.
struct Writer
  socket: TCP.Socket
  signal: Channel[Int]
  slot: ATS[String, Bytes]
  once: Channel[Bytes]
  wait_ms: Int
  max_frame_bytes: Int
  counts: ATS[String, Int]
end

## What a task that waits to dial a peer of the list again needs.
struct Redial
  node: Address[Types.Msg]
  key: String
  wait_ms: Int
end

## Dials, shakes hands as the client and, once the node keeps the link, reads it until it ends. The connect, the
## handshake and the first frames after it share one deadline, `connect_ms` from the start.
def dial(args: Dial) -> Void
  config = args.config
  endpoint = args.endpoint
  deadline = Time.monotonic_ms() + config.connect_ms
  case TCP.connect(endpoint.host, endpoint.port, config.connect_ms)
    error(_) -> fail(args, error("cluster: no node answers at the address", kind: Types.UNREACHABLE))
    ok(socket) -> run_client(args, socket, deadline)
  end
end

## Waits, and tells the node that it is time to dial the address `key` again.
def redial(args: Redial) -> Void
  Task.sleep(args.wait_ms)
  _ = Actor.cast(args.node, Types.Msg.Redial(args.key))
end

## Shakes hands as the server and, once the node keeps the link, reads it until it ends.
def serve(served: Served) -> Void
  config = served.config
  socket = served.socket
  deadline = Time.monotonic_ms() + config.connect_ms
  result = server_handshake(config, socket, deadline)
  opening = opened_after(result, config, socket, deadline)
  _ = config.counts.add(Types.PENDING, -1)
  case result
    error(e) -> refuse(config, socket, e)
    ok(peer) -> run_link(config, socket, peer, opening)
  end
end

## The key in `counts` of a dial that is in its handshake, by its nonce: 0 while it runs, 1 when the node that was
## dialed turned out to be this one. The nonce travels in clear, so a peer that sees it can make the dial think so; the
## node leaves the address alone for a while at most (docs/_index.md).
def mark(nonce: Bytes) -> String = "#{DIAL}#{OpenSSL.Digest.hexencode(nonce)}"

## The writer of a link: one task that sends the newest frame of groups whenever there is one, so what a peer is told
## costs the node one task and one frame for each link, whatever the number of changes. A frame that a later one
## replaced before it was written is not sent, and one that was sent is not sent again. The address goes first, then
## the answers to joins, which wait in a queue in order, then the groups.
def sender(config: Types.Config, peer: Types.Peer) -> Types.Sender
  signal: Channel[Int] = Channel.new(1)
  slot: ATS[String, Bytes] = ATS.new()
  once: Channel[Bytes] = Channel.new(ONCE_FRAMES)
  wait_ms = SILENT_HEARTBEATS * config.heartbeat_ms
  writer = Writer(
    socket: peer.socket,
    signal: signal,
    slot: slot,
    once: once,
    wait_ms: wait_ms,
    max_frame_bytes: peer.max_frame_bytes,
    counts: config.counts,
  )

  task = Task.spawn(&write_groups, writer)
  Types.Sender(task: task, signal: signal, slot: slot, once: once)
end

## Gives the writer a frame that replaces the one that it has not sent yet.
def publish(sender: Types.Sender, frame: Bytes) -> Void
  sender.slot.put(FRAME, frame)
  _ = sender.signal.send(1, 0)
end

## Gives the writer the frame of the address of this node, which it writes first, once. A link is told it once: when
## it is kept, or when the node starts to listen.
def tell_address(sender: Types.Sender, frame: Bytes) -> Void
  sender.slot.put(ADDRESS, frame)
  _ = sender.signal.send(1, 0)
end

## Gives the writer the members that a node that joins asked for, which it writes once, after the ones before. A queue
## that is full drops them, which leaves that join to its time.
def tell_members(sender: Types.Sender, frame: Bytes) -> Void
  _ = sender.once.send(frame, 0)
  _ = sender.signal.send(1, 0)
end

private

FRAME = "frame"
ONCE_FRAMES = 16
ADDRESS = "address"
IDLE_MS = 1000
REGISTER_MS = 5000
SILENT_HEARTBEATS = 3
SEEN = "seen"
DIAL = "dial:"
ITSELF = 1
PREAMBLE_BYTES = 6
HEADER_BYTES = 4

## What opened a link: what the node is told of it, and the first frame of the peer when it was not its groups, which
## the reader handles first.
struct Opening
  opened: Types.Opened
  first: Optional[Types.Message]
end

## What the task that writes the first frames of a link needs.
struct First
  socket: TCP.Socket
  frames: List[Bytes]
  deadline: Int
end

## What the task that watches a link needs: the socket, and when the reader last heard something (`seen`).
struct Watch
  config: Types.Config
  socket: TCP.Socket
  seen: ATS[String, Int]
end

def fail(args: Dial, result: Result[String]) -> Void
  _ = Actor.cast(args.config.node, Types.Msg.Dialed(Endpoint.key(args.endpoint), result))
  if kind_of(result) == Types.REFUSED
    _ = Actor.cast(args.config.node, Types.Msg.Refused)
  end
end

def kind_of(result: Result[String]) -> String
  case result
    ok(_) -> ""
    error(e) -> e.kind
  end
end

def run_client(args: Dial, socket: TCP.Socket, deadline: Int) -> Void
  config = args.config
  nonce = Handshake.fresh_nonce()
  mark = mark(nonce)
  _ = config.counts.add(Types.DIALS, 1)
  config.counts.put(mark, 0)
  handshake = client_handshake(config, socket, args.endpoint, deadline, nonce)
  itself = config.counts.get(mark).unwrap_or(0) == ITSELF
  config.counts.delete(mark)
  case handshake
    error(e) ->
      TCP.close(socket)
      if itself
        _ = Actor.cast(config.node, Types.Msg.Own(Endpoint.key(args.endpoint)))
      end

      fail(args, error(e.message, kind: e.kind))

    ok(peer) ->
      case opened(config, socket, deadline, peer.max_frame_bytes)
        error(e) ->
          TCP.close(socket)
          fail(args, error(e.message, kind: e.kind))
        ok(opening) ->
          kept = register(config, peer, opening)
          _ = Actor.cast(config.node, Types.Msg.Dialed(Endpoint.key(args.endpoint), ok(peer.name)))
          if kept
            keep_reading(config, socket, peer, opening.first)
          else
            TCP.close(socket)
          end
      end
  end
end

def run_link(config: Types.Config, socket: TCP.Socket, peer: Types.Peer, opening: Result[Opening]) -> Void
  case opening
    ok(opened) if register(config, peer, opened) -> keep_reading(config, socket, peer, opened.first)
    _ -> TCP.close(socket)
  end
end

def opened_after(
  handshake: Result[Types.Peer],
  config: Types.Config,
  socket: TCP.Socket,
  deadline: Int,
) -> Result[Opening]
  peer = try handshake
  opened(config, socket, deadline, peer.max_frame_bytes)
end

# Right after the welcome each side writes its groups (a `pong` when it is in none) and a `ping`, and reads the first
# frame of the other before the node keeps the link: so `node_up` comes with the groups of the peer known. The write
# runs beside the read, so two sides with big frames do not wait for each other. A peer of an older version writes no
# such frame, so its first frame of any kind (its address, its groups, or the `pong` of our ping) opens the link, and
# one that is a `groups` is kept as its memberships (the `ping` is there for such a peer). It all ends by the deadline
# of the handshake. Groups over the limit of the link (`limit`) are not said: the peer would close the link.
def opened(config: Types.Config, socket: TCP.Socket, deadline: Int, limit: Int) -> Result[Opening]
  said = within(try opening_frame(config, deadline), limit)
  frames = [said.frame, Wire.encode(Types.Message.Ping).unwrap!]
  writer = Task.spawn(&write_first, First(socket: socket, frames: frames, deadline: deadline))
  read = read_message(socket, config.max_frame_bytes, deadline, none)
  case read
    error(e) ->
      # The caller closes the socket, which ends a write that is still running.
      Task.cancel(writer)
      return error(e.message, kind: e.kind)
    ok(_) -> nil
  end

  try Task.await(writer)
  first = read.unwrap!
  case first
    Types.Message.Groups(version, memberships) ->
      groups = some(Types.Remote(version: version, memberships: memberships))
      ok(Opening(opened: Types.Opened(groups: groups, told: said.version), first: none))
    _ -> ok(Opening(opened: Types.Opened(groups: none, told: said.version), first: some(first)))
  end
end

# One write for each frame: a frame of the most bytes fills a write by itself.
def write_first(first: First) -> Result[Void]
  for frame in first.frames
    return closed("the connection ended") if not TCP.send_bytes(first.socket, frame, try left(first.deadline)).ok?
  end

  ok()
end

def within(said: Types.Said, limit: Int) -> Types.Said
  return said if said.frame.size - HEADER_BYTES <= limit

  Types.Said(version: 0, frame: Wire.encode(Types.Message.Pong).unwrap!)
end

def opening_frame(config: Types.Config, deadline: Int) -> Result[Types.Said]
  wait_ms = [REGISTER_MS, try left(deadline)].min.unwrap!
  case Actor.call(config.node, wait_ms, ->(reply) { Types.Msg.Opening(reply) })
    ok(said) -> ok(said)
    error(_) -> closed("the node is stopped or too busy")
  end
end

# The socket closes with no frame said, so a wrong guess learns nothing. A count is kept for a node that failed the
# cookie or the names, not for bytes that never were a handshake.
def refuse(config: Types.Config, socket: TCP.Socket, e: Error) -> Void
  if e.is_a?(Types.REFUSED)
    _ = Actor.cast(config.node, Types.Msg.Refused)
  end

  TCP.close(socket)
end

# Whether the node keeps this link: it may already have another link to the same peer (a connection of the same two
# nodes made at the same moment from both sides).
def register(config: Types.Config, peer: Types.Peer, opening: Opening) -> Bool
  kept: Result[Bool] = Actor.call(
    config.node,
    REGISTER_MS,
    ->(reply) { Types.Msg.Linked(peer, opening.opened, reply) },
  )

  kept.unwrap_or(false)
end

# After the welcome a link is read: a bye ends it, a mail goes to the node, a ping is answered with a pong and
# any other
# frame is ignored. A task beside the reader (`watch_link`) pings a quiet link and closes a silent one, which ends the
# read. Every chunk that arrives is a sign of life, so a link that carries mail needs no ping, and a big frame that
# comes slowly is not silence.
def keep_reading(config: Types.Config, socket: TCP.Socket, peer: Types.Peer, first: Optional[Types.Message]) -> Void
  seen: ATS[String, Int] = ATS.new()
  seen.put(SEEN, Time.monotonic_ms())
  watcher = Task.spawn(&watch_link, Watch(config: config, socket: socket, seen: seen))
  reading = true
  left = false
  owed: Optional[Types.Msg] = none
  told: Optional[Types.Msg] = none
  pending = first
  while reading
    message = next_message(config, socket, seen, pending)
    pending = none
    case message
      ok(Types.Message.Bye(reason)) ->
        reading = false
        left = reason == Types.LEAVE
      ok(Types.Message.Mail(mailbox, body)) -> deliver(config, peer, mailbox, body)
      ok(Types.Message.Groups(version, memberships)) ->
        owed = some(Types.Msg.Groups(peer.name, peer.link.id, version, memberships))
      ok(Types.Message.Ping) -> pong(socket, config)
      ok(Types.Message.Address(address)) -> told = some(Types.Msg.Addressed(peer.name, peer.link.id, address))
      ok(Types.Message.AskMembers) -> _ = Actor.cast(config.node, Types.Msg.AskedMembers(peer.name), 0)
      ok(Types.Message.Members(members)) -> _ = Actor.cast(config.node, Types.Msg.Answered(peer.name, members), 0)
      ok(_) -> nil
      error(_) -> reading = false
    end

    owed = handed(config, owed)
    told = handed(config, told)
  end

  Task.cancel(watcher)
  TCP.close(socket)
  _ = Actor.cast(config.node, ended(peer, left))
end

# The frame that opened the link comes first, then what the socket says.
def next_message(
  config: Types.Config,
  socket: TCP.Socket,
  seen: ATS[String, Int],
  pending: Optional[Types.Message],
) -> Result[Types.Message]
  case pending
    some(message) -> ok(message)
    none -> read_message(socket, config.max_frame_bytes, 0, some(seen))
  end
end

# A link that ended with a `bye` of the reason `leave` is a peer that left on purpose.
def ended(peer: Types.Peer, left: Bool) -> Types.Msg
  return Types.Msg.Left(peer.name, peer.link.id) if left

  Types.Msg.Closed(peer.name, peer.link.id)
end

# Every heartbeat: a link that was quiet for half of one gets a ping, and one that was silent for 3 closes. A read that
# times out would close the socket as well, so the reader waits with no limit and this task does the timing. A ping
# that cannot be written (a big send holds the socket, or the peer does not read) ends the link as well, so that no
# link is left with nobody to watch it.
def watch_link(watch: Watch) -> Void
  config = watch.config
  alive = true
  while alive
    Task.sleep(config.heartbeat_ms)
    silent = Time.monotonic_ms() - watch.seen.get(SEEN).unwrap_or(0)
    if silent > SILENT_HEARTBEATS * config.heartbeat_ms or (silent * 2 >= config.heartbeat_ms and not ping(watch))
      TCP.close(watch.socket)
      alive = false
    end
  end
end

def ping(watch: Watch) -> Bool
  case Wire.encode(Types.Message.Ping)
    ok(frame) -> TCP.send_bytes(watch.socket, frame, SILENT_HEARTBEATS * watch.config.heartbeat_ms).ok?
    error(_) -> false
  end
end

# A pong that cannot be written is not the end of the link (a big send may hold the socket): the watcher decides.
def pong(socket: TCP.Socket, config: Types.Config) -> Void
  case Wire.encode(Types.Message.Pong)
    ok(frame) -> _ = TCP.send_bytes(socket, frame, SILENT_HEARTBEATS * config.heartbeat_ms)
    error(_) -> nil
  end
end

def write_groups(args: Writer) -> Void
  alive = true
  sent = "".bytes
  while alive
    case args.signal.recv(IDLE_MS)
      ok(_) ->
        alive = write_once(args)
        latest = args.slot.get(FRAME).unwrap_or(sent)
        if alive and latest != sent
          alive = written(args, latest)
          sent = latest
        end

      error(_) -> nil
    end
  end
end

def write_once(args: Writer) -> Bool
  case args.slot.get(ADDRESS)
    ok(frame) ->
      args.slot.delete(ADDRESS)
      return false if not written(args, frame)
    error(_) -> nil
  end

  while true
    case args.once.recv(0)
      ok(frame) -> return false if not written(args, frame)
      error(_) -> return true
    end
  end

  true
end

# Whether the link is still up after the frame: one over the limit of the link is dropped and the link stays.
def written(args: Writer, frame: Bytes) -> Bool
  if frame.size - HEADER_BYTES > args.max_frame_bytes
    _ = args.counts.add(Types.DROPPED, 1)
    return true
  end

  case TCP.send_bytes(args.socket, frame, args.wait_ms)
    ok(_) -> true
    error(_) ->
      TCP.close(args.socket)
      false
  end
end

# What a peer says of its groups waits in the reader until the node takes it: the reader never waits for the node, and
# each frame says everything, so a newer one replaces one that is still owed. Every frame that arrives (a ping too)
# tries again.
def handed(config: Types.Config, owed: Optional[Types.Msg]) -> Optional[Types.Msg]
  case owed
    some(message) -> kept_if_refused(message, Actor.cast(config.node, message, 0))
    none -> none
  end
end

def kept_if_refused(message: Types.Msg, cast: Result[Void]) -> Optional[Types.Msg]
  case cast
    ok(_) -> none
    error(_) -> some(message)
  end
end

# The reader never waits for the node: a mail goes to the node at once or is dropped and counted (at most once). Only
# mails go through the node; the frames of the heartbeat are for the link alone.
def deliver(config: Types.Config, peer: Types.Peer, mailbox: String, body: Bytes) -> Void
  case Actor.cast(config.node, Types.Msg.Deliver(peer.name, mailbox, body), 0)
    ok(_) -> nil
    error(_) -> _ = config.counts.add(Types.DROPPED, 1)
  end
end

# The client dialed a node, maybe by its name (`expected`): with a name, the transcript uses it and never the name in
# the challenge, so a node that answers under another name fails the proof.
def client_handshake(
  config: Types.Config,
  socket: TCP.Socket,
  endpoint: Types.Endpoint,
  deadline: Int,
  nonce: Bytes,
) -> Result[Types.Peer]
  hello = try Wire.encode(Types.Message.Hello(config.name, nonce, some(config.max_frame_bytes)))
  try send(socket, Wire.preamble() + hello, deadline)
  try Wire.check_preamble(try read_exact(socket, PREAMBLE_BYTES, deadline, none))
  case try read_message(socket, Types.PRE_AUTH_MAX_FRAME_BYTES, deadline, none)
    Types.Message.Challenge(server, server_nonce, server_proof) ->
      name = endpoint.node
      if name.empty?
        name = server
      end

      session = try Handshake.session(config.name, name, nonce, server_nonce)
      proof = try Handshake.answer(config.cookie, session, server_proof)
      try send(socket, try Wire.encode(proof), deadline)
      said = try expect_welcome(socket, deadline)
      ok(
        Types.Peer(
          name: name,
          dialer: config.name,
          endpoint: Endpoint.key(endpoint),
          link: Task.current(),
          socket: socket,
          max_frame_bytes: link_limit(config, said),
        ),
      )
    _ -> out_of_order()
  end
end

def server_handshake(config: Types.Config, socket: TCP.Socket, deadline: Int) -> Result[Types.Peer]
  try send(socket, Wire.preamble(), deadline)
  try Wire.check_preamble(try read_exact(socket, PREAMBLE_BYTES, deadline, none))
  case try read_message(socket, Types.PRE_AUTH_MAX_FRAME_BYTES, deadline, none)
    Types.Message.Hello(client, client_nonce, said) ->
      try not_itself(config, client, client_nonce)
      session = try Handshake.session(client, config.name, client_nonce, Handshake.fresh_nonce())
      try send(socket, try Wire.encode(Handshake.challenge(config.cookie, session)), deadline)
      case try read_message(socket, Types.PRE_AUTH_MAX_FRAME_BYTES, deadline, none)
        Types.Message.Proof(proof) ->
          welcome = try Handshake.accept(config.cookie, session, proof, config.max_frame_bytes)
          try send(socket, try Wire.encode(welcome), deadline)
          ok(
            Types.Peer(
              name: client,
              dialer: client,
              endpoint: "",
              link: Task.current(),
              socket: socket,
              max_frame_bytes: link_limit(config, said),
            ),
          )
        _ -> out_of_order()
      end

    _ -> out_of_order()
  end
end

# A hello of the name of this node with the nonce of a dial of this node is the node dialing itself: the dial is told,
# and nothing is counted as refused. A hello of that name with another nonce is another node that took the name.
def not_itself(config: Types.Config, client: String, client_nonce: Bytes) -> Result[Void]
  mark = mark(client_nonce)
  return ok() if client != config.name or not config.counts.has_key?(mark)

  config.counts.put(mark, ITSELF)
  closed("the node dialed itself")
end

# The frame limit that the server said in its welcome.
def expect_welcome(socket: TCP.Socket, deadline: Int) -> Result[Optional[Int]]
  case try read_message(socket, Types.PRE_AUTH_MAX_FRAME_BYTES, deadline, none)
    Types.Message.Welcome(said) -> ok(said)
    _ -> out_of_order()
  end
end

# A frame over the limit of the peer would make it close the link, so the link takes the smaller limit. A peer before
# 0.6.0 says none, and gets this node's, as it did then.
def link_limit(config: Types.Config, said: Optional[Int]) -> Int
  [config.max_frame_bytes, said.unwrap_or(config.max_frame_bytes)].min.unwrap!
end

def out_of_order[T]() -> Result[T]
  error("cluster: a frame that is not the next one of the handshake", kind: Types.PROTOCOL)
end

def closed[T](message: String) -> Result[T] = error("cluster: #{message}", kind: Types.CLOSED)

# The time left until the deadline, in milliseconds.
def left(deadline: Int) -> Result[Int]
  remaining = deadline - Time.monotonic_ms()
  return closed("the handshake took too long") if remaining <= 0

  ok(remaining)
end

def send(socket: TCP.Socket, bytes: Bytes, deadline: Int) -> Result[Void]
  case TCP.send_bytes(socket, bytes, try left(deadline))
    ok(_) -> ok()
    error(_) -> closed("the connection ended")
  end
end

# `count` bytes, from as many reads as it takes. A deadline of 0 waits with no limit (a link that is up), and `seen`,
# when there is one, gets the time of each chunk.
def read_exact(socket: TCP.Socket, count: Int, deadline: Int, seen: Optional[ATS[String, Int]]) -> Result[Bytes]
  parts: List[Bytes] = []
  have = 0
  while have < count
    got = try read_some(socket, count - have, deadline)
    return closed("the connection ended") if got.empty?

    touch(seen)

    parts = parts.push(got)
    have += got.size
  end

  ok(Bytes.concat(parts))
end

def touch(seen: Optional[ATS[String, Int]]) -> Void
  case seen
    some(table) -> table.put(SEEN, Time.monotonic_ms())
    none -> nil
  end
end

def read_some(socket: TCP.Socket, count: Int, deadline: Int) -> Result[Bytes]
  return wrap(TCP.recv_bytes(socket, count)) if deadline == 0

  wrap(TCP.recv_bytes(socket, count, try left(deadline)))
end

def wrap(read: Result[Bytes]) -> Result[Bytes]
  case read
    ok(bytes) -> ok(bytes)
    error(_) -> closed("the connection ended")
  end
end

# One frame: its length is checked against `limit` before the body is read.
def read_message(
  socket: TCP.Socket,
  limit: Int,
  deadline: Int,
  seen: Optional[ATS[String, Int]],
) -> Result[Types.Message]
  header = try read_exact(socket, HEADER_BYTES, deadline, seen)
  length = try Wire.frame_length(header, limit)
  Wire.decode(try read_exact(socket, length, deadline, seen))
end
