## The parts of a compact JWS (RFC 7515 §7.1): strict unpadded base64url, and JSON objects with no repeated member.

## The bytes of a part, or an error when it is not unpadded base64url with zero spare bits.
def decode(text: String) -> Result[Bytes]
  return error("not unpadded base64url") if not url_safe?(text)

  # The alphabet is checked first because `urlsafe_decode64` also takes `+`, `/` and `=`.
  Base64.urlsafe_decode64(text)
end

## The members of a JSON object written as UTF-8 bytes. Anything else, or an object that repeats a member at its top
## level, is an error: `JSON.parse` keeps the last of a repeated name, so two readers could see two different values.
def object(bytes: Bytes) -> Result[Map[String, JSON.Value]]
  text = try String.from_bytes(bytes)
  value = try JSON.parse(text)
  case value.node
    JSON.Node.Object(members) ->
      return error("a repeated member") if members.size != top_level_members(bytes)

      ok(members)
    _ -> error("not a JSON object")
  end
end

private

QUOTE = 34
BACKSLASH = 92
COMMA = 44
OPENERS = Set.new([91, 123])
CLOSERS = Set.new([93, 125])
URL_SAFE = Set.new(("A".code.."Z".code).to_a + ("a".code.."z".code).to_a + ("0".code.."9".code).to_a + [45, 95])

def url_safe?(text: String) -> Bool
  for byte in text.bytes
    return false if not URL_SAFE.include?(byte)
  end

  true
end

# How many members the outer object of valid JSON text has, counted from its text: the commas outside strings at depth
# 1, plus one when the object is not empty. Multi-byte UTF-8 never holds a byte below 128, so a byte scan is safe.
def top_level_members(bytes: Bytes) -> Int
  depth = 0
  commas = 0
  in_string = false
  escaped = false
  has_member = false
  for byte in bytes
    if in_string
      if escaped
        escaped = false
      elsif byte == BACKSLASH
        escaped = true
      elsif byte == QUOTE
        in_string = false
      end
    elsif byte == QUOTE
      in_string = true
      has_member = has_member or depth == 1
    elsif OPENERS.include?(byte)
      depth += 1
    elsif CLOSERS.include?(byte)
      depth -= 1
    elsif byte == COMMA and depth == 1
      commas += 1
    end
  end

  return 0 if not has_member

  commas + 1
end
