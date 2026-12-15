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
## the order of the writes (a write with no entries and no cut too), before `close` returns; a write whose entries do
## not follow the log is `raft.argument` and does nothing; `failed` is false; `close` may be called again; a `write`,
## a `save_vote` or a `save_snapshot` after it is `raft.closed` and calls no `done`; a batch over 1 MiB is whole; and
## what was written is there after a close and a new storage over the same place.
##
## A snapshot is what `load` gives with the log after it (`Log.based` at its index), its `machine_version` and its
## `members` included,
## the entries below it are gone for good, a `write` after it carries the indexes that follow it and cannot cut below
## it, a `Tail.Drop` replaces the log whatever it held (a snapshot past the end of the log too), a `Tail.Keep` of a log
## that ends below its index is `raft.argument` (the index alone says what is kept: the term is the caller's business,
## and the base of the log takes the one of the snapshot), it is reported in the order of the writes, and one over
## 1 MiB is whole.
##
## The pair that `save_commit` was given last (a commit index and the removed flag) is what `load` gives after a
## `close` and a new storage, never past the log that `load` gives, and a `save_commit` after `close` changes nothing.
## A storage that keeps none fails that case: the member then starts as one of raft 0.2.0 did.
##
## The `uid` that `load` gives is the same every time, after a close and a new storage too, and is "" always for a
## storage that keeps none (the member is then held by its name, as in raft 0.2.0).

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
    Case(name: "written entries are loaded in order, whatever their kind", body: &loads_what_was_written),
    Case(name: "a load twice gives the same", body: &loads_twice),
    Case(name: "a write cuts the log after an index and appends", body: &cuts_and_appends),
    Case(name: "a write that does not follow the log is raft.argument and does nothing", body: &refuses_a_gap),
    Case(name: "each write is reported once, in the order of the writes, an empty one too", body: &reports_in_order),
    Case(name: "a storage is not failed", body: &is_not_failed),
    Case(name: "what was written is there after a close and a new storage", body: &survives_a_reopen),
    Case(name: "close can be called again", body: &closes_twice),
    Case(name: "a call after close is raft.closed", body: &refuses_after_close),
    Case(name: "a batch over 1 MiB is whole", body: &holds_a_big_batch),
    Case(
      name: "a snapshot is loaded with the entries after it, and the ones below it are gone",
      body: &loads_a_snapshot,
    ),
    Case(name: "a snapshot is reported in the order of the writes", body: &reports_a_snapshot_in_order),
    Case(name: "a write after a snapshot carries the indexes that follow it", body: &writes_after_a_snapshot),
    Case(name: "a snapshot that replaces the log leaves no entry", body: &replaces_the_log),
    Case(name: "a kept tail is told by the index, and the snapshot gives the term", body: &keeps_by_index),
    Case(name: "a snapshot over 1 MiB is whole", body: &holds_a_big_snapshot),
    Case(name: "a snapshot keeps the version of the machine that made it", body: &keeps_the_machine_version),
    Case(name: "a snapshot keeps its members and a config entry its data", body: &keeps_the_members),
    Case(name: "the commit index and the removed flag are what load gives after a close", body: &keeps_the_commit),
    Case(
      name: "the uid is the same after every write of the storage, and after a close and a new storage",
      body: &keeps_the_uid,
    ),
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

def kinded(index: Int, kind: Types.EntryKind) -> Types.Entry
  Types.Entry(index: index, term: 2, kind: kind, data: Bytes.from_list([index]).unwrap!)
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
      try expect(try log_of(disk) == entries(1, 3, 1) + entries(4, 5, 2), "the five entries")
      kinds = [
        kinded(6, Types.EntryKind.Noop),
        kinded(7, Types.EntryKind.Config),
        kinded(8, Types.EntryKind.Command),
        kinded(9, Types.EntryKind.Version),
      ]

      try disk.write.call(none, kinds, nothing())
      expect(
        try log_of(disk) == entries(1, 3, 1) + entries(4, 5, 2) + kinds,
        "a Noop, a Config, a Command and a Version",
      )
    },
  )
end

def loads_twice(place: Place) -> Result[Void]
  using(
    place,
    ->(disk: Ports.Storage) {
      try disk.save_vote.call(2, some("a"))
      try disk.write.call(none, entries(1, 3, 1), nothing())
      first = try disk.load.call()
      second = try disk.load.call()
      try expect(first.term == second.term and first.voted_for == second.voted_for, "the same vote twice")
      expect(Log.to_list(first.log) == Log.to_list(second.log), "the same log twice")
    },
  )
end

def refuses_a_gap(place: Place) -> Result[Void]
  reports: Channel[Int] = Channel.new()
  using(
    place,
    ->(disk: Ports.Storage) {
      # A member loads before it writes: that is when the store learns what the log is.
      try disk.load.call()
      try disk.write.call(none, entries(1, 3, 1), nothing())
      report = -> { _ = reports.send(1, 0) }
      try expect(
        kind_of(disk.write.call(none, [entry(5, 1)], report)) == Types.ARGUMENT,
        "an entry that skips an index",
      )

      try expect(
        kind_of(disk.write.call(none, [entry(4, 1), entry(6, 1)], report)) == Types.ARGUMENT,
        "a batch with a gap",
      )

      try expect(
        kind_of(disk.write.call(some(9), [entry(10, 1)], report)) == Types.ARGUMENT,
        "a cut past the last entry",
      )

      try expect(
        kind_of(disk.write.call(some(1), [entry(3, 1)], report)) == Types.ARGUMENT,
        "an entry that skips after a cut",
      )

      try expect(try log_of(disk) == entries(1, 3, 1), "the log as it was")
      try disk.write.call(none, [entry(4, 1)], nothing())
      expect(
        try log_of(disk) == entries(1, 4, 1) and reports.empty?,
        "the next entry taken and no report of a refused one",
      )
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
  index = 1
  for n in 1..WRITES
    # Every fifth write has no entries and no cut: it is reported in its turn too.
    held: List[Types.Entry] = []
    if n % 5 != 0
      held = [entry(index, 1)]
      index = index + 1
    end

    try disk.write.call(none, held, -> { _ = reports.send(n, 0) })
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

def is_not_failed(place: Place) -> Result[Void]
  disk = try place.open.call()
  try expect(not disk.failed.call(), "a new storage that is not failed")
  try disk.write.call(none, entries(1, 2, 1), nothing())
  try expect(not disk.failed.call(), "a storage that wrote is not failed")
  disk.close.call()
  expect(not disk.failed.call(), "a storage that was closed is not failed")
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
  try expect(
    kind_of(disk.save_snapshot.call(snapshot(1, 1, 3), Types.Tail.Drop, -> { _ = reports.send(2, 0) })) ==
    Types.CLOSED,
    "a snapshot after close",
  )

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

# `size` bytes, or the whole blocks of 1000 bytes that make at most `size` when it is more (`List.repeat` is 1 MiB at
# most).
def snapshot(index: Int, term: Int, size: Int) -> Types.Snapshot
  block = Bytes.from_list(List.repeat(index % 256, min(size, 1_000))).unwrap!
  bytes = Bytes.concat(List.repeat(block, size / 1_000 + 1))
  Types.Snapshot(index: index, term: term, members: Types.voters(["a", "b", "c"]), bytes: bytes)
end

def min(a: Int, b: Int) -> Int
  if a < b
    a
  else
    b
  end
end

def snapshot_of(disk: Ports.Storage) -> Result[Optional[Types.Snapshot]] = ok((try disk.load.call()).snapshot)

def based_at(disk: Ports.Storage, index: Int, term: Int) -> Result[Bool]
  log = (try disk.load.call()).log
  ok(Log.base_index(log) == index and Log.base_term(log) == term)
end

def loads_a_snapshot(place: Place) -> Result[Void]
  try using(
    place,
    ->(disk: Ports.Storage) {
      for index in 1..9
        try disk.write.call(none, [entry(index, 1)], nothing())
      end

      try disk.save_snapshot.call(snapshot(6, 1, 40), Types.Tail.Keep, nothing())
      try expect(try snapshot_of(disk) == some(snapshot(6, 1, 40)), "the snapshot")
      try expect(try based_at(disk, 6, 1), "a log based at the snapshot")
      expect(try log_of(disk) == entries(7, 9, 1), "the entries after the snapshot and none below it")
    },
  )

  using(
    place,
    ->(disk: Ports.Storage) {
      saved = try disk.load.call()
      try expect(saved.snapshot == some(snapshot(6, 1, 40)), "the snapshot after a reopen")
      try expect(Log.last_index(saved.log) == 9, "the last index after a reopen")
      expect(Log.to_list(saved.log) == entries(7, 9, 1), "the entries after the snapshot after a reopen")
    },
  )
end

def reports_a_snapshot_in_order(place: Place) -> Result[Void]
  reports: Channel[Int] = Channel.new()
  disk = try place.open.call()
  try disk.write.call(none, entries(1, 4, 1), -> { _ = reports.send(1, 0) })
  try disk.save_snapshot.call(snapshot(3, 1, 8), Types.Tail.Keep, -> { _ = reports.send(2, 0) })
  try disk.write.call(none, [entry(5, 1)], -> { _ = reports.send(3, 0) })
  disk.close.call()
  reported: List[Int] = []
  while true
    got = reports.recv(0)
    break if not got.ok?

    reported = reported.push(got.unwrap!)
  end

  expect(reported == [1, 2, 3], "the writes and the snapshot reported in order, by the time close returns")
end

def writes_after_a_snapshot(place: Place) -> Result[Void]
  using(
    place,
    ->(disk: Ports.Storage) {
      try disk.write.call(none, entries(1, 6, 1), nothing())
      try disk.save_snapshot.call(snapshot(4, 1, 8), Types.Tail.Keep, nothing())
      try disk.write.call(none, [entry(7, 1)], nothing())
      try expect(try log_of(disk) == entries(5, 7, 1), "an entry appended after the snapshot")
      try disk.write.call(some(5), [entry(6, 2)], nothing())
      try expect(try log_of(disk) == [entry(5, 1), entry(6, 2)], "a cut above the snapshot")
      try disk.write.call(some(4), [entry(5, 3)], nothing())
      try expect(try log_of(disk) == [entry(5, 3)], "a cut at the snapshot")
      try expect(kind_of(disk.write.call(some(3), [entry(4, 3)], nothing())) == Types.ARGUMENT, "a cut below it")
      try expect(
        kind_of(disk.save_snapshot.call(snapshot(4, 1, 8), Types.Tail.Keep, nothing())) == Types.ARGUMENT,
        "a snapshot that is not past the last",
      )

      expect(try log_of(disk) == [entry(5, 3)] and try based_at(disk, 4, 1), "the log as it was")
    },
  )
end

# The caller (the core) has checked the term of the entry that it keeps after, so a storage looks at the index only and
# the base of the log takes the term of the snapshot.
def keeps_by_index(place: Place) -> Result[Void]
  using(
    place,
    ->(disk: Ports.Storage) {
      try disk.write.call(none, entries(1, 3, 1), nothing())
      try disk.save_snapshot.call(snapshot(2, 5, 8), Types.Tail.Keep, nothing())
      expect(try based_at(disk, 2, 5) and try log_of(disk) == [entry(3, 1)], "a kept tail of another term")
    },
  )
end

def keeps_the_machine_version(place: Place) -> Result[Void]
  versioned = snapshot(2, 1, 40).with(machine_version: 7)
  try using(
    place,
    ->(disk: Ports.Storage) {
      try disk.write.call(none, entries(1, 3, 1), nothing())
      try disk.save_snapshot.call(versioned, Types.Tail.Keep, nothing())
      expect(try snapshot_of(disk) == some(versioned), "the snapshot with its machine version")
    },
  )

  using(
    place,
    ->(disk: Ports.Storage) { expect(try snapshot_of(disk) == some(versioned), "the machine version after a reopen") },
  )
end

def keeps_the_members(place: Place) -> Result[Void]
  held = snapshot(2, 1, 40).with(members: Types.voters(["x", "y"]))
  config = Types.Entry(index: 3, term: 1, kind: Types.EntryKind.Config, data: "x,y,z".bytes)
  try using(
    place,
    ->(disk: Ports.Storage) {
      try disk.write.call(none, entries(1, 2, 1) + [config], nothing())
      try disk.save_snapshot.call(held, Types.Tail.Keep, nothing())
      try expect(try snapshot_of(disk) == some(held), "the snapshot with its members")
      expect(try log_of(disk) == [config], "the config entry after the snapshot")
    },
  )

  using(
    place,
    ->(disk: Ports.Storage) {
      try expect(try snapshot_of(disk) == some(held), "the members after a reopen")
      expect(try log_of(disk) == [config], "the config entry after a reopen")
    },
  )
end

def keeps_the_commit(place: Place) -> Result[Void]
  try using(
    place,
    ->(disk: Ports.Storage) {
      saved = try disk.load.call()
      try expect(saved.commit == 0 and not saved.removed, "no commit and no flag in a new place")
      try disk.write.call(none, entries(1, 4, 1), nothing())
      disk.save_commit.call(2, true)
      disk.save_commit.call(3, false)
      ok()
    },
  )

  try using(
    place,
    ->(disk: Ports.Storage) {
      saved = try disk.load.call()
      try expect(
        saved.commit == 3 and not saved.removed,
        "the last pair that was given, flag included, after a reopen",
      )

      try expect(saved.commit <= Log.last_index(saved.log), "a commit that is not past the log")
      disk.save_commit.call(3, true)
      ok()
    },
  )

  disk = try place.open.call()
  saved = try disk.load.call()
  disk.close.call()
  try expect(saved.commit == 3 and saved.removed, "the flag that was given last, after another reopen")
  disk.save_commit.call(4, false)
  using(
    place,
    ->(again: Ports.Storage) {
      held = try again.load.call()
      expect(held.commit == 3 and held.removed, "a commit given after close changes nothing")
    },
  )
end

def keeps_the_uid(place: Place) -> Result[Void]
  disk = try place.open.call()
  first = (try disk.load.call()).uid
  try expect(Types.uid?(first), "a uid of up to 64 bytes of letters, digits, - _ and .")
  try disk.save_vote.call(1, some("a"))
  voted = (try disk.load.call()).uid == first
  try disk.write.call(none, entries(1, 3, 1), nothing())
  written = (try disk.load.call()).uid == first
  try disk.save_snapshot.call(snapshot(2, 1, 10), Types.Tail.Keep, nothing())
  snapshotted = (try disk.load.call()).uid == first
  disk.save_commit.call(3, false)
  committed = (try disk.load.call()).uid == first
  disk.close.call()
  try expect(
    voted and written and snapshotted and committed,
    "the same uid after a vote, a write, a snapshot and a commit",
  )

  using(
    place,
    ->(again: Ports.Storage) {
      expect((try again.load.call()).uid == first, "the same uid after a close and a new storage")
    },
  )
end

def replaces_the_log(place: Place) -> Result[Void]
  try using(
    place,
    ->(disk: Ports.Storage) {
      try disk.write.call(none, entries(1, 3, 1), nothing())
      try expect(
        kind_of(disk.save_snapshot.call(snapshot(8, 2, 8), Types.Tail.Keep, nothing())) == Types.ARGUMENT,
        "a snapshot that keeps the entries after an entry that the log has not got",
      )

      try expect(try snapshot_of(disk) == none and try log_of(disk) == entries(1, 3, 1), "nothing was done")
      try disk.save_snapshot.call(snapshot(8, 2, 8), Types.Tail.Drop, nothing())
      try expect(
        try snapshot_of(disk) == some(snapshot(8, 2, 8)) and try log_of(disk) == [],
        "a snapshot past the log",
      )

      try disk.write.call(none, entries(9, 12, 2), nothing())
      try disk.save_snapshot.call(snapshot(10, 3, 8), Types.Tail.Drop, nothing())
      try expect(try based_at(disk, 10, 3) and try log_of(disk) == [], "a snapshot with another term at its index")
      try disk.write.call(none, [entry(11, 3)], nothing())
      expect(try log_of(disk) == [entry(11, 3)], "an entry after it")
    },
  )

  using(
    place,
    ->(disk: Ports.Storage) {
      saved = try disk.load.call()
      try expect(saved.snapshot == some(snapshot(10, 3, 8)), "the last snapshot after a reopen")
      expect(Log.to_list(saved.log) == [entry(11, 3)], "only the entry after it after a reopen")
    },
  )
end

def holds_a_big_snapshot(place: Place) -> Result[Void]
  big = snapshot(5, 1, BIG)
  try using(
    place,
    ->(disk: Ports.Storage) {
      try disk.write.call(none, entries(1, 6, 1), nothing())
      try disk.save_snapshot.call(big, Types.Tail.Keep, nothing())
      expect(try snapshot_of(disk) == some(big), "a snapshot of 1.5 MiB")
    },
  )

  using(
    place,
    ->(disk: Ports.Storage) {
      try expect(try snapshot_of(disk) == some(big), "the same snapshot after a reopen")
      expect(try log_of(disk) == [entry(6, 1)], "the entry after it")
    },
  )
end
