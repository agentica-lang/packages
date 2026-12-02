## The error kinds of this package: `xml.invalid_name` for a name XML does not allow, `xml.invalid_char` for a
## character XML 1.0 does not allow and `xml.duplicate_attribute` for an attribute written twice on one element; the
## reader adds `xml.syntax`, `xml.doctype`, `xml.entity`, `xml.namespace` and `xml.limit`.

def invalid_name[T](message: String) -> Result[T] = error("xml: #{message}", kind: "xml.invalid_name")

def invalid_char[T](message: String) -> Result[T] = error("xml: #{message}", kind: "xml.invalid_char")

def duplicate_attribute[T](message: String) -> Result[T] = error("xml: #{message}", kind: "xml.duplicate_attribute")

## An error of `kind` at a line and a column of the text read, which `details` holds as `line` and `column`.
def at[T](kind: String, message: String, line: Int, column: Int) -> Result[T]
  error(
    "xml: line #{line}, column #{column}: #{message}",
    kind: kind,
    details: {"line": "#{line}", "column": "#{column}"},
  )
end

## `text` as a message shows it: its first 64 characters, and `...` when there are more.
def shown(text: String) -> String
  return text if text.length <= 64

  "#{text.slice(0, 64)}..."
end
