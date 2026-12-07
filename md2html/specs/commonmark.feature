Feature: The CommonMark spec examples
  fixtures/commonmark.json holds the examples of the CommonMark 0.31.2 spec (CC BY-SA 4.0) for the sections that
  md2html reads, as the spec's spec.json has them, and the list of the examples it skips, each with the reason. Every
  other example must give the HTML of the spec, byte for byte, rendered with no rel and with images on. With
  bare autolinks on, the default, four examples hold a bare address and write it as a link: the spec's HTML of those
  is taken from BARE_EXAMPLES in steps.agc.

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

  Scenario: With bare autolinks off, the Autolinks examples give the HTML of the spec
    Given bare autolinks are off
    When I render the spec examples of "Autolinks"
    Then every example that is not skipped gives the HTML of the spec
    And 15 examples were checked

  # md2html reads no link reference definitions, so a definition is a paragraph and a reference link is text; the spec
  # examples with one are skipped above. The last row is example 524 of the spec.
  Scenario Outline: A link reference definition is a paragraph, and a reference to it is text
    Given the Markdown, with ¶ for a line break, is "<markdown>"
    When I render it with the default options
    Then the HTML, with ¶ for a line break, is "<html>"

    Examples:
      | markdown                       | html |
      | [foo]¶¶[foo]: /url \\"title\\" | <p>[foo]</p>¶<p>[foo]: /url &quot;title&quot;</p> |
      | [foo][bar]¶¶[bar]: /url        | <p>[foo][bar]</p>¶<p>[bar]: /url</p> |
      | [foo][]                        | <p>[foo][]</p> |
      | ![foo]¶¶[foo]: /url            | <p>![foo]</p>¶<p>[foo]: /url</p> |
      | [foo <bar attr=\\"](baz)\\">   | <p>foo &lt;bar attr=&quot;&quot;&gt;</p> |
