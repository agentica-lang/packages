import Segments from "../src/segments"

def main() -> Void
  Test.run([
    Test.test("a part is unpadded base64url with zero spare bits, and nothing else") do
      try Test.eq(Segments.decode("YQ"), ok("a".bytes))
      try Test.eq(Segments.decode(""), ok("".bytes))
      try Test.eq(Segments.decode("-_8"), ok(Bytes.from_list([251, 255]).unwrap!))
      bad = ["YR", "YQ==", "YQ=", "+_8", "/_8", "Y", "YQ ", "Y Q", "YQ\n"]
      Test.eq(bad.select { |text| Segments.decode(text).ok? }, [])
    end,
    Test.test("an object is read when no member repeats at its top level") do
      nested = "{\"a\": {\"b\": 1, \"c\": [1, {\"d\": 2}, \"x,}\\\"\"]}, \"e\": \"{,\", \"f\": []}"
      try Test.eq(Segments.object(nested.bytes).unwrap!.keys, ["a", "e", "f"])
      try Test.eq(Segments.object("{}".bytes).unwrap!.size, 0)
      try Test.eq(Segments.object("{\"a\": {\"b\": 1, \"b\": 2}}".bytes).unwrap!.size, 1)
      try Test.assert(not Segments.object("{\"a\": 1, \"a\": 1}".bytes).ok?, "a repeated name")
      try Test.assert(not Segments.object("{\"a\": 1, \"\\u0061\": 2}".bytes).ok?, "a repeated name, escaped")
      try Test.assert(not Segments.object("[1, 2]".bytes).ok?, "an array")
      Test.assert(not Segments.object(Bytes.from_list([123, 255, 125]).unwrap!).ok?, "not UTF-8")
    end,
  ])
end
