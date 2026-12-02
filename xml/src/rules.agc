## What XML 1.0 (fifth edition) allows: the characters of a text and the names of elements and attributes. A name is
## one or two parts of NCName characters (the namespaces spec), joined by one colon.

import Regex from "std/regex"

import Errors from "errors"

# A lone surrogate is not here: a String holds only Unicode scalar values.
FORBIDDEN_CHAR = /[\x00-\x08\x0B\x0C\x0E-\x1F\x{FFFE}\x{FFFF}]/

# NameStartChar and NameChar, each in literals of one line. A name is valid when its first character is in a start
# class and, taking out the characters of the name classes, nothing is left. Plain ASCII names, nearly all of them,
# take the first literal.
ASCII_NAME = /\A[A-Za-z_][A-Za-z0-9_.\-]*(?::[A-Za-z_][A-Za-z0-9_.\-]*)?\z/
START_LOW = /\A[A-Z_a-z\x{C0}-\x{D6}\x{D8}-\x{F6}\x{F8}-\x{2FF}\x{370}-\x{37D}\x{37F}-\x{1FFF}\x{200C}\x{200D}]/
START_MID = /\A[\x{2070}-\x{218F}\x{2C00}-\x{2FEF}\x{3001}-\x{D7FF}]/
START_HIGH = /\A[\x{F900}-\x{FDCF}\x{FDF0}-\x{FFFD}\x{10000}-\x{EFFFF}]/
CHAR_LOW = /[A-Za-z0-9_.\-\x{B7}\x{C0}-\x{D6}\x{D8}-\x{F6}\x{F8}-\x{37D}\x{37F}-\x{1FFF}\x{200C}\x{200D}]/
CHAR_MID = /[\x{203F}\x{2040}\x{2070}-\x{218F}\x{2C00}-\x{2FEF}\x{3001}-\x{D7FF}]/
CHAR_HIGH = /[\x{F900}-\x{FDCF}\x{FDF0}-\x{FFFD}\x{10000}-\x{EFFFF}]/

## An error when `text` has a character XML 1.0 forbids; `where` says what the text is, for the message.
def check_text(text: String, where: String) -> Result[Void]
  case Regex.match(text, FORBIDDEN_CHAR)
    ok(found) ->
      Errors.invalid_char("#{where} has U+#{format("%04x", found.text.code).upcase}, which XML 1.0 does not allow")
    error(_) -> ok()
  end
end

## An error when `name` is not a name of an element or an attribute.
def check_name(name: String, what: String) -> Result[Void]
  return ok() if Regex.match?(name, ASCII_NAME)

  return invalid(name, what) if name.bytesize - name.replace(":", "").bytesize > 1

  parts = name.split(":")
  return ok() if parts.size <= 2 and !name.end_with?(":") and parts.all? { |part| ncname?(part) }

  invalid(name, what)
end

private

def invalid(name: String, what: String) -> Result[Void]
  Errors.invalid_name("#{what} name #{Errors.shown(name).inspect} is not a valid XML name")
end

def ncname?(part: String) -> Bool
  return false if part.empty?
  return false if !(Regex.match?(part, START_LOW) or Regex.match?(part, START_MID) or Regex.match?(part, START_HIGH))

  # An empty template cannot fail, so the replaces are not halting for want of a check.
  rest = Regex.replace(part, CHAR_LOW, "").unwrap!
  rest = Regex.replace(rest, CHAR_MID, "").unwrap!
  Regex.replace(rest, CHAR_HIGH, "").unwrap!.empty?
end
