## The bounds-checked readers of the wire formats: a number, or a span, is read only after the bytes that are left have
## been counted, by a subtraction that cannot overflow, so a length from the network that points past the data is an
## `amqp.protocol` error and never halts. The methods, the content header and the field tables read through here.

import Binary from "std/binary"
import Errors from "../errors"

## What a reader took from a buffer: the value, and the offset of the first byte after it.
struct Read[T]
  value: T
  next: Int
end

## The `count` bytes from `at` fit before `stop`: `what` is named in the error when they do not.
def room(at: Int, stop: Int, count: Int, what: String) -> Result[Void]
  return Errors.protocol("#{what} needs #{count} bytes at #{at} and #{stop - at} are left") if count > stop - at

  ok()
end

## The `count` bytes from `at` fit in `data`.
def need(data: Bytes, at: Int, count: Int, what: String) -> Result[Void] = room(at, data.size, count, what)

## An octet.
def u8(data: Bytes, at: Int) -> Result[Read[Int]]
  try need(data, at, 1, "an octet")
  ok(Read(value: (try Binary.read_u8(data, at)).to_i, next: at + 1))
end

## A short, 16 bits unsigned.
def u16(data: Bytes, at: Int) -> Result[Read[Int]]
  try need(data, at, 2, "a short")
  ok(Read(value: (try Binary.read_u16_be(data, at)).to_i, next: at + 2))
end

## A long, 32 bits unsigned.
def u32(data: Bytes, at: Int) -> Result[Read[Int]]
  try need(data, at, 4, "a long")
  ok(Read(value: (try Binary.read_u32_be(data, at)).to_i, next: at + 4))
end

## A long long, 64 bits unsigned: one that does not fit an `Int` is an `amqp.protocol` error that names `what`.
def u64(data: Bytes, at: Int, what: String) -> Result[Read[Int]]
  try need(data, at, 8, what)
  number = try Binary.read_u64_be(data, at)
  case number.to_i
    ok(n) -> ok(Read(value: n, next: at + 8))
    error(_) -> Errors.protocol("#{what} of #{number} does not fit an Int")
  end
end
