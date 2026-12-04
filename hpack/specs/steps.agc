import Hpack from "../src/hpack"
import BDD from "std/bdd"

def main() -> Void
  BDD.run([
    BDD.step("a decoder table limit of {int}", &set_table_limit),
    BDD.step("the decoder processes these operations:", &decode_blocks),
    BDD.step("decoding {string} with header list limit {int} fails with {string}", &decode_error),
    BDD.step("setting a decoder table limit of {int} fails with {string}", &limit_error),
  ])
end

private

def set_table_limit(ctx: BDD.Context, args: List[String]) -> BDD.Context
  BDD.set(ctx, "table_limit", JSON.from(args[0].to_i!))
end

def decode_blocks(ctx: BDD.Context, _args: List[String]) -> BDD.Context
  state = initial_decoder(ctx)
  for row in BDD.table(ctx).drop(1)
    block = hex(row[0])
    expected = row[1]
    case Hpack.decode(state, block)
      ok(decoded) ->
        if expected.start_with?("hpack.") or decoded.headers != parse_headers(expected)
          return BDD.assert(ctx, false, "unexpected output for #{row[0]}")
        end

        state = decoded.state
      error(e) -> return BDD.assert(ctx, false, "#{row[0]} gave #{e.message}") if not e.is_a?(expected)
    end
  end

  BDD.assert(ctx, BDD.table(ctx).size > 1, "no blocks to check")
end

def decode_error(ctx: BDD.Context, args: List[String]) -> BDD.Context
  case Hpack.decode(Hpack.decoder(), hex(args[0]), args[1].to_i!)
    ok(_) -> BDD.assert(ctx, false, "expected #{args[2]} for #{args[0]}")
    error(e) -> BDD.assert(ctx, e.is_a?(args[2]), "#{args[0]} gave #{e.message}")
  end
end

def limit_error(ctx: BDD.Context, args: List[String]) -> BDD.Context
  case Hpack.set_decoder_limit(Hpack.decoder(), args[0].to_i!)
    ok(_) -> BDD.assert(ctx, false, "accepted table limit #{args[0]}")
    error(e) -> BDD.assert(ctx, e.is_a?(args[1]), "limit #{args[0]} gave #{e.message}")
  end
end

def initial_decoder(ctx: BDD.Context) -> Hpack.DecoderState
  state = Hpack.decoder()
  case BDD.get(ctx, "table_limit")
    ok(limit) -> Hpack.set_decoder_limit(state, JSON.int(limit).unwrap!).unwrap!
    error(_) -> state
  end
end

def parse_headers(spec: String) -> List[Hpack.Header]
  return [] if spec.strip.empty?
  spec.split(",").map do |entry|
    trimmed = entry.strip
    case trimmed.index_of("=")
      some(idx) -> Hpack.Header(name: trimmed.slice(0, idx).bytes, value: trimmed.slice(idx + 1, trimmed.length - idx - 1).bytes)
      none -> Hpack.Header(name: trimmed.bytes, value: "".bytes)
    end
  end
end

def hex(value: String) -> Bytes = OpenSSL.Digest.hexdecode(value).unwrap!
