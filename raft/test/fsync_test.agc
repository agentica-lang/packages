import Disk from "../src/adapters/disk"
import Log from "../src/core/log"
import Places from "places"
import Ports from "../src/ports"
import Types from "../src/types"

# The order of the fsyncs, which no functional test can see: test/fsync_driver.agc runs one scenario of the disk
# store as
# a separate process with an LD_PRELOAD shim (test/fixtures/fsync_shim.c, compiled here with `cc`) that logs
# every fsync
# and fdatasync of a file or a directory, and the driver adds a mark to the same log where the storage
# claims something:
# a vote that returned, a write that was reported. A claim must come after the syncs that make it true. The shim logs
# the files that are deleted too, so a deletion is ordered against the syncs. It can also kill the process at one of
# those calls (FSYNC_SHIM_CRASH), and the crash tests reopen the directory and check that every claim of the dead
# process still holds. That is a process crash, not a power loss: a SIGKILL keeps the page cache, so what the crash
# tests prove is that recovery is right at each point of the sequence, and the order of the syncs is what the earlier
# tests check. Linux only.
private

# What the dead process claimed: the last term of each entry that was reported, and the highest snapshot reported.
struct Claims
  terms: Map[Int, Int]
  snapshot: Int
end

def failure(what: String, process: Process) -> Result[Void]
  text = case Process.output(process, 5_000)
    ok(output) -> output.stderr
    error(e) -> e.message
  end

  error("#{what} failed: #{text}", kind: "test.failed")
end

def finished(what: String, command: String, args: List[String], options: Process.Options) -> Result[Void]
  process = try Process.spawn_captured(command, args, options)
  code = try Process.wait(process, 60_000)
  return ok() if code == 0

  failure(what, process)
end

def shim(base: String) -> Result[String]
  library = "#{base}/fsync_shim.so"
  try finished(
    "cc",
    "cc",
    ["-shared", "-fPIC", "-O1", "-o", library, "test/fixtures/fsync_shim.c", "-ldl"],
    Process.Options(),
  )

  ok(library)
end

# The log of the scenario: the syncs and the marks, in the order they happened.
def trace(scenario: String, base: String, dir: String) -> Result[List[String]]
  library = try shim(base)
  log = "#{base}/fsync.log"
  options = Process.Options(env: {"LD_PRELOAD": library, "FSYNC_SHIM_LOG": log})
  try finished(scenario, System.executable(), ["test/fsync_driver.agc", scenario, dir, log], options)
  ok((try File.read_text(log)).split("\n"))
end

# Whether `patterns` are the starts of lines of `lines`, in this order (other lines may be between them).
def in_order?(lines: List[String], patterns: List[String]) -> Bool
  left = patterns
  for line in lines
    if not left.empty? and line.start_with?(left[0])
      left = left.drop(1)
    end
  end

  left.empty?
end

def ordered(scenario: String, patterns: Fn[String, List[String]]) -> Result[Void]
  return Test.skip("the fsync shim is for Linux") if System.os() != "linux"

  base = Places.fresh_dir()
  try Dir.mkdir(base)
  dir = "#{base}/store"
  lines = trace(scenario, base, dir)
  _ = Path.remove(base)
  wanted = patterns.call(dir)
  Test.assert(in_order?(try lines, wanted), "#{scenario}: expected #{wanted} in order in #{try lines}")
end

def segment(dir: String, first: Int) -> String = "#{dir}/0000000000000000000#{first}.log "

def test_a_vote_is_fsynced_with_its_directory_before_save_vote_returns() -> Result[Void]
  ordered("vote", ->(dir: String) { ["mark begin", "fsync #{dir}/vote.tmp ", "fsync #{dir} ", "mark voted"] })
end

def test_the_uid_is_fsynced_with_its_directory_before_the_storage_is_given() -> Result[Void]
  ordered("uid", ->(dir: String) { ["mark begin", "fsync #{dir}/uid.tmp ", "fsync #{dir} ", "mark opened"] })
end

def test_a_write_is_reported_after_the_fsync_of_its_segment_and_the_directory_that_holds_it() -> Result[Void]
  ordered("append", ->(dir: String) { ["mark begin", "fsync #{dir} ", "fdatasync #{segment(dir, 1)}", "mark done1"] })
end

# The commit index is kept lazily: sixty changes, each after a write that was reported, cost one file or two (the
# driver sets an interval of an hour, so the count is the same on a slow machine), each after the fsync of the entries
# that it counts, and the last value is the one on the disk (`Disk.storage` loads it).
def test_the_commit_file_is_written_once_or_twice_and_after_the_fsync_of_the_entries_it_counts() -> Result[Void]
  return Test.skip("the fsync shim is for Linux") if System.os() != "linux"

  base = Places.fresh_dir()
  try Dir.mkdir(base)
  dir = "#{base}/store"
  lines = try trace("commit", base, dir)
  written = lines.select(->(line) { line.start_with?("fsync #{dir}/commit.tmp ") }).size
  try Test.assert(written >= 1 and written <= 2, "the commit file was fsynced #{written} times for 60 changes")
  first = lines.find_index(->(line) { line.start_with?("fsync #{dir}/commit.tmp ") }).unwrap!
  reported = lines.find_index(->(line) { line == "mark done1" }).unwrap!
  try Test.assert(
    reported < first and in_order?(lines, ["fdatasync #{segment(dir, 1)}", "mark done1"]),
    "the commit file was fsynced before the entries that it counts were reported: #{lines}",
  )

  disk = try Disk.storage(dir)
  saved = try disk.load.call()
  disk.close.call()
  _ = Path.remove(base)
  try Test.eq(saved.commit, 60)
  Test.eq(Log.last_index(saved.log), 60)
end

def test_a_segment_is_sealed_and_its_successor_is_in_the_directory_before_the_successor_is_synced() -> Result[Void]
  ordered(
    "roll",
    ->(dir: String) {
      [
        "mark done1",
        "mark begin",
        "fdatasync #{segment(dir, 1)}",
        "fsync #{dir} ",
        "fdatasync #{segment(dir, 2)}",
        "mark done2",
      ]
    },
  )
end

def test_a_cut_at_the_end_of_a_segment_fsyncs_the_directory_before_the_write_is_reported() -> Result[Void]
  ordered("cut", ->(dir: String) { ["mark begin", "fsync #{dir} ", "fdatasync #{segment(dir, 2)}", "mark done_cut"] })
end

def test_a_snapshot_is_durable_with_its_directory_before_the_segments_below_it_are_deleted_and_then_reported() -> Result[Void]
  ordered(
    "snapshot",
    ->(dir: String) {
      [
        "mark begin",
        "fsync #{dir}/snapshot.tmp ",
        "fsync #{dir} ",
        "unlink #{dir}/00000000000000000001.log",
        "unlink #{dir}/00000000000000000002.log",
        "fsync #{dir}/.sync.tmp ",
        "fsync #{dir} ",
        "mark done_snapshot",
      ]
    },
  )
end

def claims_of(lines: List[String]) -> Claims
  claims = Claims(terms: {}, snapshot: 0)
  for line in lines
    parts = line.split(" ")
    # The driver writes both numbers itself.
    if parts.size == 4 and parts[1] == "acked"
      claims = Claims(terms: claims.terms.put(parts[2].to_i!, parts[3].to_i!), snapshot: claims.snapshot)
    elsif parts.size == 3 and parts[1] == "snapshot"
      claims = Claims(terms: claims.terms, snapshot: parts[2].to_i!)
    end
  end

  claims
end

def entry(index: Int, term: Int) -> Types.Entry
  Types.Entry(index: index, term: term, kind: Types.EntryKind.Command, data: "entry #{index} term #{term}".bytes)
end

# Runs the scenario until the shim kills it at `crash` ("before|after N call path", DIR for the directory). `previous`
# is the start of the log line before the call, which says that the count N is the call that the test means.
def crashed(scenario: String, crash: String, previous: String, base: String, dir: String) -> Result[Claims]
  library = try shim(base)
  log = "#{base}/fsync.log"
  env = {"LD_PRELOAD": library, "FSYNC_SHIM_LOG": log, "FSYNC_SHIM_CRASH": crash.replace("DIR", dir)}
  process = try Process.spawn_captured(
    System.executable(),
    ["test/fsync_driver.agc", scenario, dir, log],
    Process.Options(env: env),
  )

  code = try Process.wait(process, 60_000)
  lines = (try File.read_text(log)).split("\n")
  killed = lines.find_index(->(line) { line == "crash" })
  try Test.assert(code != 0 and killed.some?, "#{scenario} #{crash}: it was not killed")
  before = lines[killed.unwrap! - 2]
  try Test.assert(
    before.start_with?(previous.replace("DIR", dir)),
    "#{scenario} #{crash}: killed after #{before}, not after #{previous}",
  )

  ok(claims_of(lines))
end

def reopened(dir: String) -> Result[Ports.Saved]
  disk = try Disk.storage(dir)
  saved = disk.load.call()
  disk.close.call()
  saved
end

def appended_after_recovery(dir: String, last: Int) -> Result[Void]
  disk = try Disk.storage(dir)
  try disk.load.call()
  try disk.write.call(none, [entry(last + 1, 3)], -> { nil })
  disk.close.call()
  saved = try reopened(dir)
  Test.assert(Log.entry_at(saved.log, last + 1) == some(entry(last + 1, 3)), "a write after the recovery is lost")
end

# Everything that was reported is there, as an entry or inside the snapshot, and what `load` gives is one log.
def kept(point: String, dir: String, claims: Claims) -> Result[Void]
  saved = try reopened(dir)
  base = Log.base_index(saved.log)
  held = saved.snapshot.map(->(snapshot) { snapshot.index }).unwrap_or(0)
  try Test.assert(base == held, "#{point}: the log is based at #{base} and the snapshot is at #{held}")
  try Test.assert(
    base >= claims.snapshot,
    "#{point}: the snapshot at #{claims.snapshot} was reported, load has #{base}",
  )

  try Test.assert(Log.consecutive?(base, Log.to_list(saved.log)), "#{point}: the entries are not one run")
  for index in claims.terms.keys
    wanted = some(entry(index, claims.terms.get(index, 0)))
    try Test.assert(index <= base or Log.entry_at(saved.log, index) == wanted, "#{point}: the entry #{index} is lost")
  end

  try Test.assert(not (try Dir.list(dir)).any?(->(name) { name.end_with?(".tmp") }), "#{point}: a tmp is left")

  appended_after_recovery(dir, Log.last_index(saved.log))
end

# Each point is "CRASH @ PREVIOUS": where the shim kills the process, and the line of the log just before that call.
def survives(scenario: String, points: List[String]) -> Result[Void]
  return Test.skip("the fsync shim is for Linux") if System.os() != "linux"

  for point in points
    crash = point.split(" @ ")[0]
    base = Places.fresh_dir()
    try Dir.mkdir(base)
    dir = "#{base}/store"
    claims = crashed(scenario, crash, point.split(" @ ")[1], base, dir)
    result = case claims
      ok(held) -> kept("#{scenario} #{crash}", dir, held)
      error(e) -> error(e)
    end

    _ = Path.remove(base)
    try result
  end

  ok()
end

def seg(index: Int) -> String = "DIR/0000000000000000000#{index}.log"

# The store of `crash_keep` is killed in the write of the third entry, and in the snapshot at 3, which keeps the
# fourth: the snapshot file is written, renamed, then the segments below it go and the directory is synced.
def test_a_process_killed_around_a_write_or_a_snapshot_that_keeps_the_tail_loses_nothing_reported() -> Result[Void]
  survives(
    "crash_keep",
    [
      "before 1 fdatasync #{seg(3)} @ fsync DIR ",
      "after 1 fdatasync #{seg(3)} @ fsync DIR ",
      "before 1 fsync DIR/snapshot.tmp @ mark begin",
      "after 1 fsync DIR/snapshot.tmp @ mark begin",
      "before 1 unlink #{seg(1)} @ fsync DIR ",
      "after 1 unlink #{seg(1)} @ fsync DIR ",
      "before 5 fsync DIR/.sync.tmp @ unlink #{seg(3)}",
      "before 1 fdatasync #{seg(5)} @ fsync DIR ",
    ],
  )
end

# A snapshot that replaces the log: killed after the newest segment is deleted, after the last one, and in the
# creation of the segment that follows the snapshot.
def test_a_process_killed_in_a_snapshot_that_replaces_the_log_loses_nothing_reported() -> Result[Void]
  survives(
    "crash_drop",
    [
      "after 1 unlink #{seg(4)} @ fsync DIR ",
      "after 1 unlink #{seg(1)} @ unlink #{seg(2)}",
      "before 5 fsync DIR/.sync.tmp @ unlink #{seg(1)}",
      "before 6 fsync DIR/.sync.tmp @ fsync DIR ",
      "before 2 fdatasync #{seg(4)} @ mark snapshot 3",
    ],
  )
end
