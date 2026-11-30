Feature: Safe output
  The HTML can go in a page as it is: every text is escaped and raw HTML is shown as text, and the nesting of block
  quotes and list items stops at a depth limit, both when a text is read and when a tree is written. The deep texts
  are rendered by the program fixtures/measure.agc, as a step has too few steps for them. In a table, `·` stands for
  a space and `¶` for a line break.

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
    And the class of "h1" is "a>b&c"
    When I render it
    Then the HTML is:
      """
      <h1 class="a&gt;b&amp;c">Title</h1>
      <p class="x&quot; onclick=&quot;y">text</p>

      """

  Scenario: Entities and escaped entities stay text
    Given the Markdown:
      """
      &lt;script&gt; &amp;lt; &#60;b&#62;
      """
    When I render it
    Then the HTML is:
      """
      <p>&amp;lt;script&amp;gt; &amp;amp;lt; &amp;#60;b&amp;#62;</p>

      """

  Scenario: An info string with a quote, a tag or an entity is escaped in the class
    Given the Markdown:
      """
      ```a"b<i>
      x
      ```

      ~~~&quot;onclick=x
      y
      ~~~
      """
    When I render it
    Then the HTML is:
      """
      <pre><code class="language-a&quot;b&lt;i&gt;">x
      </code></pre>
      <pre><code class="language-&amp;quot;onclick=x">y
      </code></pre>

      """

  Scenario Outline: Nesting stops at the depth limit, and the markers past it are text
    Given the Markdown is built from:
      | text   | count   |
      | <text> | <count> |
      | x      | 1       |
    And the depth limit is <limit>
    When the program renders it and counts "<tag>"
    Then it counted <tags>
    And it took fewer than <steps> steps for each character

    Examples:
      | text | count  | limit | tag          | tags | steps |
      | >    | 100000 | 32    | <blockquote> | 32   | 10    |
      | >    | 100000 | 3     | <blockquote> | 3    | 10    |
      | >·   | 1000   | 1000  | <blockquote> | 1000 | 1000  |
      | -·   | 1000   | 1000  | <li>         | 1000 | 1000  |
      | -·   | 100000 | 32    | <li>         | 32   | 10    |
      | -·   | 100000 | 1000  | <li>         | 1000 | 10    |
      | 1.·  | 50000  | 32    | <li>         | 32   | 10    |
      | >·1.· | 50000 | 32    | <ol>         | 16   | 10    |

  Scenario Outline: The depth limit is held to 1 to 1000
    Given the Markdown is built from:
      | text | count  |
      | >·   | 2000   |
      | x    | 1      |
    And the depth limit is <limit>
    When the program renders it and counts "<blockquote>"
    Then it counted <tags>

    Examples:
      | limit | tags |
      | 0     | 1    |
      | -5    | 1    |
      | 5000  | 1000 |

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

  Scenario Outline: A tree built by hand is written down to the depth limit
    Given the depth limit is <limit>
    When I render a tree of 5000 block quotes, each in the one before, around a paragraph
    Then the HTML has <tags> of "<blockquote>"

    Examples:
      | limit | tags |
      | 32    | 32   |
      | 1000  | 1000 |

  Scenario: A heading level out of 1 to 6 is written as the nearest level
    When I render a heading of level 9 with the text "deep"
    Then the HTML is:
      """
      <h6>deep</h6>

      """
