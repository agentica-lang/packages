## Bytes written as hex in the tests, and the kind of an error.

## The bytes of a hex text; spaces are ignored.
def bytes_of(text: String) -> Bytes = OpenSSL.Digest.hexdecode(text.replace(" ", "")).unwrap!

def of(data: Bytes) -> String = OpenSSL.Digest.hexencode(data)

## `ok` for a success, else the kind of the error.
def outcome[T](result: Result[T]) -> String
  case result
    ok(_) -> "ok"
    error(e) -> e.kind
  end
end
