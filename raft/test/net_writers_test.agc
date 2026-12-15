import Cluster from "pkg/cluster/cluster"
import Keeper from "../src/adapters/keeper"
import Net from "../src/adapters/net"
import Raft from "../src/raft"
import Sites from "sites"

# Who owns the writers of the transport, and how they end. A member sends from its own task, which can be cancelled in
# the middle of anything: the writer that its first message made, and every other send, must not depend on it. Real
# sockets; nothing waits for a time but a deadline, except the idle time of the last test.
private

SENDS = 120
RACE_SENDS = 1_500

struct Job
  net: Net.Net
  to: String
  bytes: Bytes
end

struct Count
  net: Net.Net
  sent: ATS[String, Int]
end

struct Drain
  inbox: Channel[Cluster.Delivery]
  heard: ATS[String, Int]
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

# Sends until the transport is closed to it, and counts the sends that were taken.
def send_until_closed(job: Count) -> Result[Void]
  transport = Net.transport(job.net, "raft")
  for n in 1..RACE_SENDS
    if transport.send.call("c", "x".bytes).ok?
      _ = job.sent.add("taken", 1)
    else
      _ = job.sent.add("refused", 1)
      break
    end

    if n % 20 == 0
      Task.sleep(1)
    end
  end

  ok()
end

def drain(job: Drain) -> Result[Void]
  while job.heard.get("done").unwrap_or(0) == 0
    if job.inbox.recv(20).ok?
      _ = job.heard.add("heard", 1)
    end
  end

  ok()
end

# Stop while four tasks are sending: every message that a send took is written (the peer has it), refused by `cluster`,
# or dropped and counted, and a send after the stop is refused. At most one more is counted than was taken: the one
# that the writer was writing when it was cancelled. The race is tried a few times, on the same node and peer.
def race_the_stop(a: Cluster.Node, c: Peer) -> Result[Void]
  net = try Net.start(a, [])
  counts: ATS[String, Int] = ATS.new()
  heard: ATS[String, Int] = ATS.new()
  drainer = Task.spawn(&drain, Drain(inbox: c.inbox, heard: heard))
  senders = (0...4).map(->(_k: Int) { Task.spawn(&send_until_closed, Count(net: net, sent: counts)) })
  Task.sleep(20)
  dropped_before = Cluster.dropped(c.node)
  Net.stop(net)
  for sender in senders
    _ = Task.await(sender)
  end

  taken = counts.get("taken").unwrap_or(0)
  try Test.assert(counts.get("refused").unwrap_or(0) > 0, "no send raced the stop")
  try Test.eq(Net.writers(net), [])
  accounted = -> {
    stats = Net.stats(net)
    heard.get("heard").unwrap_or(0) + Cluster.dropped(c.node) - dropped_before + stats.failed + stats.dropped
  }

  try Sites.eventually("every message to be accounted for", -> { ok(accounted.call() >= taken) })
  Task.sleep(100)
  try Test.assert(accounted.call() <= taken + 1, "#{taken} taken, #{accounted.call()} accounted for")
  heard.put("done", 1)
  _ = Task.await(drainer)
  ok()
end

def test_sends_that_race_the_stop_are_all_accounted_for() -> Result[Void]
  before = Task.pending_count()
  a = try Sites.node("a")
  c = try peer("c")
  try Sites.link(a, c.node)
  for _ in 1..4
    try race_the_stop(a, c)
  end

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

def test_a_capacity_out_of_range_or_an_idle_time_under_one_is_refused() -> Result[Void]
  before = Task.pending_count()
  a = try Sites.node("a")
  try Test.eq(Sites.kind_of(Net.start(a, [], Net.MAX_QUEUE + 1, 1_000)), Raft.ARGUMENT)
  try Test.eq(Sites.kind_of(Net.start(a, [], 32, 0)), Raft.ARGUMENT)
  try Test.eq(Sites.kind_of(Net.start(a, [], 0, 1_000)), Raft.ARGUMENT)
  try Test.eq(Sites.kind_of(Net.start(a, [], 32, -5)), Raft.ARGUMENT)
  try Cluster.stop(a, 5_000)
  Sites.quiet(before)
end

# A writer ends once its peer had nothing for the idle time, and a message that comes while it ends waits for it and
# goes to the next one: sent every few ms around the idle time, every message arrives, once and in order, and the
# writers that ended were more than one.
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

# A keeper that only waits for the stop, as one that is busy does: it leaves its loop when the flag is set.
def wait_for_the_flag(counts: ATS[String, Int]) -> Result[Void]
  while not counts.has_key?(Keeper.STOPPING)
    Task.sleep(5)
  end

  ok()
end

# The channel to the keeper is full and nobody reads it: the sends over its bound are dropped and counted, each one ok,
# and `stop` does not wait for room to tell the keeper (the flag ends it), then counts the ones that were in the
# channel.
def test_the_sends_over_the_bound_are_dropped_and_stop_does_not_wait_for_room_in_a_full_channel() -> Result[Void]
  before = Task.pending_count()
  a = try Sites.node("a")
  real = try Net.start(a, [])
  ops: Channel[Keeper.Op] = Channel.new(Keeper.WAITING)
  keeper = Task.spawn(&wait_for_the_flag, real.counts)
  net = real.with(ops: ops, keeper: keeper)
  transport = Net.transport(net, "raft")
  for _ in 1..(Keeper.WAITING + 6)
    try transport.send.call("c", "x".bytes)
  end

  try Test.eq(Net.stats(net).dropped, 6)
  started = Time.monotonic_ms()
  Net.stop(net)
  try Test.assert(Time.monotonic_ms() - started < 1_000, "stop waited for room in a full channel")
  try Test.eq(Net.stats(net).dropped, Keeper.WAITING + 6)
  try Test.eq(Sites.kind_of(transport.send.call("c", "x".bytes)), Raft.CLOSED)
  # The keeper and the writers of the real transport are still there: it is stopped too.
  Net.stop(real)
  try Cluster.stop(a, 5_000)
  Sites.quiet(before)
end

# One of the two tasks of the transport is gone: nothing is sent, no member starts on it, and `stop` ends the rest.
def refuses_all(a: Cluster.Node, net: Net.Net, before: Int) -> Result[Void]
  transport = Net.transport(net, "raft")
  try Test.eq(Net.alive?(net), false)
  try Test.eq(Sites.kind_of(transport.send.call("b", "x".bytes)), Raft.CLOSED)
  try Test.eq(Sites.kind_of(transport.listen.call(->(_bytes: Bytes) { ok() })), Raft.CLOSED)
  Net.stop(net)
  try Test.eq(Net.writers(net), [])
  try Cluster.stop(a, 5_000)
  Sites.quiet(before)
end

def test_a_transport_whose_keeper_ended_refuses_sends_and_members_and_lists_no_writer() -> Result[Void]
  before = Task.pending_count()
  a = try Sites.node("a")
  net = try Net.start(a, ["b"])
  try Test.eq(Net.writers(net), ["b"])
  Task.cancel(net.keeper)
  _ = Task.await(net.keeper)
  try Test.eq(Net.writers(net), [])
  refuses_all(a, net, before)
end

def test_a_transport_whose_pump_ended_refuses_sends_and_members() -> Result[Void]
  before = Task.pending_count()
  a = try Sites.node("a")
  net = try Net.start(a, ["b"])
  Task.cancel(net.pump)
  _ = Task.await(net.pump)
  refuses_all(a, net, before)
end
