## What XML 1.0 (fifth edition) allows: the characters of a text and the names of elements and attributes. A name is
## a Name of the namespaces spec: one or two parts of NCName characters, joined by one colon.

import Regex from "std/regex"

import Errors from "errors"

# A lone surrogate is not here: a String holds only Unicode scalar values.
FORBIDDEN_CHAR = /[\x00-\x08\x0B\x0C\x0E-\x1F\x{FFFE}\x{FFFF}]/

NAME_START = [
  "A-Z_a-z",
  "\\x{C0}-\\x{D6}",
  "\\x{D8}-\\x{F6}",
  "\\x{F8}-\\x{2FF}",
  "\\x{370}-\\x{37D}",
  "\\x{37F}-\\x{1FFF}",
  "\\x{200C}-\\x{200D}",
  "\\x{2070}-\\x{218F}",
  "\\x{2C00}-\\x{2FEF}",
  "\\x{3001}-\\x{D7FF}",
  "\\x{F900}-\\x{FDCF}",
  "\\x{FDF0}-\\x{FFFD}",
  "\\x{10000}-\\x{EFFFF}",
].join("")
NAME_CHAR = NAME_START + "\\-.0-9\\x{B7}\\x{300}-\\x{36F}\\x{203F}-\\x{2040}"
NCNAME = "[#{NAME_START}][#{NAME_CHAR}]*"
NAME_PATTERN = "\\A(?:#{NCNAME}:)?#{NCNAME}\\z"

## The compiled name pattern, which `check_name` takes. A constant cannot compile it, so the writer makes one for each
## call of `to_s`.
struct Names
  pattern: Regex.Regex
end

def names() -> Names
  # The pattern is a constant that every test compiles, so a failure is a bug here.
  Names(pattern: Regex.compile(NAME_PATTERN).unwrap!)
end

## An error when `text` has a character XML 1.0 forbids; `where` says what the text is, for the message.
def check_text(text: String, where: String) -> Result[Void]
  case Regex.match(text, FORBIDDEN_CHAR)
    ok(found) ->
      Errors.invalid_char("#{where} has U+#{format("%04x", found.text.code).upcase}, which XML 1.0 does not allow")
    error(_) -> ok()
  end
end

## An error when `name` is not a name of an element or an attribute.
def check_name(names: Names, name: String, what: String) -> Result[Void]
  return ok() if Regex.match?(name, names.pattern)

  Errors.invalid_name("#{what} name #{name.inspect} is not a valid XML name")
end
