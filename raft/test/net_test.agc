import Cluster from "pkg/cluster/cluster"
import Memstore from "../src/adapters/memstore"
import Net from "../src/adapters/net"
import Raft from "../src/raft"
import Registry from "../src/adapters/registry"
import Rpc from "../src/core/rpc"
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

def held(heard: ATS[String, Int], name: String, answer: Result[Void]) -> Net.Inbox
  Net.Inbox(owner: 0, deliver: inbox(heard, name, answer))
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
  groups: Registry.Registry[Net.Inbox] = Registry.new()
  _ = Registry.put_new(groups, "one", held(heard, "one", ok()))
  _ = Registry.put_new(groups, "two", held(heard, "two", ok()))
  _ = Registry.put_new(groups, "full", held(heard, "full", error("full", kind: Raft.BUSY)))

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
      Raft.Machine(
        init: -> { 0 },
        apply: ->(n: Int, _c: Bytes, _version: Int) { Raft.Applied(state: n, reply: "ok".bytes) },
        snapshot: ->(_n: Int, _version: Int) { "".bytes },
        restore: ->(_bytes: Bytes, _version: Int) { ok(0) },
        version: 0,
      ),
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
  Sites.quiet(before)
end

def test_a_message_of_the_largest_size_fits_a_frame_and_a_larger_one_is_refused() -> Result[Void]
  try fits_at(1_024)
  fits_at(Cluster.MAX_FRAME_BYTES)
end

def fits_at(max_frame_bytes: Int) -> Result[Void]
  before = Task.pending_count()
  sender = try Sites.node("a", max_frame_bytes)
  taker = try Sites.node("b", max_frame_bytes)
  inbox: Channel[Cluster.Delivery] = Channel.new(8)
  try Cluster.register(taker, Net.MAILBOX, inbox.address, ->(delivery: Cluster.Delivery) { delivery })
  net = try Net.start(sender, ["b"])
  try Sites.link(sender, taker)
  transport = Net.transport(net, "raft")
  try Test.eq(transport.max_bytes, max_frame_bytes - Cluster.frame_overhead(Net.MAILBOX))

  full = Bytes.from_list(List.repeat(7, transport.max_bytes)).unwrap!
  over = Bytes.from_list(List.repeat(7, transport.max_bytes + 1)).unwrap!
  try transport.send.call("b", "first".bytes)
  try transport.send.call("b", full)
  try transport.send.call("b", "last".bytes)
  try Test.eq(String.from_bytes(inbox.recv(Sites.WAIT_MS).unwrap!.body).unwrap!, "first")
  try Test.eq(inbox.recv(Sites.WAIT_MS).unwrap!.body.size, transport.max_bytes)
  try Test.eq(String.from_bytes(inbox.recv(Sites.WAIT_MS).unwrap!.body).unwrap!, "last")
  try Test.eq(Sites.kind_of(transport.send.call("b", over)), Raft.TOO_LARGE)
  try Test.eq(Net.stats(net).failed, 0)
  Net.stop(net)
  try Cluster.stop(sender, 5_000)
  try Cluster.stop(taker, 5_000)
  Sites.quiet(before)
end

def test_a_peer_that_is_not_there_never_holds_the_sender_and_every_message_is_counted_once() -> Result[Void]
  before = Task.pending_count()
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

  try Test.eq(Net.alive?(net), true)
  Net.stop(net)
  try Test.eq(Net.alive?(net), false)
  try Cluster.stop(node, 5_000)
  Sites.quiet(before)
end

def test_a_delivery_over_the_wire_reaches_the_member_of_its_group_and_a_peer_that_comes_up_is_announced() -> Result[Void]
  before = Task.pending_count()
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
  try Cluster.stop(receiver, 5_000)
  Sites.quiet(before)
end

def test_the_close_of_a_member_that_is_gone_leaves_the_member_that_took_its_place() -> Result[Void]
  before = Task.pending_count()
  node = try Sites.node("a")
  net = try Net.start(node, ["b"])
  taker = ->(_bytes: Bytes) { ok() }
  old = Net.transport(net, "raft")
  try old.listen.call(taker)
  old.close.call()
  fresh = Net.transport(net, "raft")
  try fresh.listen.call(taker)
  # The old transport closes again, late: the group is still held by the new one.
  old.close.call()
  try Test.eq(Sites.kind_of(Net.transport(net, "raft").listen.call(taker)), Raft.ARGUMENT)
  fresh.close.call()
  try Net.transport(net, "raft").listen.call(taker)
  Net.stop(net)
  try Cluster.stop(node, 5_000)
  Sites.quiet(before)
end

def test_a_net_that_starts_after_its_peers_linked_announces_them_to_a_watcher_that_comes_later() -> Result[Void]
  before = Task.pending_count()
  node = try Sites.node("a")
  peer = try Sites.node("b")
  try Sites.link(peer, node)
  try Sites.eventually("a to see b", -> { ok(Cluster.nodes(node) == ["b"]) })
  net = try Net.start(node, ["b"])
  ups: Channel[String] = Channel.new(8)
  Net.transport(net, "raft").watch.call(->(name: String) { _ = ups.send(name, 0) })
  try Test.eq(ups.recv(Sites.WAIT_MS), ok("b"))
  Net.stop(net)
  try Cluster.stop(node, 5_000)
  try Cluster.stop(peer, 5_000)
  Sites.quiet(before)
end

def test_stop_frees_the_mailbox_and_the_watch_so_a_second_start_hears_each_event_once() -> Result[Void]
  before = Task.pending_count()
  node = try Sites.node("a")
  peer = try Sites.node("b")
  first = try Net.start(node, ["b"])
  Net.stop(first)

  # The mailbox is free: another owner takes it, and the message of a peer goes to that owner and not to the old Net.
  probe: Channel[Cluster.Delivery] = Channel.new(8)
  try Cluster.register(node, Net.MAILBOX, probe.address, ->(delivery: Cluster.Delivery) { delivery })
  try Sites.link(peer, node)
  try Cluster.send(peer, "a", Net.MAILBOX, "hello".bytes)
  try Test.eq(String.from_bytes(probe.recv(Sites.WAIT_MS).unwrap!.body).unwrap!, "hello")
  try Cluster.unregister(node, Net.MAILBOX)

  second = try Net.start(node, ["b"])
  ups: Channel[String] = Channel.new(8)
  Net.transport(second, "raft").watch.call(->(name: String) { _ = ups.send(name, 0) })
  try Test.eq(ups.recv(Sites.WAIT_MS), ok("b"))
  # The watch of the first Net is gone: no event was sent to its closed channel, and the second hears none twice.
  try Test.eq(Cluster.dropped(node), 0)
  # A watcher that comes after the replay hears "b" at once, from the peers that are up: once that is so, the first one
  # has heard "b" from the pump or from its own replay, and a second call would be in `ups` by now.
  marks: Channel[String] = Channel.new(8)
  Net.transport(second, "other").watch.call(->(name: String) { _ = marks.send(name, 0) })
  try Test.eq(marks.recv(Sites.WAIT_MS), ok("b"))
  try Test.eq(ups.recv(0).ok?, false)
  # Stopping the first again leaves the mailbox of the second alone.
  Net.stop(first)
  try Cluster.send(peer, "a", Net.MAILBOX, "not a message".bytes)
  try Sites.eventually("the second Net to get the message", -> { ok(Net.stats(second).lost == 1) })
  Net.stop(second)
  try Cluster.send(peer, "a", Net.MAILBOX, "late".bytes)
  try Sites.eventually("the late message to be dropped", -> { ok(Cluster.dropped(node) == 1) })
  try Cluster.stop(node, 5_000)
  try Cluster.stop(peer, 5_000)
  Sites.quiet(before)
end

# The ways in and out of a group that changes: a name that no group listed gets a task with its first message and loses
# it when it has nothing to send, a joiner that lists nobody answers the member that sent to it, and a name that
# left and
# came back gets a new one. Real sockets; nothing waits for a time but a deadline.
def listening(net: Net.Net, heard: Channel[Bytes]) -> Result[Void]
  Net.transport(net, "raft").listen.call(->(bytes: Bytes) { heard.send(bytes, 0) })
end

def test_a_name_that_no_one_listed_gets_a_task_with_its_first_message_and_loses_it_when_it_has_nothing_to_send() -> Result[Void]
  before = Task.pending_count()
  a = try Sites.node("a")
  c = try Sites.node("c")
  # The nets end the task of a peer that was quiet for 500 ms; `a` lists "b", which does not exist, and `c` lists
  # no one.
  net_a = try Net.start(a, ["b"], 32, 500)
  net_c = try Net.start(c, [], 32, 500)
  at_a: Channel[Bytes] = Channel.new(8)
  at_c: Channel[Bytes] = Channel.new(8)
  try listening(net_a, at_a)
  try listening(net_c, at_c)
  try Sites.link(a, c)
  try Test.eq(Net.writers(net_c), [])

  # Two groups of the node send to the same name: one task, and the messages arrive in the order they were sent.
  one = Net.transport(net_a, "raft")
  two = Net.transport(net_a, "other")
  try one.send.call("c", envelope("raft", "a"))
  try two.send.call("c", envelope("raft", "a"))
  try one.send.call("c", envelope("raft", "a"))
  try Test.eq(Net.writers(net_a), ["b", "c"])
  for _ in 1..3
    try Test.eq(at_c.recv(Sites.WAIT_MS), ok(envelope("raft", "a")))
  end

  # A node that lists no one answers the one that sent to it, and the answer opens its task.
  try Net.transport(net_c, "raft").send.call("a", envelope("raft", "c"))
  try Test.eq(Net.writers(net_c), ["a"])
  try Test.eq(at_a.recv(Sites.WAIT_MS), ok(envelope("raft", "c")))
  try Sites.eventually("every task to end", -> { ok(Net.writers(net_a) == [] and Net.writers(net_c) == []) })

  # The name comes back: a new task for it. Then the node goes away: the message is lost and the task ends again.
  try one.send.call("c", envelope("raft", "a"))
  try Test.eq(at_c.recv(Sites.WAIT_MS), ok(envelope("raft", "a")))
  Net.stop(net_c)
  try Cluster.stop(c, 5_000)
  try one.send.call("c", envelope("raft", "a"))
  try Sites.eventually("the task of the node that left to end", -> { ok(Net.writers(net_a) == []) })
  try Test.eq(Net.alive?(net_a), true)
  Net.stop(net_a)
  try Cluster.stop(a, 5_000)
  Sites.quiet(before)
end
