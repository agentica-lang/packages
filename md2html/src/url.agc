## Which link and image destinations are written, and how: only `http:`, `https:` and `mailto:` links and `http:` and
## `https:` images, so no `javascript:`, `data:` or other scheme reaches the page, and the destination is
## percent-encoded as the CommonMark reference renderer does.

## A link to this destination is written as a link; any other is its text.
def link?(dest: String) -> Bool
  lower = dest.downcase
  lower.start_with?("http:") or lower.start_with?("https:") or lower.start_with?("mailto:")
end

## An image from this source is written as an image; any other is its description.
def image?(source: String) -> Bool
  lower = source.downcase
  lower.start_with?("http:") or lower.start_with?("https:")
end

## `dest` with every character outside the safe set of a URL as `%XX` of its UTF-8 bytes.
def normalize(dest: String) -> String = dest.split("").map { |ch| encode(ch) }.join("")

private

SAFE = "-_.!~*'();/?:@&=+$,%#"
HEX = "0123456789ABCDEF"

def encode(ch: String) -> String
  return ch if SAFE.include?(ch) or alnum?(ch)

  ch.bytes.to_a.map { |b| "%" + hex(b) }.join("")
end

def alnum?(ch: String) -> Bool
  code = ch.code
  (code >= 48 and code <= 57) or (code >= 65 and code <= 90) or (code >= 97 and code <= 122)
end

def hex(b: Int) -> String = HEX.at(b / 16) + HEX.at(b % 16)
