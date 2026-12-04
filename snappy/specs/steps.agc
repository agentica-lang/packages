## The steps of decode.feature: blocks in hex and the data they hold.

import BDD from "std/bdd"
import Snappy from "../src/snappy"

def main() -> Void
  BDD.run([
    BDD.step("the codec reads these blocks:", &reads_fixed),
    BDD.step("the codec refuses these blocks:", &refuses_fixed),
  ])
end

private

MALFORMED = "snappy.malformed"

def reads_fixed(ctx: BDD.Context, _args: List[String]) -> BDD.Context
  for row in BDD.table(ctx).drop(1)
    case Snappy.decompress(bytes_of(row[0]))
      ok(data) -> return BDD.assert(ctx, false, "#{row[0]} gave #{text_of(data)}") if text_of(data) != row[1]
      error(e) -> return BDD.assert(ctx, false, "#{row[0]} gave #{e.message}")
    end
  end

  BDD.assert(ctx, BDD.table(ctx).size > 1, "no blocks to check")
end

def refuses_fixed(ctx: BDD.Context, _args: List[String]) -> BDD.Context
  for row in BDD.table(ctx).drop(1)
    case Snappy.decompress(bytes_of(row[0]))
      ok(data) -> return BDD.assert(ctx, false, "#{row[0]} gave #{text_of(data)}")
      error(e) -> return BDD.assert(ctx, false, "#{row[0]} gave kind #{e.kind}") if e.kind != MALFORMED
    end
  end

  BDD.assert(ctx, BDD.table(ctx).size > 1, "no blocks to check")
end

def bytes_of(text: String) -> Bytes
  return "".bytes if text == "-" or text == ""
  OpenSSL.Digest.hexdecode(text).unwrap!
end

def hex_of(data: Bytes) -> String = OpenSSL.Digest.hexencode(data)

# A table writes empty data as `-`.
def text_of(data: Bytes) -> String
  return "-" if data.size == 0

  hex_of(data)
end
