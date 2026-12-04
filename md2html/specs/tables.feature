Feature: GFM tables
  A table is a header row, a delimiter row and body rows, as in the "Tables (extension)" section of the GFM spec 0.29
  (CC BY-SA 4.0), whose examples are the first scenarios here. Tables are on by default. An alignment is written as
  the `align` attribute, as the GFM spec does, since a `style` attribute needs a CSP that allows inline styles.

  Scenario: A table has a header row, a delimiter row and body rows (GFM example 198)
    Given the Markdown:
      """
      | foo | bar |
      | --- | --- |
      | baz | bim |
      """
    When I render it
    Then the HTML is:
      """
      <table>
      <thead>
      <tr>
      <th>foo</th>
      <th>bar</th>
      </tr>
      </thead>
      <tbody>
      <tr>
      <td>baz</td>
      <td>bim</td>
      </tr>
      </tbody>
      </table>

      """

  Scenario: The colons of the delimiter row align the columns, and the outer pipes are optional (GFM example 199)
    Given the Markdown:
      """
      | abc | defghi |
      :-: | -----------:
      bar | baz
      """
    When I render it
    Then the HTML is:
      """
      <table>
      <thead>
      <tr>
      <th align="center">abc</th>
      <th align="right">defghi</th>
      </tr>
      </thead>
      <tbody>
      <tr>
      <td align="center">bar</td>
      <td align="right">baz</td>
      </tr>
      </tbody>
      </table>

      """

  Scenario: An escaped pipe is a pipe in the cell, also inside a code span (GFM example 200)
    Given the Markdown:
      """
      | f\|oo  |
      | ------ |
      | b `\|` az |
      | b **\|** im |
      """
    When I render it
    Then the HTML is:
      """
      <table>
      <thead>
      <tr>
      <th>f|oo</th>
      </tr>
      </thead>
      <tbody>
      <tr>
      <td>b <code>|</code> az</td>
      </tr>
      <tr>
      <td>b <strong>|</strong> im</td>
      </tr>
      </tbody>
      </table>

      """

  Scenario: Another block ends the table (GFM example 201)
    Given the Markdown:
      """
      | abc | def |
      | --- | --- |
      | bar | baz |
      > bar
      """
    When I render it
    Then the HTML is:
      """
      <table>
      <thead>
      <tr>
      <th>abc</th>
      <th>def</th>
      </tr>
      </thead>
      <tbody>
      <tr>
      <td>bar</td>
      <td>baz</td>
      </tr>
      </tbody>
      </table>
      <blockquote>
      <p>bar</p>
      </blockquote>

      """

  Scenario: A line with no pipe is a row, and a blank line ends the table (GFM example 202)
    Given the Markdown:
      """
      | abc | def |
      | --- | --- |
      | bar | baz |
      bar

      bar
      """
    When I render it
    Then the HTML is:
      """
      <table>
      <thead>
      <tr>
      <th>abc</th>
      <th>def</th>
      </tr>
      </thead>
      <tbody>
      <tr>
      <td>bar</td>
      <td>baz</td>
      </tr>
      <tr>
      <td>bar</td>
      <td></td>
      </tr>
      </tbody>
      </table>
      <p>bar</p>

      """

  Scenario: A header row with other cells than the delimiter row is a paragraph (GFM example 203)
    Given the Markdown:
      """
      | abc | def |
      | --- |
      | bar |
      """
    When I render it
    Then the HTML is:
      """
      <p>| abc | def |
      | --- |
      | bar |</p>

      """

  Scenario: A short row gets empty cells and a long row loses its extra cells (GFM example 204)
    Given the Markdown:
      """
      | abc | def |
      | --- | --- |
      | bar |
      | bar | baz | boo |
      """
    When I render it
    Then the HTML is:
      """
      <table>
      <thead>
      <tr>
      <th>abc</th>
      <th>def</th>
      </tr>
      </thead>
      <tbody>
      <tr>
      <td>bar</td>
      <td></td>
      </tr>
      <tr>
      <td>bar</td>
      <td>baz</td>
      </tr>
      </tbody>
      </table>

      """

  Scenario: A table with no body rows has no tbody (GFM example 205)
    Given the Markdown:
      """
      | abc | def |
      | --- | --- |
      """
    When I render it
    Then the HTML is:
      """
      <table>
      <thead>
      <tr>
      <th>abc</th>
      <th>def</th>
      </tr>
      </thead>
      </table>

      """

  Scenario: The lines of a paragraph before the header row stay a paragraph
    Given the Markdown:
      """
      text
      | a |
      | - |
      """
    When I render it
    Then the HTML is:
      """
      <p>text</p>
      <table>
      <thead>
      <tr>
      <th>a</th>
      </tr>
      </thead>
      </table>

      """

  Scenario: A line that only continues a block quote lazily ends the table and the quote
    Given the Markdown:
      """
      > | a | b |
      > | - | - |
      | c | d |
      """
    When I render it
    Then the HTML is:
      """
      <blockquote>
      <table>
      <thead>
      <tr>
      <th>a</th>
      <th>b</th>
      </tr>
      </thead>
      </table>
      </blockquote>
      <p>| c | d |</p>

      """

  Scenario: A line of `-` under a paragraph is a setext underline, not a delimiter row
    Given the Markdown:
      """
      |a|
      ---
      """
    When I render it
    Then the HTML is:
      """
      <h2>|a|</h2>

      """

  Scenario: A delimiter row that starts like a list item is a list item
    Given the Markdown:
      """
      a | b
      - | -
      """
    When I render it
    Then the HTML is:
      """
      <p>a | b</p>
      <ul>
      <li>| -</li>
      </ul>

      """

  Scenario: A row with no cell ends the table
    Given the Markdown:
      """
      a|b
      -|-
      |
      """
    When I render it
    Then the HTML is:
      """
      <table>
      <thead>
      <tr>
      <th>a</th>
      <th>b</th>
      </tr>
      </thead>
      </table>
      <p>|</p>

      """

  Scenario: With tables off, a table is a paragraph
    Given the Markdown:
      """
      | a | b |
      | - | - |
      """
    And tables are off
    When I render it
    Then the HTML is:
      """
      <p>| a | b |
      | - | - |</p>

      """

  Scenario: The text of the cells is escaped, and the classes of the options go on the table's elements
    Given the Markdown:
      """
      | <script>x</script> | "q" & [a](javascript:alert(1)) |
      | :- | - |
      | <img src=x onerror=y> | `</td>` |
      """
    And the class of "table" is "t\" onclick=\"x"
    And the class of "th" is "h"
    And the class of "td" is "d"
    When I render it
    Then the HTML is:
      """
      <table class="t&quot; onclick=&quot;x">
      <thead>
      <tr>
      <th align="left" class="h">&lt;script&gt;x&lt;/script&gt;</th>
      <th class="h">&quot;q&quot; &amp; a</th>
      </tr>
      </thead>
      <tbody>
      <tr>
      <td align="left" class="d">&lt;img src=x onerror=y&gt;</td>
      <td class="d"><code>&lt;/td&gt;</code></td>
      </tr>
      </tbody>
      </table>

      """

  Scenario: A table counts toward the depth limit: past it, the rows are a paragraph
    Given the Markdown:
      """
      > | a |
      > | - |
      """
    And the depth limit is 1
    When I render it
    Then the HTML is:
      """
      <blockquote>
      <p>| a |
      | - |</p>
      </blockquote>

      """

  Scenario: A table built by hand is written with a cell for each column at most
    When I render a table built by hand with a short row and a long row
    Then the HTML is:
      """
      <table>
      <thead>
      <tr>
      <th align="left">a</th>
      <th>b</th>
      </tr>
      </thead>
      <tbody>
      <tr>
      <td align="left">c</td>
      </tr>
      <tr>
      <td align="left">d</td>
      <td>e</td>
      </tr>
      </tbody>
      </table>

      """

  Scenario Outline: A table built by hand and nested past the depth limit is left out
    Given the depth limit is 3
    When I render that table nested in <quotes> block quotes
    Then the HTML has <tables> of "<table>"

    Examples:
      | quotes | tables |
      | 2      | 1      |
      | 3      | 0      |

  # tables_peer.json holds random documents with tables and the HTML that markdown-it-py 4.3.0 renders for them
  # (specs/fixtures/tables_peer.py writes it, and its header says what the documents keep to), 20 for each step.
  Scenario Outline: Random documents with tables give the HTML of markdown-it-py
    When I render the documents <first> to <last> of the table peer
    Then every text gives the same HTML
    And 20 examples were checked

    Examples:
      | first | last |
      | 1     | 20   |
      | 21    | 40   |
      | 41    | 60   |
      | 61    | 80   |
      | 81    | 100  |
      | 101   | 120  |
      | 121   | 140  |
      | 141   | 160  |
      | 161   | 180  |
      | 181   | 200  |

  Scenario: A table is parsed into the tree, with a short row padded to the columns
    Given the Markdown:
      """
      | a | *b* |
      | :-: | --: |
      | c |
      """
    When I parse it
    Then the tree is:
      """
      [Block.Table([Align.Center, Align.Right], [[Inline.Text("a")], [Inline.Emphasis([Inline.Text("b")])]], [[[Inline.Text("c")], []]])]
      """
