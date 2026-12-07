Feature: The work grows in step with the text
  Each line is read once, and the work of a line is bound by its characters, however deep the text nests and whatever
  it holds; inside a paragraph, unclosed emphasis, brackets, backticks, angle brackets and entities never make the
  parser read the text again, so a hostile text cannot make the parser or the writer slow. The program fixtures/measure.agc renders the
  texts and counts the steps (`System.Profile.steps`), as a step has too few steps for them. In a table, `·` stands
  for a space and `¶` for a line break.

  Scenario Outline: Three times the lines take less than 3.5 times the work
    Given the Markdown is built from:
      | text   | count   |
      | <head> | 1       |
      | <line> | <count> |
    And the depth limit is <limit>
    When the program renders it, and again with each count three times larger
    Then the larger text took less than 3.5 times the steps

    Examples:
      | head                         | line                       | count | limit |
      |                              | plain·text·of·a·paragraph¶ | 1000  | 32    |
      |                              | a¶¶                        | 1000  | 32    |
      |                              | Title¶===¶                 | 1000  | 32    |
      |                              | -·an·item¶                 | 1000  | 32    |
      |                              | >·a·quote¶                 | 1000  | 32    |
      |                              | ····indented·code¶         | 1000  | 32    |
      | ```¶                         | code·line¶                 | 1000  | 32    |
      |                              | -·a¶¶                      | 500   | 32    |
      | >·a¶                         | lazy·line¶                 | 1000  | 32    |
      | >·>·>·>·x¶                   | >·>·>·>·x¶                 | 1000  | 1000  |
      | \|·a·\|·b·\|¶\|·-·\|·:-:·\|¶ | \|·*c*·\|·`d`·\|¶          | 1000  | 32    |

  Scenario: The rows of a long table are its cells
    Given the Markdown is built from:
      | text                         | count |
      | \|·a·\|·b·\|¶\|·-·\|·:-:·\|¶ | 1     |
      | \|·*c*·\|·`d`·\|¶            | 2000  |
    And the depth limit is 32
    When the program renders it and counts "<td"
    Then it counted 4000
    And it took fewer than 3000 steps for each character

  # A short row of a table gets empty cells while the text's fill lasts: 16 cells for each of its characters, so a wide
  # header over many rows of one cell cannot make the output grow with the product of the two. Here the text has
  # 5,204 characters, so a fill of 83,264 cells: 278 rows get their 299 empty cells, and the other rows keep their one
  # cell (600,000 cells with no bound). An empty cell costs some 120 steps, and a cell of one character about as much
  # as a paragraph of one character.
  Scenario: The empty cells of short table rows stay within 16 for each character of the text
    Given the Markdown is built from:
      | text | count |
      | \|a  | 300   |
      | \|¶  | 1     |
      | \|-  | 300   |
      | \|¶  | 1     |
      | x¶   | 2000  |
    And the depth limit is 32
    When the program renders it and counts "<td>"
    Then it counted 85122
    And it took fewer than 5000 steps for each character

  # These bounds are the inline tokenizer's: the text of a paragraph goes through grammy, which takes some 350 steps
  # for each character of plain text and up to some 1400 for a character that is a token of its own. The blocks alone
  # take far fewer.
  Scenario Outline: Long and deep texts take a bounded work for each character
    Given the Markdown is built from:
      | text    | count    |
      | <one>   | <ones>   |
      | <two>   | <twos>   |
      | <three> | <threes> |
      | x       | 1        |
    And the depth limit is <limit>
    When the program renders it and counts "<li>"
    Then it took fewer than <steps> steps for each character

    Examples:
      | one       | ones  | two | twos  | three | threes | limit | steps |
      | -·        | 32    | x¶  | 1     | ·     | 20000  | 32    | 100   |
      | é         | 20000 |     | 0     |       | 0      | 32    | 1000  |
      | ····code¶ | 1     | ¶   | 20000 |       | 0      | 32    | 400   |
      | -·        | 1000  | x¶  | 1     | ¶     | 20000  | 1000  | 500   |

  # Each text starts with `a ` so that a run such as `***` or a line of backticks is read inside a paragraph, not as a
  # thematic break or a fence.
  Scenario Outline: Three times the unclosed inline markers take less than 3.5 times the work
    Given the Markdown is built from:
      | text   | count   |
      | a·     | 1       |
      | <text> | <count> |
    And the depth limit is 32
    When the program renders it, and again with each count three times larger
    Then the larger text took less than 3.5 times the steps

    Examples:
      | text    | count |
      | *       | 10000 |
      | *a·     | 2500  |
      | a*·     | 2500  |
      | _a·     | 2500  |
      | *a_·    | 2500  |
      | [       | 5000  |
      | ]       | 5000  |
      | ![      | 2500  |
      | [a](b   | 1500  |
      | [a](<b  | 1500  |
      | [a](b·" | 1500  |
      | `       | 10000 |
      | <a      | 2500  |
      | &       | 5000  |
      | &#      | 2500  |
      | \\      | 5000  |

  Scenario Outline: 20,000 unclosed inline markers take a bounded work for each character
    Given the Markdown is built from:
      | text   | count |
      | a·     | 1     |
      | <text> | 20000 |
    And the depth limit is 32
    When the program renders it and counts "<p>"
    Then it took fewer than <steps> steps for each character

    Examples:
      | text | steps |
      | *    | 400   |
      | [    | 2000  |
      | `    | 400   |

  Scenario Outline: Three times the markers inside a deep text take less than 3.5 times the work
    Given the Markdown is built from:
      | text   | count   |
      | <head> | <heads> |
      | <body> | <count> |
    And the depth limit is 32
    When the program renders it, and again with each count three times larger
    Then the larger text took less than 3.5 times the steps

    Examples:
      | head                                                               | heads | body                                                               | count |
      |                                                                    | 0     | >·>·>·>·>·>·>·>·>·>·>·>·>·>·>·>·>·>·>·>·>·>·>·>·>·>·>·>·>·>·>·>·x¶ | 150   |
      |                                                                    | 0     | -·-·-·-·-·-·-·-·-·-·-·-·-·-·-·-·-·-·-·-·-·-·-·-·-·-·-·-·-·-·-·-·x¶ | 150   |
      | >·>·>·>·>·>·>·>·>·>·>·>·>·>·>·>·>·>·>·>·>·>·>·>·>·>·>·>·>·>·>·>·a· | 1     | *                                                                  | 10000 |
      | >·>·>·>·>·>·>·>·>·>·>·>·>·>·>·>·>·>·>·>·>·>·>·>·>·>·>·>·>·>·>·>·a· | 1     | [                                                                  | 5000  |

  Scenario Outline: Three times the links, emphasis and code spans take less than 3.5 times the work
    Given the Markdown is built from:
      | text    | count    | rise   |
      | <one>   | <ones>   | 0      |
      | <two>   | <twos>   | <rise> |
      | <three> | <threes> | 0      |
    And the depth limit is 32
    When the program renders it, and again with each count three times larger
    Then the larger text took less than 3.5 times the steps

    Examples:
      | one       | ones | two                                                                           | twos  | rise | three                | threes |
      |           | 0    | [a](b)·                                                                       | 1500  | 0    |                      | 0      |
      |           | 0    | [a](((((                                                                      | 1500  | 0    |                      | 0      |
      | [a](      | 1    | (                                                                             | 10000 | 0    |                      | 0      |
      |           | 0    | *[a](b)*·                                                                     | 1500  | 0    |                      | 0      |
      |           | 0    | **a*·                                                                         | 2500  | 0    |                      | 0      |
      |           | 0    | *a**·                                                                         | 2500  | 0    |                      | 0      |
      |           | 0    | `                                                                             | 1     | 200  |                      | 0      |
      |           | 0    | [                                                                             | 5000  | 0    | ](x)                 | 1      |
      |           | 0    | [a](b·"[a](b·'                                                                | 1000  | 0    |                      | 0      |
      |           | 0    | https://example.com/x(y)))·www.bad_label.example·a.b_c@local·dev@example.com· | 600   | 0    |                      | 0      |
      | www.      | 1    | a_www.                                                                        | 2500  | 0    | bad_.example·x@local | 1      |
      | <a·b="·   | 1    | <a·c='www.a.co·                                                               | 1000  | 0    |                      | 0      |
      | www.a.co· | 1    | <!--·<?·<![CDATA[·<!X·</a·                                                    | 1000  | 0    |                      | 0      |
      |           | 0    | a@                                                                            | 5000  | 0    |                      | 0      |
      |           | 0    | a.                                                                            | 10000 | 0    | @x                   | 1      |
      |           | 0    | xmpp:a@b.co/a@b.co/                                                           | 1000  | 0    |                      | 0      |
      |           | 0    | https://a.co`b`·www.a.co[b](c)·www.a.co*b*·                                   | 500   | 0    |                      | 0      |
