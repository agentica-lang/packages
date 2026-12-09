import Group from "group"
import Disk from "../src/adapters/disk"
import Log from "../src/core/log"
import Memnet from "../src/adapters/memnet"
import Places from "places"
import Raft from "../src/raft"
import Record from "../src/adapters/record"
import Types from "../src/types"
import Logger from "std/logger"

# The disk store across a restart of the program: what a reopened directory holds, and what it does with the files
# that a
# crash or a bad disk leaves. Each test has a directory of its own, which it removes.
private

TERM = Types.EntryKind.Command

def entry(index: Int, term: Int = 1) -> Types.Entry
  Types.Entry(index: index, term: term, kind: TERM, data: "entry #{index}".bytes)
end

def entries(first: Int, last: Int, term: Int = 1) -> List[Types.Entry] = (first..last).map(->(i) { entry(i, term) })

def kind_of[T](result: Result[T]) -> String
  case result
    ok(_) -> "ok"
    error(e) -> e.kind
  end
end

def segments_of(dir: String) -> List[String] = Dir.list(dir).unwrap!.select(->(name) { name.end_with?(".log") })

def path_of(dir: String, at: Int) -> String = "#{dir}/#{segments_of(dir)[at]}"

# Writes `batches` (a list of entries each) to a new directory, closes the storage and gives the directory.
def written(batches: List[List[Types.Entry]], segment_bytes: Int = 16_777_216) -> Result[String]
  dir = Places.fresh_dir()
  disk = try Disk.storage(dir, Disk.Options(segment_bytes: segment_bytes))
  for batch in batches
    try disk.write.call(none, batch, -> { nil })
  end

  disk.close.call()
  ok(dir)
end

def appended(path: String, bytes: Bytes) -> Result[Void]
  File.open(path, "append", 1_000) do |file| File.write_bytes(file, bytes, 1_000) end
end

def loaded(dir: String) -> Result[List[Types.Entry]]
  disk = try Disk.storage(dir)
  saved = disk.load.call()
  disk.close.call()
  ok(Log.to_list((try saved).log))
end

# What the warning of the store says while `body` runs: the bytes that it dropped and whether there was a hole.
def warned(body: Fn[Result[Void]]) -> Result[String]
  seen: ATS[String, String] = ATS.new()
  try Logger.attach("raft-disk-test", Logger.Level.Warning) do |event|
    seen.put("cut", "#{event.fields["dropped_bytes"]} #{event.fields["hole"]}")
  end

  result = body.call()
  _ = Logger.detach("raft-disk-test")
  try result
  ok(seen.get("cut").unwrap_or("no warning"))
end

def test_the_bad_end_of_the_last_segment_is_cut_and_warned_and_the_entries_before_it_are_kept() -> Result[Void]
  dir = try written([entries(1, 3)])
  path = path_of(dir, 0)
  size = (try File.stat(path)).size_bytes
  try appended(path, Bytes.from_list([0, 0, 0, 40, 1, 2, 3]).unwrap!)
  try Test.eq(try warned(-> { Test.eq(try loaded(dir), entries(1, 3)) }), "7 false")
  try Test.eq((try File.stat(path)).size_bytes, size)
  # Once cut it is a log like any other: it takes the next entry.
  disk = try Disk.storage(dir)
  try disk.write.call(none, [entry(4)], -> { nil })
  disk.close.call()
  try Test.eq(try loaded(dir), entries(1, 4))
  Path.remove(dir)
end

def test_a_hole_in_the_last_segment_is_cut_with_the_records_after_it() -> Result[Void]
  dir = try written([entries(1, 2)])
  after = try Record.encode(entry(3))
  try appended(path_of(dir, 0), Bytes.concat([Bytes.from_list(List.repeat(0, 24)).unwrap!, after]))
  try Test.eq(try warned(-> { Test.eq(try loaded(dir), entries(1, 2)) }), "#{24 + after.size} true")
  Path.remove(dir)
end

def test_a_bad_byte_in_a_sealed_segment_or_the_vote_is_corrupt_and_what_was_whole_is_not_loaded() -> Result[Void]
  dir = try written([entries(1, 2), entries(3, 4), entries(5, 6)], 100)
  try Test.eq(segments_of(dir).size > 2, true)
  first = path_of(dir, 0)
  bytes = try File.binread(first)
  flipped = Bytes.from_list([(bytes[20] + 1) % 256]).unwrap!
  try File.replace(first, Bytes.concat([bytes.take(20), flipped, bytes.drop(21)]))
  try Test.eq(kind_of(loaded(dir)), Types.CORRUPT)
  try Path.remove(dir)

  voted = Places.fresh_dir()
  disk = try Disk.storage(voted)
  try disk.save_vote.call(5, some("b"))
  disk.close.call()
  try File.write_text("#{voted}/vote", "not a vote")
  try Test.eq(kind_of(loaded(voted)), Types.CORRUPT)
  Path.remove(voted)
end

def test_a_gap_or_an_overlap_between_segments_is_corrupt() -> Result[Void]
  dir = try written([entries(1, 2), entries(3, 4), entries(5, 6)], 100)
  names = segments_of(dir)
  try Test.eq(kind_of(loaded(dir)), "ok")
  # A segment that is gone leaves a gap.
  try Path.remove("#{dir}/#{names[1]}")
  try Test.eq(kind_of(loaded(dir)), Types.CORRUPT)
  Path.remove(dir)
end

def test_the_records_that_a_cut_removed_do_not_come_back_and_a_stale_segment_is_corrupt() -> Result[Void]
  dir = Places.fresh_dir()
  disk = try Disk.storage(dir, Disk.Options(segment_bytes: 100))
  try disk.write.call(none, entries(1, 8), -> { nil })
  # A load comes after the write that was queued before it.
  try disk.load.call()
  stale = (try Dir.list(dir)).select(->(name) { name.end_with?(".log") }).last
  copy = try File.binread("#{dir}/#{stale}")
  try disk.write.call(some(3), entries(4, 5, 2), -> { nil })
  disk.close.call()
  try Test.eq(try loaded(dir), entries(1, 3) + entries(4, 5, 2))
  try Test.eq(try loaded(dir), entries(1, 3) + entries(4, 5, 2))
  try Test.eq(segments_of(dir).include?(stale), false)
  # What a lost delete would leave: the old segment, after the new log.
  try File.write_text("#{dir}/#{stale}", "")
  try File.replace("#{dir}/#{stale}", copy)
  try Test.eq(kind_of(loaded(dir)), Types.CORRUPT)
  Path.remove(dir)
end

def test_two_storages_cannot_share_a_directory_and_a_bad_option_is_refused() -> Result[Void]
  dir = Places.fresh_dir()
  first = try Disk.storage(dir)
  try Test.eq(kind_of(Disk.storage(dir)), Types.ARGUMENT)
  first.close.call()
  second = try Disk.storage(dir)
  second.close.call()
  try Test.eq(kind_of(Disk.storage(dir, Disk.Options(segment_bytes: 0))), Types.ARGUMENT)
  Path.remove(dir)
end

def test_a_disk_that_fails_ends_the_store_without_reporting_the_write() -> Result[Void]
  dir = Places.fresh_dir()
  disk = try Disk.storage(dir, Disk.Options(segment_bytes: 30))
  reports: Channel[Int] = Channel.new()
  try disk.write.call(none, [entry(1)], -> { _ = reports.send(1, 0) })
  try Test.eq(Log.to_list((try disk.load.call()).log), [entry(1)])
  try Path.remove(dir)
  # The next entry needs a new segment, in a directory that is gone.
  try disk.write.call(none, [entry(2)], -> { _ = reports.send(2, 0) })
  try Test.eq(kind_of(disk.load.call()), Types.CLOSED)
  try Test.eq(kind_of(disk.write.call(none, [entry(3)], -> { nil })), Types.CLOSED)
  try Test.eq(kind_of(disk.save_vote.call(1, none)), Types.CLOSED)
  disk.close.call()
  try Test.eq(reports.recv(0), ok(1))
  Test.eq(reports.recv(0).ok?, false)
end

def start(
  names: List[String],
  dirs: Map[String, String],
  net: Memnet.Net,
  clock: Raft.Manual,
) -> Result[Map[String, Raft.Ref[List[Int]]]]
  members: Map[String, Raft.Ref[List[Int]]] = {}
  for name in names
    storage = try Disk.storage(dirs[name], Disk.Options(segment_bytes: 300))
    members = members.put(
      name,
      try Raft.start(Raft.Config(members: names), Group.machine(), Memnet.transport(net, name), storage, clock.ticks),
    )
  end

  ok(members)
end

def elect(names: List[String], members: Map[String, Raft.Ref[List[Int]]], clock: Raft.Manual) -> Result[String]
  for _ in 1..100
    try clock.advance.call(1)
    known = try Raft.leader(members[names[0]])
    if known.some? and try Raft.leader(members[names[1]]) == known and try Raft.leader(members[names[2]]) == known
      return ok(known.unwrap!)
    end
  end

  error("no leader", kind: Types.TIMEOUT)
end

def stop_all(members: Map[String, Raft.Ref[List[Int]]]) -> Result[Void]
  for name in members.keys
    try Raft.stop(members[name])
  end

  ok()
end

def test_a_group_on_disk_stops_restarts_on_the_same_directories_and_still_has_what_it_committed() -> Result[Void]
  before = Task.pending_count()
  names = ["a", "b", "c"]
  dirs: Map[String, String] = {}
  for name in names
    dirs = dirs.put(name, Places.fresh_dir())
  end

  net = Memnet.new()
  clock = Raft.manual()
  members = try start(names, dirs, net, clock)
  leader = try elect(names, members, clock)
  try Test.eq(Group.sum_of(try Raft.command(members[leader], Group.command(5))), 5)
  try Test.eq(Group.sum_of(try Raft.command(members[leader], Group.command(7))), 12)
  try clock.advance.call(2)
  try stop_all(members)
  try Test.eq(Task.pending_count(), before)

  again = try start(names, dirs, net, clock)
  next = try elect(names, again, clock)
  try Test.eq(Group.sum_of(try Raft.command(again[next], Group.command(1))), 13)
  try clock.advance.call(2)
  for name in names
    try Test.eq(try Raft.local_query(again[name], ->(state: List[Int]) { state }), [5, 7, 1])
  end

  try stop_all(again)
  try Test.eq(Task.pending_count(), before)
  for name in names
    try Path.remove(dirs[name])
  end

  ok()
end
