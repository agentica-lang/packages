# The correction codewords of two published blocks: the example of ISO/IEC 18004 Annex I ("01234567", version 1-M)
# and the "HELLO WORLD" 1-M block of the thonky.com QR code tutorial.

import ReedSolomon from "../src/reed_solomon"

def main() -> Void
  Test.run([
    Test.test("Reed-Solomon: the block of ISO/IEC 18004 Annex I") do
      data = [16, 32, 12, 86, 97, 128, 236, 17, 236, 17, 236, 17, 236, 17, 236, 17]
      expected = [165, 36, 212, 193, 237, 54, 199, 135, 44, 85]
      Test.eq(ReedSolomon.correction(data, ReedSolomon.generator(10)), expected)
    end,
    Test.test("Reed-Solomon: the HELLO WORLD block") do
      data = [32, 91, 11, 120, 209, 114, 220, 77, 67, 64, 236, 17, 236, 17, 236, 17]
      expected = [196, 35, 39, 119, 235, 215, 231, 226, 93, 23]
      Test.eq(ReedSolomon.correction(data, ReedSolomon.generator(10)), expected)
    end,
  ])
end
