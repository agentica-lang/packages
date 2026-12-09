import Disk from "../src/adapters/disk"
import Types from "../src/types"

# The program under test of fsync_test.agc: one scenario on a directory, with a mark in the log of the fsync shim
# at each
# point where the storage claims something (a vote that returned, a write that was reported). Run as
# `agentica test/fsync_driver.agc SCENARIO DIR LOG`.

def mark(log: String, name: String) -> Void
  _ = File.append_text(log, "mark #{name}\n", 5_000)
end

def entry(index: Int) -> Types.Entry
  Types.Entry(index: index, term: 1, kind: Types.EntryKind.Command, data: "entry #{index}".bytes)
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

def append(dir: String, log: String) -> Result[Void]
  disk = try Disk.storage(dir)
  mark(log, "begin")
  try disk.write.call(none, [entry(1)], reported(log, "done1"))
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
  made = Types.Snapshot(index: 3, term: 1, members: ["a"], bytes: "state".bytes)
  try disk.save_snapshot.call(made, Types.Tail.Keep, reported(log, "done_snapshot"))
  disk.close.call()
  ok()
end

def run(scenario: String, dir: String, log: String) -> Result[Void]
  case scenario
    "vote" -> vote(dir, log)
    "append" -> append(dir, log)
    "roll" -> roll(dir, log)
    "cut" -> cut(dir, log)
    "snapshot" -> snapshot(dir, log)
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
