## The tree that `Xml.to_s` writes and `Xml.parse` reads.

## A name and a value of an attribute. The name may carry a prefix (`xml:lang`, `xmlns:atom`); nothing resolves it.
struct Attr
  name: String
  value: String
end

## An element: its name, its attributes in the order they are written, and its children in order.
struct Element
  name: String
  attributes: List[Attr] = []
  children: List[Node] = []
end

## A child of an element: an element or a text, written escaped.
enum Node
  Element(Element)
  Text(String)
end

## What `Xml.parse` reads: the root element. The declaration, the comments and the processing instructions are not
## kept.
struct Document
  root: Element
end
