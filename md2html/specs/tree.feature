Feature: The tree
  `Md2html.parse` gives the blocks of a text, which an app may walk or change before `Md2html.render` writes them.

  Scenario: A text gives its blocks
    Given the Markdown:
      """
      # Title

      - one
      - two

      > quoted
      """
    When I parse it
    Then the tree is:
      """
      [Block.Heading(1, [Inline.Text("Title")]), Block.BulletList(true, [[Block.Paragraph([Inline.Text("one")])], [Block.Paragraph([Inline.Text("two")])]]), Block.Quote([Block.Paragraph([Inline.Text("quoted")])])]
      """

  Scenario: A tree built by hand is written as HTML
    When I render a heading of level 2 with the text "a <b>"
    Then the HTML is:
      """
      <h2>a &lt;b&gt;</h2>

      """
