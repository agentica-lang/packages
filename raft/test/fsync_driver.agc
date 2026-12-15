import Disk from "../src/adapters/disk"
import Ports from "../src/ports"
import Types from "../src/types"

# The program under test of fsync_test.agc: one scenario on a directory, with a mark in the log of the fsync shim
# at each
# point where the storage claims something (a vote that returned, a write that was reported). Run as
# `agentica test/fsync_driver.agc SCENARIO DIR LOG`.

def mark(log: String, name: String) -> Void
  _ = File.append_text(log, "mark #{name}\n", 5_000)
end

def entry(index: Int, term: Int = 1) -> Types.Entry
  Types.Entry(index: index, term: term, kind: Types.EntryKind.Command, data: "entry #{index} term #{term}".bytes)
end

def reported(log: String, name: String) -> Fn[Void] = -> { mark(log, name) }

def vote(dir: String, log: String) -> Result[Void]
  disk = try Disk.storage(dir)
  mark(log, "begin")
  try disk.save_vote.call(1, some("a"))
  mark(log, "voted")
  disk.close.call()
  ok()
end

# The uid of an empty directory is durable before the storage is given, so before the member says anything.
def made(dir: String, log: String) -> Result[Void]
  mark(log, "begin")
  disk = try Disk.storage(dir)
  mark(log, "opened")
  disk.close.call()
  ok()
end

def append(dir: String, log: String) -> Result[Void]
  disk = try Disk.storage(dir)
  mark(log, "begin")
  try disk.write.call(none, [entry(1)], reported(log, "done1"))
  disk.close.call()
  ok()
end

def claimed(index: Int) -> String
  if index == 1
    "done1"
  else
    ""
  end
end

# Sixty entries, each written and reported before the commit index that counts it is given: the commit file is written
# once or twice (the first batch may be due, and the close), not for each of them, and after the entries that it
# counts. The interval is an hour, so that the count does not depend on how long the run takes.
def commit(dir: String, log: String) -> Result[Void]
  disk = try Disk.storage(dir, Disk.Options(commit_ms: 3_600_000))
  mark(log, "begin")
  for index in 1..60
    try written(disk, log, index, 1, claimed(index))
    disk.save_commit.call(index, false)
  end

  disk.close.call()
  ok()
end

# One record to a segment: the second write seals the first segment and starts the next.
def roll(dir: String, log: String) -> Result[Void]
  disk = try Disk.storage(dir, Disk.Options(segment_bytes: 1))
  try disk.write.call(none, [entry(1)], reported(log, "done1"))
  try disk.load.call()
  mark(log, "begin")
  try disk.write.call(none, [entry(2)], reported(log, "done2"))
  disk.close.call()
  ok()
end

# A cut at the end of a segment rewrites no file: the directory fsync is the one thing that makes the deletes durable.
def cut(dir: String, log: String) -> Result[Void]
  disk = try Disk.storage(dir, Disk.Options(segment_bytes: 1))
  for index in 1..4
    try disk.write.call(none, [entry(index)], -> { nil })
  end

  try disk.load.call()
  mark(log, "begin")
  try disk.write.call(some(2), [], reported(log, "done_cut"))
  disk.close.call()
  ok()
end

# A snapshot at the third of four entries, one to a segment: the file is made durable, then the first segments are
# deleted and the directory is fsynced again, and only then is the snapshot reported.
def snapshot(dir: String, log: String) -> Result[Void]
  disk = try Disk.storage(dir, Disk.Options(segment_bytes: 1))
  for index in 1..4
    try disk.write.call(none, [entry(index)], -> { nil })
  end

  try disk.load.call()
  mark(log, "begin")
  made = Types.Snapshot(index: 3, term: 1, members: Types.voters(["a"]), bytes: "state".bytes)
  try disk.save_snapshot.call(made, Types.Tail.Keep, reported(log, "done_snapshot"))
  disk.close.call()
  ok()
end

# One write, waited for: `claim` is marked when it is reported (none for a write that the scenario does not count on).
def written(disk: Ports.Storage, log: String, index: Int, term: Int, claim: String) -> Result[Void]
  reported: Channel[Bool] = Channel.new(1)
  try disk.write.call(
    none,
    [entry(index, term)],
    -> {
      if claim != ""
        mark(log, claim)
      end

      _ = reported.send(true, 5_000)
    },
  )

  try reported.recv(30_000)
  ok()
end

def snapshotted(disk: Ports.Storage, log: String, index: Int, term: Int, tail: Types.Tail) -> Result[Void]
  reported: Channel[Bool] = Channel.new(1)
  made = Types.Snapshot(index: index, term: term, members: Types.voters(["a"]), bytes: "state".bytes)
  try disk.save_snapshot.call(
    made,
    tail,
    -> {
      mark(log, "snapshot #{index}")
      _ = reported.send(true, 5_000)
    },
  )

  try reported.recv(30_000)
  ok()
end

# What a process that is killed at a point of the shim leaves: four entries, a snapshot at 3 that keeps the one after
# it, and a fifth entry, each in a segment of its own. A mark `acked INDEX TERM` is the claim that the entry is on the
# disk.
def crash_keep(dir: String, log: String) -> Result[Void]
  disk = try Disk.storage(dir, Disk.Options(segment_bytes: 1))
  for index in 1..4
    try written(disk, log, index, 1, "acked #{index} 1")
  end

  try disk.load.call()
  mark(log, "begin")
  try snapshotted(disk, log, 3, 1, Types.Tail.Keep)
  try written(disk, log, 5, 1, "acked 5 1")
  disk.close.call()
  ok()
end

# The same with a snapshot that replaces the log: the entry 4 of the first term is not counted on, as the snapshot
# drops it, and the entry 4 of the second term, written after the snapshot, is.
def crash_drop(dir: String, log: String) -> Result[Void]
  disk = try Disk.storage(dir, Disk.Options(segment_bytes: 1))
  for index in 1..3
    try written(disk, log, index, 1, "acked #{index} 1")
  end

  try written(disk, log, 4, 1, "")
  try disk.load.call()
  mark(log, "begin")
  try snapshotted(disk, log, 3, 2, Types.Tail.Drop)
  try written(disk, log, 4, 2, "acked 4 2")
  disk.close.call()
  ok()
end

def run(scenario: String, dir: String, log: String) -> Result[Void]
  case scenario
    "vote" -> vote(dir, log)
    "append" -> append(dir, log)
    "uid" -> made(dir, log)
    "commit" -> commit(dir, log)
    "roll" -> roll(dir, log)
    "cut" -> cut(dir, log)
    "snapshot" -> snapshot(dir, log)
    "crash_keep" -> crash_keep(dir, log)
    "crash_drop" -> crash_drop(dir, log)
    _ -> error("fsync_driver: no scenario #{scenario}")
  end
end

def main() -> Void
  args = System.args()
  case run(args[0], args[1], args[2])
    ok(_) -> nil
    error(e) ->
      IO.warn("fsync_driver: #{e.message}")
      System.exit(1)
  end
end
