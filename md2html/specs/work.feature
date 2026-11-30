Feature: The work grows in step with the text
  Each line is read once, and the work of a line is bound by its characters, however deep the text nests and whatever
  it holds, so a hostile text cannot make the parser or the writer slow. The program fixtures/measure.agc renders the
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
      | head      | line                        | count | limit |
      |           | plain·text·of·a·paragraph¶ | 2000  | 32    |
      |           | -·an·item¶                  | 2000  | 32    |
      |           | 1.·an·item¶                 | 2000  | 32    |
      |           | >·a·quote¶                  | 2000  | 32    |
      |           | ····indented·code¶          | 2000  | 32    |
      | ```¶     | code·line¶                  | 2000  | 32    |
      |           | Title¶===¶                 | 1000  | 32    |
      |           | -·a¶¶                       | 1000  | 32    |
      | >·a¶     | lazy·line¶                  | 2000  | 32    |
      |           | ¶                           | 2000  | 32    |
      | >·>·>·>·x¶ | >·>·>·>·x¶                | 2000  | 1000  |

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
      | one          | ones   | two  | twos | three | threes | limit | steps |
      | -·           | 100000 |      | 0    |       | 0      | 32    | 10    |
      | -·           | 100000 |      | 0    |       | 0      | 1000  | 10    |
      | -·           | 32     | x¶  | 1    | ·     | 100000 | 32    | 100   |
      | >·>·>·>·x¶  | 20000  |      | 0    |       | 0      | 32    | 250   |
      | >·>·>·>·x¶  | 20000  |      | 0    |       | 0      | 1000  | 250   |
      | é            | 100000 |      | 0    |       | 0      | 32    | 5     |
      | ····code¶   | 1      | ¶   | 100000 |     | 0      | 32    | 400   |
      | -·           | 1000   | x¶  | 1    | ¶    | 100000 | 1000  | 400   |
