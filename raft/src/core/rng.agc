## The random numbers of a node: a pure generator whose state is one Int, so a seed replays a run exactly.
##
## The state moves by a fixed stride and each draw is a 32-bit hash of it (the one of `prop`), which is enough to
## spread the election timeouts: nothing here is meant to be unpredictable.

## A number and the state to draw the next one from.
struct Draw
  state: Int
  value: Int
end

## The first state of a node: its name is mixed into the seed, so members that share a seed do not share timeouts.
def seed(seed: Int, name: String) -> Int
  name.bytes.to_a.reduce(scramble(seed), ->(state, byte) { scramble(state + byte + 1) })
end

## A number in `low` to `high`, both included.
def between(state: Int, low: Int, high: Int) -> Draw
  next_state = (state + STRIDE).bit_and(MASK)
  # The bias of the modulo is under 2^-20 for a range of a few thousand ticks.
  Draw(state: next_state, value: low + scramble(next_state) % (high - low + 1))
end

private

MASK = 0xFFFFFFFF
MULTIPLIER = 0x45D9F3B
STRIDE = 0x9E3779B1

# The hash of `prop/src/seed.agc`: every step stays under 2^59, so no Int overflows.
def scramble(value: Int) -> Int
  x = value.bit_and(MASK)
  x = x.shift_right(16).bit_xor(x) * MULTIPLIER
  x = x.bit_and(MASK)
  x = x.shift_right(16).bit_xor(x) * MULTIPLIER
  x = x.bit_and(MASK)
  x.shift_right(16).bit_xor(x)
end
