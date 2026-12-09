## Whole files in chunks of at most 1 MiB, which `File.read_bytes` and `File.write_bytes` take at a time.

# `File.write_bytes` and `File.read_bytes` take up to 1 MiB.
CHUNK = 1_048_576

## The bytes of the file, or the error of opening it (`io.not_found` for a file that is not there).
def read_all(path: String) -> Result[Bytes]
  File.open(path, "read", IO_MS) do |file|
    parts: List[Bytes] = []
    while true
      part = try File.read_bytes(file, CHUNK, IO_MS)
      break if part.empty?

      parts = parts.push(part)
    end

    ok(Bytes.concat(parts))
  end
end

## Writes `bytes` to the open file, in chunks.
def write_chunks(file: File.Handle, bytes: Bytes) -> Result[Void]
  at = 0
  while at < bytes.size
    try File.write_bytes(file, bytes.slice(at, (bytes.size - at).clamp(0, CHUNK)), IO_MS)
    at = at + CHUNK
  end

  ok()
end

private

IO_MS = 30_000
