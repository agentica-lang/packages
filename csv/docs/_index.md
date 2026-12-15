---
title: csv
description: Reads and writes CSV (RFC 4180) in pure Agentica. Rows as lists, maps or structs, a chosen separator, a reader for chunks of text, and an error with its line.
category: Data formats
keywords: [csv, rfc4180]
---

`csv` reads and writes [CSV](https://www.rfc-editor.org/rfc/rfc4180). It is pure Agentica and `pkg/csv/csv` does no I/O: give it the text, or the chunks of a large file, and it gives the rows, as lists, as maps or as structs. `pkg/csv/stream` reads a file for you, as a `Lazy` of rows.

A field may be quoted, and then it may hold the separator, line breaks and quotes written twice. A row ends with LF or CRLF. A lone CR is data, except right after a closing quote, where it is an error. A text that ends with a line break has no extra row, and a blank line is a row of one empty field. Rows may have different widths, except when they are read as maps. A byte order mark (U+FEFF) at the start of the text is dropped.

The reader is strict, as RFC 4180 is: a quote inside a field that did not start with one (`a"b`) and text after a closing quote (`"a" b`) are errors, where some readers let them pass.

## Install

Needs Agentica 0.45.0. Add it with the prefixed tag of the release, in a project with an `agentica.toml`:

```sh
agentica add csv https://github.com/agentica-lang/packages --tag csv-0.2.0 --subdir csv
```

The dependency entry is:

```toml
csv = { git = "https://github.com/agentica-lang/packages", tag = "csv-0.2.0", subdir = "csv" }
```

The releases and their notes are in the [changelog](https://github.com/agentica-lang/packages/blob/main/csv/CHANGELOG.md).

## Errors

- `csv.malformed`: the text is not CSV. The message names the line: a quote that is never closed (the line where it opened), text after a closing quote, and a quote inside a field that did not start with one. For maps, a row of another width than the header (the message names the row, the header being row 1) or a header that names a column twice. A stream (`pkg/csv/stream`) also gives it for bytes that are not UTF-8, a file that ends inside a character, a row longer than `max_row_bytes`, and a file with no header.
- `csv.invalid`: a bad argument.
  - The separator is not one printable ASCII character or a tab, or it is a quote.
  - The `offset` of a reader is negative or above 2^53, or its `line` is below 1 or above 2^53.
  - The `first` of `rows_as` is below 1 or above 2^53.
  - `resume_offset` is called on a reader that does not count offsets (made with `offsets: false` and no `offset`).
  - The `chunk_bytes` of a stream is not from 1 to 262144, its `max_row_bytes` or `timeout_ms` is below 1, the `first` of `lazy_as` is below 1 or above 2^53, or its path is not a regular file (also if it became one that is not); these are found when its terminal runs.
- `csv.changed`: the file that a stream is reading has another size or modification time than at its first read.

## Example

```agentica
import Csv from "pkg/csv/csv"

def main() -> Void
  rows = Csv.parse("name,city\r\nann,\"Paris, FR\"\r\nbob,Lima\r\n").unwrap!
  for row in rows
    IO.puts("#{row.size}: #{row[1]}")
  end
end
```

```output
2: city
2: Paris, FR
2: Lima
```

The rows per second of `parse` and `encode` on a generated table of about 10 MB can be measured with `agentica bench/rows.agc` in the `csv` folder.

## API

### `Csv.parse(text: String, separator: String = ",") -> Result[List[List[String]]]`

The rows of the text, each a list of fields. A `separator` of `;` or a tab reads those files. A malformed text is a `csv.malformed` error with its line.

```agentica
import Csv from "pkg/csv/csv"

def main() -> Void
  case Csv.parse("a,\"b\r\nc")
    ok(rows) -> IO.puts("#{rows.size} rows")
    error(e) -> IO.puts("#{e.kind}: #{e.message}")
  end

  IO.puts("#{Csv.parse("1;2\n3;4", ";").unwrap!}")
end
```

```output
csv.malformed: csv: the quote opened at line 1 is never closed
[["1", "2"], ["3", "4"]]
```

### `Csv.parse_maps(text: String, separator: String = ",") -> Result[List[Map[String, String]]]`

The rows after the first as maps from the names in the first row. A row of another width than the header, or a name that appears twice in it, is a `csv.malformed` error that names the row. A blank line is skipped when the header has more than one column, as Python's DictReader does; a quoted empty line (`""`) is skipped too, where DictReader keeps it, since the rows do not tell the two apart. A text with no rows gives an empty list.

```agentica
import Csv from "pkg/csv/csv"

def main() -> Void
  for row in Csv.parse_maps("name,city\r\nann,Paris\r\nbob,Lima\r\n").unwrap!
    IO.puts("#{row.get("name").unwrap_or("")} lives in #{row.get("city").unwrap_or("")}")
  end
end
```

```output
ann lives in Paris
bob lives in Lima
```

### `Csv.encode(rows: List[List[String]], separator: String = ",") -> Result[String]`

The rows as text, each ending with CRLF. A field is quoted only when it holds the separator, a quote, a CR or a LF, and a row of one empty field is written as `""` so that it is not read back as a blank line. A row with no fields is written as an empty line, which reads back as a row of one empty field. Only a bad separator is an error.

```agentica
import Csv from "pkg/csv/csv"

def main() -> Void
  text = Csv.encode([["name", "note"], ["ann", "say \"hi\""]]).unwrap!
  IO.puts(text.replace("\r\n", "|"))
end
```

```output
name,note|ann,"say ""hi"""|
```

### `Csv.encode_maps(header: List[String], rows: List[Map[String, String]], separator: String = ",") -> Result[String]`

The header, then each map read in the order of the header: a name the map lacks is an empty field, and a key the header does not name is left out.

```agentica
import Csv from "pkg/csv/csv"

def main() -> Void
  text = Csv.encode_maps(["name", "age"], [{"name": "ann", "age": "31"}, {"name": "bob"}]).unwrap!
  IO.puts(text.replace("\r\n", "|"))
end
```

```output
name,age|ann,31|bob,|
```

### `Csv.parse_as[T](text: String, separator: String = ",") -> Result[List[T]]`

The rows of the text as a list of `T`, a struct: each row goes through `parse_maps` and then `Derive.from_map`, so a column is read by the name of a field, and a column that is not a field is ignored. Give the type of the result (`people: Result[List[Person]] = Csv.parse_as(text)`). A row that does not fit is a `csv.malformed` error that names the row and the field. The row is numbered as `parse_maps` numbers it: the header is row 1 and a blank line is a row, so the first row after the header is row 2. Three limits come from `std/derive`:

- The fields are `String`, `Int`, `Float`, `Bool` and `Optional` of them, and no other type.
- A missing column is an error: the defaults of the struct are not used.
- An empty cell of an `Optional[Int]` is an error, not `none` (an `Optional[String]` reads it as `some("")`).

```agentica
import Csv from "pkg/csv/csv"

struct Person
  name: String
  age: Int
end

def main() -> Void
  people: Result[List[Person]] = Csv.parse_as("name,age\r\nann,31\r\nbob,x\r\n")
  case people
    ok(list) -> IO.puts("#{list.size} people")
    error(e) -> IO.puts("#{e.kind}: #{e.message}")
  end

  found: Result[List[Person]] = Csv.parse_as("age,name\r\n31,ann\r\n")
  IO.puts("#{found.unwrap!}")
end
```

```output
csv.malformed: csv: row 3: the field age: cannot convert "x" to Int
[Person(name: "ann", age: 31)]
```

### `Csv.encode_as[T](rows: List[T], separator: String = ",") -> Result[String]`

The header, with the names of the fields of `T` in order, then each struct through `Derive.to_map` and `encode_maps`. An empty list writes the header alone. An `Optional` that is `none` is an empty cell, so it reads back as `some("")` for a `String` and is an error for an `Int`. Only a bad separator is an error. The same limits on the fields hold.

```agentica
import Csv from "pkg/csv/csv"

struct Person
  name: String
  age: Int
end

def main() -> Void
  text = Csv.encode_as([Person(name: "ann", age: 31), Person(name: "bob, jr", age: 7)]).unwrap!
  IO.puts(text.replace("\r\n", "|"))
  nobody: List[Person] = []
  IO.puts(Csv.encode_as(nobody).unwrap!.replace("\r\n", "|"))
end
```

```output
name,age|ann,31|"bob, jr",7|
name,age|
```

### `Csv.rows_as[T](header: List[String], rows: List[List[String]], first: Int = 2) -> Result[List[T]]`

The rows that follow a header as a list of `T`, as `parse_as` reads them: `header` names the columns, and `rows` are the rows after it, such as those a reader gave. The width, blank line and field rules are those of `parse_maps` and `parse_as`, and so are the limits of the fields. `first` is the number of the first of `rows` in an error, 2 when it follows the header; give the number of the row where a read resumed. A `first` below 1 or above 2^53 is `csv.invalid`.

```agentica
import Csv from "pkg/csv/csv"

struct Person
  name: String
  age: Int
end

def main() -> Void
  header = ["name", "age"]
  rows = [["ann", "31"], ["bob", "x"]]
  people: Result[List[Person]] = Csv.rows_as(header, rows)
  case people
    ok(list) -> IO.puts("#{list.size} people")
    error(e) -> IO.puts("#{e.kind}: #{e.message}")
  end

  resumed: Result[List[Person]] = Csv.rows_as(header, [["bob", "x"]], 40)
  IO.puts("#{resumed.ok?}")
end
```

```output
csv.malformed: csv: row 3: the field age: cannot convert "x" to Int
false
```

### `Csv.parse_offsets(text: String, separator: String = ",") -> Result[List[Located]]`

The rows of `parse`, each a `Located` with its `fields` and the `offset` in bytes where the row starts. The offsets count from the start of the text, so a byte order mark makes the first one 3. A row that holds a quoted line break starts at its first byte, and a row that ends the text with no line break has an offset too. A text with no rows gives an empty list.

```agentica
import Csv from "pkg/csv/csv"

def main() -> Void
  rows = Csv.parse_offsets("a,\"x\r\ny\"\r\nb,c").unwrap!
  for row in rows
    IO.puts("#{row.offset}: #{row.fields}")
  end
end
```

```output
0: ["a", "x\r\ny"]
10: ["b", "c"]
```

### `Csv.reader(separator: String = ",", offset: Int = 0, line: Int = 1, offsets: Bool = false) -> Result[Reader]`, `Csv.feed(reader: Reader, chunk: String) -> Result[Feed]`, `Csv.finish(reader: Reader) -> Result[List[List[String]]]`, `Csv.resume_offset(reader: Reader) -> Result[Int]`

A reader for a text that comes in pieces, such as the chunks of a large file, so that the whole file is never in memory. `feed` returns the rows that the chunk finishes and the reader to use for the next chunk (a row, or a quoted field, may stop in the middle of a chunk). `finish` returns the last row, which may have no line break. A chunk is a whole `String`, so cut the text where a character ends. A chunk costs time in what it adds: the reader keeps the unfinished field in pieces and does not scan a byte twice, though an open quote keeps every byte after it until the quote closes. The rows are the same as `parse` gives, and an error names the line counted from the start of the text.

```agentica
import Csv from "pkg/csv/csv"

def main() -> Void
  state = Csv.reader().unwrap!
  first = Csv.feed(state, "a,b\r\nc,\"d,").unwrap!
  second = Csv.feed(first.reader, "e\"\r\nf,g").unwrap!
  last = Csv.finish(second.reader).unwrap!
  IO.puts("#{first.rows.size} then #{second.rows.size} then #{last.size}")
  IO.puts("#{second.rows[0][1]}")
end
```

```output
1 then 1 then 1
d,e
```

To resume after a failure, keep the offset of the row that failed. A reader made with `offsets: true` gives, with the rows that `feed` finished, `offsets`: the offset in bytes where each of them starts, counted from the start of the input. Without it `offsets` is empty and nothing is counted, which is faster by the size of each plain line. `Csv.resume_offset(reader)` is where the first row that `feed` has not finished starts, and where the row that `finish` gives starts; it is `csv.invalid` for a reader that does not count offsets. Read again from an offset with `Csv.reader(separator, offset, line)`: take the `offset` from `feed`, `parse_offsets` or `resume_offset`, and the `line` of that row if you know it (1 if not; the lines in an error then count from it). A reader with an `offset` above 0 counts offsets, gives absolute offsets, and reads a byte order mark as data, since there is none past the start of the input. An offset that is not where a row starts reads the rest as if it were: it may read a wrong row or fail as malformed, and no check can tell the difference. An `offset` below 0 or above 2^53, or a `line` below 1 or above 2^53, is `csv.invalid`.

```agentica
import Csv from "pkg/csv/csv"

def main() -> Void
  text = "id,name\r\n1,ann\r\n2,bob\r\n3,cy\r\n"
  failed = Csv.parse_offsets(text).unwrap![2]
  rest = String.from_bytes(text.bytes.slice(failed.offset, text.bytesize - failed.offset)).unwrap!
  fed = Csv.feed(Csv.reader(",", failed.offset).unwrap!, rest).unwrap!
  IO.puts("#{failed.offset}")
  IO.puts("#{fed.rows}")
  IO.puts("#{fed.offsets}")
end
```

```output
16
[["2", "bob"], ["3", "cy"]]
[16, 23]
```

## Reading a file as a stream

`import Stream from "pkg/csv/stream"` is the module that does file I/O, so `pkg/csv/csv` stays pure.

### `Located` and `Stream.Record[T]`

`Located` is a row with its offset: the item of `Stream.lazy` and of the list that `Csv.parse_offsets` gives. `Stream.Record[T]` is the item of `Stream.lazy_as`.

```text
struct Located        # Csv.Located, also Stream.Located
  offset: Int         # the byte where the row starts, from the start of the file
  fields: List[String]
end

struct Record[T]      # Stream.Record[T]
  offset: Int         # as in Located
  value: T            # the row read as a struct, as Csv.rows_as reads it
end
```

### `Stream.lazy(path: String, from: Int = 0, separator: String = ",", line: Int = 1, chunk_bytes: Int = 65536, max_row_bytes: Int = 16777216, timeout_ms: Int = 30000) -> Lazy[Located]`

The rows of the file at `path`, each a `Located`: its `fields` and the `offset` in bytes where it starts, from the start of the file. With `from` 0 they are the rows of `Csv.parse_offsets` of the whole file. Nothing is opened until a terminal runs. Each time the stream needs more of the file it opens it, seeks, reads one chunk of `chunk_bytes` (1 to 262144, which also bounds the rows held at once) and closes it, so a stream that stops early (`first(n)`, `take`, `find`) holds no handle and reads no more than it needs. A read that cuts a multibyte character keeps its bytes for the next one.

To resume, give `from` the offset of a row start, and `line` the line of that row if you know it (1 if not; the lines in an error count from it). A `from` that is not a row start reads the rest as if it were, as `Csv.reader` does.

Limits: `max_row_bytes` (at least 1) is how much input of one unfinished row is kept (it counts bytes of the file, not memory: a row made only of separators holds one empty field for each byte), so that a quote that never closes, or a file with no line breaks, cannot fill the memory: after a read, a row still open that is longer than that ends the stream as `csv.malformed`. `timeout_ms` (at least 1) limits each open, stat, seek, read and close, not the whole stream. The path must be a regular file, or the stream is `csv.invalid`. The file is not locked: if its size or modification time differs from the first read at any later read, the stream ends as `csv.changed`, so do not stream a file that is being appended to. The time has a resolution of one second, so a rewrite of the same size within that second is not seen.

A failure ends the stream: a malformed row, a row over `max_row_bytes`, a chunk that is not UTF-8, a file that changed or cannot be opened or read, and a bad argument (`csv.invalid`, found when the terminal runs). The rows before it are given first, then the terminal returns the error. `to_a` and `first` return only the error, so the good rows are lost, while `each` and `reduce` see them one by one before it. The message ends with `(resume at offset N)`, the start of the first row that was not given: resume from there once the file is fixed or after a crash. A caller cannot skip the bad row, and resuming at that offset fails at once while the row is still there.

```agentica
import Stream from "pkg/csv/stream"

def main() -> Void
  path = "csv-stream-example.csv"
  File.write_text(path, "id,name\r\n1,ann\r\n2,bob\r\n3,\"cy\r\n").unwrap!
  first = Stream.lazy(path, chunk_bytes: 8).first(2).unwrap!
  IO.puts("#{first.map { |row| row.offset }}")
  case Stream.lazy(path).to_a
    ok(rows) -> IO.puts("#{rows.size} rows")
    error(e) -> IO.puts(e.message)
  end

  rest = Stream.lazy(path, from: first[1].offset).first(1).unwrap!
  IO.puts("#{rest[0].fields}")
  _ = Path.remove(path)
end
```

```output
[0, 9]
csv: the quote opened at line 4 is never closed (resume at offset 23)
["1", "ann"]
```

### `Stream.lazy_as[T](path: String, from: Int = 0, separator: String = ",", first: Int = 2, line: Int = 1, chunk_bytes: Int = 65536, max_row_bytes: Int = 16777216, timeout_ms: Int = 30000) -> Lazy[Record[T]]`

The rows after the header as `Record[T]`, each with the `offset` where its row starts and its `value`, a `T` read as `Csv.rows_as` reads it. The header is the first row of the file, so the stream reads it from offset 0 first (with the same `max_row_bytes`): a read that resumes at `from` takes no header. With `from` 0 the header row is not given. The header is checked once, so a file with only a header that names a column twice, or with no rows at all, is `csv.malformed` when the stream starts. `first` (from 1 to 2^53) is the number of the row at `from` in an error: 2 for the row after the header; give the number of the row where the read resumed. `line` is the line of the row at `from`, as in `lazy`. A row that does not fit ends the stream as in `lazy`, naming the row and ending with the offset where to resume. A blank line is skipped, as `parse_as` does.

```agentica
import Stream from "pkg/csv/stream"
import Csv from "pkg/csv/csv"

struct Person
  name: String
  age: Int
end

def main() -> Void
  path = "csv-stream-example.csv"
  File.write_text(path, Csv.encode_as([Person(name: "ann", age: 31), Person(name: "bob, jr", age: 7)]).unwrap!).unwrap!
  people: Lazy[Stream.Record[Person]] = Stream.lazy_as(path)
  all = people.to_a.unwrap!
  IO.puts("#{all.map { |record| record.offset }}")
  later: Lazy[Stream.Record[Person]] = Stream.lazy_as(path, from: all[1].offset, first: 3)
  rest = later.to_a.unwrap!
  IO.puts("#{rest[0].value}")
  _ = Path.remove(path)
end
```

```output
[10, 18]
Person(name: "bob, jr", age: 7)
```
