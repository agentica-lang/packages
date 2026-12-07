Feature: Safe output
  The HTML can go in a page as it is: every text is escaped and raw HTML is shown as text, a link is written only to
  http, https and mailto and an image only from http and https (and only with images on), every link has the rel of
  the options, and the nesting of block quotes, list items, emphasis and links stops at a depth limit. The deep texts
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

      text *em* `code` <https://x.y>
      """
    And the class of "h1" is "title"
    And the class of "p" is "x\" onclick=\"y"
    And the class of "h1" is "a>b&c"
    And the class of "em" is "e"
    And the class of "a" is "link"
    And the class of "code" is "c"
    When I render it
    Then the HTML is:
      """
      <h1 class="a&gt;b&amp;c">Title</h1>
      <p class="x&quot; onclick=&quot;y">text <em class="e">em</em> <code class="c">code</code> <a href="https://x.y" rel="nofollow" class="link">https://x.y</a></p>

      """

  Scenario: Entities are read, and what they stand for is escaped again
    Given the Markdown:
      """
      &lt;script&gt; &amp;lt; &#60;b&#62; &#38;lt; &bogus; &#0; &#xD800;
      """
    When I render it
    Then the HTML is:
      """
      <p>&lt;script&gt; &amp;lt; &lt;b&gt; &amp;lt; &amp;bogus; � �</p>

      """

  Scenario: Inline raw HTML is shown as text
    Given the Markdown:
      """
      a <b onclick="x">b</b> <!-- c --> <?php d ?>
      """
    When I render it
    Then the HTML is:
      """
      <p>a &lt;b onclick=&quot;x&quot;&gt;b&lt;/b&gt; &lt;!-- c --&gt; &lt;?php d ?&gt;</p>

      """

  Scenario Outline: A link to a scheme other than http, https and mailto is its text
    Given the Markdown is "<markdown>"
    When I render it
    Then the HTML is "<html>"

    Examples:
      | markdown                                | html                       |
      | [x](javascript:alert(1))                | <p>x</p>                   |
      | [x](JavaScript:alert(1))                | <p>x</p>                   |
      | [x](&#106;avascript:alert(1))           | <p>x</p>                   |
      | [x](java&#x73;cript:alert(1))           | <p>x</p>                   |
      | [x](&#x6A;&#x61;vascript:alert(1))      | <p>x</p>                   |
      | [x](\\\\javascript:alert(1))            | <p>x</p>                   |
      | [x](<javascript:alert(1)>)              | <p>x</p>                   |
      | [x](vbscript:msgbox(1))                 | <p>x</p>                   |
      | [x](data:text/html;base64,PHNjcmlwdD4=) | <p>x</p>                   |
      | [x](/relative/path)                     | <p>x</p>                   |
      | [x]( javascript:alert(1) )              | <p>x</p>                   |
      | <javascript:alert(1)>                   | <p>javascript:alert(1)</p> |
      | <JAVASCRIPT:alert(1)>                   | <p>JAVASCRIPT:alert(1)</p> |
      | [*x*](javascript:alert(1) \\"t\\")      | <p><em>x</em></p>          |
      | [x](//evil.com)                         | <p>x</p>                   |
      | [x](&colon;alert)                       | <p>x</p>                   |
      | [x](javascript&colon;alert(1))          | <p>x</p>                   |
      | [x](javascript&#58;alert(1))            | <p>x</p>                   |
      | [x](java&Tab;script:alert(1))           | <p>x</p>                   |
      | [x](<&Tab;javascript:alert(1)>)         | <p>x</p>                   |

  Scenario: A link is written with its rel, its title and its destination escaped
    Given the Markdown:
      """
      [a](http://x.y "t\" onmouseover=\"z") [b](<http://x.y/"q=1>) <https://e.f/g?h=1&i=2> <me@ex.com> [c](mailto:c@d.e)
      """
    When I render it
    Then the HTML is:
      """
      <p><a href="http://x.y" title="t&quot; onmouseover=&quot;z" rel="nofollow">a</a> <a href="http://x.y/%22q=1" rel="nofollow">b</a> <a href="https://e.f/g?h=1&amp;i=2" rel="nofollow">https://e.f/g?h=1&amp;i=2</a> <a href="mailto:me@ex.com" rel="nofollow">me@ex.com</a> <a href="mailto:c@d.e" rel="nofollow">c</a></p>

      """

  Scenario: A tab before javascript: in a pointy destination is text
    Given the Markdown:
      """
      [x](<	javascript:alert(1)>)
      """
    When I render it
    Then the HTML is "<p>x</p>"

  Scenario Outline: A percent escape and backslashes stay inside an http link, and a mailto address stops at a tag
    Given the Markdown is "<markdown>"
    When I render it
    Then the HTML is "<html>"

    Examples:
      | markdown                     | html |
      | [x](http://a/b%0Ac)          | <p><a href=\\"http://a/b%0Ac\\" rel=\\"nofollow\\">x</a></p> |
      | [x](http:\\\\evil)           | <p><a href=\\"http:%5Cevil\\" rel=\\"nofollow\\">x</a></p> |
      | [x](http:\\\\\\\\\\\\\\\\evil) | <p><a href=\\"http:%5C%5Cevil\\" rel=\\"nofollow\\">x</a></p> |
      | <mailto:a@b.c?x=<script>>    | <p>&lt;<a href=\\"mailto:a@b.c\\" rel=\\"nofollow\\">mailto:a@b.c</a>?x=&lt;script&gt;&gt;</p> |

  Scenario Outline: The rel of the options goes on every link
    Given the Markdown is "[a](https://x.y) <https://x.y>"
    And the rel is "<rel>"
    When I render it
    Then the HTML is "<html>"

    Examples:
      | rel          | html                                                                                                                           |
      | nofollow ugc | <p><a href=\\"https://x.y\\" rel=\\"nofollow ugc\\">a</a> <a href=\\"https://x.y\\" rel=\\"nofollow ugc\\">https://x.y</a></p> |
      |              | <p><a href=\\"https://x.y\\">a</a> <a href=\\"https://x.y\\">https://x.y</a></p>                                               |
      | a\\"b        | <p><a href=\\"https://x.y\\" rel=\\"a&quot;b\\">a</a> <a href=\\"https://x.y\\" rel=\\"a&quot;b\\">https://x.y</a></p>         |

  Scenario: With no options, links have rel nofollow, bare addresses are links and images are their description
    Given the Markdown is "[a](https://x.y) www.a.co ![i](https://x.y/i.png)"
    When I render it with the default options
    Then the HTML is:
      """
      <p><a href="https://x.y" rel="nofollow">a</a> <a href="http://www.a.co" rel="nofollow">www.a.co</a> i</p>

      """

  Scenario: Images are off by default: an image is its description
    Given the Markdown is "![a *cat*](https://x.y/cat.png)"
    When I render it
    Then the HTML is "<p>a <em>cat</em></p>"

  Scenario Outline: With images on, an image is written only from http and https
    Given the Markdown is "<markdown>"
    And images are on
    When I render it
    Then the HTML is "<html>"

    Examples:
      | markdown                                      | html                                                                                       |
      | ![a *cat*](https://x.y/cat.png 'A \\"cat\\"') | <p><img src=\\"https://x.y/cat.png\\" alt=\\"a cat\\" title=\\"A &quot;cat&quot;\\" /></p> |
      | ![x](javascript:alert(1))                     | <p>x</p>                                                                                   |
      | ![x](data:image/png;base64,AAAA)              | <p>x</p>                                                                                   |
      | ![x](mailto:a@b.c)                            | <p>x</p>                                                                                   |
      | ![x](/cat.png)                                | <p>x</p>                                                                                   |
      | ![x\\" onerror=\\"y](http://x.y/a.png)        | <p><img src=\\"http://x.y/a.png\\" alt=\\"x&quot; onerror=&quot;y\\" /></p>                |

  Scenario: An info string with a quote, a tag or an entity is read and escaped in the class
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
      <pre><code class="language-&quot;onclick=x">y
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
      | >·   | 32     | 32    | <blockquote> | 32   | 1000  |
      | >·   | 33     | 32    | <blockquote> | 32   | 1000  |
      | >·   | 1000   | 1000  | <blockquote> | 1000 | 1000  |
      | >    | 20000  | 32    | <blockquote> | 32   | 600   |
      | -·   | 20000  | 32    | <li>         | 32   | 600   |
      | 1.·  | 33     | 32    | <li>         | 32   | 1000  |
      | -·   | 20000  | 1000  | <li>         | 1000 | 600   |

  Scenario Outline: The depth limit is held to 1 to 1000
    Given the Markdown is built from:
      | text | count  |
      | >·   | 1100   |
      | x    | 1      |
    And the depth limit is <limit>
    When the program renders it and counts "<blockquote>"
    Then it counted <tags>

    Examples:
      | limit | tags |
      | 0     | 1    |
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
    When I render a tree of <nested> "<kind>" blocks, each in the one before, around a paragraph
    Then the HTML has <tags> of "<<kind>>"

    Examples:
      | limit | nested | kind       | tags |
      | 32    | 33     | blockquote | 32   |
      | 5000  | 1100   | blockquote | 1000 |
      | 32    | 33     | ul         | 32   |
      | 32    | 33     | ol         | 32   |

  Scenario: A heading level out of 1 to 6 is written as the nearest level
    When I render a heading of level 9 with the text "deep"
    Then the HTML is:
      """
      <h6>deep</h6>

      """

  Scenario Outline: Emphasis and links nest down to the depth limit, and the markers past it are text
    Given the Markdown is built from:
      | text    | count   |
      | <open>  | <count> |
      | x       | 1       |
      | <close> | <count> |
    And the depth limit is 32
    And bare autolinks are off
    When the program renders it and counts "<tag>"
    Then it counted <tags>

    Examples:
      | open | close           | count | tag      | tags |
      | *a·  | ·a*             | 32    | <em>     | 32   |
      | *a·  | ·a*             | 33    | <em>     | 32   |
      | [    | ](http://x.y)   | 33    | <a       | 1    |

  Scenario: A tree of inlines built by hand is written whatever its depth
    Given the depth limit is 32
    When I render a tree of 20000 emphases, each in the one before, around a text
    Then the HTML has 20000 of "<em>"
