## Opens the database of its argument while the process has 20 free file descriptors, and prints the kind of the failure.
## Run it with a low limit of open files.

import Rocksdb from "../../src/rocksdb"

def main() -> Void
  path = System.args()[0]
  Rocksdb.close(Rocksdb.open("#{path}-first").unwrap!).unwrap!
  held = hold([])
  for file in held.take(20)
    File.close(file).unwrap!
  end

  case Rocksdb.open(path)
    ok(_) -> puts("no error")
    error(failure) -> puts(failure.kind)
  end
end

def hold(files: List[File.Handle]) -> List[File.Handle]
  case File.open("/dev/null")
    ok(file) -> hold(files.push(file))
    error(_) -> files
  end
end
