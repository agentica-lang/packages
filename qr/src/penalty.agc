## The penalty of a masked symbol (ISO/IEC 18004 §7.8.3): the higher, the harder to read.
##
## The rules are counted 60 lines at a time, a bit of an `Int` for each: `rows` has in word `i` the modules of row `i`
## (bit `b` is the column), and `columns` the other way round. A rule along a line is then an operation on words that
## follow each other, so the rows score the vertical lines and the columns the horizontal ones.

## The lines that one group counts; a group also carries the line after them, which the squares of 2 by 2 need. It is a
## multiple of 12, the period of the data masks, so every group of a word is flipped by the same bits.
LINES = 60

## The modules of a symbol in groups of `LINES` lines: group, then position along the line.
type Groups = List[List[Int]]

## The groups of `size` lines, from the modules of a symbol (1 for dark), row after row. Each word holds the columns of
## its row, or, when `turned`, the rows of its column.
def groups(modules: List[Int], size: Int, turned: Bool) -> Groups
  along = size
  across = 1
  if turned
    along = 1
    across = size
  end

  out: Groups = []
  for group in 0...((size + LINES - 1) / LINES)
    first = group * LINES
    words: List[Int] = []
    for i in 0...size
      last = first + LINES
      if last >= size
        last = size - 1
      end

      # From the last line down, so that the first one ends in bit 0.
      word = 0
      at = i * along + last * across
      for _ in first..last
        word = word * 2 + modules[at]
        at -= across
      end

      words = words.push(word)
    end

    out = out.push(words)
  end

  out
end

## The score of the four rules.
def score(rows: Groups, columns: Groups, size: Int) -> Int
  total = 0
  dark = 0
  for group in 0...rows.size
    # The lines of this group, and those of them with a line after them.
    lines = size - group * LINES
    pairs = lines - 1
    if lines > LINES
      lines = LINES
      pairs = LINES
    end

    own = 1.shift_left(lines) - 1
    total += runs(rows[group], own) + runs(columns[group], own)
    total += finders(rows[group], own) + finders(columns[group], own)
    total += squares(rows[group], 1.shift_left(pairs) - 1)
    for word in rows[group]
      dark += ones(word.bit_and(own))
    end
  end

  # 10 for each whole step of 5 percent that the dark modules are away from half.
  total + ((dark * 20 - size * size * 10).abs / (size * size)) * 10
end

private

# Runs of one colour: 3 for five modules, 1 more for each one after.
def runs(words: List[Int], own: Int) -> Int
  total = 0
  # A bit says that the module has the colour of the one before it, in the last three words.
  same1 = 0
  same2 = 0
  same3 = 0
  long = 0
  for i in 1...words.size
    same = own.bit_and(words[i].bit_xor(words[i - 1]).bit_not)
    five = same.bit_and(same1).bit_and(same2).bit_and(same3)
    if five != 0
      total += ones(five) + 2 * ones(five.bit_and(long.bit_not))
    end

    long = five
    same3 = same2
    same2 = same1
    same1 = same
  end

  total
end

# 40 for each dark, light, three dark, light, dark with a light area 4 modules wide before or after it, once when it
# has both. The quiet zone around the symbol is light.
def finders(words: List[Int], own: Int) -> Int
  zone = [0, 0, 0, 0]
  line = zone + words + zone
  total = 0
  for at in 4..(line.size - 11)
    found = (
      own.bit_and(line[at])
        .bit_and(line[at + 2])
        .bit_and(line[at + 3])
        .bit_and(line[at + 4])
        .bit_and(line[at + 6])
    )

    next if found == 0

    found = found.bit_and(line[at + 1].bit_or(line[at + 5]).bit_not)
    before = line[at - 1].bit_or(line[at - 2]).bit_or(line[at - 3]).bit_or(line[at - 4])
    after = line[at + 7].bit_or(line[at + 8]).bit_or(line[at + 9]).bit_or(line[at + 10])
    total += 40 * ones(found.bit_and(before.bit_and(after).bit_not))
  end

  total
end

# 3 for each square of 2 by 2 modules of one colour.
def squares(words: List[Int], pairs: Int) -> Int
  total = 0
  for i in 1...words.size
    down = words[i].bit_xor(words[i - 1]).bit_not
    along = words[i].bit_xor(words[i].shift_right(1)).bit_not
    total += 3 * ones(pairs.bit_and(down).bit_and(down.shift_right(1)).bit_and(along))
  end

  total
end

# The bits that are set in a word that is not negative.
def ones(word: Int) -> Int
  pairs = word - word.shift_right(1).bit_and(0x5555555555555555)
  fours = pairs.bit_and(0x3333333333333333) + pairs.shift_right(2).bit_and(0x3333333333333333)
  eights = (fours + fours.shift_right(4)).bit_and(0x0f0f0f0f0f0f0f0f)
  sixteens = eights + eights.shift_right(8)
  words = sixteens + sixteens.shift_right(16)
  (words + words.shift_right(32)).bit_and(0x7f)
end
