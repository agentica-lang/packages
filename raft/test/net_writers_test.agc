import Cluster from "pkg/cluster/cluster"
import Net from "../src/adapters/net"
import Raft from "../src/raft"
import Sites from "sites"

# Who owns the writers of the transport, and how they end. A member sends from its own task, which can be cancelled in
# the middle of anything: the writer that its first message made, and every other send, must not depend on it. Real
# sockets; nothing waits for a time but a deadline, except the idle time of the last test.
private

SENDS = 120

struct Job
  net: Net.Net
  to: String
  bytes: Bytes
end

# A peer node that takes the messages of the mailbox `raft` into a channel.
struct Peer
  node: Cluster.Node
  inbox: Channel[Cluster.Delivery]
end

def peer(name: String) -> Result[Peer]
  node = try Sites.node(name)
  inbox: Channel[Cluster.Delivery] = Channel.new(1_024)
  try Cluster.register(node, Net.MAILBOX, inbox.address, ->(delivery: Cluster.Delivery) { delivery })
  ok(Peer(node: node, inbox: inbox))
end

def text(delivery: Cluster.Delivery) -> String = String.from_bytes(delivery.body).unwrap!

def heard(peer: Peer, want: String) -> Result[Void]
  try Test.eq(text(try peer.inbox.recv(Sites.WAIT_MS)), want)
  ok()
end

# Sends once, from this task, and stays until it is cancelled.
def send_once_and_wait(job: Job) -> Result[Void]
  try Net.transport(job.net, "raft").send.call(job.to, job.bytes)
  Task.sleep(60_000)
  ok()
end

# Sends to a name that exists and to one that does not, as fast as it can, until it is cancelled (or has sent as many
# as the steps of a test allow, and waits).
def send_for_ever(job: Job) -> Result[Void]
  transport = Net.transport(job.net, "raft")
  for _ in 1..SENDS
    _ = transport.send.call(job.to, job.bytes)
    _ = transport.send.call("nobody", job.bytes)
  end

  Task.sleep(60_000)
  ok()
end

def test_a_writer_that_a_member_task_made_with_its_first_message_stays_when_that_task_is_cancelled() -> Result[Void]
  before = Task.pending_count()
  a = try Sites.node("a")
  c = try peer("c")
  net = try Net.start(a, [])
  try Sites.link(a, c.node)

  sender = Task.spawn(&send_once_and_wait, Job(net: net, to: "c", bytes: "first".bytes))
  try heard(c, "first")
  Task.cancel(sender)
  _ = Task.await(sender)

  try Net.transport(net, "other").send.call("c", "second".bytes)
  try heard(c, "second")
  try Test.eq(Net.alive?(net), true)
  Net.stop(net)
  try Cluster.stop(a, 5_000)
  try Cluster.stop(c.node, 5_000)
  Sites.quiet(before)
end

def test_senders_that_are_cancelled_in_the_middle_of_a_send_leave_the_others_working() -> Result[Void]
  before = Task.pending_count()
  a = try Sites.node("a")
  c = try peer("c")
  net = try Net.start(a, [])
  try Sites.link(a, c.node)

  for round in 1..20
    senders = (0...3).map(->(_k: Int) { Task.spawn(&send_for_ever, Job(net: net, to: "c", bytes: "x".bytes)) })
    Task.sleep(1 + round % 4)
    for sender in senders
      Task.cancel(sender)
    end

    for sender in senders
      _ = Task.await(sender)
    end
  end

  # The messages of the senders that were not written yet go out, and the inbox of the peer holds only so many.
  while c.inbox.recv(200).ok?
    nil
  end

  # What the cancelled senders sent is theirs to lose; what is sent now arrives, and nothing waits for a lock.
  started = Time.monotonic_ms()
  try Net.transport(net, "raft").send.call("c", "done".bytes)
  try Test.assert(Time.monotonic_ms() - started < 1_000, "a send waited for a lock that a cancelled sender held")
  try Sites.eventually(
    "the last message",
    -> {
      case c.inbox.recv(Sites.WAIT_MS)
        ok(delivery) -> ok(text(delivery) == "done")
        error(_) -> ok(false)
      end
    },
  )

  try Test.eq(Net.alive?(net), true)
  Net.stop(net)
  try Cluster.stop(a, 5_000)
  try Cluster.stop(c.node, 5_000)
  Sites.quiet(before)
end

def test_a_send_to_a_name_that_nobody_listed_and_nobody_answers_is_counted_as_failed() -> Result[Void]
  before = Task.pending_count()
  a = try Sites.node("a")
  net = try Net.start(a, [])
  transport = Net.transport(net, "raft")
  for _ in 1..3
    try transport.send.call("nobody", "ping".bytes)
  end

  try Sites.eventually("the three messages to fail", -> { ok(Net.stats(net).failed == 3) })
  try Test.eq(Net.stats(net).dropped, 0)
  try Test.eq(Net.writers(net), ["nobody"])
  try Test.eq(Sites.kind_of(transport.send.call("a", "ping".bytes)), Raft.CLOSED)
  Net.stop(net)
  try Cluster.stop(a, 5_000)
  Sites.quiet(before)
end

def test_a_capacity_or_an_idle_time_under_one_is_refused() -> Result[Void]
  before = Task.pending_count()
  a = try Sites.node("a")
  try Test.eq(Sites.kind_of(Net.start(a, [], 32, 0)), Raft.ARGUMENT)
  try Test.eq(Sites.kind_of(Net.start(a, [], 0, 1_000)), Raft.ARGUMENT)
  try Test.eq(Sites.kind_of(Net.start(a, [], 32, -5)), Raft.ARGUMENT)
  try Cluster.stop(a, 5_000)
  Sites.quiet(before)
end

# A writer ends once its peer had nothing for the idle time, and a message that comes while it ends waits for it
# and goes
# to the next one: sent every few ms around the idle time, every message arrives, once and in order, and the writers
# that ended were more than one.
def test_a_writer_that_goes_idle_ends_and_the_messages_that_come_around_its_end_arrive_in_order() -> Result[Void]
  before = Task.pending_count()
  a = try Sites.node("a")
  c = try peer("c")
  net = try Net.start(a, [], 32, 25)
  try Sites.link(a, c.node)
  transport = Net.transport(net, "raft")

  try transport.send.call("c", "0".bytes)
  try heard(c, "0")
  try Sites.eventually("the idle writer to end", -> { ok(Net.writers(net) == []) })

  ends = 0
  for n in 1..80
    if Net.writers(net) == []
      ends = ends + 1
    end

    try transport.send.call("c", "#{n}".bytes)

    Task.sleep(20 + n % 11)
  end

  for n in 1..80
    try heard(c, "#{n}")
  end

  try Test.eq(c.inbox.recv(50).ok?, false)
  try Test.eq(Net.stats(net).dropped, 0)
  try Test.eq(Net.stats(net).failed, 0)
  try Test.assert(ends > 0, "the writer never ended while the messages came")
  try Sites.eventually("the idle writer to end", -> { ok(Net.writers(net) == []) })
  Net.stop(net)
  try Cluster.stop(a, 5_000)
  try Cluster.stop(c.node, 5_000)
  Sites.quiet(before)
end
