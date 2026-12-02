## XML written and read safely. A tree of elements, attributes and texts goes to text with every text and attribute
## value escaped, and a name or a character that XML 1.0 does not allow is an error, never broken XML. `parse` reads
## text back into the same tree, strictly, with no DTD and no entity but the five predefined ones. A namespace is a
## prefixed name and an `xmlns` attribute; nothing resolves it.

import Tree from "tree"
import Reader from "reader"
import Writer from "writer"

export Tree.Attr
export Tree.Element
export Tree.Node
export Tree.Document
export Reader.ParseOptions

## An attribute.
def attr(name: String, value: String) -> Tree.Attr = Tree.Attr(name: name, value: value)

## A text node.
def text(value: String) -> Tree.Node = Tree.Node.Text(value)

## An element as a child of another.
def element(name: String, attributes: List[Tree.Attr] = [], children: List[Tree.Node] = []) -> Tree.Node
  Tree.Node.Element(Tree.Element(name: name, attributes: attributes, children: children))
end

## The XML of `root`, after the XML declaration unless `declaration` is false. An element with no children is
## written as `<name/>`. Fails with `xml.invalid_name`, `xml.invalid_char` or `xml.duplicate_attribute`.
def to_s(root: Tree.Element, declaration: Bool = true) -> Result[String] = Writer.write(root, declaration)

## The tree of `text`: its root element, with each run of text (character data, references and CDATA sections) as one
## text node, line ends as `\n`, and no comments or processing instructions. A DOCTYPE is an `xml.doctype` error; an
## entity other than `lt`, `gt`, `amp`, `quot` and `apos` is `xml.entity`; malformed XML is `xml.syntax`; a limit of
## `options` passed `xml.limit`; and the errors of `to_s` for names, characters and attributes. Each error has `line`
## and `column` (in characters, from 1) in its `details`.
def parse(text: String, options: Reader.ParseOptions = Reader.ParseOptions()) -> Result[Tree.Document]
  Reader.parse(text, options)
end
