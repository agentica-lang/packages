Feature: Hashing and checking passwords
  `Password.hash` makes a digest `scrypt$N$r$p$salt$key` that carries its cost, and `Password.verify` checks a password
  against it. `fixtures/golden.json` holds fixed known-answer vectors from an independent scrypt implementation (not
  generated during the run).

  Scenario: A digest verifies the password that made it with a fresh salt each time
    When I hash "correct horse battery" twice
    Then the digest starts with "scrypt$65536$8$2$"
    And the digest does not contain "correct horse"
    And the two digests differ
    And both verify "correct horse battery"
    And the password "correct horse batterz" does not verify against the digest

  Scenario Outline: A fixed golden digest verifies, whatever its cost, and a wrong password does not
    Given the golden digest "<vector>"
    Then its password verifies against it
    And "not the password" does not verify against it

    Examples:
      | vector                     |
      | default cost               |
      | other block size and lanes |
      | a longer key               |
      | not ASCII                  |

  Scenario Outline: A digest that is not one of the package is an error and not a verdict
    Then verifying against the digest "<digest>" is an error

    Examples:
      | digest                                                  |
      |                                                         |
      | plain                                                   |
      | bcrypt$65536$8$2$AQIDBAUGB/8=$AAECAwQFBgcICQoLDA0OgA== |
      | scrypt$x$8$2$AQIDBAUGB/8=$AAECAwQFBgcICQoLDA0OgA==     |

  Scenario: A digest that asks for more than 256 MiB of memory is an error
    Given a digest with cost 1048576 and parallelism 2
    Then verifying "any password" against the digest is an error

  Scenario Outline: A new password needs 8 characters and at most 256 bytes
    When I ask what is wrong with <count> copies of "<text>"
    Then the answer <outcome>

    Examples:
      | count | text | outcome                |
      | 7     | é    | mentions "at least 8"  |
      | 8     | x    | is empty               |
      | 128   | é    | is empty               |
      | 129   | é    | mentions "at most 256" |

  Scenario: A password of more than 256 bytes is not hashed, and one against a matching digest is not accepted
    Then hashing 257 copies of "x" is an error
    And verifying 257 copies of "x" against a matching digest is false

  Scenario: Checking nobody does the KDF work, and a password over 256 bytes skips it
    When I measure verify, verify_nobody, and a 257-byte verify
    Then verify_nobody takes at least 25 percent of a verify
    And the 257-byte verify is false in under 10 percent of a verify
