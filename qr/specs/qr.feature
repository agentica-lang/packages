Feature: QR codes
  `Qr.encode` gives the squares of the smallest code that holds a text, and `Qr.svg` draws them. The capacities of the
  large versions, too costly for the step budget of a scenario, are in `test/matrix_test.agc`. The matrices of
  `specs/fixtures/` were recorded once from libqrencode 4.1.1, an independent encoder, with `qrencode -8 -l M -m 0`.

  Scenario Outline: The smallest version that holds the data is taken
    When I encode <bytes> bytes at level "<level>"
    Then the code has version <version> and <size> squares on each side

    Examples:
      | level | bytes | version | size |
      | L     | 0     | 1       | 21   |
      | L     | 17    | 1       | 21   |
      | L     | 18    | 2       | 25   |
      | M     | 14    | 1       | 21   |
      | M     | 15    | 2       | 25   |
      | Q     | 12    | 2       | 25   |
      | H     | 7     | 1       | 21   |
      | H     | 8     | 2       | 25   |
      | M     | 180   | 9       | 53   |
      | M     | 181   | 10      | 57   |
      | M     | 213   | 10      | 57   |
      | M     | 214   | 11      | 61   |

  Scenario Outline: One byte more than version 40 holds is an error
    Then encoding <bytes> bytes at level "<level>" is a "qr.too_long" error that names <most>

    Examples:
      | level | bytes | most |
      | L     | 2954  | 2953 |
      | M     | 2332  | 2331 |
      | Q     | 1664  | 1663 |
      | H     | 1274  | 1273 |

  Scenario Outline: The squares are those of an independent encoder
    When I encode the text "<text>"
    Then the squares are those of the file "<file>"

    Examples:
      | text                                                                                                                             | file                       |
      | otpauth://totp/Example:ana%40example.com?secret=GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ&issuer=Example&algorithm=SHA1&digits=6&period=30 | specs/fixtures/otpauth.txt |
      | Ünïcode: ñandú, 漢字, €                                                                                                          | specs/fixtures/utf8.txt    |

  Scenario: A text is its UTF-8 bytes, at level M unless another is asked for
    When I encode the text "ñandú €"
    Then the code is the one of its 11 UTF-8 bytes at level M

  Scenario: The level asked of `encode` is the one of the code
    When I encode the text "HELLO WORLD" at level "H"
    Then the code is of level H and version 2

  Scenario Outline: The SVG draws the squares of the code on a light field, inside the quiet border
    When I encode the text "<text>"
    And I draw it with a border of <border>
    Then the picture is <side> units on each side
    And the dark units of the path are the dark squares, moved by <border>
    And the picture has no script, style or outside reference
    And no inherited style can widen, cap or dash the strokes, or outline the field

    Examples:
      | text        | border | side |
      | HELLO WORLD | 4      | 29   |
      | HELLO WORLD | 0      | 21   |
      | a longer text, long enough for a version with alignment patterns in it | 2 | 41 |

  Scenario: The SVG is an image, named by the title when one is given, which is escaped
    When I encode the text "HELLO WORLD"
    Then the picture without a title is an image with no name
    And the picture titled "Ana's <key> & more" is an image named "Ana&#39;s &lt;key&gt; &amp; more"

  Scenario: The quiet border is 4 squares unless another is asked for
    When I encode the text "HELLO WORLD"
    Then the picture drawn without a border argument is the one with a border of 4

  Scenario Outline: A border outside 0 to 1000 is an argument error
    Then drawing with a border of <border> is an argument error

    Examples:
      | border |
      | -1     |
      | 1001   |
