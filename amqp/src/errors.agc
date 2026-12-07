## The errors of the codec. A caller branches on the kind, never on the message.

# The peer broke the protocol: a bad frame, a bad length, an unknown tag.
PROTOCOL = "amqp.protocol"
# A frame or a table over the limit, found before it is sent.
TOO_LARGE = "amqp.too_large"
# The caller gave a value that cannot be written.
ARGUMENT = "amqp.argument"

## A byte for a message, in one form (`0xCE`): bytes from a peer never go into a message as they are.
def hex(octet: Int) -> String = "0x" + OpenSSL.Digest.hexencode(Bytes.from_list([octet]).unwrap!).upcase

def protocol[T](message: String) -> Result[T] = error("amqp: #{message}", kind: PROTOCOL)

def too_large[T](what: String, size: Int, max_bytes: Int) -> Result[T]
  error("amqp: #{what} of #{size} bytes is over the limit of #{max_bytes}", kind: TOO_LARGE)
end

def argument[T](message: String) -> Result[T] = error("amqp: #{message}", kind: ARGUMENT)

## A text from a peer as it may go into a message: printable ASCII only, anything else shown as `?`, cut at 100 bytes.
def printable(text: String) -> String
  octets = text.bytes.to_a
  shown = String.from_bytes(Bytes.from_list(octets.take(MAX_SHOWN).map { |octet| visible(octet) }).unwrap!).unwrap!
  return shown + "..." if octets.size > MAX_SHOWN

  shown
end

private

MAX_SHOWN = 100
QUESTION_MARK = 63

def visible(octet: Int) -> Int
  return octet if octet >= 32 and octet < 127

  QUESTION_MARK
end
