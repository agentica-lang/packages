import Prop from "pkg/prop/prop"
import Record from "../src/adapters/record"
import Types from "../src/types"

# The vectors are worked out by hand: the Term bytes of an entry are a CBOR map (a4: four pairs) of the keys index,
# term, kind and data; a record is the length of those bytes (0x20 for the first entry), the crc32 of the length
# and the
# body (checked with zlib.crc32 of Python) and the body.
private

BODY_A = "a465696e64657801647465726d01646b696e6482644e6f6f7080646461746140"
# Index 1, term 1, a Noop, no data.
RECORD_A = "00000020a480ad5b#{BODY_A}"
# Index 2, term 3, a Command with the data "hi".
RECORD_B = "0000002585b4a538a465696e64657802647465726d03646b696e648267436f6d6d616e64806464617461426869"
# The same as A, with the index 3 (a term below the 3 of B), then with the index 0.
RECORD_3 = "0000002034e68b06a465696e64657803647465726d01646b696e6482644e6f6f7080646461746140"
RECORD_0 = "00000020010b3d55a465696e64657800647465726d01646b696e6482644e6f6f7080646461746140"
# Bad crc for B and for A.
BAD_B = "0000002585b4a539a465696e64657802647465726d03646b696e648267436f6d6d616e64806464617461426869"
BAD_A = "00000020a480ad5aa465696e64657801647465726d01646b696e6482644e6f6f7080646461746140"
# The smallest whole record: a body of 1 byte (not an entry), length 1, crc32 of 00000001 01.
NINE = "00000001a83ef6ca01"
# The Term bytes of a Command entry with index 1, term 1 and `n` bytes of data are 39 bytes (the map a4 with its
# keys, the
# kind 82 67 "Command" 80, and the head 5a of the byte string with its 4-byte length) and the data. The headers of the
# records of 1048537 and 1048538 bytes of data, which make a body of 1 MiB and one byte over it, are
# struct.pack(">II", len(body), zlib.crc32(struct.pack(">I", len(body)) + body)) in Python.
HEADER_1_MIB = "00100000ecbaf388"
HEADER_1_MIB_PLUS_1 = "00100001f51455e2"

def entry_a() -> Types.Entry
  Types.Entry(index: 1, term: 1, kind: Types.EntryKind.Noop, data: Bytes.from_list([]).unwrap!)
end

def entry_b() -> Types.Entry = Types.Entry(index: 2, term: 3, kind: Types.EntryKind.Command, data: "hi".bytes)

def bytes_of(hex: String) -> Bytes = OpenSSL.Digest.hexdecode(hex).unwrap!

def decoded(hex: String) -> Result[Record.Decoded] = Record.decode_all(bytes_of(hex))

def kind_of[T](result: Result[T]) -> String
  case result
    ok(_) -> "ok"
    error(e) -> e.kind
  end
end

def read_of(entries: List[Types.Entry], offset: Int, tail: Record.Tail) -> Result[Record.Decoded]
  ok(Record.Decoded(entries: entries, offset: offset, tail: tail))
end

def zeros(count: Int) -> Bytes = bytes_of("00" * count)

def command(data: Int, index: Int = 1, term: Int = 1) -> Types.Entry
  Types.Entry(index: index, term: term, kind: Types.EntryKind.Command, data: ("x" * data).bytes)
end

def test_one_record_is_read_back_and_written_as_the_vector() -> Result[Void]
  try Test.eq(decoded(RECORD_A), read_of([entry_a()], 40, Record.Tail.Clean))
  try Test.eq(try Record.encode(entry_a()), bytes_of(RECORD_A))
  Test.eq(try Record.encode(entry_b()), bytes_of(RECORD_B))
end

def test_two_records_and_the_empty_stream() -> Result[Void]
  try Test.eq(decoded(RECORD_A + RECORD_B), read_of([entry_a(), entry_b()], 85, Record.Tail.Clean))
  Test.eq(decoded(""), read_of([], 0, Record.Tail.Clean))
end

def test_a_torn_tail_at_every_cut_point_of_the_last_record_stops_where_it_starts() -> Result[Void]
  stream = bytes_of(RECORD_A + RECORD_B)
  for cut in 41...stream.size
    try Test.eq(Record.decode_all(stream.take(cut)), read_of([entry_a()], 40, Record.Tail.Torn))
  end

  Test.eq(Record.decode_all(stream.take(40)), read_of([entry_a()], 40, Record.Tail.Clean))
end

def test_a_bad_crc_stops_the_read_and_says_whether_a_whole_record_follows() -> Result[Void]
  try Test.eq(decoded(RECORD_A + BAD_B), read_of([entry_a()], 40, Record.Tail.Torn))
  try Test.eq(decoded(BAD_A), read_of([], 0, Record.Tail.Torn))
  try Test.eq(decoded(BAD_A + RECORD_B), read_of([], 0, Record.Tail.Hole))
  try Test.eq(decoded(RECORD_A + BAD_B + RECORD_3), read_of([entry_a()], 40, Record.Tail.Hole))
  # A whole record of 9 bytes at the very end is seen.
  try Test.eq(decoded(RECORD_A + BAD_B + NINE), read_of([entry_a()], 40, Record.Tail.Hole))
  Test.eq(decoded(RECORD_A + BAD_B + NINE.slice(0, 16)), read_of([entry_a()], 40, Record.Tail.Torn))
end

def test_a_garbage_length_is_bounded_and_never_read() -> Result[Void]
  huge = "ffffffff00000000#{BODY_A}"
  over = "01000000000000000000"
  try Test.eq(decoded(RECORD_A + huge), read_of([entry_a()], 40, Record.Tail.Torn))
  try Test.eq(decoded(RECORD_A + over), read_of([entry_a()], 40, Record.Tail.Torn))
  try Test.eq(decoded(RECORD_A + "0000000000000000"), read_of([entry_a()], 40, Record.Tail.Torn))
  try Test.eq(decoded(RECORD_A + huge + RECORD_B), read_of([entry_a()], 40, Record.Tail.Hole))
  Test.eq(decoded("00000020a480"), read_of([], 0, Record.Tail.Torn))
end

def test_a_gap_a_regression_a_term_that_falls_and_an_index_below_one_are_corrupt() -> Result[Void]
  stale = Record.encode(Types.Entry(index: 3, term: 2, kind: Types.EntryKind.Noop, data: "".bytes))
  try Test.eq(kind_of(decoded(RECORD_A + RECORD_3)), Types.CORRUPT)
  try Test.eq(kind_of(decoded(RECORD_A + RECORD_B + RECORD_3)), Types.CORRUPT)
  try Test.eq(kind_of(Record.decode_all(bytes_of(RECORD_A + RECORD_B) + try stale)), Types.CORRUPT)
  try Test.eq(kind_of(decoded(RECORD_B + RECORD_A)), Types.CORRUPT)
  try Test.eq(kind_of(decoded(RECORD_A + RECORD_A)), Types.CORRUPT)
  Test.eq(kind_of(decoded(RECORD_0)), Types.CORRUPT)
end

def test_a_body_that_is_not_an_entry_under_a_good_crc_is_corrupt() -> Result[Void]
  try Test.eq(kind_of(decoded(NINE)), Types.CORRUPT)
  Test.eq(kind_of(decoded(RECORD_A + NINE)), Types.CORRUPT)
end

def test_the_crc_of_a_body_of_one_mebibyte_and_one_byte_over_is_the_vector() -> Result[Void]
  try Test.eq(hex((try Record.encode(command(1_048_537))).take(8)), HEADER_1_MIB)
  try Test.eq(hex((try Record.encode(command(1_048_538))).take(8)), HEADER_1_MIB_PLUS_1)
  entry = command(1_500_000)
  record = try Record.encode(entry)
  try Test.eq(Record.decode_all(record), read_of([entry], record.size, Record.Tail.Clean))
  flipped = record.take(1_400_000) + Bytes.from_list([0]).unwrap! + record.drop(1_400_001)
  Test.eq(Record.decode_all(flipped), read_of([], 0, Record.Tail.Torn))
end

def hex(bytes: Bytes) -> String = OpenSSL.Digest.hexencode(bytes)

def test_the_biggest_body_is_a_record_and_one_byte_over_is_too_large() -> Result[Void]
  # The bytes of an entry are 39 bytes and its data when the data is over 65535 bytes.
  entry = command(Record.MAX_BODY - 39)
  record = try Record.encode(entry)
  try Test.eq(record.size, Record.MAX_BODY + 8)
  try Test.eq(Record.decode_all(record), read_of([entry], record.size, Record.Tail.Clean))
  Test.eq(kind_of(Record.encode(command(Record.MAX_BODY - 38))), Types.TOO_LARGE)
end

# The search after a bad record is bounded: a long tail of zeros is fast (the test has a budget of steps) and torn, and
# a whole record that starts farther than `SCAN` bytes after the bad one is not seen.
def test_a_long_tail_of_zeros_is_torn_and_the_search_for_a_whole_record_is_bounded() -> Result[Void]
  stream = bytes_of(RECORD_A)
  try Test.eq(Record.decode_all(stream + zeros(4_194_304)), read_of([entry_a()], 40, Record.Tail.Torn))
  next_at = Record.SCAN
  try Test.eq(
    Record.decode_all(stream + zeros(next_at) + bytes_of(RECORD_B)),
    read_of([entry_a()], 40, Record.Tail.Hole),
  )

  Test.eq(
    Record.decode_all(stream + zeros(next_at + 1) + bytes_of(RECORD_B)),
    read_of([entry_a()], 40, Record.Tail.Torn),
  )
end

def kinds() -> Prop.Gen[Types.EntryKind]
  Prop.one_of([Types.EntryKind.Command, Types.EntryKind.Noop, Types.EntryKind.Config, Types.EntryKind.Version])
end

def shown(list: List[Types.Entry]) -> String
  list.map(->(e) { "#{e.index}:#{e.term}:#{e.kind}:#{e.data.to_a}" }).join(" ")
end

# Up to `most` entries with consecutive indexes from any first index, terms that never fall and data of up to 20 bytes.
def entries(most: Int) -> Prop.Gen[List[Types.Entry]]
  one = Prop.pair(Prop.int(0, 2), Prop.pair(kinds(), Prop.bytes(0, 20)))
  Prop.map_shown(Prop.pair(Prop.int(1, 1_000_000), Prop.list(one, most)), &shown) do |p|
    found: List[Types.Entry] = []
    term = 1
    for k in 0...p.second.size
      item = p.second[k]
      term = term + item.first
      found = found.push(
        Types.Entry(index: p.first + k, term: term, kind: item.second.first, data: item.second.second),
      )
    end

    found
  end
end

def stream_of(list: List[Types.Entry]) -> Bytes = Bytes.concat(list.map(->(e) { Record.encode(e).unwrap! }))

# Where each record ends, from the first one.
def ends_of(list: List[Types.Entry]) -> List[Int]
  found: List[Int] = []
  total = 0
  for entry in list
    total = total + Record.encode(entry).unwrap!.size
    found = found.push(total)
  end

  found
end

# Where the first `count` records end.
def end_of(ends: List[Int], count: Int) -> Int
  if count == 0
    0
  else
    ends[count - 1]
  end
end

def cut_tail(cut: Int, offset: Int) -> Record.Tail
  if cut == offset
    Record.Tail.Clean
  else
    Record.Tail.Torn
  end
end

# A whole record follows the damaged one unless it is the last.
def flip_tail(hit: Int, count: Int) -> Record.Tail
  if hit == count - 1
    Record.Tail.Torn
  else
    Record.Tail.Hole
  end
end

def outcome(result: Result[Record.Decoded]) -> String
  case result
    ok(d) -> "#{shown(d.entries)} @#{d.offset} #{d.tail}"
    error(e) -> e.kind
  end
end

def test_every_stream_of_entries_is_read_back_whole() -> Result[Void]
  Prop.check(entries(8), Prop.Config(runs: 100)) do |list|
    stream = stream_of(list)
    Prop.eq(outcome(Record.decode_all(stream)), "#{shown(list)} @#{stream.size} #{Record.Tail.Clean}")
  end
end

# A truncation reads the records that are whole before the cut: the offset is where the last of them ends, and the tail
# is clean when the cut is there and torn when it is not.
def test_every_truncation_of_a_stream_is_the_prefix_of_the_whole_records_before_the_cut() -> Result[Void]
  Prop.check(entries(4), Prop.Config(runs: 30)) do |list|
    stream = stream_of(list)
    ends = ends_of(list)
    for cut in 0..stream.size
      whole = ends.select(->(e) { e <= cut }).size
      offset = end_of(ends, whole)
      tail = cut_tail(cut, offset)
      try Prop.eq(outcome(Record.decode_all(stream.take(cut))), "#{shown(list.take(whole))} @#{offset} #{tail}")
    end

    ok()
  end
end

def test_a_flipped_byte_stops_the_read_at_its_record_and_gives_no_other_entry() -> Result[Void]
  flips = Prop.pair(Prop.int(0, 100_000), Prop.int(1, 255))
  Prop.check(Prop.pair(entries(5), flips), Prop.Config(runs: 100)) do |p|
    list = p.first
    try Prop.assume(not list.empty?)

    stream = stream_of(list)
    at = p.second.first % stream.size
    damaged = stream.take(at) + Bytes.from_list([stream[at].bit_xor(p.second.second)]).unwrap! + stream.drop(at + 1)
    ends = ends_of(list)
    hit = ends.select(->(e) { e <= at }).size
    tail = flip_tail(hit, list.size)
    wanted = "#{shown(list.take(hit))} @#{end_of(ends, hit)} #{tail}"
    Prop.eq(outcome(Record.decode_all(damaged)), wanted)
  end
end

def consecutive(list: List[Types.Entry]) -> List[Int]
  if list.empty?
    []
  else
    (0...list.size).map(->(k) { list[0].index + k })
  end
end

# Bytes from a disk may be anything: what comes back is an error, or entries that are exactly the prefix of the bytes.
def sound(stream: Bytes) -> Result[Void]
  case Record.decode_all(stream)
    ok(d) ->
      try Prop.eq(d.offset, stream_of(d.entries).size)
      try Prop.eq(stream_of(d.entries) == stream.take(d.offset), true)
      try Prop.eq(d.tail == Record.Tail.Clean, d.offset == stream.size)
      Prop.eq(d.entries.map(->(e) { e.index }), consecutive(d.entries))

    error(e) -> Prop.eq(e.kind, Types.CORRUPT)
  end
end

def test_random_bytes_never_halt_and_never_give_a_wrong_entry() -> Result[Void]
  try Prop.check(Prop.bytes(0, 200), Prop.Config(runs: 200)) do |bytes| sound(bytes) end

  spliced = Prop.pair(entries(4), Prop.pair(Prop.int(0, 100_000), Prop.bytes(0, 12)))
  Prop.check(spliced, Prop.Config(runs: 100)) do |p|
    stream = stream_of(p.first)
    at = p.second.first % (stream.size + 1)
    sound(stream.take(at) + p.second.second + stream.drop(at + p.second.second.size))
  end
end
