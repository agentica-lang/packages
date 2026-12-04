Feature: The CommonMark spec examples
  fixtures/commonmark.json holds the examples of the CommonMark 0.31.2 spec (CC BY-SA 4.0) for the sections that
  md2html reads, as the spec's spec.json has them, and the list of the examples it skips, each with the reason. Every
  other example must give the HTML of the spec, byte for byte, rendered with no rel and with images on.

  Scenario Outline: The examples of <section> give the HTML of the spec
    When I render the spec examples of "<section>"
    Then every example that is not skipped gives the HTML of the spec
    And <checked> examples were checked

    Examples:
      | section                                  | checked |
      | Tabs                                     | 11      |
      | Backslash escapes                        | 10      |
      | Entity and numeric character references  | 14      |
      | Precedence                               | 1       |
      | Thematic breaks                          | 19      |
      | ATX headings                             | 18      |
      | Setext headings                          | 27      |
      | Indented code blocks                     | 12      |
      | Fenced code blocks                       | 29      |
      | Paragraphs                               | 8       |
      | Blank lines                              | 1       |
      | Block quotes                             | 25      |
      | List items                               | 48      |
      | Lists                                    | 23      |
      | Inlines                                  | 1       |
      | Code spans                               | 21      |
      | Emphasis and strong emphasis             | 123     |
      | Links                                    | 15      |
      | Images                                   | 1       |
      | Autolinks                                | 15      |
      | Hard line breaks                         | 13      |
      | Soft line breaks                         | 2       |
      | Textual content                          | 3       |

  Scenario: The examples skipped for a link to another destination give the HTML of the spec, with those links as text
    When I render the spec examples skipped for a link to another destination
    Then every example that is not skipped gives the HTML of the spec
    And 42 examples were checked

  # md2html-0.3.0.json is what md2html 0.3.0 wrote for each example, with the default options and with the spec's
  # (fixtures/before.agc writes it, and its header says how). A step has too few steps for all of them, so they go by
  # ranges of example numbers.
  Scenario Outline: With bare autolinks off, the spec examples give the HTML of md2html 0.3.0
    When I render the spec examples <first> to <last> with bare autolinks off
    Then every text gives the same HTML
    And <checked> examples were checked

    Examples:
      | first | last | checked |
      | 1     | 100  | 100     |
      | 101   | 200  | 47      |
      | 201   | 300  | 82      |
      | 301   | 400  | 100     |
      | 401   | 500  | 100     |
      | 501   | 550  | 50      |
      | 551   | 600  | 50      |
      | 601   | 700  | 32      |

  Scenario Outline: With bare autolinks on, only the spec examples with a bare address change
    When I render the spec examples <first> to <last> with bare autolinks on
    Then every text gives the same HTML
    And <checked> examples were checked

    Examples:
      | first | last | checked |
      | 1     | 200  | 147     |
      | 201   | 400  | 182     |
      | 401   | 550  | 150     |
      | 551   | 700  | 82      |
