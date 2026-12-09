import Log from "../src/core/log"
import Memnet from "../src/adapters/memnet"
import Memstore from "../src/adapters/memstore"
import Raft from "../src/raft"
import Ticks from "../src/adapters/ticks"
import Types from "../src/types"

# The memory network, the memory disk and the manual ticks, alone: what a member relies on of each.
private

def entry(index: Int, term: Int) -> Types.Entry
  Types.Entry(index: index, term: term, kind: Types.EntryKind.Noop, data: Bytes.from_list([]).unwrap!)
end

def terms(store: Memstore.Store) -> List[Int] = Log.to_list(Memstore.saved(store).log).map(->(e) { e.term })

def test_a_write_cuts_the_log_and_appends_in_one_step_and_reports_when_it_is_whole() -> Result[Void]
  store = Memstore.new()
  disk = Memstore.storage(store)
  reports: ATS[String, Int] = ATS.new()
  done = -> { _ = reports.add("done", 1) }
  try disk.write.call(none, [entry(1, 1), entry(2, 1), entry(3, 2)], done)
  try Test.eq(terms(store), [1, 1, 2])
  try disk.write.call(some(1), [entry(2, 3)], done)
  try Test.eq(terms(store), [1, 3])
  try disk.write.call(some(0), [], done)
  try Test.eq(terms(store), [])
  try disk.save_vote.call(4, some("b"))
  try Test.eq(Memstore.saved(store).term, 4)
  try Test.eq(Memstore.saved(store).voted_for, some("b"))
  try Test.eq(reports.get("done").unwrap!, 3)
  Test.eq(try disk.load.call(), Memstore.saved(store))
end

def kind_of[T](result: Result[T]) -> String
  case result
    ok(_) -> "ok"
    error(e) -> e.kind
  end
end

def test_the_network_hands_a_message_to_the_member_at_the_address_and_loses_the_others() -> Result[Void]
  net = Memnet.new(100)
  a = Memnet.transport(net, "a")
  b = Memnet.transport(net, "b")
  heard: ATS[String, Int] = ATS.new()
  try b.listen.call(
    ->(bytes: Bytes) {
      _ = heard.add("bytes", bytes.size)
      ok()
    },
  )

  small = Bytes.from_list(List.repeat(1, 40)).unwrap!
  try a.send.call("b", small)
  try Test.eq(heard.get("bytes").unwrap!, 40)
  try Test.eq(kind_of(a.send.call("nobody", small)), Raft.CLOSED)
  try Test.eq(kind_of(a.send.call("b", Bytes.from_list(List.repeat(1, 101)).unwrap!)), Raft.TOO_LARGE)
  try Test.eq(kind_of(Memnet.transport(net, "b").listen.call(->(_bytes: Bytes) { ok() })), Raft.ARGUMENT)
  b.close.call()
  Test.eq(kind_of(a.send.call("b", small)), Raft.CLOSED)
end

def test_settle_waits_for_the_messages_on_their_way_and_gives_up_when_one_never_ends() -> Result[Void]
  clock = Raft.manual(50)
  try clock.settle.call()
  Ticks.began(clock.ticks, "a")
  try Test.eq(kind_of(clock.settle.call()), Raft.TIMEOUT)
  Ticks.ended(clock.ticks, "a")
  try clock.settle.call()
  clock.advance.call(3)
end

def test_a_member_that_is_stopped_twice_gives_an_answer_the_second_time() -> Result[Void]
  clock = Raft.manual()
  machine = Raft.Machine(
    init: -> { 0 },
    apply: ->(state: Int, command: Bytes) { Raft.Applied(state: state, reply: command) },
  )

  member = try Raft.start(
    Raft.Config(members: ["a"]),
    machine,
    Memnet.transport(Memnet.new(), "a"),
    Memstore.storage(Memstore.new()),
    clock.ticks,
  )

  try Raft.stop(member)
  Test.eq(Raft.stop(member).ok?, true)
end
