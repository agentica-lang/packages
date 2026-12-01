Feature: Signing and checking JSON Web Tokens
  `Jwt.encode` signs claims under a key and `Jwt.decode` checks a token against a list of keys and the rules. The peer,
  fixtures/jwt_peer.py, is a JWT on Python's standard library that shares nothing with the package: it signs tokens the
  package must read (with any header, so a test can forge one) and checks the tokens the package signs. The secret of
  a key named "k1" is the SHA-512 of "jwt spec k1", on both sides.

  Scenario: The token of RFC 7515 A.1 (the example of RFC 7519 §3.1) verifies with its key until it expires
    Given the HS256 key of RFC 7515 A.1
    And the token of RFC 7515 A.1
    And the rules allow a leeway of 0 seconds
    When I decode it at 1300819379999 ms
    Then it is accepted with the claim "iss" as "joe"
    When I decode it at 1300819380000 ms
    Then it is refused as "jwt.expired"

  Scenario Outline: The peer checks the tokens of the package, and the package reads them back
    Given an "<alg>" key "<kid>"
    When the package signs '{"sub":"ana","exp":2000000000}' with the key "<kid>"
    Then the peer accepts it as "<alg>" with the key "<kid>"
    And the peer refuses it as "<alg>" with the key "other"
    When I decode it at 1700000000000 ms
    Then it is accepted with the claim "sub" as "ana"

    Examples:
      | alg   | kid |
      | HS256 | k1  |
      | HS512 | k2  |
      | HS256 |     |

  Scenario Outline: The package accepts the tokens of the peer
    Given an "<alg>" key "k1"
    When the peer signs the header '<header>' and the claims '{"sub":"ana","exp":2000000000}' with the key "k1"
    And I decode it at 1700000000000 ms
    Then it is accepted with the claim "sub" as "ana"

    Examples:
      | alg   | header                                    |
      | HS256 | {"alg":"HS256","typ":"JWT","kid":"k1"}    |
      | HS512 | {"kid":"k1","alg":"HS512"}                |
      | HS256 | {"alg":"HS256","kid":"k1","typ":"at+jwt"} |
      | HS256 | { "alg" : "HS256", "kid": "k1", "x": {} } |

  Scenario Outline: A forged or broken header is refused before its signature is trusted
    Given an "HS256" key "k1"
    When the peer signs the header '<header>' and the claims '<claims>' with the key "k1"
    And I decode it at 1700000000000 ms
    Then it is refused as "<kind>"

    Examples:
      | header                                           | claims                                 | kind          |
      | {"alg":"none","kid":"k1"}                        | {"exp":2000000000}                     | jwt.algorithm |
      | {"alg":"HS512","kid":"k1"}                       | {"exp":2000000000}                     | jwt.algorithm |
      | {"alg":"hs256","kid":"k1"}                       | {"exp":2000000000}                     | jwt.algorithm |
      | {"kid":"k1"}                                     | {"exp":2000000000}                     | jwt.algorithm |
      | {"alg":"HS256","kid":"k9"}                       | {"exp":2000000000}                     | jwt.key       |
      | {"alg":"HS256","kid":"k1","alg":"HS256"}         | {"exp":2000000000}                     | jwt.malformed |
      | {"alg":"HS256","kid":"k1","crit":["exp"]}        | {"exp":2000000000}                     | jwt.malformed |
      | {"alg":"HS256","kid":7}                          | {"exp":2000000000}                     | jwt.malformed |
      | ["HS256"]                                        | {"exp":2000000000}                     | jwt.malformed |
      | {"alg":"HS256","kid":"k1"}                       | {"exp":2000000000,"exp":1}             | jwt.malformed |
      | {"alg":"HS256","kid":"k1"}                       | [1]                                    | jwt.malformed |
      | {"alg":"HS256","kid":"k1"}                       | {"exp":"2000000000"}                   | jwt.claim     |
      | {"alg":"HS256","kid":"k1"}                       | {"exp":200000000000000000000000000000} | jwt.claim     |

  Scenario Outline: A token changed after it was signed is refused
    Given an "HS256" key "k1"
    When the package signs '{"sub":"ana","exp":2000000000}' with the key "k1"
    And the token is changed: <change>
    And I decode it at 1700000000000 ms
    Then it is refused as "<kind>"

    Examples:
      | change                         | kind          |
      | a new first signature letter   | jwt.signature |
      | another payload                | jwt.signature |
      | an empty signature             | jwt.signature |
      | a spare bit set in the signature | jwt.malformed |
      | padding on the signature       | jwt.malformed |
      | padding on the header          | jwt.malformed |
      | a standard base64 header       | jwt.malformed |
      | no signature part              | jwt.malformed |
      | a fourth part                  | jwt.malformed |
      | a space at the end             | jwt.malformed |

  Scenario: With two keys, the kid picks one, so the old key still verifies during a rotation
    Given an "HS256" key "old"
    And an "HS512" key "new"
    When the package signs '{"sub":"ana","exp":2000000000}' with the key "old"
    And I decode it at 1700000000000 ms
    Then it is accepted with the claim "sub" as "ana"
    When the package signs '{"sub":"bob","exp":2000000000}' with the key "new"
    And I decode it at 1700000000000 ms
    Then it is accepted with the claim "sub" as "bob"
    When the peer signs the header '{"alg":"HS256"}' and the claims '{"exp":2000000000}' with the key "old"
    And I decode it at 1700000000000 ms
    Then it is refused as "jwt.key"

  Scenario: A token with no kid takes the key with no kid
    Given an "HS256" key ""
    When the peer signs the header '{"alg":"HS256"}' and the claims '{"sub":"ana","exp":2000000000}' with the key ""
    And I decode it at 1700000000000 ms
    Then it is accepted with the claim "sub" as "ana"

  Scenario: A token with no kid is refused by a key that has one
    Given an "HS256" key "k1"
    When the peer signs the header '{"alg":"HS256"}' and the claims '{"sub":"ana","exp":2000000000}' with the key "k1"
    And I decode it at 1700000000000 ms
    Then it is refused as "jwt.key"

  Scenario: Two keys with the same kid are refused rather than tried in turn
    Given an "HS256" key "k1"
    And an "HS512" key "k1"
    When the peer signs the header '{"alg":"HS256","kid":"k1"}' and the claims '{"exp":2000000000}' with the key "k1"
    And I decode it at 1700000000000 ms
    Then it is refused as "jwt.key"

  Scenario Outline: The times of a token are checked with a leeway of 30 seconds
    Given an "HS256" key "k1"
    When the package signs '<claims>' with the key "k1"
    And I decode it at <now> ms
    Then the outcome is "<outcome>"

    Examples:
      | claims                  | now     | outcome           |
      | {"exp":1000}            | 1029999 | accepted          |
      | {"exp":1000}            | 1030000 | jwt.expired       |
      | {"exp":1000.5}          | 1030499 | accepted          |
      | {"exp":1000.5}          | 1030500 | jwt.expired       |
      | {"nbf":2000,"exp":5000} | 1969999 | jwt.not_yet_valid |
      | {"nbf":2000,"exp":5000} | 1970000 | accepted          |
      | {"iat":2000,"exp":5000} | 1969999 | jwt.not_yet_valid |
      | {"iat":2000,"exp":5000} | 1970000 | accepted          |
      | {"sub":"ana"}           | 1000    | jwt.claim         |
      | {"nbf":"soon","exp":5000} | 1000  | jwt.claim         |

  Scenario: The rules may let a token without exp through
    Given an "HS256" key "k1"
    And the rules do not require exp
    When the package signs '{"sub":"ana"}' with the key "k1"
    And I decode it at 1000 ms
    Then it is accepted with the claim "sub" as "ana"

  Scenario Outline: The issuer and the audience must be the ones the rules name
    Given an "HS256" key "k1"
    And the rules want the issuer "https://auth.test"
    And the rules want the audience "https://api.test/mcp"
    When the package signs '<claims>' with the key "k1"
    And I decode it at 1000 ms
    Then the outcome is "<outcome>"

    Examples:
      | claims                                                                   | outcome   |
      | {"iss":"https://auth.test","aud":"https://api.test/mcp","exp":5000}     | accepted  |
      | {"iss":"https://auth.test","aud":["a","https://api.test/mcp"],"exp":5000} | accepted  |
      | {"iss":"https://auth.test","aud":"https://other.test/mcp","exp":5000}    | jwt.claim |
      | {"iss":"https://auth.test","aud":[7],"exp":5000}                         | jwt.claim |
      | {"iss":"https://auth.test","exp":5000}                                   | jwt.claim |
      | {"iss":"https://auth.test/","aud":"https://api.test/mcp","exp":5000}    | jwt.claim |
      | {"aud":"https://api.test/mcp","exp":5000}                               | jwt.claim |

  Scenario: A token with an aud is refused when the rules name no audience (RFC 7519 §4.1.3)
    Given an "HS256" key "k1"
    When the package signs '{"aud":"https://other.test","exp":5000}' with the key "k1"
    And I decode it at 1000 ms
    Then it is refused as "jwt.claim"

  Scenario Outline: The header typ must be the one the rules name, without case and with an optional application/
    Given an "HS256" key "k1"
    And the rules want the typ "at+jwt"
    When the package signs '{"exp":5000}' with the key "k1" and typ "<typ>"
    And I decode it at 1000 ms
    Then the outcome is "<outcome>"

    Examples:
      | typ                | outcome   |
      | at+jwt             | accepted  |
      | application/AT+JWT | accepted  |
      | JWT                | jwt.claim |
      |                    | jwt.claim |

  Scenario: application/ is left out of a typ only when the rest has no other slash (RFC 7515 §4.1.9)
    Given an "HS256" key "k1"
    And the rules want the typ "x/at+jwt"
    When the package signs '{"exp":5000}' with the key "k1" and typ "application/x/at+jwt"
    And I decode it at 1000 ms
    Then it is refused as "jwt.claim"

  Scenario: A forged token with the wrong typ is refused for its signature, so jwt.claim means an authentic token
    Given an "HS256" key "k1"
    And the rules want the typ "at+jwt"
    When the package signs '{"exp":5000}' with the key "k1" and typ "JWT"
    And the token is changed: a new first signature letter
    And I decode it at 1000 ms
    Then it is refused as "jwt.signature"

  Scenario: A token over max_bytes is refused before any other work, and one under it is read
    Given an "HS256" key "k1"
    When the package signs claims with 9000 bytes of padding with the key "k1"
    And I decode it at 1000 ms
    Then it is refused as "jwt.malformed"
    Given the rules allow at most 20000 bytes
    When I decode it at 1000 ms
    Then it is accepted with the claim "sub" as "ana"

  Scenario Outline: A secret shorter than the hash is refused
    Then a "<alg>" key of <size> bytes is "<outcome>"

    Examples:
      | alg   | size | outcome  |
      | HS256 | 31   | refused  |
      | HS256 | 32   | accepted |
      | HS512 | 63   | refused  |
      | HS512 | 64   | accepted |
