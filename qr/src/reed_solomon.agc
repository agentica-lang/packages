## Reed-Solomon over GF(256), with the field polynomial x^8 + x^4 + x^3 + x^2 + 1 that QR codes use: the
## correction codewords of a block are the remainder of its data divided by the generator polynomial.

## The `generator.size` correction codewords of a block of data codewords, under the generator of that many.
def correction(data: List[Int], generator: List[Int]) -> List[Int]
  count = generator.size
  remainder = List.repeat(0, count)
  for byte in data
    factor = byte.bit_xor(remainder[0])
    remainder = remainder.drop(1).push(0)
    next if factor == 0

    log = LOG[factor]
    for i in 0...count
      remainder = remainder.set(i, remainder[i].bit_xor(EXP[log + generator[i]]))
    end
  end

  remainder
end

## The generator polynomial (x - 2^0)(x - 2^1)...(x - 2^(count - 1)) of `count` correction codewords: the logarithms
## of its coefficients without the leading 1, the highest power first.
def generator(count: Int) -> List[Int]
  product = [1]
  for degree in 0...count
    grown = product.push(0)
    for i in 1...grown.size
      grown = grown.set(i, grown[i].bit_xor(EXP[LOG[product[i - 1]] + degree]))
    end

    product = grown
  end

  # No coefficient is 0 for the counts that QR codes use, so each has a logarithm.
  product.drop(1).map do |coefficient| LOG[coefficient] end
end

private

FIELD_POLYNOMIAL = 0x11d

# The powers of 2 in the field, twice over, so that a sum of two logarithms needs no reduction. A double of 128 or
# more leaves the field, and the polynomial brings it back.
EXP = (1...510).reduce([1]) do |powers, i|
  powers.push((powers[i - 1] * 2).bit_xor((powers[i - 1] / 128) * FIELD_POLYNOMIAL))
end

LOG = (0...255).reduce(List.repeat(0, 256)) do |logs, i| logs.set(EXP[i], i) end
