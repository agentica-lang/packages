## The size check of the entropy the host gives: a pure function, so the rule is testable where the host module
## itself cannot be stubbed (a hosted program that links `connection.agc` does not load at all without a
## registered `NetRandom`).

## The entropy of a key or a mask: `data` is what the host gave for `count` asked, and only exactly `count`
## bytes are usable. Any other size is an `error`, and the caller writes nothing: a short mask would repeat
## within a frame, and a short key is not the 128 bits the handshake offers.
def of(data: Bytes, count: Int) -> Result[Bytes]
  return error("the entropy host gave #{data.size} bytes for #{count} asked") if data.size != count

  ok(data)
end
