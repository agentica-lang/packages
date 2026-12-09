## The conformance suite: the cases that every `Storage` must pass, run against a storage that the caller makes. A
## package or a program that writes its own storage has one test that calls `run_all` with a `Maker` and fails with
## `failures(outcomes)`, so a storage that moves to a newer `raft` runs the new cases with no change. The memory store
## and the disk store of this package pass it (test/storage_test.agc).
##
## The suite asks a `Maker` for a `Place`, a fresh empty place that a storage can be opened over again and again, as a
## restart does, and removes it when the case ends. A case opens a storage, closes it and may open another one over the
## same place: what one wrote and closed, the next loads.
##
## What the cases hold a storage to: a new place loads nothing; the vote of `save_vote` is what `load` gives; a `write`
## that returned is in what `load` gives, in order, after a cut of the log; the `done` of each write is called once, in
## the order of the writes, before `close` returns; `close` may be called again; a `write` or a `save_vote` after it is
## `raft.closed` and calls no `done`; a batch over 1 MiB is whole; and what was written is there after a close and a
## new storage over the same place.

import Log from "core/log"
import Ports from "ports"
import Types from "types"

## A place for storages: `open` makes a storage over it (the first time over an empty place), and `remove` frees it.
struct Place
  open: Fn[Result[Ports.Storage]]
  remove: Fn[Void]
end

## Makes a fresh, empty place.
type Maker = Fn[Result[Place]]

enum Status
  Passed
  Failed(String)
end

struct Outcome
  name: String
  status: Status
end

## The names of the cases, in the order `run_all` runs them.
def names() -> List[String] = cases().map(->(item) { item.name })

## Runs one case by name. It gives `ok` when the case passes and its error when it fails; a name that is not a case is
## `raft.argument`.
def run(name: String, make: Maker) -> Result[Void]
  case cases().find(->(item) { item.name == name })
    ok(item) -> report(Outcome(name: name, status: execute(item, make)))
    error(_) -> error("conformance: there is no case #{name}", kind: Types.ARGUMENT)
  end
end

## Runs every case, each on a fresh place.
def run_all(make: Maker) -> List[Outcome]
  cases().map(->(item) { Outcome(name: item.name, status: execute(item, make)) })
end

## The names of the cases that failed.
def failed(outcomes: List[Outcome]) -> List[String]
  outcomes.filter(->(outcome) { failed?(outcome) }).map(->(outcome) { outcome.name })
end

## The cases that failed, one line each, with what went wrong; empty when none did.
def failures(outcomes: List[Outcome]) -> String = outcomes.map(&line).filter(->(text) { text != "" }).join("\n")

private

# A batch over 1 MiB, which a disk writes in more than one call.
BIG = 1_572_864
MEDIUM = 700_000
WRITES = 30

struct Case
  name: String
  body: Fn[Place, Result[Void]]
end

def cases() -> List[Case]
  [
    Case(name: "a new place loads nothing", body: &loads_nothing),
    Case(name: "a vote is what load gives", body: &keeps_the_vote),
    Case(name: "written entries are loaded in order", body: &loads_what_was_written),
    Case(name: "a write cuts the log after an index and appends", body: &cuts_and_appends),
    Case(name: "each write is reported once, in the order of the writes", body: &reports_in_order),
    Case(name: "what was written is there after a close and a new storage", body: &survives_a_reopen),
    Case(name: "close can be called again", body: &closes_twice),
    Case(name: "a call after close is raft.closed", body: &refuses_after_close),
    Case(name: "a batch over 1 MiB is whole", body: &holds_a_big_batch),
  ]
end

def execute(item: Case, make: Maker) -> Status
  case make.call()
    ok(place) ->
      result = item.body.call(place)
      place.remove.call()
      case result
        ok(_) -> Status.Passed
        error(e) -> Status.Failed("#{e.kind}: #{e.message}")
      end

    error(e) -> Status.Failed("the place was not made: #{e.message}")
  end
end

def failed?(outcome: Outcome) -> Bool
  case outcome.status
    Status.Failed(_) -> true
    Status.Passed -> false
  end
end

def line(outcome: Outcome) -> String
  case outcome.status
    Status.Failed(why) -> "#{outcome.name}: #{why}"
    Status.Passed -> ""
  end
end

def report(outcome: Outcome) -> Result[Void]
  case outcome.status
    Status.Failed(why) -> error("conformance: #{outcome.name}: #{why}", kind: "conformance.failed")
    Status.Passed -> ok()
  end
end

def expect(holds: Bool, what: String) -> Result[Void]
  return ok() if holds

  error("expected #{what}", kind: "conformance.failed")
end

def entry(index: Int, term: Int, size: Int = 3) -> Types.Entry
  data = Bytes.concat(List.repeat(Bytes.from_list([index % 256]).unwrap!, size))
  Types.Entry(index: index, term: term, kind: Types.EntryKind.Command, data: data)
end

def entries(first: Int, last: Int, term: Int) -> List[Types.Entry]
  (first..last).map(->(index) { entry(index, term) })
end

def kind_of[T](result: Result[T]) -> String
  case result
    ok(_) -> "ok"
    error(e) -> e.kind
  end
end

# The storage is closed when the body ends, whatever it gave.
def using(place: Place, body: Fn[Ports.Storage, Result[Void]]) -> Result[Void]
  disk = try place.open.call()
  result = body.call(disk)
  disk.close.call()
  result
end

def log_of(disk: Ports.Storage) -> Result[List[Types.Entry]] = ok(Log.to_list((try disk.load.call()).log))

def nothing() -> Fn[Void] = -> { nil }

def loads_nothing(place: Place) -> Result[Void]
  using(
    place,
    ->(disk: Ports.Storage) {
      saved = try disk.load.call()
      try expect(saved.term == 0 and saved.voted_for == none, "term 0 and no vote in a new place")
      expect(Log.last_index(saved.log) == 0, "no entries in a new place")
    },
  )
end

def keeps_the_vote(place: Place) -> Result[Void]
  using(
    place,
    ->(disk: Ports.Storage) {
      try disk.save_vote.call(3, some("b"))
      saved = try disk.load.call()
      try expect(saved.term == 3 and saved.voted_for == some("b"), "term 3 and the vote for b")
      try disk.save_vote.call(4, none)
      again = try disk.load.call()
      expect(again.term == 4 and again.voted_for == none, "term 4 and no vote")
    },
  )
end

def loads_what_was_written(place: Place) -> Result[Void]
  using(
    place,
    ->(disk: Ports.Storage) {
      try disk.write.call(none, entries(1, 3, 1), nothing())
      try expect(try log_of(disk) == entries(1, 3, 1), "the three entries")
      try disk.write.call(none, entries(4, 5, 2), nothing())
      expect(try log_of(disk) == entries(1, 3, 1) + entries(4, 5, 2), "the five entries")
    },
  )
end

def cuts_and_appends(place: Place) -> Result[Void]
  using(
    place,
    ->(disk: Ports.Storage) {
      try disk.write.call(none, entries(1, 4, 1), nothing())
      try disk.write.call(some(2), entries(3, 4, 2), nothing())
      try expect(try log_of(disk) == entries(1, 2, 1) + entries(3, 4, 2), "the log cut after 2 and appended")
      try disk.write.call(some(3), [], nothing())
      try expect(try log_of(disk) == entries(1, 2, 1) + entries(3, 3, 2), "the log cut after 3")
      try disk.write.call(some(0), entries(1, 1, 3), nothing())
      expect(try log_of(disk) == entries(1, 1, 3), "the log cut after 0 and appended")
    },
  )
end

def reports_in_order(place: Place) -> Result[Void]
  reports: Channel[Int] = Channel.new()
  disk = try place.open.call()
  for n in 1..WRITES
    try disk.write.call(none, [entry(n, 1)], -> { _ = reports.send(n, 0) })
  end

  disk.close.call()
  reported: List[Int] = []
  while true
    got = reports.recv(0)
    break if not got.ok?

    reported = reported.push(got.unwrap!)
  end

  expect(reported == (1..WRITES).to_a, "each write reported once, in order, by the time close returns")
end

def survives_a_reopen(place: Place) -> Result[Void]
  try using(
    place,
    ->(disk: Ports.Storage) {
      try disk.write.call(none, entries(1, 4, 1), nothing())
      try disk.write.call(some(3), entries(4, 5, 2), nothing())
      disk.save_vote.call(2, some("a"))
    },
  )

  using(
    place,
    ->(disk: Ports.Storage) {
      saved = try disk.load.call()
      try expect(saved.term == 2 and saved.voted_for == some("a"), "the vote after a reopen")
      expect(Log.to_list(saved.log) == entries(1, 3, 1) + entries(4, 5, 2), "the log after a reopen")
    },
  )
end

def closes_twice(place: Place) -> Result[Void]
  disk = try place.open.call()
  disk.close.call()
  disk.close.call()
  using(
    place,
    ->(again: Ports.Storage) { expect(Log.last_index((try again.load.call()).log) == 0, "a place to open again") },
  )
end

def refuses_after_close(place: Place) -> Result[Void]
  reports: Channel[Int] = Channel.new()
  disk = try place.open.call()
  disk.close.call()
  try expect(
    kind_of(disk.write.call(none, [entry(1, 1)], -> { _ = reports.send(1, 0) })) == Types.CLOSED,
    "a write after close",
  )

  try expect(kind_of(disk.save_vote.call(1, none)) == Types.CLOSED, "a vote after close")
  expect(reports.empty?, "no report for a write that was refused")
end

def holds_a_big_batch(place: Place) -> Result[Void]
  block = Bytes.from_list(List.repeat(9, 1_000)).unwrap!
  big = [
    entry(1, 1, MEDIUM),
    entry(2, 1, MEDIUM),
    entry(3, 2, MEDIUM),
    Types.Entry(index: 4, term: 2, kind: Types.EntryKind.Command, data: Bytes.concat(List.repeat(block, BIG / 1_000))),
  ]

  try using(
    place,
    ->(disk: Ports.Storage) {
      try disk.write.call(none, big, nothing())
      expect(try log_of(disk) == big, "a batch of 4 entries over 3 MiB")
    },
  )

  using(place, ->(disk: Ports.Storage) { expect(try log_of(disk) == big, "the same batch after a reopen") })
end
