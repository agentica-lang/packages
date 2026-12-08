import Cluster from "pkg/cluster/cluster"
import Memstore from "../src/memstore"
import Net from "../src/net"
import Raft from "../src/raft"
import Registry from "../src/registry"
import Rpc from "../src/rpc"
import Sites from "sites"

# The transport on `cluster`: the routing of a delivery to the member of its group, the frame that a message of the
# largest size fits, an outbox that never holds the sender, the link that comes up, and the end of the transport.
private

def envelope(group: String, from: String) -> Bytes
  message = Rpc.Message.Voted(Rpc.VoteReply(term: 1, granted: true))
  Rpc.encode(Rpc.Envelope(group: group, from: from, message: message)).unwrap!
end

def delivery(from: String, body: Bytes) -> Cluster.Delivery
  Cluster.Delivery(from: from, mailbox: Net.MAILBOX, body: body)
end

# An inbox that counts what it is given, by the name `heard`.
def inbox(heard: ATS[String, Int], name: String, answer: Result[Void]) -> Fn[Bytes, Result[Void]]
  ->(_bytes: Bytes) {
    _ = heard.add(name, 1)
    answer
  }
end

def test_a_delivery_goes_to_the_member_of_its_group_and_to_no_one_else() -> Result[Void]
  heard: ATS[String, Int] = ATS.new()
  groups: Registry.Registry[Fn[Bytes, Result[Void]]] = Registry.new()
  _ = Registry.put_new(groups, "one", inbox(heard, "one", ok()))
  _ = Registry.put_new(groups, "two", inbox(heard, "two", ok()))
  _ = Registry.put_new(groups, "full", inbox(heard, "full", error("full", kind: Raft.BUSY)))

  try Net.route(groups, delivery("a", envelope("two", "a")))
  try Test.eq(heard.to_map, {"two": 1})
  try Net.route(groups, delivery("a", envelope("one", "a")))
  try Test.eq(heard.to_map, {"one": 1, "two": 1})
  # The member that cannot take a message gives its own error, which the transport counts as lost.
  try Test.eq(Sites.kind_of(Net.route(groups, delivery("a", envelope("full", "a")))), Raft.BUSY)
  # A group that nobody holds here, a message that names another sender, and bytes that are not a message.
  try Test.eq(Sites.kind_of(Net.route(groups, delivery("a", envelope("lost", "a")))), Raft.CLOSED)
  try Test.eq(Sites.kind_of(Net.route(groups, delivery("b", envelope("one", "a")))), Raft.ARGUMENT)
  try Test.eq(Sites.kind_of(Net.route(groups, delivery("a", "no message".bytes))), Raft.CORRUPT)
  Test.eq(heard.to_map, {"full": 1, "one": 1, "two": 1})
end

def test_close_may_be_called_twice_and_after_the_member_is_gone_and_a_member_starts_again() -> Result[Void]
  before = Task.pending_count()
  node = try Sites.node("a")
  net = try Net.start(node, ["b"])
  store = Memstore.new()
  clock = Raft.manual()
  start = -> {
    Raft.start(
      Raft.Config(members: ["a"]),
      Raft.Machine(init: -> { 0 }, apply: ->(n: Int, _c: Bytes) { Raft.Applied(state: n, reply: "ok".bytes) }),
      Net.transport(net, "raft"),
      Memstore.storage(store),
      clock.ticks,
    )
  }

  member = try start.call()
  # One member to a group on a node.
  try Test.eq(Sites.kind_of(Net.transport(net, "raft").listen.call(->(_bytes: Bytes) { ok() })), Raft.ARGUMENT)
  try Raft.stop(member)
  transport = Net.transport(net, "raft")
  transport.close.call()
  transport.close.call()
  # The address is free: the same member starts again, and a second stop of the first one is an answer, not a crash.
  again = try start.call()
  try Test.eq(Raft.stop(member).ok?, true)
  try Raft.stop(again)

  Net.stop(net)
  Net.stop(net)
  transport.close.call()
  try Test.eq(Sites.kind_of(transport.send.call("b", "late".bytes)), Raft.CLOSED)
  try Test.eq(Sites.kind_of(transport.listen.call(->(_bytes: Bytes) { ok() })), Raft.CLOSED)
  try Cluster.stop(node, 5_000)
  try Sites.eventually("no task left", -> { ok(Task.pending_count() == before) })
  ok()
end

def test_a_message_of_the_largest_size_fits_a_frame_and_a_larger_one_is_refused() -> Result[Void]
  sender = try Sites.node("a", 1_024)
  taker = try Sites.node("b", 1_024)
  inbox: Channel[Cluster.Delivery] = Channel.new(8)
  try Cluster.register(taker, Net.MAILBOX, inbox.address, ->(delivery: Cluster.Delivery) { delivery })
  net = try Net.start(sender, ["b"])
  try Sites.link(sender, taker)
  transport = Net.transport(net, "raft")

  full = Bytes.from_list(List.repeat(7, transport.max_bytes)).unwrap!
  over = Bytes.from_list(List.repeat(7, transport.max_bytes + 1)).unwrap!
  try transport.send.call("b", "first".bytes)
  try transport.send.call("b", full)
  try transport.send.call("b", "last".bytes)
  try Test.eq(String.from_bytes(inbox.recv(Sites.WAIT_MS).unwrap!.body).unwrap!, "first")
  try Test.eq(inbox.recv(Sites.WAIT_MS).unwrap!.body.size, transport.max_bytes)
  try Test.eq(String.from_bytes(inbox.recv(Sites.WAIT_MS).unwrap!.body).unwrap!, "last")
  try Test.eq(Sites.kind_of(transport.send.call("b", over)), Raft.TOO_LARGE)
  try Test.eq(Sites.kind_of(transport.send.call("nobody", "x".bytes)), Raft.CLOSED)
  Net.stop(net)
  try Cluster.stop(sender, 5_000)
  Cluster.stop(taker, 5_000)
end

def test_a_peer_that_is_not_there_never_holds_the_sender_and_every_message_is_counted_once() -> Result[Void]
  node = try Sites.node("a")
  net = try Net.start(node, ["b"], 4)
  transport = Net.transport(net, "raft")
  for _ in 1..1_000
    try transport.send.call("b", "ping".bytes)
  end

  try Sites.eventually(
    "every message to be dropped or refused",
    -> {
      stats = Net.stats(net)
      ok(stats.dropped + stats.failed == 1_000)
    },
  )

  Net.stop(net)
  Cluster.stop(node, 5_000)
end

def test_a_delivery_over_the_wire_reaches_the_member_of_its_group_and_a_peer_that_comes_up_is_announced() -> Result[Void]
  receiver = try Sites.node("a")
  sender = try Sites.node("b")
  net = try Net.start(receiver, ["b"])
  transport = Net.transport(net, "raft")
  heard: Channel[Bytes] = Channel.new(8)
  try transport.listen.call(->(bytes: Bytes) { heard.send(bytes, 0) })
  ups: Channel[String] = Channel.new(8)
  transport.watch.call(->(peer: String) { _ = ups.send(peer, 0) })
  try Sites.link(sender, receiver)
  try Test.eq(ups.recv(Sites.WAIT_MS), ok("b"))

  try Cluster.send(sender, "a", Net.MAILBOX, envelope("other", "b"))
  try Cluster.send(sender, "a", Net.MAILBOX, envelope("raft", "b"))
  try Test.eq(heard.recv(Sites.WAIT_MS), ok(envelope("raft", "b")))
  try Test.eq(Net.stats(net).lost, 1)
  transport.close.call()
  Net.stop(net)
  try Cluster.stop(sender, 5_000)
  Cluster.stop(receiver, 5_000)
end
