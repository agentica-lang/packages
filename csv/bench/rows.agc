## Rows per second of `Csv.parse`, of `Csv.feed` over chunks of 64 KiB and of `Csv.encode` on three generated tables of about 10 MB: one where half the fields
## are quoted, one with no quote at all, and one where every tenth row has a quoted field.
##
##   agentica bench/rows.agc [ROWS]

import Csv from "../src/csv"

def main() -> Void
  args = System.args()
  count = ROWS
  if args.size > 0
    count = args[0].to_i!
  end

  measure("quoted", mixed(count))
  measure("plain", plain(count))
  measure("tenth", tenth(count))
end

private

ROWS = 100_000
CHUNK = 65536

def measure(name: String, rows: List[List[String]]) -> Void
  t0 = Time.monotonic_ms()
  text = Csv.encode(rows).unwrap!
  encoded_ms = Time.monotonic_ms() - t0
  t1 = Time.monotonic_ms()
  parsed = Csv.parse(text).unwrap!
  parsed_ms = Time.monotonic_ms() - t1
  t2 = Time.monotonic_ms()
  fed = feed_chunks(text)
  fed_ms = Time.monotonic_ms() - t2
  puts("#{name}: #{rows.size} rows, #{text.bytes.size} bytes, round trip #{parsed == rows}, feed #{fed == rows.size}")
  puts("#{name}: encode #{per_second(rows.size, encoded_ms)} rows/s, parse #{per_second(rows.size, parsed_ms)} rows/s")
  puts("#{name}: feed #{per_second(rows.size, fed_ms)} rows/s")
end

# The rows that `Csv.feed` finishes over the text in chunks (the text is ASCII, so a byte cut is a character cut).
def feed_chunks(text: String) -> Int
  bytes = text.bytes
  state = Csv.reader().unwrap!
  count = 0
  at = 0
  while at < bytes.size
    size = CHUNK
    if bytes.size - at < size
      size = bytes.size - at
    end

    fed = Csv.feed(state, String.from_bytes(bytes.slice(at, size)).unwrap!).unwrap!
    count = count + fed.rows.size
    state = fed.reader
    at = at + size
  end

  count + Csv.finish(state).unwrap!.size
end

# Six fields of about 15 bytes, one with a comma and one with a quote, so that quoting is part of the work.
def mixed(count: Int) -> List[List[String]]
  (0...count).map(
    ->(i) { ["id#{i}", "name number #{i}", "a, b #{i}", "say \"#{i}\"", "plain text of row #{i}", "#{i * 7}"] },
  )
end

def plain(count: Int) -> List[List[String]] = (0...count).map(->(i) { plain_row(i, "a b #{i}") })

def plain_row(i: Int, third: String) -> List[String]
  ["id#{i}", "name number #{i}", third, "say #{i}", "plain text of row #{i}", "#{i * 7}"]
end

def tenth(count: Int) -> List[List[String]] = (0...count).map(->(i) { plain_row(i, third(i)) })

def third(i: Int) -> String
  return "a, b #{i}" if i % 10 == 0

  "a b #{i}"
end

def per_second(count: Int, ms: Int) -> Int
  return 0 if ms <= 0

  (count * 1000) / ms
end
