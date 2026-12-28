## The modules of a symbol (ISO/IEC 18004 §7.7 to §7.10): the function patterns, the codewords placed in two-module
## columns, and the data mask. While it is drawn, a symbol is one list, row after row, 1 for dark. The finder and
## alignment patterns, their spacing, the BCH codes and the place of the version information follow Project Nayuki's
## QR Code generator (MIT): see ../NOTICE.

import Blocks from "blocks"
import Penalty from "penalty"

## The side of a version in modules.
def side(version: Int) -> Int = 17 + 4 * version

## The symbol of `codewords` under the mask with the lowest penalty, the first one on a tie: its rows from the top,
## `true` for a dark module.
def symbol(codewords: List[Int], version: Int, level: Blocks.Level) -> List[List[Bool]]
  drawn = draw(codewords, version)
  best_mask = 0
  best = masked(drawn, 0)
  best_score = Penalty.score(best.rows, best.columns, drawn.size)
  for mask in 1...MASKS
    other = masked(drawn, mask)
    score = Penalty.score(other.rows, other.columns, drawn.size)
    if score < best_score
      best_mask = mask
      best = other
      best_score = score
    end
  end

  informed(unpacked(best.rows, drawn.size), version, level, best_mask)
end

## The symbol of `codewords` under one mask, 0 to 7.
def with_mask(codewords: List[Int], version: Int, level: Blocks.Level, mask: Int) -> List[List[Bool]]
  drawn = draw(codewords, version)
  informed(unpacked(masked(drawn, mask).rows, drawn.size), version, level, mask)
end

private

MASKS = 8

# The function patterns around a finder or an alignment pattern, as rings around its centre.
FINDER_RADIUS = 4
ALIGNMENT_RADIUS = 2

# The generators of the BCH codes of the format and version information, and the mask of the format information.
FORMAT_GENERATOR = 0x537
FORMAT_MASK = 0x5412
VERSION_GENERATOR = 0x1f25

# The masks repeat every 12 rows and every 12 columns. Bit `m` of the entry of a module says if mask `m` flips it.
MASK_PERIOD = 12
# A 1 in each period of a word of `Penalty.LINES` lines.
PERIODS = 0x1001001001001

# A symbol before its mask, as words of bits (see `Penalty`), which the 8 candidates share. A data module is one that
# holds a codeword or is left over, the ones that a mask flips, as `table` says by row and column of its period.
struct Drawing
  size: Int
  dark: Words
  data: Words
  table: List[Int]
end

# The modules by row and by column.
struct Words
  rows: Penalty.Groups
  columns: Penalty.Groups
end

def flips_at(y: Int, x: Int) -> Int
  conditions = [
    (y + x) % 2 == 0,
    y % 2 == 0,
    x % 3 == 0,
    (y + x) % 3 == 0,
    (y / 2 + x / 3) % 2 == 0,
    (y * x) % 2 + (y * x) % 3 == 0,
    ((y * x) % 2 + (y * x) % 3) % 2 == 0,
    ((y + x) % 2 + (y * x) % 3) % 2 == 0,
  ]

  (0...MASKS).reduce(0) do |bits, mask| bits + colour(conditions[mask]).shift_left(mask) end
end

def draw(codewords: List[Int], version: Int) -> Drawing
  size = side(version)
  # -1 is a module that no function pattern has taken.
  timed = timing(List.repeat(-1, size * size), size)
  patterns = alignments(finders(timed, size), version)
  place(reserve_information(patterns, version), size, codewords)
end

def timing(modules: List[Int], size: Int) -> List[Int]
  out = modules
  for i in 0...size
    colour = 1 - i % 2
    out = out.set(6 * size + i, colour).set(i * size + 6, colour)
  end

  out
end

# The three finder patterns with their light separators.
def finders(modules: List[Int], size: Int) -> List[Int]
  centres = [[3, 3], [size - 4, 3], [3, size - 4]]
  centres.reduce(modules) do |out, centre|
    rings(out, size, centre[0], centre[1], FINDER_RADIUS, ->(ring) { ring != 2 and ring != 4 })
  end
end

# Table E.1 as a rule: the first position is 6 and the last one is 7 from the far edge; the others are an even number
# of modules apart, the smallest that fits, counted back from the last one (version 32 is the one exception).
def alignment_positions(version: Int) -> List[Int]
  return [] if version == 1

  count = version / 7 + 2
  gaps = count - 1
  span = side(version) - 13
  step = ((span + 2 * gaps - 1) / (2 * gaps)) * 2
  if version == 32
    step = 26
  end

  [6] + (1...count).map(->(i) { side(version) - 7 - (gaps - i) * step })
end

def alignments(modules: List[Int], version: Int) -> List[Int]
  size = side(version)
  positions = alignment_positions(version)
  out = modules
  for x in positions
    for y in positions
      # The three corners with a finder pattern have none.
      next if (x == 6 and y == 6) or (x == 6 and y == size - 7) or (x == size - 7 and y == 6)

      out = rings(out, size, x, y, ALIGNMENT_RADIUS, ->(ring) { ring != 1 })
    end
  end

  out
end

# The square of `radius` around a centre, clipped to the symbol: `dark` says the colour of each ring, 0 the centre.
def rings(modules: List[Int], size: Int, cx: Int, cy: Int, radius: Int, dark: Fn[Int, Bool]) -> List[Int]
  out = modules
  for y in (cy - radius)..(cy + radius)
    next if y < 0 or y >= size

    for x in (cx - radius)..(cx + radius)
      next if x < 0 or x >= size

      out = out.set(y * size + x, colour(dark.call(max((x - cx).abs, (y - cy).abs))))
    end
  end

  out
end

def colour(dark: Bool) -> Int
  if dark
    1
  else
    0
  end
end

def max(a: Int, b: Int) -> Int
  if a > b
    a
  else
    b
  end
end

# The value with its BCH remainder under `generator`, of `degree` bits, after it.
def with_bch(value: Int, generator: Int, degree: Int) -> Int
  remainder = value
  for _ in 0...degree
    remainder = remainder.shift_left(1).bit_xor(remainder.shift_right(degree - 1) * generator)
  end

  value.shift_left(degree) + remainder
end

# The indexes of the two copies of bit `i` (of 15, from the lowest) of the format information.
def format_places(i: Int, size: Int) -> List[Int] = [beside_finder(i, size), along_edges(i, size)]

# The copy around the top left finder pattern, which skips the two timing patterns.
def beside_finder(i: Int, size: Int) -> Int
  if i < 6
    i * size + 8
  elsif i < 8
    (i + 1) * size + 8
  elsif i == 8
    8 * size + 7
  else
    8 * size + 14 - i
  end
end

# The copy split between the top right and the bottom left corners.
def along_edges(i: Int, size: Int) -> Int
  if i < 8
    8 * size + size - 1 - i
  else
    (size - 15 + i) * size + 8
  end
end

# The indexes of the two copies of bit `i` (of 18, from the lowest) of the version information.
def version_places(i: Int, size: Int) -> List[Int]
  long = size - 11 + i % 3
  short = i / 3
  [short * size + long, long * size + short]
end

# The number of bits of version information: none before version 7.
def version_length(version: Int) -> Int
  if version < 7
    0
  else
    18
  end
end

# The module above the bottom left finder pattern, which is always dark.
def dark_module(size: Int) -> Int = (size - 8) * size + 8

# Takes the modules of the format and version information and the dark module. They are written after the mask is
# chosen (ISO/IEC 18004 §7.1), so they stay light while the masks are scored.
def reserve_information(modules: List[Int], version: Int) -> List[Int]
  size = side(version)
  out = modules.set(dark_module(size), 0)
  for i in 0...15
    for at in format_places(i, size)
      out = out.set(at, 0)
    end
  end

  for i in 0...version_length(version)
    for at in version_places(i, size)
      out = out.set(at, 0)
    end
  end

  out
end

# `rows` with the information that `reserve_information` left out.
def informed(rows: List[List[Bool]], version: Int, level: Blocks.Level, mask: Int) -> List[List[Bool]]
  size = side(version)
  dark = [dark_module(size)]
  bits = format_bits(level, mask)
  for i in 0...15
    if bits.shift_right(i).bit_and(1) == 1
      dark = dark + format_places(i, size)
    end
  end

  bits = with_bch(version, VERSION_GENERATOR, 12)
  for i in 0...version_length(version)
    if bits.shift_right(i).bit_and(1) == 1
      dark = dark + version_places(i, size)
    end
  end

  dark.reduce(rows) do |out, at| out.set(at / size, out[at / size].set(at % size, true)) end
end

# Places the codewords, the high bit first, in columns two modules wide from the right, going up and down in turn and
# skipping the column of the timing pattern. The modules left over are light.
def place(patterns: List[Int], size: Int, codewords: List[Int]) -> Drawing
  table = (0...(MASK_PERIOD * MASK_PERIOD)).map(->(at) { flips_at(at / MASK_PERIOD, at % MASK_PERIOD) })
  dark = patterns
  data = List.repeat(0, size * size)
  total = codewords.size * 8
  bit = 0
  right = size - 1
  upward = true
  while right > 0
    if right == 6
      right = 5
    end

    for step in 0...size
      y = step
      if upward
        y = size - 1 - step
      end

      row = y * size
      for x in [right, right - 1]
        at = row + x
        next if patterns[at] != -1

        value = 0
        if bit < total
          value = codewords[bit / 8].shift_right(7 - bit % 8).bit_and(1)
        end

        dark = dark.set(at, value)
        data = data.set(at, 1)
        bit += 1
      end
    end

    right -= 2
    upward = !upward
  end

  Drawing(size: size, dark: words(dark, size), data: words(data, size), table: table)
end

def words(modules: List[Int], size: Int) -> Words
  Words(rows: Penalty.groups(modules, size, false), columns: Penalty.groups(modules, size, true))
end

def format_bits(level: Blocks.Level, mask: Int) -> Int
  level_bits = case level
    Blocks.Level.L -> 1
    Blocks.Level.M -> 0
    Blocks.Level.Q -> 3
    Blocks.Level.H -> 2
  end

  with_bch(level_bits * 8 + mask, FORMAT_GENERATOR, 10).bit_xor(FORMAT_MASK)
end

# The words that mask `mask` flips, by position along a line: the columns of each row, or, when `turned`, the rows of
# each column.
def mask_words(table: List[Int], mask: Int, turned: Bool) -> List[Int]
  across = MASK_PERIOD
  along = 1
  if turned
    across = 1
    along = MASK_PERIOD
  end

  words: List[Int] = []
  for i in 0...MASK_PERIOD
    word = 0
    for line in 0...MASK_PERIOD
      word += table[i * across + line * along].shift_right(mask).bit_and(1).shift_left(line)
    end

    words = words.push(word * PERIODS + word.bit_and(1).shift_left(Penalty.LINES))
  end

  words
end

# The data modules of the drawing flipped as `mask` says.
def masked(drawn: Drawing, mask: Int) -> Words
  Words(
    rows: flipped(drawn.dark.rows, drawn.data.rows, mask_words(drawn.table, mask, false)),
    columns: flipped(drawn.dark.columns, drawn.data.columns, mask_words(drawn.table, mask, true)),
  )
end

def flipped(groups: Penalty.Groups, data: Penalty.Groups, mask: List[Int]) -> Penalty.Groups
  (0...groups.size).map(
    ->(group) {
      words = groups[group]
      taken = data[group]
      (0...words.size).map(->(i) { words[i].bit_xor(taken[i].bit_and(mask[i % MASK_PERIOD])) })
    },
  )
end

def unpacked(rows: Penalty.Groups, size: Int) -> List[List[Bool]]
  (0...size).map(
    ->(y) { (0...size).map(->(x) { rows[x / Penalty.LINES][y].shift_right(x % Penalty.LINES).bit_and(1) == 1 }) },
  )
end
