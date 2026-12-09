import Prop from "pkg/prop/prop"
import Binary from "std/binary"
import Record from "../src/adapters/record"
import Types from "../src/types"

# The vectors are worked out by hand: the Term bytes of an entry are a CBOR map (a4: four pairs) of the keys
# index, term,
# kind and data; a record is the length of those bytes (0x20 for the first entry), the crc32 of the length and the body
# (checked with zlib.crc32 of Python) and the body. The last test runs a peer in Python for the framing and the cut.
private

PEER = "test/record_peer.py"
PEER_MS = 20_000
BODY_A = "a465696e64657801647465726d01646b696e6482644e6f6f7080646461746140"
# Index 1, term 1, a Noop, no data.
RECORD_A = "00000020a480ad5b#{BODY_A}"
# Index 2, term 3, a Command with the data "hi".
RECORD_B = "0000002585b4a538a465696e64657802647465726d03646b696e648267436f6d6d616e64806464617461426869"
# The same as A, with the index 3, then with the index 0.
RECORD_3 = "0000002034e68b06a465696e64657803647465726d01646b696e6482644e6f6f7080646461746140"
RECORD_0 = "00000020010b3d55a465696e64657800647465726d01646b696e6482644e6f6f7080646461746140"
# Bad crc for B and for A.
BAD_B = "0000002585b4a539a465696e64657802647465726d03646b696e648267436f6d6d616e64806464617461426869"
BAD_A = "00000020a480ad5aa465696e64657801647465726d01646b696e6482644e6f6f7080646461746140"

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

def cut_of(entries: List[Types.Entry], offset: Int) -> Result[Record.Decoded]
  ok(Record.Decoded(entries: entries, offset: offset))
end

def test_one_record_is_read_back_and_written_as_the_vector() -> Result[Void]
  try Test.eq(decoded(RECORD_A), cut_of([entry_a()], 40))
  try Test.eq(try Record.encode(entry_a()), bytes_of(RECORD_A))
  Test.eq(try Record.encode(entry_b()), bytes_of(RECORD_B))
end

def test_two_records_and_the_empty_stream() -> Result[Void]
  try Test.eq(decoded(RECORD_A + RECORD_B), cut_of([entry_a(), entry_b()], 85))
  Test.eq(decoded(""), cut_of([], 0))
end

def test_a_torn_tail_at_every_cut_point_of_the_last_record_is_cut_where_it_starts() -> Result[Void]
  stream = bytes_of(RECORD_A + RECORD_B)
  for cut in 40...stream.size
    try Test.eq(Record.decode_all(stream.take(cut)), cut_of([entry_a()], 40))
  end

  ok()
end

def test_a_bad_crc_in_the_last_record_is_cut_and_in_a_middle_record_is_corrupt() -> Result[Void]
  bad_b = BAD_B
  try Test.eq(decoded(RECORD_A + bad_b), cut_of([entry_a()], 40))
  try Test.eq(decoded(BAD_A), cut_of([], 0))
  try Test.eq(kind_of(decoded(BAD_A + RECORD_B)), Types.CORRUPT)
  Test.eq(kind_of(decoded(RECORD_A + bad_b + RECORD_3)), Types.CORRUPT)
end

def test_a_garbage_length_is_bounded_and_never_read() -> Result[Void]
  huge = "ffffffff00000000#{BODY_A}"
  over = "01000000000000000000"
  try Test.eq(decoded(RECORD_A + huge), cut_of([entry_a()], 40))
  try Test.eq(decoded(RECORD_A + over), cut_of([entry_a()], 40))
  try Test.eq(decoded(RECORD_A + "0000000000000000"), cut_of([entry_a()], 40))
  try Test.eq(kind_of(decoded(RECORD_A + huge + RECORD_B)), Types.CORRUPT)
  Test.eq(decoded("00000020a480"), cut_of([], 0))
end

def test_a_gap_a_regression_and_an_index_below_one_are_corrupt_even_in_the_last_record() -> Result[Void]
  try Test.eq(kind_of(decoded(RECORD_A + RECORD_3)), Types.CORRUPT)
  try Test.eq(kind_of(decoded(RECORD_B + RECORD_A)), Types.CORRUPT)
  try Test.eq(kind_of(decoded(RECORD_A + RECORD_A)), Types.CORRUPT)
  Test.eq(kind_of(decoded(RECORD_0)), Types.CORRUPT)
end

def test_a_body_that_is_not_an_entry_under_a_good_crc_is_corrupt() -> Result[Void]
  # The record of the Term bytes of the number 1 (0x01): length 1, crc32 of 00000001 01.
  length = bytes_of("00000001")
  crc = Binary.write_u32_be((try Zlib.crc32(length + bytes_of("01"))).to_uint32!)
  Test.eq(kind_of(Record.decode_all(length + crc + bytes_of("01"))), Types.CORRUPT)
end

def test_a_body_over_a_chunk_of_the_crc_is_whole_and_covered_by_it() -> Result[Void]
  entry = Types.Entry(index: 1, term: 1, kind: Types.EntryKind.Command, data: ("x" * 1_500_000).bytes)
  record = try Record.encode(entry)
  try Test.eq(Record.decode_all(record), cut_of([entry], record.size))
  flipped = record.take(1_400_000) + Bytes.from_list([0]).unwrap! + record.drop(1_400_001)
  Test.eq(Record.decode_all(flipped), cut_of([], 0))
end

def test_an_entry_over_the_limit_is_too_large() -> Result[Void]
  data = ("x" * Record.MAX_BODY).bytes
  entry = Types.Entry(index: 1, term: 1, kind: Types.EntryKind.Command, data: data)
  Test.eq(kind_of(Record.encode(entry)), Types.TOO_LARGE)
end

def kinds() -> Prop.Gen[Types.EntryKind]
  Prop.one_of([Types.EntryKind.Command, Types.EntryKind.Noop, Types.EntryKind.Config])
end

def shown(list: List[Types.Entry]) -> String
  list.map(->(e) { "#{e.index}:#{e.term}:#{e.kind}:#{e.data.to_a}" }).join(" ")
end

# Up to `most` entries with consecutive indexes from any first index and data of up to 20 bytes.
def entries(most: Int) -> Prop.Gen[List[Types.Entry]]
  one = Prop.pair(Prop.int(0, 5), Prop.pair(kinds(), Prop.bytes(0, 20)))
  Prop.map_shown(Prop.pair(Prop.int(1, 1_000_000), Prop.list(one, most)), &shown) do |p|
    (0...p.second.size).map(
      ->(k) {
        item = p.second[k]
        Types.Entry(index: p.first + k, term: item.first, kind: item.second.first, data: item.second.second)
      },
    )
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

def flipped_outcome(list: List[Types.Entry], at: Int, last_start: Int) -> String
  if at >= last_start
    "#{shown(list.take(list.size - 1))} @#{last_start}"
  else
    Types.CORRUPT
  end
end

def outcome(result: Result[Record.Decoded]) -> String
  case result
    ok(d) -> "#{shown(d.entries)} @#{d.offset}"
    error(e) -> e.kind
  end
end

def test_every_stream_of_entries_is_read_back_whole() -> Result[Void]
  Prop.check(entries(8), Prop.Config(runs: 100)) do |list|
    stream = stream_of(list)
    Prop.eq(outcome(Record.decode_all(stream)), "#{shown(list)} @#{stream.size}")
  end
end

# A truncation decodes to the records that are whole before the cut, and the offset is where the last of them ends.
def test_every_truncation_of_a_stream_is_the_prefix_of_the_whole_records_before_the_cut() -> Result[Void]
  Prop.check(entries(4), Prop.Config(runs: 30)) do |list|
    stream = stream_of(list)
    ends = ends_of(list)
    for cut in 0..stream.size
      whole = ends.select(->(e) { e <= cut }).size
      offset = end_of(ends, whole)
      try Prop.eq(outcome(Record.decode_all(stream.take(cut))), "#{shown(list.take(whole))} @#{offset}")
    end

    ok()
  end
end

# A flipped byte in the last record cuts it; one in any record before is corrupt; no flip gives another entry.
def test_a_flipped_byte_is_cut_in_the_last_record_and_corrupt_before_it() -> Result[Void]
  flips = Prop.pair(Prop.int(0, 100_000), Prop.int(1, 255))
  Prop.check(Prop.pair(entries(5), flips), Prop.Config(runs: 100)) do |p|
    list = p.first
    try Prop.assume(not list.empty?)

    stream = stream_of(list)
    at = p.second.first % stream.size
    damaged = stream.take(at) + Bytes.from_list([stream[at].bit_xor(p.second.second)]).unwrap! + stream.drop(at + 1)
    ends = ends_of(list)
    last_start = end_of(ends, list.size - 1)
    wanted = flipped_outcome(list, at, last_start)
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
      try Prop.eq(d.offset <= stream.size, true)
      try Prop.eq(d.offset, stream_of(d.entries).size)
      try Prop.eq(stream_of(d.entries) == stream.take(d.offset), true)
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

def peer(mode: String, arguments: List[String]) -> Result[List[String]]
  options = Process.Options(timeout_ms: PEER_MS)
  process = try Process.spawn_captured("python3", ["-I", PEER, mode] + arguments, options)
  output = try Process.output(process, PEER_MS)
  _ = Process.wait(process, PEER_MS)
  ok(output.stdout.split("\n").select { |line| line != "" })
end

def hex(bytes: Bytes) -> String = OpenSSL.Digest.hexencode(bytes)

def dash(text: String) -> String
  if text == ""
    "-"
  else
    text
  end
end

# What the peer prints for a stream, from what `decode_all` gives.
def peer_line(stream: Bytes) -> String
  case Record.decode_all(stream)
    ok(d) ->
      bodies = d.entries.map(->(e) { hex(Record.encode(e).unwrap!.drop(8)) }).join(",")
      "cut #{d.offset} #{dash(bodies)}"

    error(_) -> "corrupt"
  end
end

# A fixed generator makes the entries, and the streams are the whole ones, every cut of the last record, a flip in each
# of a few places, zeros and garbage after the end, and a record of zeros in the middle.
def corpus() -> List[Bytes]
  seed = 7
  found: List[Bytes] = []
  for count in 0...5
    list: List[Types.Entry] = []
    for k in 0...count
      seed = (seed * 1_103_515_245 + 12_345) % 2_147_483_648
      kind = [Types.EntryKind.Command, Types.EntryKind.Noop, Types.EntryKind.Config][seed % 3]
      data = ("d" * ((seed / 7) % 300)).bytes
      list = list.push(Types.Entry(index: 10 + k, term: seed % 9, kind: kind, data: data))
    end

    stream = stream_of(list)
    found = found.push(stream)
    for cut in [1, 5, 8, 9, 20, 40]
      next if stream.size <= cut

      found = found.push(stream.take(stream.size - cut))
    end

    for at in [0, 3, 4, 7, 8, 12, stream.size / 2, stream.size - 1]
      next if at < 0 or at >= stream.size

      found = found.push(
        stream.take(at) + Bytes.from_list([stream[at].bit_xor(1 + at % 255)]).unwrap! + stream.drop(at + 1),
      )
    end

    found = found.push(stream + bytes_of("00" * 24))
    found = found.push(stream + OpenSSL.Digest.hexdecode("ffffffff00000000").unwrap! + stream.take(30))
    found = found.push(stream + bytes_of("0000000000000000") + stream)
  end

  found
end

def test_the_framing_and_the_cut_are_the_same_as_an_independent_peer_reads_and_writes() -> Result[Void]
  streams = corpus()
  lines = try peer("scan", streams.map(->(s) { hex(s) }))
  try Test.eq(lines.size, streams.size)
  for n in 0...streams.size
    try Test.eq("#{n}: #{peer_line(streams[n])}", "#{n}: #{lines[n]}")
  end

  list = [entry_a(), entry_b()]
  bodies = list.map(->(e) { hex(Term.encode(e).unwrap!) })
  Test.eq(try peer("frame", bodies), list.map(->(e) { hex(Record.encode(e).unwrap!) }))
end
