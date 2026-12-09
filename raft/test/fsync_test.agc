import Places from "places"

# The order of the fsyncs, which no functional test can see: test/fsync_driver.agc runs one scenario of the disk store
# as a
# separate process with an LD_PRELOAD shim (test/fixtures/fsync_shim.c, compiled here with `cc`) that logs every
# fsync and
# fdatasync of a file or a directory, and the driver adds a mark to the same log where the storage claims something:
# a vote
# that returned, a write that was reported. A claim must come after the syncs that make it true. The shim logs the
# files that are deleted too, so a deletion is ordered against the syncs. Linux only.
private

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

def test_a_write_is_reported_after_the_fsync_of_its_segment_and_the_directory_that_holds_it() -> Result[Void]
  ordered("append", ->(dir: String) { ["mark begin", "fsync #{dir} ", "fdatasync #{segment(dir, 1)}", "mark done1"] })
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
