# Unit tests of `pkg/totp/totp`: the HOTP values of RFC 4226 Appendix D, the 8-digit values of RFC 6238
# Appendix B for SHA-1, SHA-256 and SHA-512 (each with the secret length of that table), the 6-digit
# truncation, the verification window, and the provisioning URI. Secrets and codes stay bytes and strings
# here, where a scenario file would have to print them.

import Totp from "../src/totp"

def refused[T](result: Result[T]) -> Bool = not result.ok?

def repeated_byte(byte: Int, count: Int) -> Bytes
  out: List[Int] = []
  for _step in 0...count
    out = out.push(byte)
  end

  Bytes.from_list(out).unwrap!
end

def main() -> Void
  Test.run([
    Test.test("HOTP: the ten values of RFC 4226 Appendix D") do
      secret = "12345678901234567890".bytes
      expected = ["755224", "287082", "359152", "969429", "338314", "254676", "287922", "162583", "399871", "520489"]

      for counter in 0...10
        try Test.eq(Totp.hotp(secret, counter).unwrap!, expected[counter])
      end

      Test.eq(Totp.hotp(secret, 7, 8).unwrap!, "82162583")
    end,
    Test.test("TOTP SHA-1: the values of RFC 6238 Appendix B, 8 digits") do
      secret = "12345678901234567890".bytes
      times = [59, 1111111109, 1111111111, 1234567890, 2000000000, 20000000000]
      expected = ["94287082", "07081804", "14050471", "89005924", "69279037", "65353130"]

      for i in 0...6
        try Test.eq(Totp.code(secret, times[i] * 1000, Totp.Rules(digits: 8)).unwrap!, expected[i])
      end

      # The leading zero is kept: a code is a string, not the number it names.
      Test.eq(Totp.code(secret, 1111111109 * 1000, Totp.Rules(digits: 8)).unwrap!, "07081804")
    end,
    Test.test("TOTP SHA-256 and SHA-512: the values of RFC 6238 Appendix B") do
      times = [59, 1111111109, 1111111111, 1234567890, 2000000000, 20000000000]
      sha256 = ["46119246", "68084774", "67062674", "91819424", "90698825", "77737706"]
      sha512 = ["90693936", "25091201", "99943326", "93441116", "38618901", "47863826"]
      secret256 = "12345678901234567890123456789012".bytes
      secret512 = "1234567890123456789012345678901234567890123456789012345678901234".bytes

      for i in 0...6
        try Test.eq(
          Totp.code(secret256, times[i] * 1000, Totp.Rules(algorithm: Totp.Algorithm.SHA256, digits: 8)).unwrap!,
          sha256[i],
        )

        try Test.eq(
          Totp.code(secret512, times[i] * 1000, Totp.Rules(algorithm: Totp.Algorithm.SHA512, digits: 8)).unwrap!,
          sha512[i],
        )
      end

      Test.assert(Totp.hotp(secret256, 1, 8, Totp.Algorithm.SHA256).unwrap! == "46119246", "hotp SHA-256")
    end,
    Test.test("HMAC-SHA1 hashes a key longer than the 64-byte block first") do
      # 80 bytes of 0xaa, as in RFC 2202: the key is hashed before padding, the branch the RFC secrets never reach.
      secret = repeated_byte(170, 80)
      try Test.eq(Totp.hotp(secret, 1).unwrap!, "650725")
      Test.eq(Totp.hotp(secret, 1, 8).unwrap!, "56650725")
    end,
    Test.test("the 6-digit code is the truncation of the 8-digit one") do
      secret = "12345678901234567890".bytes
      try Test.eq(Totp.code(secret, 59 * 1000).unwrap!, "287082")
      try Test.eq(Totp.code(secret, 59 * 1000 + 999).unwrap!, "287082")
      Test.eq(Totp.code(secret, 89 * 1000).unwrap!, "359152")
    end,
    Test.test("verify accepts the window and refuses the rest, without erroring on a bad code") do
      secret = "12345678901234567890".bytes
      # Counter 1 runs from 30s to 59s; its code still verifies one step either side.
      try Test.eq(Totp.verify(secret, "287082", 59 * 1000).unwrap!, true)
      try Test.eq(Totp.verify(secret, "287082", 89 * 1000).unwrap!, true)
      try Test.eq(Totp.verify(secret, "287082", 29 * 1000).unwrap!, true)
      try Test.eq(Totp.verify(secret, "287082", 119 * 1000).unwrap!, false)
      try Test.eq(Totp.verify(secret, "287082", 59 * 1000, Totp.Rules(window: 0)).unwrap!, true)
      try Test.eq(Totp.verify(secret, "287082", 89 * 1000, Totp.Rules(window: 0)).unwrap!, false)
      try Test.eq(Totp.verify(secret, "287083", 59 * 1000).unwrap!, false)
      try Test.eq(Totp.verify(secret, "28708a", 59 * 1000).unwrap!, false)
      try Test.eq(Totp.verify(secret, "28708", 59 * 1000).unwrap!, false)
      try Test.eq(Totp.verify(secret, "0287082", 59 * 1000).unwrap!, false)
      try Test.eq(Totp.verify(secret, "", 59 * 1000).unwrap!, false)
      # The window at its cap (MAX_WINDOW = 10): counter 1 verifies until counter 11 inclusive, not beyond.
      try Test.eq(Totp.verify(secret, "287082", 359 * 1000, Totp.Rules(window: 10)).unwrap!, true)
      try Test.eq(Totp.verify(secret, "287082", 389 * 1000, Totp.Rules(window: 10)).unwrap!, false)
      # Over the cap is an argument error at any time — refused, never a trap or an unbounded loop.
      try Test.assert(refused(Totp.verify(secret, "287082", 59 * 1000, Totp.Rules(window: 11))), "window 11")
      try Test.assert(refused(Totp.verify(secret, "287082", 0, Totp.Rules(window: 11))), "window 11 at the epoch")
      try Test.assert(
        refused(Totp.verify(secret, "287082", 59 * 1000, Totp.Rules(window: 9223372036854775807))),
        "window i64 max",
      )

      # The _now calls are a smoke test with the default window, so a step boundary between them cannot flake
      # it; the explicit-time assertions above pin the offsets and the zero window deterministically.
      Test.eq(Totp.verify_now(secret, Totp.code_now(secret).unwrap!).unwrap!, true)
    end,
    Test.test("the secret in text and the provisioning URI") do
      secret = "12345678901234567890".bytes
      try Test.eq(Totp.secret_text(secret), "GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ")
      try Test.eq(Totp.secret_from_text("GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ").unwrap!, secret)
      try Test.eq(Totp.secret_from_text("gezd gnbv gy3t qojq gezd gnbv gy3t qojq").unwrap!, secret)
      try Test.assert(not Totp.secret_from_text("").ok?, "an empty secret")
      try Test.assert(not Totp.secret_from_text("GEZD*").ok?, "a bad character")
      # The 16-byte floor applies to imports too: 15 bytes is refused, 16 is the first accepted length.
      try Test.assert(not Totp.secret_from_text("GEZDGNBVGY3TQOJQGEZDGNBV").ok?, "a 15-byte secret")
      try Test.assert(not Totp.secret_from_text("MY").ok?, "a 1-byte secret")
      try Test.eq(Totp.secret_from_text("GEZDGNBVGY3TQOJQGEZDGNBVGY======").unwrap!, "1234567890123456".bytes)
      try Test.assert(not Totp.secret_from_text("A" * 2097153).ok?, "a text longer than any secret of the most bytes")
      try Test.eq(
        Totp.provisioning_uri(secret, "ana@example.com", "Example").unwrap!,
        "otpauth://totp/Example:ana%40example.com?secret=GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ&issuer=Example&algorithm=SHA1&digits=6&period=30",
      )

      try Test.eq(
        Totp.provisioning_uri(secret, "ana").unwrap!,
        "otpauth://totp/ana?secret=GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ&algorithm=SHA1&digits=6&period=30",
      )

      # The secret parameter drops the Base32 padding, as the Key URI format writes it.
      try Test.eq(
        Totp.provisioning_uri("12345678901234567890123456789012".bytes, "ana").unwrap!,
        "otpauth://totp/ana?secret=GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQGEZA&algorithm=SHA1&digits=6&period=30",
      )

      # A colon inside a component would forge the label's issuer separator.
      try Test.assert(not Totp.provisioning_uri(secret, "team:ana").ok?, "a colon in the account")
      try Test.assert(not Totp.provisioning_uri(secret, "ana", "A:B").ok?, "a colon in the issuer")
      # Without an issuer, '.' and '..' would vanish under URI dot-segment normalization.
      try Test.assert(not Totp.provisioning_uri(secret, ".").ok?, "a dot account")
      try Test.assert(not Totp.provisioning_uri(secret, "..").ok?, "a dot-dot account")
      try Test.assert(Totp.provisioning_uri(secret, "..", "Example").ok?, "a dot-dot account with an issuer")
      Test.assert(not Totp.provisioning_uri(secret, "").ok?, "an account is needed")
    end,
    Test.test("every entry point refuses a short secret and bad rules") do
      secret = "12345678901234567890".bytes
      short = "123456789012345".bytes
      try Test.assert(refused(Totp.hotp(short, 1)), "hotp short secret")
      try Test.assert(refused(Totp.code(short, 59 * 1000)), "code short secret")
      try Test.assert(refused(Totp.code_now(short)), "code_now short secret")
      try Test.assert(refused(Totp.verify(short, "287082", 59 * 1000)), "verify short secret")
      try Test.assert(refused(Totp.verify_now(short, "287082")), "verify_now short secret")
      try Test.assert(refused(Totp.provisioning_uri(short, "ana")), "provisioning_uri short secret")
      try Test.assert(Totp.hotp("1234567890123456".bytes, 1).ok?, "a 16-byte secret codes")

      bad_rules = [
        Totp.Rules(digits: 5),
        Totp.Rules(digits: 9),
        Totp.Rules(period_s: 0),
        Totp.Rules(period_s: -1),
        Totp.Rules(window: -1),
        Totp.Rules(window: 11),
      ]

      for rules in bad_rules
        refused_everywhere = refused(Totp.code(secret, 59 * 1000, rules))
        refused_everywhere = refused_everywhere and refused(Totp.code_now(secret, rules))
        refused_everywhere = refused_everywhere and refused(Totp.verify(secret, "287082", 59 * 1000, rules))
        refused_everywhere = refused_everywhere and refused(Totp.verify_now(secret, "287082", rules))
        refused_everywhere = refused_everywhere and refused(Totp.provisioning_uri(secret, "ana", "", rules))
        try Test.assert(refused_everywhere, "bad rules refused at every entry point")
      end

      Test.assert(Totp.code(secret, 59 * 1000, Totp.Rules(window: Totp.MAX_WINDOW)).ok?, "the cap itself is accepted")
    end,
    Test.test("generated secrets and argument errors") do
      generated = Totp.generate_secret().unwrap!
      try Test.eq(generated.size, 20)
      try Test.eq(Totp.generate_secret(32).unwrap!.size, 32)
      try Test.assert(not Totp.generate_secret(8).ok?, "at least 16 bytes")
      # Default window, as in the verify test above, so a step boundary between the calls cannot flake it.
      try Test.eq(Totp.verify_now(generated, Totp.code_now(generated).unwrap!).unwrap!, true)
      try Test.assert(not Totp.hotp("".bytes, 1).ok?, "a secret under 16 bytes")
      try Test.assert(not Totp.hotp("12345678901234567890".bytes, -1).ok?, "the counter cannot be negative")
      try Test.assert(not Totp.hotp("12345678901234567890".bytes, 1, 5).ok?, "5 digits")
      try Test.assert(not Totp.hotp("12345678901234567890".bytes, 1, 9).ok?, "9 digits")
      try Test.assert(not Totp.code("12345678901234567890".bytes, -1).ok?, "before the epoch")
      try Test.assert(not Totp.code("12345678901234567890".bytes, 0, Totp.Rules(period_s: 0)).ok?, "period 0")
      Test.assert(
        not Totp.verify("12345678901234567890".bytes, "287082", 59 * 1000, Totp.Rules(window: -1)).ok?,
        "window -1",
      )
    end,
  ])
end
