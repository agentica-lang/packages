## The reader: a strict, non-validating XML 1.0 parser that checks namespaces. The text is cut at each `<` once, so a
## run of text costs a few string calls, not a step per character; each piece is markup (read byte by byte: a tag is
## short) and then text. Markup that may hold a `<` (a comment, a CDATA section, a processing instruction, a DOCTYPE)
## joins the pieces it spans. A stack of open elements replaces nested calls, so no input makes the reader recurse. It
## reads no DTD and expands no entity but the five predefined ones and character references, so a document cannot make
## it read a file or grow (no XXE, no "billion laughs"). Every error has the line and the column (in characters).

import Regex from "std/regex"

import Errors from "errors"
import Rules from "rules"
import Tree from "tree"

## The limits of `parse`: the size of the text in bytes, the nodes (counted by the `<` and `&` of the text, wherever
## they are, plus each attribute and each `(`, `|` and `,` of a content model in a skipped DOCTYPE), the depth of the elements (the root is level 1) and the attributes of one element.
## Reading holds copies of the text and up to about 200 bytes per node, so `max_nodes` bounds the memory past the text.
## `max_prefixes` bounds the namespace prefixes in scope at once. `allow_doctype` skips a DOCTYPE instead of refusing
## it, when its internal subset holds only space, comments, processing instructions and element type and notation
## declarations.
struct ParseOptions
  max_bytes: Int = 10_000_000
  max_nodes: Int = 100_000
  max_depth: Int = 256
  max_attributes: Int = 256
  max_prefixes: Int = 1_000
  allow_doctype: Bool = false
end

def parse(text: String, options: ParseOptions) -> Result[Tree.Document]
  if text.bytesize > options.max_bytes
    return Errors.at("xml.limit", "the document is over #{options.max_bytes} bytes", 1, 1)
  end

  nodes = text.bytesize - text.replace("<", "").replace("&", "").bytesize
  return Errors.at("xml.limit", "the document has over #{options.max_nodes} nodes", 1, 1) if nodes > options.max_nodes
  if options.max_prefixes < 1
    return Errors.at("xml.limit", "max_prefixes #{options.max_prefixes} leaves no room for the prefix xml", 1, 1)
  end

  try forbidden_char(text)
  body = text
  skipped = 0
  if text.start_with?(BOM)
    body = text.slice(1, text.length - 1)
    skipped = 1
  end

  pieces = body.split("<")
  starts: List[Int] = []
  at = skipped
  for piece in pieces
    starts = starts.push(at)
    at += piece.length + 1
  end

  doc = Doc(text: text, nodes: nodes, options: options, pieces: pieces, starts: starts)
  try blank(doc, 0, pieces[0], 0)
  k = try prolog(doc)
  read = try body_of(doc, k)
  try epilog(doc, read.next)
  ok(Tree.Document(root: read.root))
end

private

XML_NS = "http://www.w3.org/XML/1998/namespace"
XMLNS_NS = "http://www.w3.org/2000/xmlns/"
BOM = String.from_code(0xFEFF)
GT = 62
AMP = 38
SLASH = 47
EQUALS = 61
QUOTE = 34
APOSTROPHE = 39
CR = 13
LF = 10
# The bytes that end a name: space, tab, line ends, and the marks of the syntax around a name; as a table by byte.
NAME_ENDS = [32, 9, 10, 13, 61, 47, 62, 60, 63, 34, 39, 38, 59, 91, 93, 33]
ENDS_NAME = (0...256).map { |byte| NAME_ENDS.include?(byte) }
# What XML 1.0 forbids in a text: the control characters but tab and the line ends, and U+FFFE and U+FFFF.
FORBIDDEN = ((0...32).select { |code| code != 9 and code != 10 and code != 13 } + [0xFFFE, 0xFFFF]).map { |code|
  String.from_code(code)
}

# The XML declaration after `<?xml`: version, then encoding and standalone, each optional, in this order.
DECLARATION = /\A\s+version\s*=\s*(?:"1\.[0-9]+"|'1\.[0-9]+')(?:\s+encoding\s*=\s*(?:"([A-Za-z][A-Za-z0-9._-]*)"|'([A-Za-z][A-Za-z0-9._-]*)'))?(?:\s+standalone\s*=\s*(?:"(?:yes|no)"|'(?:yes|no)'))?\s*\z/
# What `model_check` finds in a content model.
MODEL_OK = 0
MALFORMED = 1
TOO_DEEP = 2
# The bytes that end a name in a content model: space and the marks of the model.
ENDS_MODEL = (0...256).map { |byte| [32, 9, 10, 13, 40, 41, 124, 44, 63, 42, 43].include?(byte) }
# The start of a DOCTYPE up to its internal subset or its end: the root name, then a SYSTEM or PUBLIC external ID.
DOCTYPE_HEAD = /\A!DOCTYPE[ \t\r\n]+([^ \t\r\n\[>]+)(?:[ \t\r\n]+(?:SYSTEM[ \t\r\n]+(?:"[^"]*"|'[^']*')|PUBLIC[ \t\r\n]+(?:"[-'()+,.\/:=?;!*#@$_%a-zA-Z0-9 \r\n]*"|'[-()+,.\/:=?;!*#@$_%a-zA-Z0-9 \r\n]*')[ \t\r\n]+(?:"[^"]*"|'[^']*')))?[ \t\r\n]*([\[>])/
# The declarations a skipped internal subset may hold, which change nothing in the tree: an element type and a
# notation.
ELEMENT_DECLARATION = /\A!ELEMENT[ \t\r\n]+([^ \t\r\n<>\[\]"'()|,?*+%&;=\/!#]+)[ \t\r\n]+(EMPTY|ANY|\([^<>\[\]"'%&]*\)[?*+]?)[ \t\r\n]*>/
# A mixed content model: `(#PCDATA)`, or `(#PCDATA|name|...)*`.
MIXED = /\A\([ \t\r\n]*#PCDATA(?:[ \t\r\n]*\)\*?|((?:[ \t\r\n]*\|[ \t\r\n]*[^ \t\r\n|()]+)+)[ \t\r\n]*\)\*)\z/
NOTATION_DECLARATION = /\A!NOTATION[ \t\r\n]+([^ \t\r\n<>\[\]"'()|,?*+%&;=\/!#]+)[ \t\r\n]+(?:SYSTEM[ \t\r\n]+(?:"[^"]*"|'[^']*')|PUBLIC[ \t\r\n]+(?:"[-'()+,.\/:=?;!*#@$_%a-zA-Z0-9 \r\n]*"|'[-()+,.\/:=?;!*#@$_%a-zA-Z0-9 \r\n]*')(?:[ \t\r\n]+(?:"[^"]*"|'[^']*'))?)[ \t\r\n]*>/
PREDEFINED = {"lt": "<", "gt": ">", "amp": "&", "quot": "\"", "apos": "'"}

# The text, cut at each `<`: `pieces[0]` is what comes before the first, and each other piece what follows one, up to
# the next; `starts` has the index (in characters) of each piece in the text.
struct Doc
  text: String
  nodes: Int
  options: ParseOptions
  pieces: List[String]
  starts: List[Int]
end

# The markup of one piece, read byte by byte: `base` is the index in the text of its first character.
struct Piece
  doc: Doc
  bytes: Bytes
  base: Int
end

# A place in the internal subset of a DOCTYPE: byte `at` of piece `piece`, and the marks of the content models read
# so far, which count against `max_nodes`.
struct Spot
  piece: Int
  at: Int
  marks: Int = 0
end

struct Name
  text: String
  next: Int
end

struct Read
  root: Tree.Element
  next: Int
end

struct Open
  name: String
  attributes: List[Tree.Attr]
  children: List[Tree.Node]
  text: List[String]
  # The prefixes in scope, the inherited ones included.
  prefixes: Map[String, String]
end

struct Tag
  open: Open
  empty: Bool
  next: Int
end

# Markup that ends with a mark that may come after more `<`: its text from the `<` on (with the `<` of each piece it
# took), the index of the mark in it, and the last piece it took.
struct Span
  text: String
  mark: Int
  last: Int
end

# What follows markup in its piece: the text up to the next `<`, and where it starts in the text.
struct Tail
  text: String
  base: Int
end

def fail_at[T](doc: Doc, index: Int, kind: String, message: String) -> Result[T]
  before = doc.text.slice(0, [index, doc.text.length].min.unwrap!).replace("\r\n", "\n").replace("\r", "\n")
  line = before.bytesize - before.replace("\n", "").bytesize + 1
  column = before.reverse.index_of("\n").unwrap_or(before.length) + 1
  Errors.at(kind, message, line, column)
end

def syntax_at[T](doc: Doc, index: Int, message: String) -> Result[T] = fail_at(doc, index, "xml.syntax", message)

# The index in the text of byte `pos` of a piece.
def index_of_byte(piece: Piece, pos: Int) -> Int
  piece.base + String.from_bytes(piece.bytes.take(pos)).unwrap_or("").length
end

def fail[T](piece: Piece, pos: Int, kind: String, message: String) -> Result[T]
  fail_at(piece.doc, index_of_byte(piece, pos), kind, message)
end

def syntax[T](piece: Piece, pos: Int, message: String) -> Result[T] = fail(piece, pos, "xml.syntax", message)

def piece_at(doc: Doc, k: Int) -> Piece = Piece(doc: doc, bytes: doc.pieces[k].bytes, base: doc.starts[k])

def forbidden_char(text: String) -> Result[Void]
  first = -1
  for char in FORBIDDEN
    case text.index_of(char)
      some(index) if first < 0 or index < first -> first = index
      _ -> nil
    end
  end

  return ok() if first < 0

  code = format("%04x", text.at(first).code).upcase
  doc = Doc(text: text, nodes: 0, options: ParseOptions(), pieces: [], starts: [])
  fail_at(doc, first, "xml.invalid_char", "U+#{code} is a character XML 1.0 does not allow")
end

def space?(byte: Int) -> Bool = byte == 32 or byte == 9 or byte == LF or byte == CR

def skip_space(piece: Piece, pos: Int) -> Int
  i = pos
  while i < piece.bytes.size and space?(piece.bytes[i])
    i += 1
  end

  i
end

def lines(text: String) -> String = text.replace("\r\n", "\n").replace("\r", "\n")

# Text between markup outside the root: space only.
def blank(doc: Doc, k: Int, text: String, from: Int) -> Result[Void]
  i = 0
  for byte in text.bytes
    return syntax_at(doc, doc.starts[k] + from + i, "text is not allowed outside the root element") if not space?(byte)

    i += 1
  end

  ok()
end

# The text after the markup that ends at byte `pos` of piece `k`.
def tail(doc: Doc, k: Int, pos: Int) -> Tail
  bytes = doc.pieces[k].bytes
  before = String.from_bytes(bytes.take(pos)).unwrap!
  Tail(text: String.from_bytes(bytes.drop(pos)).unwrap!, base: doc.starts[k] + before.length)
end

# The markup that starts piece `k` and ends with `mark`, looked for from `skip` characters on. A mark has no `<`, so
# it is inside one piece: each piece is searched once, and the pieces are joined once.
def span(doc: Doc, k: Int, skip: Int, mark: String, what: String) -> Result[Span]
  first = doc.pieces[k]
  if first.length > skip
    case first.slice(skip, first.length - skip).index_of(mark)
      some(index) -> return ok(Span(text: first, mark: skip + index, last: k))
      none -> nil
    end
  end

  last = k + 1
  while last < doc.pieces.size
    case doc.pieces[last].index_of(mark)
      some(index) ->
        text = (k..last).map { |i| doc.pieces[i] }.join("<")
        return ok(Span(text: text, mark: text.length - doc.pieces[last].length + index, last: last))
      none -> last += 1
    end
  end

  syntax_at(doc, doc.starts[k] - 1, "the #{what} does not end")
end

# The text after a span, in its last piece.
def after_span(doc: Doc, found: Span) -> Tail
  rest = found.text.slice(found.mark, found.text.length - found.mark)
  piece = doc.pieces[found.last]
  # The mark is in the last piece, so the rest is its end.
  drop = rest.index_of(">").unwrap_or(0) + 1
  text = rest.slice(drop, rest.length - drop)
  Tail(text: text, base: doc.starts[found.last] + piece.length - text.length)
end

# A comment `<!-- ... -->` that starts piece `k`.
def comment(doc: Doc, k: Int) -> Result[Span]
  found = try span(doc, k, 3, "--", "comment")
  if found.mark + 2 >= found.text.length or found.text.at(found.mark + 2) != ">"
    return syntax_at(doc, doc.starts[k] + found.mark, "a comment has -- that does not end it")
  end

  ok(found)
end

# A processing instruction `<?target ...?>` that starts piece `k`.
def instruction(doc: Doc, k: Int) -> Result[Span]
  piece = piece_at(doc, k)
  target = try name(piece, 1, "processing instruction")
  return syntax(piece, 1, "a processing instruction is named xml") if target.text.downcase == "xml"

  found = try span(doc, k, 1, "?>", "processing instruction")
  bytes = found.text.bytes
  ends = target.next + 1 < bytes.size and bytes[target.next] == 63 and bytes[target.next + 1] == GT
  if not ends and (target.next >= bytes.size or not space?(bytes[target.next]))
    return syntax(piece, target.next, "a space goes after the target of a processing instruction")
  end

  ok(found)
end

def name(piece: Piece, pos: Int, what: String) -> Result[Name]
  i = pos
  ascii = true
  colons = 0
  while i < piece.bytes.size and not ENDS_NAME[piece.bytes[i]]
    byte = piece.bytes[i]
    if byte >= 0x80
      ascii = false
    elsif byte == 58
      colons += 1
    elsif not ascii_name_byte?(byte, i == pos or piece.bytes[i - 1] == 58)
      ascii = false
    end

    i += 1
  end

  return syntax(piece, pos, "#{what} name expected") if i == pos

  text = String.from_bytes(piece.bytes.slice(pos, i - pos)).unwrap!
  return ok(Name(text: text, next: i)) if ascii and colons <= 1 and piece.bytes[i - 1] != 58 and piece.bytes[pos] != 58

  case Rules.check_name(text, what)
    ok(_) -> ok(Name(text: text, next: i))
    error(e) -> fail(piece, pos, e.kind, e.message.replace("xml: ", ""))
  end
end

# A byte of a plain ASCII name: a letter or `_` first (after a colon too), then digits, `.` and `-` as well.
def ascii_name_byte?(byte: Int, first: Bool) -> Bool
  return true if (byte >= 65 and byte <= 90) or (byte >= 97 and byte <= 122) or byte == 95
  return false if first

  (byte >= 48 and byte <= 57) or byte == 46 or byte == 45
end

# The pieces before the root: the XML declaration first, then comments, processing instructions, space and a DOCTYPE
# (refused, or skipped once with `allow_doctype`). The index of the piece of the root.
def prolog(doc: Doc) -> Result[Int]
  k = 1
  if doc.pieces.size > 1 and doc.pieces[0].empty? and doc.pieces[1].start_with?("?xml")
    piece = piece_at(doc, 1)
    if piece.bytes.size > 4 and space?(piece.bytes[4])
      found = try span(doc, 1, 1, "?>", "XML declaration")
      try declaration(doc, found)
      after = after_span(doc, found)
      try blank(doc, found.last, after.text, after.base - doc.starts[found.last])
      k = found.last + 1
    end
  end

  doctype = false
  while k < doc.pieces.size
    text = doc.pieces[k]
    if text.start_with?("!--")
      k = try markup_then_blank(doc, try comment(doc, k))
    elsif text.start_with?("?")
      k = try markup_then_blank(doc, try instruction(doc, k))
    elsif text.start_with?("!DOCTYPE")
      return fail_at(doc, doc.starts[k] - 1, "xml.doctype", "a DOCTYPE is not read") if not doc.options.allow_doctype
      return syntax_at(doc, doc.starts[k] - 1, "a document has one DOCTYPE") if doctype

      doctype = true
      k = try skip_doctype(doc, k)
    else
      return ok(k)
    end
  end

  syntax_at(doc, doc.text.length, "the document has no root element")
end

# Skips the DOCTYPE that starts piece `k` (XML 1.0, rule 28): the root name, an external ID, and an internal subset of
# space, comments, processing instructions and element type and notation declarations. A declaration of an entity or
# of attributes (with defaults that a parser adds to the tree), a parameter entity reference or a conditional section
# is `xml.doctype`: what other parsers read from it, this one would not. The index of the first piece after it.
def skip_doctype(doc: Doc, k: Int) -> Result[Int]
  head = doc.pieces[k]
  matched = Regex.match(head, DOCTYPE_HEAD)
  if not matched.ok?
    return syntax_at(doc, doc.starts[k] - 1, "a DOCTYPE is a name, an optional external ID, then [ or >")
  end

  found = matched.unwrap!
  first = piece_at(doc, k)
  case Rules.check_name(found.groups[1].text, "DOCTYPE")
    ok(_) -> nil
    error(e) -> return fail(first, skip_space(first, 8), e.kind, e.message.replace("xml: ", ""))
  end

  at = found.text.bytesize
  if found.groups[2].text == ">"
    after = tail(doc, k, at)
    try blank(doc, k, after.text, after.base - doc.starts[k])
    return ok(k + 1)
  end

  spot = Spot(piece: k, at: at)
  while true
    ended = try subset_gap(doc, spot)
    if ended >= 0
      after = tail(doc, spot.piece, ended)
      try blank(doc, spot.piece, after.text, after.base - doc.starts[spot.piece])
      return ok(spot.piece + 1)
    end

    p = spot.piece + 1
    return syntax_at(doc, doc.starts[k] - 1, "the DOCTYPE does not end") if p >= doc.pieces.size

    text = doc.pieces[p]
    if text.start_with?("!--")
      spot = spot_after(doc, try comment(doc, p)).with(marks: spot.marks)
    elsif text.start_with?("?")
      spot = spot_after(doc, try instruction(doc, p)).with(marks: spot.marks)
    elsif text.start_with?("!ELEMENT") or text.start_with?("!NOTATION")
      spot = try declared_type(doc, p, spot.marks)
    elsif text.start_with?("!ATTLIST") or text.start_with?("!ENTITY") or text.start_with?("![")
      return fail_at(
        doc,
        doc.starts[p] - 1,
        "xml.doctype",
        "a DOCTYPE that declares entities or attributes is not read",
      )
    else
      message = "a DOCTYPE holds declarations, comments, processing instructions and space"
      return syntax_at(doc, doc.starts[p] - 1, message)
    end
  end

  syntax_at(doc, doc.starts[k] - 1, "the DOCTYPE does not end")
end

# The place after a comment or a processing instruction of the internal subset.
def spot_after(doc: Doc, found: Span) -> Spot
  after = after_span(doc, found)
  Spot(piece: found.last, at: doc.pieces[found.last].bytesize - after.text.bytesize)
end

# The place after the element type or notation declaration that starts piece `p`.
def declared_type(doc: Doc, p: Int, marks: Int) -> Result[Spot]
  rule = ELEMENT_DECLARATION
  if doc.pieces[p].start_with?("!NOTATION")
    rule = NOTATION_DECLARATION
  end

  text = doc.pieces[p]
  case Regex.match(text, rule)
    ok(found) ->
      if not name?(found.groups[1].text)
        return syntax_at(doc, doc.starts[p] - 1, "a declaration of the DOCTYPE is malformed")
      end

      model = ""
      if rule == ELEMENT_DECLARATION
        model = found.groups[2].text
      end

      total = marks
      if model.start_with?("(")
        total += model.bytesize - model.replace("(", "").replace("|", "").replace(",", "").bytesize
        if doc.nodes + total > doc.options.max_nodes
          return fail_at(doc, doc.starts[p] - 1, "xml.limit", "the document has over #{doc.options.max_nodes} nodes")
        end

        checked = model_check(doc, model)
        if checked == TOO_DEEP
          message = "a content model nests over #{doc.options.max_depth} groups"
          return fail_at(doc, doc.starts[p] - 1, "xml.limit", message)
        end

        if checked == MALFORMED
          return syntax_at(doc, doc.starts[p] - 1, "the content model of an element type is malformed")
        end
      end

      ok(Spot(piece: p, at: found.text.bytesize, marks: total))
    error(_) ->
      if text.slice(0, text.index_of(">").unwrap_or(text.length)).include?("%")
        return fail_at(
          doc,
          doc.starts[p] - 1,
          "xml.doctype",
          "a DOCTYPE with a parameter entity reference is not read",
        )
      end

      syntax_at(doc, doc.starts[p] - 1, "a declaration of the DOCTYPE is malformed")
  end
end

def name?(text: String) -> Bool = Rules.check_name(text, "DOCTYPE").ok?

# A content model of an element type (XML 1.0, rules 46 to 51): mixed, or groups of names, each group with one kind
# of separator (`|` with two names or more, or `,`), and `?`, `*` or `+` right after a name or a group. Its marks are
# counted against `max_nodes` before; it is TOO_DEEP when its groups nest deeper than `max_depth`.
def model_check(doc: Doc, text: String) -> Int
  if text.include?("#PCDATA")
    case Regex.match(text, MIXED)
      ok(found) ->
        names = found.groups[1].text.split("|").drop(1)
        return MODEL_OK if names.all? { |part| name?(part.strip) }

        return MALFORMED
      error(_) -> return MALFORMED
    end
  end

  # The open groups: their separator (0 while none) and how many particles they hold.
  separators: List[Int] = []
  counts: List[Int] = []
  expect = true
  after_particle = false
  bytes = text.bytes
  i = 0
  while i < bytes.size
    byte = bytes[i]
    if space?(byte)
      after_particle = false
      i += 1
      next
    end

    if byte == 40
      return MALFORMED if not expect
      return TOO_DEEP if separators.size >= doc.options.max_depth

      separators = separators.push(0)
      counts = counts.push(0)
      after_particle = false
      i += 1
    elsif byte == 41
      return MALFORMED if expect or separators.empty?

      top = separators.size - 1
      return MALFORMED if separators[top] == 124 and counts[top] < 2

      separators = separators.take(top)
      counts = counts.take(top)
      after_particle = true
      if not counts.empty?
        counts = counts.set(counts.size - 1, counts[counts.size - 1] + 1)
      end

      i += 1
    elsif byte == 124 or byte == 44
      return MALFORMED if expect or separators.empty?

      top = separators.size - 1
      return MALFORMED if separators[top] != 0 and separators[top] != byte

      separators = separators.set(top, byte)
      expect = true
      after_particle = false
      i += 1
    elsif byte == 63 or byte == 42 or byte == 43
      return MALFORMED if not after_particle

      after_particle = false
      i += 1
    else
      return MALFORMED if not expect or separators.empty?

      start = i
      while i < bytes.size and not ENDS_MODEL[bytes[i]]
        i += 1
      end

      return MALFORMED if not name?(String.from_bytes(bytes.slice(start, i - start)).unwrap_or(""))

      top = separators.size - 1
      counts = counts.set(top, counts[top] + 1)
      expect = false
      after_particle = true
      next
    end
  end

  return MODEL_OK if separators.empty? and not expect

  MALFORMED
end

# What follows a declaration in the internal subset, up to the next `<`: space, or the `]` that ends the subset and
# then `>`. The byte after that `>`, or -1 when the subset goes on in the next piece.
def subset_gap(doc: Doc, spot: Spot) -> Result[Int]
  piece = piece_at(doc, spot.piece)
  i = spot.at
  while i < piece.bytes.size
    byte = piece.bytes[i]
    if space?(byte)
      i += 1
    elsif byte == 37
      return fail(piece, i, "xml.doctype", "a DOCTYPE with a parameter entity reference is not read")
    elsif byte == 93
      close = skip_space(piece, i + 1)
      return syntax(piece, i, "] ends the internal subset, and > the DOCTYPE") if close >= piece.bytes.size
      return syntax(piece, close, "] ends the internal subset, and > the DOCTYPE") if piece.bytes[close] != GT

      return ok(close + 1)
    else
      return syntax(piece, i, "a DOCTYPE holds declarations, comments, processing instructions and space")
    end
  end

  ok(-1)
end

def starts?(piece: Piece, pos: Int, mark: String) -> Bool
  bytes = mark.bytes
  return false if pos + bytes.size > piece.bytes.size

  piece.bytes.slice(pos, bytes.size) == bytes
end

def markup_then_blank(doc: Doc, found: Span) -> Result[Int]
  after = after_span(doc, found)
  try blank(doc, found.last, after.text, after.base - doc.starts[found.last])
  ok(found.last + 1)
end

def declaration(doc: Doc, found: Span) -> Result[Void]
  inside = found.text.slice(4, found.mark - 4)
  matched = Regex.match(inside, DECLARATION)
  if not matched.ok?
    return syntax_at(doc, doc.starts[1] - 1, "the XML declaration is not version, encoding and standalone")
  end

  groups = matched.unwrap!.groups
  encoding = groups[1].text + groups[2].text
  if not encoding.empty? and encoding.downcase != "utf-8"
    return syntax_at(
      doc,
      doc.starts[1] - 1,
      "the encoding #{Errors.shown(encoding)} is not UTF-8, which the text of a String is",
    )
  end

  ok()
end

# Comments, processing instructions and space after the root, from piece `k`.
def epilog(doc: Doc, k: Int) -> Result[Void]
  i = k
  while i < doc.pieces.size
    text = doc.pieces[i]
    if text.start_with?("!--")
      i = try markup_then_blank(doc, try comment(doc, i))
    elsif text.start_with?("?")
      i = try markup_then_blank(doc, try instruction(doc, i))
    else
      return syntax_at(doc, doc.starts[i] - 1, "the document goes on after its root element")
    end
  end

  ok()
end

# The root element and everything in it, from piece `k`, with an explicit stack of the open elements.
def body_of(doc: Doc, start: Int) -> Result[Read]
  if doc.options.max_depth < 1
    return fail_at(
      doc,
      doc.starts[start] - 1,
      "xml.limit",
      "max_depth #{doc.options.max_depth} leaves no level for the root",
    )
  end

  first = try start_tag(piece_at(doc, start), {"xml": XML_NS})
  attributes = try counted(doc, start, 0, first)
  stack = [first.open]
  k = start
  after = tail(doc, k, first.next)
  if first.empty
    try blank(doc, k, after.text, after.base - doc.starts[k])
    return ok(Read(root: closed(first.open), next: k + 1))
  end

  stack = try with_text(doc, stack, after)
  k += 1
  while k < doc.pieces.size
    top = stack[stack.size - 1]
    text = doc.pieces[k]
    if text.start_with?("/")
      piece = piece_at(doc, k)
      ended = try name(piece, 1, "element")
      if ended.text != top.name
        return syntax(
          piece,
          1,
          "the end tag </#{Errors.shown(ended.text)}> does not close <#{Errors.shown(top.name)}>",
        )
      end

      close = skip_space(piece, ended.next)
      if close >= piece.bytes.size or piece.bytes[close] != GT
        return syntax(piece, close, "the end tag </#{Errors.shown(ended.text)}> does not end with >")
      end

      stack = stack.take(stack.size - 1)
      done = closed(top)
      after = tail(doc, k, close + 1)
      if stack.empty?
        try blank(doc, k, after.text, after.base - doc.starts[k])
        return ok(Read(root: done, next: k + 1))
      end

      stack = try with_text(doc, with_child(stack, Tree.Node.Element(done)), after)
      k += 1
    elsif text.start_with?("!--")
      found = try comment(doc, k)
      stack = try with_text(doc, stack, after_span(doc, found))
      k = found.last + 1
    elsif text.start_with?("![CDATA[")
      found = try span(doc, k, 8, "]]>", "CDATA section")
      stack = with_cdata(stack, lines(found.text.slice(8, found.mark - 8)))
      stack = try with_text(doc, stack, after_span(doc, found))
      k = found.last + 1
    elsif text.start_with?("?")
      found = try instruction(doc, k)
      stack = try with_text(doc, stack, after_span(doc, found))
      k = found.last + 1
    elsif text.start_with?("!")
      return syntax_at(doc, doc.starts[k] - 1, "only a comment or a CDATA section starts with <! in an element")
    else
      if stack.size >= doc.options.max_depth
        message = "the elements are nested over #{doc.options.max_depth} levels"
        return fail_at(doc, doc.starts[k] - 1, "xml.limit", message)
      end

      tag = try start_tag(piece_at(doc, k), top.prefixes)
      attributes = try counted(doc, k, attributes, tag)
      after = tail(doc, k, tag.next)
      if tag.empty
        stack = with_child(stack, Tree.Node.Element(closed(tag.open)))
      else
        stack = stack.push(tag.open)
      end

      stack = try with_text(doc, stack, after)
      k += 1
    end
  end

  syntax_at(doc, doc.text.length, "the element <#{Errors.shown(stack[stack.size - 1].name)}> does not end")
end

# The attributes read so far with those of `tag`, which count with the `<` and `&` of the text against `max_nodes`.
def counted(doc: Doc, k: Int, attributes: Int, tag: Tag) -> Result[Int]
  total = attributes + tag.open.attributes.size
  if doc.nodes + total > doc.options.max_nodes
    return fail_at(doc, doc.starts[k] - 1, "xml.limit", "the document has over #{doc.options.max_nodes} nodes")
  end

  ok(total)
end

# Text of an element: references read, line ends as `\n`, and `]]>` refused.
def with_text(doc: Doc, stack: List[Open], after: Tail) -> Result[List[Open]]
  return ok(stack) if after.text.empty?

  case after.text.index_of("]]>")
    some(index) -> return syntax_at(doc, after.base + index, "]]> is not allowed in text")
    none -> nil
  end

  ok(with_cdata(stack, try referenced(doc, after.text, ->(i) { after.base + i }, &lines)))
end

def with_cdata(stack: List[Open], text: String) -> List[Open]
  return stack if text.empty?

  top = stack[stack.size - 1]
  stack.set(stack.size - 1, top.with(text: top.text.push(text)))
end

# `text` with each reference replaced by its character, and `plain` applied to the text between them (a reference
# keeps its character as it is); `locate` gives the index in the document of a character of `text`, for errors.
def referenced(doc: Doc, text: String, locate: Fn[Int, Int], plain: Fn[String, String]) -> Result[String]
  return ok(plain.call(text)) if not text.include?("&")

  parts = text.split("&")
  out = [plain.call(parts[0])]
  at = parts[0].length
  for part in parts.drop(1)
    close = part.index_of(";")
    return syntax_at(doc, locate.call(at), "a reference does not end with ;") if close.none?

    out = out.push(try resolved(doc, part.slice(0, close.unwrap!), at, locate))
    out = out.push(plain.call(part.slice(close.unwrap! + 1, part.length - close.unwrap! - 1)))
    at += part.length + 1
  end

  ok(out.join(""))
end

# The character of `&inside;`, which is at `locate.call(at)`.
def resolved(doc: Doc, inside: String, at: Int, locate: Fn[Int, Int]) -> Result[String]
  if inside.start_with?("#")
    code = character_code(inside)
    return syntax_at(doc, locate.call(at), "&#{Errors.shown(inside)}; is not a character reference") if code < 0
    if not allowed?(code)
      return fail_at(
        doc,
        locate.call(at),
        "xml.invalid_char",
        "&#{Errors.shown(inside)}; is a character XML 1.0 does not allow",
      )
    end

    return ok(String.from_code(code))
  end

  case PREDEFINED.get(inside)
    some(text) -> ok(text)
    none ->
      if not Regex.match?(inside, /\A[^\s&<>"';]+\z/)
        return syntax_at(doc, locate.call(at), "& starts a reference: write &amp; for the character")
      end

      fail_at(
        doc,
        locate.call(at),
        "xml.entity",
        "the entity &#{Errors.shown(inside)}; is not one of the five that XML predefines",
      )
  end
end

def with_child(stack: List[Open], child: Tree.Node) -> List[Open]
  top = flushed(stack[stack.size - 1])
  stack.set(stack.size - 1, top.with(children: top.children.push(child)))
end

# The text read since the last child, as one text node.
def flushed(open: Open) -> Open
  return open if open.text.empty?

  open.with(children: open.children.push(Tree.Node.Text(open.text.join(""))), text: [])
end

def closed(open: Open) -> Tree.Element
  done = flushed(open)
  Tree.Element(name: done.name, attributes: done.attributes, children: done.children)
end

# The start tag that a piece starts with: the name, the attributes (with their prefixes declared), whether it is
# empty (`/>`), and the byte after its `>`.
def start_tag(piece: Piece, inherited: Map[String, String]) -> Result[Tag]
  element = try name(piece, 0, "element")
  pos = element.next
  attributes: List[Tree.Attr] = []
  starts: List[Int] = []
  seen: Set[String] = Set.new([])
  size = piece.bytes.size
  while true
    after = skip_space(piece, pos)
    return syntax(piece, 0, "the start tag <#{Errors.shown(element.text)}> does not end") if after >= size

    byte = piece.bytes[after]
    if byte == GT or (byte == SLASH and after + 1 < size and piece.bytes[after + 1] == GT)
      empty = byte == SLASH
      prefixes = inherited
      if not attributes.empty?
        prefixes = try declared(piece, inherited, attributes, starts)
        if prefixes.size > piece.doc.options.max_prefixes
          message = "over #{piece.doc.options.max_prefixes} namespace prefixes are in scope"
          return fail_at(piece.doc, piece.base - 1, "xml.limit", message)
        end

        try unique(piece, attributes, starts, prefixes)
      end

      try bound(piece, 0, element.text, prefixes, "element")
      open = Open(name: element.text, attributes: attributes, children: [], text: [], prefixes: prefixes)
      next_pos = after + 1
      if empty
        next_pos = after + 2
      end

      return ok(Tag(open: open, empty: empty, next: next_pos))
    end

    return syntax(piece, after, "a space goes before an attribute") if after == pos
    if attributes.size >= piece.doc.options.max_attributes
      message = "<#{Errors.shown(element.text)}> has over #{piece.doc.options.max_attributes} attributes"
      return fail(piece, after, "xml.limit", message)
    end

    key = try name(piece, after, "attribute")
    if seen.include?(key.text)
      message = "the attribute \"#{Errors.shown(key.text)}\" is written twice on <#{Errors.shown(element.text)}>"
      return fail(piece, after, "xml.duplicate_attribute", message)
    end

    equals = skip_space(piece, key.next)
    if equals >= size or piece.bytes[equals] != EQUALS
      return syntax(piece, equals, "= goes after the attribute #{Errors.shown(key.text)}")
    end

    quoted = try value(piece, skip_space(piece, equals + 1))
    attributes = attributes.push(Tree.Attr(name: key.text, value: quoted.text))
    seen = seen.add(key.text)
    starts = starts.push(after)
    pos = quoted.next
  end

  syntax(piece, 0, "the start tag does not end")
end

# A quoted attribute value, with its references read and each tab and line end turned into a space. A `<` in it ends
# the piece, so a value that runs to the end of its piece has one.
def value(piece: Piece, pos: Int) -> Result[Name]
  size = piece.bytes.size
  return syntax(piece, pos, "an attribute value is quoted") if pos >= size

  quote = piece.bytes[pos]
  return syntax(piece, pos, "an attribute value is quoted") if quote != QUOTE and quote != APOSTROPHE

  close = pos + 1
  while close < size and piece.bytes[close] != quote
    close += 1
  end

  return syntax(piece, pos, "the attribute value has < or does not end") if close >= size

  raw = String.from_bytes(piece.bytes.slice(pos + 1, close - pos - 1)).unwrap!
  read = try referenced(piece.doc, raw, ->(i) { index_of_byte(piece, pos + 1) + i }, &spaced)
  ok(Name(text: read, next: close + 1))
end

def spaced(text: String) -> String = lines(text).replace("\n", " ").replace("\t", " ")

# The code of `#123` or `#x1F`, -1 for a malformed one, and a number past Unicode for one too long to be a character.
def character_code(text: String) -> Int
  base = 10
  digits = text.slice(1, text.length - 1)
  if text.start_with?("#x")
    base = 16
    digits = text.slice(2, text.length - 2)
  end

  return -1 if digits.empty?

  code = 0
  for byte in digits.bytes
    digit = digit_of(byte)
    return -1 if digit < 0 or digit >= base

    code = code * base + digit
    return 0x110000 if code > 0x10FFFF
  end

  code
end

def digit_of(byte: Int) -> Int
  return byte - 48 if byte >= 48 and byte <= 57
  return byte - 87 if byte >= 97 and byte <= 102
  return byte - 55 if byte >= 65 and byte <= 70

  -1
end

def allowed?(code: Int) -> Bool
  return true if code == 9 or code == 10 or code == 13

  (code >= 0x20 and code <= 0xD7FF) or (code >= 0xE000 and code <= 0xFFFD) or (code >= 0x10000 and code <= 0x10FFFF)
end

# The prefixes in scope after the `xmlns` attributes of a tag, with the rules of Namespaces in XML 1.0.
def declared(
  piece: Piece,
  inherited: Map[String, String],
  attributes: List[Tree.Attr],
  starts: List[Int],
) -> Result[Map[String, String]]
  prefixes = inherited
  for i in 0...attributes.size
    attribute = attributes[i]
    uri = attribute.value
    if attribute.name == "xmlns" and (uri == XML_NS or uri == XMLNS_NS)
      return fail(piece, starts[i], "xml.namespace", "#{uri} is not a default namespace")
    end

    next if not attribute.name.start_with?("xmlns:")

    prefix = attribute.name.slice(6, attribute.name.length - 6)
    return fail(piece, starts[i], "xml.namespace", "the prefix xmlns is not declared") if prefix == "xmlns"
    if prefix == "xml" and uri != XML_NS
      return fail(piece, starts[i], "xml.namespace", "the prefix xml is bound to #{XML_NS} only")
    end

    if prefix != "xml" and (uri == XML_NS or uri == XMLNS_NS)
      return fail(piece, starts[i], "xml.namespace", "#{uri} is bound to no other prefix")
    end

    if uri.empty?
      return fail(piece, starts[i], "xml.namespace", "the prefix #{Errors.shown(prefix)} is bound to an empty name")
    end

    prefixes = prefixes.put(prefix, uri)
  end

  ok(prefixes)
end

# The prefix of a name, `""` for none; a name has one colon at most.
def prefix_of(qualified: String) -> String
  case qualified.index_of(":")
    some(colon) -> qualified.slice(0, colon)
    none -> ""
  end
end

# The prefix of an element or an attribute is declared.
def bound(piece: Piece, pos: Int, qualified: String, prefixes: Map[String, String], what: String) -> Result[Void]
  prefix = prefix_of(qualified)
  return ok() if prefix.empty? or prefixes.key?(prefix)

  fail(piece, pos, "xml.namespace", "the prefix of the #{what} #{Errors.shown(qualified)} is not declared")
end

# Each prefixed attribute is bound, and no two name the same namespace and local name.
def unique(piece: Piece, attributes: List[Tree.Attr], starts: List[Int], prefixes: Map[String, String]) -> Result[Void]
  seen: Set[String] = Set.new([])
  for i in 0...attributes.size
    attribute = attributes[i]
    prefix = prefix_of(attribute.name)
    next if prefix.empty? or prefix == "xmlns"

    try bound(piece, starts[i], attribute.name, prefixes, "attribute")
    expanded = (
      "#{prefixes[prefix]} #{attribute.name.slice(prefix.length + 1, attribute.name.length - prefix.length - 1)}"
    )

    if seen.include?(expanded)
      message = "the attribute #{Errors.shown(attribute.name)} is written twice on one element, by namespace"
      return fail(piece, starts[i], "xml.duplicate_attribute", message)
    end

    seen = seen.add(expanded)
  end

  ok()
end
