import Cluster from "cluster"
import Group from "group"
import Core from "../src/core/core"
import Commit from "../src/adapters/disk/commit"
import Disk from "../src/adapters/disk"
import Framed from "../src/adapters/disk/framed"
import Log from "../src/core/log"
import Memnet from "../src/adapters/memnet"
import Places from "places"
import Ports from "../src/ports"
import Raft from "../src/raft"
import Record from "../src/adapters/record"
import Sites from "sites"
import Snapshot from "../src/adapters/disk/snapshot"
import Types from "../src/types"
import Vote from "../src/adapters/disk/vote"
import Logger from "std/logger"

# The disk store across a restart of the program: what a reopened directory holds, and what it does with the files
# that a crash or a bad disk leaves. Each test has a directory of its own, which `within` removes.
private

# The file of a snapshot that raft 0.2.0 wrote (recorded once with the code of the tag: index 5, term 2, the members
# a, b and c as names, the bytes "state at 5", machine version 3, `Tail.Keep`). It has no members as records: it is
# read with none, and a member that starts on it takes those of its options.
OLD_SNAPSHOT = (
  "0ea1d722a268736e617073686f74a565696e64657805647465726d02676d656d62657273836161616261636562797465734a737461746520617420356f6d616368696e655f76657273696f6e03647461696c82644b65657080"
)

TERM = Types.EntryKind.Command
FAILING = "raft: the commit file was not written, it will be tried again"
AGAIN = "raft: the commit file is written again"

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

# Runs `body` on a new directory, which is removed whatever the body gave.
def within(body: Fn[String, Result[Void]]) -> Result[Void]
  dir = Places.fresh_dir()
  result = body.call(dir)
  _ = Path.remove(dir)
  result
end

# Writes `batches` (a list of entries each) to `dir`, and closes the storage.
def written(dir: String, batches: List[List[Types.Entry]], segment_bytes: Int = 16_777_216) -> Result[Void]
  disk = try Disk.storage(dir, Disk.Options(segment_bytes: segment_bytes))
  for batch in batches
    try disk.write.call(none, batch, -> { nil })
  end

  disk.close.call()
  ok()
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

def cut_and_warned(dir: String) -> Result[Void]
  try written(dir, [entries(1, 3)])
  path = path_of(dir, 0)
  size = (try File.stat(path)).size_bytes
  try appended(path, Bytes.from_list([0, 0, 0, 40, 1, 2, 3]).unwrap!)
  try Test.eq(try warned(-> { Test.eq(try loaded(dir), entries(1, 3)) }), "7 false")
  try Test.eq((try File.stat(path)).size_bytes, size)
  # Once cut it is a log like any other: it takes the next entry.
  disk = try Disk.storage(dir)
  try disk.write.call(none, [entry(4)], -> { nil })
  disk.close.call()
  Test.eq(try loaded(dir), entries(1, 4))
end

def test_the_bad_end_of_the_last_segment_is_cut_and_warned_and_the_entries_before_it_are_kept() -> Result[Void]
  within(&cut_and_warned)
end

def test_a_hole_in_the_last_segment_is_cut_with_the_records_after_it() -> Result[Void]
  within(
    ->(dir: String) {
      try written(dir, [entries(1, 2)])
      after = try Record.encode(entry(3))
      try appended(path_of(dir, 0), Bytes.concat([Bytes.from_list(List.repeat(0, 24)).unwrap!, after]))
      Test.eq(try warned(-> { Test.eq(try loaded(dir), entries(1, 2)) }), "#{24 + after.size} true")
    },
  )
end

def test_a_bad_byte_in_a_sealed_segment_is_corrupt_and_nothing_is_loaded() -> Result[Void]
  within(
    ->(dir: String) {
      try written(dir, [entries(1, 2), entries(3, 4), entries(5, 6)], 100)
      try Test.eq(segments_of(dir).size > 2, true)
      first = path_of(dir, 0)
      bytes = try File.binread(first)
      flipped = Bytes.from_list([(bytes[20] + 1) % 256]).unwrap!
      try File.replace(first, Bytes.concat([bytes.take(20), flipped, bytes.drop(21)]))
      Test.eq(kind_of(loaded(dir)), Types.CORRUPT)
    },
  )
end

def saved_vote(dir: String) -> Result[Void]
  disk = try Disk.storage(dir)
  try disk.save_vote.call(5, some("b"))
  disk.close.call()
  ok()
end

def test_a_vote_that_is_damaged_or_cannot_be_read_is_corrupt_and_never_no_vote() -> Result[Void]
  within(
    ->(dir: String) {
      try saved_vote(dir)
      try File.write_text("#{dir}/vote", "not a vote")
      Test.eq(kind_of(loaded(dir)), Types.CORRUPT)
    },
  )
end

def test_a_vote_file_that_is_not_there_is_no_vote_and_one_that_cannot_be_read_is_not() -> Result[Void]
  within(
    ->(dir: String) {
      disk = try Disk.storage(dir)
      try Test.eq((try disk.load.call()).term, 0)
      disk.close.call()
      # A directory where the file should be: a read error that is not "not found", as an I/O error would be.
      try Dir.mkdir("#{dir}/vote")
      Test.eq(kind_of(loaded(dir)), Types.CORRUPT)
    },
  )
end

def test_a_gap_or_an_overlap_between_segments_is_corrupt() -> Result[Void]
  within(
    ->(dir: String) {
      try written(dir, [entries(1, 2), entries(3, 4), entries(5, 6)], 100)
      names = segments_of(dir)
      try Test.eq(kind_of(loaded(dir)), "ok")
      # A segment that is gone leaves a gap.
      try Path.remove("#{dir}/#{names[1]}")
      Test.eq(kind_of(loaded(dir)), Types.CORRUPT)
    },
  )
end

def cut_across_segments(dir: String) -> Result[Void]
  disk = try Disk.storage(dir, Disk.Options(segment_bytes: 100))
  try disk.write.call(none, entries(1, 8), -> { nil })
  # A load comes after the write that was queued before it.
  try disk.load.call()
  stale = segments_of(dir).last
  copy = try File.binread("#{dir}/#{stale}")
  try disk.write.call(some(3), entries(4, 5, 2), -> { nil })
  disk.close.call()
  try Test.eq(try loaded(dir), entries(1, 3) + entries(4, 5, 2))
  try Test.eq(try loaded(dir), entries(1, 3) + entries(4, 5, 2))
  try Test.eq(segments_of(dir).include?(stale), false)
  # What a lost delete would leave: the old segment, after the new log.
  try File.write_text("#{dir}/#{stale}", "")
  try File.replace("#{dir}/#{stale}", copy)
  Test.eq(kind_of(loaded(dir)), Types.CORRUPT)
end

def test_the_records_that_a_cut_removed_do_not_come_back_and_a_stale_segment_is_corrupt() -> Result[Void]
  within(&cut_across_segments)
end

def test_two_storages_cannot_share_a_directory_and_a_bad_option_is_refused() -> Result[Void]
  within(
    ->(dir: String) {
      first = try Disk.storage(dir)
      try Test.eq(kind_of(Disk.storage(dir)), Types.ARGUMENT)
      first.close.call()
      second = try Disk.storage(dir)
      second.close.call()
      Test.eq(kind_of(Disk.storage(dir, Disk.Options(segment_bytes: 0))), Types.ARGUMENT)
    },
  )
end

def failing_disk(dir: String) -> Result[Void]
  disk = try Disk.storage(dir, Disk.Options(segment_bytes: 30))
  reports: Channel[Int] = Channel.new()
  try disk.write.call(none, [entry(1)], -> { _ = reports.send(1, 0) })
  try Test.eq(Log.to_list((try disk.load.call()).log), [entry(1)])
  try Test.eq(disk.failed.call(), false)
  try Path.remove(dir)
  # The next entry needs a new segment, in a directory that is gone.
  try disk.write.call(none, [entry(2)], -> { _ = reports.send(2, 0) })
  try Test.eq(kind_of(disk.load.call()), Types.CLOSED)
  try Test.eq(disk.failed.call(), true)
  try Test.eq(kind_of(disk.write.call(none, [entry(3)], -> { nil })), Types.CLOSED)
  try Test.eq(kind_of(disk.save_vote.call(1, none)), Types.CLOSED)
  disk.close.call()
  try Test.eq(reports.recv(0), ok(1))
  Test.eq(reports.recv(0).ok?, false)
end

def test_a_disk_that_fails_ends_the_store_without_reporting_the_write() -> Result[Void] = within(&failing_disk)

# The first write of a batch is on the disk and the second fails: neither is reported, as a report of the first would
# be for a batch that did not finish. The first `done` holds the writer while both are queued, so they are one batch.
def batch_with_a_failure(dir: String) -> Result[Void]
  record = (try Record.encode(entry(1))).size
  disk = try Disk.storage(dir, Disk.Options(segment_bytes: (record * 3) / 2))
  reports: Channel[Int] = Channel.new()
  gate: Channel[Bool] = Channel.new(1)
  try disk.write.call(
    none,
    [entry(1)],
    -> {
      _ = reports.send(0, 0)
      _ = gate.recv(5_000)
    },
  )

  try Test.eq(reports.recv(5_000), ok(0))
  # The writer waits in the `done` above. The segment holds one more record and not two, so the second write rolls.
  try Path.remove(dir)
  try disk.write.call(none, [entry(2)], -> { _ = reports.send(1, 0) })
  try disk.write.call(none, [entry(3)], -> { _ = reports.send(2, 0) })
  try gate.send(true, 1_000)
  try Test.eq(kind_of(disk.load.call()), Types.CLOSED)
  disk.close.call()
  Test.eq(reports.recv(0).ok?, false)
end

def test_a_batch_in_which_a_write_fails_reports_none_of_its_writes() -> Result[Void] = within(&batch_with_a_failure)

def snapshot_at(index: Int, term: Int) -> Types.Snapshot
  Types.Snapshot(index: index, term: term, members: Types.voters(["a", "b", "c"]), bytes: "state at #{index}".bytes)
end

def loaded_saved(dir: String) -> Result[Ports.Saved]
  disk = try Disk.storage(dir)
  saved = disk.load.call()
  disk.close.call()
  saved
end

# A snapshot that was made durable and a crash before the segments below it were deleted: the entries in them are not
# given, and the log goes on after them.
def test_a_snapshot_that_is_durable_with_the_log_below_it_still_there_is_loaded_with_the_entries_after_it() -> Result[Void]
  within(
    ->(dir: String) {
      try written(dir, [entries(1, 2), entries(3, 4), entries(5, 6)], 100)
      try Test.assert(segments_of(dir).size > 2, "the log is in one segment")
      try Snapshot.save(dir, snapshot_at(4, 1), Types.Tail.Keep)
      saved = try loaded_saved(dir)
      try Test.eq(saved.snapshot, some(snapshot_at(4, 1)))
      try Test.eq(Log.base_index(saved.log), 4)
      try Test.eq(Log.to_list(saved.log), entries(5, 6))
      try written(dir, [[entry(7)]], 100)
      try Test.eq(Log.to_list((try loaded_saved(dir)).log), entries(5, 7))
      # The next snapshot deletes what the first segments held.
      disk = try Disk.storage(dir, Disk.Options(segment_bytes: 100))
      try disk.load.call()
      try disk.save_snapshot.call(snapshot_at(6, 1), Types.Tail.Keep, -> { nil })
      disk.close.call()
      try Test.assert(segments_of(dir).size < 3, "the segments below the snapshot are still there")
      Test.eq(Log.to_list((try loaded_saved(dir)).log), [entry(7)])
    },
  )
end

def test_a_snapshot_file_that_is_damaged_or_a_log_that_starts_after_it_is_corrupt() -> Result[Void]
  within(
    ->(dir: String) {
      try written(dir, [entries(1, 2), entries(3, 4), entries(5, 6)], 100)
      try Snapshot.save(dir, snapshot_at(2, 1), Types.Tail.Keep)
      bytes = try File.binread("#{dir}/snapshot")
      flipped = Bytes.from_list([(bytes[bytes.size - 1] + 1) % 256]).unwrap!
      try File.replace("#{dir}/snapshot", Bytes.concat([bytes.take(bytes.size - 1), flipped]))
      try Test.eq(kind_of(loaded_saved(dir)), Types.CORRUPT)
      try File.replace("#{dir}/snapshot", bytes)
      try Test.eq(Log.base_index((try loaded_saved(dir)).log), 2)
      # The segments of the entries 1 to 4 are gone, and the snapshot reaches only 2: the entries 3 and 4 are lost.
      try Path.remove(path_of(dir, 0))
      try Path.remove(path_of(dir, 0))
      Test.eq(kind_of(loaded_saved(dir)), Types.CORRUPT)
    },
  )
end

# A `Tail.Drop` that was cut short leaves segments that the snapshot replaced: they start at or below it, or end
# below it.
def test_a_log_that_its_snapshot_replaced_is_deleted_whole_when_the_store_loads() -> Result[Void]
  within(
    ->(dir: String) {
      try written(dir, [entries(1, 4)], 100)
      try Snapshot.save(dir, snapshot_at(3, 2), Types.Tail.Drop)
      other_term = try loaded_saved(dir)
      try Test.eq(Log.base_term(other_term.log), 2)
      try Test.eq(Log.last_index(other_term.log), 3)
      try written(dir, [[entry(4, 2)]], 100)
      try Snapshot.save(dir, snapshot_at(9, 2), Types.Tail.Drop)
      past = try loaded_saved(dir)
      try Test.eq(Log.last_index(past.log), 9)
      try written(dir, [[entry(10, 2)]], 100)
      Test.eq(Log.to_list((try loaded_saved(dir)).log), [entry(10, 2)])
    },
  )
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
    config = Raft.Config(members: names, snapshot_every: 4)
    members = members.put(
      name,
      try Raft.start(config, Group.machine(), Memnet.transport(net, name), storage, clock.ticks),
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

# Ticks, until each member has applied `count` commands: a follower learns that a command is committed from the next
# heartbeat, once its disk has it.
def applied_everywhere(
  names: List[String],
  members: Map[String, Raft.Ref[List[Int]]],
  clock: Raft.Manual,
  count: Int,
) -> Result[Void]
  for _ in 1..100
    done = true
    for name in names
      done = done and (try Raft.local_query(members[name], ->(state: List[Int]) { state })).size == count
    end

    return ok() if done

    try clock.advance.call(1)
  end

  error("the members did not apply #{count} commands", kind: Types.TIMEOUT)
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

  result = group_on_disk(before, names, dirs)
  for name in names
    _ = Path.remove(dirs[name])
  end

  result
end

# After ten commands with a snapshot every four, the directory holds a snapshot and the log after it, and the segments
# that held only what the snapshot replaced are gone.
def snapshot_replaced_the_start(dir: String) -> Result[Void]
  disk = try Disk.storage(dir)
  saved = try disk.load.call()
  disk.close.call()
  try Test.eq(saved.snapshot.some?, true)
  try Test.assert(Log.base_index(saved.log) >= 8, "the snapshot is at #{Log.base_index(saved.log)}")
  Test.assert(segments_of(dir)[0] != "00000000000000000001.log", "the first segment is still there")
end

def group_on_disk(before: Int, names: List[String], dirs: Map[String, String]) -> Result[Void]
  net = Memnet.new()
  clock = Raft.manual()
  members = try start(names, dirs, net, clock)
  leader = try elect(names, members, clock)
  for number in 1..10
    try Test.eq(Group.sum_of(try Raft.command(members[leader], Group.command(number))), (number * (number + 1)) / 2)
  end

  try clock.advance.call(2)
  try stop_all(members)
  try Test.eq(Task.pending_count(), before)
  for name in names
    try snapshot_replaced_the_start(dirs[name])
  end

  again = try start(names, dirs, net, clock)
  next = try elect(names, again, clock)
  try Test.eq(Group.sum_of(try Raft.command(again[next], Group.command(1))), 56)
  try applied_everywhere(names, again, clock, 11)
  for name in names
    try Test.eq(try Raft.local_query(again[name], ->(state: List[Int]) { state }), (1..10).to_a + [1])
  end

  try stop_all(again)
  Test.eq(Task.pending_count(), before)
end

def leader_alone(member: Raft.Ref[List[Int]], clock: Raft.Manual) -> Result[Void]
  for _ in 1..100
    try clock.advance.call(1)
    return ok() if try Raft.leader(member) == some("a")
  end

  error("no leader", kind: Types.TIMEOUT)
end

def idle_leader_on_a_failing_disk(dir: String) -> Result[Void]
  before = Task.pending_count()
  clock = Raft.manual()
  # One record to a segment, so each entry after the first needs a new file.
  # The commit file waits, so that the one write that fails is the one of the command.
  disk = try Disk.storage(dir, Disk.Options(segment_bytes: 1, commit_ms: 600_000))
  config = Raft.Config(members: ["a"])
  member = try Raft.start(config, Group.machine(), Memnet.transport(Memnet.new(), "a"), disk, clock.ticks)
  try leader_alone(member, clock)
  try Test.eq(Group.sum_of(try Raft.command(member, Group.command(5))), 5)
  try Path.remove(dir)
  # The write is accepted and fails in the writer; the leader then has nothing to send and no call to answer.
  asked = Task.spawn(-> { Raft.command(member, Group.command(7), 10_000) })
  answer = "no answer"
  for _ in 1..200
    try clock.advance.call(1)
    case Task.await(asked, 50)
      Await.Done(given) ->
        answer = kind_of(given)
        break

      Await.TimedOut -> nil
    end
  end

  _ = Raft.stop(member)
  try Test.eq(answer, Raft.CLOSED)
  Test.eq(Task.pending_count(), before)
end

def test_a_leader_whose_disk_fails_while_it_is_idle_ends_and_its_callers_get_closed() -> Result[Void]
  within(&idle_leader_on_a_failing_disk)
end

# The first open of an empty directory makes the uid, and it is the same one for ever: after a close, and after a crash
# between its file and the first vote or entry (the file is all that the directory holds then).
def test_the_first_open_of_an_empty_directory_makes_a_uid_that_every_reopen_gives_back() -> Result[Void]
  within(
    ->(dir: String) {
      opened = try Disk.storage(dir)
      opened.close.call()
      try Test.eq(Dir.list(dir).unwrap!.select(->(name) { name != "lock" }), ["uid"])
      first = try uid_of(dir)
      try Test.eq(first.size, 32)
      try Test.eq(try uid_of(dir), first)
      disk = try Disk.storage(dir)
      try disk.save_vote.call(2, some("a"))
      try disk.write.call(none, [entry(1)], -> { nil })
      disk.close.call()
      try Test.eq(try uid_of(dir), first)
      other = Places.fresh_dir()
      second = try uid_of(other)
      _ = Path.remove(other)
      Test.assert(second != first, "two directories have one uid")
    },
  )
end

def uid_of(dir: String) -> Result[String]
  disk = try Disk.storage(dir)
  saved = disk.load.call()
  disk.close.call()
  ok((try saved).uid)
end

# A directory that holds data and no uid file is one of raft 0.2.0: it has none and keeps none. A uid file that
# is damaged
# or is not a uid is `raft.corrupt`, and no new uid takes its place.
def test_a_directory_with_data_and_no_uid_has_none_and_a_damaged_uid_file_is_corrupt_and_not_replaced() -> Result[Void]
  within(
    ->(dir: String) {
      try Dir.mkdir(dir)
      try Vote.save(dir, Vote.Vote(term: 2, voted_for: none))
      try Test.eq(try uid_of(dir), "")
      try Test.eq(try uid_of(dir), "")
      try Test.eq(Dir.list(dir).unwrap!.include?("uid"), false)
      path = "#{dir}/uid"
      try Framed.write(path, "not a uid".bytes)
      try Test.eq(kind_of(Disk.storage(dir)), Types.CORRUPT)
      try Framed.write(path, "0123456789abcdef0123456789abcdeg".bytes)
      try Test.eq(kind_of(Disk.storage(dir)), Types.CORRUPT)
      good = try Framed.read(path, "uid")
      try File.open(path, "write", 1_000) do |handle|
        File.write_bytes(handle, Bytes.from_list([1, 2, 3]).unwrap!, 1_000)
      end

      try Test.eq(kind_of(Disk.storage(dir)), Types.CORRUPT)
      try Test.eq(try File.binread(path, 1_000), Bytes.from_list([1, 2, 3]).unwrap!)
      Test.assert(good.some?, "the uid file was removed")
    },
  )
end

# What a directory holds decides whether it is one of raft 0.2.0 (data and no uid: no uid, with a warning) or empty (a
# uid): the files that the storage writes count, the others do not.
def test_only_the_files_that_a_storage_writes_make_a_directory_one_with_data() -> Result[Void]
  for name in ["lost+found", "uid.tmp", "vote.tmp", "README"]
    try within(
      ->(dir: String) {
        try Dir.mkdir(dir)
        try File.write_text("#{dir}/#{name}", "x")
        opened = try Disk.storage(dir)
        opened.close.call()
        Test.eq(Dir.list(dir).unwrap!.include?("uid"), true)
      },
    )
  end

  for name in ["00000000000000000001.log", ".sync", "vote", "commit", "snapshot"]
    try within(
      ->(dir: String) {
        try Dir.mkdir(dir)
        try File.write_text("#{dir}/#{name}", "")
        said = try warned_of(
          -> {
            opened = try Disk.storage(dir)
            opened.close.call()
            ok()
          },
        )

        try Test.eq(Dir.list(dir).unwrap!.include?("uid"), false)
        Test.eq(said, "raft: the directory holds data and no uid, so its member has none")
      },
    )
  end

  ok()
end

# The text of the first warning that the store logs while `body` runs, or none.
def warned_of(body: Fn[Result[Void]]) -> Result[String]
  seen: ATS[String, String] = ATS.new()
  try Logger.attach("raft-disk-uid-test", Logger.Level.Warning) do |event| seen.put("text", event.message) end

  result = body.call()
  _ = Logger.detach("raft-disk-uid-test")
  try result
  ok(seen.get("text").unwrap_or("none"))
end

def test_a_snapshot_file_of_raft_0_2_0_is_read_with_the_members_of_the_options() -> Result[Void]
  within(
    ->(dir: String) {
      try Dir.mkdir(dir)
      bytes = try OpenSSL.Digest.hexdecode(OLD_SNAPSHOT)
      try File.open("#{dir}/snapshot", "write") do |file| File.write_bytes(file, bytes) end

      saved = try loaded_saved(dir)
      held = saved.snapshot.unwrap!
      try Test.eq(held, Types.Snapshot(index: 5, term: 2, members: [], bytes: "state at 5".bytes, machine_version: 3))
      try Test.eq(Log.base_index(saved.log), 5)
      node = try Core.recover(Cluster.config(["a", "b", "c"], "a", 1), 0, saved.with(term: 2))
      Test.eq(node.members, Types.voters(["a", "b", "c"]))
    },
  )
end

# The commit file is a hint: what it holds comes back, and a file that is missing, short or damaged is no commit, with
# no error, as a member that knows less applies more. The directories of raft 0.2.0 have none.
def test_the_commit_file_gives_back_what_was_kept_and_a_missing_or_damaged_one_is_no_commit() -> Result[Void]
  within(
    ->(dir: String) {
      try written(dir, [entries(1, 3)])
      saved = try loaded_saved(dir)
      try Test.eq(saved.commit, 0)
      try Test.eq(saved.removed, false)
      disk = try Disk.storage(dir)
      disk.save_commit.call(2, false)
      disk.save_commit.call(3, true)
      disk.close.call()
      kept = try loaded_saved(dir)
      try Test.eq(kept.commit, 3)
      try Test.eq(kept.removed, true)
      file = "#{dir}/commit"
      good = try File.binread(file, 1_000)
      flipped = Bytes.concat([good.slice(0, good.size - 1), Bytes.from_list([good[good.size - 1] + 1]).unwrap!])
      for broken in [good.slice(0, 3), flipped, good.slice(0, 0)]
        try File.open(file, "write", 1_000) do |handle| File.write_bytes(handle, broken, 1_000) end
        none_kept = try loaded_saved(dir)
        try Test.eq(none_kept.commit, 0)
        try Test.eq(none_kept.removed, false)
      end

      ok()
    },
  )
end

# A commit file that is older than the snapshot gives way to it: the node starts at the snapshot, and a flag that it
# holds is cleared by the list of the snapshot, as the entry that listed the node again was cut.
def test_a_commit_file_that_is_older_than_the_snapshot_starts_the_node_at_the_snapshot() -> Result[Void]
  within(
    ->(dir: String) {
      try written(dir, [entries(1, 2), entries(3, 4), entries(5, 6)], 100)
      try Commit.save(dir, Commit.Commit(index: 2, removed: true))
      try Snapshot.save(dir, snapshot_at(4, 1), Types.Tail.Keep)
      saved = (try loaded_saved(dir)).with(term: 1)
      try Test.eq(saved.commit, 2)
      try Test.eq(Log.base_index(saved.log), 4)
      node = try Core.recover(Cluster.config(["a", "b", "c"], "c", 1), 0, saved)
      try Test.eq(node.commit_index, 4)
      try Test.eq(node.resume, none)
      try Test.eq(node.removed, false)
      # The snapshot lacks a node that the flag says was removed: it stays so.
      lacking = saved.with(snapshot: some(snapshot_at(4, 1).with(members: Types.voters(["a", "b"]))))
      Test.eq((try Core.recover(Cluster.config(["a", "b", "c"], "c", 1), 0, lacking)).removed, true)
    },
  )
end

# A commit that counts an entry that a torn tail dropped means that durable entries are gone.
def test_a_commit_that_counts_an_entry_of_a_torn_tail_is_corrupt() -> Result[Void]
  within(
    ->(dir: String) {
      try written(dir, [entries(1, 3)])
      disk = try Disk.storage(dir)
      disk.save_commit.call(3, false)
      disk.close.call()
      path = path_of(dir, 0)
      bytes = try File.binread(path)
      try File.replace(path, bytes.take(bytes.size - 3))
      saved = (try loaded_saved(dir)).with(term: 1)
      try Test.eq(Log.last_index(saved.log), 2)
      try Test.eq(saved.commit, 3)
      try Test.eq(Core.recover(Cluster.config(["a", "b", "c"], "a", 1), 0, saved.with(commit: 2)).ok?, true)
      Test.eq(kind_of(Core.recover(Cluster.config(["a", "b", "c"], "a", 1), 0, saved)), Types.CORRUPT)
    },
  )
end

# The commit file is a hint: a write of it that fails is no failure of the store and is tried again, with one warning
# when it starts to fail and one when it works again, and the commit is written once a write goes through.
def test_a_commit_file_that_cannot_be_written_does_not_fail_the_store_and_is_written_when_it_can() -> Result[Void]
  within(
    ->(dir: String) {
      seen: ATS[String, Int] = ATS.new()
      try Logger.attach("raft-commit-test", Logger.Level.Warning) do |event|
        seen.put(event.message, seen.get(event.message).unwrap_or(0) + 1)
      end

      disk = try Disk.storage(dir, Disk.Options(commit_ms: 1))
      try disk.write.call(none, entries(1, 2), -> { nil })
      try Dir.mkdir("#{dir}/commit.tmp", 1_000)
      disk.save_commit.call(2, false)
      try Sites.eventually("the warning", -> { ok(seen.get(FAILING).ok?) })
      try disk.write.call(none, [entry(3)], -> { nil })
      try Test.eq(disk.failed.call(), false)
      try Path.remove("#{dir}/commit.tmp")
      try Sites.eventually("the commit file", -> { ok(Commit.load(dir).index == 2) })
      try Sites.eventually("the second warning", -> { ok(seen.get(AGAIN).ok?) })
      disk.close.call()
      _ = Logger.detach("raft-commit-test")
      try Test.eq(seen.get(FAILING), ok(1))
      try Test.eq(seen.get(AGAIN), ok(1))
      Test.eq(Log.to_list((try loaded_saved(dir)).log), entries(1, 3))
    },
  )
end
