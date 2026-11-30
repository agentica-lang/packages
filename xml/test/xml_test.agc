import Xml from "../xml"

private

DECLARATION = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n"

def must(condition: Bool, text: String) -> Result[Void]
  return ok() if condition

  error(text)
end

def refused(result: Result[String], kind: String) -> Result[Void]
  case result
    ok(text) -> error("written: #{text}")
    error(e) -> must(e.kind == kind, "gave #{e.kind}: #{e.message}")
  end
end

def bare(name: String, children: List[Xml.Node]) -> Xml.Element = Xml.Element(name: name, children: children)

def code(point: Int) -> String = String.from_code(point)

def test_a_tree_is_written_after_the_declaration() -> Result[Void]
  root = Xml.Element(
    name: "a",
    attributes: [Xml.attr("id", "1"), Xml.attr("b", "2")],
    children: [Xml.text("x"), Xml.element("b", [], [Xml.text("y")]), Xml.text("z")],
  )

  try Test.eq(Xml.to_s(root), ok("#{DECLARATION}<a id=\"1\" b=\"2\">x<b>y</b>z</a>"))
  Test.eq(Xml.to_s(root, declaration: false), ok("<a id=\"1\" b=\"2\">x<b>y</b>z</a>"))
end

def test_an_element_with_no_children_is_empty() -> Result[Void]
  try Test.eq(Xml.to_s(bare("a", []), declaration: false), ok("<a/>"))
  try Test.eq(
    Xml.to_s(Xml.Element(name: "a", attributes: [Xml.attr("k", "v")]), declaration: false),
    ok("<a k=\"v\"/>"),
  )

  try Test.eq(Xml.to_s(bare("a", [Xml.element("b")]), declaration: false), ok("<a><b/></a>"))
  Test.eq(Xml.to_s(bare("a", [Xml.text("")]), declaration: false), ok("<a></a>"))
end

def test_text_is_escaped() -> Result[Void]
  root = bare("a", [Xml.text("<&>\"' ]]> é✓\t\n"), Xml.text("\r")])
  Test.eq(Xml.to_s(root, declaration: false), ok("<a>&lt;&amp;&gt;&quot;&apos; ]]&gt; é✓\t\n&#13;</a>"))
end

def test_attribute_values_are_escaped() -> Result[Void]
  root = Xml.Element(name: "a", attributes: [Xml.attr("k", "<&>\"' é\t\n\r")])
  Test.eq(Xml.to_s(root, declaration: false), ok("<a k=\"&lt;&amp;&gt;&quot;&apos; é&#9;&#10;&#13;\"/>"))
end

def test_what_looks_like_markup_stays_text() -> Result[Void]
  hostile = "</a><script>x</script><![CDATA[y]]><!-- z --><?pi?>&amp;"
  root = Xml.Element(name: "a", attributes: [Xml.attr("k", "\" onload=\"x")], children: [Xml.text(hostile)])
  Test.eq(
    Xml.to_s(root, declaration: false),
    ok(
      "<a k=\"&quot; onload=&quot;x\">&lt;/a&gt;&lt;script&gt;x&lt;/script&gt;&lt;![CDATA[y]]&gt;&lt;!-- z --&gt;" +
      "&lt;?pi?&gt;&amp;amp;</a>",
    ),
  )
end

def test_the_characters_xml_allows_are_written() -> Result[Void]
  allowed = [9, 10, 13, 32, 0x7F, 0x85, 0xD7FF, 0xE000, 0xFFFD, 0x10000, 0x10FFFF]
  for point in allowed
    text = "a#{code(point)}b"
    try must(Xml.to_s(bare("a", [Xml.text(text)]), declaration: false).ok?, "text refused U+#{format("%04x", point)}")
    try must(
      Xml.to_s(Xml.Element(name: "a", attributes: [Xml.attr("k", text)]), declaration: false).ok?,
      "attribute refused U+#{format("%04x", point)}",
    )
  end

  ok()
end

# Every class XML 1.0 forbids, at its edges. A lone surrogate cannot be a String (the language holds only scalar
# values), so it never reaches the writer.
def test_the_characters_xml_forbids_are_refused() -> Result[Void]
  forbidden = [0, 1, 8, 11, 12, 14, 0x1F, 0xFFFE, 0xFFFF]
  for point in forbidden
    text = "ok#{code(point)}"
    try refused(Xml.to_s(bare("a", [Xml.text(text)])), "xml.invalid_char")
    try refused(Xml.to_s(Xml.Element(name: "a", attributes: [Xml.attr("k", text)])), "xml.invalid_char")
    try refused(Xml.to_s(bare("a", [Xml.element("b", [], [Xml.text(text)])])), "xml.invalid_char")
  end

  ok()
end

def test_the_error_names_the_character_and_the_element() -> Result[Void]
  case Xml.to_s(bare("entry", [Xml.element("title", [], [Xml.text("a#{code(1)}")])]))
    ok(_) -> error("written")
    error(e) -> must(e.message.include?("U+0001") and e.message.include?("title"), e.message)
  end
end

def test_names_are_checked() -> Result[Void]
  good = [
    "a",
    "_a",
    "A1",
    "a-b.c",
    "é",
    "日本",
    "a#{code(0xB7)}",
    "xml:lang",
    "xmlns:atom",
    "a1:b2",
    "x#{code(0x10000)}",
  ]

  for name in good
    try must(Xml.to_s(bare(name, []), declaration: false).ok?, "element name refused: #{name}")
    try must(
      Xml.to_s(Xml.Element(name: "a", attributes: [Xml.attr(name, "v")]), declaration: false).ok?,
      "attribute name refused: #{name}",
    )
  end

  bad = [
    "",
    " ",
    "1a",
    "-a",
    ".a",
    "a b",
    "a<b",
    "a>b",
    "a&b",
    "a\"b",
    "a'b",
    "a/b",
    "a=b",
    "a\nb",
    "a:b:c",
    ":a",
    "a:",
    ":",
    "a:1b",
    "<a>",
    "#{code(0xB7)}a",
    "a#{code(1)}",
    "a#{code(0xFFFE)}",
  ]

  for name in bad
    try refused(Xml.to_s(bare(name, [])), "xml.invalid_name")
    try refused(Xml.to_s(Xml.Element(name: "a", attributes: [Xml.attr(name, "v")])), "xml.invalid_name")
    try refused(Xml.to_s(bare("a", [Xml.element(name)])), "xml.invalid_name")
  end

  ok()
end

# Edges of each range of NameStartChar and NameChar: the first code point in, and the one next to it out.
def test_names_are_checked_at_the_edges_of_their_ranges() -> Result[Void]
  starts = [
    0xC0, 0xD6, 0xD8, 0xF6, 0xF8, 0x2FF, 0x370, 0x37D, 0x37F, 0x1FFF, 0x200C, 0x200D, 0x2070, 0x218F, 0x2C00, 0x2FEF,
    0x3001, 0xD7FF, 0xF900, 0xFDCF, 0xFDF0, 0xFFFD, 0x10000, 0xEFFFF,
  ]

  for point in starts
    name = code(point)
    try must(Xml.to_s(bare(name, []), declaration: false).ok?, "start refused U+#{format("%04x", point)}")
    try must(Xml.to_s(bare("a#{name}", []), declaration: false).ok?, "char refused U+#{format("%04x", point)}")
  end

  middles = [0xB7, 0x300, 0x36F, 0x203F, 0x2040]
  for point in middles
    try must(Xml.to_s(bare("a#{code(point)}", []), declaration: false).ok?, "char refused U+#{format("%04x", point)}")
    try refused(Xml.to_s(bare(code(point), [])), "xml.invalid_name")
  end

  outside = [
    0xD7,
    0xF7,
    0x2FF + 0x1,
    0x37E,
    0x2000,
    0x200B,
    0x200E,
    0x206F,
    0x2190,
    0x2BFF,
    0x2FF0,
    0x3000,
    0xFDD0,
    0xFDEF,
    0xFFFE,
    0xF0000,
  ]

  for point in outside
    try refused(Xml.to_s(bare(code(point), [])), "xml.invalid_name")
    try refused(Xml.to_s(bare("a#{code(point)}", [])), "xml.invalid_name")
  end

  ok()
end

def test_the_first_problem_in_document_order_is_the_error() -> Result[Void]
  late_name = bare("a", [Xml.text("x#{code(1)}"), Xml.element("1b")])
  try refused(Xml.to_s(late_name), "xml.invalid_char")
  early_name = bare("a", [Xml.element("1b"), Xml.text("x#{code(1)}")])
  try refused(Xml.to_s(early_name), "xml.invalid_name")
  twice = Xml.Element(name: "a", attributes: [Xml.attr("k", "1"), Xml.attr("k", "x#{code(1)}")])
  refused(Xml.to_s(twice), "xml.duplicate_attribute")
end

def test_an_attribute_written_twice_is_refused() -> Result[Void]
  root = Xml.Element(name: "a", attributes: [Xml.attr("k", "1"), Xml.attr("j", "2"), Xml.attr("k", "3")])
  refused(Xml.to_s(root), "xml.duplicate_attribute")
end

def test_namespaces_are_names_and_attributes() -> Result[Void]
  root = Xml.Element(
    name: "atom:feed",
    attributes: [Xml.attr("xmlns:atom", "http://www.w3.org/2005/Atom"), Xml.attr("xml:lang", "en")],
    children: [Xml.element("atom:title", [Xml.attr("type", "text")], [Xml.text("T")]), Xml.element("plain")],
  )

  Test.eq(
    Xml.to_s(root, declaration: false),
    ok(
      "<atom:feed xmlns:atom=\"http://www.w3.org/2005/Atom\" xml:lang=\"en\">" +
      "<atom:title type=\"text\">T</atom:title><plain/></atom:feed>",
    ),
  )
end

def test_a_deep_tree_is_written() -> Result[Void]
  depth = 20000
  node = Xml.text("leaf")
  for _level in 0...depth
    node = Xml.element("d", [], [node])
  end

  text = try Xml.to_s(bare("root", [node]), declaration: false)
  try must(text.size == depth * 7 + 4 + 13, "size #{text.size}")
  try must(text.start_with?("<root>" + "<d>" * depth + "leaf"), "start")
  must(text.end_with?("leaf" + "</d>" * depth + "</root>"), "end")
end

def test_many_children_are_written_in_order() -> Result[Void]
  children = (0...3000).map { |i| Xml.element("i", [], [Xml.text("#{i}")]) }
  text = try Xml.to_s(bare("r", children), declaration: false)
  try must(text.start_with?("<r><i>0</i><i>1</i><i>2</i>"), "start")
  must(text.end_with?("<i>2999</i></r>"), "end")
end

def test_a_sitemap_is_written() -> Result[Void]
  urls = [
    Xml.element(
      "url",
      [],
      [
        Xml.element("loc", [], [Xml.text("https://example.com/")]),
        Xml.element("lastmod", [], [Xml.text("2026-11-30")]),
        Xml.element("changefreq", [], [Xml.text("daily")]),
      ],
    ),
    Xml.element("url", [], [Xml.element("loc", [], [Xml.text("https://example.com/search?q=a&b=<c>")])]),
  ]

  root = Xml.Element(
    name: "urlset",
    attributes: [Xml.attr("xmlns", "http://www.sitemaps.org/schemas/sitemap/0.9")],
    children: urls,
  )

  golden = [
    "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n",
    "<urlset xmlns=\"http://www.sitemaps.org/schemas/sitemap/0.9\">",
    "<url><loc>https://example.com/</loc><lastmod>2026-11-30</lastmod><changefreq>daily</changefreq></url>",
    "<url><loc>https://example.com/search?q=a&amp;b=&lt;c&gt;</loc></url>",
    "</urlset>",
  ].join("")

  Test.eq(Xml.to_s(root), ok(golden))
end

def test_an_atom_feed_is_written() -> Result[Void]
  author = Xml.element("author", [], [Xml.element("name", [], [Xml.text("Ana \"A\" O'Neil")])])
  entry = Xml.element(
    "entry",
    [],
    [
      Xml.element("title", [Xml.attr("type", "html")], [Xml.text("Fish & <chips>")]),
      Xml.element("link", [Xml.attr("href", "https://example.com/p?a=1&b=2"), Xml.attr("rel", "alternate")]),
      Xml.element("id", [], [Xml.text("tag:example.com,2026:1")]),
      Xml.element("updated", [], [Xml.text("2026-11-30T12:00:00Z")]),
    ],
  )

  feed = Xml.Element(
    name: "feed",
    attributes: [Xml.attr("xmlns", "http://www.w3.org/2005/Atom"), Xml.attr("xml:lang", "en")],
    children: [
      Xml.element("title", [], [Xml.text("Example")]),
      Xml.element("id", [], [Xml.text("tag:example.com,2026:feed")]),
      Xml.element("updated", [], [Xml.text("2026-11-30T12:00:00Z")]),
      author,
      entry,
    ],
  )

  golden = [
    "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n",
    "<feed xmlns=\"http://www.w3.org/2005/Atom\" xml:lang=\"en\">",
    "<title>Example</title>",
    "<id>tag:example.com,2026:feed</id>",
    "<updated>2026-11-30T12:00:00Z</updated>",
    "<author><name>Ana &quot;A&quot; O&apos;Neil</name></author>",
    "<entry>",
    "<title type=\"html\">Fish &amp; &lt;chips&gt;</title>",
    "<link href=\"https://example.com/p?a=1&amp;b=2\" rel=\"alternate\"/>",
    "<id>tag:example.com,2026:1</id>",
    "<updated>2026-11-30T12:00:00Z</updated>",
    "</entry>",
    "</feed>",
  ].join("")

  Test.eq(Xml.to_s(feed), ok(golden))
end
