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

def root(text: String, options: Xml.ParseOptions = Xml.ParseOptions()) -> Result[Xml.Element]
  document = try Xml.parse(text, options)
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

def test_a_quote_or_a_greater_than_sign_in_an_attribute_value_is_data() -> Result[Void]
  wanted = Xml.Element(name: "a", attributes: [Xml.attr("k", "it's"), Xml.attr("j", "a\"b"), Xml.attr("h", ">")])

  Test.eq(root("<a k=\"it's\" j='a\"b' h=\">\"/>"), ok(wanted))
end

def test_markup_characters_inside_a_comment_a_pi_or_cdata_stay_inside_them() -> Result[Void]
  text = "<a><!-- <b> > --><?p <c>?>x<![CDATA[<<]]]]></a>"
  Test.eq(root(text), ok(Xml.Element(name: "a", children: [Xml.text("x<<]]")])))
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
      Xml.text("a ]]> b ]] ]> <!----> <![CDATA[x]]>\r\n"),
      Xml.element("x:e", [Xml.attr("xmlns:x", "urn:x"), Xml.attr("x:k", "v")], [Xml.text("😀")]),
      Xml.element("empty"),
    ],
  )

  try Test.eq(root(try Xml.to_s(tree)), ok(tree))
  # An empty text is no node once read: `<a></a>` and `<a/>` are the same element.
  Test.eq(root(try Xml.to_s(Xml.Element(name: "a", children: [Xml.text("")]))), ok(Xml.Element(name: "a")))
end

def test_a_doctype_is_refused_unless_allowed_and_then_skipped() -> Result[Void]
  laughs = "<!DOCTYPE a [<!ENTITY l \"lol\"><!ENTITY l2 \"&l;&l;\">]><a>&l2;</a>"
  try refused(laughs, "xml.doctype")
  try refused("<!DOCTYPE a SYSTEM \"file:///etc/passwd\"><a/>", "xml.doctype")
  allowed = Xml.ParseOptions(allow_doctype: true)
  subset = (
    "<!DOCTYPE a [<!-- ] > < --><?p ]> < ?> <!ELEMENT a (#PCDATA|b)*><!NOTATION n SYSTEM \"n]>\">\n]>\n<a>&amp;</a>"
  )

  try Test.eq(root(subset, allowed), ok(Xml.Element(name: "a", children: [Xml.text("&")])))
  rss = "<?xml version=\"1.0\"?>\n<!DOCTYPE rss PUBLIC \"-//Netscape//DTD RSS 0.91//EN\" \"rss-0.91.dtd\">\n<rss/>"
  try Test.eq(root(rss, allowed), ok(Xml.Element(name: "rss")))
  try refused("<!DOCTYPE 1a><a/>", "xml.invalid_name", allowed)
  try refused(laughs, "xml.doctype", allowed)
  models = ["EMPTY", "ANY", "(#PCDATA)", "(#PCDATA)*", "(#PCDATA|b|c)*", "(b)", "(b?,(c|d)+,e*)*", "( b | c )"]
  for model in models
    try must(Xml.parse("<!DOCTYPE a [<!ELEMENT a #{model}>]><a/>", allowed).ok?, model)
  end

  try refused("<!DOCTYPE a [<!ELEMENT a %m;>]><a/>", "xml.doctype", allowed)
  try refused("<a/>", "xml.limit", Xml.ParseOptions(max_prefixes: 0))
  wide = Xml.ParseOptions(allow_doctype: true, max_nodes: 10)
  try refused("<!DOCTYPE a [<!ELEMENT a (b#{"|b" * 10})>]><a/>", "xml.limit", wide)
  try refused("<!DOCTYPE a [<!ELEMENT a (#PCDATA#{"|b" * 10})*>]><a/>", "xml.limit", wide)
  try must(Xml.parse("<!DOCTYPE a [<!ELEMENT a (b#{"|b" * 6})>]><a/>", wide).ok?, "9 nodes with max_nodes 10")
  try refused("<!DOCTYPE a [<!ELEMENT a (b|b|b|b)><!ELEMENT b (c|c|c|c)>]><a/>", "xml.limit", wide)
  try must(Xml.parse("<!DOCTYPE a [<!ELEMENT a #{"(" * 256}b#{")" * 256}>]><a/>", allowed).ok?, "256 groups deep")
  try refused("<!DOCTYPE a [<!ELEMENT a #{"(" * 257}b#{")" * 257}>]><a/>", "xml.limit", allowed)
  for text in [
    "<!DOCTYPE a [<![IGNORE[ ]]><a>leak</a>",
    "<!DOCTYPE a [<![INCLUDE[ ]]>]><a/>",
    "<!DOCTYPE a [ <!ATTLIST a b CDATA \"d\"> ]><a/>",
    "<!DOCTYPE a [<!ATTLIST a x ID #IMPLIED>]><a x=\"  1  \"/>",
    "<!DOCTYPE a [<!ATTLIST a xmlns:xml CDATA \"urn:x\">]><a/>",
    "<!DOCTYPE a [<!ENTITY e \"x\">]><a/>",
    "<!DOCTYPE a [ %pe; ]><a/>",
  ]
    try refused(text, "xml.doctype", allowed)
  end

  for text in [
    "<!DOCTYPE a><!DOCTYPE a><a/>",
    "<!DOCTYPE a <b>><a/>",
    "<!DOCTYPE a [<!-- <a/>",
    "<!DOCTYPEa><a/>",
    "<a/><!DOCTYPE a>",
    "<!DOCTYPE a> x <a/>",
    "<!DOCTYPE a [ \" ]><evil/>\" ]><a/>",
    "<!DOCTYPE >\n<a/>",
    "<!DOCTYPE a [ garbage ]><a/>",
    "<!DOCTYPE a [ ]] ><a/>",
    "<!DOCTYPE a [ <a> ]><a/>",
    "<!DOCTYPE a [<!ELEMENT a ]><a>leak</a>",
    "<!DOCTYPE a [ <a/> ]><a/>",
    "<!DOCTYPE a [\"]><a/>\"]><a/>",
    "<!DOCTYPE a ]><a/>",
    "<!DOCTYPE a [ ]x><a/>",
    "<!DOCTYPE a [ ] [ ]><a/>",
    "<!DOCTYPE ><a/>",
    "<!DOCTYPE a b c><a/>",
    "<!DOCTYPE a [ <!-- a -- b --> ]><a/>",
    "<!DOCTYPE a [ <? ?> ]><a/>",
    "<!DOCTYPE a [ <?xml version=\"1.0\"?> ]><a/>",
    "<!DOCTYPE a PUBLIC \"p<\" \"s\"><a/>",
    "<!DOCTYPE a [<!ELEMENT a FOO>]><a/>",
    "<!DOCTYPE a [<!NOTATION n>]><a/>",
    "<!DOCTYPE a [<!ELEMENT 1 EMPTY>]><a/>",
    "<!DOCTYPE a [<!ELEMENT a (b ?)>]><a/>",
    "<!DOCTYPE a [<!ELEMENT a ((b) *)>]><a/>",
    "<!DOCTYPE a [<!ELEMENT -a EMPTY>]><a/>",
    "<!DOCTYPE a [<!ELEMENT a:b:c EMPTY>]><a/>",
    "<!DOCTYPE a [<!NOTATION 1 SYSTEM \"x\">]><a/>",
    "<!DOCTYPE a [<!ELEMENT a ()>]><a/>",
    "<!DOCTYPE a [<!ELEMENT a (,)>]><a/>",
    "<!DOCTYPE a [<!ELEMENT a (b|)>]><a/>",
    "<!DOCTYPE a [<!ELEMENT a (b c)>]><a/>",
    "<!DOCTYPE a [<!ELEMENT a (b) (c)>]><a/>",
    "<!DOCTYPE a [<!ELEMENT a (b))>]><a/>",
    "<!DOCTYPE a [<!ELEMENT a (b|c,d)>]><a/>",
    "<!DOCTYPE a [<!ELEMENT a (1)>]><a/>",
    "<!DOCTYPE a [<!ELEMENT a (:b)>]><a/>",
    "<!DOCTYPE a [<!ELEMENT a ($)>]><a/>",
    "<!DOCTYPE a [<!ELEMENT a (#PCDATA|b)>]><a/>",
    "<!DOCTYPE a [<!ELEMENT a (b,#PCDATA)>]><a/>",
    "<!DOCTYPE a [<!ELEMENT a (#pcdata)>]><a/>",
    "<!DOCTYPE a [<!ELEMENT a (#PCDATA|#PCDATA)*>]><a/>",
    "<!DOCTYPE a [<!ELEMENT a (b)?+>]><a/>",
  ]
    try refused(text, "xml.syntax", allowed)
  end

  ok()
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
    "<?xml encoding=\"UTF-8\"?><a/>",
    "<?xml version=\"1.0\" standalone=\"yes\" encoding=\"UTF-8\"?><a/>",
    "<?xml version=\"1.0\"?><?xml version=\"1.0\"?><a/>",
    "<a><!-- x</a>",
    "<a><?p x</a>",
    "<a/><!--",
    "<a/><?p",
    "<a><!---></a>",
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

def test_a_prefix_is_declared_and_kept_in_the_name() -> Result[Void]
  text = "<x:a xmlns:x=\"urn:x\"><x:b x:k=\"1\" xml:lang=\"en\"/></x:a>"
  wanted = Xml.Element(
    name: "x:a",
    attributes: [Xml.attr("xmlns:x", "urn:x")],
    children: [Xml.element("x:b", [Xml.attr("x:k", "1"), Xml.attr("xml:lang", "en")])],
  )

  try Test.eq(root(text), ok(wanted))
  try refused("<x:a/>", "xml.namespace")
  try refused("<a x:k=\"1\"/>", "xml.namespace")
  try refused("<a><x:b xmlns:x=\"urn:x\"/><x:c/></a>", "xml.namespace")
  try refused("<xmlns:a/>", "xml.namespace")
  try refused("<a xmlns:x=\"\"/>", "xml.namespace")
  try refused("<a xmlns:xmlns=\"urn:x\"/>", "xml.namespace")
  try refused("<a xmlns:xml=\"urn:x\"/>", "xml.namespace")
  try refused("<a xmlns:p=\"http://www.w3.org/XML/1998/namespace\"/>", "xml.namespace")
  try refused("<a xmlns=\"http://www.w3.org/2000/xmlns/\"/>", "xml.namespace")
  try refused("<a xmlns=\"http://www.w3.org/XML/1998/namespace\"/>", "xml.namespace")
  try refused("<a xmlns:p=\"http://www.w3.org/2000/xmlns/\"/>", "xml.namespace")
  try must(Xml.parse("<a xmlns:xml=\"http://www.w3.org/XML/1998/namespace\"/>").ok?, "xml bound to its own name")
  prefixes = (1..5).map { |n| " xmlns:p#{n}=\"urn:#{n}\"" }.join("")
  try must(Xml.parse("<a#{prefixes}/>", Xml.ParseOptions(max_prefixes: 6)).ok?, "5 prefixes and xml")
  try refused("<a#{prefixes}/>", "xml.limit", Xml.ParseOptions(max_prefixes: 5))
  refused("<a xmlns:x=\"urn:u\" xmlns:y=\"urn:u\" x:k=\"1\" y:k=\"2\"/>", "xml.duplicate_attribute")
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

def test_the_helpers_find_children_text_and_attributes() -> Result[Void]
  feed = try root("<feed><title>A &amp; B</title><entry id=\"1\"/><entry id=\"2\">x<b/>y</entry></feed>")
  try Test.eq(Xml.find_all(feed, "entry").map { |e| Xml.attribute(e, "id") }, [some("1"), some("2")])
  try Test.eq(Xml.find(feed, "title").map { |e| Xml.text_of(e) }, some("A & B"))
  try Test.eq(Xml.find(feed, "nope"), none)
  try Test.eq(Xml.text_of(Xml.find_all(feed, "entry")[1]), "xy")
  Test.eq(Xml.attribute(feed, "id"), none)
end

def test_a_prolog_and_an_epilog_are_read_and_skipped() -> Result[Void]
  mark = String.from_code(65279)
  prolog = "#{mark}<?xml version='1.0' encoding='utf-8' standalone='no' ?><!-- p --><?pi x?><a/><!-- e --><?e?>\n"
  try Test.eq(root(prolog), ok(Xml.Element(name: "a")))
  try Test.eq(root("<?xml version=\"1.0\" standalone=\"yes\"?><a/>"), ok(Xml.Element(name: "a")))
  try refused("<?xml version=\"1.0\" standalone=\"maybe\"?><a/>", "xml.syntax")
  refused("<?xml version=\"1.0\" encoding=\"UTF-8\"?>#{mark}<a/>", "xml.syntax")
end

def test_a_reference_to_a_line_end_stays_and_a_comment_does_not_split_text() -> Result[Void]
  try Test.eq(root("<a>x&#13;y&#10;&#x0D;</a>"), ok(Xml.Element(name: "a", children: [Xml.text("x\ry\n\r")])))
  try Test.eq(root("<a>a<!--c-->b<?p x<y?>c</a>"), ok(Xml.Element(name: "a", children: [Xml.text("abc")])))
  Test.eq(root("<a k=\"&#13;\"/>"), ok(Xml.Element(name: "a", attributes: [Xml.attr("k", "\r")])))
end

def broken(text: String) -> Result[Void]
  case Xml.parse(text, Xml.ParseOptions(allow_doctype: true))
    ok(_) -> ok()
    error(e) -> must(e.kind.start_with?("xml."), "#{text.inspect} gave #{e.kind}")
  end
end

# A hostile or damaged document is read or refused with an xml.* error, never a runtime error.
def damaged_copies(document: String) -> Result[Void]
  chars = (0...document.length).map(->(index) { document.at(index) })
  for index in 0...(chars.size + 1)
    before = chars.take(index).join("")
    after = chars.drop(index).join("")
    try broken(before + chars.drop(index + 1).join(""))
    for extra in ["<", "&", "]]>", "</a>", String.from_code(1)]
      try broken(before + extra + after)
    end
  end

  ok()
end

def test_a_markup_document_with_one_character_added_or_removed_is_read_or_refused() -> Result[Void]
  damaged_copies("<a k='1'><b>t&amp;<![CDATA[c]]></b></a>")
end

def test_a_namespaced_document_with_one_character_added_or_removed_is_read_or_refused() -> Result[Void]
  damaged_copies("<x:a xmlns:x=\"urn:x\"><!--c--><?p d?></x:a>")
end
