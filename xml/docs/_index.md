---
title: xml
description: A safe XML writer and a strict reader. Elements, attributes and texts written with every text escaped, and read back with no DTD and no entity expansion.
category: Data formats
keywords: [xml, sitemap, atom, rss, feed, writer, parser, reader]
---

`xml` writes XML for the files an app serves to others: a sitemap, an Atom or RSS feed, an OPML list. You build a tree of elements, attributes and texts, and `Xml.to_s` writes it; `Xml.parse` reads XML from others back into the same tree. It is written in Agentica, with no C.

It writes well-formed XML 1.0, or fails. Every text and attribute value is escaped, so what a user typed cannot become markup, and a name or a character that XML 1.0 does not allow is an error, so no app writes its own checker. The writer does not check namespaces: a prefix with no `xmlns` attribute is written as it is, and a namespace-aware reader, `Xml.parse` too, will refuse it.

## Install

Add it in a project with an `agentica.toml`, with its prefixed tag and its folder as `--subdir`:

```sh
agentica add xml agentica-lang/packages --tag xml-0.2.0 --subdir xml
```

That writes this line of `agentica.toml`, and the entry of `agentica.lock`:

```toml
[dependencies]
xml = { git = "https://github.com/agentica-lang/packages", tag = "xml-0.2.0", subdir = "xml" }
```

It needs Agentica 0.40.0 or later.

## A sitemap

```agentica
import Xml from "pkg/xml/xml"

def page(url: String, modified: String) -> Xml.Node
  Xml.element("url", [], [
    Xml.element("loc", [], [Xml.text(url)]),
    Xml.element("lastmod", [], [Xml.text(modified)]),
  ])
end

def main() -> Void
  sitemap = Xml.Element(
    name: "urlset",
    attributes: [Xml.attr("xmlns", "http://www.sitemaps.org/schemas/sitemap/0.9")],
    children: [
      page("https://example.com/", "2026-11-30"),
      page("https://example.com/search?q=a&b=c", "2026-11-29"),
    ],
  )
  case Xml.to_s(sitemap)
    ok(text) -> puts(text)
    error(e) -> IO.warn(e.message)
  end
end
```

```output
<?xml version="1.0" encoding="UTF-8"?>
<urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9"><url><loc>https://example.com/</loc><lastmod>2026-11-30</lastmod></url><url><loc>https://example.com/search?q=a&amp;b=c</loc><lastmod>2026-11-29</lastmod></url></urlset>
```

## An Atom feed

A prefix and its `xmlns` attribute are an attribute name and a value like any other: write both, and nothing is resolved.

```agentica
import Xml from "pkg/xml/xml"

def entry(title: String, link: String) -> Xml.Node
  Xml.element("entry", [], [
    Xml.element("title", [Xml.attr("type", "html")], [Xml.text(title)]),
    Xml.element("link", [Xml.attr("href", link), Xml.attr("rel", "alternate")]),
    Xml.element("updated", [], [Xml.text("2026-11-30T12:00:00Z")]),
  ])
end

def main() -> Void
  feed = Xml.Element(
    name: "feed",
    attributes: [Xml.attr("xmlns", "http://www.w3.org/2005/Atom"), Xml.attr("xml:lang", "en")],
    children: [
      Xml.element("title", [], [Xml.text("Fish & chips")]),
      entry("Cod <b>today</b>", "https://example.com/posts/1?a=1&b=2"),
    ],
  )
  case Xml.to_s(feed, declaration: false)
    ok(text) -> puts(text)
    error(e) -> IO.warn(e.message)
  end
end
```

```output
<feed xmlns="http://www.w3.org/2005/Atom" xml:lang="en"><title>Fish &amp; chips</title><entry><title type="html">Cod &lt;b&gt;today&lt;/b&gt;</title><link href="https://example.com/posts/1?a=1&amp;b=2" rel="alternate"/><updated>2026-11-30T12:00:00Z</updated></entry></feed>
```

## What is written

- The text is written as it is built: no space or line break is added, so a text node is never changed by a pretty printer. Add a `Xml.text("\n")` where you want one.
- `&`, `<`, `>`, `"` and `'` are escaped in every text and attribute value, so a text that looks like markup, `]]>` or a comment stays text. A carriage return in a text, and a tab, a line feed or a carriage return in an attribute value, are written as character references, because a reader would turn them into other characters.
- An element with no children is `<name/>`; one with a text node, even an empty one, has its end tag.
- The text is UTF-8, and the declaration says so. The declaration is `<?xml version="1.0" encoding="UTF-8"?>`, followed by a line feed.
- The tree is written with a stack, not with calls, so a tree of any depth is written.

## What is refused

`Xml.to_s` returns an error, and writes nothing, for:

- a name that is not an XML name, for an element or an attribute: the first character a letter or `_`, then letters, digits, `.`, `-` and the other characters XML 1.0 allows in a name, with at most one `:` that has a part on each side (`kind` `xml.invalid_name`);
- a character that XML 1.0 does not allow in a text or in an attribute value: the control characters from U+0000 to U+001F other than tab, line feed and carriage return, and U+FFFE and U+FFFF (`kind` `xml.invalid_char`; the message names the character and the element). A lone surrogate cannot be in a `String`, so it never gets here;
- an attribute written twice on one element (`kind` `xml.duplicate_attribute`).

The names `xml` and `xmlns` and their prefixes are not checked: the namespace rules are the caller's.

## Reading

`Xml.parse` reads a document into the tree that `Xml.to_s` writes. It is strict: what is not well-formed XML 1.0 is an error, never a guess. It reads no DTD, so a document cannot make it open a file or a URL (XXE), and it expands only the five predefined entities and character references, so a small document cannot grow into a large tree ("billion laughs").

```agentica
import Xml from "pkg/xml/xml"

def main() -> Void
  text = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<urlset xmlns=\"http://www.sitemaps.org/schemas/sitemap/0.9\">\n  <url><loc>https://example.com/?a=1&amp;b=2</loc></url>\n  <url><loc>https://example.com/about</loc></url>\n</urlset>\n"
  urlset = Xml.parse(text).unwrap!.root
  for url in Xml.find_all(urlset, "url")
    puts(Xml.find(url, "loc").map { |loc| Xml.text_of(loc) }.unwrap_or(""))
  end
end
```

```output
https://example.com/?a=1&b=2
https://example.com/about
```

`Xml.find` and `Xml.find_all` pick child elements by name, `Xml.text_of` joins the texts of an element and `Xml.attribute` reads an attribute. An Atom feed reads the same way:

```agentica
import Xml from "pkg/xml/xml"

def main() -> Void
  text = "<feed xmlns=\"http://www.w3.org/2005/Atom\">\n  <title>Example</title>\n  <entry>\n    <title>First &amp; best</title>\n    <link href=\"https://example.com/1\"/>\n  </entry>\n  <entry>\n    <title><![CDATA[Second <b>]]></title>\n    <link href=\"https://example.com/2\"/>\n  </entry>\n</feed>\n"
  feed = Xml.parse(text).unwrap!.root
  puts(Xml.find(feed, "title").map { |title| Xml.text_of(title) }.unwrap_or(""))
  for entry in Xml.find_all(feed, "entry")
    title = Xml.find(entry, "title").map { |t| Xml.text_of(t) }.unwrap_or("")
    case Xml.find(entry, "link")
      some(link) -> puts("#{title}: #{Xml.attribute(link, "href").unwrap_or("")}")
      none -> puts(title)
    end
  end
end
```

```output
Example
First & best: https://example.com/1
Second <b>: https://example.com/2
```

- Every run of text in an element, the space between elements included, is one text node: character data, references and CDATA sections are joined. An empty element has no children, so `<a></a>` and `<a/>` read the same.
- A line end (`\r\n` or `\r`) is read as `\n`. In an attribute value a tab or a line end is a space; a character reference keeps its character (`&#10;` is a line feed), which is how the writer writes one.
- The XML declaration, comments and processing instructions are read and dropped. The declaration may name only the encoding UTF-8, the encoding of a `String`.
- A prefix must be declared by an `xmlns:` attribute of its element or of an ancestor (`xml` always is), with the rules of Namespaces in XML 1.0. A name keeps its prefix as written, and nothing resolves a namespace: the tree is the one the writer takes, so `find` looks for `"title"` in a feed whose `xmlns` is the default, and for `"atom:title"` in one that uses the prefix `atom`. To know which vocabulary a document is, read the `xmlns` attribute of its root (`Xml.attribute(feed, "xmlns")`).
- A DOCTYPE is an error, unless `Xml.ParseOptions(allow_doctype: true)`: then it is skipped when it is a name, an optional `SYSTEM` or `PUBLIC` external ID, and an optional internal subset of only space, comments, processing instructions, and `<!ELEMENT` and `<!NOTATION` declarations. These change nothing in the tree, and the external DTD is never read: a parser that loads it (as some Java and libxml2 setups do) may add the default attributes it declares, so check a document and read it with the same parser. An internal subset that declares entities (`<!ENTITY`) or attributes (`<!ATTLIST`, whose defaults other parsers add to the tree), a parameter entity reference (`%name;`) or a conditional section (`<![`) is still `xml.doctype`, and a `<` in a literal of the DOCTYPE is `xml.syntax`. Old RSS 0.91 feeds start with a DOCTYPE that this reads.
- What `parse` reads, `to_s` writes back with the same meaning, and `parse` reads that back to the same tree.

`parse` returns an error, with the line and the column (in characters, from 1) in the message and in `details["line"]` and `details["column"]`, for:

- XML that is not well-formed: a tag that does not end or does not match, text after the root, `]]>` in text, `--` in a comment, a `<` in an attribute value, an attribute with no space before it (`xml.syntax`);
- a DOCTYPE, unless `allow_doctype` and its internal subset is one this reads (`xml.doctype`), and an entity other than `lt`, `gt`, `amp`, `quot` and `apos` (`xml.entity`);
- a prefix that is not declared, a prefix bound to an empty name, and the declarations that Namespaces in XML forbids, such as `xmlns:xmlns` (`xml.namespace`);
- a name, a character (in the text or in a character reference) or an attribute written twice, with the rules of the writer (`xml.invalid_name`, `xml.invalid_char`, `xml.duplicate_attribute`);
- a document over a limit of `Xml.ParseOptions`: its size in bytes, its nodes, the depth of its elements, the attributes of one element, the namespace prefixes in scope (`xml.limit`).

```agentica
import Xml from "pkg/xml/xml"

def main() -> Void
  for text in ["<a>\n  <b></c>\n</a>", "<!DOCTYPE a [<!ENTITY x \"y\">]><a>&x;</a>", "<a>&nbsp;</a>", "<a><x:b/></a>"]
    case Xml.parse(text)
      ok(_) -> puts("read")
      error(e) -> puts("#{e.kind} at #{e.details["line"]}:#{e.details["column"]}")
    end
  end
end
```

```output
xml.syntax at 2:8
xml.doctype at 1:1
xml.entity at 1:4
xml.namespace at 1:5
```

## API

### Xml.parse(text, options = Xml.ParseOptions())

```text
Xml.parse(text: String, options: Xml.ParseOptions = Xml.ParseOptions()) -> Result[Xml.Document]
```

The tree of `text`, as the section above says. It fails with `xml.syntax`, `xml.doctype`, `xml.entity`, `xml.namespace`, `xml.limit`, `xml.invalid_name`, `xml.invalid_char` or `xml.duplicate_attribute`, at the first problem in the text.

### Xml.ParseOptions

```text
struct Xml.ParseOptions
  max_bytes: Int = 10_000_000
  max_nodes: Int = 100_000
  max_depth: Int = 256
  max_attributes: Int = 256
  max_prefixes: Int = 1_000
  allow_doctype: Bool = false
end
```

The limits of `parse`: the size of the text in bytes, how many nodes it has, how deep elements may nest (the root is level 1), and how many attributes one element may have. Nodes are counted by the `<` and `&` of the text, wherever they are, plus each attribute and each `(`, `|` and `,` of the content models of a skipped DOCTYPE: a start tag, an end tag, a comment, a CDATA section, a processing instruction and a reference each take one. While it reads, `parse` holds a few copies of the text and up to about 200 bytes per node: at the defaults, a 10 MB document peaks at about 80 MB more than the text itself. A sitemap of 50,000 URLs has more than 100,000 nodes: raise `max_nodes` to read one. `max_prefixes` bounds the namespace prefixes in scope at once (`xml` among them). `allow_doctype` skips a DOCTYPE whose internal subset changes nothing in the tree, as the section above says.

### Xml.Document

```text
struct Xml.Document
  root: Xml.Element
end
```

What `parse` reads: the root element.

### Xml.find(element, name)

```text
Xml.find(element: Xml.Element, name: String) -> Optional[Xml.Element]
```

The first child element of `element` named `name`, its prefix included.

### Xml.find_all(element, name)

```text
Xml.find_all(element: Xml.Element, name: String) -> List[Xml.Element]
```

The child elements of `element` named `name`, in order.

### Xml.text_of(element)

```text
Xml.text_of(element: Xml.Element) -> String
```

The texts of the children of `element`, joined; the texts inside its child elements are not in it.

### Xml.attribute(element, name)

```text
Xml.attribute(element: Xml.Element, name: String) -> Optional[String]
```

The value of the attribute `name` of `element`.


### Xml.to_s(root, declaration = true)

```text
Xml.to_s(root: Xml.Element, declaration: Bool = true) -> Result[String]
```

The XML of `root`, after the XML declaration unless `declaration` is false. It fails with `xml.invalid_name`, `xml.invalid_char` or `xml.duplicate_attribute`, at the first problem in document order.

```agentica
import Xml from "pkg/xml/xml"

def main() -> Void
  case Xml.to_s(Xml.Element(name: "a", children: [Xml.text("x#{String.from_code(1)}")]))
    ok(text) -> puts(text)
    error(e) -> puts(e.kind)
  end
end
```

```output
xml.invalid_char
```

### Xml.Element

```text
struct Xml.Element
  name: String
  attributes: List[Xml.Attr] = []
  children: List[Xml.Node] = []
end
```

An element: its name, its attributes in the order they are written, and its children in order. The root of `Xml.to_s` is an `Element`; a child is a `Node`.

### Xml.Node

```text
enum Xml.Node
  Element(Xml.Element)
  Text(String)
end
```

A child of an element: an element or a text. `Xml.element` and `Xml.text` build one.

### Xml.Attr

```text
struct Xml.Attr
  name: String
  value: String
end
```

An attribute. `Xml.attr` builds one.

### Xml.element(name, attributes = [], children = [])

```text
Xml.element(name: String, attributes: List[Xml.Attr] = [], children: List[Xml.Node] = []) -> Xml.Node
```

An element as a child of another: `Xml.Node.Element(Xml.Element(...))`. It returns a `Node`; the root of `Xml.to_s` is built with `Xml.Element(...)`.

### Xml.text(value)

```text
Xml.text(value: String) -> Xml.Node
```

A text node. It is escaped when written.

### Xml.attr(name, value)

```text
Xml.attr(name: String, value: String) -> Xml.Attr
```

An attribute, with the value as text: it is escaped when written.
