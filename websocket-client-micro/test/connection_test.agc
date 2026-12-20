# Tests of the entropy size check of `pkg/websocket-client-micro/connection`: the host must give exactly the
# bytes asked, at both call sites (the 16 bytes of the `Sec-WebSocket-Key` in `open`, the 4 of each frame mask
# in `send_frame`). A registered host module cannot be stubbed on the hosted VM, so the check itself is the
# seam under test (`Entropy.of`); both call sites run it before anything is dialled or written, so
# a wrong size is an `error` and nothing goes out.

import Entropy from "../src/entropy"

private

def given(count: Int) -> Bytes
  out: List[Int] = []
  for i in 0...count
    out = out.push(i)
  end

  Bytes.from_list(out).unwrap!
end

def test_the_exact_size_is_entropy() -> Result[Void]
  try Test.eq(Entropy.of(given(4), 4), ok(given(4)))
  Test.eq(Entropy.of(given(16), 16), ok(given(16)))
end

def test_a_mask_of_the_wrong_size_is_refused() -> Result[Void]
  for size in [0, 3, 5]
    case Entropy.of(given(size), 4)
      ok(_) -> return error("FAIL mask of #{size} bytes was accepted")
      error(e) -> try Test.eq(e.message, "the entropy host gave #{size} bytes for 4 asked")
    end
  end

  ok()
end

def test_a_short_key_is_refused() -> Result[Void]
  case Entropy.of(given(15), 16)
    ok(_) -> error("FAIL a key of 15 bytes was accepted")
    error(e) -> Test.eq(e.message, "the entropy host gave 15 bytes for 16 asked")
  end
end
