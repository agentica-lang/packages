Feature: Safe output
  The HTML can go in a page as it is: every text is escaped, raw HTML is shown as text, the nesting of block quotes
  and list items stops at a depth limit, and the work grows in step with the text, whatever it holds.

  Scenario: Raw HTML is shown as text
    Given the Markdown:
      """
      <script>alert(1)</script>

      <img src=x onerror="alert(1)">
      """
    When I render it
    Then the HTML is:
      """
      <p>&lt;script&gt;alert(1)&lt;/script&gt;</p>
      <p>&lt;img src=x onerror=&quot;alert(1)&quot;&gt;</p>

      """

  Scenario: Text in headings, quotes, lists and code is escaped
    Given the Markdown:
      """
      # a <b> & "c"

      > <i>

      - <u>

      ```<x>
      </pre><script>
      ```
      """
    When I render it
    Then the HTML is:
      """
      <h1>a &lt;b&gt; &amp; &quot;c&quot;</h1>
      <blockquote>
      <p>&lt;i&gt;</p>
      </blockquote>
      <ul>
      <li>&lt;u&gt;</li>
      </ul>
      <pre><code class="language-&lt;x&gt;">&lt;/pre&gt;&lt;script&gt;
      </code></pre>

      """

  Scenario: The classes of the options go on their elements, escaped
    Given the Markdown:
      """
      # Title

      text
      """
    And the class of "h1" is "title"
    And the class of "p" is "x\" onclick=\"y"
    When I render it
    Then the HTML is:
      """
      <h1 class="title">Title</h1>
      <p class="x&quot; onclick=&quot;y">text</p>

      """

  Scenario Outline: Nesting stops at the depth limit, and the markers past it are text
    Given the Markdown is <count> copies of "<marker>" and a space
    And the depth limit is <limit>
    When I render it
    Then the HTML has <tags> of "<tag>"
    And the render took fewer than 5 steps for each character

    Examples:
      | marker | count  | limit | tag          | tags |
      | >      | 100000 | 32    | <blockquote> | 32   |
      | >      | 100000 | 3     | <blockquote> | 3    |
      | 1.     | 50000  | 32    | <li>         | 32   |
      | > 1.   | 50000  | 32    | <ol>         | 16   |

  Scenario: The depth limit counts block quotes and list items together
    Given the Markdown:
      """
      > - > - deep
      """
    And the depth limit is 3
    When I render it
    Then the HTML is:
      """
      <blockquote>
      <ul>
      <li>
      <blockquote>
      <p>- deep</p>
      </blockquote>
      </li>
      </ul>
      </blockquote>

      """

  Scenario Outline: The work grows in step with the lines, whatever they hold
    Given the Markdown is <count> lines of "<line>"
    When I render it
    Then the render took fewer than 3000 steps for each line

    Examples:
      | line                      | count |
      | plain text of a paragraph | 100   |
      | plain text of a paragraph | 300   |
      | - an item                 | 100   |
      | - an item                 | 300   |
      | > a quote                 | 100   |
      | > a quote                 | 300   |
      |     indented code         | 100   |
      |     indented code         | 300   |
      | ```                       | 100   |
      | ```                       | 300   |
      |                           | 300   |

  Scenario: A long line takes work in step with its size
    Given the Markdown is 200000 copies of "a"
    When I render it
    Then the render took fewer than 5 steps for each character
