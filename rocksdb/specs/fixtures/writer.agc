## Writes batches of two keys to the database of its argument, without end, and prints the number of each batch once it
## is acknowledged.

import Rocksdb from "../../src/rocksdb"

def main() -> Void
  db = Rocksdb.open(System.args()[0]).unwrap!
  count = 0
  while true
    n = count.to_s.bytes
    Rocksdb.write(db, [Rocksdb.Write.Put("a".bytes + n, n), Rocksdb.Write.Put("b".bytes + n, n)]).unwrap!
    count += 1
    puts(count)
    IO.flush()
  end
end
