import Xml from "../src/xml"

private

def must(condition: Bool, text: String) -> Result[Void]
  return ok() if condition

  error(text)
end

def refused(text: String, kind: String, options: Xml.ParseOptions = Xml.ParseOptions()) -> Result[Void]
  case Xml.parse(text, options)
    ok(_) -> error("parsed: #{text.inspect}")
    error(e) -> must(e.kind == kind, "#{text.inspect} gave #{e.kind}: #{e.message}")
  end
end

def at(text: String) -> String
  case Xml.parse(text)
    ok(_) -> "parsed"
    error(e) -> "#{e.details["line"]}:#{e.details["column"]}"
  end
end

def root(text: String) -> Result[Xml.Element]
  document = try Xml.parse(text)
  ok(document.root)
end

def test_a_document_is_read_into_the_tree_the_writer_takes() -> Result[Void]
  text = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<!-- c --><a id=\"1\" b='2'>x<b>y</b><c/>z<?pi data?></a>\n"
  wanted = Xml.Element(
    name: "a",
    attributes: [Xml.attr("id", "1"), Xml.attr("b", "2")],
    children: [Xml.text("x"), Xml.element("b", [], [Xml.text("y")]), Xml.element("c"), Xml.text("z")],
  )

  Test.eq(root(text), ok(wanted))
end

def test_references_cdata_and_line_ends_become_text() -> Result[Void]
  text = "<a>&lt;&amp;&gt;&quot;&apos;&#65;&#x1F600;<![CDATA[<b>&amp;]]]]><![CDATA[>]]>\r\n\r</a>"
  Test.eq(root(text), ok(Xml.Element(name: "a", children: [Xml.text("<&>\"'A😀<b>&amp;]]>\n\n")])))
end

def test_attribute_values_are_normalized() -> Result[Void]
  text = "<a k=\"x\ty\r\nz&#10;&#9;&lt;\"/>"
  Test.eq(root(text), ok(Xml.Element(name: "a", attributes: [Xml.attr("k", "x y z\n\t<")])))
end

def test_what_the_writer_writes_reads_back_the_same() -> Result[Void]
  tree = Xml.Element(
    name: "feed",
    attributes: [Xml.attr("xmlns", "http://www.w3.org/2005/Atom"), Xml.attr("k", "\t\n\r<&>\"' é")],
    children: [
      Xml.text("a ]]> b\r\n"),
      Xml.element("x:e", [Xml.attr("xmlns:x", "urn:x"), Xml.attr("x:k", "v")], [Xml.text("😀")]),
      Xml.element("empty"),
    ],
  )

  try Test.eq(root(try Xml.to_s(tree)), ok(tree))
  # An empty text is no node once read: `<a></a>` and `<a/>` are the same element.
  Test.eq(root(try Xml.to_s(Xml.Element(name: "a", children: [Xml.text("")]))), ok(Xml.Element(name: "a")))
end

def test_a_doctype_is_refused() -> Result[Void]
  try refused("<!DOCTYPE a [<!ENTITY l \"lol\"><!ENTITY l2 \"&l;&l;\">]><a>&l2;</a>", "xml.doctype")
  refused("<!DOCTYPE a SYSTEM \"file:///etc/passwd\"><a/>", "xml.doctype")
end

def test_entities_other_than_the_five_are_refused() -> Result[Void]
  try refused("<a>&nbsp;</a>", "xml.entity")
  try refused("<a k=\"&x;\"/>", "xml.entity")
  try refused("<a>&amp</a>", "xml.syntax")
  try refused("<a>&#0;</a>", "xml.invalid_char")
  try refused("<a>&#xD800;</a>", "xml.invalid_char")
  try refused("<a>&#x110000;</a>", "xml.invalid_char")
  refused("<a>&#99999999999999999999;</a>", "xml.invalid_char")
end

def test_malformed_documents_are_refused() -> Result[Void]
  cases = [
    "",
    "   ",
    "text",
    "<a>",
    "<a></b>",
    "<a><b></a></b>",
    "<a/><b/>",
    "<a/>x",
    "<a k=v/>",
    "<a k=\"1\"k2=\"2\"/>",
    "<a k=\"<\"/>",
    "<a>]]></a>",
    "<a><!-- x -- y --></a>",
    "<a><!-- x ---></a>",
    "<a><![CDATA[x</a>",
    "<a><?xml version=\"1.0\"?></a>",
    " <?xml version=\"1.0\"?><a/>",
    "<?xml version=\"2.0\"?><a/>",
    "<?xml version=\"1.0\" encoding=\"ISO-8859-1\"?><a/>",
    "<a></a >x",
    "< a/>",
  ]

  for text in cases
    try refused(text, "xml.syntax")
  end

  ok()
end

def test_names_characters_and_attributes_are_checked() -> Result[Void]
  try refused("<1a/>", "xml.invalid_name")
  try refused("<a:b:c/>", "xml.invalid_name")
  try refused("<a>#{String.from_code(1)}</a>", "xml.invalid_char")
  try refused("<a k=\"#{String.from_code(0xFFFE)}\"/>", "xml.invalid_char")
  refused("<a k=\"1\" k=\"2\"/>", "xml.duplicate_attribute")
end

def test_a_prefix_is_a_name_that_nothing_resolves() -> Result[Void]
  text = "<x:a xmlns:x=\"urn:x\"><y:b y:k=\"1\"/></x:a>"
  wanted = Xml.Element(
    name: "x:a",
    attributes: [Xml.attr("xmlns:x", "urn:x")],
    children: [Xml.element("y:b", [Xml.attr("y:k", "1")])],
  )

  Test.eq(root(text), ok(wanted))
end

def test_limits_are_kept() -> Result[Void]
  deep = "<a>" * 300 + "</a>" * 300
  try refused(deep, "xml.limit")
  try must(Xml.parse(deep, Xml.ParseOptions(max_depth: 300)).ok?, "300 levels with max_depth 300")
  try refused("<a>#{"x" * 100}</a>", "xml.limit", Xml.ParseOptions(max_bytes: 50))
  try must(Xml.parse("<a><b/><!--<--></a>", Xml.ParseOptions(max_nodes: 5)).ok?, "5 nodes with max_nodes 5")
  try refused("<a><b/><!--<<--></a>", "xml.limit", Xml.ParseOptions(max_nodes: 5))
  try refused("<a>#{"<!--<-->" * 60_000}</a>", "xml.limit")
  try must(Xml.parse("<a>&amp;</a>", Xml.ParseOptions(max_nodes: 3)).ok?, "a reference is a node")
  try refused("<a>&amp;</a>", "xml.limit", Xml.ParseOptions(max_nodes: 2))
  try refused("<a>#{"&lt;" * 120_000}</a>", "xml.limit")
  try must(Xml.parse("<a k=\"1\"><b j=\"2\"/></a>", Xml.ParseOptions(max_nodes: 5)).ok?, "an attribute is a node")
  try refused("<a k=\"1\"><b j=\"2\"/></a>", "xml.limit", Xml.ParseOptions(max_nodes: 4))
  attributes = (1..10).map { |n| " k#{n}=\"\"" }.join("")
  try refused("<r>#{"<e#{attributes}/>" * 20}</r>", "xml.limit", Xml.ParseOptions(max_nodes: 200))
  few = (1..10).map { |n| " k#{n}=\"#{n}\"" }.join("")
  try refused("<a#{few}/>", "xml.limit", Xml.ParseOptions(max_attributes: 9))
  refused("<a/>", "xml.limit", Xml.ParseOptions(max_depth: 0))
end

def test_an_error_shows_a_long_name_cut() -> Result[Void]
  case Xml.parse("<a>&#{"x" * 10_000};</a>")
    ok(_) -> error("parsed")
    error(e) -> must(e.message.length < 200, e.message)
  end
end

def test_a_long_name_past_ascii_is_read() -> Result[Void]
  name = "é" * 20_000
  element = try root("<#{name}/>")
  Test.eq(element.name.length, 20_000)
end

def test_markup_that_holds_many_lt_is_read_in_one_pass() -> Result[Void]
  comments = "<!--<-->" * 20_000
  read = try root("<a>#{comments}x</a>")
  try Test.eq(read.children.size, 1)
  values = (1..200).map { |n| " k#{n}=\"#{"x" * 2_000}&amp;\"" }.join("")
  element = try root("<a#{values}/>")
  Test.eq(element.attributes.size, 200)
end

def test_an_error_says_its_line_and_column() -> Result[Void]
  try Test.eq(at("<a>\n  <b>é</c>\n</a>"), "2:9")
  try Test.eq(at("<a>\r\n<b>&bad;</b></a>"), "2:4")
  try Test.eq(at("<a>\r\ré&bad;</a>"), "3:2")
  try Test.eq(at("<a/>"), "parsed")
  try Test.eq(at("<a>é#{String.from_code(1)}</a>"), "1:5")
  Test.eq(at("<a><!-- x -- y --></a>"), "1:11")
end
