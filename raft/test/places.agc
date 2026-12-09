## A fresh place for the storages of the tests: a new directory under /tmp (the disk) or a new store (the memory).

import Conformance from "../src/conformance"
import Disk from "../src/adapters/disk"
import Memstore from "../src/adapters/memstore"

## A path that nothing uses yet; the test removes it.
def fresh_dir() -> String = "/tmp/raft-disk-#{OpenSSL.Random.uuid()}"

def memory() -> Result[Conformance.Place]
  store = Memstore.new()
  ok(Conformance.Place(open: -> { ok(Memstore.storage(store)) }, remove: -> { nil }))
end

def disk(options: Disk.Options) -> Result[Conformance.Place]
  dir = fresh_dir()
  ok(Conformance.Place(open: -> { Disk.storage(dir, options) }, remove: -> { _ = Path.remove(dir) }))
end
