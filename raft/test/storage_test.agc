import Conformance from "../src/conformance"
import Disk from "../src/adapters/disk"
import Places from "places"

# The cases that every storage passes, on the memory store and on the disk store: with the default segment, and
# with one
# so small that the log is in a file for each entry or two, so the rolls and the cuts across files are in the cases.
private

def passes(make: Conformance.Maker) -> Result[Void]
  outcomes = Conformance.run_all(make)
  try Test.eq(Conformance.failures(outcomes), "")
  Test.eq(outcomes.size, Conformance.names().size)
end

def small() -> Result[Conformance.Place] = Places.disk(Disk.Options(segment_bytes: 120))

def test_the_memory_store_passes_every_contract_case() -> Result[Void] = passes(&Places.memory)

def test_the_disk_store_passes_every_contract_case() -> Result[Void] = passes(-> { Places.disk(Disk.Options()) })

def test_the_disk_store_with_small_segments_passes_every_contract_case() -> Result[Void] = passes(&small)

def test_a_case_that_is_not_in_the_suite_is_refused() -> Result[Void]
  Test.eq(Conformance.run("nothing", &Places.memory).ok?, false)
end
