Feature: GFM bare autolinks
  The examples come from GFM 0.29-gfm, section 6.9 (CC BY-SA 4.0).
  The package's scheme allow-list leaves XMPP as text.

  Scenario Outline: GFM example <example>
    Given the Markdown is "<markdown>"
    And the rel is ""
    When I render it
    Then the HTML is "<html>"

    Examples:
      | example | markdown | html |
      | 622 | www.commonmark.org | <p><a href=\\"http://www.commonmark.org\\">www.commonmark.org</a></p> |
      | 623 | Visit www.commonmark.org/help for more information. | <p>Visit <a href=\\"http://www.commonmark.org/help\\">www.commonmark.org/help</a> for more information.</p> |
      | 624 | Visit www.commonmark.org. | <p>Visit <a href=\\"http://www.commonmark.org\\">www.commonmark.org</a>.</p> |
      | 624 | Visit www.commonmark.org/a.b. | <p>Visit <a href=\\"http://www.commonmark.org/a.b\\">www.commonmark.org/a.b</a>.</p> |
      | 625 | www.google.com/search?q=Markup+(business) | <p><a href=\\"http://www.google.com/search?q=Markup+(business)\\">www.google.com/search?q=Markup+(business)</a></p> |
      | 625 | www.google.com/search?q=Markup+(business))) | <p><a href=\\"http://www.google.com/search?q=Markup+(business)\\">www.google.com/search?q=Markup+(business)</a>))</p> |
      | 625 | (www.google.com/search?q=Markup+(business)) | <p>(<a href=\\"http://www.google.com/search?q=Markup+(business)\\">www.google.com/search?q=Markup+(business)</a>)</p> |
      | 625 | (www.google.com/search?q=Markup+(business) | <p>(<a href=\\"http://www.google.com/search?q=Markup+(business)\\">www.google.com/search?q=Markup+(business)</a></p> |
      | 626 | www.google.com/search?q=(business))+ok | <p><a href=\\"http://www.google.com/search?q=(business))+ok\\">www.google.com/search?q=(business))+ok</a></p> |
      | 627 | www.google.com/search?q=commonmark&hl=en | <p><a href=\\"http://www.google.com/search?q=commonmark&amp;hl=en\\">www.google.com/search?q=commonmark&amp;hl=en</a></p> |
      | 627 | www.google.com/search?q=commonmark&hl; | <p><a href=\\"http://www.google.com/search?q=commonmark\\">www.google.com/search?q=commonmark</a>&amp;hl;</p> |
      | 628 | www.commonmark.org/he<lp | <p><a href=\\"http://www.commonmark.org/he\\">www.commonmark.org/he</a>&lt;lp</p> |
      | 629 | http://commonmark.org | <p><a href=\\"http://commonmark.org\\">http://commonmark.org</a></p> |
      | 629 | (Visit https://encrypted.google.com/search?q=Markup+(business)) | <p>(Visit <a href=\\"https://encrypted.google.com/search?q=Markup+(business)\\">https://encrypted.google.com/search?q=Markup+(business)</a>)</p> |
      | 630 | foo@bar.baz | <p><a href=\\"mailto:foo@bar.baz\\">foo@bar.baz</a></p> |
      | 631 | hello@mail+xyz.example isn't valid, but hello+xyz@mail.example is. | <p>hello@mail+xyz.example isn't valid, but <a href=\\"mailto:hello+xyz@mail.example\\">hello+xyz@mail.example</a> is.</p> |
      | 632 | a.b-c_d@a.b | <p><a href=\\"mailto:a.b-c_d@a.b\\">a.b-c_d@a.b</a></p> |
      | 632 | a.b-c_d@a.b. | <p><a href=\\"mailto:a.b-c_d@a.b\\">a.b-c_d@a.b</a>.</p> |
      | 632 | a.b-c_d@a.b- | <p>a.b-c_d@a.b-</p> |
      | 632 | a.b-c_d@a.b_ | <p>a.b-c_d@a.b_</p> |
      | 633 | mailto:foo@bar.baz | <p><a href=\\"mailto:foo@bar.baz\\">mailto:foo@bar.baz</a></p> |
      | 633 | mailto:a.b-c_d@a.b | <p><a href=\\"mailto:a.b-c_d@a.b\\">mailto:a.b-c_d@a.b</a></p> |
      | 633 | mailto:a.b-c_d@a.b. | <p><a href=\\"mailto:a.b-c_d@a.b\\">mailto:a.b-c_d@a.b</a>.</p> |
      | 633 | mailto:a.b-c_d@a.b/ | <p><a href=\\"mailto:a.b-c_d@a.b\\">mailto:a.b-c_d@a.b</a>/</p> |
      | 633 | mailto:a.b-c_d@a.b- | <p>mailto:a.b-c_d@a.b-</p> |
      | 633 | mailto:a.b-c_d@a.b_ | <p>mailto:a.b-c_d@a.b_</p> |
      | 633 | xmpp:foo@bar.baz | <p>xmpp:foo@bar.baz</p> |
      | 633 | xmpp:foo@bar.baz. | <p>xmpp:foo@bar.baz.</p> |
      | 634 | xmpp:foo@bar.baz/txt | <p>xmpp:foo@bar.baz/txt</p> |
      | 634 | xmpp:foo@bar.baz/txt@bin | <p>xmpp:foo@bar.baz/txt@bin</p> |
      | 634 | xmpp:foo@bar.baz/txt@bin.com | <p>xmpp:foo@bar.baz/txt@bin.com</p> |
      | 635 | xmpp:foo@bar.baz/txt/bin | <p>xmpp:foo@bar.baz/txt/bin</p> |

  Scenario: Bare links reuse rel and escaping
    Given the Markdown:
      """
      https://example.com/a"b?c=1&d=é&v2;,!? https://example.com/&amp; https://example.com/a;b
      """
    And the rel is "nofollow ugc"
    When I render it
    Then the HTML is:
      """
      <p><a href="https://example.com/a%22b?c=1&amp;d=%C3%A9" rel="nofollow ugc">https://example.com/a&quot;b?c=1&amp;d=é</a>&amp;v2;,!? <a href="https://example.com/&amp;" rel="nofollow ugc">https://example.com/&amp;</a> <a href="https://example.com/a;b" rel="nofollow ugc">https://example.com/a;b</a></p>

      """

  Scenario: Bare links respect Markdown syntax
    Given the Markdown:
      """
      `https://example.com` [www.example.com](https://example.org) [**dev@ex.am**](https://example.org) <https://example.net> **https://example.com/x_y**
      """
    When I render it
    Then the HTML is:
      """
      <p><code>https://example.com</code> <a href="https://example.org" rel="nofollow">www.example.com</a> <a href="https://example.org" rel="nofollow"><strong>dev@ex.am</strong></a> <a href="https://example.net" rel="nofollow">https://example.net</a> <strong><a href="https://example.com/x_y" rel="nofollow">https://example.com/x_y</a></strong></p>

      """

  Scenario: Domain and start delimiters limit detection
    Given the Markdown:
      """
      awww.example.com =https://example.com https://bad_label.example https://ok_label.example.com/ ftp://example.com xmpp:foo_bar@example.com foo@localhost https://example.com_ _dev@example.com
      """
    And the rel is ""
    When I render it
    Then the HTML is:
      """
      <p>awww.example.com =https://example.com https://bad_label.example <a href="https://ok_label.example.com/">https://ok_label.example.com/</a> ftp://example.com xmpp:foo_bar@example.com foo@localhost <a href="https://example.com">https://example.com</a>_ <a href="mailto:_dev@example.com">_dev@example.com</a></p>

      """

  Scenario: Disabling bare autolinks keeps angle autolinks
    Given the Markdown:
      """
      www.example.com https://example.com dev@example.com <https://example.org>
      """
    And bare autolinks are off
    When I render it
    Then the HTML is:
      """
      <p>www.example.com https://example.com dev@example.com <a href="https://example.org" rel="nofollow">https://example.org</a></p>

      """

  Scenario Outline: No bare link is read inside raw HTML, which stays text
    Given the Markdown is "<markdown>"
    And the rel is ""
    When I render it
    Then the HTML is "<html>"

    Examples:
      | markdown | html |
      | <span title=\\"see https://example.com here\\"> | <p>&lt;span title=&quot;see https://example.com here&quot;&gt;</p> |
      | <a href='x dev@example.com' data-x=www.example.com/> | <p>&lt;a href='x dev@example.com' data-x=www.example.com/&gt;</p> |
      | <span title=\\"*see* https://example.com\\"> www.example.com | <p>&lt;span title=&quot;<em>see</em> https://example.com&quot;&gt; <a href=\\"http://www.example.com\\">www.example.com</a></p> |
      | <b>https://example.com</b> <b> www.example.com | <p>&lt;b&gt;https://example.com&lt;/b&gt; &lt;b&gt; <a href=\\"http://www.example.com\\">www.example.com</a></p> |
      | </a dev@example.com> </a   > | <p>&lt;/a <a href=\\"mailto:dev@example.com\\">dev@example.com</a>&gt; &lt;/a   &gt;</p> |
      | <!-- www.example.com --> <!--> www.example.com | <p>&lt;!-- www.example.com --&gt; &lt;!--&gt; <a href=\\"http://www.example.com\\">www.example.com</a></p> |
      | <? www.example.com ?> <!X www.example.com> <![CDATA[ www.example.com ]]> | <p>&lt;? www.example.com ?&gt; &lt;!X www.example.com&gt; &lt;![CDATA[ www.example.com ]]&gt;</p> |
      | < www.example.com <a b=\\" www.example.com | <p>&lt; <a href=\\"http://www.example.com\\">www.example.com</a> &lt;a b=&quot; <a href=\\"http://www.example.com\\">www.example.com</a></p> |
      | <a b=c=d www.example.com x> | <p>&lt;a b=c=d <a href=\\"http://www.example.com\\">www.example.com</a> x&gt;</p> |

  Scenario: Raw HTML may span lines
    Given the Markdown:
      """
      <a
      title="www.example.com">
      www.example.org
      """
    And the rel is ""
    When I render it
    Then the HTML is:
      """
      <p>&lt;a
      title=&quot;www.example.com&quot;&gt;
      <a href="http://www.example.org">www.example.org</a></p>

      """

  Scenario Outline: An email address starts where its local part starts, after any other character
    Given the Markdown is "<markdown>"
    And the rel is ""
    When I render it
    Then the HTML is "<html>"

    Examples:
      | markdown | html |
      | Contact:dev@example.com | <p>Contact:<a href=\\"mailto:dev@example.com\\">dev@example.com</a></p> |
      | a!dev@example.com, x.dev@example.com | <p>a!<a href=\\"mailto:dev@example.com\\">dev@example.com</a>, <a href=\\"mailto:x.dev@example.com\\">x.dev@example.com</a></p> |
      | foo\\\\+bar@example.com foo&amp;dev@example.com | <p><a href=\\"mailto:foo+bar@example.com\\">foo+bar@example.com</a> foo&amp;<a href=\\"mailto:dev@example.com\\">dev@example.com</a></p> |
      | Contact:mailto:dev@example.com | <p>Contact:<a href=\\"mailto:dev@example.com\\">mailto:dev@example.com</a></p> |
      | Chat:xmpp:dev@example.com/home@desk a@b.co | <p>Chat:xmpp:dev@example.com/home@desk <a href=\\"mailto:a@b.co\\">a@b.co</a></p> |

  Scenario Outline: A bare link ends where other Markdown starts
    Given the Markdown is "<markdown>"
    And the rel is ""
    When I render it
    Then the HTML is "<html>"

    Examples:
      | markdown | html |
      | https://example.com`code` | <p><a href=\\"https://example.com\\">https://example.com</a><code>code</code></p> |
      | https://example.com[docs](https://docs.example) | <p><a href=\\"https://example.com\\">https://example.com</a><a href=\\"https://docs.example\\">docs</a></p> |
      | www.example.com*em* dev@example.com**strong** | <p><a href=\\"http://www.example.com\\">www.example.com</a><em>em</em> <a href=\\"mailto:dev@example.com\\">dev@example.com</a><strong>strong</strong></p> |
      | https://example.com/a*b*c | <p><a href=\\"https://example.com/a\\">https://example.com/a</a><em>b</em>c</p> |
      | https://example.com<https://example.org> | <p><a href=\\"https://example.com\\">https://example.com</a><a href=\\"https://example.org\\">https://example.org</a></p> |
      | https://example.com![www.example.org](https://example.net/i.png) | <p><a href=\\"https://example.com\\">https://example.com</a>www.example.org</p> |
      | **https://example.com**x | <p><strong><a href=\\"https://example.com\\">https://example.com</a></strong>x</p> |
      | `c`www.example.com [l](https://example.org)https://example.com <https://example.org>www.example.com | <p><code>c</code>www.example.com <a href=\\"https://example.org\\">l</a>https://example.com <a href=\\"https://example.org\\">https://example.org</a>www.example.com</p> |
      | *a*www.example.com **b**https://example.com \\\\*https://example.com | <p><em>a</em><a href=\\"http://www.example.com\\">www.example.com</a> <strong>b</strong><a href=\\"https://example.com\\">https://example.com</a> *<a href=\\"https://example.com\\">https://example.com</a></p> |
