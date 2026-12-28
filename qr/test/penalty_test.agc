# The four penalty rules of ISO/IEC 18004 §7.8.3 on grids whose score is worked out by hand. A side of 62 crosses the
# groups of 60 lines that `Penalty` counts together.

import Penalty from "../src/penalty"

SIDE = 62
# Dark where the row and the column add to an even number: it breaks no rule.
BOARD = (0...(SIDE * SIDE)).map(->(at) { 1 - (at / SIDE + at % SIDE) % 2 })

def scored(modules: List[Int]) -> Int
  Penalty.score(Penalty.groups(modules, SIDE, false), Penalty.groups(modules, SIDE, true), SIDE)
end

# The scores of the board with `line` written over row 59 from column `from` on, and of the same turned. Row 59 is the
# last of its group, and no other line breaks a rule because of it.
def with_line(from: Int, line: String) -> List[Int]
  across = BOARD
  down = BOARD
  for i in 0...line.length
    dark = line.at(i).to_i!
    across = across.set(59 * SIDE + from + i, dark)
    down = down.set((from + i) * SIDE + 59, dark)
  end

  [scored(across), scored(down)]
end

def main() -> Void
  Test.run([
    Test.test("one colour: every line is a run, every 2 by 2 a block, and the balance is at its worst") do
      # 124 lines of 62 (60 each), 61 * 61 blocks (3 each), and 50 percent from half (100).
      expected = 124 * 60 + 61 * 61 * 3 + 100
      try Test.eq(scored(List.repeat(0, SIDE * SIDE)), expected)
      Test.eq(scored(List.repeat(1, SIDE * SIDE)), expected)
    end,
    Test.test("a checkerboard breaks no rule") do Test.eq(scored(BOARD), 0) end,
    Test.test("a finder-like line scores 40, once with light on both sides, and 0 with light on neither") do
      try Test.eq(with_line(30, "1011101"), [0, 0])
      try Test.eq(with_line(30, "10111010000"), [40, 40])
      try Test.eq(with_line(30, "00001011101"), [40, 40])
      try Test.eq(with_line(30, "000010111010000"), [40, 40])
      # The quiet zone is light.
      Test.eq(with_line(0, "1011101"), [40, 40])
    end,
  ])
end
