import Digest from "../src/digest"

def main() -> Void
  Test.run([
    Test.test("what write makes, parse reads back unchanged") do
      parts = Digest.Parts(
        cost: 1024,
        block_size: 8,
        parallelism: 2,
        salt: Bytes.from_list([1, 2, 3, 4, 5, 6, 7, 255]).unwrap!,
        key: Bytes.from_list([0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 128]).unwrap!,
      )

      text = Digest.write(parts)
      try Test.eq(text, "scrypt$1024$8$2$AQIDBAUGB/8=$AAECAwQFBgcICQoLDA0OgA==")
      Test.eq(Digest.parse(text), ok(parts))
    end,
    Test.test("a bad digest names the wrong field, enforces bounds, and never echoes the text") do
      salt = "AQIDBAUGB/8="
      key = "AAECAwQFBgcICQoLDA0OgA=="
      long = Base64.strict_encode64(Bytes.from_list(List.repeat(0, 65)).unwrap!)
      try Test.assert(Digest.parse("scrypt$1024$32$16$#{salt}$#{key}").ok?, "the largest r and p")
      try Test.assert(
        Digest.parse("scrypt$1024$8$2$#{salt}").message.include?("scrypt$N$r$p$salt$key"),
        "too few fields",
      )

      try Test.assert(Digest.parse("scrypt$x$8$2$#{salt}$#{key}").message.include?("cost"), "non-numeric cost")
      try Test.assert(Digest.parse("scrypt$+1024$8$2$#{salt}$#{key}").message.include?("cost"), "signed cost")
      try Test.assert(Digest.parse("scrypt$1024$08$2$#{salt}$#{key}").message.include?("block size"), "leading zero r")
      try Test.assert(Digest.parse("scrypt$1024$0$2$#{salt}$#{key}").message.include?("block size"), "zero r")
      try Test.assert(Digest.parse("scrypt$512$8$2$#{salt}$#{key}").message.include?("cost"), "cost below minimum")
      try Test.assert(Digest.parse("scrypt$1000$8$2$#{salt}$#{key}").message.include?("cost"), "non-power-of-2 cost")
      try Test.assert(Digest.parse("scrypt$1024$33$2$#{salt}$#{key}").message.include?("block size"), "r")
      try Test.assert(Digest.parse("scrypt$1024$8$17$#{salt}$#{key}").message.include?("parallelism"), "p")
      try Test.assert(Digest.parse("scrypt$1048576$8$1$#{salt}$#{key}").message.include?("memory"), "memory")
      try Test.assert(
        Digest.parse("scrypt$4611686018427387904$8$2$#{salt}$#{key}").message.include?("memory"),
        "huge cost overflow check",
      )

      try Test.assert(Digest.parse("scrypt$1024$8$2$not base64$#{key}").message.include?("salt"), "bad base64 salt")
      try Test.assert(Digest.parse("scrypt$1024$8$2$AQIDBAUGBw==$#{key}").message.include?("salt"), "short salt")
      try Test.assert(Digest.parse("scrypt$1024$8$2$#{long}$#{key}").message.include?("salt"), "long salt")
      try Test.assert(
        Digest.parse("scrypt$1024$8$2$#{salt}$AAECAwQFBgcICQoLDA0O").message.include?("key"),
        "short key",
      )

      try Test.assert(Digest.parse("scrypt$1024$8$2$#{salt}$#{long}").message.include?("key"), "long key")
      echoed = Digest.parse("scrypt$1024$8$2$#{salt}$#{key}$ana-secret").message
      Test.assert(not echoed.include?("ana-secret"), "echoed")
    end,
  ])
end
