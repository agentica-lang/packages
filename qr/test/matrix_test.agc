# The symbols against `fixtures/symbols.txt`, which segno 1.6.6 made once for every version and level: each filled
# to its capacity with the bytes `(i * 37 + 11) % 256`, under the mask of its line (all 8 take turns). The inputs are
# full because segno writes one pad byte too many in the others. The capacities of all 160 are compared here, and the
# squares of 91 of them: versions 1 to 22 at every level, and 27 M, 32 Q and 40 L. The runner gives a file a million
# steps for each of its tests, which the other large symbols would exceed. Then the format and version information,
# against the examples of ISO/IEC 18004 Annexes C and D as remembered.

import Codewords from "../src/codewords"
import Matrix from "../src/matrix"
import Qr from "../src/qr"

# The fields of a line of the fixture: version, level, capacity, mask and digest.
def lines() -> List[List[String]]
  text = File.read_text("test/fixtures/symbols.txt").unwrap!
  text.split("\n").map { |line| line.split(" ") }.select { |fields| fields.size == 5 }
end

def check_symbol(version: Int, name: String) -> Result[Void]
  level = try Qr.Level.parse(name)
  fields = try lines().find { |line| line[0] == version.to_s and line[1] == name }
  capacity = Codewords.capacity(version, level)
  data = try Bytes.from_list((0...capacity).map(->(i) { (i * 37 + 11) % 256 }))
  mask = try fields[3].to_i
  rows = Matrix.with_mask(Codewords.interleaved(data, version, level), version, level, mask)
  Test.eq(OpenSSL.Digest.sha256_hexdigest(drawn(rows).bytes), fields[4])
end

def symbol_test(version: Int, level: String) -> Test.Case
  Test.test("the squares of version #{version} at level #{level}") do check_symbol(version, level) end
end

def drawn(rows: List[List[Bool]]) -> String
  rows.map { |row| row.map { |dark| square(dark) }.join("") + "\n" }.join("")
end

def square(dark: Bool) -> String
  if dark
    "#"
  else
    "."
  end
end

def bits(rows: List[List[Bool]], places: List[List[Int]]) -> String
  places.map { |at| bit(rows[at[1]][at[0]]) }.join("")
end

def bit(dark: Bool) -> String
  if dark
    "1"
  else
    "0"
  end
end

def main() -> Void
  small = (1..22).flat_map(->(version) { ["L", "M", "Q", "H"].map(->(level) { symbol_test(version, level) }) })
  large = [symbol_test(27, "M"), symbol_test(32, "Q"), symbol_test(40, "L")]
  Test.run(
    small +
    large +
    [
      Test.test("the capacities of every version and level") do
        found = lines().map do |fields| Codewords.capacity(fields[0].to_i!, Qr.Level.parse(fields[1]).unwrap!).to_s end

        try Test.eq(found.size, 160)
        Test.eq(found, lines().map { |fields| fields[2] })
      end,
      Test.test("format information: level M, mask 101, in both copies") do
        rows = Matrix.with_mask(Codewords.interleaved("".bytes, 1, Qr.Level.M), 1, Qr.Level.M, 5)
        # From bit 14 to bit 0, as [column, row].
        around = [
          [0, 8],
          [1, 8],
          [2, 8],
          [3, 8],
          [4, 8],
          [5, 8],
          [7, 8],
          [8, 8],
          [8, 7],
          [8, 5],
          [8, 4],
          [8, 3],
          [8, 2],
          [8, 1],
          [8, 0],
        ]

        split = [
          [8, 20],
          [8, 19],
          [8, 18],
          [8, 17],
          [8, 16],
          [8, 15],
          [8, 14],
          [13, 8],
          [14, 8],
          [15, 8],
          [16, 8],
          [17, 8],
          [18, 8],
          [19, 8],
          [20, 8],
        ]

        try Test.eq(bits(rows, around), "100000011001110")
        Test.eq(bits(rows, split), "100000011001110")
      end,
      Test.test("version information: version 7, in both copies") do
        rows = Matrix.with_mask(Codewords.interleaved("".bytes, 7, Qr.Level.L), 7, Qr.Level.L, 0)
        # From bit 17 to bit 0: rows 0 to 5 of columns 34 to 36, and the same turned.
        above = (0...18).map(->(i) { [34 + (17 - i) % 3, (17 - i) / 3] })
        beside = above.map { |at| [at[1], at[0]] }
        try Test.eq(bits(rows, above), "000111110010010100")
        Test.eq(bits(rows, beside), "000111110010010100")
      end,
    ],
  )
end
