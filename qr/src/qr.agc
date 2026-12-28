## QR codes (ISO/IEC 18004) in byte mode. `Qr.encode` gives the squares of the smallest version, 1 to 40, that holds
## a text, and `Qr.svg` draws them. It is pure: no file, network, clock or state.

import Blocks from "blocks"
import Codewords from "codewords"
import Matrix from "matrix"
import Svg from "svg"

export Blocks.Level

## The kind of the error of data that does not fit in any version.
TOO_LONG = "qr.too_long"

## The widest quiet border that `svg` draws.
MAX_BORDER = 1000

## A QR code: its version (1 to 40), its level, the squares on each side, and its rows from the top, each from the
## left, `true` for a dark square. The quiet border is not part of it.
struct Code
  version: Int
  level: Blocks.Level
  size: Int
  rows: List[List[Bool]]
end

## The code of the UTF-8 bytes of `text`, or a `qr.too_long` error.
def encode(text: String, level: Blocks.Level = Blocks.Level.M) -> Result[Code] = encode_bytes(text.bytes, level)

## The code of `data`, of the smallest version that holds it, or a `qr.too_long` error.
def encode_bytes(data: Bytes, level: Blocks.Level = Blocks.Level.M) -> Result[Code]
  version = 1
  while version < MAX_VERSION and data.size > Codewords.capacity(version, level)
    version += 1
  end

  most = Codewords.capacity(version, level)
  if data.size > most
    message = "qr: #{data.size} bytes do not fit in a code of level #{level.name}, which holds at most #{most}"
    return error(message, kind: TOO_LONG)
  end

  rows = Matrix.symbol(Codewords.interleaved(data, version, level), version, level)
  ok(Code(version: version, level: level, size: Matrix.side(version), rows: rows))
end

## The code as an SVG document: dark squares on a light field, with a quiet border of `border` squares, which the
## standard wants to be 4, and `title` as its name when it is not empty. A border below 0 or above `MAX_BORDER` is
## an `argument` error.
def svg(code: Code, border: Int = 4, title: String = "") -> Result[String]
  if border < 0 or border > MAX_BORDER
    return error("qr: a border of #{border} squares is not between 0 and #{MAX_BORDER}", kind: "argument")
  end

  ok(Svg.document(code.rows, border, title))
end

private

MAX_VERSION = 40
