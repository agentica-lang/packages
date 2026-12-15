import Prop from "pkg/prop/prop"
import Csv from "../src/csv"
import Scan from "../src/scan"

private

SEPARATORS = [",", ";", "\t"]
LINES = [
  "a",
  "b",
  ",",
  ",",
  "\n",
  "\n",
  "\r\n",
  "\"",
  "\"\"",
  "\"x,y\"",
  "é",
  ";",
  "\t",
  "\r",
  String.from_code(65279),
]
PIECES = ["a", "", " ", ",", "\"", "\n", "\r\n", "\r", "é", ";"]

struct Named
  name: String
end

def must(condition: Bool, text: String) -> Result[Void]
  return ok() if condition

  error(text)
end

def head(text: String, size: Int) -> String = String.from_bytes(text.bytes.slice(0, size)).unwrap!

def tail(text: String, size: Int) -> String = String.from_bytes(text.bytes.slice(size, text.bytes.size - size)).unwrap!

def test_a_reader_keeps_the_line_of_an_error_across_chunks() -> Result[Void]
  state = try Csv.reader()
  first = try Csv.feed(state, "a\r\nb,\"c\r\n")
  second = try Csv.feed(first.reader, "d")
  case Csv.finish(second.reader)
    ok(_) -> error("an unclosed quote was read")
    error(e) -> must(e.kind == "csv.malformed" and e.message.include?("line 2"), "gave #{e.kind}: #{e.message}")
  end
end

def by_chars(text: String) -> List[String] = (0...text.length).map(->(index) { text.at(index) })

def read_chunks(chunks: List[String]) -> Result[List[List[String]]] = read_with(",", chunks)

def read_with(separator: String, chunks: List[String]) -> Result[List[List[String]]]
  state = try Csv.reader(separator)
  rows: List[List[String]] = []
  for chunk in chunks
    fed = try Csv.feed(state, chunk)
    rows = rows + fed.rows
    state = fed.reader
  end

  last = try Csv.finish(state)
  ok(rows + last)
end

def test_a_row_finished_in_the_first_chunk_does_not_move_the_line_of_a_later_error() -> Result[Void]
  state = try Csv.reader()
  first = try Csv.feed(state, "a,\"x\r\ny\"\r\nb,\"c")
  try must(first.rows == [["a", "x\r\ny"]], "read #{first.rows}")
  case Csv.finish(first.reader)
    ok(_) -> error("an unclosed quote was read")
    error(e) -> must(e.message.include?("line 3"), e.message)
  end
end

def test_a_row_of_twenty_thousand_fields_is_read() -> Result[Void]
  rows = try Csv.parse(List.repeat("x", 20000).join(","))
  must(rows.size == 1 and rows[0].size == 20000, "read #{rows.size} rows")
end

def outcome(result: Result[List[List[String]]]) -> String
  case result
    ok(rows) -> "ok #{rows}"
    error(e) -> "#{e.kind} #{e.message}"
  end
end

def test_a_mark_after_an_empty_chunk_is_dropped_and_one_after_text_is_kept() -> Result[Void]
  mark = String.from_code(65279)
  dropped = try read_chunks(["", mark + "a,b"])
  kept = try read_chunks(["a,", mark + "b"])
  try must(dropped == [["a", "b"]], "read #{dropped}")
  must(kept == [["a", mark + "b"]], "read #{kept}")
end

def field() -> Prop.Gen[String] = Prop.map(Prop.list(Prop.one_of(PIECES), 5), ->(parts) { parts.join("") })

def table() -> Prop.Gen[List[List[String]]] = Prop.list(Prop.non_empty_list(field(), 4), 6)

def written(rows: List[List[String]]) -> String = Csv.encode(rows).unwrap!

def test_rows_written_are_read_back() -> Result[Void]
  Prop.roundtrip(table(), &written, Prop.Config(runs: 100), ->(text) { Csv.parse(text) })
end

def test_any_text_is_read_or_refused_as_malformed() -> Result[Void]
  texts = Prop.map(Prop.list(Prop.one_of(PIECES), 12), ->(parts) { parts.join("") })
  Prop.check(texts, Prop.Config(runs: 200)) do |text|
    case Csv.parse(text)
      ok(_) -> ok()
      error(e) -> must(e.kind == "csv.malformed", "gave #{e.kind}")
    end
  end
end

# Plain lines, a line whose only quote is in its last field, a quoted line break, CRLF and LF, and a last line with no
# break, written with the given separator.
def mixed_text(separator: String) -> String
  [
    "a#{separator}b#{separator}c\r\n",
    "d#{separator}e#{separator}f\n",
    "g#{separator}h#{separator}\"i#{separator}j\"\r\n",
    "\"k\nl\"#{separator}m#{separator}n\n",
    "o#{separator}p#{separator}q",
  ].join("")
end

def mixed_rows(separator: String) -> List[List[String]]
  [["a", "b", "c"], ["d", "e", "f"], ["g", "h", "i#{separator}j"], ["k\nl", "m", "n"], ["o", "p", "q"]]
end

def test_plain_and_quoted_lines_cut_at_any_byte_read_the_same_with_each_separator() -> Result[Void]
  for separator in [",", ";", "\t"]
    text = mixed_text(separator)
    expected = mixed_rows(separator)
    whole = try Csv.parse(text, separator)
    try must(whole == expected, "#{separator} read #{whole}")
    for cut in 0...(text.bytes.size + 1)
      state = try Csv.reader(separator)
      first = try Csv.feed(state, head(text, cut))
      second = try Csv.feed(first.reader, tail(text, cut))
      last = try Csv.finish(second.reader)
      rows = first.rows + second.rows + last
      try must(rows == expected, "#{separator} cut at #{cut} read #{rows}")
    end
  end

  ok()
end

# Quoted line breaks, a doubled quote, an empty quoted field at the end, and text past ASCII with a quoted break, which
# the cut must keep whole (a cut inside a character is not a text, so the loop cuts at character boundaries).
def test_texts_with_quoted_breaks_and_multibyte_characters_cut_anywhere_read_as_the_whole_text() -> Result[Void]
  texts = ["a,\"b\r\nb\",c\r\n\"d\"\"e\",,f\nlast,\"\"", "é,\"✓\r\n✓\",ü\r\n\"\"\"é\",x", mark() + "a,b\r\nc"]
  for text in texts
    whole = try Csv.parse(text)
    for cut in 0...(text.length + 1)
      first = try Csv.feed(try Csv.reader(), text.slice(0, cut))
      second = try Csv.feed(first.reader, text.slice(cut, text.length - cut))
      rows = first.rows + second.rows + try Csv.finish(second.reader)
      try must(rows == whole, "#{text.inspect} cut at #{cut} read #{rows}")
    end
  end

  ok()
end

def mark() -> String = String.from_code(65279)

def message(text: String) -> String
  case Csv.parse(text)
    ok(_) -> "read"
    error(e) -> e.message
  end
end

def test_the_line_of_an_error_counts_the_plain_lines_before_it() -> Result[Void]
  cases = [["a,b\nc,d\r\ne,\"f", "line 3"], ["a\r\nb\nc\"d", "line 3"], ["a\nb,\"c\r\nd\"\r\ne\"f\"g", "line 4"]]
  for pair in cases
    try must(message(pair[0]).include?(pair[1]), "#{pair[0]} gave #{message(pair[0])}")
  end

  ok()
end

def test_a_doubled_quote_cut_between_its_two_quotes_is_one_quote() -> Result[Void]
  rows = try read_chunks(["x,\"a\"", "\"b\"\r\ny,z\n"])
  try must(rows == [["x", "a\"b"], ["y", "z"]], "read #{rows}")
  closing = try read_chunks(["x,\"a\"", "\ny,z\n"])
  must(closing == [["x", "a"], ["y", "z"]], "read #{closing}")
end

def machine(text: String, separator: Int) -> String
  case Scan.run(Scan.start(separator), text.bytes, true)
    ok(done) -> "ok #{done.rows}"
    error(e) -> "#{e.kind} #{e.message}"
  end
end

def chunks_of(text: String, sizes: List[Int]) -> List[String]
  chars = by_chars(text)
  pieces: List[String] = []
  start = 0
  turn = 0
  while start < chars.size
    size = sizes[turn % sizes.size]
    pieces = pieces.push(chars.drop(start).take(size).join(""))
    start = start + size
    turn = turn + 1
  end

  pieces
end

def unmarked(text: String) -> String
  return text.slice(1, text.length - 1) if text.start_with?(String.from_code(65279))

  text
end

# The state machine alone over the whole text is the model of the reader, which sends the plain lines elsewhere. A size
# of 0 gives an empty chunk.
def test_the_reader_gives_what_the_state_machine_gives_however_the_text_is_cut() -> Result[Void]
  texts = Prop.map(Prop.list(Prop.one_of(LINES), 24), ->(parts) { parts.join("") })
  cuts = Prop.map(Prop.list(Prop.int(0, 7), 4), ->(sizes) { sizes + [3] })
  Prop.check(Prop.pair(Prop.pair(texts, cuts), Prop.one_of(SEPARATORS)), Prop.Config(runs: 300)) do |drawn|
    text = drawn.first.first
    sizes = drawn.first.second
    separator = drawn.second
    expected = machine(unmarked(text), separator.bytes[0])
    whole = outcome(Csv.parse(text, separator))
    try must(whole == expected, "whole text: #{whole} against #{expected}")
    chunked = outcome(read_with(separator, chunks_of(text, sizes)))
    must(chunked == expected, "cuts #{sizes}: #{chunked} against #{expected}")
  end
end

# The rows of a text read in chunks from a reader that counts offsets and starts at `offset`, with where each starts.
# The last row, which `finish` gives, starts where the reader says it resumes.
def located_chunks(offset: Int, chunks: List[String]) -> Result[List[Csv.Located]]
  state = try Csv.reader(",", offset, 1, true)
  found: List[Csv.Located] = []
  for chunk in chunks
    fed = try Csv.feed(state, chunk)
    for index in 0...fed.rows.size
      found = found.push(Csv.Located(offset: fed.offsets[index], fields: fed.rows[index]))
    end

    state = fed.reader
  end

  where = try Csv.resume_offset(state)
  last = try Csv.finish(state)
  for row in last
    found = found.push(Csv.Located(offset: where, fields: row))
  end

  ok(found)
end

# Cut anywhere, empty chunks included, a text gives the same offsets as when it is read whole, and a read that starts
# at the offset of any row, which has no byte order mark to drop, gives the rows from there on. As an oracle that does
# not use a reader that resumes, `parse` of the text from that offset, with the mark that it drops put back, gives them
# too.
def test_offsets_are_the_same_in_chunks_and_when_a_read_resumes_at_any_row() -> Result[Void]
  texts = Prop.map(Prop.list(Prop.one_of(LINES), 24), ->(parts) { parts.join("") })
  cuts = Prop.map(Prop.list(Prop.int(0, 7), 4), ->(sizes) { sizes + [3] })
  Prop.check(Prop.pair(texts, cuts), Prop.Config(runs: 300)) do |drawn|
    text = drawn.first
    sizes = drawn.second
    case Csv.parse_offsets(text)
      error(_) -> ok()
      ok(whole) ->
        chunked = try located_chunks(0, chunks_of(text, sizes))
        try must(chunked == whole, "cuts #{sizes}: #{chunked} against #{whole}")
        for index in 0...whole.size
          start = whole[index].offset
          again = try located_chunks(start, chunks_of(tail(text, start), sizes))
          try must(again == whole.drop(index), "from #{start}, cuts #{sizes}: #{again} against #{whole.drop(index)}")
          rows = try Csv.parse(mark() + tail(text, start))
          expected = whole.drop(index).map { |row| row.fields }
          try must(rows == expected, "parse from #{start}: #{rows} against #{expected}")
        end

        ok()
    end
  end
end

def test_an_empty_chunk_before_a_mark_and_between_a_return_and_its_line_feed_moves_no_offset() -> Result[Void]
  text = mark() + "a\r\nb"
  whole = try Csv.parse_offsets(text)
  chunked = try located_chunks(0, ["", mark(), "", "a\r", "", "\nb", ""])
  must(chunked == whole and whole[1].offset == 6, "read #{chunked} against #{whole}")
end

def test_a_reader_counts_offsets_only_when_asked_or_resumed() -> Result[Void]
  plain = try Csv.feed(try Csv.reader(), "a\nb,\"c\nd\"\ne")
  try must(plain.offsets == [] and plain.rows.size == 2, "gave #{plain.offsets} for #{plain.rows}")
  case Csv.resume_offset(plain.reader)
    ok(_) -> return error("the offset of a reader that does not count was given")
    error(e) -> try must(e.kind == "csv.invalid", e.kind)
  end

  counted = try Csv.feed(try Csv.reader(",", 0, 1, true), "a\nb,\"c\nd\"\ne")
  try must(counted.offsets == [0, 2], "gave #{counted.offsets}")
  resume = try Csv.resume_offset(counted.reader)
  try must(resume == 10, "resumes at #{resume}")
  resumed = try Csv.feed(try Csv.reader(",", 7), "x\n")
  must(resumed.offsets == [7], "gave #{resumed.offsets}")
end

def test_a_start_inside_a_row_is_read_as_a_row_start_and_one_past_2_to_the_53_is_refused() -> Result[Void]
  text = "a,\"x\ny\"\n"
  inside = try Csv.reader(",", 5)
  case Csv.feed(inside, tail(text, 5))
    ok(_) -> return error("the middle of a quoted field was read")
    error(e) -> try must(e.kind == "csv.malformed", e.kind)
  end

  past = try Csv.reader(",", 7)
  after = try Csv.feed(past, tail(text, 7))
  try must(after.rows == [[""]] and after.offsets == [7], "read #{after.rows}")
  case Csv.reader(",", 9007199254740993)
    ok(_) -> error("an offset past 2^53 was accepted")
    error(e) -> must(e.kind == "csv.invalid", e.kind)
  end
end

def test_the_first_row_number_of_rows_as_must_be_from_one_to_two_to_the_fifty_three() -> Result[Void]
  for first in [0, 9007199254740993, 9223372036854775807]
    found: Result[List[Named]] = Csv.rows_as(["name"], [["a"]], first)
    case found
      ok(_) -> return error("a first row of #{first} was accepted")
      error(e) -> try must(e.kind == "csv.invalid", e.kind)
    end
  end

  ok()
end

def test_the_biggest_line_is_refused_and_the_one_at_the_limit_counts_without_overflow() -> Result[Void]
  case Csv.reader(",", 0, 9223372036854775807)
    ok(_) -> return error("the biggest Int was accepted as a line")
    error(e) -> try must(e.kind == "csv.invalid", e.kind)
  end

  state = try Csv.reader(",", 0, 9007199254740992)
  fed = try Csv.feed(state, "a\nb,\"c\nd\"\n")
  try must(fed.rows.size == 2, "read #{fed.rows}")
  case Csv.feed(fed.reader, "e\"f")
    ok(_) -> error("a quote inside a field was read")
    error(e) -> must(e.message.include?("line 9007199254740995"), e.message)
  end
end

# Blocks with a quoted field, one after another, read in one chunk: the offsets of the rows are appended once
# per block.
def test_a_long_text_of_quoted_blocks_has_the_offset_of_each_row() -> Result[Void]
  count = 2000
  text = "a\n\"\"\n" * count
  whole = try Csv.parse_offsets(text)
  fed = try Csv.feed(try Csv.reader(",", 0, 1, true), text)
  try must(whole.size == 2 * count and fed.rows.size == 2 * count, "read #{whole.size} and #{fed.rows.size} rows")
  try must(fed.offsets == whole.map { |row| row.offset }, "the offsets of a chunk are those of the text")
  must(whole[2 * count - 1].offset == 5 * (count - 1) + 2 and whole[2].offset == 5, "offsets #{whole[2].offset}")
end
